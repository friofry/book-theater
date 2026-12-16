import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

enum Edition {
  static func resource(_ name: String) -> URL {
    Bundle.main.resourceURL!.appendingPathComponent("Book").appendingPathComponent(name)
  }
  static func read<T: Decodable>(_ name: String, as type: T.Type) -> T? {
    guard let data = try? Data(contentsOf: resource(name)) else { return nil }
    return try? JSONDecoder().decode(type, from: data)
  }
  static let library = URL.documentsDirectory.appendingPathComponent("Books", isDirectory: true)
  static func url(_ key: String) -> URL {
    key == "anna" ? resource("anna.epub") : library.appendingPathComponent(key + ".epub")
  }
  static func load(_ key: String) async throws -> Novel {
    try await Task.detached(priority: .userInitiated) {
      try Novel.load(url(key))
    }.value
  }
  static func install(_ file: URL) async throws -> String {
    try await Task.detached(priority: .userInitiated) {
      let permission = file.startAccessingSecurityScopedResource()
      defer { if permission { file.stopAccessingSecurityScopedResource() } }
      _ = try Novel.load(file)
      let data = try Data(contentsOf: file, options: .mappedIfSafe)
      let key = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
      if FileManager.default.contentsEqual(atPath: url("anna").path, andPath: file.path) {
        return "anna"
      }
      try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
      try data.write(to: url(key), options: .atomic)
      return key
    }.value
  }
}

@MainActor
final class Reading: ObservableObject {
  let book: Novel
  let key: String
  var scenes: [Int: Illustration] = [:]
  private var cache = NSCache<NSString, UIImage>()
  private var lastScene: (chapter: Int, cards: [CardPrint])?
  weak var turns: TurnController?
  @Published private(set) var place: Place
  @Published var fontSize: CGFloat {
    didSet { UserDefaults.standard.set(Double(fontSize), forKey: "font") }
  }
  @Published private(set) var bookmarks: [Place]
  @Published var pageNumber = 1
  @Published var total = 1
  var current: Chapter? { place.chapter < 0 ? nil : book.chapters[place.chapter] }
  var onLast: Bool { place.chapter == book.chapters.count - 1 && pageNumber == total }

  init(_ book: Novel, key: String) {
    self.book = book
    self.key = key
    let prefs = UserDefaults.standard
    fontSize = CGFloat(prefs.object(forKey: "font") as? Double ?? 19)
    place =
      prefs.data(forKey: key + ".place").flatMap { try? JSONDecoder().decode(Place.self, from: $0) }
      ?? .cover
    bookmarks =
      prefs.data(forKey: key + ".marks").flatMap {
        try? JSONDecoder().decode([Place].self, from: $0)
      } ?? []
    cache.countLimit = 24
    for scene in book.theater?.scenes ?? [] {
      scenes[scene.chapter - 1] = scene
    }
  }

  func cards(for scene: Illustration) -> [CardPrint]? {
    guard let theater = book.theater else { return nil }
    if let lastScene, lastScene.chapter == scene.chapter { return lastScene.cards }
    guard let cards = try? CardPrint.pieces(scene, load: theater.data) else { return nil }
    lastScene = (scene.chapter, cards)
    return cards
  }

  func thumbnail(for scene: Illustration) -> UIImage? {
    let key = String(scene.chapter) as NSString
    if let saved = cache.object(forKey: key) { return saved }
    guard let cards = cards(for: scene),
      let preview = try? CardPrint.preview(cards, width: 800)
    else { return nil }
    let thumbnail = UIImage(cgImage: preview)
    cache.setObject(thumbnail, forKey: key)
    return thumbnail
  }
  func record(_ point: Place, page: Int, total: Int) {
    place = point
    self.pageNumber = page
    self.total = total
    UserDefaults.standard.set(try? JSONEncoder().encode(point), forKey: key + ".place")
  }
  var marked: Place? {
    bookmarks.first { (turns?.layout.order.resolve($0) ?? $0) == place }
  }
  func toggleMark() {
    if let marked {
      bookmarks.removeAll { $0 == marked }
    } else {
      bookmarks.append(place)
      bookmarks.sort()
    }
    UserDefaults.standard.set(try? JSONEncoder().encode(bookmarks), forKey: key + ".marks")
  }
}

@main
struct PaperTheatreApp: App {
  var body: some SwiftUI.Scene {
    WindowGroup { Library().preferredColorScheme(.light) }
  }
}

private struct BookFile: FileDocument {
  static let epub = UTType(filenameExtension: "epub") ?? .data
  static var readableContentTypes: [UTType] { [epub] }
  let data: Data
  init(url: URL) throws { data = try Data(contentsOf: url, options: .mappedIfSafe) }
  init(configuration: ReadConfiguration) throws {
    guard let bytes = configuration.file.regularFileContents else { throw BookError.invalid }
    data = bytes
  }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
}

