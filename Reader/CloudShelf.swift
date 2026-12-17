import CryptoKit
import Foundation

// One Mac publishes finished series. The mobile devices cache immutable
// snapshots under a stable series key so a new print keeps local bookmarks.
enum CloudShelf {
  static let directory = "Бумажный театр"
  static let index = "Издания.json"
  struct Entry: Codable, Equatable {
    let id: UUID
    let print: UUID
    let style: String
    let title: String
    let author: String
    let chapters: Int
    let pictures: Int
    let digest: String
    let bytes: Int
    var filename: String { id.uuidString + ".epub" }
    var key: String { "icloud-" + id.uuidString }
    var item: ShelfBook {
      ShelfBook(
        id: key, title: title, author: author, animated: true, chapters: chapters,
        cloudStyle: style, cloudCount: pictures)
    }
  }

  enum Issue: LocalizedError {
    case waiting, missing, damaged, drive
    var errorDescription: String? {
      switch self {
      case .waiting: return "Загрузка из iCloud Drive. Полка обновится автоматически."
      case .missing:
        return "Выберите папку «Бумажный театр» в iCloud Drive с файлом «Издания.json»."
      case .damaged:
        return "Копия ещё не совпадает с изданием на Mac. Повторим при обновлении полки."
      case .drive:
        return "Не удалось открыть iCloud Drive. Проверьте вход в iCloud и доступ к папке."
      }
    }
  }

  private static func hash(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  static func read<T>(_ url: URL, action: (URL) throws -> T) throws -> T {
    let fm = FileManager.default
    if fm.isUbiquitousItem(at: url) {
      let state = try url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
      if state.ubiquitousItemDownloadingStatus == .notDownloaded {
        try fm.startDownloadingUbiquitousItem(at: url)
        throw Issue.waiting
      }
    }
    var result: Result<T, Error>?
    var error: NSError?
    NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { file in
      result = Result { try action(file) }
    }
    if let error { throw error }
    guard let result else { throw Issue.waiting }
    return try result.get()
  }

  static func write(_ data: Data, to url: URL) throws {
    var error: NSError?
    var failure: Error?
    NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &error) {
      target in
      do { try data.write(to: target, options: .atomic) } catch { failure = error }
    }
    if let error { throw error }
    if let failure { throw failure }
  }

