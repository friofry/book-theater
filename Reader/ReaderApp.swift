import CryptoKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

#if !targetEnvironment(macCatalyst)
  import MessageUI
#endif

enum Edition {
  static let cleanBook: (base: Flat, data: Data)? = {
    guard let theater = try? Novel.load(resource("anna.epub")).theater,
      let base = theater.scenes.first?.layers.first, let name = base.sheet,
      let data = try? theater.data(name)
    else { return nil }
    return (base, data)
  }()

  static func resource(_ name: String) -> URL {
    Bundle.main.resourceURL!.appendingPathComponent("Book").appendingPathComponent(name)
  }
  static func read<T: Decodable>(_ name: String, as type: T.Type) -> T? {
    guard let data = try? Data(contentsOf: resource(name)) else { return nil }
    return try? JSONDecoder().decode(type, from: data)
  }
  static func publication(_ key: String) -> URL {
    Workshop(key: key).root.appendingPathComponent("published.txt")
  }
  static func published(_ key: String, flat: Bool = false) -> URL? {
    guard let edition = try? String(contentsOf: publication(key), encoding: .utf8),
      let directory = try? Workshop(key: key).folder(edition)
    else { return nil }
    let file = directory.appendingPathComponent(flat ? "Kindle.epub" : "Theatre.epub")
    return FileManager.default.fileExists(atPath: file.path) ? file : nil
  }
  static func url(_ key: String) -> URL {
    published(key) ?? BookFiles.url(key)
  }
  static func load(_ key: String) async throws -> Novel {
    try await Task.detached(priority: .userInitiated) {
      if key == "anna" {
        try Workshop(key: key).importFirstEdition(
          from: resource("anna.epub").deletingLastPathComponent())
      }
      var book = try Novel.load(url(key))
      if published(key) != nil, book.pictures.isEmpty {
        book.pictures = BookFiles.originalPictures(key: key, book: book)
      }
      return book
    }.value
  }
  static func install(_ file: URL) async throws -> ShelfBook {
    let source = resource("anna.epub")
    return try await Task.detached(priority: .userInitiated) {
      try BookFiles.install(file, bundled: source)
    }.value
  }
}

