import Foundation
import ImageIO

// A new edition is separate from the imported source. Use the same pagination
// text as the reader, even when the source uses nested XHTML directories.
struct Production {
  let book: Novel
  let art: Repertory
  let cast: CastDraft

  func publish(_ chapters: [Int], progress: (Int) -> Void) throws -> (URL, URL) {
    let selection =
      cast.selection ?? IllustrationSelection(first: 1, last: book.chapters.count, count: 1)
    guard selection.valid(for: book), cast.ready, cast.approved,
      cast.valid(cast.directions, for: chapters)
    else { throw BookError.invalid }
    let schedule = IllustrationSchedule(book, selection: selection, positions: cast.positions)
    guard cast.selection == nil || schedule.numbers == chapters else { throw BookError.invalid }
    guard cast.finishedCount > 0 else { throw WorkshopError.noDrawing }
    let scenes = try cast.finished.sorted { $0.chapter < $1.chapter }.map {
      try schedule.position(art.stage($0, draft: cast))
    }
    try Theater.validate(scenes, chapters: book.chapters.count)
    let output = art.assets.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    var success = false
    defer { if !success { try? FileManager.default.removeItem(at: output) } }
    var zip = try EPUBWriter()
    var manifest = ""
    var spine = ""
    var toc = ""
    let prefix = Theater.directory + "/"
    let uuid = UUID().uuidString
    let modified = ISO8601DateFormatter().string(from: Date())
    func escape(_ value: String) -> String {
      value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
    func xhtml(_ title: String, _ body: String) -> Data {
      Data(
        "<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\"><head><title>\(escape(title))</title></head><body>\(body)</body></html>"
          .utf8)
    }
    func item(_ id: String, _ name: String, _ type: String, _ extra: String = "") -> String {
      "<item id=\"\(id)\" href=\"\(name)\" media-type=\"\(type)\" \(extra)/>"
    }
    func package(_ manifest: String) -> Data {
      Data(
        """
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="uid">urn:uuid:\(uuid)</dc:identifier>
        <dc:title>\(escape(book.title))</dc:title><dc:creator>\(escape(book.author))</dc:creator><dc:language>und</dc:language>
        <meta property="dcterms:modified">\(modified)</meta></metadata>
        <manifest>\(manifest)</manifest><spine>\(spine)</spine></package>
        """.utf8)
    }
    try zip.add(
      "META-INF/container.xml",
      Data(
        """
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
        """.utf8))
    let indexed = Dictionary(uniqueKeysWithValues: scenes.map { ($0.place, $0) })
    for (i, c) in book.chapters.enumerated() {
      try Task.checkCancellation()
      let n = i + 1
      var body = ""
      func insertPlate(at offset: Int) throws {
        guard let scene = indexed[Place(chapter: i, offset: ~offset)] else { return }
        let name = prefix + "plate-\(scene.plateNumber).jpg"
        let image = try autoreleasepool {
          let parts = try CardPrint.pieces(scene, in: book, load: art.bytes)
          return try CardPrint.preview(parts, width: 720, opaque: true, trim: true).jpeg()
        }
        try zip.add(name, image)
        manifest += item("p\(scene.plateNumber)", name, "image/jpeg")
        body +=
          "<div style=\"text-align:center\"><img style=\"width:88%\" src=\"\(name)\" alt=\"\(escape(scene.caption))\"/></div>"
      }
      try insertPlate(at: 0)
      if !c.part.isEmpty { body += "<h2>\(escape(c.part))</h2>" }
      body += "<h3>\(escape(c.title))</h3>"
      var offset = c.title.utf16.count + 1
      for paragraph in c.publicationParagraphs {
        try insertPlate(at: offset)
        body += "<p>\(escape(paragraph))</p>"
        offset += paragraph.utf16.count + 1
      }
      let name = "c\(n).xhtml"
      try zip.add(name, xhtml(c.title, body))
      manifest += item("c\(n)", name, "application/xhtml+xml")
      spine += "<itemref idref=\"c\(n)\"/>"
      toc += "<li><a href=\"\(name)\">\(escape(c.title))</a></li>"
      progress(n)
    }
    try zip.add("nav.xhtml", xhtml(book.title, "<nav epub:type=\"toc\"><ol>\(toc)</ol></nav>"))
    manifest += item("nav", "nav.xhtml", "application/xhtml+xml", "properties=\"nav\"")
    let plain = output.appendingPathComponent("Kindle.epub")
    let live = output.appendingPathComponent("Theatre.epub")
    try autoreleasepool {
      var light = zip
      try light.add("book.opf", package(manifest))
      try light.finish().write(to: plain, options: .atomic)
    }
    let fallback = "fallback=\"p\(scenes[0].plateNumber)\""
    try zip.add(prefix + "Scenes.json", JSONEncoder().encode(scenes))
    manifest += item("sets", prefix + "Scenes.json", "application/json", fallback)
    for (i, name) in Set(scenes.flatMap(\.sheets)).sorted().enumerated() {
      let heic = name.hasSuffix(".heic")
      try zip.add(prefix + name, art.bytes(name))
      manifest += item(
        "a\(i)", prefix + name, heic ? "image/heic" : "image/png", heic ? fallback : "")
    }
    try zip.add("book.opf", package(manifest))
    try zip.finish().write(to: live, options: .atomic)
    let edition = try Novel.load(live)
    guard edition.theater?.scenes.count == scenes.count,
      edition.chapters.count == book.chapters.count
    else { throw BookError.invalid }
    success = true
    return (live, plain)
  }
}
