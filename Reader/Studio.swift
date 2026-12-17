import CryptoKit
import SwiftUI

struct StudioEntry: View {
  let model: Reading
  let revisionPlace: Place?
  let showGallery: Bool
  let close: () -> Void
  let done: (URL, Reading) -> Void
  @State private var stories: [Story]?
  @State private var selection: Reading?
  @State private var query = ""
  @State private var scenes = 9

  private var matches: [Story] {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let title = model.book.title.components(separatedBy: "(")[0].trimmingCharacters(
      in: .whitespacesAndNewlines)
    let filtered = (stories ?? []).filter {
      needle.isEmpty || $0.title.localizedCaseInsensitiveContains(needle)
    }
    return filtered.sorted {
      let first = $0.title.lowercased() == title.lowercased()
      let second = $1.title.lowercased() == title.lowercased()
      return first == second ? $0.id < $1.id : first
    }
  }

  var body: some View {
    Group {
      if let selection {
        Studio(
          model: selection, revisionPlace: revisionPlace,
          showGallery: showGallery, close: close
        ) {
          done($0, selection)
        }
      } else if stories != nil {
        NavigationStack {
          List {
            Section {
              Button("Вся книга · \(model.book.chapters.count) разделов") { selection = model }
            } header: {
              Text(model.book.title)
            }
            Section {
              Stepper("Частей в произведении · \(scenes)", value: $scenes, in: 1...24)
              ForEach(matches) { story in
                Button {
                  UserDefaults.standard.set(scenes, forKey: "scenes." + model.key)
                  let edition = story.selection(model.book, scenes: scenes)
                  let key = story.editionKey(source: model.key, scenes: scenes)
                  UserDefaults.standard.set(model.key, forKey: "source." + key)
                  selection = Reading(edition, key: key)
                } label: {
                  HStack {
                    Text(story.title).foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                  }
                }
              }
              if matches.isEmpty { Text("Нет совпадений").foregroundStyle(.secondary) }
            } header: {
              Text("Одно произведение")
            } footer: {
              Text(
                "Текст делится на части между абзацами. У каждого варианта свой черновик. Готовое издание появится на полке отдельно от сборника."
              )
            }
          }
          .searchable(text: $query, prompt: "Найти в оглавлении")
          .toolbarBackground(Color.white, for: .navigationBar)
          .toolbarBackground(.visible, for: .navigationBar)
          .toolbarColorScheme(.light, for: .navigationBar)
          .navigationTitle("Что иллюстрировать?").navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { close() } }
          }
        }.tint(.pink)
      } else {
        ProgressView("Читаю оглавление…")
      }
    }.task {
      let book = model.book
      let key = model.key
      guard book.theater == nil else {
        selection = model
        return
      }
      let options = await Task.detached(priority: .userInitiated) {
        (try? Story.outline(BookFiles.url(key), book: book)) ?? []
      }.value
      guard !options.isEmpty else {
        selection = model
        return
      }
      let saved = UserDefaults.standard.integer(forKey: "scenes." + key)
      if (1...24).contains(saved) { scenes = saved }
      stories = options
    }
  }
}

struct CodexSettings: View {
  @AppStorage("artPerScene") private var count = 1
  @AppStorage("useCodex") var connected = false
  @State private var issue = ""
  var body: some View {
    Section {
      Stepper("Рисунков на главу · \(count)", value: $count, in: 1...99)
      Text("Для новых постановок. В мастерской можно выбрать другое количество.").font(.footnote)
        .foregroundStyle(.secondary)
      #if targetEnvironment(macCatalyst)
        Button {
          if connected {
            connected = false
            issue = ""
            return
          }
          do {
            try Workshop.connect()
            connected = true
            issue = ""
          } catch { issue = error.localizedDescription }
        } label: {
          Label(
            connected ? "Отключить Codex" : "Подключить Codex",
            systemImage: connected ? "checkmark.circle.fill" : "link")
        }
        if !issue.isEmpty { Text(issue).font(.footnote) }
      #else
        Text(
          "Codex можно подключить на Mac. Здесь доступна местная мастерская и импорт готовых изданий."
        )
      #endif
    } header: {
      Text("Мастерская иллюстраций")
    } footer: {
      #if targetEnvironment(macCatalyst)
        Text(
          "Codex работает в фоне через вашу учётную запись ChatGPT на Mac. При подключении проверяется способ входа. Отрывки передаются только после подтверждения задания."
        )
      #endif
    }
  }
}

