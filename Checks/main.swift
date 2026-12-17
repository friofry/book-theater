import Foundation

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(
  "Book")
let novel = try Novel.load(root.appendingPathComponent("anna.epub"))
print(novel.title, novel.chapters.count)
precondition(novel.chapters.count == 239)
precondition(novel.chapters[0].text.contains("Мое сокровище"))
precondition(novel.chapters.last!.text.hasSuffix("КОНЕЦ."))
print(novel.chapters[0].text.prefix(180))
let scenes = try JSONDecoder().decode(
  [Illustration].self, from: Data(contentsOf: root.appendingPathComponent("Scenes.json")))
let portraits = try JSONDecoder().decode(
  [Portrait].self, from: Data(contentsOf: root.appendingPathComponent("Portraits.json")))
precondition(portraits.count == 9 && scenes.first?.layers.first?.drawing == .book)
precondition(scenes.map(\.chapter) == Array(1...novel.chapters.count))
precondition(novel.chapters[84].title == "Глава XVI" && novel.chapters[85].title == "Глава XVII")

func checkChapterNumbers(_ novel: Novel) {
  var part = 0
  var local = 0
  for (i, chapter) in novel.chapters.enumerated() {
    if i == 0 || chapter.part != novel.chapters[i - 1].part {
      part += 1
      local = 0
    }
    local += 1
    precondition(chapter.displayTitle == "Глава \(local)" && chapter.displayPart == "Часть \(part)")
    precondition(novel.chapterJump(String(i + 1)) == .start(i))
  }
  precondition(part == 8 && novel.chapterJump("№ 85") == .start(84))
  precondition(novel.chapters[84].label(at: 84, includingPart: true) == "№ 85 · Часть 3 · Глава 16")
  for query in ["", "0", "-1", "240", "85 лет"] { precondition(novel.chapterJump(query) == nil) }
  precondition(ChapterHeading.decimal("Глава IX · 2/3") == "Глава 9 · 2/3")
  precondition(ChapterHeading.decimal("Глава ⅩⅥ") == "Глава 16")
  for title in ["Глава IIII", "Людовик XIV", "Глава 45", "Предисловие"] {
    precondition(ChapterHeading.decimal(title) == title)
  }
  // Exercise both signs of the length delta and a surrogate pair before a saved anchor.
  for (roman, decimal) in [("Глава X", "Глава 10"), ("Глава XVI", "Глава 16")] {
    let first = "Первый абзац. 👋\n"
    let last = "Второй абзац."
    let chapter = Chapter(source: "x", part: "", title: roman, text: first + last)
    let book = Novel(title: "", author: "", chapters: [chapter], theater: nil)
    let anchor = (roman + "\n" + first).utf16.count
    let plate = Place(chapter: 0, offset: ~anchor)
    let after = Place(chapter: 0, offset: anchor)
    let layout = Typesetter(
      book: book, plates: [plate], size: CGSize(width: 600, height: 700), fontSize: 18)
    precondition(layout.page(Place(chapter: 0, offset: 0))?.text == decimal + "\n" + first)
    precondition(layout.page(after)?.text == last && layout.order.next(plate, forward: true) == after)
    precondition(layout.order.resolve(after) == after)
  }
  print("Chapter numbers, jumps and original anchors verified")
}
checkChapterNumbers(novel)
try checkReadingSync(novel)

