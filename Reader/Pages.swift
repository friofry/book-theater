import Foundation

// Text offsets are UTF-16 indices, so a font change can reflow a chapter without losing the reader’s place.
struct Place: Codable, Hashable, Comparable {
  let chapter: Int
  let offset: Int
  static let cover = Place(chapter: -1, offset: 0)
  static func start(_ index: Int) -> Place { Place(chapter: index, offset: -1) }
  static func < (lhs: Place, rhs: Place) -> Bool {
    (lhs.chapter, lhs.offset) < (rhs.chapter, rhs.offset)
  }
  var isPlate: Bool { chapter >= 0 && offset == -1 }
}

struct PageOrder {
  let chapterCount: Int
  let offsets: (Int) -> [Int]
  func resolve(_ position: Place) -> Place {
    guard (0..<chapterCount).contains(position.chapter) else { return .cover }
    let starts = offsets(position.chapter)
    return Place(
      chapter: position.chapter, offset: starts.last(where: { $0 <= position.offset }) ?? starts[0])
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

struct Illustration: Decodable {
  let chapter: Int
  let file: String
  let title: String?
  let caption: String
  let excerpt: String?
  let layers: [Flat]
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
struct Flat: Decodable {
  enum Drawing: String, Decodable {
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
