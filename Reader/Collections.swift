import CryptoKit
import Foundation
import ImageIO

// EPUB permits stored entries. Keep the first record uncompressed and avoid
// creating an unpacked copy of a user's book.
struct EPUBWriter {
  private var data = Data()
  private var directory = Data()
  private var names = Set<String>()
  private func words(_ values: UInt16...) -> Data {
    Data(values.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8($0 >> 8)] })
  }
  private func long(_ n: Int) -> Data {
    words(UInt16(truncatingIfNeeded: n), UInt16(truncatingIfNeeded: n >> 16))
  }
  init() throws {
    try add("mimetype", Data("application/epub+zip".utf8))
  }
  mutating func add(_ name: String, _ content: Data) throws {
    let checksum = content.withUnsafeBytes {
      Int(crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, UInt32(content.count)))
    }
    try add(name, packed: content, size: content.count, method: 0, crc: checksum)
  }

  mutating func add(_ name: String, packed content: Data, size: Int, method: UInt16, crc: Int)
    throws
  {
    let path = Data(name.utf8)
    guard !path.isEmpty, path.count < 65536, !name.hasPrefix("/"), !name.contains("\\"),
      !name.contains("\0"), !name.split(separator: "/").contains(".."),
      names.count < 65534, names.insert(name).inserted
    else { throw BookError.invalid }
    guard content.count + data.count + directory.count < 256_000_000 else { throw BookError.limit }
    var header = words(20, 0x800, method, 0, 33)
    header += long(crc)
    header += long(content.count)
    header += long(size)
    header += words(UInt16(path.count), 0)
    directory += words(0x4b50, 0x0201, 20)
    directory += header
    directory += words(0, 0, 0, 0, 0)
    directory += long(data.count)
    directory += path
    data += words(0x4b50, 0x0403)
    data += header
    data += path
    data += content
  }
  mutating func finish() throws -> Data {
    let count = UInt16(names.count)
    let offset = data.count
    guard offset + directory.count + 22 < 256_000_000 else { throw BookError.limit }
    data += directory
    data += words(0x4b50, 0x0605, 0, 0, count, count)
    data += long(directory.count)
    data += long(offset)
    data += words(0)
    return data
  }

  static func folder(_ url: URL) throws -> Data {
    let root = url.resolvingSymlinksInPath().standardizedFileURL
    let keys: Set<URLResourceKey> = [
      .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey,
    ]
    var zip = try EPUBWriter()
    var hasContainer = false
    func append(_ directory: URL, relative: String, level: Int) throws {
      guard level < 64 else { throw BookError.limit }
      let children = try FileManager.default.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
      for file in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
        let info = try file.resourceValues(forKeys: keys)
        guard info.isSymbolicLink != true else { throw BookError.invalid }
        let name = relative + file.lastPathComponent
        if info.isDirectory == true {
          try append(file, relative: name + "/", level: level + 1)
          continue
        }
        guard info.isRegularFile == true,
          !["META-INF/sinf.xml", "META-INF/rights.xml", "META-INF/encryption.xml"].contains(name)
        else { throw BookError.invalid }
        if name == "mimetype" || name.hasPrefix("iTunes") { continue }
        if name == "META-INF/container.xml" { hasContainer = true }
        guard let size = info.fileSize, size < 256_000_000 else { throw BookError.limit }
        try zip.add(name, Data(contentsOf: file, options: .mappedIfSafe))
      }
    }
    try append(root, relative: "", level: 0)
    guard hasContainer else { throw BookError.invalid }
    return try zip.finish()
  }
}

extension NumberedEPUB {
  static func data(from url: URL) throws -> Data {
    let book = try Novel.load(url)
    let updates = try changes(from: url, book: book)
    let source = try Archive(url)
    guard !updates.isEmpty else { return source.data }
    var output = try EPUBWriter()
    // Reuse the exact compressed bytes for all pictures, fonts and other resources.
    for name in source.entries.keys.sorted() where name != "mimetype" {
      if let bytes = updates[name] {
        let capacity = bytes.count
        var packed = Data(count: capacity)
        let length = bytes.withUnsafeBytes { src in
          packed.withUnsafeMutableBytes { dst in
            compressEPUB(
              src.bindMemory(to: UInt8.self).baseAddress, UInt32(capacity),
              dst.bindMemory(to: UInt8.self).baseAddress, UInt32(capacity))
          }
        }
        if length == 0 {
          try output.add(name, bytes)
        } else {
          let crc = bytes.withUnsafeBytes {
            Int(crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, UInt32(capacity)))
          }
          try output.add(
            name, packed: packed.prefix(Int(length)), size: capacity, method: 8, crc: crc)
        }
      } else {
        let entry = try source.payload(name)
        try output.add(
          name, packed: entry.bytes, size: entry.size, method: entry.method, crc: entry.crc)
      }
    }
    return try output.finish()
  }

  // Keep the file alive for the lifetime of a mail composer or share sheet.
  final class Attachment {
    let url: URL
    init(_ source: URL) throws {
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      let bytes = try NumberedEPUB.data(from: source)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
      url = folder.appendingPathComponent(source.lastPathComponent)
      do { try bytes.write(to: url, options: .atomic) } catch {
        try? FileManager.default.removeItem(at: folder)
        throw error
      }
    }
    deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
  }
}

