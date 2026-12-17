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
          if !model.plates.isEmpty { Text("Галерея").tag(Section.scenes) }
          Text("Закладки · \(model.bookmarks.count)").tag(Section.marks)
        }.pickerStyle(.segmented).padding(.horizontal)
        if section == .scenes {
          if !model.pictures.isEmpty && !model.scenes.isEmpty {
            Picker("Иллюстрации", selection: $model.useOriginals) {
              Text("Театр · \(model.scenes.count)").tag(false)
              Text("Оригиналы · \(model.book.pictures.count)").tag(true)
            }.pickerStyle(.segmented).padding(.horizontal)
          }
          if model.useOriginals {
            OriginalGallery(book: model.book, focus: model.place.chapter) { i in
              navigate(model.book.pictures[i].place(in: model.book))
            }
          } else {
            Gallery(model: model, select: navigate)
          }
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
                  Text(part.isEmpty ? "Содержание" : ChapterHeading.part(part)).font(
                    .custom("Georgia", size: 19))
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
      .toolbarBackground(Color.white, for: .navigationBar)
      .toolbarBackground(.visible, for: .navigationBar)
      .toolbarColorScheme(.light, for: .navigationBar)
      .toolbar { Button("Готово") { dismiss() } }
      .onAppear { open.insert(model.current?.part ?? parts.first ?? "") }
    }
  }
  private func description(for target: Place, marked: Bool) -> (title: String, preview: String) {
    let chapter = model.book.chapters[target.chapter]
    let heading = chapter.label(at: target.chapter, includingPart: marked)
    let string = chapter.text as NSString
    let start = min(string.length, max(0, target.textOffset - chapter.title.utf16.count - 1))
    return (heading, String(string.substring(from: start).prefix(90)))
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
          if model.scenes[.start(target.chapter)] != nil { Image(systemName: "theatermasks") }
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
              if let image = Repertory.portrait(
                i, in: Edition.resource("cast.png").deletingLastPathComponent())
              {
                Image(uiImage: UIImage(cgImage: image)).resizable().scaledToFill().frame(
                  width: 136, height: 155
                )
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
}

// Only the fitted artwork is scrollable. Letterboxing belongs to the viewport.
final class IllustrationViewer: UIScrollView, UIScrollViewDelegate {
  let art: UIView
  private let naturalSize: CGSize
  private var viewport = CGSize.zero
  private var pendingPinch: (CGFloat, CGPoint)?
  var focus = CGPoint(x: 0.5, y: 0.5)

  init(art: UIView, size: CGSize) {
    self.art = art
    naturalSize = size
    super.init(frame: .zero)
    contentInsetAdjustmentBehavior = .never
    showsHorizontalScrollIndicator = false
    showsVerticalScrollIndicator = false
    maximumZoomScale = 4
    bouncesZoom = false
    delegate = self
    addSubview(art)
    let double = UITapGestureRecognizer(target: self, action: #selector(doubleTap(_:)))
    double.numberOfTapsRequired = 2
    addGestureRecognizer(double)
  }
  required init?(coder: NSCoder) { fatalError("No storyboard") }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window != nil, let (scale, point) = pendingPinch { magnify(scale, at: point) }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard bounds.size != viewport, bounds.width > 0, bounds.height > 0 else { return }
    viewport = bounds.size
    zoomScale = 1
    let fit = min(viewport.width / naturalSize.width, viewport.height / naturalSize.height)
    art.frame = CGRect(x: 0, y: 0, width: naturalSize.width * fit, height: naturalSize.height * fit)
    contentSize = art.bounds.size
    contentOffset = .zero
    centerArt()
    if let (scale, point) = pendingPinch { magnify(scale, at: point) }
  }

  func viewForZooming(in scrollView: UIScrollView) -> UIView? { art }
  func scrollViewDidZoom(_ scrollView: UIScrollView) { centerArt() }

  private func centerArt() {
    art.center = CGPoint(
      x: max(viewport.width, art.frame.width) / 2,
      y: max(viewport.height, art.frame.height) / 2)
  }

  // Continue the same two-finger gesture that opened the viewer on the page.
  func magnify(_ scale: CGFloat, at windowPoint: CGPoint) {
    guard viewport != .zero, window != nil else {
      pendingPinch = (scale, windowPoint)
      return
    }
    pendingPinch = nil
    let point = convert(windowPoint, from: nil)
    let x = point.x - bounds.minX
    let y = point.y - bounds.minY
    zoomScale = min(maximumZoomScale, max(minimumZoomScale, scale))
    let size = art.frame.size
    contentOffset = CGPoint(
      x: max(0, min(size.width - viewport.width, size.width * focus.x - x)),
      y: max(0, min(size.height - viewport.height, size.height * focus.y - y)))
  }

  @objc private func doubleTap(_ tap: UITapGestureRecognizer) {
    let animate = !UIAccessibility.isReduceMotionEnabled
    if zoomScale > 1 {
      setZoomScale(1, animated: animate)
    } else {
      let point = tap.location(in: art)
      let w = viewport.width / 2, h = viewport.height / 2
      zoom(to: CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h),
           animated: animate)
    }
  }
}

