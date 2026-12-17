import CryptoKit
import Foundation
import ImageIO

struct Actor: Codable, Hashable {
  static let limit = 64
  var name: String
  var detail: String
  var costume: Int
  var portrait: String?
  // A face reference is not a full-length figure for the stage.
  var portraitIndex: Int?
  // Older series use their saved costume when no portrait is available.
  var needsPortrait: Bool?
  var question: String?
  var answer: String?
  var aliases: [String]?

  var names: [String] { [name] + (aliases ?? []) }
  static func key(_ name: String) -> String {
    name.lowercased().replacingOccurrences(of: "ё", with: "е")
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
}

// Coordinates are in the same print space as the original hand-staged scenes.
struct Placement: Codable {
  let x: Int
  let foot: Int
  let height: Int

  var valid: Bool {
    (310...1710).contains(x) && (495...595).contains(foot) && (80...620).contains(height)
  }
}

struct Staging: Codable {
  var mood: String
  var gesture: String
  var palette: String
  let figures: [Placement]
  let prop: Placement?

  func valid(for count: Int) -> Bool {
    figures.count == count && figures.allSatisfy(\.valid) && prop?.valid != false
      && [mood, gesture, palette].allSatisfy {
        (1...500).contains($0.trimmingCharacters(in: .whitespacesAndNewlines).count)
      }
  }

  // Only resolve a prop relative to the locally assigned set filename.
  static func propName(for set: String) -> String {
    set.replacingOccurrences(of: "-set-", with: "-prop-")
  }
}
struct Direction: Codable {
  let chapter: Int
  var title: String
  var caption: String
  let setting: Int
  let actors: [Int]
  var staging: Staging?
}
// The candidate stays separate until the reader accepts it, including across restarts.
struct IllustrationRevision: Codable {
  let number: Int
  let feedback: String
  var proposal: Direction?
  var backdrop: String?
  var figures: [Int: String] = [:]
  var additions: [Actor]?
}

struct CastDraft: Codable {
  var actors: [Actor]
  var style: String = "Бумажный театр, цветная гравюра"
  var notes: String = ""
  var approved = false
  var directions: [Direction] = []
  var request: String?
  var task: String?
  var pendingChapters: [Int]?
  var expectsStaging: Bool?
  var storyboard: Storyboard?
  var portraitSheets: Bool?
  var selection: IllustrationSelection?
  var positions: [Int: [Int]]?
  var gaps: [Int]?
  var originals: [Int: Illustration]?
  var pendingFill: IllustrationFill?
  var revision: IllustrationRevision?
  var seriesID: UUID?
  var seriesName: String?
  var plannedSelection: IllustrationSelection?
  var referenceIndices: [Int]?
  var matchOriginals: Bool?
  var independent: Bool?
  var sceneFigures: [Int: [Int: String]]?

  var finished: [Direction] {
    let holes = Set(gaps ?? [])
    return directions.filter { !holes.contains($0.chapter) }
  }

  var finishedCount: Int { finished.count }

  mutating func checkArtwork(in art: Repertory) {
    guard approved, request == nil else { return }
    var missing = Set(gaps ?? [])
    let embedded = Set(art.published?.scenes.flatMap(\.sheets) ?? [])
    func exists(_ file: String) -> Bool {
      embedded.contains(file)
        || FileManager.default.isReadableFile(
          atPath: art.assets.appendingPathComponent(file).path)
    }
    for item in directions where originals?[item.chapter] == nil {
      let n = item.chapter
      if let file = customSets[n] {
        if !exists(file) || (item.staging?.prop != nil && !exists(Staging.propName(for: file)))
          || item.actors.contains(where: { sceneFigures?[n]?[$0].map(exists) != true })
        {
          missing.insert(n)
        }
      } else if gaps == nil && artworkReport != nil {
        missing.insert(n)
      }
    }
    gaps = missing.sorted()
    if !missing.isEmpty {
      artworkReport =
        "Готово · \(finishedCount). Без полного комплекта рисунков · \(missing.count). В издание войдут только готовые сцены."
    }
  }