struct ShelfBook: Codable, Identifiable, Hashable {
  let id: String
  let title: String
  let author: String
  let animated: Bool
  let chapters: Int
  var external: URL?
  var cloudStyle: String?
  var cloudCount: Int?
  var pdf: Bool { external?.pathExtension.lowercased() == "pdf" }
  static func local(_ key: String, _ book: Novel) -> ShelfBook {
    ShelfBook(
      id: key, title: book.title, author: book.author, animated: book.theater != nil,
      chapters: book.chapters.count)
  }
  static var builtin: ShelfBook {
    ShelfBook(
      id: "anna", title: "Анна Каренина", author: "Лев Толстой", animated: true, chapters: 239)
  }

  #if targetEnvironment(macCatalyst) || os(macOS)
    static var appleFolder: URL {
      URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(
        "Library/Containers/com.apple.BKAgentService/Data/Documents/iBooks/Books")
    }

    static func appleBooks() throws -> [ShelfBook] {
      let data = try Data(contentsOf: appleFolder.appendingPathComponent("Books.plist"))
      let list =
        try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
      guard let books = list?["Books"] as? [[String: Any]] else { throw BookError.invalid }
      var seen = Set<String>()
      return books.compactMap { row in
        guard let path = row["path"] as? String, path.hasPrefix("/"),
          (row["BKIsLocked"] as? Bool) != true
        else { return nil }
        let url = URL(fileURLWithPath: path)
        guard ["epub", "pdf"].contains(url.pathExtension.lowercased()), seen.insert(path).inserted
        else { return nil }
        let title =
          row["itemName"] as? String ?? row["BKDisplayName"] as? String
          ?? url.deletingPathExtension().lastPathComponent
        return ShelfBook(
          id: path, title: title, author: row["artistName"] as? String ?? "", animated: false,
          chapters: 0, external: url)
      }
    }
  #endif
}

enum BookFiles {
  static let library = URL.documentsDirectory.appendingPathComponent("Books", isDirectory: true)
  static func url(_ key: String) -> URL { library.appendingPathComponent(key + ".epub") }
  static func cover(_ key: String) -> URL { library.appendingPathComponent(key + ".jpg") }

  static func install(_ file: URL, bundled: URL) throws -> ShelfBook {
    let permission = file.startAccessingSecurityScopedResource()
    defer { if permission { file.stopAccessingSecurityScopedResource() } }
    guard file.pathExtension.lowercased() == "epub" else { throw BookError.invalid }
    let manager = FileManager.default
    try manager.createDirectory(at: library, withIntermediateDirectories: true)
    let temporary = library.appendingPathComponent(UUID().uuidString + ".tmp")
    defer { try? manager.removeItem(at: temporary) }
    if try file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
      try EPUBWriter.folder(file).write(to: temporary, options: .atomic)
    } else {
      guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 256_000_000
      else { throw BookError.limit }
      try manager.copyItem(at: file, to: temporary)
    }
    let book = try Novel.load(temporary)
    if manager.contentsEqual(atPath: temporary.path, andPath: bundled.path) { return .builtin }
    let bytes = try Data(contentsOf: temporary, options: .mappedIfSafe)
    let key = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    if !manager.fileExists(atPath: url(key).path) {
      try manager.moveItem(at: temporary, to: url(key))
    }
    if let image = try? Novel.cover(url(key)) {
      try? image.write(to: cover(key), options: .atomic)
    }
    return .local(key, book)
  }
}

extension Story {
  func editionKey(source: String, scenes: Int) -> String {
    let id = "\(source)/\(self.id)/\(range.upperBound)/\(scenes)"
    return SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
  }
}

extension BookFiles {
  // Older excerpts kept only the derived key. Match it exactly, even if several
  // collections contain the same story. Remember the source for the next load.
  static func originalPictures(key: String, book: Novel) -> [BookPicture] {
    let original = url(key)
    if FileManager.default.fileExists(atPath: original.path) {
      return (try? Novel.load(original).pictures) ?? []
    }
    let preference = "source." + key
    let preferred = UserDefaults.standard.string(forKey: preference)
    let candidates =
      (try? FileManager.default.contentsOfDirectory(at: library, includingPropertiesForKeys: nil))
      ?? []
    for file in candidates.filter({ $0.pathExtension == "epub" }).sorted(by: {
      $0.deletingPathExtension().lastPathComponent == preferred
        && $1.deletingPathExtension().lastPathComponent != preferred
    }) {
      let source = file.deletingPathExtension().lastPathComponent
      guard let anthology = try? Novel.load(file),
        let stories = try? Story.outline(file, book: anthology)
      else { continue }
      for story in stories where story.title == book.title {
        for n in 1...24 where story.editionKey(source: source, scenes: n) == key {
          let selection = story.selection(anthology, scenes: n)
          guard selection.chapters.count == book.chapters.count else { return [] }
          UserDefaults.standard.set(source, forKey: preference)
          return selection.pictures
        }
      }
    }
    return []
  }
}