func printBounds(_ file: String) throws -> (width: CGFloat, height: CGFloat) {
  let data = try Data(contentsOf: root.appendingPathComponent(file), options: .mappedIfSafe)
  precondition(data.count >= 24 && data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
  func dimension(_ offset: Int) -> Int {
    data[offset..<(offset + 4)].reduce(0) { $0 * 256 + Int($1) }
  }
  return (CGFloat(dimension(16)), CGFloat(dimension(20)))
}

try Theater.validate(scenes, chapters: novel.chapters.count)
var bounds: [String: (width: CGFloat, height: CGFloat)] = [:]
for scene in scenes {
  precondition(scene.title?.isEmpty == false && !scene.caption.isEmpty)
  precondition(scene.layers.first?.drawing == .book && scene.layers.count >= 5)
  precondition(scene.layers[0].sheet == "open-book.png")
  precondition(scene.layers.dropFirst().allSatisfy { (457...597).contains($0.axis) })
  if ![1, 85, 86].contains(scene.chapter) {
    let excerpt = (scene.excerpt ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "…"))
    precondition(
      !excerpt.isEmpty && novel.chapters[scene.chapter - 1].text.contains(excerpt),
      "Incorrect excerpt for chapter \(scene.chapter)")
  }
  precondition(FileManager.default.fileExists(atPath: root.appendingPathComponent(scene.file).path))
  for flat in scene.layers {
    precondition(flat.points.count >= 3)
    precondition(flat.delay >= 0 && (flat.width ?? 1) > 0)
    if flat.drawing != .book {
      precondition(flat.lift(at: flat.delay / 1000) == 0)
      precondition(flat.lift(at: flat.delay / 1000 + 0.25) > 0.4)
      precondition(flat.lift(at: flat.delay / 1000 + 0.5) > 1)
      precondition(flat.lift(at: flat.delay / 1000 + Flat.duration + 0.01) == 1)
    }
    let sheet = flat.sheet ?? scene.file
    if bounds[sheet] == nil { bounds[sheet] = try printBounds(sheet) }
    let canvas = bounds[sheet]!
    precondition(
      flat.points.allSatisfy {
        (0...canvas.width).contains($0.x) && (0...canvas.height).contains($0.y)
      }, "Outside source sheet: \(sheet)")
  }
}
let order = PageOrder(chapterCount: 239) { chapter in
  let samplePages = Array(stride(from: 0, to: novel.chapters[chapter].text.utf16.count, by: 600))
  return (scenes.contains(where: { $0.chapter == chapter + 1 }) ? [-1] : []) + samplePages
}
for scene in scenes {
  let plate = Place.start(scene.chapter - 1)
  let before = order.next(plate, forward: false)!
  let after = order.next(plate, forward: true)!
  precondition(
    order.next(before, forward: true) == plate && order.next(after, forward: false) == plate)
  for other in [before, after] {
    for step in 0...100 {
      let p = CGFloat(step) / 100
      let enter = Fold(from: other, to: plate, progress: p)
      let leave = Fold(from: plate, to: other, progress: 1 - p)
      precondition(
        enter.mirrored == leave.mirrored && !enter.destinationOnTop && leave.destinationOnTop)
      precondition(abs(enter.exposure - leave.exposure) < 0.00001)
      if step == 50 {
        precondition(enter.exposure > 0.5 && enter.exposure < 1)
        let moving = scene.layers.filter { $0.drawing != .book }.map {
          $0.lift(opening: enter.incoming)
        }
        precondition(moving.allSatisfy { $0 > 0 && $0 < 1 })
      }
      for panel in scene.layers where panel.drawing != .book {
        let angle = panel.lift(opening: enter.incoming)
        precondition(abs(angle - panel.lift(opening: leave.outgoing)) < 0.00001)
        precondition(angle >= panel.lift(opening: enter.incoming - 0.01))
        if step == 0 { precondition(angle == 0) }
        if step == 100 { precondition(angle == 1) }
      }
    }
  }
}
// A rightward tilt must have the same effect in every reading orientation.
precondition(SceneTilt.aim(x: 0, y: 0, quarterTurns: 0) == .zero)
let rightTilt = SceneTilt.aim(x: 0.13, y: 0, quarterTurns: 0)
precondition(rightTilt == CGPoint(x: 0.0575, y: 0))
precondition(SceneTilt.aim(x: 0, y: -0.13, quarterTurns: 1) == rightTilt)
precondition(SceneTilt.aim(x: -0.13, y: 0, quarterTurns: 2) == rightTilt)
precondition(SceneTilt.aim(x: 0, y: 0.13, quarterTurns: 3) == rightTilt)
precondition(SceneTilt.aim(x: 0.9, y: -0.7, quarterTurns: 0) == CGPoint(x: 0.115, y: 0.0525))

var arrival = Arrival()
precondition(!arrival.commit(.cover, completed: true))
let plate = order.next(.cover, forward: true)!
precondition(plate.isPlate)
precondition(!arrival.commit(plate, completed: false))
precondition(arrival.current == .cover)
precondition(arrival.commit(plate, completed: true))
precondition(!arrival.commit(plate, completed: true))
let first = order.next(plate, forward: true)!
precondition(first == Place(chapter: 0, offset: 0))
precondition(!arrival.commit(first, completed: true))
precondition(arrival.commit(order.next(first, forward: false)!, completed: true))
var page = Place.cover
var count = 0
while let next = order.next(page, forward: true) {
  precondition(next > page && order.next(next, forward: false) == page)
  count += 1
  page = next
}
precondition(page.chapter == 238)
print(
  "OK: \(count) simulated page turns and reverse lookups, cancelled arrival, replay, \(scenes.count) scenes, \(portraits.count) portraits."
)