struct Studio: View {
  let model: Reading
  let revisionPlace: Place?
  let showGallery: Bool
  let close: () -> Void
  let done: (URL) -> Void
  @AppStorage("useCodex") private var connected = false
  @State private var draft = CastDraft(actors: [])
  @State private var art: Repertory?
  @AppStorage("artPerScene") private var defaultCount = 1
  @State private var selection = IllustrationSelection(first: 1, last: 1, count: 1)
  @State private var schedule: IllustrationSchedule?
  @State private var message = ""
  @State private var preparing = false
  @State private var progress = 0
  @State private var preview: PreviewScene?
  @State private var previewIndex = 0
  @State private var confirm = false
  private enum Tab: String, CaseIterable {
    case cast = "Герои"
    case plan = "План"
    case gallery = "Рисунки"
  }
  @State private var tab: Tab = .cast
  @State private var focusedActor = 0
  @State private var inspecting = false
  @State private var computingA5 = false
  @State private var widePlan = false
  @State private var plannedCount = 0
  @State private var a5PageCount = 0
  @State private var rangeMode = 0
  @State private var lastInterval = 3
  // Keep the writable draft bound to the job, even after its result arrives.
  @State private var jobPreview: CastDraft?
  private var normal: Bool {
    ready && !preparing && draft.request == nil && draft.revision == nil && draft.storyboard == nil
      && jobPreview == nil
  }
  private var canBrowse: Bool {
    ready && !preparing && (draft.request != nil || jobPreview != nil || (normal && !inspecting))
  }
  private var synthetic: Bool {
    model.book.chapters.first?.title == "Сцена 1"
      && model.book.chapters.last?.title == "Сцена \(model.book.chapters.count)"
  }
  private var canPublish: Bool {
    draft.approved && !draft.directions.isEmpty && draft.selection != nil
  }
  @State private var adding = false
  @State private var fill: IllustrationFill?
  @State private var recovery: IllustrationFill?
  @State private var beforeRestore: CastDraft?
  @State private var ready = false
  @State private var jobFailed = false
  @State private var importing = false
  @State private var snapshots = [StudioSnapshot]()
  @State private var catalog = [StudioSnapshot]()
  private var series: [StudioSnapshot] { catalog.filter { $0.id != draft.seriesID } }
  private var rows: [CastDraft] {
    catalog.map { $0.id == draft.seriesID ? draft : $0.draft }
  }
  @State private var printedID: UUID?
  @State private var versionName = ""
  @State private var showVersions = false
  @State private var initialData: Data?
  private var encodedDraft: Data? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return try? encoder.encode(draft)
  }
  private var workshop: Workshop { Workshop(key: model.key) }
  private var chapters: [Int] { schedule?.numbers ?? [] }
  private var usable: Bool {
    #if targetEnvironment(macCatalyst)
      return connected
    #else
      return false
    #endif
  }

  @State private var firstSeries = false
  @State private var samples: [Int]?
  @State private var originals = false
  @State private var originalIndex: Int?
  @State private var originalFocus: Int?
  @State private var galleryPart = 0
  @State private var browsing: StudioSnapshot?
  @State private var extending = false
  @State private var feedback = [Int: String]()
  private var displayed: CastDraft { jobPreview ?? browsing?.draft ?? draft }

  var body: some View {
    Group {
      if let samples {
        SeriesWizard(
          book: model.book, synthetic: synthetic, source: displayed,
          plan: displayed.plannedSelection ?? displayed.selection ?? selection, samples: samples,
          cancel: {
            self.samples = nil
          }
        ) { copy in
          var named = copy
          if !firstSeries { named.seriesName = uniqueName(copy.displayName) }
          switchDraft(to: named)
        }
      } else {
        workspace
      }
    }
    .alert(
      "Мастерская",
      isPresented: Binding(get: { !message.isEmpty }, set: { if !$0 { message = "" } })
    ) {
      Button("Закрыть") {}
    } message: {
      Text(message)
    }
    .confirmationDialog(
      "Передать отрывки в Codex?", isPresented: $confirm, titleVisibility: .visible
    ) {
      Button(draft.approved ? "Составить раскадровку" : "Создать портреты") { start() }
      Button("Отмена", role: .cancel) {}
    } message: {
      if adding, let fill {
        Text(
          "Сохраним готовые иллюстрации · \(fill.keptCount). В Codex уйдут недостающие отрывки, палитры соседних сцен, название, заметки и описание героев. \(referenceNotice) \(sceneEstimate(fill.missing.count))"
        )
      } else if draft.actors.isEmpty {
        Text(
          "В Codex уйдут название, начала глав, стиль и заметки. \(referenceNotice) \(portraitEstimate)"
        )
      } else {
        Text(
          "В Codex уйдут название, заметки, описание персонажей и отрывки текста. \(draft.approved ? "После утверждения рисунки заменят постановку в черновике." : "Будут использованы начала глав.") \(referenceNotice) \(draft.approved ? sceneEstimate(plannedCount) : portraitEstimate)"
        )
      }
    }
    .sheet(isPresented: $showVersions) { versions }
    .task {
      do {
        snapshots = try workshop.snapshots()
        if let directory = Edition.published(model.key)?.deletingLastPathComponent()
          .lastPathComponent
        {
          printedID = try workshop.editions().first { $0.directory == directory }?.id
        }
        // The costume and scenery atlases must not change when a reader selects a different style.
        let source = try await Task.detached { try Novel.load(Edition.resource("anna.epub")) }.value
        guard let theater = source.theater else { throw BookError.invalid }
        let book = model.book
        let work = workshop
        let fresh = !FileManager.default.fileExists(atPath: work.file.path)
        let saved = try await Task.detached(priority: .userInitiated) {
          if FileManager.default.fileExists(atPath: work.file.path) { return try work.load() }
          return CastDraft(actors: [])
        }.value
        let numbers =
          saved.pendingFill == nil && saved.revision == nil && saved.storyboard == nil
          ? saved.pendingChapters ?? saved.directions.map(\.chapter)
          : saved.directions.map(\.chapter)
        let options =
          saved.selection
          ?? IllustrationSelection(
            first: numbers.min() ?? 1, last: numbers.max() ?? book.chapters.count,
            count: numbers.isEmpty ? max(1, min(99, defaultCount)) : 1)
        guard options.valid(for: book), saved.actors.count <= Actor.limit,
          saved.actors.allSatisfy({ Repertory.roles.indices.contains($0.costume) }),
          !saved.approved || saved.ready
        else { throw WorkshopError.shape }
        let layout = await Task.detached(priority: .userInitiated) {
          IllustrationSchedule(book, selection: options, positions: saved.positions)
        }.value
        guard numbers.isEmpty || numbers.sorted() == layout.numbers else {
          throw WorkshopError.shape
        }
        var previous = book.theater
        if previous == nil, Edition.published(model.key) != nil {
          previous = try await Edition.load(model.key).theater
        }
        art = Repertory(
          theater: theater, assets: work.root, published: previous,
          portraitFolder: Edition.resource("cast.png").deletingLastPathComponent())
        draft = saved
        if draft.seriesID == nil { draft.seriesID = UUID() }
        if try !fresh || !workshop.series(excluding: nil, legacy: snapshots).isEmpty {
          catalog = try workshop.catalog(active: draft, legacy: snapshots)
        }
        if let art { draft.checkArtwork(in: art) }
        selection = options
        if revisionPlace == nil, let plan = saved.plannedSelection, plan.valid(for: book) {
          selection = plan
        }
        schedule = layout
        if !numbers.isEmpty { draft.selection = options }
        tab = canPublish ? .gallery : draft.approved ? .plan : .cast
        rangeMode = selection.first == 1 && selection.last == book.chapters.count ? 0 : 1
        lastInterval = selection.everyA5 ?? 3
        initialData = encodedDraft
        ready = true
        refreshPlans()
        if fresh, catalog.isEmpty {
          firstSeries = true
          if revisionPlace == nil {
            samples = Array(book.pictures.indices.prefix(3))
          }
        }
        if showGallery, normal, !canPublish, revisionPlace == nil,
          let archived = series.first(where: {
            $0.draft.approved && !$0.draft.directions.isEmpty
              && $0.draft.selection?.valid(for: book) == true
          })
        {
          browsing = archived
          tab = .gallery
        }
        if let revisionPlace, draft.request == nil, draft.revision == nil, draft.storyboard == nil {
          if let printedID, printedID != draft.seriesID {
            if let target = series.first(where: { $0.id == printedID }) {
              switchDraft(to: target.draft)
            } else {
              message =
                "Для этого издания нет связанной серии. Откройте «Стили» и выберите нужные рисунки."
              return
            }
          }
          if let id = schedule?.anchors.first(where: {
            $0.value.chapter == revisionPlace.chapter + 1
              && $0.value.offset == revisionPlace.textOffset
          })?.key,
            draft.approved && draft.directions.contains(where: { $0.chapter == id })
          {
            openEditor(id)
          } else {
            message =
              "У этого абзаца нет иллюстрации в текущем черновике. Выберите рисунок из списка в мастерской."
          }
        }
      } catch { message = error.localizedDescription }
    }
    .task(id: draft.request) {
      guard let art, draft.request != nil else { return }
      await watchJob(draft, art)
    }
    .onChange(of: defaultCount) { old, new in
      if draft.request == nil && draft.directions.isEmpty && selection.count == old {
        selection.count = min(99, max(1, new))
      }
    }
    .onChange(of: selection) { _, options in
      guard ready, !firstSeries else { return }
      if draft.request == nil {
        if draft.directions.isEmpty { draft.selection = options }
        draft.plannedSelection = options == draft.selection ? nil : options
      }
      refreshPlans()
    }
    .onDisappear {
      if ready && !firstSeries && initialData != encodedDraft { try? workshop.save(draft) }
    }
    .tint(.pink)
  }

  private var workspace: some View {
    VStack(spacing: 0) {
      HStack(spacing: 14) {
        if inspecting && normal {
          Button("Все рисунки", systemImage: "chevron.backward") {
            inspecting = false
            extending = false
          }
          .disabled(computingA5)
        } else {
          Button("Закрыть", action: close).disabled(preparing).keyboardShortcut(.cancelAction)
        }
        Spacer()
        Text(model.book.title).font(.headline).lineLimit(1)
        Spacer()
        if inspecting && normal {
          Text(draft.displayName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        } else if jobPreview != nil {
          Button {
            returnToJob()
          } label: {
            if draft.request == nil {
              Label("К результату", systemImage: "checkmark.circle.fill")
            } else {
              Label("К заданию", systemImage: jobFailed ? "exclamationmark.triangle" : "hourglass")
            }
          }.buttonStyle(.bordered).buttonBorderShape(.capsule)
        } else if canBrowse {
          Button("Стили и копии") {
            if activateDisplayed() { showVersions = true }
          }.disabled(
            computingA5)
        }
      }.padding(.horizontal, 20).frame(height: 50)
      Divider()
      GeometryReader { geo in
        let sidebar = canBrowse && geo.size.width >= 820
        HStack(spacing: 0) {
          if sidebar {
            rail.frame(width: 254).background(Color(uiColor: .secondarySystemBackground))
            Divider()
          }
          VStack(spacing: 0) {
            if canBrowse && !sidebar { compactMenu }
            if canBrowse, originals {
              originalGallery
            } else if let jobPreview, let art {
              SeriesPreview(art: art, draft: jobPreview, book: model.book, synthetic: synthetic)
                .id(jobPreview.seriesID)
            } else if ready, draft.request == nil, let board = Binding($draft.storyboard),
              !board.wrappedValue.scenes.isEmpty
            {
              StoryboardReview(
                board: board, actors: draft.actors, book: model.book,
                canDraw: usable, cancel: discardStoryboard, draw: approveStoryboard)
            } else if ready && firstSeries {
              ContentUnavailableView {
                Label("Пока нет серий", systemImage: "books.vertical")
              } actions: {
                Button("Создать серию") { samples = Array(model.book.pictures.indices.prefix(3)) }
                  .buttonStyle(.borderedProminent)
              }
            } else if let art, ready, normal, tab == .gallery, !inspecting {
              gallery(art)
            } else {
              ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                  if let art, ready {
                    if preparing {
                      ProgressView(
                        "Собираю книгу · \(progress) из \(model.book.chapters.count)",
                        value: Double(progress), total: Double(model.book.chapters.count))
                    } else if draft.request != nil {
                      pending(art)
                    } else if let revision = draft.revision {
                      editIllustration(revision.number, art)
                    } else if inspecting {
                      detail(art, wide: geo.size.width >= 740)
                    } else if tab == .cast {
                      casting(art)
                    } else {
                      planScreen(art)
                    }
                  } else if message.isEmpty {
                    ProgressView("Читаю главы…")
                  }
                }.padding(20).frame(maxWidth: 1050, alignment: .leading).frame(maxWidth: .infinity)
                  .fixedSize(horizontal: false, vertical: true)
              }.scrollDismissesKeyboard(.interactively)
                .id(
                  draft.request
                    ?? (draft.revision != nil ? "compare" : inspecting ? "detail" : tab.rawValue))
            }
          }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
    }
  }

  private var rail: some View {
    VStack(alignment: .leading, spacing: 10) {
      Label("Серии", systemImage: "books.vertical").font(.headline).padding(.horizontal, 8)
      ScrollView {
        VStack(spacing: 5) {
          ForEach(rows, id: \.seriesID) { copy in
            HStack(spacing: 0) {
              seriesButton(copy)
              removeButton(copy)
            }
            .background(
              !originals && displayed.seriesID == copy.seriesID
                ? Color.white : .clear,
              in: RoundedRectangle(cornerRadius: 12))
          }
          if !model.book.pictures.isEmpty {
            Button(action: selectOriginals) {
              HStack {
                OriginalThumbnail(book: model.book, index: 0, width: 100).frame(
                  width: 38, height: 48
                ).background(.white, in: RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 3) {
                  Text("Оригиналы EPUB").font(.subheadline.weight(.medium))
                  Text("Рисунков · \(model.book.pictures.count)").font(.caption).foregroundStyle(
                    .secondary)
                }
                Spacer(minLength: 0)
              }.padding(8).background(
                originals ? Color.white : .clear, in: RoundedRectangle(cornerRadius: 12))
            }.buttonStyle(.plain)
          }
          Button {
            samples = Array(model.book.pictures.indices.prefix(3))
          } label: {
            Label("Новая серия", systemImage: "plus").frame(maxWidth: .infinity)
          }.buttonStyle(.bordered).buttonBorderShape(.capsule).padding(.top, 5).disabled(!normal)
        }
      }
      if normal && !firstSeries {
        Divider()
        ForEach(Tab.allCases, id: \.self) { item in
          Button {
            navigate(item)
          } label: {
            Label(
              item.rawValue,
              systemImage: item == .cast
                ? "person.2" : item == .plan ? "slider.horizontal.3" : "square.grid.2x2"
            )
            .frame(maxWidth: .infinity, alignment: .leading).padding(9)
            .background(
              !originals && tab == item ? Color.white : .clear,
              in: RoundedRectangle(cornerRadius: 10)
            )
          }.foregroundStyle(!originals && tab == item ? Color.pink : Color.primary)
            .disabled(firstSeries)
        }
      }
    }.padding(.horizontal, 12).padding(.vertical, 18).disabled(computingA5)
  }

  private func seriesButton(_ copy: CastDraft) -> some View {
    let selected = !originals && displayed.seriesID == copy.seriesID
    return Button {
      selectSeries(copy)
    } label: {
      HStack(spacing: 9) {
        Group {
          if let actor = copy.actors.first, let art {
            CostumePreview(art: art, actor: actor, height: 46)
          } else {
            Image(systemName: "paintpalette")
          }
        }.frame(width: 38, height: 48).background(
          Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
        VStack(alignment: .leading, spacing: 3) {
          Text(copy.displayName).font(.subheadline.weight(.medium)).lineLimit(3).foregroundStyle(
            selected ? Color.pink : Color.primary)
          if copy.request != nil {
            Text(jobFailed ? "Ошибка генерации" : "Идёт генерация").font(.caption).foregroundStyle(
              .secondary)
          } else {
            Text(copy.directions.isEmpty ? "Черновик" : "Рисунков · \(copy.finishedCount)")
              .font(.caption).foregroundStyle(.secondary)
          }
        }
        Spacer(minLength: 0)
      }.padding(.vertical, 8).padding(.leading, 8).contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
  }

  private var compactMenu: some View {
    VStack(spacing: 8) {
      HStack {
        Menu {
          ForEach(rows, id: \.seriesID) { copy in
            Button("\(copy.displayName) · \(copy.finishedCount)") { selectSeries(copy) }
          }
          if !model.book.pictures.isEmpty {
            Button("Оригиналы EPUB", action: selectOriginals)
          }
        } label: {
          Label(
            originals ? "Оригиналы EPUB" : firstSeries ? "Серии" : displayed.displayName,
            systemImage: "books.vertical"
          )
          .lineLimit(1)
        }
        Spacer()
        if normal {
          Button("Новая серия", systemImage: "plus") {
            samples = Array(model.book.pictures.indices.prefix(3))
          }
        }
      }
      if normal && !originals && !firstSeries {
        Picker("Мастерская", selection: Binding(get: { tab }, set: navigate)) {
          ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented)
      }
    }.padding(.horizontal).padding(.vertical, 10).disabled(computingA5)
  }

  private func selectOriginals() {
    if !normal { jobPreview = draft }
    originals = true
    originalIndex = nil
  }

  private func returnToJob() {
    jobPreview = nil
    originals = false
  }

  private func selectSeries(_ copy: CastDraft) {
    originals = false
    if draft.request != nil || draft.revision != nil || draft.storyboard != nil {
      jobPreview = copy.seriesID == draft.seriesID ? nil : copy
      return
    }
    jobPreview = nil
    if copy.seriesID == draft.seriesID {
      browsing = nil
      tab = canPublish ? .gallery : draft.approved ? .plan : .cast
    } else if copy.seriesID == browsing?.id {
      tab = .gallery
    } else {
      switchDraft(to: copy)
    }
  }

  private func activateDisplayed() -> Bool {
    if let browsing { switchDraft(to: browsing.draft) }
    return browsing == nil
  }

  private func navigate(_ next: Tab) {
    if next != .gallery && !activateDisplayed() { return }
    originals = false
    tab = next
  }

  private var originalGallery: some View {
    VStack(spacing: 14) {
      HStack {
        if originalIndex != nil {
          Button("Все", systemImage: "chevron.left") { originalIndex = nil }
        }
        Text("Оригиналы EPUB").font(.title2.bold())
        Spacer()
      }
      if let i = originalIndex {
        OriginalThumbnail(book: model.book, index: i, width: 1200).frame(maxHeight: .infinity)
      } else {
        OriginalGallery(book: model.book, focus: originalFocus) { i in
          originalIndex = i
          originalFocus = model.book.pictures[i].chapter
        }
      }
      if normal {
        Button("Новая серия в этом стиле", systemImage: "wand.and.stars") {
          samples = originalIndex.map { [$0] } ?? Array(model.book.pictures.indices.prefix(3))
        }.buttonStyle(.borderedProminent)
      }
    }.padding(20)
  }

  @ViewBuilder private func gallery(_ art: Repertory) -> some View {
    let copy = displayed
    if copy.approved, copy.selection != nil, !copy.directions.isEmpty {
      DraftGallery(
        art: art, draft: copy, book: model.book, synthetic: synthetic,
        part: $galleryPart,
        heroes: { navigate(.cast) },
        publish: { if activateDisplayed() { publish(art) } },
        choose: { number, add in
          if activateDisplayed() {
            openEditor(number)
            extending = add
          }
        }
      ).id(copy.seriesID)
    } else {
      ContentUnavailableView {
        Label("Пока нет рисунков", systemImage: "photo.on.rectangle")
      } description: {
        Text(draft.approved ? "Выберите частоту иллюстраций." : "Начните с выбора героев.")
      } actions: {
        Button(draft.approved ? "К плану" : "К героям") { navigate(draft.approved ? .plan : .cast) }
      }
    }
  }

  private var versions: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Стили иллюстраций").font(.headline)
        Spacer()
        Button("Готово") { showVersions = false }
      }.padding()
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          Text("Серии этой книги").font(.title3.bold())
          ForEach(rows, id: \.seriesID) { copy in
            HStack {
              Button {
                selectSeries(copy)
                showVersions = false
              } label: {
                HStack {
                  VStack(alignment: .leading, spacing: 4) {
                    Text(copy.displayName).font(.headline)
                    Text(
                      "Героев · \(copy.actors.count)     Рисунков · \(copy.finishedCount)"
                    )
                    .font(.caption).foregroundStyle(.secondary)
                  }
                  Spacer()
                  Image(
                    systemName: copy.seriesID == draft.seriesID
                      ? "checkmark.circle.fill" : "chevron.right")
                }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
              }.buttonStyle(.plain)
              removeButton(copy)
            }
          }
          Text(
            "У каждой серии свои портреты, план и рисунки. Переключение сохраняет текущую серию. Книга на полке меняется только после сборки."
          )
          .font(.footnote).foregroundStyle(.secondary)
          if normal {
            Divider()
            Button("Новая серия…") { newSeries(originals: !model.book.pictures.isEmpty) }
              .buttonStyle(
                .borderedProminent)
            if !firstSeries {
              TextField("Новое название", text: $versionName).textFieldStyle(.roundedBorder)
              HStack {
                Button("Переименовать текущую") {
                  let name = versionName.trimmingCharacters(in: .whitespacesAndNewlines)
                  guard !name.isEmpty else { return }
                  draft.seriesName = name
                  save()
                  versionName = ""
                }.disabled(versionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
              }
            }
            Divider()
            DisclosureGroup("Сохранённые копии · \(snapshots.count)") {
              VStack(alignment: .leading, spacing: 12) {
                if !firstSeries {
                  Button("Сохранить копию") {
                    do {
                      try archiveDraft()
                      versionName = ""
                    } catch { versionError(error) }
                  }
                }
                ForEach(snapshots) { item in
                  Button {
                    var copy = item.draft
                    copy.seriesID = UUID()
                    copy.seriesName = uniqueName(item.name + " · копия")
                    switchDraft(to: copy)
                  } label: {
                    VStack(alignment: .leading) {
                      Text(item.name)
                      Text(
                        "\(item.date.formatted(date: .abbreviated, time: .shortened)) · \(item.draft.finishedCount) рис."
                      )
                      .font(.caption).foregroundStyle(.secondary)
                    }
                  }
                }
              }.frame(maxWidth: .infinity, alignment: .leading).padding(.top)
            }
          }
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
      }
    }.background(Color.white.ignoresSafeArea())
  }

  private func uniqueName(_ name: String) -> String {
    let taken = Set(rows.map(\.displayName))
    var candidate = name
    var n = 1
    while taken.contains(candidate) {
      n += 1
      candidate = "\(name) · \(n)"
    }
    return candidate
  }

  private func newSeries(originals: Bool) {
    showVersions = false
    samples = originals ? Array(model.book.pictures.indices.prefix(3)) : []
  }

  private func bookStyle() {
    if draft.matchOriginals == true {
      tab = .cast
    } else if let saved = series.first(where: { $0.draft.matchOriginals == true }) {
      switchDraft(to: saved.draft)
      tab = .cast
    } else {
      newSeries(originals: true)
    }
  }

  private var styleControl: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Menu {
          ForEach(series) { item in
            Button("\(item.name) · \(item.draft.finishedCount) рис.") {
              switchDraft(to: item.draft)
            }
          }
          Divider()
          Button("Все стили и копии…") { showVersions = true }
        } label: {
          Label(draft.displayName, systemImage: "paintpalette").font(.headline).lineLimit(1)
        }
        Spacer()
        if draft.matchOriginals != true && !model.book.pictures.isEmpty {
          Button("В стиле книги", action: bookStyle).buttonStyle(.borderedProminent)
        }
      }
      if draft.matchOriginals == true {
        let selection = draft.referenceSelection(in: model.book)
        Text(
          draft.approved
            ? "Образцы для героев и сцен" : "Выберите от 1 до 3 рисунков из книги для героев и сцен"
        )
        .font(.subheadline).foregroundStyle(.secondary)
        ScrollView(.horizontal, showsIndicators: true) {
          LazyHStack(spacing: 10) {
            ForEach(model.book.pictures.indices, id: \.self) { index in
              let chosen = selection.contains(index)
              Button {
                var next = selection
                if chosen { next.removeAll { $0 == index } } else { next.append(index) }
                draft.referenceIndices = next
              } label: {
                ZStack(alignment: .topTrailing) {
                  if let image = model.book.pictures[index].image(width: 220) {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                      .frame(width: 82, height: 78).padding(4)
                  }
                  if chosen {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, .pink)
                      .padding(3)
                  }
                }.overlay(
                  RoundedRectangle(cornerRadius: 9).stroke(
                    chosen ? Color.pink : .secondary.opacity(0.3), lineWidth: chosen ? 2 : 1))
              }.buttonStyle(.plain).accessibilityLabel("Образец \(index + 1)")
                .disabled(draft.approved || (chosen ? selection.count == 1 : selection.count >= 3))
            }
          }.padding(2)
        }
      }
    }
  }

  private func versionError(_ error: Error) {
    showVersions = false
    message = error.localizedDescription
  }

  private func archiveDraft() throws {
    let name = versionName.trimmingCharacters(in: .whitespacesAndNewlines)
    let snapshot = try workshop.snapshot(draft, named: name.isEmpty ? draft.displayName : name)
    snapshots.insert(snapshot, at: 0)
  }

  private func validate(_ copy: CastDraft) throws {
    let options = copy.selection ?? selection
    guard options.valid(for: model.book), copy.actors.count <= Actor.limit,
      copy.actors.allSatisfy({ Repertory.roles.indices.contains($0.costume) }),
      copy.request == nil, copy.revision == nil, copy.storyboard == nil,
      !copy.approved || copy.ready
    else { throw WorkshopError.shape }
    if !copy.directions.isEmpty {
      let layout = IllustrationSchedule(model.book, selection: options, positions: copy.positions)
      guard copy.valid(copy.directions, for: layout.numbers) else { throw WorkshopError.shape }
    }
  }

  private func switchDraft(to copy: CastDraft) {
    do {
      try validate(copy)
      if firstSeries {
        try workshop.save(copy)
        firstSeries = false
      } else {
        try workshop.activate(copy, replacing: draft)
      }
      display(copy)
      catalog = try workshop.catalog(active: copy, legacy: snapshots)
    } catch { versionError(error) }
  }

  private func display(_ copy: CastDraft) {
    draft = copy
    if let art { draft.checkArtwork(in: art) }
    initialData = encodedDraft
    browsing = nil
    samples = nil
    feedback = [:]
    galleryPart = 0
    originals = false
    inspecting = false
    tab = canPublish ? .gallery : copy.approved ? .plan : .cast
    focusedActor = 0
    selection = copy.selection ?? selection
    if let plan = copy.plannedSelection, plan.valid(for: model.book) { selection = plan }
    rangeMode = selection.first == 1 && selection.last == model.book.chapters.count ? 0 : 1
    lastInterval = selection.everyA5 ?? 3
    beforeRestore = nil
    versionName = ""
    refreshPlans()
    showVersions = false
  }

  private func removeButton(_ copy: CastDraft) -> some View {
    RemoveSeriesButton(name: copy.displayName, count: copy.finishedCount) {
      removeSeries(copy)
    }.disabled(copy.request != nil || copy.revision != nil || preparing || computingA5)
  }

  private func removeSeries(_ copy: CastDraft) {
    do {
      guard let id = copy.seriesID, let index = rows.firstIndex(where: { $0.seriesID == id }) else {
        throw WorkshopError.missing
      }
      let active = id == draft.seriesID
      var remaining = rows
      remaining.remove(at: index)
      let replacement =
        active && !remaining.isEmpty ? remaining[min(index, remaining.count - 1)] : nil
      if let replacement { try validate(replacement) }
      try workshop.removeSeries(copy, active: draft, replacement: replacement)
      catalog.removeAll { $0.id == id }
      if active {
        if let replacement {
          display(replacement)
        } else {
          firstSeries = true
          selection = IllustrationSelection(
            first: 1, last: model.book.chapters.count, count: max(1, defaultCount))
          display(CastDraft(actors: []))
        }
      } else if jobPreview?.seriesID == id {
        returnToJob()
      } else if browsing?.id == id {
        browsing = nil
        tab = canPublish ? .gallery : draft.approved ? .plan : .cast
      }
      snapshots = try workshop.snapshots()
    } catch { versionError(error) }
  }

  @ViewBuilder private func casting(_ art: Repertory) -> some View {
    styleControl
    HStack {
      Text("Герои · \(draft.actors.count)").font(.title2.bold())
      Spacer()
      if draft.approved {
        Button("Изменить в копии") {
          var copy = draft
          copy.resetPlan()
          copy.approved = false
          copy.seriesID = UUID()
          copy.seriesName = uniqueName(draft.displayName + " · копия")
          copy.independent = true
          copy.selection = selection
          switchDraft(to: copy)
        }
        Button("К плану") { tab = .plan }.buttonStyle(.borderedProminent)
      } else if !draft.actors.isEmpty {
        Button("Утвердить и продолжить") {
          draft.approved = true
          draft.selection = selection
          refreshPlans()
          save()
          tab = .plan
        }.buttonStyle(.borderedProminent).disabled(!draft.canApprove)
      }
    }
    if draft.actors.isEmpty {
      Text(
        "Создайте портреты по тексту книги или добавьте героев вручную. Имена и портреты других серий не используются."
      )
      .foregroundStyle(.secondary)
    } else {
      if draft.approved {
        Label(
          "Новые герои пополняют картотеку этой серии. Для следующих сцен сохраняются лицо и приметы героя. Позу и выражение лица задаёт эпизод.",
          systemImage: "person.crop.rectangle.stack"
        )
        .font(.subheadline).foregroundStyle(.secondary)
      }
      ScrollView(.horizontal, showsIndicators: true) {
        HStack(spacing: 12) {
          ForEach(draft.actors.indices, id: \.self) { i in
            Button {
              focusedActor = i
            } label: {
              VStack {
                if draft.actors[i].portrait == nil
                  && (draft.matchOriginals == true || draft.actors[i].needsPortrait == true)
                {
                  Image(systemName: "person.crop.rectangle.dashed").font(.largeTitle)
                    .foregroundStyle(
                      .secondary
                    ).frame(height: 138)
                } else {
                  CostumePreview(art: art, actor: draft.actors[i])
                }
                Text(draft.actors[i].name.isEmpty ? "Новый герой" : draft.actors[i].name)
                  .font(.subheadline.weight(.medium)).lineLimit(1)
              }.padding(10).frame(width: 130)
                .background(
                  focusedActor == i ? Color.pink.opacity(0.07) : Color.secondary.opacity(0.06),
                  in: RoundedRectangle(cornerRadius: 14)
                )
                .overlay(
                  RoundedRectangle(cornerRadius: 14).stroke(
                    focusedActor == i ? .pink : .clear, lineWidth: 1.5))
            }.buttonStyle(.plain)
          }
        }.padding(2)
      }
    }
    if !draft.approved {
      ViewThatFits(in: .horizontal) {
        HStack { castActions }
        VStack(alignment: .leading) { castActions }
      }
    }
    if draft.actors.indices.contains(focusedActor) {
      let i = focusedActor
      let person = draft.actors[i]
      if draft.approved {
        Text(person.name).font(.title3.bold())
        if let aliases = person.aliases, !aliases.isEmpty {
          Text(aliases.joined(separator: " · ")).font(.subheadline)
        }
        Text(person.detail).foregroundStyle(.secondary)
        if let answer = person.answer, !answer.isEmpty { Text(answer) }
      } else {
        VStack(alignment: .leading, spacing: 12) {
          HStack {
            TextField("Имя героя", text: actorField(i, \.name))
            Menu {
              ForEach(Repertory.roles.indices, id: \.self) { role in
                Button(Repertory.roles[role].0) {
                  draft.actors[i].costume = role
                  draft.actors[i].portrait = nil
                  draft.actors[i].portraitIndex = nil
                  draft.actors[i].needsPortrait = false
                }
              }
            } label: {
              Text(
                person.portrait != nil
                  ? "Рисунок Codex"
                  : person.needsPortrait == true
                    ? "Выбрать костюм" : Repertory.roles[person.costume].0)
            }
            Button(role: .destructive) {
              draft.actors.remove(at: i)
              focusedActor = max(0, i - 1)
            } label: {
              Image(systemName: "trash")
            }.accessibilityLabel("Убрать героя")
          }
          TextField("Роль и внешность", text: actorField(i, \.detail), axis: .vertical).lineLimit(
            2...4)
          if let question = person.question, !question.isEmpty {
            Text(question).font(.subheadline)
            TextField(
              "Ваше уточнение",
              text: Binding(
                get: { draft.actors.indices.contains(i) ? draft.actors[i].answer ?? "" : "" },
                set: { if draft.actors.indices.contains(i) { draft.actors[i].answer = $0 } }))
          }
        }.textFieldStyle(.roundedBorder)
      }
    }
    if !draft.approved {
      if let report = draft.artworkReport {
        Text(report).font(.footnote).foregroundStyle(.secondary)
      }
      TextField("Стиль иллюстраций", text: $draft.style).textFieldStyle(.roundedBorder)
      if !draft.actors.isEmpty && !draft.ready {
        Text("У каждого героя должно быть своё имя.").font(.footnote)
      }
      if draft.ready && !draft.canApprove {
        Text(
          draft.matchOriginals == true
            ? "Создайте портреты по образцам из книги."
            : "Создайте портреты через Codex или выберите костюм для каждого героя."
        ).font(.footnote)
      }
      if !usable {
        Text("Для создания новых образов подключите Codex в настройках на Mac.").font(.footnote)
          .foregroundStyle(.secondary)
      }
    }
  }

  @ViewBuilder private var castActions: some View {
    Button("Добавить героя", systemImage: "plus") {
      focusedActor = draft.actors.count
      draft.actors.append(
        Actor(name: "", detail: "", costume: 0, needsPortrait: true))
    }.disabled(draft.actors.count >= Actor.limit)
    Spacer()
    if usable && draft.actors.isEmpty {
      Button("Создать героев по тексту", systemImage: "wand.and.stars") {
        adding = false
        confirm = true
      }.buttonStyle(.borderedProminent)
    } else if usable {
      Button(
        draft.matchOriginals == true
          ? "Создать портреты в стиле книги"
          : draft.actors.contains(where: { !($0.answer ?? "").isEmpty })
            ? "Уточнить образы" : "Предложить образы через Codex"
      ) {
        adding = false
        confirm = true
      }.buttonStyle(.bordered)
    }
  }

  private func actorField(_ i: Int, _ field: WritableKeyPath<Actor, String>) -> Binding<String> {
    Binding(
      get: { draft.actors.indices.contains(i) ? draft.actors[i][keyPath: field] : "" },
      set: {
        if draft.actors.indices.contains(i) { draft.actors[i][keyPath: field] = $0 }
      })
  }

  @ViewBuilder private func pending(_ art: Repertory) -> some View {
    Group {
      if jobFailed {
        Label("Не удалось получить результат", systemImage: "exclamationmark.triangle")
      } else {
        if importing {
          ProgressView("Проверяю результат в мастерской…")
        } else if draft.storyboard?.scenes.isEmpty == true {
          ProgressView("Codex составляет текстовую раскадровку…")
          Text("Рисование начнётся после вашего утверждения.").font(.footnote)
        } else if let revision = draft.revision {
          ProgressView("Codex готовит новый вариант одной иллюстрации…")
          Text(revision.feedback)
          Text("Прежний вариант сохранён.").font(.footnote)
        } else {
          ProgressView(
            draft.approved ? "Codex готовит декорации…" : "Codex готовит витрину персонажей…")
        }
        Text(
          "Результат появится здесь автоматически. Можно закрыть мастерскую и вернуться к этому произведению позже."
        )
      }
    }
    Text(
      "Задание закреплено за серией «\(draft.displayName)». Пока оно выполняется, можно смотреть рисунки и героев других серий."
    )
    .font(.footnote).foregroundStyle(.secondary)
    if draft.finishedCount > 0 {
      Button("Готовые рисунки · \(draft.finishedCount)", systemImage: "square.grid.2x2") {
        jobPreview = draft
      }.buttonStyle(.bordered)
    }
    Button("Проверить ещё раз") {
      Task {
        do { try await receive(draft, art) } catch { message = error.localizedDescription }
      }
    }.disabled(importing)
    Button(
      draft.storyboard?.scenes.isEmpty == false ? "К раскадровке" : "Продолжить без результата",
      role: .destructive
    ) {
      if draft.storyboard?.scenes.isEmpty == false {
        draft.request = nil
        draft.task = nil
        save()
      } else {
        discardStoryboard()
      }
    }.disabled(importing)
    if let plan = draft.pendingFill {
      Text("Сохранено · \(plan.keptCount). Запрошено · \(plan.missing.count).").font(.footnote)
    }
    Text("Возврат к ручному выбору не останавливает уже запущенный Codex.").font(.footnote)
  }
  private func saveBeforeReplacing() -> Bool {
    guard !draft.directions.isEmpty || draft.actors.contains(where: { $0.portrait != nil }) else {
      return true
    }
    do {
      _ = try workshop.snapshot(draft, named: draft.displayName)
      snapshots = try workshop.snapshots()
      return true
    } catch {
      message = error.localizedDescription
      return false
    }
  }

  private func planScreen(_ art: Repertory) -> some View {
    let layout =
      widePlan
      ? AnyLayout(HStackLayout(alignment: .top, spacing: 32))
      : AnyLayout(VStackLayout(alignment: .leading, spacing: 18))
    return layout {
      options.frame(maxWidth: .infinity)
      summary(art).frame(width: widePlan ? 326 : nil)
    }
    .frame(maxWidth: .infinity)
    .background {
      GeometryReader { geometry in
        Color.clear.onChange(of: geometry.size.width >= 716, initial: true) { _, fits in
          widePlan = fits
        }
      }
    }
  }

  private var density: some View {
    StudioDensity(
      book: model.book, synthetic: synthetic, selection: $selection, computingA5: $computingA5,
      rangeMode: $rangeMode, lastInterval: $lastInterval)
  }
  private var options: some View {
    VStack(alignment: .leading, spacing: 14) {
      density
      HStack {
        Text("Стиль").font(.title3.bold())
        if draft.matchOriginals == true {
          Label("По оригиналам", systemImage: "paintpalette").foregroundStyle(.secondary)
        }
      }
      if !model.book.pictures.isEmpty {
        HStack(spacing: 10) {
          ForEach(
            draft.matchOriginals == true
              ? draft.referenceSelection(in: model.book).filter(
                model.book.pictures.indices.contains)
              : Array(model.book.pictures.indices.prefix(3)), id: \.self
          ) { i in
            if let image = model.book.pictures[i].image(width: 150) {
              Image(decorative: image, scale: 1).resizable().scaledToFit().frame(
                width: 46, height: 50)
            }
          }
          Button(
            draft.matchOriginals == true ? "Образцы для героев" : "В стиле книги", action: bookStyle
          )
        }
      }
      if draft.directions.isEmpty {
        TextField("Стиль рисунков", text: $draft.style).textFieldStyle(.roundedBorder)
      } else {
        Button("Другие стили…") { showVersions = true }
      }
      artDirection
    }.disabled(computingA5)
  }

  private var artDirection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Label("Постановка", systemImage: "theatermasks").font(.headline)
      Text(
        "Для каждого отрывка Codex подберёт действие, жесты, свет и палитру. Здесь можно задать общее пожелание для новых сцен серии."
      )
      .font(.footnote).foregroundStyle(.secondary)
      TextField(
        "Например, тревога за светской улыбкой, холодные тени в солнечном саду", text: $draft.notes,
        axis: .vertical
      )
      .lineLimit(2...4).textFieldStyle(.roundedBorder)
    }
  }

  private var portraitEstimate: String {
    let count = draft.actors.isEmpty ? "1–2" : "\((draft.actors.count + 5) / 6)"
    return
      "До шести героев на листе. Листов для портретов · \(count). После утверждения героев отдельно составим раскадровку."
  }

  private func sceneEstimate(_ count: Int) -> String {
    if count == 0 { return "Всё готово. Сборка без запросов к Codex." }
    return
      "Сначала текстовый план. После утверждения — до двух сцен на листе. Листов для сцен · \((count + 1) / 2). Новые портреты и повторы расходуют лимит отдельно."
  }

  private func summary(_ art: Repertory) -> some View {
    let kept = fill?.keptCount ?? 0
    let missing = fill?.missing.count ?? plannedCount
    return VStack(alignment: .leading, spacing: 15) {
      Text("Иллюстрации по плану").font(.headline).foregroundStyle(.secondary)
      HStack(alignment: .firstTextBaseline, spacing: 14) {
        Text("\(plannedCount)").font(.system(size: 42, weight: .semibold, design: .serif))
          .monospacedDigit()
        if selection.everyA5 != nil {
          Text("на \(a5PageCount) стр. A5").foregroundStyle(.secondary)
        } else if plannedCount == (selection.last - selection.first + 1) * selection.count {
          Text("\(selection.last - selection.first + 1) × \(selection.count)").foregroundStyle(
            .secondary)
        }
      }
      if selection != draft.selection && canPublish {
        Button("Вернуть параметры черновика") {
          if let old = draft.selection {
            rangeMode = old.first == 1 && old.last == model.book.chapters.count ? 0 : 1
            selection = old
          }
        }.font(.footnote)
      }
      Divider()
      LabeledContent("На полке", value: "\(art.published?.scenes.count ?? 0)")
      LabeledContent("В черновике", value: "\(draft.finishedCount)")
      if !draft.approved {
        Text("Сначала утвердите героев. Затем проверьте раскадровку и запустите рисование.")
          .font(.subheadline)
        Button("Выбрать героев") { tab = .cast }.buttonStyle(.borderedProminent)
      } else {
        if kept > 0 {
          LabeledContent("Сохраним", value: "\(kept)")
          LabeledContent("Добавим", value: "\(missing)")
          if kept + missing > plannedCount {
            Text("Рисунки сверх плана сохранятся. Всего будет \(kept + missing).")
              .font(.footnote).foregroundStyle(.secondary)
          }
        }
        if usable {
          Text(sceneEstimate(missing)).font(.footnote).foregroundStyle(.secondary)
        }
        if missing > 0 && usable {
          Button {
            adding = fill != nil
            confirm = true
          } label: {
            Text(kept > 0 ? "Добавить недостающие · \(missing)" : "Составить план · \(missing)")
              .frame(maxWidth: .infinity)
          }.buttonStyle(.borderedProminent).controlSize(.large)
        } else if canPublish {
          Button {
            tab = .gallery
          } label: {
            Text("Смотреть рисунки").frame(maxWidth: .infinity)
          }.buttonStyle(.borderedProminent).controlSize(.large)
        }
        if !usable {
          Text("Для новых рисунков подключите Codex в настройках на Mac.").font(.footnote)
            .foregroundStyle(.secondary)
        }
        if usable && (canPublish || kept > 0) {
          Button("Составить план заново") {
            adding = false
            confirm = true
          }
        }
        if !usable && !canPublish {
          Button("Собрать из готовых фигур") { localDrawings() }.buttonStyle(.bordered)
        }
        Menu("Другие действия") {
          if usable || canPublish { Button("Собрать из готовых фигур") { localDrawings() } }
          if let beforeRestore {
            Button("Отменить возврат рисунков") {
              do {
                try workshop.save(beforeRestore)
                draft = beforeRestore
                self.beforeRestore = nil
                refreshPlans()
              } catch { message = error.localizedDescription }
            }
          } else if let recovery {
            Button("Вернуть рисунки с полки") { restore(recovery) }
          }
          Button("Варианты иллюстраций") { showVersions = true }
        }
      }
    }.padding(22).background(Color.secondary.opacity(0.075), in: RoundedRectangle(cornerRadius: 20))
      .disabled(computingA5)
  }

  private func localDrawings() {
    guard saveBeforeReplacing() else { return }
    let full = IllustrationSchedule(model.book, selection: selection)
    let book = full.input
    beforeRestore = nil
    draft.resetPlan()
    feedback.removeAll()
    draft.selection = selection
    if selection.everyA5 != nil { draft.positions = full.positions }
    let numbers = full.numbers
    let copy = draft
    preparing = true
    Task {
      draft.directions = await Task.detached(priority: .userInitiated) {
        copy.localPlan(book, chapters: numbers)
      }.value
      preparing = false
      tab = .gallery
      draft.artworkReport = nil
      refreshPlans()
      save()
    }
  }

  private func openEditor(_ number: Int, feedback note: String = "") {
    guard let index = chapters.firstIndex(of: number) else { return }
    previewIndex = index
    tab = .gallery
    originals = false
    inspecting = true
    extending = false
    if !note.isEmpty { feedback[number] = note }
  }

  private func leaveEditor(_ number: Int) {
    feedback[number] = nil
    refreshPlans()
    openEditor(number)
  }

  @ViewBuilder private func detail(_ art: Repertory, wide: Bool) -> some View {
    if let schedule, !chapters.isEmpty, chapters.indices.contains(previewIndex),
      let current = draft.directions.first(where: { $0.chapter == chapters[previewIndex] })
    {
      let layout =
        wide
        ? AnyLayout(HStackLayout(alignment: .top, spacing: 24))
        : AnyLayout(VStackLayout(spacing: 14))
      let n = current.chapter
      layout {
        VStack(spacing: 18) {
          if let i = schedule.anchors[n]?.chapter {
            Text(model.book.chapters[i - 1].label(at: i - 1, includingPart: true))
              .font(.subheadline.bold()).foregroundStyle(.secondary)
          }
          Text(String(schedule.input.chapters[n - 1].text.prefix(300))).font(
            .system(.title3, design: .serif)
          )
          .lineSpacing(4).lineLimit(6).frame(maxWidth: .infinity, alignment: .leading)
          if draft.gaps?.contains(n) == true {
            Label("Пока есть только описание", systemImage: "pencil.and.outline")
              .foregroundStyle(.secondary).frame(height: 100)
          } else if let preview, preview.scene.plateNumber == n {
            StudioStage(data: preview).id(preview.id)
          } else {
            ProgressView().frame(height: 180)
          }
          HStack {
            Button("Назад", systemImage: "chevron.left") { previewIndex -= 1 }.disabled(
              previewIndex == 0)
            Picker("Рисунок", selection: $previewIndex) {
              ForEach(chapters.indices, id: \.self) { i in
                Text("\(i+1) из \(chapters.count)").tag(i)
              }
            }.labelsHidden()
            Button("Далее", systemImage: "chevron.right") { previewIndex += 1 }.disabled(
              previewIndex + 1 == chapters.count)
          }
          if draft.gaps?.contains(n) != true {
            Button("Повторить", systemImage: "arrow.clockwise") { updatePreview(art, current) }
              .font(.footnote)
          }
        }.frame(maxWidth: .infinity).task(id: n) {
          galleryPart = schedule.anchors[n]?.chapter ?? galleryPart
          updatePreview(art, current)
        }
        VStack(alignment: .leading, spacing: 16) {
          Picker("Действие", selection: $extending) {
            Text("Этот рисунок").tag(false)
            Text("Дорисовать").tag(true)
          }.pickerStyle(.segmented).disabled(computingA5)
          if extending {
            density
            artDirection
            additions
          } else {
            Text(current.title).font(.title2.bold())
            Text(current.caption).foregroundStyle(.secondary)
            if let staging = current.staging { StagingNotes(staging: staging) }
            #if targetEnvironment(macCatalyst)
              let missing = draft.gaps?.contains(n) == true
              Text(missing ? "Уточнения к сцене (по желанию)" : "Что изменить?").font(.headline)
              TextField(
                "Поза, взгляд, настроение сцены",
                text: Binding(get: { feedback[n] ?? "" }, set: { feedback[n] = $0 }),
                axis: .vertical
              )
              .lineLimit(3...6).textFieldStyle(.roundedBorder)
              if usable {
                Text(
                  missing
                    ? "Codex получит отрывок, описание, соседние палитры и уточнения. \(referenceNotice) Сначала вы увидите текстовый план."
                    : "Codex получит рисунок, отрывок, соседние палитры, замечания, стиль и описания героев. \(referenceNotice) Сначала вы увидите текстовый план. Сравните варианты перед заменой."
                ).font(.footnote).foregroundStyle(.secondary)
                Button(
                  missing ? "Составить план сцены" : "Предложить новую постановку",
                  systemImage: "wand.and.stars"
                ) {
                  sendRevision(n, art)
                }
                .buttonStyle(.borderedProminent).disabled(
                  !missing
                    && (feedback[n] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
              } else {
                Text("Для перерисовки подключите Codex в настройках.").font(.footnote)
              }
            #endif
            if draft.originals?[n] == nil && draft.gaps?.contains(n) != true
              && current.staging == nil
            {
              DisclosureGroup("Фон и герои") { choices(current, art) }
            }
          }
        }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
          .background(
            Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18)
          )
          .frame(width: wide ? 358 : nil)
      }
    } else {
      Text("Откройте рисунок из галереи.")
    }
  }

  @ViewBuilder private var additions: some View {
    if let fill {
      LabeledContent("Сохраним", value: "\(fill.keptCount)")
      LabeledContent("Добавим", value: "\(fill.missing.count)")
      if fill.missing.isEmpty {
        Text("План выполнен. Увеличьте частоту, чтобы добавить рисунки.").font(.footnote)
      } else if usable {
        Button("Добавить недостающие · \(fill.missing.count)") {
          adding = true
          confirm = true
        }
        .buttonStyle(.borderedProminent).disabled(computingA5)
      } else {
        Text("Для дорисовки подключите Codex в настройках на Mac.").font(.footnote)
      }
    }
  }

  private func sendRevision(_ number: Int, _ art: Repertory) {
    #if targetEnvironment(macCatalyst)
      do {
        guard let schedule, chapters.contains(number) else {
          throw WorkshopError.shape
        }
        var job = draft
        let note = (feedback[number] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        job.revision = IllustrationRevision(
          number: number, feedback: note.isEmpty ? "Нарисовать сцену по тексту и описанию." : note)
        draft = try workshop.start(schedule.input, draft: job, chapters: [number], art: art)
        beforeRestore = nil
      } catch { message = error.localizedDescription }
    #endif
  }

  private func decide(_ number: Int, accept: Bool) {
    do {
      var choice = accept ? try draft.acceptingRevision() : draft
      choice.revision = nil
      try workshop.save(choice)
      draft = choice
      leaveEditor(number)
    } catch { message = error.localizedDescription }
  }

  @ViewBuilder private func editIllustration(_ number: Int, _ art: Repertory) -> some View {
    if let original = draft.directions.first(where: { $0.chapter == number }),
      let index = chapters.firstIndex(of: number)
    {
      Text("Иллюстрация \(index + 1) из \(chapters.count) · \(original.title)").font(.title3.bold())
      if let fragment = schedule?.input.chapters[number - 1] {
        Text(fragment.displayTitle).font(.subheadline.bold())
        Text(String(fragment.text.prefix(180))).font(.callout.italic()).foregroundStyle(.secondary)
      }
      if let count = art.published?.scenes.count, count != chapters.count {
        Text(
          "Вы меняете черновик. В издании на полке сейчас \(count) иллюстраций, в черновике — \(chapters.count)."
        )
        .font(.footnote).foregroundStyle(.secondary)
      }
      if let revision = draft.revision, let proposal = revision.proposal {
        Text("Ваши замечания").font(.headline)
        Text(revision.feedback)
        RevisionComparison(
          art: art, draft: draft, book: model.book, schedule: schedule, original: original,
          proposal: proposal
        ) {
          decide(number, accept: true)
        }
        Text("Выбор изменит только этот рисунок в черновике.").font(.footnote).foregroundStyle(
          .secondary)
        Button("Оставить прежний") { decide(number, accept: false) }.buttonStyle(.bordered)
      }
    } else {
      Text("У этого места нет рисунка в текущем черновике.")
      Button("Назад к иллюстрациям") { leaveEditor(number) }
    }
  }

  private func choices(_ current: Direction, _ art: Repertory) -> some View {
    func replace(_ actors: [Int], _ setting: Int, reset: Bool = false) {
      guard let index = draft.directions.firstIndex(where: { $0.chapter == current.chapter }) else {
        return
      }
      let names = actors.map { draft.actors[$0].name }.joined(separator: " и ")
      let caption = names + " · " + Repertory.settings[setting].0
      let change = Direction(
        chapter: current.chapter, title: String(names.prefix(108)), caption: caption,
        setting: setting, actors: actors)
      beforeRestore = nil
      draft.directions[index] = change
      if reset {
        draft.customSets[current.chapter] = nil
        draft.gaps?.removeAll { $0 == current.chapter }
      }
      updateFill()
      save()
      updatePreview(art, change)
    }
    return ViewThatFits(in: .horizontal) {
      HStack {
        settingMenu(current, replace)
        castMenu(current, replace)
      }
      VStack(alignment: .leading) {
        settingMenu(current, replace)
        castMenu(current, replace)
      }
    }
  }

  private func settingMenu(_ current: Direction, _ edit: @escaping ([Int], Int, Bool) -> Void)
    -> some View
  {
    Menu {
      ForEach(Repertory.settings.indices, id: \.self) { i in
        Button(Repertory.settings[i].0) { edit(current.actors, i, true) }
      }
    } label: {
      Label(
        draft.customSets[current.chapter] == nil
          ? Repertory.settings[current.setting].0 : "Фон Codex", systemImage: "photo")
    }
  }

  private func castMenu(_ current: Direction, _ edit: @escaping ([Int], Int, Bool) -> Void)
    -> some View
  {
    ForEach(0..<2, id: \.self) { slot in
      Menu {
        if slot == 1 {
          Button("Убрать второго") { edit([current.actors[0]], current.setting, false) }
        }
        ForEach(draft.actors.indices, id: \.self) { id in
          if !current.actors.contains(id) {
            Button(draft.actors[id].name) {
              var people = current.actors
              if slot < people.count { people[slot] = id } else { people.append(id) }
              edit(people, current.setting, false)
            }
          }
        }
      } label: {
        Text(slot < current.actors.count ? draft.actors[current.actors[slot]].name : "+ Герой")
      }.disabled(draft.actors.count == 1)
    }
  }

  private func updatePreview(_ art: Repertory, _ plan: Direction) {
    guard draft.gaps?.contains(plan.chapter) != true else {
      preview = nil
      return
    }
    do {
      preview = try PreviewScene.render(
        plan, art: art, draft: draft, book: model.book, schedule: schedule)
    } catch { message = error.localizedDescription }
  }
  private func save() {
    do { try workshop.save(draft) } catch { message = error.localizedDescription }
  }
  private func refreshPlans() {
    if !inspecting {
      preview = nil
      previewIndex = 0
    }
    let plan = IllustrationSchedule(model.book, selection: selection)
    plannedCount = plan.numbers.count
    if selection.everyA5 != nil {
      a5PageCount = (selection.first...selection.last).reduce(0) {
        $0 + A5Layout.pages(model.book.chapters[$1 - 1]).count
      }
    }
    // The gallery and individual edits follow the existing paragraph anchors,
    // even while the user is previewing a denser plan.
    schedule =
      selection == draft.selection && draft.positions == nil
      ? plan : draft.drawingSchedule(in: model.book) ?? plan
    updateFill()
  }

  private func updateFill() {
    fill = nil
    recovery = nil
    guard draft.approved, draft.request == nil else { return }
    let previous =
      draft.independent == true || (printedID != nil && printedID != draft.seriesID)
      ? nil : art?.published
    let plan = IllustrationFill(
      book: model.book, draft: draft, selection: selection, published: previous)
    if !plan.kept.isEmpty || !draft.directions.isEmpty { fill = plan }
    if previous != nil, selection == draft.selection, !draft.directions.isEmpty,
      draft.originals?.isEmpty != false
    {
      let old = IllustrationFill(
        book: model.book, draft: draft, selection: selection,
        published: previous, preferPublished: true)
      if old.missing.isEmpty
        && old.originals.contains(where: { number, scene in
          !scene.sheets.contains(draft.customSets[number] ?? "")
            && scene.sheets.contains { $0.hasPrefix("art-") && $0.contains("-set-") }
        })
      {
        recovery = old
      }
    }
  }

  private func restore(_ plan: IllustrationFill) {
    do {
      var copy = draft
      try plan.merge(into: &copy, records: [], images: [:])
      copy.artworkReport = "Возвращено из книги · \(plan.originals.count)."
      try workshop.save(copy)
      beforeRestore = draft
      draft = copy
      refreshPlans()
    } catch { message = error.localizedDescription }
  }

  private func watchJob(_ pending: CastDraft, _ art: Repertory) async {
    jobFailed = false
    do {
      for await _ in try workshop.changes(pending) {
        guard !Task.isCancelled, pending.request == draft.request else { return }
        do {
          try await receive(pending, art)
          return
        } catch WorkshopError.waiting { continue }
      }
    } catch {
      guard !Task.isCancelled, pending.request == draft.request, pending.seriesID == draft.seriesID
      else { return }
      jobFailed = true
      message = error.localizedDescription
    }
  }

  private func receive(_ pending: CastDraft, _ art: Repertory) async throws {
    guard pending.request != nil, pending.request == draft.request,
      pending.seriesID == draft.seriesID
    else { return }
    guard !importing else { throw WorkshopError.waiting }
    importing = true
    defer { importing = false }
    let work = workshop
    let result = try await Task.detached(priority: .userInitiated) {
      try work.receive(pending, art: art, persist: false)
    }.value
    guard !Task.isCancelled, pending.request == draft.request, pending.seriesID == draft.seriesID
    else { return }
    try work.save(result)
    draft = result
    jobFailed = false
    if let selected = draft.selection { selection = selected }
    focusedActor = 0
    tab = draft.approved ? .gallery : .cast
    inspecting = draft.revision != nil
    if pending.revision == nil { feedback.removeAll() }
    refreshPlans()
  }

  private var referenceNotice: String {
    (draft.approved ? "Образы героев и образцы стиля передадим при рисовании. " : "")
      + (draft.matchOriginals == true
        ? "Выбранных образцов из EPUB · \(draft.referenceSelection(in: model.book).count)."
        : draft.approved && !draft.styleSamples.isEmpty
          ? "Образцов стиля из этой серии · \(draft.styleSamples.count)." : "")
  }
  private func discardStoryboard() {
    let revision = draft.revision
    draft.request = nil
    draft.task = nil
    draft.storyboard = nil
    draft.pendingChapters = nil
    draft.expectsStaging = nil
    draft.portraitSheets = nil
    draft.pendingFill = nil
    draft.revision = nil
    if let revision {
      openEditor(revision.number, feedback: revision.feedback)
    } else {
      tab = draft.approved ? .plan : .cast
    }
    refreshPlans()
    save()
  }

  private func approveStoryboard() {
    #if targetEnvironment(macCatalyst)
      do {
        guard let board = draft.storyboard, let ids = draft.pendingChapters, usable,
          board.selection.valid(for: model.book)
        else { throw WorkshopError.shape }
        try board.validate(in: draft, ids: ids)
        let layout = IllustrationSchedule(
          model.book, selection: board.selection, positions: board.positions)
        guard
          ids
            == (draft.revision.map { [$0.number] } ?? draft.pendingFill?.missing ?? layout.numbers)
        else { throw WorkshopError.shape }
        try workshop.save(draft)
        draft = try workshop.start(
          layout.input, draft: draft, chapters: ids, art: art, approve: true)
      } catch { message = error.localizedDescription }
    #endif
  }

  private func start() {
    #if targetEnvironment(macCatalyst)
      do {
        beforeRestore = nil
        var job = draft
        if !job.approved {
          guard saveBeforeReplacing() else { return }
          draft = try workshop.start(model.book, draft: job, chapters: nil)
        } else if adding {
          guard let fill, !fill.missing.isEmpty, fill.selection == selection else {
            throw WorkshopError.shape
          }
          let layout = IllustrationSchedule(
            model.book, selection: selection, positions: fill.positions)
          job.pendingFill = fill
          draft = try workshop.start(layout.input, draft: job, chapters: fill.missing, art: art)
        } else {
          guard saveBeforeReplacing() else { return }
          let full = IllustrationSchedule(model.book, selection: selection)
          job.storyboard = Storyboard(
            selection: selection,
            positions: selection.everyA5 == nil ? nil : full.positions)
          draft = try workshop.start(full.input, draft: job, chapters: full.numbers, art: art)
        }
      } catch { message = error.localizedDescription }
    #endif
  }
  private func publish(_ art: Repertory) {
    save()
    preparing = true
    let production = Production(book: model.book, art: art, cast: draft)
    let numbers = draft.directions.map(\.chapter).sorted()
    Task {
      do {
        let (url, _) = try await Task.detached(priority: .userInitiated) {
          try production.publish(numbers) { n in
            Task { @MainActor in progress = n }
          }
        }.value
        let previous = try? String(contentsOf: Edition.publication(model.key), encoding: .utf8)
        try workshop.register(
          url, draft: draft, previous: previous, previousCount: art.published?.scenes.count ?? 0)
        UserDefaults.standard.set(false, forKey: model.key + ".originals")
        done(url)
        close()
      } catch {
        preparing = false
        message = error.localizedDescription
      }
    }
  }
}

private struct RemoveSeriesButton: View {
  let name: String
  let count: Int
  let remove: () -> Void
  @State private var confirming = false
  var body: some View {
    Button {
      confirming = true
    } label: {
      Image(systemName: "trash").font(.subheadline).foregroundStyle(.secondary)
        .frame(width: 34, height: 44).contentShape(Rectangle())
    }.buttonStyle(.plain)
      .accessibilityLabel("Удалить серию «\(name)»")
      .help("Удалить серию")
      .alert("Удалить серию «\(name)»?", isPresented: $confirming) {
        Button("Удалить серию", role: .destructive, action: remove)
        Button("Отмена", role: .cancel) {}
      } message: {
        Text(
          "Рисунков в серии · \(count). Серию можно будет восстановить из сохранённых копий. Другие серии и книга на полке останутся без изменений."
        )
      }
  }
}

struct CostumePreview: View {
  let art: Repertory
  let actor: Actor
  var height: CGFloat = 138
  @State private var image: UIImage?
  var body: some View {
    Group {
      if let image {
        Image(uiImage: image).resizable().scaledToFit().shadow(radius: 2)
      } else {
        Image(systemName: "person").font(.largeTitle)
      }
    }.frame(height: height).task(id: actor) {
      image = nil
      guard actor.portrait != nil || actor.needsPortrait != true else { return }
      let picture = await Task.detached { try? art.portrait(actor) }.value
      if !Task.isCancelled { image = picture.map { UIImage(cgImage: $0) } }
    }
  }
}
private struct PreviewScene: Identifiable {
  let id = UUID()
  let scene: Illustration
  let cards: [CardPrint]

  static func render(
    _ item: Direction, art: Repertory, draft: CastDraft,
    book: Novel, schedule: IllustrationSchedule?
  ) throws -> PreviewScene {
    let drawing = try art.stage(item, draft: draft)
    let scene = try schedule?.position(drawing) ?? drawing
    return PreviewScene(scene: scene, cards: try CardPrint.pieces(scene, in: book, load: art.bytes))
  }
}
private struct StudioStage: View {
  let data: PreviewScene
  @StateObject private var curtain = Curtain()
  var body: some View {
    PopUp(scene: data.scene, cards: data.cards, curtain: curtain)
      .aspectRatio(Stage.canvas.width / Stage.canvas.height, contentMode: .fit)
      .onAppear { curtain.raise() }
  }
}

private struct StagingNotes: View {
  let staging: Staging
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label("Постановка", systemImage: "theatermasks").font(.headline)
      Text(staging.mood).italic()
      Text(staging.gesture)
      Label(staging.palette, systemImage: "paintpalette")
    }.font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct RevisionComparison: View {
  let art: Repertory
  let draft: CastDraft
  let book: Novel
  let schedule: IllustrationSchedule?
  let original: Direction
  let proposal: Direction
  let accept: () -> Void
  @State private var pair: [PreviewScene] = []
  @State private var failure = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if !pair.isEmpty {
        ForEach(pair.indices, id: \.self) { i in
          Text(pair.count == 2 && i == 0 ? "Прежний вариант" : "Новый вариант").font(.headline)
          StudioStage(data: pair[i]).id(pair[i].id)
          Text(pair[i].scene.caption).font(.callout).foregroundStyle(.secondary)
        }
        if let staging = proposal.staging { StagingNotes(staging: staging) }
        if let people = draft.revision?.additions, !people.isEmpty {
          Text("Добавим в картотеку · " + people.map(\.name).joined(separator: ", "))
        }
        Button("Принять новый вариант", action: accept).buttonStyle(.borderedProminent)
      } else if !failure.isEmpty {
        Text(failure).foregroundStyle(.red)
      } else {
        ProgressView("Открываю оба варианта…")
      }
    }.task {
      do {
        let candidate = try draft.acceptingRevision()
        let current = draft.gaps?.contains(original.chapter) == true ? [] : [(original, draft)]
        pair = try (current + [(proposal, candidate)]).map { item, source in
          try PreviewScene.render(item, art: art, draft: source, book: book, schedule: schedule)
        }
      } catch { failure = error.localizedDescription }
    }
  }
}

