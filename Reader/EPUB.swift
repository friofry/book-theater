import Foundation
import ImageIO
import libxml2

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
  var pictures: [BookPicture] = []
}

// Keep only the archive and the anchor until a reader actually requests pixels.
struct BookPicture {
  var chapter: Int
  var paragraph: Int
  fileprivate let name: String
  fileprivate let archive: Archive

  func place(in book: Novel) -> Place {
    let c = book.chapters[chapter]
    let lines = c.text.components(separatedBy: "\n")
    let before = lines.prefix(paragraph).reduce(0) { $0 + $1.utf16.count + 1 }
    let offset = paragraph == 0 ? 0 : c.title.utf16.count + 1 + min(before, c.text.utf16.count)
    return Place(chapter: chapter, offset: ~offset)
  }

  func image(width: Int) -> CGImage? {
    var reader = archive
    reader.budget = 12 * 1024 * 1024
    guard let bytes = try? reader.read(name),
      let src = CGImageSourceCreateWithData(bytes as CFData, nil)
    else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(
      src, 0,
      [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: width,
      ] as CFDictionary)
  }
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

struct Archive {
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

  func payload(_ name: String) throws -> (bytes: Data, size: Int, method: UInt16, crc: Int) {
    guard let p = entries[name] else { throw BookError.invalid }
    let local = number(p + 42, 4)
    guard local + 30 <= data.count, number(local, 4) == 0x0403_4b50, number(p + 8, 2) & 1 == 0
    else { throw BookError.invalid }
    let start = local + 30 + number(local + 26, 2) + number(local + 28, 2)
    let count = number(p + 20, 4)
    let size = number(p + 24, 4)
    let method = number(p + 10, 2)
    guard start + count <= data.count, method == 0 || method == 8,
      method != 0 || count == size
    else { throw BookError.invalid }
    return (data[start..<(start + count)], size, UInt16(method), number(p + 16, 4))
  }