  static func entries(in folder: URL) throws -> [Entry] {
    let url = folder.appendingPathComponent(index)
    return try read(url) { file in
      let info = try file.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey])
      guard info.isSymbolicLink != true, let size = info.fileSize, size < 2_000_000 else {
        throw Issue.damaged
      }
      let list = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: file))
      guard Set(list.map(\.id)).count == list.count,
        list.allSatisfy({ (1..<256_000_000).contains($0.bytes) && $0.digest.count == 64 })
      else { throw Issue.damaged }
      return list
    }
  }

  #if targetEnvironment(macCatalyst) || os(macOS)
    static func drive() throws -> URL {
      let fm = FileManager.default
      let root = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(
        "Library/Mobile Documents/com~apple~CloudDocs")
      let folder = root.appendingPathComponent(directory, isDirectory: true)
      guard fm.isWritableFile(atPath: root.path) else { throw Issue.drive }
      if !fm.fileExists(atPath: folder.path) {
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
      }
      guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
        throw Issue.drive
      }
      return folder
    }

    static func publish(library: URL, folder: URL) throws -> [Entry] {
      let fm = FileManager.default
      let manifest = folder.appendingPathComponent(index)
      let previous = fm.fileExists(atPath: manifest.path) ? try entries(in: folder) : []
      var next = previous
      let studios = try fm.contentsOfDirectory(at: library, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "studio" }.sorted { $0.path < $1.path }
      for url in studios {
        let studio = Workshop(root: url)
        for series in try studio.editions() {
          try Task.checkCancellation()
          let source = try studio.folder(series.directory).appendingPathComponent("Theatre.epub")
          guard let version = UUID(uuidString: series.directory) else { throw Issue.damaged }
          let destination = folder.appendingPathComponent(series.id.uuidString + ".epub")
          if let old = previous.first(where: { $0.id == series.id }), old.print == version,
            old.style == series.name, fm.fileExists(atPath: destination.path),
            (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) == old.bytes
          {
            continue
          }
          let entry = try autoreleasepool {
            let book = try Novel.load(source)
            guard let scenes = book.theater?.scenes, !scenes.isEmpty else { throw Issue.damaged }
            let data = try Data(contentsOf: source, options: .mappedIfSafe)
            let entry = Entry(
              id: series.id, print: version, style: series.name, title: book.title,
              author: book.author, chapters: book.chapters.count, pictures: scenes.count,
              digest: hash(data), bytes: data.count)
            try write(data, to: destination)
            return entry
          }
          next.removeAll { $0.id == entry.id }
          next.append(entry)
        }
      }
      // Publish the index last. A device that sees it before iCloud transfers
      // the new EPUB keeps the previous local edition until its digest matches.
      if next != previous || !fm.fileExists(atPath: manifest.path) {
        try write(JSONEncoder().encode(next), to: manifest)
      }
      return next
    }
  #endif

  static func download(_ entry: Entry, folder: URL, library: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: library, withIntermediateDirectories: true)
    let target = library.appendingPathComponent(entry.key + ".epub")
    let temporary = library.appendingPathComponent(UUID().uuidString + ".tmp")
    defer { try? fm.removeItem(at: temporary) }
    let file = folder.appendingPathComponent(entry.filename)
    try read(file) { source in
      let info = try source.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey])
      guard info.isSymbolicLink != true, info.fileSize == entry.bytes else { throw Issue.waiting }
      try fm.copyItem(at: source, to: temporary)
    }
    let data = try Data(contentsOf: temporary, options: .mappedIfSafe)
    guard hash(data) == entry.digest else { throw Issue.damaged }
    let novel = try Novel.load(temporary)
    guard novel.chapters.count == entry.chapters, novel.theater?.scenes.count == entry.pictures
    else { throw Issue.damaged }
    if fm.fileExists(atPath: target.path) {
      _ = try fm.replaceItemAt(target, withItemAt: temporary)
    } else {
      try fm.moveItem(at: temporary, to: target)
    }
  }
}