private struct ZoomSurface: UIViewRepresentable {
  let viewer: IllustrationViewer
  func makeUIView(context: Context) -> IllustrationViewer { viewer }
  func updateUIView(_ view: IllustrationViewer, context: Context) {}
  static func dismantleUIView(_ view: IllustrationViewer, coordinator: ()) {
    (view.art as? Stage)?.stop()
  }
}

struct LargeScene: View {
  let viewer: IllustrationViewer
  let close: () -> Void
  @Environment(\.accessibilityReduceMotion) var reduce
  var body: some View {
    VStack(spacing: 0) {
      HStack {
        if !reduce, let stage = viewer.art as? Stage {
          Button("Повторить") {
            viewer.zoomScale = 1
            stage.setCue(0, reduced: false)
            stage.setCue(1, reduced: false)
          }
        }
        Spacer()
        Button("Готово", action: close).keyboardShortcut(.cancelAction)
      }.padding(.horizontal).frame(height: 44)
      ZoomSurface(viewer: viewer)
    }.background(Color.paper.ignoresSafeArea()).tint(.wine)
      .accessibilityAction(.escape, close)
  }
}

private struct GroupedGallery<Cell: View>: View {
  let book: Novel
  let index: GalleryIndex
  let columns: [GridItem]
  let focus: Int?
  let cell: (Int) -> Cell
  @State private var part: Int
  @State private var chapter: Int?
  let synthetic: Bool

  init(
    book: Novel, chapters: [Int], columns: [GridItem], focus: Int?,
    @ViewBuilder cell: @escaping (Int) -> Cell
  ) {
    let index = GalleryIndex(book: book, chapters: chapters)
    self.index = index
    self.book = book
    self.columns = columns
    self.cell = cell
    self.focus = focus
    synthetic =
      book.chapters.first?.title == "Сцена 1"
      && book.chapters.last?.title == "Сцена \(book.chapters.count)"
    let target = focus.flatMap { chapters.indices.contains($0) ? chapters[$0] : nil }
    _part = State(initialValue: index.parts.firstIndex { $0.chapters.contains(target ?? -1) } ?? 0)
  }

  private func title(_ i: Int) -> String {
    return synthetic ? "Часть \(i + 1)" : book.chapters[i].label(at: i)
  }

  var body: some View {
    if index.parts.indices.contains(part) {
      let group = index.parts[part]
      VStack(spacing: 6) {
        if index.parts.count > 1 || group.chapters.count > 1 {
          ViewThatFits(in: .horizontal) {
            HStack { controls(group) }.fixedSize()
            VStack(spacing: 4) { controls(group) }
          }.padding(.horizontal, 12).padding(.vertical, 4)
          Divider()
        }
        ScrollViewReader { proxy in
          ScrollView {
            LazyVGrid(columns: columns, spacing: 0) {
              if let chapter {
                cells(index.items[chapter] ?? [])
              } else if group.chapters.contains(where: { (index.items[$0]?.count ?? 0) > 1 }) {
                ForEach(group.chapters, id: \.self) { i in
                  let items = index.items[i] ?? []
                  Section {
                    cells(items)
                  } header: {
                    HStack {
                      Text(title(i)).font(.system(.title3, design: .serif).bold())
                      Text("\(items.count)").foregroundStyle(.secondary)
                      Spacer()
                    }.padding(.top, 16).accessibilityAddTraits(.isHeader)
                  }
                }
              } else {
                cells(group.chapters.flatMap { index.items[$0] ?? [] })
              }
            }.padding(.horizontal, 18)
            Ornament().foregroundStyle(Color.brass).padding(.vertical, 12)
          }.id(chapter ?? -group.id - 1)
            .onAppear { if let focus { proxy.scrollTo(focus, anchor: .center) } }
        }
      }
    }
  }

