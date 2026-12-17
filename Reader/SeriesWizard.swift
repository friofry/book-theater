import SwiftUI

struct StudioDensity: View {
  let book: Novel
  let synthetic: Bool
  @Binding var selection: IllustrationSelection
  @Binding var computingA5: Bool
  @Binding var rangeMode: Int
  @Binding var lastInterval: Int
  private var chapterUnit: String { synthetic ? "часть" : "главу" }
  private var namedParts: [Int] {
    let all = book.chapters
    return all.indices.filter {
      !all[$0].part.isEmpty && ($0 == 0 || all[$0 - 1].part != all[$0].part)
    }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Что иллюстрировать").font(.title3.bold())
      if book.chapters.count > 1 {
        Picker("Диапазон", selection: $rangeMode) {
          Text("Вся книга").tag(0)
          Text(synthetic ? "Части" : "Главы").tag(1)
          if namedParts.count > 1 { Text("Части").tag(2) }
        }.pickerStyle(.segmented)
          .onChange(of: rangeMode) { _, mode in
            if mode == 0 {
              selection.first = 1
              selection.last = book.chapters.count
            } else if mode == 2 {
              let starts = namedParts
              selection.first = (starts.last { $0 < selection.first } ?? starts.first ?? 0) + 1
              selection.last = starts.first { $0 >= selection.last } ?? book.chapters.count
            }
          }
        if rangeMode == 0 {
          Text((synthetic ? "Частей · " : "Глав · ") + String(book.chapters.count))
            .font(.subheadline).foregroundStyle(.secondary)
        } else {
          HStack {
            rangePicker(start: true)
            Image(systemName: "arrow.right").foregroundStyle(.secondary)
            rangePicker(start: false)
          }
        }
      }
      Divider()
      Text("Как часто").font(.title3.bold())
      Picker("Частота", selection: Binding(get: { selection.everyA5 != nil }, set: setIntervalMode))
      {
        Text(synthetic ? "На часть" : "На главу").tag(false)
        Text("По страницам A5").tag(true)
      }.pickerStyle(.segmented)
      if computingA5 {
        ProgressView("Считаю страницы A5…")
      } else if let interval = selection.everyA5 {
        Stepper(
          value: Binding(
            get: { interval },
            set: {
              selection.everyA5 = $0
              lastInterval = $0
            }), in: 1...999
        ) {
          Text(interval == 1 ? "На каждой странице A5" : "Один рисунок на \(interval) стр. A5")
        }
        Text(
          "A5 · Georgia 12 пт · поля 14 мм. Считаем весь диапазон и ставим рисунки между абзацами."
        )
        .font(.footnote).foregroundStyle(.secondary)
      } else {
        Stepper(value: $selection.count, in: 1...999) {
          Text("Рисунков на \(chapterUnit) · \(selection.count)").font(.headline)
        }
        Text("Равномерно по тексту, не больше одного рисунка на абзац.")
          .font(.footnote).foregroundStyle(.secondary)
      }
      Divider()
    }.disabled(computingA5)
  }
  private func setIntervalMode(_ on: Bool) {
    if !on {
      selection.everyA5 = nil
      return
    }
    computingA5 = true
    let chapters = book.chapters
    Task {
      await Task.detached(priority: .userInitiated) {
        for chapter in chapters { autoreleasepool { _ = A5Layout.pages(chapter) } }
      }.value
      selection.everyA5 = lastInterval
      computingA5 = false
    }
  }

  private func rangePicker(start: Bool) -> some View {
    let parts = rangeMode == 2
    let starts = parts ? namedParts : Array(book.chapters.indices)
    func end(_ i: Int) -> Int { i + 1 < starts.count ? starts[i + 1] : book.chapters.count }
    return Picker(
      start ? "От" : "До",
      selection: Binding(
        get: { start ? selection.first : selection.last },
        set: { n in
          if start {
            selection.first = n
            if selection.last < n {
              selection.last = starts.first(where: { $0 >= n }) ?? book.chapters.count
            }
          } else {
            selection.last = n
            if selection.first > n { selection.first = (starts.last(where: { $0 < n }) ?? 0) + 1 }
          }
        })
    ) {
      ForEach(starts.indices, id: \.self) { i in
        let index = starts[i]
        let chapter = book.chapters[index]
        let name =
          parts
          ? chapter.displayPart
          : synthetic ? "Часть \(index+1)" : chapter.label(at: index, includingPart: true)
        Text(name).tag(start ? index + 1 : end(i))
      }
    }.labelsHidden().pickerStyle(.menu).lineLimit(1)
      .frame(maxWidth: .infinity).background(Color.secondary.opacity(0.07), in: Capsule())
  }

}