#if canImport(UIKit)
  import SwiftUI
  import UniformTypeIdentifiers

  @MainActor
  final class CloudLibrary: ObservableObject {
    private let defaults = UserDefaults.standard
    private static let bookmark = "driveFolderBookmark"
    private static let enabled = "publishToDrive"
    private static let catalog = BookFiles.library.appendingPathComponent(CloudShelf.index)
    @Published private(set) var connected: Bool
    @Published private(set) var working = false
    @Published private(set) var status = ""
    @Published private(set) var issue = ""
    @Published private(set) var entries: [CloudShelf.Entry] = []
    private var queued = false
    @Published private(set) var historyRevision = 0
    @Published private(set) var historyError = ""
    private var syncingHistory = false
    private var historyQueued = false
    private var scheduled: Task<Void, Never>?

    init() {
      #if targetEnvironment(macCatalyst)
        connected = defaults.bool(forKey: Self.enabled)
      #else
        connected = defaults.data(forKey: Self.bookmark) != nil
        if let data = try? Data(contentsOf: Self.catalog) {
          entries = ((try? JSONDecoder().decode([CloudShelf.Entry].self, from: data)) ?? [])
            .filter { FileManager.default.fileExists(atPath: BookFiles.url($0.key).path) }
        }
      #endif
    }

    func disconnect() {
      defaults.removeObject(forKey: Self.bookmark)
      defaults.removeObject(forKey: Self.enabled)
      connected = false
      scheduled?.cancel()
      historyError = ""
      status = ""
      issue = ""
    }

    #if targetEnvironment(macCatalyst)
      func enable() {
        defaults.set(true, forKey: Self.enabled)
        connected = true
        refresh()
      }
    #else
      func select(_ result: Result<URL, Error>) {
        do {
          let folder = try result.get()
          let access = folder.startAccessingSecurityScopedResource()
          defer { if access { folder.stopAccessingSecurityScopedResource() } }
          guard
            folder.lastPathComponent == CloudShelf.directory
              || FileManager.default.fileExists(
                atPath: folder.appendingPathComponent(CloudShelf.index).path)
          else { throw CloudShelf.Issue.missing }
          let data = try folder.bookmarkData(
            options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
          defaults.set(data, forKey: Self.bookmark)
          connected = true
          refresh()
        } catch { issue = error.localizedDescription }
      }

      private func selectedFolder() throws -> URL {
        guard let bookmark = defaults.data(forKey: Self.bookmark) else {
          throw CloudShelf.Issue.missing
        }
        var stale = false
        let folder = try URL(
          resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil,
          bookmarkDataIsStale: &stale)
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        if stale {
          defaults.set(
            try folder.bookmarkData(
              options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil),
            forKey: Self.bookmark)
        }
        return folder
      }

      private func fetch() async throws {
        let folder = try selectedFolder()
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        let list = try await Task.detached { try CloudShelf.entries(in: folder) }.value
        var pending = 0
        for entry in list {
          if entries.contains(entry),
            FileManager.default.fileExists(atPath: BookFiles.url(entry.key).path)
          {
            continue
          }
          status = "Загружаю «\(entry.title)» · \(entry.style)"
          do {
            try await Task.detached {
              try CloudShelf.download(entry, folder: folder, library: BookFiles.library)
            }.value
            entries.removeAll { $0.id == entry.id }
            entries.append(entry)
            try JSONEncoder().encode(entries).write(to: Self.catalog, options: .atomic)
          } catch CloudShelf.Issue.waiting { pending += 1 } catch {
            issue = error.localizedDescription
          }
        }
        status = "Доступно офлайн · \(entries.count)"
        if pending > 0 { status += "  ·  Ожидают загрузки · \(pending)" }
      }
    #endif

    func scheduleHistory() {
      guard connected else { return }
      scheduled?.cancel()
      scheduled = Task {
        do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
        syncHistory()
      }
    }

    func syncHistory() {
      guard connected else { return }
      if syncingHistory {
        historyQueued = true
        return
      }
      syncingHistory = true
      Task {
        defer {
          syncingHistory = false
          if historyQueued {
            historyQueued = false
            syncHistory()
          }
        }
        do {
          #if targetEnvironment(macCatalyst)
            let folder = try CloudShelf.drive()
          #else
            let folder = try selectedFolder()
            let access = folder.startAccessingSecurityScopedResource()
            defer { if access { folder.stopAccessingSecurityScopedResource() } }
          #endif
          if try await ReadingHistory.shared.sync(in: folder) {
            historyRevision += 1
          }
          if !historyError.isEmpty { historyError = "" }
        } catch {
          if connected { historyError = error.localizedDescription }
        }
      }
    }

    func refresh(afterPublish: Bool = false) {
      syncHistory()
      guard connected else { return }
      guard !working else {
        queued = queued || afterPublish
        return
      }
      working = true
      Task {
        defer {
          working = false
          if queued {
            queued = false
            refresh()
          }
        }
        do {
          #if targetEnvironment(macCatalyst)
            let result = try await Task.detached {
              let folder = try CloudShelf.drive()
              let list = try CloudShelf.publish(library: BookFiles.library, folder: folder)
              let files = list.map(\.filename) + [CloudShelf.index]
              var uploaded = 0
              var error = ""
              for name in files {
                let info = try folder.appendingPathComponent(name).resourceValues(forKeys: [
                  .ubiquitousItemIsUploadedKey, .ubiquitousItemUploadingErrorKey,
                  .ubiquitousItemIsUploadingKey,
                ])
                if info.ubiquitousItemIsUploaded == true { uploaded += 1 }
                if info.ubiquitousItemIsUploaded != true,
                  let problem = info.ubiquitousItemUploadingError
                {
                  error = problem.localizedDescription
                }
              }
              return (list, uploaded, error)
            }.value
            entries = result.0
            issue = result.2
            status =
              result.1 == entries.count + 1
              ? "В iCloud · \(entries.count) изд."
              : "Загрузка в iCloud · \(result.1) из \(entries.count + 1) файлов"
          #else
            issue = ""
            try await fetch()
          #endif
        } catch { issue = error.localizedDescription }
      }
    }
  }

  struct CloudSection: View {
    @EnvironmentObject private var cloud: CloudLibrary
    @State private var picking = false
    var body: some View {
      Section {
        #if targetEnvironment(macCatalyst)
          Toggle(
            "Готовые издания в iCloud Drive",
            isOn: Binding(
              get: { cloud.connected },
              set: { if $0 { cloud.enable() } else { cloud.disconnect() } }
            )
          ).disabled(cloud.working)
        #else
          Button {
            picking = true
          } label: {
            Label(
              cloud.connected ? "Изменить папку" : "Выбрать папку в iCloud Drive",
              systemImage: "folder")
          }.disabled(cloud.working)
            .fileImporter(
              isPresented: $picking, allowedContentTypes: [.folder], onCompletion: cloud.select)
        #endif
        if cloud.connected {
          HStack {
            if cloud.working { ProgressView().controlSize(.small) }
            Text(cloud.status.isEmpty ? "Проверяю издания…" : cloud.status)
              .font(.subheadline).foregroundStyle(.secondary)
            Spacer()
            Button {
              cloud.refresh()
            } label: {
              Image(systemName: "arrow.clockwise")
            }
            .accessibilityLabel("Обновить сейчас").disabled(cloud.working)
          }
          #if !targetEnvironment(macCatalyst)
            Button("Отключить синхронизацию") { cloud.disconnect() }.disabled(cloud.working)
          #endif
        }
        if cloud.connected {
          Label("Место чтения и закладки", systemImage: "bookmark")
            .font(.subheadline)
          if !cloud.historyError.isEmpty {
            Text(cloud.historyError).font(.footnote).foregroundStyle(.orange)
          }
        }
        if !cloud.issue.isEmpty { Text(cloud.issue).font(.footnote).foregroundStyle(.orange) }
      } header: {
        Label("Издания с Mac", systemImage: "icloud")
      } footer: {
        #if targetEnvironment(macCatalyst)
          Text(
            "Собранные серии автоматически попадают в iCloud Drive → Бумажный театр. На iPhone и iPad выберите эту папку один раз. Место чтения и закладки обновляются в обе стороны. Черновики остаются на Mac."
          )
        #else
          Text(
            "Откройте iCloud Drive → Бумажный театр и выберите саму папку. Новые сборки появятся на полке автоматически. Место чтения и закладки обновляются в обе стороны. Книги доступны без сети."
          )
        #endif
      }
    }
  }

  struct CloudPanel: View {
    @EnvironmentObject private var cloud: CloudLibrary
    @Environment(\.dismiss) private var dismiss
    var body: some View {
      NavigationStack {
        List {
          CloudSection()
          if !cloud.entries.isEmpty {
            Section("Издания") {
              ForEach(cloud.entries, id: \.id) { book in
                HStack(spacing: 14) {
                  Image(systemName: "book.closed.fill").font(.title2).foregroundStyle(.pink)
                  VStack(alignment: .leading, spacing: 4) {
                    Text(book.title).font(.headline)
                    Text(book.style + " · \(book.pictures) илл.").font(.subheadline)
                      .foregroundStyle(.secondary)
                  }
                  Spacer()
                  Text(
                    ByteCountFormatter.string(fromByteCount: Int64(book.bytes), countStyle: .file)
                  )
                  .font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical, 3)
              }
            }
          }
        }.navigationTitle("iCloud Drive").navigationBarTitleDisplayMode(.inline)
          .toolbar { Button("Готово") { dismiss() } }
      }.onAppear { cloud.refresh() }
    }
  }
#endif