  mutating func read(_ name: String) throws -> Data {
    let (packed, size, method, crc) = try payload(name)
    guard size > 0 else { throw BookError.invalid }
    budget -= size
    guard budget >= 0 else { throw BookError.limit }
    var result = Data(count: size)
    let valid = packed.withUnsafeBytes { src in
      result.withUnsafeMutableBytes { dest in
        expandEPUB(
          src.bindMemory(to: UInt8.self).baseAddress,
          UInt32(packed.count), dest.bindMemory(to: UInt8.self).baseAddress, UInt32(size),
          UInt32(method), UInt32(crc))
      }
    }
    guard valid != 0 else { throw BookError.invalid }
    return result
  }
}

private func resolve(_ link: String, from path: String) -> String {
  let file = String(link.prefix { $0 != "#" })
  let base = (path as NSString).deletingLastPathComponent as NSString
  let relative = base.appendingPathComponent(file.removingPercentEncoding ?? file)
  var parts: [Substring] = []
  for segment in relative.split(separator: "/") where segment != "." {
    if segment == ".." {
      guard !parts.isEmpty else { return "" }
      parts.removeLast()
    } else {
      parts.append(segment)
    }
  }
  return parts.joined(separator: "/")
}

// Read text and local image references. No HTML rendering, external entities, scripts or remote resources.
private final class Document: NSObject, XMLParserDelegate {
  var pictures: [(Int, String)] = []
  var navigation: [(String, String, Int)] = []
  private var depth = 0, label = ""
  var opf = "", title = "", creator = "", part = "", heading = ""
  var coverID = "", nav = ""
  private var sourceHeading: String?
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
    case "img" where aside.isEmpty:
      if let src = a["src"], !src.contains(":"), !src.hasPrefix("/") {
        pictures.append((paragraphs.count, src))
      }
    case "navPoint":
      depth += 1
      label = ""
    case "text" where depth > 0: buffer = ""
    case "content" where depth > 0:
      if let link = a["src"], !label.isEmpty { navigation.append((label, link, depth)) }
    case "rootfile": if opf.isEmpty { opf = a["full-path"] ?? "" }
    case "item":
      if let id = a["id"], let href = a["href"] {
        items[id] = href
        if a["properties"]?.split(separator: " ").contains("nav") == true { nav = href }
        if a["properties"]?.split(separator: " ").contains("cover-image") == true { coverID = id }
      }
    case "meta":
      if a["name"] == "cover", coverID.isEmpty { coverID = a["content"] ?? "" }
    case "itemref": if let id = a["idref"], a["linear"] != "no" { spine.append(id) }
    case "aside":
      aside = a["id"] ?? ""
      buffer = ""
    case "br": buffer += "\n"
    case "p", "title", "creator", "h1", "h2", "h3", "h4", "h5", "h6", "li":
      if aside.isEmpty {
        buffer = ""
        sourceHeading = name.hasPrefix("h") ? a["data-pt-source"] : nil
      }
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
    if name == "navPoint" { depth -= 1 }
    if name == "text" && depth > 0 {
      label = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if !aside.isEmpty && name != "aside" { return }
    guard
      ["aside", "p", "li", "title", "creator", "h1", "h2", "h3", "h4", "h5", "h6"].contains(name)
    else { return }
    // Reopening a numbered copy must preserve UTF-16 offsets in Scenes.json.
    let value = (sourceHeading ?? buffer).trimmingCharacters(in: .whitespacesAndNewlines)
    sourceHeading = nil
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
  static func cover(_ url: URL) throws -> Data? {
    var zip = try Archive(url)
    let opf = try Document.read(zip.read("META-INF/container.xml")).opf
    let book = try Document.read(zip.read(opf))
    guard let name = book.items[book.coverID] ?? book.items["cover-image"] else { return nil }
    let path = ((opf as NSString).deletingLastPathComponent as NSString).appendingPathComponent(
      name.removingPercentEncoding ?? name)
    let bytes = try zip.read((path as NSString).standardizingPath)
    guard let src = CGImageSourceCreateWithData(bytes as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(
        src, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceThumbnailMaxPixelSize: 560,
        ] as CFDictionary)
    else { return nil }
    return try image.jpeg()
  }

  static func load(_ url: URL) throws -> Novel {
    var zip = try Archive(url)
    let path = try Document.read(zip.read("META-INF/container.xml")).opf
    let metadata = try Document.read(zip.read(path))
    let folder = (path as NSString).deletingLastPathComponent
    var chapters: [Chapter] = []
    var pictures: [BookPicture] = []
    let cover = metadata.items[metadata.coverID].map { resolve($0, from: path) }
    let hasTheater =
      zip.entries[(folder as NSString).appendingPathComponent(Theater.directory + "/Scenes.json")]
      != nil
    let images = zip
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
      for (index, src) in doc.pictures {
        let file = resolve(src, from: source)
        guard file != cover, images.entries[file] != nil,
          !(hasTheater && file.contains(Theater.directory + "/plate-"))
        else { continue }
        let line = doc.paragraphs.prefix(index).reduce(0) {
          $0 + $1.components(separatedBy: "\n").count
        }
        pictures.append(
          BookPicture(chapter: chapters.count, paragraph: line, name: file, archive: images))
      }
      chapters.append(Chapter(source: source, part: doc.part, title: title, text: text))
    }
    guard !chapters.isEmpty else { throw BookError.invalid }
    return Novel(
      title: metadata.title.isEmpty
        ? url.deletingPathExtension().lastPathComponent : metadata.title, author: metadata.creator,
      chapters: chapters, theater: try? Theater(zip: zip, folder: folder, chapters: chapters),
      pictures: pictures)
  }
}

// Book Theater v1 keeps all assets inside the archive. No manifest name
// is resolved against the filesystem or another book's resources.
struct Theater {
  static let directory = "book-theater/v1"
  let scenes: [Illustration]
  private let folder: String
  private let zip: Archive

  fileprivate init(zip: Archive, folder: String, chapters: [Chapter]) throws {
    self.zip = zip
    self.folder = (folder as NSString).appendingPathComponent(Self.directory) + "/"
    var reader = zip
    reader.budget = 2 * 1024 * 1024
    let data = try reader.read(self.folder + "Scenes.json")
    scenes = try JSONDecoder().decode([Illustration].self, from: data)
    try Self.validate(scenes, chapters: chapters.count)
    for scene in scenes {
      if let anchor = scene.anchor, anchor != 0 {
        let chapter = chapters[scene.chapter - 1]
        let body = chapter.text as NSString
        let offset = anchor - chapter.title.utf16.count - 1
        guard offset > 0, offset < body.length, body.character(at: offset - 1) == 10
        else { throw BookError.invalid }
      }
      for name in scene.sheets where zip.entries[self.folder + name] == nil {
        throw BookError.invalid
      }
    }
  }

