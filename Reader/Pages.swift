import Foundation

// Text offsets are UTF-16 indices, so a font change can reflow a chapter without losing the reader’s place.
struct Place: Codable, Hashable, Comparable {
  let chapter: Int
  let offset: Int
  static let cover = Place(chapter: -1, offset: 0)
  static func start(_ index: Int) -> Place { Place(chapter: index, offset: -1) }
  static func < (lhs: Place, rhs: Place) -> Bool {
    (lhs.chapter, lhs.textOffset, lhs.offset) < (rhs.chapter, rhs.textOffset, rhs.offset)
  }
  // Negative offsets mark a plate just before its text. The opening plate stays -1.
  var isPlate: Bool { chapter >= 0 && offset < 0 }
  var textOffset: Int { isPlate ? ~offset : offset }
}

// Chapter indices are zero-based. Identical chapter titles in different parts
// never share a group. Each item retains its index in the source gallery.
struct GalleryIndex {
  struct Part: Identifiable {
    let id: Int
    let title: String
    var chapters: [Int]
  }
  let parts: [Part]
  let items: [Int: [Int]]

  init(book: Novel, chapters: [Int]) {
    let groups = Dictionary(grouping: chapters.indices) { chapters[$0] }
    items = groups
    var result = [Part]()
    var start = 0
    for i in book.chapters.indices {
      let title = book.chapters[i].part
      if i == 0 || title != book.chapters[i - 1].part { start = i }
      guard groups[i] != nil else { continue }
      if result.last?.id != start {
        result.append(Part(id: start, title: title.isEmpty ? "Без части" : title, chapters: []))
      }
      result[result.count - 1].chapters.append(i)
    }
    parts = result
  }
}

struct PageOrder {
  let chapterCount: Int
  let offsets: (Int) -> [Int]
  func resolve(_ position: Place) -> Place {
    guard (0..<chapterCount).contains(position.chapter) else { return .cover }
    let starts = offsets(position.chapter)
    return Place(
      chapter: position.chapter,
      offset: starts.last(where: { Place(chapter: position.chapter, offset: $0) <= position })
        ?? starts[0])
  }
  func next(_ page: Place, forward: Bool) -> Place? {
    if page == .cover { return forward ? resolve(.start(0)) : nil }
    let starts = offsets(page.chapter)
    if let i = starts.firstIndex(of: page.offset) {
      let candidate = i + (forward ? 1 : -1)
      if starts.indices.contains(candidate) {
        return Place(chapter: page.chapter, offset: starts[candidate])
      }
    }
    if forward && page.chapter + 1 == chapterCount { return nil }
    return resolve(
      Place(chapter: page.chapter + (forward ? 1 : -1), offset: forward ? -1 : Int.max))
  }
}

struct Illustration: Codable {
  let chapter: Int
  let file: String
  let title: String?
  let caption: String
  let excerpt: String?
  let layers: [Flat]
  var anchor: Int?
  var number: Int?
  var plateNumber: Int { number ?? chapter }
  var place: Place { Place(chapter: chapter - 1, offset: ~(anchor ?? 0)) }
}
struct Portrait: Decodable {
  let name: String
  let detail: String
  let colors: [String]
}

// Only a completed turn may change the saved reading position.
struct Arrival {
  private(set) var current: Place?
  mutating func commit(_ page: Place, completed: Bool) -> Bool {
    guard completed, current != page else { return false }
    current = page
    return page.isPlate
  }
}

// Coordinates are in the print's native pixels. The hinge can sit in front
// of the printed object, and scenery can extend above the source sheet.
struct Flat: Codable {
  enum Drawing: String, Codable {
    case book, print
  }
  let drawing: Drawing?
  // Optional atlas override for independently illustrated scenery and props.
  let sheet: String?
  let delay: Double
  let axis: CGFloat
  let center: CGFloat?
  let width: CGFloat?
  let path: String
  var points: [CGPoint] {
    path.split(separator: " ").compactMap { pair in
      let xy = pair.split(separator: ",").compactMap { Double($0) }
      guard xy.count == 2 else { return nil }
      return CGPoint(x: xy[0], y: xy[1])
    }
  }

  // During a turn the hinge is constrained by the sheet. There is no clock
  // or spring here, so retracing a drag gives exactly the same angles.
  func lift(opening: CGFloat) -> CGFloat {
    if drawing == .book { return 1 }
    let lag = min(delay / 3200, 0.35)
    let t = min(1, max(0, (opening - lag) / 0.65))
    return t * t * (3 - 2 * t)
  }

  static let duration = 1.36

  // A damped hinge, with a small recoil against the paper stop.
  func lift(at seconds: Double) -> CGFloat {
    if drawing == .book { return 1 }
    let t = max(0, (seconds - delay / 1000) / Self.duration)
    if t >= 1 { return 1 }
    return 1 - exp(-6 * t) * (cos(7 * t) + 6.0 / 7 * sin(7 * t))
  }
}

// The illustrated leaf stays live beneath the moving sheet. A reverse
// turn between the same two pages traverses identical geometry backwards.
struct Fold {
  let destinationOnTop: Bool
  let mirrored: Bool
  let exposure: CGFloat
  let outgoing: CGFloat
  let incoming: CGFloat

  init(from: Place, to: Place, progress: CGFloat) {
    let p = min(1, max(0, progress))
    let forward = to > from
    destinationOnTop = from.isPlate == to.isPlate ? !forward : from.isPlate
    mirrored = destinationOnTop == forward
    let uncovered = destinationOnTop ? 1 - p : p
    // Pull the sheet clear of the nearest figures while they are still
    // rising. On closing the same space lets them fold before being covered.
    exposure = from.isPlate || to.isPlate ? uncovered * (1.64 - 0.64 * uncovered) : uncovered
    // Keep the set in motion while the uncovered area grows or shrinks.
    func opening(_ fraction: CGFloat) -> CGFloat {
      max(0, min(1, (fraction - 0.16) / 0.84))
    }
    outgoing = opening(1 - p)
    incoming = opening(p)
  }
}

// Map the display normal relative to its resting orientation to the same
// viewing angles as the pointer. Saturate at roughly 15 degrees of tilt.
enum SceneTilt {
  static func aim(x: Double, y: Double, quarterTurns: Int) -> CGPoint {
    var horizontal = x, vertical = y
    switch quarterTurns {
    case 1: (horizontal, vertical) = (-y, x)
    case 2: (horizontal, vertical) = (-x, -y)
    case 3: (horizontal, vertical) = (y, -x)
    default: break
    }
    func bounded(_ value: Double) -> Double { max(-1, min(1, value / 0.26)) }
    return CGPoint(x: bounded(horizontal) * 0.115, y: -bounded(vertical) * 0.0525)
  }
}