  var displayName: String {
    if let name = seriesName, !name.isEmpty { return name }
    if matchOriginals == true { return "В стиле книги" }
    return style.isEmpty ? "Бумажный театр" : style
  }

  func referenceSelection(in book: Novel) -> [Int] {
    guard matchOriginals == true else { return [] }
    return referenceIndices ?? Array(book.pictures.indices.prefix(3))
  }

  var styleSamples: [Illustration] {
    guard matchOriginals != true, let originals, !originals.isEmpty else { return [] }
    let keys = originals.keys.sorted()
    return Set([0, keys.count / 2, keys.count - 1]).sorted().compactMap { originals[keys[$0]] }
  }

  // Job IDs shift when the density changes. Use the remapped originals for a fill.
  func samples(near ids: [Int]) -> [Illustration] {
    guard let originals = pendingFill?.originals ?? originals, !ids.isEmpty else {
      return styleSamples
    }
    let keys = originals.keys.sorted()
    var examples = [Illustration]()
    for index in [0, ids.count / 2, ids.count - 1] {
      if let key = keys.last(where: { $0 <= ids[index] }), let sample = originals[key],
        !examples.contains(where: { $0.place == sample.place })
      {
        examples.append(sample)
      }
    }
    for sample in styleSamples where !examples.contains(where: { $0.place == sample.place }) {
      examples.append(sample)
    }
    return Array(examples.prefix(3))
  }

  static func newSeries(
    named name: String, originals: [Int]?, plan: IllustrationSelection, actors: [Actor]
  ) -> CastDraft {
    var copy = CastDraft(actors: actors)
    copy.independent = true
    copy.seriesID = UUID()
    copy.seriesName = name
    copy.plannedSelection = nil
    copy.selection = plan
    copy.approved = false
    copy.matchOriginals = originals != nil
    copy.referenceIndices = originals
    copy.style = originals == nil ? name : "В технике и палитре иллюстраций оригинального издания"
    for i in copy.actors.indices {
      copy.actors[i].portrait = nil
      copy.actors[i].portraitIndex = nil
      copy.actors[i].needsPortrait = true
    }
    return copy
  }

  // The editor follows committed paragraph anchors even while planning more illustrations.
  func drawingSchedule(in book: Novel) -> IllustrationSchedule? {
    guard let selection, selection.valid(for: book) else { return nil }
    return IllustrationSchedule(book, selection: selection, positions: positions)
  }

  func acceptingRevision() throws -> CastDraft {
    var copy = self
    copy.actors += revision?.additions ?? []
    guard let revision, let item = revision.proposal, let backdrop = revision.backdrop,
      copy.ready, copy.valid([item], for: [revision.number]), pendingFill == nil,
      Set(revision.figures.keys) == Set(item.actors),
      let index = directions.firstIndex(where: { $0.chapter == revision.number })
    else { throw WorkshopError.shape }
    copy.directions[index] = item
    copy.originals?[item.chapter] = nil
    copy.customSets[item.chapter] = backdrop
    var overrides = sceneFigures ?? [:]
    let previous = (overrides[item.chapter] ?? [:]).filter { item.actors.contains($0.key) }
    overrides[item.chapter] = previous.merging(revision.figures) { _, new in new }
    copy.sceneFigures = overrides
    copy.gaps?.removeAll { $0 == item.chapter }
    copy.revision = nil
    copy.artworkReport =
      "Изменён один рисунок в черновике. Чтобы обновить книгу на полке, создайте издание."
    return copy
  }

  mutating func resetPlan() {
    storyboard = nil
    portraitSheets = nil
    directions = []
    customSets = [:]
    positions = nil
    gaps = nil
    originals = nil
    pendingFill = nil
    revision = nil
    sceneFigures = nil
    artworkReport = nil
  }
  var artworkReport: String?
  var customSets: [Int: String] = [:]

