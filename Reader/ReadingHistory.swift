import CryptoKit
import Foundation

extension Novel {
  // Different illustrated editions can share offsets only if their text,
  // heading lengths and chapter boundaries agree.
  var readingID: String {
    var hash = SHA256()
    for chapter in chapters {
      hash.update(data: Data(chapter.title.utf8))
      hash.update(data: Data([0]))
      hash.update(data: Data(chapter.text.utf8))
      hash.update(data: Data([0]))
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
  }
}

struct ReadingLog: Codable, Equatable {
  struct Event: Codable, Equatable {
    var point: Place
    var time: Int64
    var device: UUID
    var percent: Int = 0
    var removed = false

    func supersedes(_ old: Event?) -> Bool {
      guard let old else { return true }
      if time != old.time { return time > old.time }
      // Legacy saves have no timestamp. Only for this first import prefer
      // the furthest saved position, never a freshly opened cover.
      if time == 0 && point != old.point { return point > old.point }
      if removed != old.removed { return removed }
      return device.uuidString > old.device.uuidString
    }
  }

  struct State: Codable, Equatable {
    var cursor: Event?
    var marks: [Place: Event] = [:]
    var bookmarks: [Place] { marks.values.filter { !$0.removed }.map(\.point).sorted() }

    mutating func merge(_ other: State) {
      if let event = other.cursor, event.supersedes(cursor) { cursor = event }
      for (place, mark) in other.marks where mark.point == place && mark.supersedes(marks[place]) {
        marks[place] = mark
      }
    }
  }
  var books: [String: State] = [:]

  mutating func merge(_ other: ReadingLog) {
    for (id, state) in other.books { books[id, default: State()].merge(state) }
  }

  // Each device owns a separate file. A write from an offline device never
  // replaces another device's changes. Deleted bookmarks retain their event.
  func exchange(in folder: URL, device: UUID) throws -> ReadingLog {
    let prefix = "Reading-"
    let own = folder.appendingPathComponent(prefix + device.uuidString + ".json")
    let fm = FileManager.default
    var incoming = ReadingLog()
    var existing: ReadingLog?
    let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    for file in files {
      let name = file.deletingPathExtension().lastPathComponent
      guard file.pathExtension == "json", name.hasPrefix(prefix),
        let writer = UUID(uuidString: String(name.dropFirst(prefix.count)))
      else { continue }
      do {
        let remote = try CloudShelf.read(file) { url in
          let info = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey])
          guard info.isSymbolicLink != true, let size = info.fileSize, size < 4_000_000 else {
            throw CloudShelf.Issue.damaged
          }
          return try JSONDecoder().decode(ReadingLog.self, from: Data(contentsOf: url))
        }
        if writer == device { existing = remote }
        incoming.merge(remote)
      } catch CloudShelf.Issue.waiting where writer != device { continue }
    }
    var outgoing = existing ?? ReadingLog()
    outgoing.merge(self)
    if !outgoing.books.isEmpty && existing != outgoing {
      try CloudShelf.write(JSONEncoder().encode(outgoing), to: own)
    }
    return incoming
  }
}

@MainActor
final class ReadingHistory {
  static let shared = ReadingHistory()
  static let edited = Notification.Name("PaperTheatreReadingChanged")
  private let defaults: UserDefaults
  private let device: UUID
  private var local: ReadingLog
  private var merged: ReadingLog
  private var aliases: [String: String]
  private var tick: Int64 = 0
  private var encoder: JSONEncoder { JSONEncoder() }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    device = defaults.string(forKey: "reading.device").flatMap(UUID.init(uuidString:)) ?? UUID()
    defaults.set(device.uuidString, forKey: "reading.device")
    aliases = defaults.dictionary(forKey: "reading.aliases") as? [String: String] ?? [:]
    func read(_ name: String) -> ReadingLog {
      defaults.data(forKey: name).flatMap { try? JSONDecoder().decode(ReadingLog.self, from: $0) }
        ?? ReadingLog()
    }
    local = read("reading.local")
    merged = read("reading.merged")
    merged.merge(local)
  }

  func registered(_ key: String) -> Bool { aliases[key] != nil }

  func register(key: String, id: String) {
    guard aliases[key] != id else { return }
    let migrate = aliases[key] == nil
    aliases[key] = id
    defaults.set(aliases, forKey: "reading.aliases")
    var legacy = ReadingLog.State()
    if migrate {
      if let data = defaults.data(forKey: key + ".place"),
        let point = try? JSONDecoder().decode(Place.self, from: data), point != .cover
      {
        legacy.cursor = .init(
          point: point, time: 0, device: device, percent: defaults.integer(forKey: key + ".percent")
        )
      }
      if let data = defaults.data(forKey: key + ".marks"),
        let points = try? JSONDecoder().decode([Place].self, from: data)
      {
        for point in points { legacy.marks[point] = .init(point: point, time: 0, device: device) }
      }
    }
    if legacy.cursor != nil || !legacy.marks.isEmpty {
      record(legacy, id: id)
    } else {
      mirror(id)
    }
  }

  func state(_ id: String) -> ReadingLog.State { merged.books[id] ?? .init() }

  private func timestamp(_ previous: Int64?) -> Int64 {
    tick = max(Int64(Date().timeIntervalSince1970 * 1000), tick + 1, (previous ?? 0) + 1)
    return tick
  }

  func save(_ point: Place, percent: Int, id: String) {
    let stamp = timestamp(state(id).cursor?.time)
    record(
      .init(cursor: .init(point: point, time: stamp, device: device, percent: percent)), id: id)
  }

  func bookmark(_ point: Place, removed: Bool, id: String) {
    let stamp = timestamp(state(id).marks[point]?.time)
    record(
      .init(marks: [point: .init(point: point, time: stamp, device: device, removed: removed)]),
      id: id)
  }

  private func record(_ change: ReadingLog.State, id: String) {
    local.books[id, default: .init()].merge(change)
    merged.books[id, default: .init()].merge(change)
    defaults.set(try? encoder.encode(local), forKey: "reading.local")
    persist()
    mirror(id)
    NotificationCenter.default.post(name: Self.edited, object: nil)
  }

  private func persist() {
    defaults.set(try? encoder.encode(merged), forKey: "reading.merged")
  }

  private func mirror(_ id: String) {
    let book = state(id)
    for (key, value) in aliases where value == id {
      if let cursor = book.cursor {
        defaults.set(try? encoder.encode(cursor.point), forKey: key + ".place")
        defaults.set(min(100, max(0, cursor.percent)), forKey: key + ".percent")
      }
      defaults.set(try? encoder.encode(book.bookmarks), forKey: key + ".marks")
    }
  }

  func sync(in folder: URL) async throws -> Bool {
    let snapshot = local
    let writer = device
    let incoming = try await Task.detached(priority: .utility) {
      try snapshot.exchange(in: folder, device: writer)
    }.value
    let before = merged
    merged.merge(incoming)
    guard before != merged else { return false }
    persist()
    for id in incoming.books.keys where before.books[id] != merged.books[id] { mirror(id) }
    return true
  }
}

extension Place {
  func validated(in book: Novel) -> Place? {
    if self == .cover { return self }
    guard book.chapters.indices.contains(chapter) else { return nil }
    let item = book.chapters[chapter]
    guard textOffset <= item.title.utf16.count + 1 + item.text.utf16.count else { return nil }
    return self
  }
}