struct Library: View {
  @AppStorage("current") private var key = "anna"
  @AppStorage("books") private var titlesData = Data()
  @State private var model: Reading?
  @State private var pick = false
  @State private var exportFile: BookFile?
  @State private var exporting = false
  @State private var library = false
  @State private var errorText = ""
  private var titles: [String: String] {
    (try? JSONDecoder().decode([String: String].self, from: titlesData)) ?? [
      "anna": "Анна Каренина"
    ]
  }
  var body: some View {
    ZStack {
      Color.paper.ignoresSafeArea()
      if let model {
        ReaderView(model: model, library: $library).id(model.key)
      } else {
        ProgressView("Открываем книгу…")
      }
    }
    .task(id: key) {
      do {
        let requested = key
        let book = try await Edition.load(requested)
        guard !Task.isCancelled else { return }
        var updated = titles
        updated[requested] = book.title
        titlesData = (try? JSONEncoder().encode(updated)) ?? Data()
        model = Reading(book, key: requested)
      } catch {
        errorText = error.localizedDescription
        if key != "anna" { key = "anna" }
      }
    }
    .confirmationDialog("Библиотека", isPresented: $library, titleVisibility: .visible) {
      ForEach(titles.keys.sorted(), id: \.self) { id in
        Button(titles[id] ?? id) {
          if key != id {
            model = nil
            key = id
          }
        }
      }
      Button("Открыть EPUB…") { pick = true }
      if model?.book.theater != nil {
        Button("Сохранить EPUB с иллюстрациями…") {
          do {
            exportFile = try BookFile(url: Edition.url(key))
            exporting = true
          } catch { errorText = error.localizedDescription }
        }
      }
      Button("Отмена", role: .cancel) {}
    }
    .fileExporter(
      isPresented: $exporting, document: exportFile, contentType: BookFile.epub,
      defaultFilename: model?.book.title
    ) { result in
      exportFile = nil
      if case .failure(let error) = result { errorText = error.localizedDescription }
    }
    .fileImporter(
      isPresented: $pick, allowedContentTypes: [UTType(filenameExtension: "epub") ?? .data]
    ) { result in
      Task {
        do {
          let installed = try await Edition.install(result.get())
          if key != installed {
            model = nil
            key = installed
          }
        } catch { errorText = error.localizedDescription }
      }
    }
    .alert(
      "Книга недоступна",
      isPresented: Binding(get: { !errorText.isEmpty }, set: { if !$0 { errorText = "" } })
    ) {
      Button("Закрыть") {}
    } message: {
      Text(errorText)
    }
    .tint(Color.wine)
  }
}

struct ReaderView: View {
  @ObservedObject var model: Reading
  @Binding var library: Bool
  @State private var contents = false
  @State private var showGallery = false
  @State private var destination: Place?
  @State private var people = false
  @State private var textSize = false
  @State private var expanded = false
  @Environment(\.accessibilityReduceMotion) var reduced
  private var reading: Bool { !contents && !people && !textSize && !expanded && !library }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        control("books.vertical", "Библиотека") { library = true }
        control("list.bullet", "Оглавление") {
          showGallery = false
          contents = true
        }
        if !model.scenes.isEmpty {
          control("photo.on.rectangle", "Галерея иллюстраций") {
            showGallery = true
            contents = true
          }
        }
        Spacer(minLength: 0)
        Text(model.book.title).font(.custom("Georgia", size: 16)).lineLimit(1).minimumScaleFactor(
          0.75)
        Spacer(minLength: 0)
        if model.key == "anna" {
          control("person.2", "Герои") { people = true }
        }
        control("textformat.size", "Размер шрифта") { textSize = true }
          .popover(isPresented: $textSize) {
            Stepper("Текст · \(Int(model.fontSize)) пт", value: $model.fontSize, in: 15...30)
              .frame(width: 230).padding().presentationCompactAdaptation(.popover)
          }
        control(model.marked == nil ? "bookmark" : "bookmark.fill", "Закладка") {
          model.toggleMark()
        }
      }.padding(.horizontal, 5)
      Divider()
      GeometryReader { geometry in
        if geometry.size.width > 120 && geometry.size.height > 90 {
          CurlReader(model: model, size: geometry.size, keysEnabled: reading)
            .id("\(geometry.size)-\(model.fontSize)-\(reduced)")
        }
      }
      Divider()
      HStack(spacing: 4) {
        control("chevron.left", "Назад") { model.turns?.step(false) }
          .disabled(!reading || model.place == .cover)
        Spacer(minLength: 0)
        if model.place == .cover {
          Button("Открыть книгу") { model.turns?.step(true) }
            .font(.custom("Georgia", size: 17))
        } else if model.place.isPlate {
          if !reduced {
            Button {
              model.turns?.replay()
            } label: {
              Label("Повторить", systemImage: "arrow.counterclockwise")
            }.font(.subheadline)
          }
          control("arrow.up.left.and.arrow.down.right", "Увеличить") { expanded = true }
        } else if let chapter = model.current {
          Button {
            showGallery = false
            contents = true
          } label: {
            VStack(spacing: 2) {
              Text([chapter.part, chapter.title].filter { !$0.isEmpty }.joined(separator: " · "))
                .lineLimit(1)
              Text("\(model.pageNumber) / \(model.total)").monospacedDigit().foregroundStyle(
                .secondary)
            }.font(.caption)
          }
        }
        Spacer(minLength: 0)
        control("chevron.right", "Вперёд") { model.turns?.step(true) }
          .disabled(!reading || model.onLast)
      }.padding(.horizontal, 10).frame(height: 48)
    }
    .foregroundStyle(Color.ink).background(Color.paper)
    .sheet(
      isPresented: $contents,
      onDismiss: {
        if let destination {
          self.destination = nil
          model.turns?.go(destination)
        }
      }
    ) {
      Contents(model: model, gallery: showGallery) { destination = $0 }
    }
    .sheet(isPresented: $people) { Portraits() }
    .fullScreenCover(isPresented: $expanded) {
      if let chapter = model.current, let scene = model.scenes[model.place.chapter],
        let cards = model.cards(for: scene)
      {
        LargeScene(chapter: chapter, scene: scene, cards: cards)
      }
    }
  }
  private func control(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View
  {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 18, weight: .regular)).frame(
        width: 42, height: 44
      ).contentShape(Rectangle())
    }.accessibilityLabel(title)
  }
}