  private func cells(_ items: [Int]) -> some View {
    ForEach(items, id: \.self) { i in cell(i).id(i) }
  }

  @ViewBuilder private func controls(_ group: GalleryIndex.Part) -> some View {
    if index.parts.count > 1 {
      HStack(spacing: 8) {
        Button {
          chapter = nil
          part -= 1
        } label: {
          Image(systemName: "chevron.left").frame(width: 28, height: 28)
        }.disabled(part == 0).accessibilityLabel("Предыдущая часть")
        Picker(
          "Часть",
          selection: Binding(
            get: { part },
            set: {
              chapter = nil
              part = $0
            })
        ) {
          ForEach(index.parts.indices, id: \.self) { i in
            Text(ChapterHeading.part(index.parts[i].title)).tag(i)
          }
        }.labelsHidden().pickerStyle(.menu).lineLimit(1)
        Button {
          chapter = nil
          part += 1
        } label: {
          Image(systemName: "chevron.right").frame(width: 28, height: 28)
        }.disabled(part + 1 >= index.parts.count).accessibilityLabel("Следующая часть")
      }.buttonStyle(.plain).padding(.horizontal, 6).background(
        Color.secondary.opacity(0.08), in: Capsule())
    }
    if group.chapters.count > 1 {
      Picker(synthetic ? "Часть" : "Глава", selection: $chapter) {
        Text((synthetic ? "Все части" : "Все главы") + " · \(group.chapters.count)").tag(Int?.none)
        ForEach(group.chapters, id: \.self) { i in
          Text(title(i)).tag(Optional(i))
        }
      }.labelsHidden().pickerStyle(.menu).lineLimit(1)
    }
  }
}

struct OriginalGallery: View {
  let book: Novel
  let focus: Int?
  let select: (Int) -> Void
  var body: some View {
    GroupedGallery(
      book: book, chapters: book.pictures.map(\.chapter),
      columns: [GridItem(.adaptive(minimum: 155), spacing: 14)],
      focus: book.pictures.firstIndex { $0.chapter == focus }
    ) { i in
      Button {
        select(i)
      } label: {
        VStack {
          OriginalThumbnail(book: book, index: i, width: 420).frame(height: 155)
          Text("Рис. \(i+1) · " + book.chapters[book.pictures[i].chapter].displayTitle).font(
            .caption
          )
          .lineLimit(1)
        }.padding(.vertical, 10)
      }.buttonStyle(.plain)
    }
  }
}

struct Gallery: View {
  @ObservedObject var model: Reading
  var focus: Place? = nil
  let select: (Place) -> Void
  var body: some View {
    GeometryReader { geo in
      let wide = geo.size.width >= 640
      let columns = wide ? min(3, max(2, Int(geo.size.width / 300))) : 1
      let places = model.scenes.keys.sorted()
      let position = focus ?? model.place
      let target =
        places.lastIndex { $0.chapter == position.chapter && $0 <= position }
        ?? places.firstIndex { $0.chapter == position.chapter }
      GroupedGallery(
        book: model.book, chapters: places.map(\.chapter),
        columns: Array(repeating: GridItem(.flexible(), spacing: 18), count: columns),
        focus: target
      ) { i in
        let index = places[i]
        if let scene = model.scenes[index] {
          let chapter = model.book.chapters[index.chapter]
          let current = (focus ?? model.place) == index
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
                  Image(uiImage: thumbnail).resizable().scaledToFit().blendMode(.multiply)
                } else {
                  Image(systemName: "theatermasks").font(.largeTitle)
                }
              }
              .aspectRatio(Stage.canvas.width / Stage.canvas.height, contentMode: .fit)
              .frame(width: vertical ? nil : geo.size.width * 0.47)
              .accessibilityHidden(true)
              VStack(alignment: vertical ? .center : .leading, spacing: 6) {
                Text("Рис. \(scene.plateNumber)  ·  \(chapter.displayTitle.uppercased())")
                  .font(.system(size: 11, weight: .medium)).tracking(0.8)
                  .foregroundStyle(Color.wine)
                Text(scene.title ?? chapter.displayTitle)
                  .font(.custom("Georgia", size: 21)).foregroundStyle(Color.ink)
                  .multilineTextAlignment(vertical ? .center : .leading)
                  .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                  if current {
                    Text("Открыто")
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
          .accessibilityHint(scene.caption)
          .accessibilityAddTraits(current ? .isSelected : [])
          .overlay(alignment: .bottom) {
            Rectangle().fill(Color.brass.opacity(0.45)).frame(height: 0.6)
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