@MainActor
final class Reading: ObservableObject {
  let book: Novel
  let key: String
  var scenes: [Place: Illustration] = [:]
  let pictures: [Place: [BookPicture]]
  @Published var useOriginals: Bool {
    didSet { UserDefaults.standard.set(useOriginals, forKey: key + ".originals") }
  }
  var activePictures: [Place: [BookPicture]] { useOriginals ? pictures : [:] }
  var plates: Set<Place> { useOriginals ? Set(pictures.keys) : Set(scenes.keys) }
  func isAnimated(_ place: Place) -> Bool { !useOriginals && scenes[place] != nil }
  @Published var theme: PageTheme {
    didSet { UserDefaults.standard.set(theme.rawValue, forKey: "reader.theme") }
  }
  @Published var spread: Bool {
    didSet { UserDefaults.standard.set(spread, forKey: "reader.spread") }
  }
  @Published var spacing: CGFloat {
    didSet { UserDefaults.standard.set(Double(spacing), forKey: "reader.spacing") }
  }
  var style: PageStyle { PageStyle(theme: theme, spread: spread, spacing: spacing) }
  private var cache = NSCache<NSString, UIImage>()
  private var lastScene: (chapter: Int, cards: [CardPrint])?
  weak var turns: TurnController?
  @Published private(set) var place: Place
  private let readingID: String
  private(set) var anchor: Place
  @Published private(set) var restoreID = 0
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
    pictures = Dictionary(grouping: book.pictures) { $0.place(in: book) }
    useOriginals =
      !book.pictures.isEmpty && (book.theater == nil || prefs.bool(forKey: key + ".originals"))
    theme = PageTheme(rawValue: prefs.string(forKey: "reader.theme") ?? "") ?? .original
    spread = prefs.object(forKey: "reader.spread") as? Bool ?? true
    spacing = CGFloat(prefs.object(forKey: "reader.spacing") as? Double ?? 0.2)
    fontSize = CGFloat(prefs.object(forKey: "font") as? Double ?? 19)
    readingID = book.readingID
    ReadingHistory.shared.register(key: key, id: readingID)
    let state = ReadingHistory.shared.state(readingID)
    anchor = state.cursor?.point.validated(in: book) ?? .cover
    place = anchor
    bookmarks = state.bookmarks.compactMap { $0.validated(in: book) }
    cache.countLimit = 24
    for scene in book.theater?.scenes ?? [] {
      scenes[scene.place] = scene
    }
  }

  func cards(for scene: Illustration) -> [CardPrint]? {
    guard let theater = book.theater else { return nil }
    if let lastScene, lastScene.chapter == scene.plateNumber { return lastScene.cards }
    let cards: [CardPrint]
    do {
      if scene.hasLegacyBook, let book = Edition.cleanBook {
        cards = try CardPrint.pieces(scene.onCleanPages(book.base), in: self.book) { name in
          if name == book.base.sheet { return book.data }
          return try theater.data(name)
        }
      } else {
        cards = try CardPrint.pieces(scene, in: book, load: theater.data)
      }
    } catch { return nil }
    lastScene = (scene.plateNumber, cards)
    return cards
  }

  func thumbnail(for scene: Illustration) -> UIImage? {
    let key = String(scene.plateNumber) as NSString
    if let saved = cache.object(forKey: key) { return saved }
    // New editions already have a print for each chapter. Older books can
    // still be rendered from their layers if the JPEG is absent or damaged.
    let thumbnail: UIImage
    if !scene.hasLegacyBook, let data = try? book.theater?.data("plate-\(scene.plateNumber).jpg"),
      let source = CGImageSourceCreateWithData(data as CFData, nil),
      CGImageSourceGetType(source) as String? == "public.jpeg",
      let preview = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceThumbnailMaxPixelSize: 640,
        ] as CFDictionary)
    {
      thumbnail = UIImage(cgImage: preview)
    } else if let cards = cards(for: scene),
      let preview = try? CardPrint.preview(cards, width: 800)
    {
      thumbnail = UIImage(cgImage: preview)
    } else {
      return nil
    }
    cache.setObject(thumbnail, forKey: key)
    return thumbnail
  }
  func applyHistory() {
    let state = ReadingHistory.shared.state(readingID)
    let marks = state.bookmarks.compactMap { $0.validated(in: book) }
    if marks != bookmarks { bookmarks = marks }
    guard let target = state.cursor?.point.validated(in: book), target != anchor else { return }
    anchor = target
    place = target
    restoreID += 1
  }

  func record(_ point: Place, page: Int, total: Int, initial: Bool) {
    place = point
    self.pageNumber = page
    self.total = total
    // Reflow and remote restores only resolve the exact anchor to a local page.
    guard !initial else { return }
    anchor = point
    var percent = 0
    if point.chapter >= 0 {
      let fraction = Double(point.chapter) + Double(max(0, page - 1)) / Double(max(1, total))
      let value = Int(100 * fraction / Double(max(1, book.chapters.count)))
      percent = point.chapter == book.chapters.count - 1 && page == total ? 100 : max(1, value)
    }
    ReadingHistory.shared.save(point, percent: percent, id: readingID)
  }
  var marked: Place? {
    bookmarks.first { (turns?.layout.order.resolve($0) ?? $0) == place }
  }
  func toggleMark() {
    let existing = marked
    ReadingHistory.shared.bookmark(existing ?? anchor, removed: existing != nil, id: readingID)
    bookmarks = ReadingHistory.shared.state(readingID).bookmarks.compactMap {
      $0.validated(in: book)
    }
  }
}

private struct SettingsKey: FocusedValueKey {
  typealias Value = Binding<Bool>
}

extension FocusedValues {
  fileprivate var bookSettings: Binding<Bool>? {
    get { self[SettingsKey.self] }
    set { self[SettingsKey.self] = newValue }
  }
}

private struct SettingsCommands: Commands {
  @FocusedValue(\.bookSettings) private var settings
  var body: some Commands {
    CommandGroup(replacing: .appSettings) {
      Button("Настройки…") { settings?.wrappedValue = true }
        .keyboardShortcut(",", modifiers: .command)
        .disabled(settings == nil || settings?.wrappedValue == true)
    }
  }
}

@main
struct PaperTheatreApp: App {
  @StateObject private var cloud = CloudLibrary()
  var body: some SwiftUI.Scene {
    WindowGroup { Library().environmentObject(cloud).preferredColorScheme(.light) }
      .commands { SettingsCommands() }
  }
}

private struct BookFile: FileDocument {
  static let epub = UTType(filenameExtension: "epub") ?? .data
  static var readableContentTypes: [UTType] { [epub] }
  let data: Data
  init(data: Data) { self.data = data }
  init(configuration: ReadConfiguration) throws {
    guard let bytes = configuration.file.regularFileContents else { throw BookError.invalid }
    data = bytes
  }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
}