  var canApprove: Bool {
    ready
      && actors.allSatisfy {
        $0.portrait != nil || (matchOriginals != true && $0.needsPortrait != true)
      }
  }

  var ready: Bool {
    (1...Actor.limit).contains(actors.count)
      && Set(actors.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        .count == actors.count
      && actors.allSatisfy {
        !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.name.count <= 100
          && $0.detail.count <= 800 && ($0.question?.count ?? 0) <= 400
          && Repertory.roles.indices.contains($0.costume)
      }
  }

  func localPlan(_ book: Novel, chapters: [Int]) -> [Direction] {
    chapters.map { n in
      let c = book.chapters[n - 1]
      let text = c.text.lowercased()
      let counts = actors.map { actor -> Int in
        let name = actor.name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let first = name.split(separator: " ").first.map(String.init) ?? name
        return text.components(separatedBy: first).count - 1
      }
      let actorsHere = actors.indices.sorted { a, b in (counts[a], -a) > (counts[b], -b) }
      let matches = Repertory.settings.indices.filter { i in
        Repertory.settings[i].2.contains { text.contains($0) }
      }
      let setting = matches.first ?? (n - 1) % Repertory.settings.count
      let characters = actorsHere.filter { counts[$0] > 0 }
      let ids = Array((characters.isEmpty ? [actorsHere[0]] : characters).prefix(2))
      let title = ids.map { actors[$0].name }.joined(separator: " и ")
      return Direction(
        chapter: n, title: String(title.prefix(108)),
        caption: title + " · " + Repertory.settings[setting].0,
        setting: setting, actors: ids)
    }
  }

  func valid(_ plan: [Direction], for chapters: [Int]) -> Bool {
    !plan.isEmpty && plan.map(\.chapter).sorted() == chapters.sorted()
      && plan.allSatisfy { s in
        Repertory.settings.indices.contains(s.setting) && (1...2).contains(s.actors.count)
          && Set(s.actors).count == s.actors.count && s.actors.allSatisfy(actors.indices.contains)
          && (1...110).contains(s.title.count) && (1...600).contains(s.caption.count)
          && s.staging?.valid(for: s.actors.count) != false
      }
  }
}

struct Repertory {
  let theater: Theater
  let assets: URL
  var published: Theater? = nil
  var portraitFolder: URL? = nil
  static func portrait(_ i: Int, in folder: URL) -> CGImage? {
    guard (0..<9).contains(i) else { return nil }
    let url = folder.appendingPathComponent(i < 6 ? "cast.png" : "family.png")
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { return nil }
    let w = image.width / 3
    let h = image.height / (i < 6 ? 2 : 1)
    return image.cropping(
      to: CGRect(x: w * (i % 3), y: i < 6 ? h * (i / 3) : 0, width: w, height: h))
  }
  static let roles: [(String, Int, Int)] = [
    ("Женщина в синем", 92, 4), ("Офицер в белом", 89, 4), ("Девушка в розовом", 87, 4),
    ("Мужчина с бородой", 93, 3), ("Девушка в жёлтом", 6, 4), ("Мальчик", 3, 4),
    ("Пожилой господин", 96, 3), ("Женщина в саду", 86, 4),
    ("Хозяин дома", 94, 3), ("Женщина с письмом", 85, 4), ("Человек в пальто", 100, 3),
    ("Пожилой учёный", 8, 2), ("Княгиня с веером", 86, 5),
    ("Женщина с вязанием", 99, 2),
  ]
  static let supportingCast = [
    Actor(
      name: "Княгиня Бетси Тверская",
      detail:
        "Земляничный блонд, высокая причёска, тонкое кружево, лилово-розовый шёлк. За светской улыбкой наблюдает за собеседником.",
      costume: 12, aliases: ["Бетси", "Тверская"]),
    Actor(
      name: "Сафо Штольц",
      detail:
        "Светлые волосы в очень высокой причёске, тёмные глаза, кораллово-розовое платье. Смело привлекает к себе внимание.",
      costume: 2, aliases: ["Сафо"]),
    Actor(
      name: "Агафья Михайловна",
      detail:
        "Пожилая экономка Левина. Седые волосы под кружевным чепцом, бордовое платье, тёплая шаль.",
      costume: 13),
    Actor(
      name: "Николай Левин",
      detail:
        "Старший брат Константина. Очень высокий и худой, вытянутое угловатое лицо, редкие тёмные волосы, всклокоченная борода.",
      costume: 10, aliases: ["Николай Дмитриевич"]),
  ]
  static let settings: [(String, Int, [String])] = [
    ("Вокзал", 18, ["вокзал", "поезд", "station", "train "]),
    ("Зима", 24, ["снег", "зимн", "snow"]),
    ("Бал", 23, ["танцев", "вальс", "бал ", "dance"]), ("Лес", 162, ["лесу", "деревья", "forest"]),
    ("Детская", 154, ["детск", "младен", "baby"]), ("Театр", 157, ["опер", "театр", "theatre"]),
    ("Поля", 73, ["луг", "поле", "поля", "field"]), ("Сад", 160, ["саду", "цветы", "garden"]),
    ("Библиотека", 221, ["книг", "шкаф", "library"]),
    ("Гостиная", 116, ["гостин", "диван", "sofa"]),
    ("Ночь", 239, ["ночь", "звёзд", "night"]), ("Гроза", 237, ["дождь", "гроз", "rain"]),
    ("Кабинет", 145, ["письм", "работ", "letter"]), ("Италия", 131, ["итал", "италия", "italy"]),
    ("Река", 71, ["рек", "озеро", "вода", "river"]), ("Перрон", 17, ["перрон", "платформ"]),
  ]

