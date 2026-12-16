import Foundation

#if canImport(FoundationXML)
  import FoundationXML
#endif

struct Chapter {
  let source: String
  let part: String
  let title: String
  let text: String
}
struct Novel {
  let title: String
  let author: String
  let chapters: [Chapter]
  let theater: Theater?
}

enum BookError: LocalizedError {
  case invalid, limit
  var errorDescription: String? {
    switch self {
    case .invalid: return "Не удалось прочитать книгу. Выберите текстовый EPUB без защиты."
    case .limit: return "Книга слишком велика для этой версии читалки."
    }
  }
}

private struct Archive {
  let data: Data
  var entries: [String: Int] = [:]
  var budget = 32 * 1024 * 1024

  init(_ url: URL) throws {
    guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) < 256_000_000 else {
      throw BookError.limit
    }
    data = try Data(contentsOf: url, options: .mappedIfSafe)
    guard data.count >= 22,
      let end = stride(from: data.count - 22, through: max(0, data.count - 65557), by: -1)
        .first(where: { number($0, 4) == 0x0605_4b50 })
    else { throw BookError.invalid }
    var p = number(end + 16, 4)
    for _ in 0..<number(end + 10, 2) {
      guard p + 46 <= end, number(p, 4) == 0x0201_4b50 else { throw BookError.invalid }
      let last = p + 46 + number(p + 28, 2)
      guard last <= end else { throw BookError.invalid }
      entries[String(decoding: data[(p + 46)..<last], as: UTF8.self)] = p
      p = last + number(p + 30, 2) + number(p + 32, 2)
    }
  }

  private func number(_ start: Int, _ width: Int) -> Int {
    var n = 0
    for i in (0..<width).reversed() { n = n * 256 + Int(data[start + i]) }
    return n
  }

  mutating func read(_ name: String) throws -> Data {
    guard let p = entries[name] else { throw BookError.invalid }
    let local = number(p + 42, 4)
    guard local + 30 <= data.count, number(local, 4) == 0x0403_4b50, number(p + 8, 2) & 1 == 0
    else { throw BookError.invalid }
    let start = local + 30 + number(local + 26, 2) + number(local + 28, 2)
    let count = number(p + 20, 4)
    let size = number(p + 24, 4)
    guard size > 0, start + count <= data.count else { throw BookError.invalid }
    budget -= size
    guard budget >= 0 else { throw BookError.limit }
    let method = UInt32(number(p + 10, 2))
    let crc = UInt32(number(p + 16, 4))
    var result = Data(count: size)
    let valid = data.withUnsafeBytes { src in
      result.withUnsafeMutableBytes { dest in
        expandEPUB(
          src.bindMemory(to: UInt8.self).baseAddress?.advanced(by: start),
          UInt32(count), dest.bindMemory(to: UInt8.self).baseAddress, UInt32(size), method, crc)
      }
    }
    guard valid != 0 else { throw BookError.invalid }
    return result
  }
}

// Read only text. No HTML rendering, external entities, scripts or remote resources.
private final class Document: NSObject, XMLParserDelegate {
  var opf = "", title = "", creator = "", part = "", heading = ""
  var items: [String: String] = [:], spine: [String] = [], paragraphs: [String] = []
  var buffer = "", aside = "", hidden = 0
  var notes: [String: String] = [:]
  static func read(_ data: Data) throws -> Document {
    let doc = Document()
    let parser = XMLParser(data: data)
    parser.shouldResolveExternalEntities = false
    parser.shouldProcessNamespaces = true
    parser.delegate = doc
    guard parser.parse() else { throw BookError.invalid }
    return doc
  }
  func parser(
    _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
    qualifiedName: String?, attributes a: [String: String] = [:]
  ) {
    if hidden > 0 || ["style", "script", "nav", "svg"].contains(name) {
      hidden += 1
      return
    }
    switch name {
    case "rootfile": if opf.isEmpty { opf = a["full-path"] ?? "" }
    case "item": if let id = a["id"], let href = a["href"] { items[id] = href }
    case "itemref": if let id = a["idref"], a["linear"] != "no" { spine.append(id) }
    case "aside":
      aside = a["id"] ?? ""
      buffer = ""
    case "br": buffer += "\n"
    case "p", "title", "creator", "h1", "h2", "h3", "h4", "h5", "h6", "li":
      if aside.isEmpty { buffer = "" }
    default: break
    }
  }
  func parser(_ parser: XMLParser, foundCharacters string: String) {
    if hidden == 0 { buffer += string }
  }
  func parser(
    _ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?
  ) {
    if hidden > 0 {
      hidden -= 1
      return
    }
    if !aside.isEmpty && name != "aside" { return }
    guard
      ["aside", "p", "li", "title", "creator", "h1", "h2", "h3", "h4", "h5", "h6"].contains(name)
    else { return }
    let value = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
    buffer = ""
    if name == "aside" {
      notes[aside] = value
      aside = ""
      return
    }
    guard !value.isEmpty else { return }
    switch name {
    case "title": if title.isEmpty { title = value }
    case "creator": if creator.isEmpty { creator = value }
    case "p", "li": paragraphs.append(value)
    default:
      if paragraphs.isEmpty && value.lowercased().hasPrefix("часть ") {
        part = value
      } else if paragraphs.isEmpty && heading.isEmpty {
        heading = value
      } else {
        paragraphs.append(value)
      }
    }
  }
}