// Render one thumbnail at a time so the gallery never decodes a book's worth
// of full-resolution scenery concurrently.
private actor DraftRenderer {
  func thumbnail(
    _ item: Direction, art: Repertory, draft: CastDraft, book: Novel,
    schedule: IllustrationSchedule?
  ) -> CGImage? {
    guard !Task.isCancelled else { return nil }
    return try? autoreleasepool {
      let result = try PreviewScene.render(
        item, art: art, draft: draft, book: book, schedule: schedule)
      return try CardPrint.preview(result.cards, width: 520, opaque: true, trim: true)
    }
  }
}

private struct SeriesPreview: View {
  let art: Repertory
  let draft: CastDraft
  let book: Novel
  let synthetic: Bool
  @State private var part = 0
  @State private var heroes = false
  @State private var number: Int?
  @State private var scene: PreviewScene?
  @State private var failure: String?

  var body: some View {
    if draft.directions.isEmpty || heroes {
      VStack(alignment: .leading, spacing: 16) {
        if !draft.directions.isEmpty {
          Button("Все рисунки", systemImage: "chevron.backward") { heroes = false }
        }
        Text("Герои · \(draft.actors.count)").font(.title.bold())
        if draft.directions.isEmpty {
          Text("В этой серии пока нет иллюстраций.").foregroundStyle(.secondary)
        }
        ScrollView {
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 148))], spacing: 20) {
            ForEach(draft.actors.indices, id: \.self) { i in
              VStack {
                CostumePreview(art: art, actor: draft.actors[i], height: 164)
                Text(draft.actors[i].name).font(.headline)
              }
            }
          }
        }
      }.padding(20)
    } else if let number {
      let items = draft.directions.sorted { $0.chapter < $1.chapter }
      if let index = items.firstIndex(where: { $0.chapter == number }) {
        detail(items, index: index)
      }
    } else {
      DraftGallery(
        art: art, draft: draft, book: book, synthetic: synthetic, part: $part,
        heroes: { heroes = true }, publish: nil, choose: { n, _ in number = n })
    }
  }

  private func detail(_ items: [Direction], index: Int) -> some View {
    let item = items[index]
    return VStack(spacing: 14) {
      HStack {
        Button("Все рисунки", systemImage: "chevron.backward") { number = nil }
        Spacer()
        Button("Назад", systemImage: "chevron.left") { number = items[index - 1].chapter }
          .disabled(index == 0)
        Text("\(index + 1) из \(items.count)").monospacedDigit()
        Button("Далее", systemImage: "chevron.right") { number = items[index + 1].chapter }
          .disabled(index + 1 == items.count)
      }
      ScrollView {
        VStack(spacing: 14) {
          Text(item.title).font(.system(.title, design: .serif).bold())
          if draft.gaps?.contains(item.chapter) == true {
            Label("Пока есть только описание", systemImage: "pencil.and.outline")
          } else if let scene, scene.scene.plateNumber == item.chapter {
            StudioStage(data: scene).id(scene.id)
          } else if let failure {
            Text(failure)
          } else {
            ProgressView().frame(height: 180)
          }
          Text(item.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity)
      }.id(item.chapter)
    }.padding(20).task(id: item.chapter) {
      failure = nil
      do {
        let layout = draft.drawingSchedule(in: book)
        scene = try PreviewScene.render(item, art: art, draft: draft, book: book, schedule: layout)
        part = layout?.anchors[item.chapter]?.chapter ?? part
      } catch { failure = error.localizedDescription }
    }
  }
}