  func bytes(_ name: String) throws -> Data {
    if name.hasPrefix("art-") && name.hasSuffix(".png") && !name.contains("/") {
      if let stored = try? published?.data(name) { return stored }
      return try Data(contentsOf: assets.appendingPathComponent(name), options: .mappedIfSafe)
    }
    return try theater.data(name)
  }

  func custom(
    _ name: String, center: CGFloat, axis: CGFloat, height: CGFloat, width: CGFloat, delay: Double
  ) throws -> Flat {
    let data = try bytes(name)
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      CGImageSourceGetType(source) as String? == "public.png",
      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let w = props[kCGImagePropertyPixelWidth] as? Int,
      let h = props[kCGImagePropertyPixelHeight] as? Int,
      w >= 64, h >= 64, w <= 2048, h <= 2048, w * h <= 2_400_000,
      props[kCGImagePropertyHasAlpha] as? Bool == true
    else { throw BookError.invalid }
    return Flat(
      drawing: .print, sheet: name, delay: delay, axis: axis, center: center,
      width: min(width, height * CGFloat(w) / CGFloat(h)), path: "0,0 \(w),0 \(w),\(h) 0,\(h)")
  }

  func actor(_ actor: Actor, center: CGFloat, delay: Double) throws -> Flat {
    if let portrait = actor.portrait {
      return try custom(portrait, center: center, axis: 594, height: 608, width: 515, delay: delay)
    }
    guard actor.needsPortrait != true else { throw WorkshopError.noDrawing }
    let (_, n, i) = Self.roles[actor.costume]
    let sheet = theater.scenes[n - 1]
    let flat = sheet.layers[i]
    let x = flat.points.map(\.x)
    let y = flat.points.map(\.y)
    let ratio = (x.max()! - x.min()!) / (y.max()! - y.min()!)
    return Flat(
      drawing: flat.drawing, sheet: flat.sheet ?? sheet.file, delay: delay, axis: 594,
      center: center, width: min(515, 600 * ratio), path: flat.path)
  }