extension Novel {
  static func load(_ url: URL) throws -> Novel {
    var zip = try Archive(url)
    let path = try Document.read(zip.read("META-INF/container.xml")).opf
    let metadata = try Document.read(zip.read(path))
    let folder = (path as NSString).deletingLastPathComponent
    var chapters: [Chapter] = []
    for id in metadata.spine {
      guard let href = metadata.items[id]?.split(separator: "#").first else { continue }
      let name = String(href).removingPercentEncoding ?? String(href)
      let full = (folder as NSString).appendingPathComponent(name)
      let source = (full as NSString).standardizingPath
      let doc = try Document.read(zip.read(source))
      guard !doc.paragraphs.isEmpty else { continue }
      var text = doc.paragraphs.joined(separator: "\n")
      for (key, value) in doc.notes where key.hasPrefix("n") {
        text = text.replacingOccurrences(
          of: "[\(key.dropFirst())]",
          with: " (\(value.trimmingCharacters(in: CharacterSet(charactersIn:"[]"))))")
      }
      let title = doc.heading.isEmpty ? "Раздел \(chapters.count+1)" : doc.heading
      chapters.append(Chapter(source: source, part: doc.part, title: title, text: text))
    }
    guard !chapters.isEmpty else { throw BookError.invalid }
    return Novel(
      title: metadata.title.isEmpty
        ? url.deletingPathExtension().lastPathComponent : metadata.title, author: metadata.creator,
      chapters: chapters, theater: try? Theater(zip: zip, folder: folder, chapters: chapters.count))
  }
}

// Book Theater v1 keeps all assets inside the archive. No manifest name
// is resolved against the filesystem or another book's resources.
struct Theater {
  static let directory = "book-theater/v1"
  let scenes: [Illustration]
  private let folder: String
  private let zip: Archive

  fileprivate init(zip: Archive, folder: String, chapters: Int) throws {
    self.zip = zip
    self.folder = (folder as NSString).appendingPathComponent(Self.directory) + "/"
    var reader = zip
    reader.budget = 2 * 1024 * 1024
    let data = try reader.read(self.folder + "Scenes.json")
    scenes = try JSONDecoder().decode([Illustration].self, from: data)
    try Self.validate(scenes, chapters: chapters)
    for scene in scenes {
      for name in scene.sheets where zip.entries[self.folder + name] == nil {
        throw BookError.invalid
      }
    }
  }

  static func validate(_ scenes: [Illustration], chapters: Int) throws {
    guard !scenes.isEmpty, scenes.count <= chapters,
      Set(scenes.map(\.chapter)).count == scenes.count
    else { throw BookError.invalid }
    for scene in scenes {
      guard (1...chapters).contains(scene.chapter), (1...32).contains(scene.layers.count),
        scene.sheets.count <= 8,
        scene.sheets.allSatisfy({ $0.hasSuffix(".png") && !$0.contains("/") && !$0.contains("\\") })
      else { throw BookError.invalid }
      for flat in scene.layers {
        let points = flat.points
        guard (3...512).contains(points.count),
          points.allSatisfy({ (0...4096).contains($0.x) && (0...4096).contains($0.y) }),
          (0...4000).contains(flat.delay), (0...900).contains(flat.axis),
          (0...2080).contains(flat.center ?? 0), (1...2080).contains(flat.width ?? 1)
        else { throw BookError.invalid }
        let xs = points.map(\.x)
        let ys = points.map(\.y)
        let w = xs.max()! - xs.min()!
        let h = ys.max()! - ys.min()!
        guard w >= 1, h >= 1, (flat.width ?? w) * h / w <= 1200 else { throw BookError.invalid }
      }
    }
  }

  func data(_ name: String) throws -> Data {
    var reader = zip
    reader.budget = 16 * 1024 * 1024
    return try reader.read(folder + name)
  }
}

extension Illustration {
  var sheets: Set<String> { Set(layers.map { $0.sheet ?? file }).union([file]) }
}