private struct DraftGallery: View {
  let art: Repertory
  let draft: CastDraft
  let book: Novel
  let synthetic: Bool
  @Binding var part: Int
  let heroes: () -> Void
  let publish: (() -> Void)?
  let choose: (Int, Bool) -> Void
  @State private var renderer = DraftRenderer()
  @State private var schedule: IllustrationSchedule?
  @State private var thumbnails: [Int: UIImage] = [:]
  @State private var failed = Set<Int>()
  @State private var groups = [Int: [Int]]()
  @State private var sections: [GalleryIndex.Part] = []
  @State private var allChapters = true
  @State private var onlyMissing = false
  private var section: GalleryIndex.Part? {
    guard !synthetic, sections.count > 1 else { return nil }
    return sections.first { $0.chapters.contains(part - 1) }
  }
  private var visibleIndices: [Int]? {
    if onlyMissing, !items.isEmpty {
      let missing = Set(draft.gaps ?? [])
      return items.indices.filter { missing.contains(items[$0].chapter) }
    }
    guard allChapters, let section else { return groups[part] }
    return section.chapters.flatMap { groups[$0 + 1] ?? [] }
  }
  @State private var items = [Direction]()
  @State private var invalid = false

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      ViewThatFits(in: .horizontal) {
        HStack { heading }
        VStack(alignment: .leading) { heading }
      }
      if invalid {
        Text(WorkshopError.shape.localizedDescription)
      } else if let indices = visibleIndices {
        if !onlyMissing { navigation }
        GeometryReader { geo in
          let wide = geo.size.width >= 430
          let count = geo.size.width >= 655 && indices.count > 4 ? 3 : (wide ? 2 : 1)
          let columns = Array(repeating: GridItem(.flexible(), spacing: 16), count: count)
          let height =
            count == 3
            ? min(186, geo.size.width / 6)
            : (wide ? min(268, max(105, (geo.size.height - 86) / 2)) : 148)
          ScrollView {
            LazyVGrid(columns: columns, spacing: 18) {
              ForEach(indices, id: \.self) { index in
                cell(items[index], index: index, height: height)
              }
            }.padding(2)
          }.id(part)
        }
        Divider()
        ViewThatFits(in: .horizontal) {
          HStack { actions(indices) }
          VStack(alignment: .leading, spacing: 8) { actions(indices) }
        }
      } else {
        ProgressView("Открываю иллюстрации…").frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }.padding(20)
      .task {
        guard let layout = draft.drawingSchedule(in: book),
          draft.valid(draft.directions, for: layout.numbers)
        else {
          invalid = true
          return
        }
        schedule = layout
        items = draft.directions.sorted { $0.chapter < $1.chapter }
        groups = Dictionary(grouping: items.indices) {
          layout.anchors[items[$0].chapter]?.chapter ?? 0
        }
        sections = GalleryIndex(book: book, chapters: groups.keys.sorted().map { $0 - 1 }).parts
        if groups[part] == nil { part = groups.keys.min() ?? 0 }
      }
  }
  @ViewBuilder private var heading: some View {
    Text("Иллюстрации").font(.system(.largeTitle, design: .serif).bold())
    Text("\(draft.finishedCount)").foregroundStyle(.secondary)
    if let gaps = draft.gaps, !gaps.isEmpty {
      Button(onlyMissing ? "Все сцены" : "Нужен рисунок · \(gaps.count)") {
        onlyMissing.toggle()
      }.buttonStyle(.bordered).buttonBorderShape(.capsule)
    }
    Spacer(minLength: 0)
    Button("Герои · \(draft.actors.count)", systemImage: "person.2", action: heroes)
      .buttonStyle(.bordered).buttonBorderShape(.capsule)
  }
  private var navigation: some View {
    let keys = groups.keys.sorted()
    let label = synthetic ? "Часть" : "Глава"
    return ViewThatFits(in: .horizontal) {
      if let current = section, let index = sections.firstIndex(where: { $0.id == current.id }) {
        HStack {
          Button {
            switchSection(index - 1)
          } label: {
            Image(systemName: "chevron.left")
          }
          .disabled(index == 0).accessibilityLabel("Предыдущая часть")
          Picker(
            "Часть",
            selection: Binding(
              get: { current.id },
              set: { id in
                if let next = sections.firstIndex(where: { $0.id == id }) { switchSection(next) }
              })
          ) {
            ForEach(sections) { section in Text(ChapterHeading.part(section.title)).tag(section.id)
            }
          }.labelsHidden().pickerStyle(.menu)
          Button {
            switchSection(index + 1)
          } label: {
            Image(systemName: "chevron.right")
          }
          .disabled(index + 1 == sections.count).accessibilityLabel("Следующая часть")
          Picker(
            "Глава",
            selection: Binding(
              get: { allChapters ? 0 : part },
              set: { value in
                allChapters = value == 0
                if value != 0 { part = value }
              })
          ) {
            Text("Все главы · \(current.chapters.count)").tag(0)
            ForEach(current.chapters, id: \.self) { i in
              Text(book.chapters[i].label(at: i)).tag(i + 1)
            }
          }.labelsHidden().pickerStyle(.menu)
        }
      } else if keys.count <= 12 {
        HStack(spacing: 6) {
          Text(label).font(.headline).padding(.trailing, 5)
          ForEach(keys, id: \.self) { key in
            Button {
              part = key
            } label: {
              Text("\(key)").font(.subheadline.weight(.medium)).foregroundStyle(
                key == part ? Color.white : .primary
              )
              .frame(minWidth: 34, minHeight: 34).background(
                key == part ? Color.pink : .secondary.opacity(0.09), in: Capsule())
            }.buttonStyle(.plain).accessibilityLabel("\(label) \(key)")
              .accessibilityAddTraits(key == part ? .isSelected : [])
          }
        }.fixedSize()
      }
      Picker(
        label,
        selection: Binding(
          get: { part },
          set: {
            part = $0
            allChapters = false
          })
      ) {
        ForEach(keys, id: \.self) { i in
          Text(
            synthetic ? "Часть \(i)" : book.chapters[i - 1].label(at: i - 1, includingPart: true)
          ).tag(i)
        }
      }.pickerStyle(.menu)
    }
  }
  private func switchSection(_ index: Int) {
    guard sections.indices.contains(index), let first = sections[index].chapters.first else {
      return
    }
    part = first + 1
    allChapters = true
  }
  @ViewBuilder private func actions(_ indices: [Int]) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(
        (onlyMissing
          ? "По всей книге"
          : (synthetic || (allChapters && section != nil) ? "В части" : "В главе"))
          + " · \(indices.count)    На полке · \(art.published?.scenes.count ?? 0)"
      ).font(
        .subheadline.weight(.medium))
      if let report = draft.artworkReport {
        Menu("Отчёт о рисунках") { Text(report) }.font(.caption)
      }
    }
    Spacer(minLength: 0)
    if let publish {
      Button(
        draft.gaps?.isEmpty == false
          ? "Собрать готовые · \(draft.finishedCount)" : "Собрать издание", action: publish
      )
      .buttonStyle(.bordered).buttonBorderShape(.capsule).disabled(draft.finishedCount == 0)
      Button("Дорисовать", systemImage: "plus") {
        if let i = indices.first(where: { draft.gaps?.contains(items[$0].chapter) == true })
          ?? indices.first
        {
          choose(items[i].chapter, true)
        }
      }
      .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
    }
  }
  private func cell(_ item: Direction, index: Int, height: CGFloat) -> some View {
    Button {
      choose(item.chapter, false)
    } label: {
      VStack(alignment: .leading, spacing: 7) {
        ZStack {
          RoundedRectangle(cornerRadius: 14).fill(Color(red: 0.986, green: 0.975, blue: 0.953))
          if draft.gaps?.contains(item.chapter) == true {
            VStack(spacing: 6) {
              Label("Нужен рисунок", systemImage: "pencil.and.outline").font(.subheadline.bold())
              Text(item.caption).font(.caption).foregroundStyle(.secondary).lineLimit(4)
            }.padding(10)
          } else if let image = thumbnails[item.chapter] {
            Image(uiImage: image).resizable().scaledToFit().padding(7).blendMode(.multiply)
          } else if failed.contains(item.chapter) {
            Image(systemName: "photo.badge.exclamationmark")
          } else {
            ProgressView()
          }
        }.frame(height: height)
        HStack {
          if let chapter = schedule?.anchors[item.chapter]?.chapter, section != nil && allChapters {
            Text(book.chapters[chapter - 1].label(at: chapter - 1)).font(.caption).foregroundStyle(
              .secondary)
          } else {
            Text("\(index+1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
          }
          Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
          Spacer()
          Image(systemName: publish == nil ? "arrow.up.left.and.arrow.down.right" : "pencil")
            .foregroundStyle(.secondary)
        }
      }.contentShape(Rectangle())
    }.buttonStyle(.plain)
      .task(id: item.chapter) {
        guard draft.gaps?.contains(item.chapter) != true, thumbnails[item.chapter] == nil else {
          return
        }
        let image = await renderer.thumbnail(
          item, art: art, draft: draft, book: book, schedule: schedule)
        guard !Task.isCancelled else { return }
        if let image {
          thumbnails[item.chapter] = UIImage(cgImage: image)
        } else {
          failed.insert(item.chapter)
        }
      }
  }
}