  func portrait(_ person: Actor) throws -> CGImage {
    if person.portrait == nil, let index = person.portraitIndex {
      guard let portraitFolder, let image = Self.portrait(index, in: portraitFolder) else {
        throw WorkshopError.missing
      }
      return image
    }
    let layer = try actor(person, center: 1012, delay: 0)
    let scene = Illustration(
      chapter: 1, file: layer.sheet!, title: nil, caption: "", excerpt: nil, layers: [layer])
    return try CardPrint.pieces(scene, load: bytes)[0].image
  }

  func stage(_ plan: Direction, draft: CastDraft) throws -> Illustration {
    guard draft.gaps?.contains(plan.chapter) != true else { throw WorkshopError.noDrawing }
    if let old = draft.originals?[plan.chapter] {
      let scene = theater.scenes.first?.layers.first.map { old.onCleanPages($0) } ?? old
      return Illustration(
        chapter: plan.chapter, file: scene.file, title: scene.title, caption: scene.caption,
        excerpt: scene.excerpt, layers: scene.layers)
    }
    if let staging = plan.staging {
      return try directed(plan, staging: staging, draft: draft)
    }
    let ref = theater.scenes[Self.settings[plan.setting].1 - 1]
    var layers = ref.layers.filter { $0.sheet != nil }
    guard layers.count == 4, let base = layers[0].sheet else { throw BookError.invalid }
    if let customSet = draft.customSets[plan.chapter] {
      layers[1] = try custom(customSet, center: 1012, axis: 457, height: 535, width: 1680, delay: 0)
    }
    if draft.matchOriginals == true || draft.sceneFigures?[plan.chapter]?.isEmpty == false {
      // The new backdrop already contains the props specified by the passage.
      if draft.customSets[plan.chapter] != nil { layers.removeLast(2) }
    }
    for (i, idx) in plan.actors.enumerated() {
      var figure = draft.actors[idx]
      if let file = draft.sceneFigures?[plan.chapter]?[idx] {
        if plan.actors.count == 1 {
          // A seated figure, chair or interacting group needs room for the full gesture.
          layers.append(
            try custom(file, center: 1012, axis: 594, height: 608, width: 1150, delay: 460))
          continue
        }
        figure.portrait = file
      }
      layers.append(
        try actor(
          figure, center: plan.actors.count == 1 ? 1012 : (i == 0 ? 762 : 1262),
          delay: i == 0 ? 460 : 735))
    }
    return Illustration(
      chapter: plan.chapter, file: base, title: plan.title, caption: plan.caption, excerpt: nil,
      layers: layers)
  }

  private func directed(_ plan: Direction, staging: Staging, draft: CastDraft) throws
    -> Illustration
  {
    guard staging.valid(for: plan.actors.count), let book = theater.scenes.first?.layers.first,
      let base = book.sheet, let set = draft.customSets[plan.chapter],
      let poses = draft.sceneFigures?[plan.chapter]
    else { throw WorkshopError.noDrawing }
    var layers = [
      book, try custom(set, center: 1012, axis: 457, height: 535, width: 1680, delay: 0),
    ]
    var pieces = try zip(plan.actors, staging.figures).map { id, place -> (String, Placement) in
      guard let file = poses[id] else { throw WorkshopError.noDrawing }
      return (file, place)
    }
    if let prop = staging.prop { pieces.append((Staging.propName(for: set), prop)) }
    for (index, piece) in pieces.sorted(by: { $0.1.foot < $1.1.foot }).enumerated() {
      let (file, place) = piece
      let width = min(plan.actors.count == 1 ? 1150 : 740, 2 * min(place.x - 85, 1939 - place.x))
      layers.append(
        try custom(
          file, center: CGFloat(place.x), axis: CGFloat(place.foot),
          height: CGFloat(place.height), width: CGFloat(width), delay: 320 + 180 * Double(index)))
    }
    return Illustration(
      chapter: plan.chapter, file: base, title: plan.title,
      caption: plan.caption, excerpt: nil, layers: layers)
  }
}

extension Chapter {
  // Match the paragraph whitespace the EPUB reader will strip on reimport.
  var publicationParagraphs: [String] {
    text.split(separator: "\n").map {
      $0.trimmingCharacters(in: .whitespacesAndNewlines)
    }.filter { !$0.isEmpty }
  }
}

struct IllustrationSelection: Codable, Equatable {
  var first: Int
  var last: Int
  var count: Int
  var everyA5: Int?