  static func validate(_ scenes: [Illustration], chapters: Int) throws {
    guard !scenes.isEmpty,
      scenes.allSatisfy({
        (1...chapters).contains($0.chapter)
          && ($0.anchor ?? 0) >= 0 && $0.plateNumber > 0
      }),
      Set(scenes.map(\.place)).count == scenes.count,
      Set(scenes.map(\.plateNumber)).count == scenes.count
    else { throw BookError.invalid }
    for scene in scenes {
      guard (1...chapters).contains(scene.chapter), (1...32).contains(scene.layers.count),
        scene.sheets.count <= 8,
        scene.sheets.allSatisfy({
          ($0.hasSuffix(".png") || $0.hasSuffix(".heic")) && !$0.contains("/") && !$0.contains("\\")
        })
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

extension CGImage {
  func jpeg() throws -> Data {
    let out = NSMutableData()
    guard let dst = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else {
      throw BookError.invalid
    }
    CGImageDestinationAddImage(
      dst, self, [kCGImageDestinationLossyCompressionQuality: 0.72] as CFDictionary)
    guard CGImageDestinationFinalize(dst) else { throw BookError.invalid }
    return out as Data
  }
}

struct Story: Identifiable {
  let title: String
  let range: Range<Int>
  var id: Int { range.lowerBound }

  static func outline(_ url: URL, book: Novel) throws -> [Story] {
    var zip = try Archive(url)
    let path = try Document.read(zip.read("META-INF/container.xml")).opf
    let metadata = try Document.read(zip.read(path))
    guard let link = metadata.items.values.first(where: { $0.lowercased().hasSuffix(".ncx") })
    else { return [] }
    let toc = resolve(link, from: path)
    let nav = try Document.read(zip.read(toc)).navigation
    let positions = Dictionary(
      book.chapters.enumerated().map { ($0.element.source, $0.offset) }, uniquingKeysWith: min)
    let entries = nav.compactMap { name, link, depth -> (String, Int, Int)? in
      guard let index = positions[resolve(link, from: toc)] else { return nil }
      return (name, index, depth)
    }
    // Multiple anchors in one spine item cannot be separated at file boundaries.
    let counts = Dictionary(grouping: entries, by: { $0.1 })
    var stack: [(Int, Int)] = []
    var stories = [Story]()
    for (name, index, level) in entries.reversed() {
      while let top = stack.last, top.1 > level { stack.removeLast() }
      let upper = stack.last?.0 ?? book.chapters.count
      if upper > index, counts[index]?.count == 1 {
        stories.append(Story(title: name, range: index..<upper))
      }
      stack.append((index, level))
    }
    return stories.reversed()
  }

  func selection(_ book: Novel, scenes: Int) -> Novel {
    var paragraphs = book.chapters[range].flatMap { $0.text.split(separator: "\n") }
    var removed = 0
    if paragraphs.count > 1, paragraphs.first?.lowercased() == title.lowercased() {
      paragraphs.removeFirst()
      removed = 1
    }
    let parts = Self.fragments(paragraphs, limit: scenes).enumerated().map { index, text in
      return Chapter(
        source: "c\(index + 1).xhtml", part: "", title: "Сцена \(index + 1)", text: text)
    }
    let pictures = book.pictures.filter { range.contains($0.chapter) }.map { original in
      var picture = original
      var line = -removed
      for i in range.lowerBound...original.chapter {
        let lines = book.chapters[i].text.components(separatedBy: "\n")
        line +=
          lines.prefix(i == original.chapter ? original.paragraph : lines.count).filter {
            !$0.isEmpty
          }.count
      }
      picture.paragraph = max(0, line)
      for (i, part) in parts.enumerated() {
        picture.chapter = i
        let count = part.text.split(separator: "\n").count
        if picture.paragraph < count || i == parts.count - 1 { break }
        picture.paragraph -= count
      }
      return picture
    }
    return Novel(
      title: title, author: book.author, chapters: parts, theater: nil, pictures: pictures)
  }

  static func fragments(_ paragraphs: [Substring], limit: Int) -> [String] {
    var remaining = paragraphs.reduce(0) { $0 + $1.utf8.count }
    let count = min(max(1, limit), paragraphs.count)
    var start = 0
    return (0..<count).map { index -> String in
      let left = count - index
      let target = remaining / left
      var end = start
      var size = 0
      repeat {
        size += paragraphs[end].utf8.count
        end += 1
      } while end < paragraphs.count - left + 1 && (size < target || left == 1)
      let text = paragraphs[start..<end].joined(separator: "\n")
      start = end
      remaining -= size
      return text
    }
  }
}

// All stored positions and EPUB anchors use the original UTF-16 title length.
// The reader and exported EPUBs share the same visible labels.
struct ChapterHeading {
  let text: String
  private let originalLength: Int
  private let displayedLength: Int

  init(_ source: String) {
    text = Self.decimal(source)
    originalLength = source.utf16.count
    displayedLength = text.utf16.count
  }

  func displayOffset(_ offset: Int) -> Int {
    offset <= originalLength
      ? min(offset, displayedLength) : offset - originalLength + displayedLength
  }

  func sourceOffset(_ offset: Int) -> Int {
    offset <= displayedLength
      ? min(offset, originalLength) : offset - displayedLength + originalLength
  }

  private static let number = try! NSRegularExpression(
    pattern:
      #"^\s*(?:(?i:глава|гл\.|часть|книга|том|chapter|book|part|volume)\s+)?([IVXLCDMⅠ-Ⅿ]+)(?=\s*(?:$|[.:)·–—-]))"#
  )
  private static let values: [Character: Int] = [
    "I": 1, "V": 5, "X": 10, "L": 50, "C": 100, "D": 500, "M": 1000,
  ]

  static func decimal(_ source: String) -> String {
    guard
      let match = number.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)),
      let range = Range(match.range(at: 1), in: source)
    else { return source }
    let roman = String(source[range]).precomposedStringWithCompatibilityMapping
    guard
      roman.range(
        of: #"^M{0,3}(CM|CD|D?C{0,3})(XC|XL|L?X{0,3})(IX|IV|V?I{0,3})$"#,
        options: .regularExpression) != nil
    else { return source }
    var total = 0
    var previous = 0
    for letter in roman.reversed() {
      guard let value = values[letter] else { return source }
      total += value < previous ? -value : value
      previous = value
    }
    return source.replacingCharacters(in: range, with: String(total))
  }

  static func part(_ source: String) -> String {
    let ordinals = [
      "первая", "вторая", "третья", "четвертая", "пятая", "шестая",
      "седьмая", "восьмая", "девятая", "десятая",
    ]
    let words = source.lowercased().replacingOccurrences(of: "ё", with: "е")
    if words.hasPrefix("часть "), let i = ordinals.firstIndex(of: String(words.dropFirst(6))) {
      return "Часть \(i + 1)"
    }
    return decimal(source)
  }
}

extension Chapter {
  var displayTitle: String { ChapterHeading.decimal(title) }
  var displayPart: String { ChapterHeading.part(part) }