struct SeriesWizard: View {
  let book: Novel
  let synthetic: Bool
  let source: CastDraft
  let cancel: () -> Void
  let create: (CastDraft) -> Void
  @State private var actors = [Actor]()
  @State private var automatic = true
  @State private var selection: IllustrationSelection
  @State private var references: [Int]
  @State private var originals: Bool
  @State private var rangeMode: Int
  @State private var lastInterval: Int
  @State private var computing = false
  @State private var step = 0
  @State private var person = 0
  @State private var name = ""
  @State private var style = "Бумажный театр, цветная гравюра"
  @State private var notes = ""
  private let steps = ["Стиль", "Герои", "Частота", "Итог"]

  init(
    book: Novel, synthetic: Bool, source: CastDraft, plan: IllustrationSelection,
    samples: [Int], cancel: @escaping () -> Void, create: @escaping (CastDraft) -> Void
  ) {
    self.book = book
    self.synthetic = synthetic
    self.source = source
    self.cancel = cancel
    self.create = create
    _selection = State(initialValue: plan)
    _rangeMode = State(initialValue: plan.first == 1 && plan.last == book.chapters.count ? 0 : 1)
    _lastInterval = State(initialValue: plan.everyA5 ?? 3)
    _originals = State(initialValue: !samples.isEmpty)
    _references = State(
      initialValue: samples.isEmpty ? Array(book.pictures.indices.prefix(3)) : samples)
  }

  private var title: String {
    let custom = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return custom.isEmpty ? (originals ? "В стиле книги" : style) : custom
  }

  private var proposed: CastDraft {
    var copy = CastDraft.newSeries(
      named: title, originals: originals ? references : nil, plan: selection,
      actors: automatic ? [] : actors)
    if !originals { copy.style = style }
    copy.notes = notes
    return copy
  }