  func valid(for book: Novel) -> Bool {
    first >= 1 && first <= last && last <= book.chapters.count && count > 0 && (everyA5 ?? 1) > 0
  }
}

// Direction numbers identify illustrations in the generation job. Keep their
// original chapter and paragraph boundary separately for reading and export.
struct IllustrationSchedule {
  struct Anchor {
    let chapter: Int
    let offset: Int
  }
  let input: Novel
  let numbers: [Int]
  let anchors: [Int: Anchor]

  init(_ book: Novel, selection: IllustrationSelection, positions: [Int: [Int]]? = nil) {
    let positions =
      positions
      ?? selection.everyA5.map { A5Layout.positions(book, selection: selection, interval: $0) }
    var fragments = [Chapter]()
    var anchors = [Int: Anchor]()
    for (i, chapter) in book.chapters.enumerated() {
      let parts: [String]
      if let positions {
        guard let stops = positions[i + 1], !stops.isEmpty else {
          fragments.append(chapter)
          continue
        }
        let boundaries = Set(stops)
        var current = [String]()
        var groups = [String]()
        var cursor = chapter.title.utf16.count + 1
        for paragraph in chapter.publicationParagraphs {
          if boundaries.contains(cursor) && !current.isEmpty {
            groups.append(current.joined(separator: "\n"))
            current.removeAll(keepingCapacity: true)
          }
          current.append(paragraph)
          cursor += paragraph.utf16.count + 1
        }
        if !current.isEmpty { groups.append(current.joined(separator: "\n")) }
        parts = groups
      } else {
        guard i + 1 >= selection.first, i + 1 <= selection.last else {
          fragments.append(chapter)
          continue
        }
        parts =
          selection.count == 1
          ? [chapter.text]
          : Story.fragments(chapter.publicationParagraphs.map { $0[...] }, limit: selection.count)
      }
      var offset = chapter.title.utf16.count + 1
      for (j, text) in parts.enumerated() {
        // An A5 interval can cross chapter boundaries. Retain the leading
        // text as context without requesting a drawing at the chapter start.
        if j > 0 || positions == nil || positions?[i + 1]?.contains(0) == true {
          anchors[fragments.count + 1] = Anchor(chapter: i + 1, offset: j == 0 ? 0 : offset)
        }
        let suffix = parts.count == 1 ? "" : " · \(j + 1)/\(parts.count)"
        fragments.append(
          Chapter(
            source: chapter.source, part: chapter.part,
            title: chapter.title + suffix, text: text))
        offset += text.utf16.count + 1
      }
    }
    self.input = Novel(
      title: book.title, author: book.author, chapters: fragments, theater: nil,
      pictures: book.pictures)
    self.numbers = anchors.keys.sorted()
    self.anchors = anchors
  }

  var positions: [Int: [Int]] {
    Dictionary(grouping: anchors.values, by: \.chapter).mapValues { $0.map(\.offset).sorted() }
  }

  func position(_ drawing: Illustration) throws -> Illustration {
    guard let anchor = anchors[drawing.chapter] else { throw WorkshopError.shape }
    let text = input.chapters[drawing.chapter - 1].text
    return Illustration(
      chapter: anchor.chapter, file: drawing.file, title: drawing.title,
      caption: drawing.caption,
      excerpt: drawing.excerpt ?? String(text.prefix(200).prefix { $0 != "\n" }),
      layers: drawing.layers, anchor: anchor.offset, number: drawing.chapter)
  }
}

// A placement belongs to a chapter and a paragraph boundary. Job numbers change
// when an earlier chapter gets more pictures, so never use them as identities.
struct IllustrationFill: Codable {
  let selection: IllustrationSelection
  let positions: [Int: [Int]]
  var kept: [Direction] = []
  var sets: [Int: String] = [:]
  var figures: [Int: [Int: String]]?
  var originals: [Int: Illustration] = [:]
  var missing: [Int] = []
  var deferred: [Int] = []
  var keptCount: Int { kept.count - deferred.count }