struct Library: View {
  @EnvironmentObject private var cloud: CloudLibrary
  @Environment(\.scenePhase) private var scenePhase
  @AppStorage("current") private var key = "anna"
  @AppStorage("books") private var titlesData = Data()
  @State private var model: Reading?
  @State private var pick = false
  @State private var exportFile: BookFile?
  @State private var exporting = false
  @State private var exportName = ""
  @AppStorage("kindleRecipient") private var kindleRecipient = ""
  @AppStorage("kindleSender") private var kindleSender = ""
  @AppStorage("kindleUsesGmail") private var gmail = false
  @State private var sending = false
  @State private var kindleSettings = false
  @State private var studioSettings = false
  @State private var kindleNotice = ""
  #if !targetEnvironment(macCatalyst)
    @State private var composer: Kindle.Delivery?
    @State private var attachment = Data()
  #endif

  private var kindleURL: URL {
    Edition.published(key, flat: true) ?? Edition.url(key)
  }

  private func sendToKindle() {
    guard !sending, let model, model.key == key else { return }
    guard Kindle.address(kindleRecipient) != nil else {
      kindleSettings = true
      return
    }
    sending = true
    let source = kindleURL
    let recipient = kindleRecipient
    let title = model.book.title
    Task { @MainActor in
      defer { sending = false }
      do {
        let delivery = try await Task.detached(priority: .userInitiated) {
          try Kindle.Delivery(url: source, title: title, recipient: recipient)
        }.value
        #if targetEnvironment(macCatalyst)
          if gmail {
            guard let account = GmailStore.read() else {
              kindleSettings = true
              return
            }
            try await Gmail.send(delivery, account: account)
            kindleNotice =
              "Gmail принял письмо на \(delivery.recipient). Amazon пока не подтвердил доставку."
            return
          }
          try Kindle.submit(delivery, sender: kindleSender)
          let from = kindleSender.isEmpty ? "учётная запись по умолчанию" : kindleSender
          kindleNotice =
            "Почта приняла книгу для отправки на \(delivery.recipient). Отправитель — \(from). Amazon пока не подтвердил доставку. Если придёт ошибка E014, добавьте отправителя в разрешённые адреса Kindle."
        #else
          guard MFMailComposeViewController.canSendMail() else {
            kindleNotice =
              "Настройте приложение «Почта» или откройте настройки Kindle и выберите «Поделиться EPUB»."
            return
          }
          attachment = try Data(contentsOf: delivery.url, options: .mappedIfSafe)
          composer = delivery
        #endif
      } catch { kindleNotice = error.localizedDescription }
    }
  }

  @State private var errorText = ""
  @State private var preparingExport = false
  private func exportBook(_ url: URL, suffix: String = "", original: Bool = false) {
    guard !preparingExport else { return }
    preparingExport = true
    exportName = (model?.book.title ?? "Книга") + suffix
    Task { @MainActor in
      defer { preparingExport = false }
      do {
        let bytes = try await Task.detached(priority: .userInitiated) {
          try original
            ? Data(contentsOf: url, options: .mappedIfSafe) : NumberedEPUB.data(from: url)
        }.value
        exportFile = BookFile(data: bytes)
        exporting = true
      } catch { errorText = error.localizedDescription }
    }
  }

