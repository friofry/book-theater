import SwiftUI

struct Contents: View {
  @ObservedObject var model: Reading
  @Environment(\.dismiss) var dismiss
  private enum Section { case chapters, scenes, marks }
  @State private var section: Section
  let select: (Place) -> Void
  init(model: Reading, gallery: Bool, select: @escaping (Place) -> Void) {
    self.select = select
    self.model = model
    _section = State(initialValue: gallery ? .scenes : .chapters)
  }
  @State private var open: Set<String> = []
  private var parts: [String] {
    var seen = Set<String>()
    return model.book.chapters.map(\.part).filter { seen.insert($0).inserted }
  }
  var body: some View {
    NavigationStack {
      VStack {
        Picker("Раздел", selection: $section) {
          Text("Главы").tag(Section.chapters)
          if !model.scenes.isEmpty { Text("Галерея").tag(Section.scenes) }
          Text("Закладки · \(model.bookmarks.count)").tag(Section.marks)
        }.pickerStyle(.segmented).padding(.horizontal)
        if section == .scenes {
          Gallery(model: model) { navigate(.start($0)) }
        } else {
          List {
            if section == .marks {
              if model.bookmarks.isEmpty {
                Text("Коснитесь закладки на странице, чтобы сохранить место.")
              }
              ForEach(model.bookmarks, id: \.self) { place in row(place, marked: true) }
            } else {
              row(.cover, marked: false)
              ForEach(parts, id: \.self) { part in
                DisclosureGroup(
                  isExpanded: Binding(
                    get: { open.contains(part) },
                    set: { on in
                      if on { open.insert(part) } else { open.remove(part) }
                    })
                ) {
                  ForEach(
                    model.book.chapters.indices.filter { model.book.chapters[$0].part == part },
                    id: \.self
                  ) { index in
                    row(.start(index), marked: false)
                  }
                } label: {
                  Text(part.isEmpty ? "Содержание" : part).font(.custom("Georgia", size: 19))
                }
              }
            }
          }.scrollContentBackground(.hidden)
        }
      }
      .background(Color.paper).navigationTitle(
        section == .scenes ? "Галерея иллюстраций" : "Оглавление"
      )
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { Button("Готово") { dismiss() } }
      .onAppear { open.insert(model.current?.part ?? parts.first ?? "") }
    }
  }
  private func description(for target: Place, marked: Bool) -> (title: String, preview: String) {
    let chapter = model.book.chapters[target.chapter]
    let heading = "\(chapter.part) · \(chapter.title)"
    let string = chapter.text as NSString
    let start = min(string.length, max(0, target.offset - chapter.title.utf16.count - 1))
    return (marked ? heading : chapter.title, String(string.substring(from: start).prefix(90)))
  }

  private func navigate(_ target: Place) {
    select(target)
    dismiss()
  }

  private func row(_ target: Place, marked: Bool) -> some View {
    Button {
      navigate(target)
    } label: {
      HStack {
        if target == .cover {
          Label("Обложка", systemImage: "book.closed")
        } else {
          let label = description(for: target, marked: marked)
          VStack(alignment: .leading, spacing: 5) {
            Text(label.title)
            Text(label.preview).font(.caption).foregroundStyle(.secondary).lineLimit(1)
          }
          Spacer()
          if model.scenes[target.chapter] != nil { Image(systemName: "theatermasks") }
          if model.place.chapter == target.chapter && !marked { Image(systemName: "checkmark") }
        }
      }
    }
  }
}

struct Portraits: View {
  @Environment(\.dismiss) var dismiss
  private let cast = Edition.read("Portraits.json", as: [Portrait].self) ?? []
  var body: some View {
    NavigationStack {
      ScrollView {
        LazyVStack(spacing: 24) {
          ForEach(cast.indices, id: \.self) { i in
            let person = cast[i]
            VStack(spacing: 12) {
              if let image = portrait(i) {
                Image(uiImage: image).resizable().scaledToFill().frame(width: 136, height: 155)
                  .clipShape(Ellipse())
                  .overlay(Ellipse().stroke(Color.brass, lineWidth: 1))
              }
              Text(person.name).font(.custom("Georgia", size: 24))
              HStack {
                ForEach(person.colors, id: \.self) { code in
                  let rgb = Int(code, radix: 16) ?? 0
                  Color(
                    red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                    blue: Double(rgb & 255) / 255
                  )
                  .frame(width: 46, height: 10).clipShape(Capsule())
                }
              }
              Text(person.detail).font(.custom("Georgia", size: 17)).lineSpacing(4)
                .multilineTextAlignment(.center)
              Ornament().foregroundStyle(Color.brass)
            }
          }
        }.frame(maxWidth: 540).padding(22)
      }
      .frame(maxWidth: .infinity).background(Color.paper)
      .navigationTitle("Герои романа")
      .toolbar { Button("Готово") { dismiss() } }
    }
  }
  private func portrait(_ i: Int) -> UIImage? {
    let url = Edition.resource(i < 6 ? "cast.png" : "family.png")
    guard let image = UIImage(contentsOfFile: url.path)?.cgImage else { return nil }
    let w = image.width / 3
    let h = image.height / (i < 6 ? 2 : 1)
    guard
      let crop = image.cropping(
        to: CGRect(x: w * (i % 3), y: i < 6 ? h * (i / 3) : 0, width: w, height: h))
    else { return nil }
    return UIImage(cgImage: crop)
  }
}