  init(
    book: Novel, draft: CastDraft, selection: IllustrationSelection,
    published: Theater?, preferPublished: Bool = false
  ) {
    self.selection = selection
    let requested = IllustrationSchedule(book, selection: selection)
    var existing = [Place: Direction]()
    var archived = [Place: Illustration]()
    let gaps = Set(draft.gaps ?? [])
    var outside = Set<Place>()
    var holes = Set<Place>()
    if let previous = draft.selection, previous.valid(for: book) {
      let layout = IllustrationSchedule(book, selection: previous, positions: draft.positions)
      for item in draft.directions {
        guard let a = layout.anchors[item.chapter] else { continue }
        let key = Place(chapter: a.chapter - 1, offset: ~a.offset)
        if gaps.contains(item.chapter) {
          if (selection.first...selection.last).contains(a.chapter) && !preferPublished {
            holes.insert(key)
            continue
          }
          outside.insert(key)
        }
        existing[key] = item
      }
    }
    // A previous full job may already have cleared the editable draft. Recover
    // the rendered layers from the last published copy in that case.
    let edited = Set(existing.keys.map(\.chapter))
    for scene in (draft.independent == true ? [] : published?.scenes ?? []) {
      let key = scene.place
      let hasArt =
        scene.sheets.contains { $0.hasPrefix("art-") && $0.contains("-set-") }
        && scene.sheets.contains { $0.hasPrefix("art-") && $0.contains("-figure-") }
      guard book.chapters.indices.contains(key.chapter),
        preferPublished || holes.contains(key) || !edited.contains(key.chapter),
        hasArt || (!holes.contains(key) && !preferPublished)
      else { continue }
      if preferPublished && existing[key] == nil { continue }
      archived[key] = scene
      existing[key] = nil
    }
    var locations = [Int: Set<Int>]()
    for p in Set(existing.keys).union(archived.keys).union(holes) {
      locations[p.chapter + 1, default: []].insert(p.textOffset)
    }
    let desired = Dictionary(grouping: requested.anchors.values, by: \.chapter)
    for (chapter, items) in desired {
      var fixed = locations[chapter] ?? []
      // Keep old mid-scene plates at their exact paragraph, even for 2 -> 3.
      let candidates = items.map(\.offset).sorted()
      if fixed.isEmpty { fixed = Set(candidates) }
      if candidates.first == 0, !fixed.contains(0) { fixed.insert(0) }
      while fixed.count < candidates.count {
        func distance(_ offset: Int) -> Int { fixed.map { abs(offset - $0) }.min() ?? 0 }
        guard
          let next = candidates.filter({ !fixed.contains($0) })
            .max(by: { distance($0) < distance($1) })
        else { break }
        fixed.insert(next)
      }
      locations[chapter] = fixed
    }
    positions = locations.mapValues { $0.sorted() }
    let layout = IllustrationSchedule(book, selection: selection, positions: positions)
    for n in layout.numbers {
      guard let a = layout.anchors[n] else { continue }
      let key = Place(chapter: a.chapter - 1, offset: ~a.offset)
      if let old = existing[key] {
        kept.append(
          Direction(
            chapter: n, title: old.title, caption: old.caption,
            setting: old.setting, actors: old.actors, staging: old.staging))
        sets[n] = draft.customSets[old.chapter]
        if let portraits = draft.sceneFigures?[old.chapter] {
          if figures == nil { figures = [:] }
          figures?[n] = portraits
        }
        originals[n] = draft.originals?[old.chapter]
        if outside.contains(key) { deferred.append(n) }
      } else if let scene = archived[key] {
        originals[n] = scene
        kept.append(
          Direction(
            chapter: n, title: scene.title ?? book.chapters[a.chapter - 1].title,
            caption: scene.caption, setting: 0, actors: [0]))
      } else {
        missing.append(n)
      }
    }
  }