  // The number in the spine is independent of both the local title and the plate number.
  func label(at index: Int, includingPart: Bool = false) -> String {
    let name = displayTitle
    let number = index + 1
    let heading = name.isEmpty ? "Глава \(number)" : name
    let partLabel = includingPart ? displayPart : ""
    let prefix = heading == "Глава \(number)" || heading == String(number) ? "" : "№ \(number)"
    return [prefix, partLabel, heading].filter { !$0.isEmpty }.joined(separator: " · ")
  }
}

extension Novel {
  func chapterJump(_ query: String) -> Place? {
    let number = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let digits =
      number.hasPrefix("№")
      ? String(number.dropFirst()).trimmingCharacters(in: .whitespaces) : number
    guard let n = Int(digits), n > 0, n <= chapters.count else { return nil }
    return .start(n - 1)
  }
}

// Only edit chapter headings and links to those chapters. The source EPUB and
// the studio's working editions are never modified by export.
enum NumberedEPUB {
  static func changes(from url: URL, book: Novel) throws -> [String: Data] {
    var zip = try Archive(url)
    let package = try Document.read(zip.read("META-INF/container.xml")).opf
    let metadata = try Document.read(zip.read(package))
    var changes = [String: Data]()
    var labels = [String: (chapter: Chapter, label: String)]()
    for (i, chapter) in book.chapters.enumerated() {
      let file = chapter.source
      guard labels[file] == nil else { continue }
      let label = chapter.label(at: i, includingPart: true)
      labels[file] = (chapter, label)
      let xml = try Markup(zip.read(file))
      var found = false
      for node in xml.elements(["title", "h1", "h2", "h3", "h4", "h5", "h6"]) {
        let text = xml.text(node)
        if xml.name(node) == "title" {
          if text == chapter.title { xml.replace(node, with: label) }
        } else if !found && text == chapter.part && !text.isEmpty {
          xml.replace(node, with: chapter.displayPart, source: text)
        } else if !found && text == chapter.title {
          xml.replace(node, with: chapter.label(at: i), source: text)
          found = true
        }
      }
      changes[file] = try xml.updated()
    }
    let navigation = metadata.items.values.filter {
      $0.lowercased().hasSuffix(".ncx") || $0 == metadata.nav
    }
    for href in navigation {
      let path = resolve(href, from: package)
      let xml = try Markup(changes[path] ?? zip.read(path))
      func update(_ node: xmlNodePtr, target: String) {
        guard let (chapter, label) = labels[resolve(target, from: path)] else { return }
        let old = xml.text(node)
        if old == chapter.title || old == chapter.part + ". " + chapter.title
          || old == chapter.displayTitle || old == chapter.displayPart + ". " + chapter.displayTitle
        {
          xml.replace(node, with: label)
        }
      }
      for link in xml.elements(["a"]) where xml.inContents(link) {
        update(link, target: xml.property(link, "href"))
      }
      for point in xml.elements(["navPoint"]) {
        if let content = xml.child(point, "content"), let label = xml.child(point, "navLabel"),
          let text = xml.child(label, "text")
        {
          update(text, target: xml.property(content, "src"))
        }
      }
      if let result = try xml.updated() { changes[path] = result }
    }
    return changes
  }