// Exercise the very same EPUB that ships in the app, independently of
// the loose PNGs, including native rendering of each archived scene.
if let path = CommandLine.arguments.dropFirst().first {
  let packed = try Novel.load(URL(fileURLWithPath: path))
  precondition(novel.theater == nil && packed.chapters.count == novel.chapters.count)
  guard let theater = packed.theater else { fatalError("Missing embedded scenes") }
  try checkWorkshop(theater)
  try checkFirstEdition(Array(CommandLine.arguments.dropFirst()), book: packed)
  precondition(theater.scenes.map(\.chapter) == scenes.map(\.chapter))
  precondition(Set(theater.scenes.map(\.place)).count == packed.chapters.count)
  precondition(Set(portraits.map(\.name)).count == portraits.count)
  let gallery = GalleryIndex(book: packed, chapters: theater.scenes.map { $0.place.chapter })
  precondition(gallery.parts.count == 8)
  precondition(gallery.parts.flatMap(\.chapters) == Array(packed.chapters.indices))
  let secondPart = gallery.parts[1].chapters[0]
  let sparse = GalleryIndex(book: packed, chapters: [0, 0, secondPart, secondPart + 2])
  precondition(sparse.parts.count == 2 && sparse.items[0] == [0, 1])
  precondition(sparse.parts[1].chapters == [secondPart, secondPart + 2])
  precondition(sparse.items[secondPart] == [2])
  print("Gallery: 8 parts, 239 chapters, repeated and missing chapter illustrations passed.")
  for staticPath in CommandLine.arguments.dropFirst(2) {
    let light = try Novel.load(URL(fileURLWithPath: staticPath))
    precondition(light.theater == nil && light.chapters.count == novel.chapters.count)
    for (a, b) in zip(novel.chapters, light.chapters) {
      precondition(a.title == b.title && a.part == b.part && a.text == b.text, a.source)
    }
  }
  for (a, b) in zip(novel.chapters, packed.chapters) {
    precondition(a.title == b.title && a.part == b.part && a.text == b.text, a.source)
  }
  for scene in theater.scenes {
    try autoreleasepool {
      let pieces = try CardPrint.pieces(scene, in: packed, load: theater.data)
      if scene.chapter == 8 {
        let plain = try CardPrint.pieces(scene, load: theater.data)
        precondition(pieces[0].pageSurface != nil && pieces[0].castShadow() == nil)
        precondition(
          !CFEqual(plain[0].image.dataProvider!.data, pieces[0].image.dataProvider!.data))
        precondition(CFEqual(plain[1].image.dataProvider!.data, pieces[1].image.dataProvider!.data))
        let shadow = pieces[1].castShadow()!
        precondition((shadow.dataProvider!.data! as Data).contains { $0 != 0 })
      }
      precondition(pieces.count == scene.layers.count)
      for piece in pieces {
        precondition(piece.x - piece.size.width / 2 >= -28)
        precondition(piece.x + piece.size.width / 2 <= 2052)
        precondition(piece.flat.axis - piece.size.height >= -253)
      }
      let preview = try CardPrint.preview(pieces, width: 480)
      precondition(preview.width == 480)
    }
  }
  print(
    "Round trip: \(packed.chapters.count) chapters unchanged, \(theater.scenes.count) animated scenes rendered."
  )
}

// Never execute the real Mail script in checks. An inert handler verifies
// the argument types, order and preservation of untrusted book metadata.
precondition(Kindle.address("  reader_1@KINDLE.com\n") == "reader_1@kindle.com")
for address in [
  "@kindle.com", "a@kindle.com.net", "a@b@kindle.com", "a b@kindle.com",
  "x@kindle.com\nBcc:other@kindle.com", "a@kindle.com,b@kindle.com", "a..b@kindle.com",
] {
  precondition(Kindle.address(address) == nil)
}
let file = URL(
  fileURLWithPath: CommandLine.arguments.dropFirst(3).first
    ?? root.appendingPathComponent("anna.epub").path)
let job = try Kindle.Delivery(
  url: file, title: "Анна «Книга»\n\" & return", recipient: "reader@kindle.com")