  private var styleReady: Bool {
    originals ? !references.isEmpty : !style.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button("Отмена", action: cancel).keyboardShortcut(.cancelAction)
        Spacer()
        Text(book.title + " · Новая серия").font(.headline).lineLimit(1)
        Spacer()
      }.padding()
      Divider()
      Picker("Шаг", selection: $step) {
        ForEach(steps.indices, id: \.self) { i in
          Text("\(i+1)  \(steps[i])").tag(i)
        }
      }.pickerStyle(.segmented).frame(maxWidth: 580).padding()
      ScrollView {
        VStack(spacing: 18) {
          switch step {
          case 0: styles
          case 1: cast
          case 2:
            StudioDensity(
              book: book, synthetic: synthetic, selection: $selection,
              computingA5: $computing, rangeMode: $rangeMode, lastInterval: $lastInterval)
            TextField("Настроение и детали сцен", text: $notes, axis: .vertical).lineLimit(2...4)
          default: review
          }
        }.textFieldStyle(.roundedBorder)
          .frame(maxWidth: step < 2 ? 800 : 490).padding(.horizontal, 20).padding(.vertical, 12)
          .frame(maxWidth: .infinity)
      }.scrollDismissesKeyboard(.interactively)
      Divider()
      HStack {
        if step > 0 { Button("Назад") { step -= 1 } }
        Spacer()
        Button(step == 3 ? "Создать серию" : "Далее") {
          if step < 3 { step += 1 } else { create(proposed) }
        }.buttonStyle(.borderedProminent).disabled(
          !styleReady || (step == 3 && !automatic && !proposed.ready))
      }.padding()
    }.disabled(computing)
  }

  private var styles: some View {
    VStack(spacing: 16) {
      Text("Выберите стиль серии").font(.system(.title, design: .serif).bold())
      HStack(spacing: 14) {
        if !book.pictures.isEmpty { styleCard(true, "В стиле книги") }
        styleCard(false, "Бумажный театр")
      }
      if originals {
        Text("Образцы для героев и сцен · \(references.count) из 3").font(.headline)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 10)], spacing: 10) {
          ForEach(book.pictures.indices, id: \.self) { i in
            let picked = references.contains(i)
            Button {
              if picked { references.removeAll { $0 == i } } else { references.append(i) }
            } label: {
              OriginalThumbnail(book: book, index: i, width: 200).frame(height: 80)
                .overlay(alignment: .topTrailing) { if picked { tick } }
                .overlay(
                  RoundedRectangle(cornerRadius: 10).stroke(
                    picked ? Color.pink : .secondary.opacity(0.2), lineWidth: picked ? 2 : 1))
            }.buttonStyle(.plain).disabled(picked ? references.count == 1 : references.count == 3)
              .accessibilityLabel("Гравюра \(i+1)")
          }
        }
      } else {
        TextField("Опишите свой стиль", text: $style, axis: .vertical).lineLimit(1...3)
      }
    }
  }

  private var tick: some View {
    Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, .pink).font(.title3).padding(
      5)
  }

  private func styleCard(_ sample: Bool, _ label: String) -> some View {
    Button {
      originals = sample
    } label: {
      VStack {
        Group {
          if sample {
            OriginalThumbnail(book: book, index: references.first ?? 0, width: 420)
          } else {
            Image(systemName: "theatermasks.fill").font(.system(size: 64)).foregroundStyle(.orange)
          }
        }.frame(maxWidth: .infinity).frame(height: 146)
        Text(label).font(.headline).multilineTextAlignment(.center)
      }.padding(10).frame(maxWidth: .infinity)
        .background(Color.orange.opacity(0.055), in: RoundedRectangle(cornerRadius: 16))
        .overlay(
          RoundedRectangle(cornerRadius: 16).stroke(
            originals == sample ? Color.pink : .clear, lineWidth: 2)
        )
        .overlay(alignment: .topTrailing) { if originals == sample { tick } }
    }.buttonStyle(.plain)
  }

  private var cast: some View {
    VStack(spacing: 16) {
      Text("Образы героев").font(.system(.title, design: .serif).bold())
      Picker("Герои", selection: $automatic) {
        Text("С нуля по тексту").tag(true)
        Text("Задать имена").tag(false)
      }.pickerStyle(.segmented).frame(maxWidth: 420)
      if automatic {
        Image(systemName: "book.pages").font(.system(size: 46)).foregroundStyle(.pink).padding(.top)
        Text("Codex найдёт героев в книге и нарисует новые портреты.").font(.headline)
        Text(
          "Имена и портреты других серий не используются. После сохранения серии нажмите «Создать героев по тексту»."
        )
        .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 450)
      } else {
        if actors.isEmpty && !source.actors.isEmpty {
          Button("Взять имена и описания из серии «\(source.displayName)»") {
            actors = source.actors
            person = 0
          }
        }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 138), spacing: 10)], spacing: 10) {
          ForEach(actors.indices, id: \.self) { i in
            Button {
              person = i
            } label: {
              VStack {
                Image(systemName: "person.crop.circle").font(.largeTitle).foregroundStyle(
                  .secondary)
                Text(actors[i].name.isEmpty ? "Герой" : actors[i].name).font(.caption).lineLimit(3)
              }.padding(6).frame(maxWidth: .infinity).background(
                Color.orange.opacity(0.06), in: RoundedRectangle(cornerRadius: 12)
              )
              .overlay(
                RoundedRectangle(cornerRadius: 12).stroke(
                  i == person ? Color.pink : .clear, lineWidth: 2))
            }.buttonStyle(.plain)
          }
        }
        if actors.indices.contains(person) {
          HStack {
            TextField("Имя героя", text: field(person, \.name))
            Button(role: .destructive) {
              actors.remove(at: person)
              person = max(0, person - 1)
            } label: {
              Image(systemName: "trash")
            }.accessibilityLabel("Убрать героя")
          }
          TextField("Внешность и характер", text: field(person, \.detail), axis: .vertical)
            .lineLimit(
              2...4)
        }
        Button("Добавить героя", systemImage: "plus") {
          person = actors.count
          actors.append(Actor(name: "", detail: "", costume: 0, needsPortrait: true))
        }.disabled(actors.count >= Actor.limit)
        Text("Старые портреты не переносятся. Для каждого героя можно создать новый образ.").font(
          .footnote
        ).foregroundStyle(.secondary)
      }
    }
  }
  private func field(_ i: Int, _ key: WritableKeyPath<Actor, String>) -> Binding<String> {
    Binding(
      get: { actors.indices.contains(i) ? actors[i][keyPath: key] : "" },
      set: { if actors.indices.contains(i) { actors[i][keyPath: key] = $0 } })
  }

  private var review: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Новая серия").font(.system(.title, design: .serif).bold())
      TextField(originals ? "В стиле книги" : style, text: $name)
      if originals {
        HStack {
          ForEach(references, id: \.self) { i in
            OriginalThumbnail(book: book, index: i, width: 300).frame(height: 110)
          }
        }
      }
      LabeledContent("Стиль", value: originals ? "По гравюрам из книги" : style)
      LabeledContent("Герои", value: automatic ? "С нуля по тексту" : "\(actors.count)")
      LabeledContent(synthetic ? "Части" : "Главы", value: "\(selection.first)–\(selection.last)")
      LabeledContent(
        "Иллюстраций по плану",
        value: "\(IllustrationSchedule(book,selection:selection).numbers.count)")
      if !automatic && !proposed.ready { Button("Проверьте имена героев") { step = 1 } }
      Text(
        "Серия сохранится отдельно. Сначала можно будет уточнить и утвердить портреты. Для генерации через Codex понадобится подтверждение."
      ).font(.subheadline).foregroundStyle(.secondary)
    }
  }
}

struct OriginalThumbnail: View {
  let book: Novel
  let index: Int
  let width: Int
  var body: some View {
    Group {
      if book.pictures.indices.contains(index), let image = book.pictures[index].image(width: width)
      {
        Image(decorative: image, scale: 1).resizable().scaledToFit()
      } else {
        Image(systemName: "photo")
      }
    }.padding(4).frame(maxWidth: .infinity)
  }
}