private struct StoryboardReview: View {
  @Binding var board: Storyboard
  let actors: [Actor]
  let book: Novel
  let canDraw: Bool
  let cancel: () -> Void
  let draw: () -> Void
  @State private var selected = 0
  @State private var layout: IllustrationSchedule?
  @State private var confirmDiscard = false

  private func location(_ item: Direction) -> String {
    guard let anchor = layout?.anchors[item.chapter],
      book.chapters.indices.contains(anchor.chapter - 1)
    else { return "№ \(item.chapter)" }
    let chapter = book.chapters[anchor.chapter - 1]
    return chapter.label(at: anchor.chapter - 1, includingPart: true)
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Раскадровка").font(.title2.bold())
        Text("\(board.scenes.count)").foregroundStyle(.secondary)
        Spacer()
        Button("Отменить план", role: .destructive) { confirmDiscard = true }
          .confirmationDialog(
            "Отменить раскадровку? Готовые рисунки сохранятся.",
            isPresented: $confirmDiscard, titleVisibility: .visible
          ) {
            Button("Отменить план", role: .destructive, action: cancel)
          }
      }.padding()
      Divider()
      GeometryReader { geometry in
        HStack(spacing: 0) {
          if geometry.size.width >= 690 {
            List(board.scenes.indices, id: \.self) { i in
              Button {
                selected = i
              } label: {
                VStack(alignment: .leading, spacing: 4) {
                  Text("\(i + 1) · \(location(board.scenes[i]))").font(.caption).foregroundStyle(
                    .secondary)
                  Text(board.scenes[i].title).lineLimit(2).font(.headline)
                }.padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading)
                  .contentShape(Rectangle())
              }.buttonStyle(.plain)
                .listRowBackground(selected == i ? Color.accentColor.opacity(0.12) : Color.clear)
            }.listStyle(.plain).frame(width: min(310, geometry.size.width * 0.34))
            Divider()
          }
          if board.scenes.indices.contains(selected) {
            ScrollView {
              editor($board.scenes[selected]).padding(20).frame(maxWidth: 760)
            }.id(selected)
          }
        }
      }
      Divider()
      ViewThatFits {
        HStack {
          steps
          Spacer()
          estimate
          drawButton
        }
        VStack {
          HStack {
            steps
            Spacer()
            drawButton
          }
          estimate
        }
      }.padding()
    }
    .task {
      let selection = board.selection
      let positions = board.positions
      guard selection.valid(for: book) else { return }
      layout = await Task.detached {
        IllustrationSchedule(book, selection: selection, positions: positions)
      }.value
    }
  }

  private var steps: some View {
    HStack {
      Button {
        selected -= 1
      } label: {
        Image(systemName: "chevron.left")
      }.disabled(selected == 0)
      Text("\(selected + 1) из \(board.scenes.count)").monospacedDigit()
      Button {
        selected += 1
      } label: {
        Image(systemName: "chevron.right")
      }
      .disabled(selected + 1 >= board.scenes.count)
    }
  }

  private var estimate: some View {
    let extra = (board.additions.count + 5) / 6
    return Text(
      "Листов со сценами · \((board.scenes.count + 1) / 2)"
        + (extra == 0 ? "" : "   Портретных · \(extra)")
    ).font(.footnote).foregroundStyle(.secondary)
  }

  private var drawButton: some View {
    Button("Утвердить и рисовать", action: draw).buttonStyle(.borderedProminent)
      .disabled(!canDraw || layout == nil)
  }

  private func editor(_ item: Binding<Direction>) -> some View {
    let scene = item.wrappedValue
    let cast = actors + board.additions
    return VStack(alignment: .leading, spacing: 14) {
      Text(location(scene)).font(.subheadline).foregroundStyle(.secondary)
      if !board.additions.isEmpty {
        Text("Новые герои · " + board.additions.map(\.name).joined(separator: ", "))
          .font(.footnote).foregroundStyle(.secondary)
      }
      TextField("Название сцены", text: item.title).font(.title2.bold())
      if let input = layout?.input, input.chapters.indices.contains(scene.chapter - 1) {
        DisclosureGroup("Отрывок из книги") {
          Text(input.chapters[scene.chapter - 1].text).font(.system(.body, design: .serif))
            .textSelection(.enabled).padding(.vertical, 8)
        }
      }
      Label(
        scene.actors.compactMap { i in
          cast.indices.contains(i)
            ? cast[i].name + (i >= actors.count ? " (новый образ)" : "") : nil
        }.joined(separator: ", "), systemImage: "person.2")
      field("Что происходит", text: item.caption)
      if let staging = Binding(item.staging) {
        field("Настроение", text: staging.mood)
        field("Поза, жест и взгляд", text: staging.gesture)
        field("Свет и палитра", text: staging.palette)
      }
      Text(
        "Проверьте весь план. После утверждения Codex получит отрывки, правки и образы героев и нарисует все сцены из списка."
      )
      .font(.footnote).foregroundStyle(.secondary)
    }.textFieldStyle(.roundedBorder)
  }

  private func field(_ title: String, text: Binding<String>) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.subheadline.bold())
      TextField(title, text: text, axis: .vertical).lineLimit(2...6)
    }
  }
}