struct LargeScene: View {
  let chapter: Chapter
  let scene: Illustration
  let cards: [CardPrint]
  @Environment(\.dismiss) var dismiss
  @Environment(\.accessibilityReduceMotion) var reduce
  @StateObject private var curtain = Curtain()
  @State private var zoom: CGFloat = 1
  @GestureState private var magnification: CGFloat = 1
  var body: some View {
    let scale = max(1, min(4, zoom * magnification))
    VStack {
      HStack {
        if !reduce {
          Button("Повторить") {
            zoom = 1
            curtain.raise()
          }
        }
        Spacer()
        Button("Готово") { dismiss() }
      }.padding(.horizontal).frame(height: 44)
      GeometryReader { geo in
        ScrollView([.vertical, .horizontal], showsIndicators: false) {
          Plate(chapter: chapter, scene: scene, cards: cards, curtain: curtain, expanded: true)
            .frame(width: geo.size.width, height: geo.size.height).scaleEffect(scale)
            .frame(width: geo.size.width * scale, height: geo.size.height * scale)
            .onTapGesture(count: 2) { zoom = zoom > 1 ? 1 : 2 }
        }.defaultScrollAnchor(.center)
          .simultaneousGesture(
            MagnifyGesture().updating($magnification) { value, state, _ in
              state = value.magnification
            }.onEnded { value in zoom = max(1, min(4, zoom * value.magnification)) })
      }
    }.background(Color.paper.ignoresSafeArea()).onAppear { curtain.raise() }
  }
}

private struct Gallery: View {
  @ObservedObject var model: Reading
  let select: (Int) -> Void

  var body: some View {
    GeometryReader { geo in
      let wide = geo.size.width >= 640
      let columns = wide ? min(3, max(2, Int(geo.size.width / 300))) : 1
      ScrollViewReader { proxy in
        ScrollView {
          LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 18), count: columns),
            spacing: 0
          ) {
            ForEach(model.scenes.keys.sorted(), id: \.self) { index in
              if let scene = model.scenes[index] {
                let chapter = model.book.chapters[index]
                let current = model.place == .start(index)
                let vertical = wide || geo.size.width < 360
                Button {
                  select(index)
                } label: {
                  let layout =
                    vertical
                    ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 18))
                  layout {
                    Group {
                      if let thumbnail = model.thumbnail(for: scene) {
                        Image(uiImage: thumbnail).resizable().scaledToFit()
                      } else {
                        Image(systemName: "theatermasks").font(.largeTitle)
                      }
                    }
                    .aspectRatio(Stage.canvas.width / Stage.canvas.height, contentMode: .fit)
                    .frame(width: vertical ? nil : geo.size.width * 0.47)
                    .accessibilityHidden(true)
                    VStack(alignment: vertical ? .center : .leading, spacing: 6) {
                      Text("№ \(scene.chapter)  ·  \(chapter.part.uppercased())")
                        .font(.system(size: 11, weight: .medium)).tracking(0.8)
                        .foregroundStyle(Color.wine)
                      Text(scene.title ?? chapter.title)
                        .font(.custom("Georgia", size: 21)).foregroundStyle(Color.ink)
                        .multilineTextAlignment(vertical ? .center : .leading)
                        .fixedSize(horizontal: false, vertical: true)
                      HStack(spacing: 6) {
                        Text(chapter.title)
                        if current {
                          Image(systemName: "checkmark.circle.fill").font(.caption2)
                            .foregroundStyle(Color.wine).accessibilityLabel("Открыто")
                        }
                      }
                      .font(.custom("Georgia-Italic", size: 15))
                      .foregroundStyle(Color.ink.opacity(0.7))
                    }.frame(maxWidth: .infinity, alignment: vertical ? .center : .leading)
                  }
                  .padding(.horizontal, 6).padding(.vertical, vertical ? 17 : 11)
                  .contentShape(Rectangle())
                }
                .buttonStyle(GalleryButton())
                .id(index)
                .accessibilityHint(scene.caption)
                .accessibilityAddTraits(current ? .isSelected : [])
                .overlay(alignment: .bottom) {
                  Rectangle().fill(Color.brass.opacity(0.45)).frame(height: 0.6)
                }
              }
            }
          }
          .padding(.horizontal, 18)
          Ornament().foregroundStyle(Color.brass).padding(.vertical, 12)
        }
        .onAppear {
          if model.scenes[model.place.chapter] != nil {
            proxy.scrollTo(model.place.chapter, anchor: .center)
          }
        }
      }
    }
  }
}

private struct GalleryButton: ButtonStyle {
  @State private var hover = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .background(Color.brass.opacity(configuration.isPressed ? 0.18 : hover ? 0.09 : 0))
      .onHover { hover = $0 }
  }
}