  private var titles: [String: String] {
    (try? JSONDecoder().decode([String: String].self, from: titlesData)) ?? [
      "anna": "Анна Каренина"
    ]
  }
  @AppStorage("shelf.v1") private var inventory = Data()
  @State private var shelf = true
  @State private var busy = false
  @State private var studio = false
  @State private var studioModel: Reading?
  @State private var revisionPlace: Place?
  @State private var showDraftGallery = false
  @State private var document: ShelfBook?
  @State private var reload = UUID()
  private var books: [ShelfBook] {
    var result = (try? JSONDecoder().decode([ShelfBook].self, from: inventory)) ?? []
    if !result.contains(where: { $0.id == "anna" }) { result.append(.builtin) }
    for (id, title) in titles where !result.contains(where: { $0.id == id }) {
      result.append(ShelfBook(id: id, title: title, author: "", animated: false, chapters: 0))
    }
    #if !targetEnvironment(macCatalyst)
      result += cloud.entries.map(\.item)
    #endif
    return result
  }
  private func catalog(_ item: ShelfBook) {
    guard !item.id.hasPrefix("icloud-") else { return }
    var all = books.filter { $0.id != item.id && !$0.id.hasPrefix("icloud-") }
    all.append(item)
    inventory = (try? JSONEncoder().encode(all)) ?? inventory
    var names = titles
    names[item.id] = item.title
    titlesData = (try? JSONEncoder().encode(names)) ?? titlesData
  }
  private func open(_ id: String, work: Bool = false) {
    busy = true
    Task {
      defer { busy = false }
      do {
        let book = try await Edition.load(id)
        let reading = Reading(book, key: id)
        model = reading
        key = id
        catalog(.local(id, book))
        if work {
          showDraftGallery = Edition.published(id) != nil
          studioModel = reading
          studio = true
        } else {
          shelf = false
        }
      } catch { errorText = error.localizedDescription }
    }
  }
  private func choose(_ item: ShelfBook, _ work: Bool) {
    guard let url = item.external else {
      open(item.id, work: work)
      return
    }
    guard FileManager.default.isReadableFile(atPath: url.path) else {
      errorText = WorkshopError.missing.localizedDescription
      return
    }
    if item.pdf {
      document = item
      return
    }
    add([url], read: true, work: work)
  }
  private func add(_ urls: [URL], read: Bool = false, work: Bool = false) {
    guard !busy else { return }
    busy = true
    Task {
      var one: ShelfBook?
      var failed = [String]()
      for file in urls {
        do {
          let item = try await Edition.install(file)
          catalog(item)
          one = item
        } catch { failed.append(file.lastPathComponent + " — " + error.localizedDescription) }
      }
      busy = false
      if !failed.isEmpty { errorText = failed.joined(separator: "\n") }
      if let item = one, read || (!shelf && urls.count == 1) {
        open(item.id, work: work)
      } else {
        shelf = true
        reload = UUID()
      }
    }
  }
  @ViewBuilder private func exports(_ model: Reading) -> some View {
    if FileManager.default.fileExists(atPath: BookFiles.url(key).path) {
      if model.book.theater == nil {
        Button("EPUB с нумерацией глав") { exportBook(BookFiles.url(key)) }
      }
      Button("Исходный EPUB") {
        exportBook(BookFiles.url(key), suffix: " — оригинал", original: true)
      }
    }
    if model.book.theater != nil {
      Button("EPUB с анимацией") { exportBook(Edition.url(key)) }
      if let flat = Edition.published(key, flat: true) {
        Button("Для Apple Books") {
          let full = flat.deletingLastPathComponent().appendingPathComponent("Books.epub")
          exportBook(
            FileManager.default.isReadableFile(atPath: full.path) ? full : flat,
            suffix: " — иллюстрации")
        }
      }
    }
    Divider()
    Button(sending ? "Отправка в Kindle…" : "Send to Kindle…") { sendToKindle() }.disabled(sending)
    Button("Настройки…") { kindleSettings = true }
    Divider()
    Button("Открыть EPUB…") { pick = true }
  }

