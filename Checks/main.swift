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
precondition(scenes.map(\.chapter) == Array(1...10) + Array(85...100))
precondition(novel.chapters[84].title == "Глава XVI" && novel.chapters[85].title == "Глава XVII")
func printBounds(_ file: String) throws -> (width: CGFloat, height: CGFloat) {
  let data = try Data(contentsOf: root.appendingPathComponent(file), options: .mappedIfSafe)
  precondition(data.count >= 24 && data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
  func dimension(_ offset: Int) -> Int {
    data[offset..<(offset + 4)].reduce(0) { $0 * 256 + Int($1) }
  }
  return (CGFloat(dimension(16)), CGFloat(dimension(20)))
}

var bounds: [String: (width: CGFloat, height: CGFloat)] = [:]
for scene in scenes {
  precondition(scene.title?.isEmpty == false && !scene.caption.isEmpty)
  precondition(scene.layers.first?.drawing == .book && scene.layers.count >= 5)
  if (2...10).contains(scene.chapter) || (87...100).contains(scene.chapter) {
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
  precondition(theater.scenes.map(\.chapter) == scenes.map(\.chapter))
  for (a, b) in zip(novel.chapters, packed.chapters) {
    precondition(a.title == b.title && a.part == b.part && a.text == b.text, a.source)
  }
  for scene in theater.scenes {
    try autoreleasepool {
      let pieces = try CardPrint.pieces(scene, load: theater.data)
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