precondition(job.title == "Анна «Книга» \" & return")
var scriptError: NSDictionary?
let mail = NSAppleScript(source: Kindle.script)!
let compiled = mail.compileAndReturnError(&scriptError)
precondition(compiled, String(describing: scriptError))
let probe = NSAppleScript(source: Kindle.senderScript)!
let probeCompiled = probe.compileAndReturnError(&scriptError)
precondition(probeCompiled, String(describing: scriptError))
let configured = ["sender@example.org", "other@example.org"]
let preferred = try Kindle.resolve("SENDER@example.org", in: configured)
precondition(preferred == configured[0])
let missing = try? Kindle.resolve("unknown@example.org", in: configured)
precondition(missing == nil)
let automatic = try Kindle.resolve("", in: configured)
precondition(automatic.isEmpty)
let echo = NSAppleScript(
  source: """
    on deliver(filePath, recipientAddress, bookTitle, senderAddress)
      return {filePath, recipientAddress, bookTitle, senderAddress}
    end deliver
    """)!
let args = echo.executeAppleEvent(Kindle.request(job, sender: preferred), error: &scriptError)
precondition(scriptError == nil, String(describing: scriptError))
precondition(job.url != file && args.atIndex(1)?.stringValue == job.url.path)
precondition(args.atIndex(2)?.stringValue == job.recipient)
precondition(args.atIndex(3)?.stringValue == job.title)
precondition(args.atIndex(4)?.stringValue == preferred)
print("Kindle: recipient validation, Mail script compilation and local argument round trip passed.")

do {
  try Kindle.checkPermission(["NSAppleScriptErrorNumber": -1743])
  preconditionFailure("Missing Apple Events permission was ignored")
} catch Kindle.DeliveryError.denied {}

// Only local parsing and MIME construction. Never contact Google or send a book.
let client = try Gmail.Client.read(
  Data(
    #"{"installed":{"client_id":"test.apps.googleusercontent.com","client_secret":"placeholder"}}"#
      .utf8))
let login = Gmail.Login(client: client, redirect: "http://127.0.0.1:43120/")
let query = URLComponents(url: login.authorization, resolvingAgainstBaseURL: false)!.queryItems!
precondition(
  query.filter { $0.name == "scope" }.map(\.value) == ["https://www.googleapis.com/auth/gmail.send"]
)
precondition(query.contains { $0.name == "code_challenge_method" && $0.value == "S256" })
precondition(!login.authorization.absoluteString.contains(login.verifier))
precondition((try? login.code("/?code=test&state=wrong")) == nil)
precondition((try? login.code("/?code=test&state=\(login.state)&state=wrong")) == nil)
precondition((try? login.code("/?state=\(login.state)&error=access_denied")) == nil)
precondition((try? login.code("/?state=\(login.state)&code=test")) == "test")
let mime = try Gmail.message(job)
precondition(mime.starts(with: Data("To: reader@kindle.com\r\nSubject: =?UTF-8?B?".utf8)))
let marker = Data("Content-Transfer-Encoding: base64\r\n\r\n".utf8)
let start = mime.range(of: marker)!.upperBound
let end = mime.range(of: Data("\r\n--paper-".utf8), in: start..<mime.endIndex)!.lowerBound
let originalFile = try Data(contentsOf: job.url)
let expected = try NumberedEPUB.data(from: file)
precondition(originalFile == expected)
var sent = try Archive(job.url)
let nav = String(decoding: try sent.read("nav.xhtml"), as: UTF8.self)
for (index, c) in novel.chapters.enumerated() {
  let html = String(decoding: try sent.read(c.source), as: UTF8.self)
  let label = c.label(at: index, includingPart: true)
  precondition(html.contains("<title>\(label)</title>"))
  precondition(html.contains(">\(c.displayPart)</h2>") && html.contains(">\(c.label(at: index))</h3>"))
  precondition(nav.contains("href=\"\(c.source)\">\(label)</a>"))
}
let reexport = try NumberedEPUB.data(from: job.url)
precondition(reexport == originalFile)
print("Kindle: 239 title, chapter, part and navigation labels verified, repeat export unchanged.")
precondition(
  Data(base64Encoded: mime[start..<end], options: .ignoreUnknownCharacters) == originalFile)
print("Gmail: send-only scope, PKCE, callback validation and exact EPUB attachment passed.")