  private func publish(_ file: URL, for selected: Reading) {
    do {
      let dir = file.deletingLastPathComponent().lastPathComponent
      try dir.write(to: Edition.publication(selected.key), atomically: true, encoding: .utf8)
      #if targetEnvironment(macCatalyst)
        cloud.refresh(afterPublish: true)
      #endif
      open(selected.key)
    } catch { errorText = error.localizedDescription }
  }
  var body: some View {
    ZStack {
      if studio, let studioModel {
        StudioEntry(
          model: studioModel, revisionPlace: revisionPlace, showGallery: showDraftGallery,
          close: {
            studio = false
            self.studioModel = nil
            revisionPlace = nil
            showDraftGallery = false
          }, done: publish
        )
        .background(Color.white.ignoresSafeArea())
        .sheet(isPresented: $studioSettings) {
          KindleSettings(url: kindleURL, title: studioModel.book.title, saved: $kindleRecipient)
        }
      } else if shelf {
        Shelf(
          books: books, resume: key, busy: busy, select: choose, add: { pick = true },
          settings: { kindleSettings = true }, drop: { add($0) }
        )
        .id(reload)
      } else if let model {
        ReaderView(
          model: model, back: { shelf = true },
          workshop: { place in
            studioModel = model
            revisionPlace = place
            studio = true
          },
          selectStyle: { style in
            do {
              let directory = try Workshop(key: model.key).folder(style.directory)
              let file = directory.appendingPathComponent("Theatre.epub")
              guard FileManager.default.isReadableFile(atPath: file.path) else {
                throw WorkshopError.missing
              }
              model.useOriginals = false
              publish(file, for: model)
            } catch { errorText = error.localizedDescription }
          }, exportActions: { exports(model) }
        ).id(ObjectIdentifier(model))
      }
      if busy && !shelf { ProgressView().padding().background(.regularMaterial, in: Capsule()) }
    }
    .task {
      if model == nil, let book = try? await Edition.load(key), model == nil, !busy {
        model = Reading(book, key: key)
        catalog(.local(key, book))
        #if targetEnvironment(macCatalyst)
          if ProcessInfo.processInfo.arguments.contains("--read") { shelf = false }
          if ProcessInfo.processInfo.arguments.contains("--studio") {
            studioModel = model
            studio = true
          }
          if ProcessInfo.processInfo.arguments.contains("--draft-gallery"),
            Edition.published(key) != nil
          {
            studioModel = model
            showDraftGallery = true
            studio = true
          }
        #endif
      }
      let old = books.filter { $0.chapters == 0 }
      for item in old {
        if let book = try? await Edition.load(item.id) { catalog(.local(item.id, book)) }
      }
    }
    .task(id: books.map(\.id)) {
      // Migrate old local saves and associate all series with the text on the shelf.
      for item in books where !ReadingHistory.shared.registered(item.id) {
        guard !Task.isCancelled else { return }
        let url = Edition.url(item.id)
        if let identity = await Task.detached(
          priority: .utility,
          operation: {
            try? Novel.load(url).readingID
          }
        ).value {
          ReadingHistory.shared.register(key: item.id, id: identity)
        }
      }
      model?.applyHistory()
    }
    .onReceive(NotificationCenter.default.publisher(for: ReadingHistory.edited)) { _ in
      cloud.scheduleHistory()
    }
    .onChange(of: cloud.historyRevision) { _, _ in model?.applyHistory() }
    .onReceive(Timer.publish(every: 12, on: .main, in: .common).autoconnect()) { _ in
      if scenePhase == .active { cloud.syncHistory() }
    }
    .onChange(of: scenePhase, initial: true) { _, phase in
      if phase == .active { cloud.refresh() }
      if phase == .inactive { cloud.syncHistory() }
    }
    .onChange(of: shelf) { _, visible in if visible { cloud.refresh() } }
    .onReceive(Timer.publish(every: 45, on: .main, in: .common).autoconnect()) { _ in
      guard scenePhase == .active, shelf else { return }
      cloud.refresh()
    }
    .focusedSceneValue(\.bookSettings, studio ? $studioSettings : $kindleSettings)
    .sheet(item: $document) { item in
      NavigationStack {
        if let url = item.external {
          LocalPDF(file: url).navigationTitle(item.title).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Закрыть") { document = nil } }
        }
      }
    }
    .sheet(isPresented: $kindleSettings) {
      KindleSettings(url: kindleURL, title: model?.book.title ?? "Книга", saved: $kindleRecipient)
    }
    #if !targetEnvironment(macCatalyst)
      .sheet(item: $composer, onDismiss: { attachment = Data() }) { delivery in
        KindleComposer(delivery: delivery, attachment: attachment) { result in
          composer = nil
          if result == .failed { kindleNotice = "Почте не удалось отправить книгу." }
        }
      }
    #endif
    .alert(
      "Send to Kindle",
      isPresented: Binding(
        get: { !kindleNotice.isEmpty }, set: { if !$0 { kindleNotice = "" } })
    ) {
      Button("Закрыть") {}
      Button("Настройки…") { kindleSettings = true }
    } message: {
      Text(kindleNotice)
    }
    .fileExporter(
      isPresented: $exporting, document: exportFile, contentType: BookFile.epub,
      defaultFilename: exportName
    ) { result in
      exportFile = nil
      if case .failure(let error) = result { errorText = error.localizedDescription }
    }
    .fileImporter(
      isPresented: $pick, allowedContentTypes: [BookFile.epub], allowsMultipleSelection: true
    ) { result in
      do { add(try result.get()) } catch { errorText = error.localizedDescription }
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

struct ReaderView<ExportActions: View>: View {
  @ObservedObject var model: Reading
  let back: () -> Void
  let workshop: (Place?) -> Void
  let selectStyle: (PrintedSeries) -> Void
  @ViewBuilder let exportActions: () -> ExportActions
  @State private var search = false
  @State private var contents = false
  @State private var showGallery = false
  @State private var destination: Place?
  @State private var people = false
  @State private var textSize = false
  @State private var expanded: IllustrationViewer?
  @Environment(\.accessibilityReduceMotion) var reduced
  private var reading: Bool {
    !contents && !people && !textSize && expanded == nil && !search
  }

  @State private var controls = true
  @State private var arrows = false
  @State private var overFooter = false
  @State private var idle: Task<Void, Never>?
  @State private var pages: [Place] = []
  @State private var seek: Double?
  @State private var previous: Place?
  @State private var pinned = false
  @Environment(\.accessibilityVoiceOverEnabled) var voiceOver
  private var ink: Color { Color(uiColor: model.theme.ink) }
  private var paper: Color { Color(uiColor: model.theme.background) }
  private var shown: Bool { controls || pinned || textSize || voiceOver }
  private var footerShown: Bool { shown || overFooter || seek != nil }
  private func moved(_ phase: HoverPhase, height: CGFloat) {
    #if targetEnvironment(macCatalyst)
      idle?.cancel()
      guard case .active(let point) = phase else {
        arrows = false
        overFooter = false
        controls = false
        return
      }
      controls = point.y < 64
      overFooter = point.y >= height - 76
      arrows = true
      idle = Task { @MainActor in
        do { try await Task.sleep(for: .seconds(2)) } catch { return }
        arrows = false
      }
    #endif
  }

  private func header(_ width: CGFloat) -> some View {
    ZStack {
      Text(model.book.title).font(.subheadline.bold()).lineLimit(1)
        .foregroundStyle(ink.opacity(shown ? 1 : 0.55))
        .frame(maxWidth: shown ? max(0, width - 480) : width * 0.8)
        .opacity(shown && width < 610 ? 0 : 1)
      HStack(spacing: width < 410 ? 2 : 10) {
        HStack(spacing: 0) {
          control("chevron.backward", "На полку", action: back)
          control("list.bullet", "Оглавление и закладки") {
            showGallery = false
            contents = true
          }
          if !model.plates.isEmpty {
            control("photo.on.rectangle", "Галерея") {
              showGallery = true
              contents = true
            }
          }
          if model.key == "anna", width >= 410 {
            control("person.2", "Герои") { people = true }
          }
        }.background(ink.opacity(0.05), in: Capsule())
        Spacer(minLength: 0)
        HStack(spacing: 0) {
          #if targetEnvironment(macCatalyst)
            control("paintbrush", "Мастерская иллюстраций") { workshop(nil) }
          #endif
          Menu(content: exportActions) {
            Image(systemName: "square.and.arrow.up").font(.system(size: 18)).frame(
              width: 34, height: 38)
          }.menuIndicator(.hidden).accessibilityLabel("Экспорт").help("Экспорт и Kindle")
        }.background(ink.opacity(0.05), in: Capsule())
        HStack(spacing: 0) {
          control("textformat.size", "Оформление текста") { textSize = true }
            .popover(isPresented: $textSize) {
              TextMenu(model: model) { style in
                textSize = false
                selectStyle(style)
              }.presentationCompactAdaptation(.popover)
            }
          control("magnifyingglass", "Поиск по книге") { search = true }
            .keyboardShortcut("f", modifiers: .command)
        }.background(ink.opacity(0.05), in: Capsule())
        control(
          model.marked == nil ? "bookmark" : "bookmark.fill",
          model.marked == nil ? "Добавить закладку" : "Удалить закладку"
        ) {
          model.toggleMark()
        }.keyboardShortcut("d", modifiers: .command)
          .foregroundStyle(model.marked == nil ? ink : Color.pink)
          .background(ink.opacity(0.05), in: Circle())
      }.padding(.horizontal, width < 400 ? 4 : 14)
        .opacity(shown ? 1 : 0).allowsHitTesting(shown)
    }.frame(height: 54)
  }

  private func index(for place: Place) -> Int {
    pages.lastIndex(where: { $0 <= place }) ?? 0
  }

  private var slider: some View {
    let page = index(for: model.place)
    return Slider(
      value: Binding(get: { seek ?? Double(page) }, set: { seek = $0 }),
      in: 0...Double(max(1, pages.count - 1)), step: 1,
      onEditingChanged: { editing in
        guard !editing, let seek else { return }
        self.seek = nil
        let i = Int(seek.rounded())
        if pages.indices.contains(i), i != page {
          previous = model.place
          model.turns?.go(pages[i])
        }
      }
    )
    .disabled(pages.count < 2)
    .accessibilityLabel("Перейти к странице")
    .tint(ink.opacity(0.48))
    .controlSize(.small)
  }

  private func footer(_ width: CGFloat) -> some View {
    let page = Int(seek ?? Double(index(for: model.place)))
    return VStack(spacing: 0) {
      HStack(spacing: 6) {
        HStack(spacing: 1) {
          if let previous, width > 490 {
            control(
              "arrow.uturn.backward.circle.fill", "Вернуться на страницу \(index(for: previous)+1)"
            ) {
              model.turns?.go(previous)
              self.previous = nil
            }
          }
          if model.place == .cover {
            Button("Открыть") { model.turns?.step(true) }
          } else if model.place.isPlate {
            if model.isAnimated(model.place) {
              if !reduced && width >= 440 {
                control("arrow.counterclockwise", "Повторить") { model.turns?.replay() }
              }
              #if targetEnvironment(macCatalyst)
                if Edition.published(model.key) != nil {
                  control("wand.and.stars", "Перерисовать эту иллюстрацию") {
                    workshop(model.place)
                  }
                }
              #endif
            }
            control("arrow.up.left.and.arrow.down.right", "Увеличить") {
              expanded = model.turns?.visible?.viewer()
            }
          } else if let chapter = model.current {
            Button(chapter.label(at: model.place.chapter, includingPart: width >= 820)) {
              showGallery = false
              contents = true
            }.lineLimit(1)
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
        if !pages.isEmpty {
          Text("\(page + 1) из \(pages.count)").monospacedDigit().fontWeight(.medium)
        } else {
          Text("\(model.pageNumber) / \(model.total)").monospacedDigit()
        }
        Group {
          if seek != nil, pages.indices.contains(page), pages[page].chapter >= 0 {
            Text(model.book.chapters[pages[page].chapter].label(at: pages[page].chapter))
          } else if model.place != .cover {
            Text(
              model.total == model.pageNumber
                ? "Конец главы" : "В главе ещё \(model.total - model.pageNumber) стр.")
          } else {
            Text("")
          }
        }.lineLimit(1).minimumScaleFactor(0.72).frame(maxWidth: .infinity, alignment: .trailing)
      }.frame(height: 32).font(.caption).foregroundStyle(ink.opacity(0.72))
      slider.frame(height: 26).padding(.bottom, 6)
    }
    .padding(.horizontal, width < 500 ? 12 : 32)
    // Keep the same text area when the controls disappear.
    .opacity(footerShown ? 1 : 0)
    .allowsHitTesting(footerShown)
    .accessibilityHidden(!footerShown)
    .overlay {
      if !footerShown && model.place != .cover {
        Text("\(pages.isEmpty ? model.pageNumber : page + 1)")
          .font(.caption).monospacedDigit().foregroundStyle(ink.opacity(0.55))
          .allowsHitTesting(false)
      }
    }
    .animation(reduced ? nil : .easeOut(duration: 0.12), value: footerShown)
  }

  private func content(_ size: CGSize) -> some View {
    let style = model.style
    let font = model.fontSize
    let originals = model.useOriginals
    let identity = "\(size)-\(font)-\(style)-\(originals)-\(reduced)"
    return ZStack {
      CurlReader(model: model, size: size, keysEnabled: reading, open: { expanded = $0 }) {
        #if targetEnvironment(macCatalyst)
          pinned = !shown
          controls = false
        #else
          controls.toggle()
        #endif
      }.id(identity + "-\(model.restoreID)")
      HStack {
        control("chevron.left", "Назад") { model.turns?.step(false) }
          .disabled(model.place == .cover)
        Spacer()
        control("chevron.right", "Вперёд") { model.turns?.step(true) }
          .disabled(model.onLast)
      }.padding(.horizontal, max(0, size.width * 0.03 - 17))
        .opacity(arrows || voiceOver ? 1 : 0).allowsHitTesting(arrows || voiceOver)
    }
    .task(id: identity) {
      seek = nil
      pages = []
      do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
      let book = model.book
      let plates = model.plates
      let job = Task.detached(priority: .utility) {
        Typesetter(book: book, plates: plates, size: size, fontSize: font, style: style).allPages()
      }
      let result = await withTaskCancellationHandler(
        operation: { await job.value }, onCancel: { job.cancel() })
      if !Task.isCancelled { pages = result }
    }
  }

  var body: some View {
    GeometryReader { outer in
      VStack(spacing: 0) {
        header(outer.size.width)
        GeometryReader { geometry in
          if geometry.size.width > 120 && geometry.size.height > 90 { content(geometry.size) }
        }
        footer(outer.size.width)
      }
      .contentShape(Rectangle())
      .onContinuousHover { moved($0, height: outer.size.height) }
      .onDisappear { idle?.cancel() }
      .onAppear {
        #if targetEnvironment(macCatalyst)
          idle = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            controls = false
          }
        #endif
      }
    }
    .foregroundStyle(ink).tint(ink).background(paper.ignoresSafeArea())
    .animation(reduced ? nil : .easeOut(duration: 0.12), value: shown)
    .animation(reduced ? nil : .easeOut(duration: 0.12), value: arrows)
    .sheet(
      isPresented: $contents,
      onDismiss: {
        if let destination {
          self.destination = nil
          model.turns?.go(destination)
        }
      }
    ) {
      Contents(model: model, gallery: showGallery) { destination = $0 }.tint(.wine)
    }
    .sheet(
      isPresented: $search,
      onDismiss: {
        if let destination {
          self.destination = nil
          model.turns?.go(destination)
        }
      }
    ) { BookSearch(book: model.book) { destination = $0 }.tint(.wine) }
    .sheet(isPresented: $people) { Portraits() }
    .accessibilityHidden(expanded != nil)
    .overlay {
      if let expanded {
        LargeScene(viewer: expanded) { self.expanded = nil }
      }
    }
  }
  private func control(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View
  {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 18, weight: .regular)).frame(
        width: 34, height: 38
      ).contentShape(Rectangle())
    }.accessibilityLabel(title).help(title)
  }
}

private struct TextMenu: View {
  @ObservedObject var model: Reading
  let selectStyle: (PrintedSeries) -> Void
  @State private var styles = [PrintedSeries]()
  @State private var active = ""
  var body: some View {
    VStack(spacing: 14) {
      Text("Оформление").font(.headline).foregroundStyle(.secondary)
      HStack {
        Button {
          model.fontSize = max(13, model.fontSize - 1)
        } label: {
          Text("А").font(.system(size: 15)).frame(maxWidth: .infinity, minHeight: 36)
        }.accessibilityLabel("Уменьшить текст")
        Text("\(Int(model.fontSize)) пт").monospacedDigit()
        Button {
          model.fontSize = min(36, model.fontSize + 1)
        } label: {
          Text("А").font(.system(size: 24)).frame(maxWidth: .infinity, minHeight: 36)
        }.accessibilityLabel("Увеличить текст")
      }.background(Color.secondary.opacity(0.12), in: Capsule())
      LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3)) {
        ForEach(PageTheme.allCases, id: \.self) { theme in
          Button {
            model.theme = theme
          } label: {
            VStack(spacing: 4) {
              Text("Аа").font(
                .system(
                  size: 23, weight: theme == .bold ? .bold : .regular,
                  design: theme == .focus || theme == .bold ? .default : .serif))
              Text(theme.rawValue).font(.caption)
            }.foregroundStyle(Color(uiColor: theme.ink))
              .frame(maxWidth: .infinity, minHeight: 72)
              .background(Color(uiColor: theme.background), in: RoundedRectangle(cornerRadius: 15))
              .overlay(
                RoundedRectangle(cornerRadius: 15).stroke(
                  model.theme == theme ? Color.primary : .secondary.opacity(0.2),
                  lineWidth: model.theme == theme ? 2 : 1))
          }
        }
      }
      HStack {
        Text("Интервал")
        Slider(value: $model.spacing, in: 0.05...0.55, step: 0.05)
      }
      Toggle("Две колонки в широком окне", isOn: $model.spread)
      if styles.count > 1 {
        Menu {
          if !model.pictures.isEmpty {
            Button("Оригиналы") { model.useOriginals = true }
          }
          ForEach(styles) { style in
            Button("\(style.name) · \(style.count)") {
              if style.directory == active {
                model.useOriginals = false
              } else {
                selectStyle(style)
              }
            }
          }
        } label: {
          Label(
            model.useOriginals
              ? "Оригиналы"
              : styles.first(where: { $0.directory == active })?.name ?? "Стиль иллюстраций",
            systemImage: "paintpalette")
        }
      } else if !model.pictures.isEmpty && !model.scenes.isEmpty {
        Picker("Иллюстрации", selection: $model.useOriginals) {
          Text("Театр").tag(false)
          Text("Оригиналы").tag(true)
        }.pickerStyle(.segmented)
      }
    }.font(.subheadline).padding(18).frame(width: 300).foregroundStyle(.primary).tint(.wine)
      .onAppear {
        styles = (try? Workshop(key: model.key).editions()) ?? []
        active = Edition.published(model.key)?.deletingLastPathComponent().lastPathComponent ?? ""
      }
  }
}