  private final class Markup {
    private let doc: xmlDocPtr
    private var changed = false
    init(_ bytes: Data) throws {
      guard
        let parsed = bytes.withUnsafeBytes({ buffer in
          xmlReadMemory(
            buffer.bindMemory(to: CChar.self).baseAddress, Int32(buffer.count), nil, nil,
            Int32(XML_PARSE_NONET.rawValue))
        })
      else { throw BookError.invalid }
      doc = parsed
    }
    deinit { xmlFreeDoc(doc) }

    func name(_ node: xmlNodePtr) -> String { String(cString: node.pointee.name) }

    func property(_ node: xmlNodePtr, _ key: String) -> String {
      guard let value = xmlGetProp(node, key) else { return "" }
      defer { xmlFree(value) }
      return String(cString: value)
    }

    func inContents(_ node: xmlNodePtr) -> Bool {
      var parent = node.pointee.parent
      while let p = parent, p.pointee.type == XML_ELEMENT_NODE {
        if name(p) == "nav" {
          guard let type = xmlGetNsProp(p, "type", "http://www.idpf.org/2007/ops") else {
            return true
          }
          defer { xmlFree(type) }
          return String(cString: type).split(separator: " ").contains("toc")
        }
        parent = p.pointee.parent
      }
      return false
    }

    func child(_ node: xmlNodePtr, _ tag: String) -> xmlNodePtr? {
      var current = xmlFirstElementChild(node)
      while let element = current {
        if name(element) == tag { return element }
        current = xmlNextElementSibling(element)
      }
      return nil
    }

    func elements(_ tags: Set<String>) -> [xmlNodePtr] {
      var result = [xmlNodePtr]()
      func visit(_ first: xmlNodePtr?) {
        var current = first
        while let element = current {
          if tags.contains(name(element)) { result.append(element) }
          visit(xmlFirstElementChild(element))
          current = xmlNextElementSibling(element)
        }
      }
      visit(xmlDocGetRootElement(doc))
      return result
    }

    // Leave mixed content (illustrations, notes, multiple spans) intact.
    private func leaf(_ node: xmlNodePtr) -> xmlNodePtr? {
      guard let child = node.pointee.children, child.pointee.next == nil else { return nil }
      if child.pointee.type == XML_ELEMENT_NODE { return leaf(child) }
      return child.pointee.type == XML_TEXT_NODE ? child : nil
    }
    func text(_ node: xmlNodePtr) -> String {
      guard let content = leaf(node)?.pointee.content else { return "" }
      return String(cString: content).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func replace(_ node: xmlNodePtr, with value: String, source: String? = nil) {
      guard let target = leaf(node), text(node) != value else { return }
      if let source { xmlSetProp(node, "data-pt-source", source) }
      xmlNodeSetContent(target, value)
      changed = true
    }
    func updated() throws -> Data? {
      guard changed else { return nil }
      var bytes: UnsafeMutablePointer<xmlChar>?
      var length: Int32 = 0
      xmlDocDumpMemoryEnc(doc, &bytes, &length, "UTF-8")
      guard let bytes else { throw BookError.invalid }
      defer { xmlFree(bytes) }
      return Data(bytes: bytes, count: Int(length))
    }
  }
}