  func merge(
    into draft: inout CastDraft, records: [Direction], images: [Int: String],
    poses: [Int: [Int: String]] = [:]
  ) throws {
    let ids = Set(missing)
    guard ids.count == missing.count, Set(kept.map(\.chapter)).isDisjoint(with: ids),
      Set(images.keys).isSubset(of: ids), Set(poses.keys).isSubset(of: ids),
      records.map(\.chapter).sorted() == missing.sorted()
    else { throw WorkshopError.shape }
    let merged = (kept + records).sorted { $0.chapter < $1.chapter }
    guard draft.valid(merged, for: merged.map(\.chapter)),
      Set(merged.map(\.chapter)).count == merged.count,
      merged.count == positions.values.reduce(0, { $0 + $1.count })
    else { throw WorkshopError.shape }
    draft.selection = selection
    draft.positions = positions
    draft.directions = merged
    draft.customSets = sets.merging(images) { original, _ in original }
    draft.originals = originals
    let allFigures = (figures ?? [:]).merging(poses) { old, _ in old }
    draft.sceneFigures = allFigures.isEmpty ? nil : allFigures
    draft.gaps =
      (deferred + records.filter { !$0.hasArtwork(sets: images, poses: poses) }.map(\.chapter))
      .sorted()
  }
}

extension Direction {
  func hasArtwork(sets: [Int: String], poses: [Int: [Int: String]]) -> Bool {
    sets[chapter] != nil && actors.allSatisfy { poses[chapter]?[$0] != nil }
  }
}

// ISO A5 in points at 72 dpi. Pages are measured before adding illustrations.
// Each page maps to its nearest paragraph boundary. The cache is independent
// of the user's font, window and current reading position.
enum A5Layout {
  private static let cache: NSCache<NSString, NSArray> = {
    let value = NSCache<NSString, NSArray>()
    value.totalCostLimit = 12_000_000
    return value
  }()

  static func pages(_ chapter: Chapter) -> [Int] {
    let key = (chapter.title + "\n" + chapter.text) as NSString
    if let stored = cache.object(forKey: key) as? [Int] { return stored }
    let text = chapter.publicationParagraphs
    let normalized = Chapter(
      source: chapter.source, part: chapter.part, title: chapter.title,
      text: text.joined(separator: "\n"))
    let book = Novel(title: "", author: "", chapters: [normalized], theater: nil)
    // Typesetter already reserves 6.5% on each side and 17 pt vertically.
    let size = CGSize(width: (420 - 80) / 0.87, height: 595 - 80 + 34)
    let layout = Typesetter(book: book, plates: [], size: size, fontSize: 12)
    var stops = [0]
    var cursor = chapter.title.utf16.count + 1
    for p in text.dropLast() {
      cursor += p.utf16.count + 1
      stops.append(cursor)
    }
    var i = 0
    let result = layout.order.offsets(0).map { page -> Int in
      while i + 1 < stops.count && abs(page - stops[i + 1]) < abs(page - stops[i]) { i += 1 }
      return stops[i]
    }
    cache.setObject(result as NSArray, forKey: key, cost: key.length * 2)
    return result
  }

  static func positions(_ book: Novel, selection: IllustrationSelection, interval: Int) -> [Int:
    [Int]]
  {
    var result = [Int: [Int]]()
    var page = 0
    for chapter in selection.first...selection.last {
      for offset in pages(book.chapters[chapter - 1]) {
        if page % max(interval, 1) == 0, result[chapter]?.last != offset {
          result[chapter, default: []].append(offset)
        }
        page += 1
      }
    }
    return result
  }
}
