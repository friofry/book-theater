import AppKit
import Foundation
import ImageIO

func checkWorkshop(_ theater: Theater) throws {
  let fm = FileManager.default
  let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? fm.removeItem(at: dir) }
  let work = Workshop(root: dir)
  let art = Repertory(theater: theater, assets: dir)
  let legacy = Flat(
    drawing: .book, sheet: "scene.png", delay: 0, axis: 777, center: nil, width: nil,
    path:
      "11,708 16,690 126,538 184,405 658,389 1003,416 1400,389 1836,405 1862,524 2006,691 2013,710 1999,720 1164,715 1208,742 1242,765 1204,777 1080,764 1030,737 980,734 942,730 915,717 20,719"
  )
  let original = theater.scenes[0]
  let old = Illustration(
    chapter: 3, file: "scene.png", title: nil, caption: "", excerpt: nil,
    layers: [legacy] + original.layers.dropFirst(), anchor: 42, number: 7)
  let updated = old.onCleanPages(original.layers[0])
  precondition(old.hasLegacyBook && !updated.hasLegacyBook)
  precondition(updated.place == old.place && updated.plateNumber == 7)
  precondition(updated.layers.dropFirst().map(\.path) == old.layers.dropFirst().map(\.path))
  let cards = try CardPrint.pieces(updated, load: art.bytes)
  precondition(cards.count == old.layers.count && cards[0].flat.sheet == original.layers[0].sheet)
  let sample = Novel(
    title: "Пример & книга", author: "Автор",
    chapters: [
      Chapter(
        source: "1", part: "Часть первая", title: "Глава I",
        text: "Лиза и Андрей шли на бал.\nОни пришли вместе."),
      Chapter(
        source: "2", part: "Часть первая", title: "Глава II", text: "Андрей вернулся домой. <Конец>"
      ),
    ], theater: nil)
  var draft = CastDraft(actors: [
    Actor(name: "Лиза", detail: "", costume: 0), Actor(name: "Андрей", detail: "", costume: 1),
  ])
  precondition(draft.ready)
  let before = try? Production(book: sample, art: art, cast: draft).publish([1, 2]) { _ in }
  precondition(before == nil)
  draft.approved = true
  draft.directions = draft.localPlan(sample, chapters: [1, 2])
  precondition(draft.directions[0].actors.count == 2 && draft.directions[1].actors == [1])
  try work.save(draft)
  try checkStories(dir)
  let seriesWork = Workshop(root: dir.appendingPathComponent("series-tests"))
  try fm.createDirectory(at: seriesWork.root, withIntermediateDirectories: true)
  try checkOriginals(seriesWork, Repertory(theater: theater, assets: seriesWork.root), draft)
  try checkA5(art, draft)
  let saved = try work.load()
  precondition(saved.actors == draft.actors)
  for i in Repertory.roles.indices {
    let img = try art.portrait(Actor(name: "Тест", detail: "", costume: i))
    precondition(img.height > 5 && img.width > 5)
  }
  for i in Repertory.settings.indices {
    let item = Direction(chapter: 1, title: "A", caption: "B", setting: i, actors: [0, 1])
    let scene = try art.stage(item, draft: draft)
    try Theater.validate([scene], chapters: 1)
    let parts = try CardPrint.pieces(scene, load: art.bytes)
    precondition(parts.count == 6)
  }
  let id = UUID().uuidString
  let folder = try work.folder(id)
  try fm.createDirectory(at: folder, withIntermediateDirectories: true)
  let response = folder.appendingPathComponent("response.json")
  var pending = draft
  pending.request = id
  // Load an existing transparent PNG in place of a remote generation.
  try checkNotification(
    work, pending: pending, file: response, sample: JSONEncoder().encode(draft.actors))
  try fm.copyItem(
    at: URL(fileURLWithPath: "Book/terrace.png"), to: folder.appendingPathComponent("actor-1.png"))
  let proposed = try work.receive(pending, art: art)
  precondition(!proposed.approved && proposed.actors[1].portrait != nil)
  precondition(proposed.actors[0].portrait == nil && proposed.directions.isEmpty)
  pending.actors = proposed.actors
  pending.pendingChapters = [1, 2]
  try JSONEncoder().encode([
    Direction(chapter: 1, title: "A", caption: "B", setting: 0, actors: [42])
  ]).write(to: response)
  let rejected = try? work.receive(pending, art: art)
  precondition(rejected == nil)
  try JSONEncoder().encode(draft.directions).write(to: response)
  let planOnly = try work.receive(pending, art: art)
  precondition(planOnly.gaps == [1, 2] && planOnly.request == nil && planOnly.finishedCount == 0)
  let blocked = try? Production(book: sample, art: art, cast: planOnly).publish([1, 2]) { _ in }
  precondition(blocked == nil)
  let accepted = draft  // Explicit local assembly is still supported.
  let (live, flat) = try Production(book: sample, art: art, cast: accepted).publish([1, 2]) { _ in }
  let imported = try Novel.load(live)
  let light = try Novel.load(flat)
  precondition(imported.chapters.map(\.text) == sample.chapters.map(\.text))
  precondition(light.chapters.map(\.text) == sample.chapters.map(\.text) && light.theater == nil)
  let external = try ShelfBook.local("test", Novel.load(live))
  precondition(external.animated && external.chapters == 2)
  guard let staged = imported.theater, staged.scenes.count == 2 else { throw BookError.invalid }
  for scene in staged.scenes {
    let cards = try CardPrint.pieces(scene, load: staged.data)
    precondition(cards.count >= 5)
  }
  try checkFrequency(art, cast: accepted)
  try checkFill(work, art, accepted)
  try checkRevision(work, art, sample, accepted)
  try checkStaging(work, art, sample, accepted)
  try checkSheets(work, art, sample, draft)
  let container = dir.appendingPathComponent("shelf.epub")
  try fm.createDirectory(
    at: container.appendingPathComponent("META-INF"), withIntermediateDirectories: true)
  try Data("sample".utf8).write(to: container.appendingPathComponent("META-INF/container.xml"))
  let encoded = try EPUBWriter.folder(container)
  precondition(encoded.starts(with: [0x50, 0x4b, 3, 4]))
  try fm.createSymbolicLink(at: container.appendingPathComponent("bad"), withDestinationURL: live)
  let unsafe = try? EPUBWriter.folder(container)
  precondition(unsafe == nil)
  print(
    "Workshop: NCX selection, background response, approved cast, sets, task validation, animated and static EPUBs, package import passed."
  )
}

private func checkStaging(_ work: Workshop, _ art: Repertory, _ book: Novel, _ base: CastDraft)
  throws
{
  var job = base
  job.selection = .init(first: 1, last: 2, count: 1)
  job.revision = IllustrationRevision(number: 1, feedback: "Жест и пауза")
  let id = UUID().uuidString
  let dir = try work.prepare(book, draft: job, chapters: [1], art: art, id: id)
  let brief = try String(contentsOf: dir.appendingPathComponent("BRIEF.md"), encoding: .utf8)
  precondition(
    brief.contains("new-cast.json") && brief.contains("TEXT ONLY")
      && !brief.contains("image generation tool"))
  job.pendingChapters = [1]
  job.request = id
  job.expectsStaging = true
  let staging = Staging(
    mood: "Тревога", gesture: "Отводит глаза", palette: "Холодный свет",
    figures: [
      Placement(x: 610, foot: 580, height: 420), Placement(x: 1450, foot: 540, height: 530),
    ],
    prop: Placement(x: 1030, foot: 590, height: 195))
  let record = Direction(
    chapter: 1, title: "Встреча", caption: "Лиза смотрит в окно.", setting: 0,
    actors: [0, 2], staging: staging)
  try JSONEncoder().encode([record]).write(to: dir.appendingPathComponent("response.json"))
  let extra = dir.appendingPathComponent("new-cast.json")
  try #"[{"name":" ЛИЗА ","detail":"Гостья"}]"#.write(to: extra, atomically: true, encoding: .utf8)
  func add(_ sheet: String, _ name: String) throws {
    try Data(contentsOf: URL(fileURLWithPath: "Book/\(sheet).png")).write(
      to: dir.appendingPathComponent(name + ".png"))
  }
  try add("scene86", "actor-2")
  try add("terrace", "set-1")
  try add("scene85", "figure-0")
  try add("players3", "figure-2")
  try add("pear", "prop-1")
  let duplicate = try? work.receive(job, art: art)
  precondition(duplicate == nil)
  try #"[{"name":"Варвара","detail":"Гостья с рыжими волосами","aliases":["Варя"]}]"#.write(
    to: extra, atomically: true, encoding: .utf8)
  let proposal = try work.receive(job, art: art)
  precondition(proposal.actors == base.actors && proposal.revision?.additions?.count == 1)
  let accepted = try work.load().acceptingRevision()
  precondition(accepted.actors.count == 3 && accepted.actors[2].aliases == ["Варя"])
  let scene = try art.stage(accepted.directions[0], draft: accepted)
  precondition(scene.layers.suffix(3).map(\.center) == [1450, 610, 1030])
  precondition(scene.layers.suffix(3).map(\.axis) == [540, 580, 590])
  let live = try Production(book: book, art: art, cast: accepted).publish([1, 2]) { _ in }
  let reopened = try Novel.load(live.0)
  precondition(reopened.theater?.scenes[0].layers.last?.sheet?.hasSuffix("-prop-1.png") == true)
  let fill = IllustrationFill(
    book: book, draft: accepted, selection: accepted.selection!, published: nil)
  precondition(fill.kept.first?.staging?.mood == staging.mood)
  let newID = UUID().uuidString
  let follow = try work.prepare(book, draft: accepted, chapters: [2], art: art, id: newID)
  let ref = try Data(contentsOf: follow.appendingPathComponent("identity-2.jpg"))
  let expected = try art.portrait(accepted.actors[2]).jpeg()
  precondition(ref == expected)
  let input = try String(contentsOf: follow.appendingPathComponent("input.json"), encoding: .utf8)
  precondition(input.contains("Варя"))
  let context = try JSONSerialization.jsonObject(with: Data(input.utf8)) as! [String: Any]
  let excerpts = context["chapters"] as! [[String: Any]]
  precondition(excerpts[0]["previousPalette"] as? String == staging.palette)
  precondition(excerpts[0]["nextPalette"] == nil)
  var next = accepted
  next.request = newID
  next.pendingChapters = [2]
  next.expectsStaging = true
  let second = Direction(
    chapter: 2, title: "Уход", caption: "Варя уходит.", setting: 0, actors: [2],
    staging:
      Staging(
        mood: "Тишина", gesture: "Повернулась", palette: "Сумерки", figures: [staging.figures[0]],
        prop: nil))
  try JSONEncoder().encode([second]).write(to: follow.appendingPathComponent("response.json"))
  let partial = try work.receive(next, art: art)
  precondition(partial.gaps == [2] && partial.actors == accepted.actors)
  print(
    "Staging: new identity approval, alias, pose depth, independent prop, EPUB and next job passed."
  )
}

private func checkStories(_ dir: URL) throws {
  let url = dir.appendingPathComponent("stories.epub")
  var archive = try EPUBWriter()
  try archive.add(
    "META-INF/container.xml",
    Data(#"<container><rootfile full-path="OPS/content.opf"/></container>"#.utf8))
  try archive.add(
    "OPS/content.opf", Data(#"<package><item id="toc" href="toc/index.ncx"/></package>"#.utf8))
  let toc = """
    <ncx><navMap>
    <navPoint><navLabel><text>Сборник</text></navLabel><content src="../a.xhtml"/>
      <navPoint><navLabel><text>Сказка</text></navLabel><content src="../b%201.xhtml#start"/></navPoint>
      <navPoint><navLabel><text>Рассказ</text></navLabel><content src="../d.xhtml#next"/></navPoint>
    </navPoint>
    <navPoint><navLabel><text>Примечания</text></navLabel><content src="../e.xhtml"/></navPoint>
    </navMap></ncx>
    """
  try archive.add("OPS/toc/index.ncx", Data(toc.utf8))
  try archive.finish().write(to: url)
  let chapters = zip(
    ["a", "b 1", "c", "d", "e"],
    ["СБОРНИК", "СКАЗКА\nРаз.\nДва.", "Три.\nЧетыре.", "Соседний текст.", "Сноска."]
  ).map {
    Chapter(source: "OPS/\($0).xhtml", part: "", title: "", text: $1)
  }
  let book = Novel(title: "Сборник", author: "Автор", chapters: chapters, theater: nil)
  let list = try Story.outline(url, book: book)
  precondition(list.map(\.range) == [0..<4, 1..<3, 3..<4, 4..<5])
  for n in [1, 3, 9] {
    let story = list[1].selection(book, scenes: n)
    precondition(story.title == "Сказка" && story.chapters.count == min(n, 4))
    precondition(story.chapters.map(\.text).joined(separator: "\n") == "Раз.\nДва.\nТри.\nЧетыре.")
  }
}

private func checkNotification(_ work: Workshop, pending: CastDraft, file: URL, sample: Data) throws
{
  let stream = try work.changes(pending)
  let finished = DispatchSemaphore(value: 0)
  let task = Task.detached {
    var iterator = stream.makeAsyncIterator()
    guard await iterator.next() != nil else { return }
    try sample.write(to: file, options: .atomic)
    for await _ in stream {
      if FileManager.default.fileExists(atPath: file.path) {
        finished.signal()
        return
      }
    }
  }
  defer { task.cancel() }
  precondition(finished.wait(timeout: .now() + 5) == .success)
}

private func checkCloudShelf(_ first: URL, _ second: URL) throws {
  let fm = FileManager.default
  let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? fm.removeItem(at: temp) }
  let mac = temp.appendingPathComponent("Mac")
  let studio = Workshop(root: mac.appendingPathComponent("sample.studio"))
  let drive = temp.appendingPathComponent("Drive")
  let phone = temp.appendingPathComponent("Phone")
  try fm.createDirectory(at: drive, withIntermediateDirectories: true)
  let id = UUID()
  func publish(_ source: URL, count: Int) throws -> CloudShelf.Entry {
    let directory = UUID().uuidString
    let dir = try studio.folder(directory)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    try fm.copyItem(at: source, to: dir.appendingPathComponent("Theatre.epub"))
    let series = PrintedSeries(id: id, name: "Гравюра", directory: directory, count: count)
    try JSONEncoder().encode([series]).write(
      to: studio.root.appendingPathComponent("Editions.json"))
    let list = try CloudShelf.publish(library: mac, folder: drive)
    let again = try CloudShelf.publish(library: mac, folder: drive)
    let remote = try CloudShelf.entries(in: drive)
    precondition(list == again && list == remote && list.count == 1 && list[0].pictures == count)
    return list[0]
  }
  let a = try publish(first, count: 1)
  try CloudShelf.download(a, folder: drive, library: phone)
  let saved = phone.appendingPathComponent(a.key + ".epub")
  let b = try publish(second, count: 2)
  precondition(a.key == b.key && a.digest != b.digest && a.print != b.print)
  let file = drive.appendingPathComponent(b.filename)
  let good = try Data(contentsOf: file)
  var invalid = good
  invalid[0] ^= 1
  try invalid.write(to: file)
  do {
    try CloudShelf.download(b, folder: drive, library: phone)
    preconditionFailure("Corrupt file was accepted")
  } catch CloudShelf.Issue.damaged {}
  precondition(fm.contentsEqual(atPath: saved.path, andPath: first.path))
  try good.write(to: file)
  try CloudShelf.download(b, folder: drive, library: phone)
  precondition(fm.contentsEqual(atPath: saved.path, andPath: second.path))
  let files = try fm.contentsOfDirectory(atPath: phone.path)
  precondition(files.count == 1 && b.item.cloudCount == 2)
  print(
    "Cloud: stable series key, repeat publish, corrupt download rollback and offline update passed."
  )
}

private func checkFrequency(_ art: Repertory, cast: CastDraft) throws {
  let text = (1...12).map { "Абзац \($0) 🎭 " + String(repeating: " Долгая дорога.", count: 18) }
    .joined(separator: "\n")
  let book = Novel(
    title: "Сборник", author: "Автор",
    chapters: [
      Chapter(source: "1", part: "", title: "До", text: "До"),
      Chapter(source: "2", part: "", title: "Сцена 2", text: text),
      Chapter(source: "3", part: "", title: "После", text: "После"),
    ], theater: nil)
  var draft = cast
  var initial: URL?
  for n in 1...4 {
    let selection = IllustrationSelection(first: 2, last: 2, count: n)
    let layout = IllustrationSchedule(book, selection: selection)
    precondition(layout.numbers == Array(2...n + 1))
    let parts = layout.numbers.map { layout.input.chapters[$0 - 1].text }
    precondition(parts.joined(separator: "\n") == text)
    draft.selection = selection
    draft.directions = draft.localPlan(layout.input, chapters: layout.numbers)
    let files = try Production(book: book, art: art, cast: draft).publish(layout.numbers) { _ in }
    if n == 1 { initial = files.0 }
    if n == 2, let initial { try checkCloudShelf(initial, files.0) }
    let liveExport = try NumberedEPUB.Attachment(files.0)
    let flatExport = try NumberedEPUB.Attachment(files.1)
    let animated = try Novel.load(liveExport.url)
    let flat = try Novel.load(flatExport.url)
    for copy in [animated, flat] {
      precondition(copy.chapters.map(\.text) == book.chapters.map(\.text))
      precondition(copy.chapters.map(\.title) == book.chapters.map(\.title))
    }
    guard let theater = animated.theater else { throw BookError.invalid }
    let places = theater.scenes.map(\.place)
    precondition(places.count == n && places.first == .start(1) && places == places.sorted())
    precondition(theater.scenes.map(\.plateNumber) == layout.numbers)
    for (i, drawing) in theater.scenes.enumerated() {
      precondition(drawing.chapter == 2 && drawing.excerpt == String(parts[i].prefix(200)))
      precondition(drawing.pageText(in: animated).hasPrefix(String(parts[i].prefix(200))))
      let jpeg = try theater.data("plate-\(drawing.plateNumber).jpg")
      precondition(jpeg.starts(with: [255, 216]))
    }
    for font: CGFloat in [15, 29] {
      let layout = Typesetter(
        book: animated, plates: Set(places), size: CGSize(width: 430, height: 620), fontSize: font)
      let offsets = layout.order.offsets(1)
      let pages = offsets.map { Place(chapter: 1, offset: $0) }
      precondition(pages.filter(\.isPlate) == places && pages.sorted() == pages)
      precondition(pages.compactMap { layout.page($0)?.text }.joined() == "Сцена 2\n" + text)
      for (i, plate) in places.enumerated() {
        let next = layout.order.next(plate, forward: true)!
        precondition(next.offset == plate.textOffset && layout.order.resolve(plate) == plate)
        precondition(layout.order.next(next, forward: false) == plate)
        precondition(layout.order.resolve(next) == next)
        if i > 0 { precondition(layout.page(next)!.text.hasPrefix(String(parts[i].prefix(12)))) }
      }
    }
  }
  let spaced = Chapter(source: "x", part: "", title: "Вставка", text: "Начало.  \n\n  Конец.")
  precondition(spaced.publicationParagraphs == ["Начало.", "Конец."])
  let short = IllustrationSchedule(book, selection: .init(first: 1, last: 3, count: 4))
  precondition(short.numbers.count == 6)
  print(
    "Workshop: 1–4 plates per scene, exact text and chapters, paragraph anchors at 15/29 pt and reverse turns passed."
  )
}

private func checkFill(_ work: Workshop, _ art: Repertory, _ draft: CastDraft) throws {
  let chapters = (1...3).map { i in
    Chapter(
      source: String(i), part: "", title: "Сцена \(i)",
      text: (1...12).map { "Абзац \($0) · сцена \(i) 🎭" }.joined(separator: "\n"))
  }
  let book = Novel(title: "Пример", author: "Автор", chapters: chapters, theater: nil)
  let first = IllustrationSelection(first: 1, last: 3, count: 1)
  let target = IllustrationSelection(first: 1, last: 3, count: 3)
  var current = draft
  current.selection = first
  current.directions = current.localPlan(book, chapters: [1, 2, 3])
  let original = "art-original.png"
  let bytes = try Data(contentsOf: URL(fileURLWithPath: "Book/terrace.png"))
  try bytes.write(to: work.root.appendingPathComponent(original))
  current.customSets = [1: original, 2: original, 3: original]
  current.gaps = nil
  let fill = IllustrationFill(book: book, draft: current, selection: target, published: nil)
  precondition(fill.kept.map(\.chapter) == [1, 4, 7] && fill.missing == [2, 3, 5, 6, 8, 9])
  let layout = IllustrationSchedule(book, selection: target, positions: fill.positions)
  // The second existing illustration moves to ID 4 between new IDs 3 and 5.
  var colorJob = current
  colorJob.pendingFill = fill
  colorJob.pendingFill?.kept[1].staging = Staging(
    mood: "Тревога", gesture: "Уходит", palette: "Синие тени",
    figures: [Placement(x: 600, foot: 550, height: 400)], prop: nil)
  let colorDir = try work.prepare(
    layout.input, draft: colorJob, chapters: fill.missing, art: nil, id: UUID().uuidString)
  let context =
    try JSONSerialization.jsonObject(
      with: Data(contentsOf: colorDir.appendingPathComponent("input.json"))) as! [String: Any]
  let excerpts = context["chapters"] as! [[String: Any]]
  precondition(excerpts[1]["nextPalette"] as? String == "Синие тени")
  precondition(excerpts[2]["previousPalette"] as? String == "Синие тени")
  precondition(excerpts[0]["previousPalette"] == nil && excerpts[0]["nextPalette"] == nil)
  let request = UUID().uuidString
  let folder = try work.folder(request)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  current.pendingFill = fill
  current.pendingChapters = fill.missing
  current.request = request
  try work.save(current)
  let response = folder.appendingPathComponent("response.json")
  let proposed = current.localPlan(layout.input, chapters: fill.missing)
  try JSONEncoder().encode(proposed + [fill.kept[0]]).write(to: response)
  let invalid = try? work.receive(work.load(), art: art)
  let untouched = try work.load()
  precondition(
    invalid == nil && untouched.customSets == current.customSets && untouched.directions.count == 3)
  try JSONEncoder().encode(proposed.reversed().map { $0 }).write(to: response)
  for (n, sheet) in zip(
    fill.missing, ["players3", "players45", "players46", "players51", "pear", "pear"])
  {
    try bytes.write(to: folder.appendingPathComponent("set-\(n).png"))
    try Data(contentsOf: URL(fileURLWithPath: "Book/\(sheet).png")).write(
      to: folder.appendingPathComponent("figure-\(n)-0.png"))
  }
  let combined = try work.receive(work.load(), art: art)
  // The last two IDs have byte-identical poses. Only the first may be published.
  precondition(combined.finishedCount == 8 && combined.directions.count == 9)
  precondition(combined.selection == target && combined.pendingFill == nil && combined.gaps == [9])
  for (i, n) in [1, 4, 7].enumerated() {
    precondition(combined.customSets[n] == original)
    let old = current.directions[i]
    let restored = combined.directions[n - 1]
    precondition(
      old.title == restored.title && old.caption == restored.caption
        && old.actors == restored.actors && old.setting == restored.setting)
  }
  let retry = IllustrationFill(book: book, draft: combined, selection: target, published: nil)
  precondition(retry.missing == [9] && retry.kept.count == 8)
  var fixed = combined
  try retry.merge(
    into: &fixed, records: [proposed.last!], images: [9: original], poses: [9: [0: original]])
  let complete = IllustrationFill(book: book, draft: fixed, selection: target, published: nil)
  precondition(complete.missing.isEmpty && complete.kept.count == 9)
  var editing = fixed
  editing.plannedSelection = .init(first: 2, last: 2, count: 8)
  guard let originalLayout = fixed.drawingSchedule(in: book),
    let gallery = editing.drawingSchedule(in: book)
  else { throw WorkshopError.shape }
  precondition(gallery.positions == originalLayout.positions)
  precondition(gallery.numbers == Array(1...9))
  precondition(
    gallery.anchors[5]?.chapter == 2
      && gallery.anchors[5]?.offset == originalLayout.anchors[5]?.offset)
  precondition(gallery.input.chapters[4].text == originalLayout.input.chapters[4].text)
  let changed = IllustrationSchedule(book, selection: editing.plannedSelection!)
  precondition(changed.positions != gallery.positions)
  print("Studio: changing the planned density preserves all gallery anchors and revision text.")
  let single = IllustrationFill(
    book: book, draft: fixed, selection: .init(first: 2, last: 2, count: 4), published: nil)
  precondition(single.kept.count == 9 && single.missing.count == 1)
  precondition(
    single.positions[1] == complete.positions[1] && single.positions[3] == complete.positions[3])
  for (i, old) in complete.positions {
    precondition(Set(old).isSubset(of: Set(single.positions[i]!)))
  }
  let (url, _) = try Production(book: book, art: art, cast: fixed).publish(layout.numbers) { _ in }
  let result = try Novel.load(url)
  guard let theater = result.theater else { throw BookError.invalid }
  let retained = try theater.data(original)
  precondition(retained == bytes && theater.scenes.count == 9)
  let reopened = IllustrationFill(book: book, draft: fixed, selection: target, published: theater)
  precondition(reopened.missing.isEmpty && reopened.kept.count == 9)
  var empty = fixed
  empty.resetPlan()
  let recovered = IllustrationFill(book: book, draft: empty, selection: target, published: theater)
  precondition(recovered.originals.count == 9 && recovered.missing.isEmpty)
  try recovered.merge(into: &empty, records: [], images: [:])
  try work.save(empty)
  let loaded = try work.load()
  let restored = try art.stage(loaded.directions[0], draft: loaded)
  precondition(restored.sheets == theater.scenes[0].sheets)
  var incomplete = fixed
  incomplete.gaps = [1, 2, 3]
  incomplete.customSets = incomplete.customSets.filter { $0.key > 3 }
  let again = IllustrationFill(book: book, draft: incomplete, selection: target, published: nil)
  precondition(again.missing == [1, 2, 3] && again.kept.count == 6)
  let denser = IllustrationFill(
    book: book, draft: incomplete, selection: .init(first: 1, last: 1, count: 4), published: nil)
  precondition(denser.missing == [1, 2, 3, 4] && denser.kept.count == 6)
  print(
    "Fill: sparse request, persisted job, rejected overwrite, partial retry, preserved assets, arbitrary range and anchors passed."
  )
}

private func checkRevision(_ work: Workshop, _ art: Repertory, _ book: Novel, _ initial: CastDraft)
  throws
{
  let number = 2
  let feedback = "Вечерний свет. Костюм героя сделать светлее."
  var pending = initial
  pending.selection = IllustrationSelection(first: 1, last: 2, count: 1)
  pending.revision = IllustrationRevision(number: number, feedback: feedback)
  let id = UUID().uuidString
  let dir = try work.prepare(book, draft: pending, chapters: [number], art: art, id: id)
  let data = try Data(contentsOf: dir.appendingPathComponent("input.json"))
  let input = try JSONSerialization.jsonObject(with: data) as! [String: Any]
  let passages = input["chapters"] as! [[String: Any]]
  precondition(passages.count == 1 && passages.first?["chapter"] as? Int == number)
  precondition(input["feedback"] as? String == feedback && initial.notes == pending.notes)
  precondition(!String(decoding: data, as: UTF8.self).contains(book.chapters[0].text.prefix(12)))
  let reference = try Data(contentsOf: dir.appendingPathComponent("reference.jpg"))
  precondition(reference.starts(with: [255, 216]))
  pending.request = id
  pending.pendingChapters = [number]
  try work.save(pending)
  let response = dir.appendingPathComponent("response.json")
  try JSONEncoder().encode(initial.directions).write(to: response)
  let excess = try? work.receive(work.load(), art: art)
  precondition(excess == nil)
  let item = Direction(
    chapter: number, title: "Вечер", caption: "Солнце садится", setting: 3, actors: [1])
  try JSONEncoder().encode([item]).write(to: response)
  let missing = try? work.receive(work.load(), art: art)
  let unchanged = try work.load()
  precondition(missing == nil && unchanged.directions[1].title == initial.directions[1].title)
  let png = try Data(contentsOf: URL(fileURLWithPath: "Book/terrace.png"))
  try png.write(to: dir.appendingPathComponent("set-2.png"))
  let noPose = try? work.receive(work.load(), art: art)
  precondition(noPose == nil)
  try png.write(to: dir.appendingPathComponent("figure-1.png"))
  _ = try work.receive(work.load(), art: art)
  let review = try work.load()
  precondition(review.request == nil && review.revision?.proposal?.title == item.title)
  precondition(
    review.customSets == initial.customSets
      && review.directions[1].title == initial.directions[1].title)
  let accepted = try review.acceptingRevision()
  precondition(accepted.revision == nil && accepted.actors == initial.actors)
  precondition(accepted.sceneFigures?[2]?[1] != nil && accepted.sceneFigures?[1] == nil)
  precondition(accepted.customSets[2] != nil && accepted.customSets[1] == initial.customSets[1])
  precondition(accepted.gaps?.contains(2) != true && accepted.directions.count == 2)
  let stable = try art.stage(initial.directions[0], draft: initial)
  let (url, _) = try Production(book: book, art: art, cast: accepted).publish([1, 2]) { _ in }
  let novel = try Novel.load(url)
  guard let output = novel.theater?.scenes else { throw BookError.invalid }
  precondition(
    output.count == 2 && output[0].sheets == stable.sheets && output[0].caption == stable.caption)
  precondition(
    output[1].sheets.contains(accepted.sceneFigures![2]![1]!) && output[1].title == item.title)
  let plan = IllustrationFill(
    book: book, draft: accepted, selection: .init(first: 1, last: 2, count: 2), published: nil)
  precondition(plan.figures?[3]?[1] == accepted.sceneFigures?[2]?[1])
  print(
    "Revision: one passage and reference, strict response, preserved original, review after restart, actor isolation and EPUB passed."
  )
}

private func checkOriginals(_ work: Workshop, _ art: Repertory, _ draft: CastDraft) throws {
  let url = work.root.appendingPathComponent("originals.epub")
  var zip = try EPUBWriter()
  try zip.add(
    "META-INF/container.xml",
    Data(#"<container><rootfile full-path="OPS/book.opf"/></container>"#.utf8))
  try zip.add(
    "OPS/book.opf",
    Data(#"<package><item id="x" href="txt/x.xhtml"/><itemref idref="x"/></package>"#.utf8))
  let png = try Data(contentsOf: URL(fileURLWithPath: "Book/terrace.png"))
  try zip.add("OPS/img/art 1.png", png)
  try zip.add(
    "OPS/txt/x.xhtml",
    Data(
      #"<html><body><p>СКАЗКА</p><p>Раз.</p><img src="../img/art%201.png"/><p>Два.</p><img src="https://example.org/ignored"/><img src="../img/art%201.png"/></body></html>"#
        .utf8))
  try zip.finish().write(to: url)
  let imported = try Novel.load(url)
  let story = Story(title: "Сказка", range: 0..<1).selection(imported, scenes: 2)
  precondition(story.pictures.count == 2 && story.pictures[0].chapter == 1)
  let anchors = Set(story.pictures.map { $0.place(in: story) })
  let layout = Typesetter(
    book: story, plates: anchors, size: CGSize(width: 1100, height: 700), fontSize: 18)
  let pages = layout.allPages()
  precondition(pages.sorted() == pages && pages.filter(\.isPlate) == anchors.sorted())
  precondition(pages.last!.isPlate && layout.order.next(pages.last!, forward: true) == nil)
  var copy = draft
  copy.matchOriginals = true
  copy.independent = true
  let selection = IllustrationSelection(first: 1, last: 2, count: 1)
  let plan = IllustrationSchedule(story, selection: selection)
  let id = UUID().uuidString
  let dir = try work.prepare(plan.input, draft: copy, chapters: plan.numbers, art: art, id: id)
  for name in ["identity-0.jpg", "style-0.jpg"] {
    let bytes = try Data(contentsOf: dir.appendingPathComponent(name))
    precondition(bytes.starts(with: [255, 216]))
  }
  try png.write(to: dir.appendingPathComponent("figure-1-0.png"))
  try png.write(to: dir.appendingPathComponent("set-1.png"))
  try png.write(to: dir.appendingPathComponent("set-2.png"))
  try JSONEncoder().encode(copy.directions).write(to: dir.appendingPathComponent("response.json"))
  copy.pendingChapters = plan.numbers
  copy.request = id
  let incomplete = try work.receive(copy, art: art)
  precondition(incomplete.gaps == [1, 2])
  try Data(contentsOf: URL(fileURLWithPath: "Book/scene85.png")).write(
    to: dir.appendingPathComponent("figure-1-1.png"))
  try Data(contentsOf: URL(fileURLWithPath: "Book/scene86.png")).write(
    to: dir.appendingPathComponent("figure-2-1.png"))
  let result = try work.receive(copy, art: art)
  guard let unique = result.sceneFigures?[1]?[0] else { throw BookError.invalid }
  let scene = try art.stage(result.directions[0], draft: result)
  precondition(scene.sheets.contains(unique) && result.finishedCount == 2)
  _ = try work.snapshot(result, named: "Test")
  try work.save(draft)
  let snapshots = try work.snapshots()
  precondition(snapshots.count == 1 && snapshots[0].draft.sceneFigures?[1]?[0] == unique)
  try checkSeries(work, art, story, result, png)
  print("Originals, style references, per-scene poses, page index and snapshot isolation passed.")
}

private func checkA5(_ art: Repertory, _ cast: CastDraft) throws {
  let paragraphs = (1...160).map {
    "Абзац \($0). " + String(repeating: "Текст книги. ", count: 10) + "Конец абзаца."
  }
  let chapters = ["Раз.", paragraphs.joined(separator: "\n"), "Конец."].enumerated().map {
    Chapter(source: "\($0.offset)", part: "", title: "Глава \($0.offset+1)", text: $0.element)
  }
  let book = Novel(title: "Тест", author: "", chapters: chapters, theater: nil)
  let selection = IllustrationSelection(first: 1, last: 3, count: 1, everyA5: 2)
  let layout = IllustrationSchedule(book, selection: selection)
  let total = chapters.map { A5Layout.pages($0).count }.reduce(0, +)
  precondition(layout.numbers.count == (total + 1) / 2 && layout.positions[2]!.count > 4)
  precondition(layout.positions[2]![0] > 0 && layout.positions[1] == [0])
  var draft = cast
  draft.selection = selection
  draft.directions = draft.localPlan(layout.input, chapters: layout.numbers)
  draft.positions = layout.positions
  let result = try Production(book: book, art: art, cast: draft).publish(layout.numbers) { _ in }
  let live = try Novel.load(result.0)
  precondition(live.chapters.map(\.text) == chapters.map(\.text))
  precondition(
    live.theater!.scenes.map(\.place)
      == layout.numbers.map {
        let a = layout.anchors[$0]!
        return Place(chapter: a.chapter - 1, offset: ~a.offset)
      })
  let byChapter = IllustrationSelection(first: 2, last: 2, count: 7)
  let seven = IllustrationSchedule(book, selection: byChapter)
  precondition(seven.numbers.count == 7 && seven.anchors.values.allSatisfy { $0.chapter == 2 })
  let fill = IllustrationFill(book: book, draft: draft, selection: byChapter, published: nil)
  precondition(fill.kept.count == layout.numbers.count && fill.positions[2]!.contains(0))
  print(
    "A5: \(total) pages, \(layout.numbers.count) illustrations, chapter crossing and EPUB roundtrip passed."
  )
}

private func checkSeries(
  _ work: Workshop, _ art: Repertory, _ story: Novel, _ result: CastDraft, _ png: Data
) throws {
  let selection = IllustrationSelection(first: 1, last: 2, count: 1, everyA5: 3)
  var old = result
  old.matchOriginals = nil
  old.seriesID = UUID()
  old.seriesName = "Цвет"
  old.actors[0].portrait = old.sceneFigures?[1]?[0]
  try work.save(old)
  let legacy = try work.snapshots()
  let baseline = try work.catalog(active: old, legacy: legacy).map(\.id)
  let empty = CastDraft.newSeries(named: "С нуля", originals: nil, plan: selection, actors: [])
  precondition(
    !empty.canApprove && empty.actors.isEmpty && empty.referenceSelection(in: story).isEmpty)
  let emptyID = UUID().uuidString
  let emptyDir = try work.prepare(story, draft: empty, chapters: nil, art: art, id: emptyID)
  let emptyInput =
    try JSONSerialization.jsonObject(
      with: Data(contentsOf: emptyDir.appendingPathComponent("input.json"))) as! [String: Any]
  precondition(
    emptyInput["actors"] == nil && emptyInput["styleExamples"] == nil
      && emptyInput["costumes"] == nil)
  let files = try FileManager.default.contentsOfDirectory(atPath: emptyDir.path)
  precondition(Set(files) == ["input.json", "BRIEF.md"])
  var waiting = empty
  waiting.request = emptyID
  try JSONEncoder().encode([Actor(name: "Герой книги", detail: "", costume: 0)]).write(
    to: emptyDir.appendingPathComponent("response.json"))
  let withoutPortrait = try work.receive(waiting, art: art)
  precondition(withoutPortrait.ready && !withoutPortrait.canApprove)
  let stock = try? art.portrait(withoutPortrait.actors[0])
  precondition(stock == nil)
  try png.write(to: emptyDir.appendingPathComponent("actor-0.png"))
  let fresh = try work.receive(waiting, art: art)
  precondition(fresh.canApprove && fresh.actors[0].name == "Герой книги")
  try work.save(old)
  let ink = CastDraft.newSeries(named: "Тушь", originals: [1], plan: selection, actors: old.actors)
  precondition(ink.seriesID != old.seriesID && ink.directions.isEmpty && ink.customSets.isEmpty)
  precondition(
    ink.actors.map(\.name) == old.actors.map(\.name) && ink.actors.allSatisfy { $0.portrait == nil }
  )
  precondition(!ink.approved && ink.selection == selection && ink.independent == true)
  try work.activate(ink, replacing: old)
  let id = UUID().uuidString
  let job = try work.prepare(story, draft: ink, chapters: nil, art: nil, id: id)
  let input =
    try JSONSerialization.jsonObject(
      with: Data(contentsOf: job.appendingPathComponent("input.json"))) as! [String: Any]
  precondition(input["styleExamples"] as? [Int] == [2])
  let fm = FileManager.default
  precondition(fm.fileExists(atPath: job.appendingPathComponent("style-0.jpg").path))
  precondition(!fm.fileExists(atPath: job.appendingPathComponent("style-1.jpg").path))
  precondition(!fm.fileExists(atPath: job.appendingPathComponent("identity-0.jpg").path))
  var pending = ink
  pending.request = id
  try work.save(pending)
  let beforePreview = try Data(contentsOf: work.file)
  let catalog = try work.catalog(active: pending, legacy: legacy)
  guard let preview = catalog.first(where: { $0.id == old.seriesID })?.draft,
    !preview.directions.isEmpty
  else { throw WorkshopError.shape }
  for item in preview.directions {
    let scene = try art.stage(item, draft: preview)
    precondition(scene.chapter == item.chapter)
  }
  let afterPreview = try Data(contentsOf: work.file)
  precondition(beforePreview == afterPreview)
  let response = job.appendingPathComponent("response.json")
  try JSONEncoder().encode(ink.actors).write(to: response)
  let rejected = try? work.receive(pending, art: art)
  precondition(rejected == nil)
  for i in ink.actors.indices { try png.write(to: job.appendingPathComponent("actor-\(i).png")) }
  let accepted = try work.receive(pending, art: art)
  let completed = try work.load()
  precondition(completed.seriesID == ink.seriesID && completed.request == nil)
  precondition(preview.actors == old.actors && preview.customSets == old.customSets)
  let reopened = Workshop(root: work.root)
  let inserted = try reopened.catalog(active: accepted, legacy: legacy).map(\.id)
  precondition(inserted == baseline + [accepted.seriesID!])
  let others = try reopened.series(excluding: accepted.seriesID, legacy: legacy)
  guard let color = others.first(where: { $0.id == old.seriesID }) else {
    throw WorkshopError.shape
  }
  precondition(
    others.count == 2 && color.draft.actors == old.actors
      && color.draft.customSets == old.customSets)
  precondition(accepted.actors[0].portrait != old.actors[0].portrait)
  try reopened.activate(color.draft, replacing: accepted)
  let switched = try reopened.catalog(active: reopened.load(), legacy: legacy)
  precondition(switched.map(\.id) == inserted)
  let next = try reopened.series(excluding: old.seriesID, legacy: legacy)
  guard let saved = next.first(where: { $0.id == ink.seriesID }) else { throw WorkshopError.shape }
  precondition(saved.draft.actors == accepted.actors && saved.draft.referenceIndices == [1])
  try reopened.activate(saved.draft, replacing: color.draft)
  let again = try reopened.series(excluding: ink.seriesID, legacy: legacy)
  precondition(again.count == others.count && again.contains { $0.id == old.seriesID })
  var printed = accepted
  printed.approved = true
  printed.selection = IllustrationSelection(first: 1, last: 2, count: 1)
  printed.directions = old.directions
  let first = try Production(book: story, art: art, cast: old).publish([1, 2]) { _ in }
  let second = try Production(book: story, art: art, cast: printed).publish([1, 2]) { _ in }
  try work.register(first.0, draft: old, previous: nil, previousCount: 0)
  try work.register(
    second.0, draft: printed, previous: first.0.deletingLastPathComponent().lastPathComponent,
    previousCount: 2)
  let editions = try reopened.editions()
  precondition(editions.count == 2 && Set(editions.map(\.name)) == ["Цвет", "Тушь"])
  try checkRemoval(reopened, active: accepted, order: inserted)
  let afterRemoval = try reopened.editions()
  precondition(afterRemoval.map(\.directory) == editions.map(\.directory))
  for edition in editions {
    let savedBook = try Novel.load(
      work.folder(edition.directory).appendingPathComponent("Theatre.epub"))
    precondition(savedBook.theater?.scenes.count == 2)
  }
  print(
    "Series: legacy snapshot, cast references, incomplete response, independent portraits and two readable editions passed."
  )
}

private func checkRemoval(_ work: Workshop, active: CastDraft, order: [UUID]) throws {
  let legacy = try work.snapshots()
  let rows = try work.catalog(active: active, legacy: legacy)
  precondition(rows.map(\.id) == order && rows.count == 3)
  let first = rows[0].draft
  let archived = rows[1].draft
  var pending = active
  pending.request = UUID().uuidString
  try work.save(pending)
  do {
    try work.removeSeries(active, active: active, replacement: first)
    preconditionFailure("Must not remove a pending draft")
  } catch WorkshopError.waiting {}
  try work.removeSeries(archived, active: pending, replacement: nil)
  let stillPending = try work.load()
  precondition(stillPending.request == pending.request)
  let left = try work.catalog(active: stillPending, legacy: work.snapshots())
  precondition(left.map(\.id) == [order[0], order[2]])
  try work.save(active)
  try work.removeSeries(active, active: active, replacement: first)
  let reopened = Workshop(root: work.root)
  let next = try reopened.load()
  let only = try reopened.catalog(active: next, legacy: reopened.snapshots())
  precondition(next.seriesID == order[0] && only.map(\.id) == [order[0]])
  precondition(next.customSets == first.customSets)
  try reopened.removeSeries(next, active: next, replacement: nil)
  precondition(!FileManager.default.fileExists(atPath: reopened.file.path))
  let backups = try reopened.snapshots()
  let empty = try reopened.series(excluding: nil, legacy: backups)
  precondition(empty.isEmpty)
  precondition(
    backups.contains { $0.draft.seriesID == active.seriesID && $0.draft.actors == active.actors })
  precondition(backups.contains { $0.id == archived.seriesID })
  let restored = backups.first { $0.draft.seriesID == next.seriesID }!
  var copy = restored.draft
  copy.seriesID = UUID()
  try reopened.save(copy)
  let afterRestore = try reopened.catalog(active: copy, legacy: backups)
  precondition(afterRestore.map(\.id) == [copy.seriesID!])
  print(
    "Series: stable order, pending protection, inactive, active, legacy and last removal, restoration passed."
  )
}

// The supplied book follows exactly the same workflow as another series.
func checkFirstEdition(_ files: [String], book: Novel) throws {
  guard files.count == 3, let theater = book.theater else { return }
  let fm = FileManager.default
  let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try fm.createDirectory(at: temp, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: temp) }
  for (file, name) in zip(
    files + ["Book/Portraits.json"],
    ["anna.epub", "anna-books.epub", "anna-kindle.epub", "Portraits.json"])
  {
    try fm.copyItem(at: URL(fileURLWithPath: file), to: temp.appendingPathComponent(name))
  }
  let work = Workshop(root: temp.appendingPathComponent("Library"))
  try work.importFirstEdition(from: temp)
  let saved = try work.load()
  precondition(saved.approved && saved.ready && saved.independent == true)
  precondition(saved.actors.compactMap(\.portraitIndex) == Array(0..<9))
  precondition(saved.styleSamples.count == 3)
  let published = try work.editions()
  precondition(
    published.count == 1 && published[0].id == saved.seriesID && published[0].count == 239)
  let here = try String(
    contentsOf: work.root.appendingPathComponent("published.txt"), encoding: .utf8)
  precondition(here == published[0].directory)
  let folder = try work.folder(here)
  for name in ["Theatre.epub", "Books.epub", "Kindle.epub"] {
    precondition(fm.isReadableFile(atPath: folder.appendingPathComponent(name).path))
  }
  let art = Repertory(
    theater: theater, assets: work.root, published: theater,
    portraitFolder: URL(fileURLWithPath: "Book", isDirectory: true))
  let addition = IllustrationFill(
    book: book, draft: saved, selection: .init(first: 22, last: 22, count: 2), published: theater)
  precondition(addition.missing == [23] && addition.kept.count == 239)
  let layout = IllustrationSchedule(
    book, selection: addition.selection, positions: addition.positions)
  var extended = saved
  var job = saved
  job.pendingFill = addition
  let request = try work.prepare(
    layout.input, draft: job, chapters: addition.missing, art: art, id: UUID().uuidString)
  let files = try fm.contentsOfDirectory(atPath: request.path)
  precondition(files.filter { $0.hasPrefix("identity-") }.count == 13)
  precondition(files.filter { $0.hasPrefix("style-") }.count == 3)
  let payload =
    try JSONSerialization.jsonObject(
      with: Data(contentsOf: request.appendingPathComponent("input.json"))) as! [String: Any]
  precondition((payload["chapters"] as? [[String: Any]])?.count == 1)
  precondition((payload["styleExamples"] as? [Int])?.first == 22)
  let new = saved.localPlan(layout.input, chapters: addition.missing)
  try addition.merge(into: &extended, records: new, images: [:])
  precondition(extended.directions.count == 240 && extended.originals?.count == 239)
  extended.checkArtwork(in: art)
  let retry = IllustrationFill(
    book: book, draft: extended, selection: addition.selection, published: theater)
  precondition(retry.keptCount == 239 && retry.missing == [23])
  var next = extended
  next.pendingFill = retry
  let nextDir = try work.prepare(
    layout.input, draft: next, chapters: retry.missing, art: art, id: UUID().uuidString)
  let retryInput =
    try JSONSerialization.jsonObject(
      with: Data(contentsOf: nextDir.appendingPathComponent("input.json"))) as! [String: Any]
  precondition(
    (retryInput["chapters"] as? [[String: Any]])?.first?["plannedAction"] as? String
      == new[0].caption)
  var single = extended
  single.revision = IllustrationRevision(number: 23, feedback: "Нарисовать по описанию")
  let singleDir = try work.prepare(
    layout.input, draft: single, chapters: [23], art: art, id: UUID().uuidString)
  precondition(!fm.fileExists(atPath: singleDir.appendingPathComponent("reference.jpg").path))
  let encoder = JSONEncoder()
  encoder.outputFormatting = .sortedKeys
  for (index, original) in theater.scenes.enumerated() {
    let item = extended.directions[index + (index >= 22 ? 1 : 0)]
    let stage = try layout.position(art.stage(item, draft: extended))
    let layers = try encoder.encode(stage.layers)
    let source = try encoder.encode(original.layers)
    precondition(stage.place == original.place && layers == source)
  }
  extended.seriesName = "Test"
  try work.save(extended)
  try work.importFirstEdition(from: temp)
  let reopened = try work.load()
  let catalog = try work.catalog(active: reopened, legacy: [])
  precondition(
    catalog.count == 1 && reopened.displayName == "Test" && reopened.directions.count == 240)
  let (url, _) = try Production(book: book, art: art, cast: extended).publish(layout.numbers) { _ in
  }
  let edition = try Novel.load(url)
  precondition(
    edition.theater?.scenes.count == 239 && extended.gaps == [23]
      && edition.chapters.map(\.text) == book.chapters.map(\.text))
  try work.removeSeries(reopened, active: reopened, replacement: nil)
  try work.importFirstEdition(from: temp)
  precondition(!fm.fileExists(atPath: work.file.path))
  let copies = try work.snapshots()
  precondition(copies.count == 1 && copies[0].draft.directions.count == 240)
  print(
    "Editable first edition: 13 identities, 239 original layers and positions retained, pending caption excluded from publication, relaunch and deletion passed."
  )
}

// Distinct widths make a top/bottom or left/right swap visible to the test.
private func testSheet(
  _ rows: [[String]], opaque: Bool = false, bridge: Bool = false, overlap: Bool = false
) -> Data {
  let w = 600
  let h = rows.count * 180
  let ctx = CGContext(
    data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  ctx.setFillColor(CGColor(gray: 0.2, alpha: 1))
  if opaque { ctx.fill(CGRect(x: 0, y: 0, width: w, height: h)) }
  if bridge { ctx.fill(CGRect(x: 80, y: 50, width: 32, height: h - 100)) }
  var n = 0
  for (i, row) in rows.enumerated() {
    let step = w / row.count
    for j in row.indices {
      ctx.fill(CGRect(x: step * j + 28, y: h - 180 * (i + 1) + 25, width: 75 + n * 8, height: 105))
      n += 1
    }
  }
  if overlap {
    ctx.fill(CGRect(x: 50, y: 112, width: 330, height: 35))
  }
  let data = NSMutableData()
  let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
  CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
  precondition(CGImageDestinationFinalize(dest))
  return data as Data
}

private func checkSheets(_ work: Workshop, _ art: Repertory, _ book: Novel, _ base: CastDraft)
  throws
{
  let portraits = ArtSheet.portraits(start: 0, count: 7)
  precondition(portraits.count == 2 && portraits[1].rows == [["actor-6"]])
  let grid = portraits[0]
  let six = try grid.split(testSheet(grid.rows))
  precondition(six.count == 6)
  for i in 0..<6 {
    let src = CGImageSourceCreateWithData(six["actor-\(i)"]! as CFData, nil)!
    let image = CGImageSourceCreateImageAtIndex(src, 0, nil)!
    precondition(image.width == 79 + i * 8 && image.height == 109)
  }
  for count in 1...6 {
    let sheet = ArtSheet.portraits(start: 11, count: count)[0]
    let parts = try sheet.split(testSheet(sheet.rows))
    precondition(parts.count == count && parts["actor-11"] != nil)
  }
  let overlap = ArtSheet.portraits(start: 0, count: 2)[0]
  let touching = try? overlap.split(testSheet(overlap.rows, overlap: true))
  precondition(touching == nil)
  let bad = try? grid.split(testSheet(grid.rows, opaque: true))
  let joined = try? grid.split(testSheet(grid.rows, bridge: true))
  precondition(bad == nil && joined == nil)
  var empty = CastDraft(actors: [])
  empty.portraitSheets = true
  let castID = UUID().uuidString
  let castDir = try work.prepare(book, draft: empty, chapters: nil, art: nil, id: castID)
  empty.request = castID
  let people = (0..<7).map { Actor(name: "Имя \($0)", detail: "", costume: 0) }
  try JSONEncoder().encode(people).write(to: castDir.appendingPathComponent("response.json"))
  for sheet in portraits {
    try testSheet(sheet.rows).write(to: castDir.appendingPathComponent(sheet.file))
  }
  let cast = try work.receive(empty, art: art)
  precondition(cast.canApprove && cast.actors.compactMap(\.portrait).count == 7)

  var job = base
  let plan = IllustrationSelection(first: 1, last: 2, count: 1)
  job.selection = plan
  job.storyboard = Storyboard(selection: plan, positions: nil)
  let ids = [1, 2]
  let id = UUID().uuidString
  let dir = try work.prepare(book, draft: job, chapters: ids, art: art, id: id)
  let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
  precondition(Set(files) == ["BRIEF.md", "input.json"])
  job.request = id
  job.pendingChapters = ids
  job.expectsStaging = true
  let left = Placement(x: 620, foot: 555, height: 450)
  let right = Placement(x: 1310, foot: 570, height: 495)
  let staging = Staging(
    mood: "Тревога", gesture: "Рядом", palette: "Закат", figures: [left, right], prop: nil)
  let solo = Staging(mood: "Покой", gesture: "Ждёт", palette: "Луна", figures: [left], prop: right)
  let first = Direction(
    chapter: 1, title: "Бал", caption: "В зале", setting: 0, actors: [0, 1], staging: staging)
  let last = Direction(
    chapter: 2, title: "Дома", caption: "За окном", setting: 0, actors: [2], staging: solo)
  try JSONEncoder().encode([last, first]).write(to: dir.appendingPathComponent("response.json"))
  try #"[{"name":"Гость","detail":"В очках"}]"#.write(
    to: dir.appendingPathComponent("new-cast.json"),
    atomically: true, encoding: .utf8)
  let reviewed = try work.receive(job, art: art)
  precondition(reviewed.request == nil && reviewed.storyboard?.scenes.map(\.chapter) == ids)
  precondition(
    reviewed.actors == base.actors && reviewed.directions[0].title == base.directions[0].title)
  var edit = try work.load()
  edit.storyboard?.scenes[0].staging?.palette = "Медный свет"
  try work.save(edit)
  var approved = try work.load()
  let renderID = UUID().uuidString
  let draw = try work.prepare(book, draft: approved, chapters: ids, art: art, id: renderID)
  let input = try String(contentsOf: draw.appendingPathComponent("input.json"), encoding: .utf8)
  precondition(
    input.contains("Медный свет") && input.contains("scenes-1.png") && input.contains("cast-2.png"))
  approved.request = renderID
  let pair = ArtSheet.scenes([first, last], revision: false)[0]
  let odd = ArtSheet.scenes([first, last, first], revision: false)
  precondition(odd.count == 2 && odd.last?.rows.count == 2)
  precondition(
    pair.rows == [["set-1"], ["figure-1-0", "figure-1-1"], ["set-2"], ["figure-2-2", "prop-2"]])
  try testSheet([["actor-2"]]).write(to: draw.appendingPathComponent("cast-2.png"))
  try testSheet(pair.rows, opaque: true).write(to: draw.appendingPathComponent(pair.file))
  try #"{"complete":true}"#.write(
    to: draw.appendingPathComponent("response.json"), atomically: true, encoding: .utf8)
  let failed = try? work.receive(approved, art: art)
  let intact = try work.load()
  precondition(failed == nil && intact.storyboard != nil && intact.actors == base.actors)
  try testSheet(pair.rows).write(to: draw.appendingPathComponent(pair.file))
  let result = try work.receive(approved, art: art)
  precondition(result.finishedCount == 2 && result.storyboard == nil && result.actors.count == 3)
  precondition(result.directions.first?.staging?.palette == "Медный свет")
  for dir in result.finished {
    let scene = try art.stage(dir, draft: result)
    let pieces = try CardPrint.pieces(scene, load: art.bytes)
    precondition(pieces.count == 4)
  }
  // A failed pair leaves only those IDs as gaps. Review edits still belong to the scene.
  let third = Direction(
    chapter: 3, title: "Эпилог", caption: "Затихает", setting: 0, actors: [0],
    staging: Staging(mood: "Сон", gesture: "Сидит", palette: "Ночь", figures: [left], prop: nil))
  var partial = approved
  partial.storyboard?.scenes.append(third)
  partial.pendingChapters = [1, 2, 3]
  let incomplete = try work.receive(partial, art: art, persist: false)
  precondition(incomplete.gaps == [3] && incomplete.finishedCount == 2)
  var revision = result
  revision.revision = IllustrationRevision(number: 1, feedback: "Поменять цвет")
  revision.storyboard = Storyboard(selection: plan, positions: nil, scenes: [first])
  revision.pendingChapters = [1]
  let revisionID = UUID().uuidString
  let revisionDir = try work.prepare(book, draft: revision, chapters: [1], art: art, id: revisionID)
  revision.request = revisionID
  let sheet = ArtSheet.scenes([first], revision: true)[0]
  try testSheet(sheet.rows).write(to: revisionDir.appendingPathComponent(sheet.file))
  try #"{"complete":true}"#.write(
    to: revisionDir.appendingPathComponent("response.json"), atomically: true, encoding: .utf8)
  let compared = try work.receive(revision, art: art)
  precondition(compared.revision?.proposal != nil && compared.customSets == result.customSets)
  let replacement = try compared.acceptingRevision()
  precondition(
    replacement.customSets[1] != result.customSets[1]
      && replacement.customSets[2] == result.customSets[2])
  print(
    "Sheets: 1–6 portraits, overflow, paired scenes, approval, restored edits, new cast, alpha, rejected seams and pop-up assembly passed."
  )
}

func checkReadingSync(_ book: Novel) throws {
  let fm = FileManager.default
  let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try fm.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: folder) }
  let mac = UUID()
  let phone = UUID()
  let pad = UUID()
  let id = book.readingID
  let chapter = 85
  let left = Place(chapter: chapter, offset: 400)
  let right = Place(chapter: chapter, offset: 1978)
  let illustration = Place(chapter: chapter, offset: ~1200)
  var first = ReadingLog()
  first.books[id] = .init(
    cursor: .init(point: right, time: 10, device: mac),
    marks: [left: .init(point: left, time: 11, device: mac)])
  _ = try first.exchange(in: folder, device: mac)
  var second = ReadingLog()
  second.books[id] = .init(
    cursor: .init(point: left, time: 20, device: phone),
    marks: [illustration: .init(point: illustration, time: 15, device: phone)])
  let fromMac = try second.exchange(in: folder, device: phone)
  precondition(fromMac.books[id]?.bookmarks == [left])
  var third = ReadingLog()
  let both = try third.exchange(in: folder, device: pad)
  precondition(both.books[id]?.bookmarks == [left, illustration])
  precondition(both.books[id]?.cursor?.point == left)
  third.books[id] = .init(marks: [left: .init(point: left, time: 25, device: pad, removed: true)])
  _ = try third.exchange(in: folder, device: pad)
  let back = try first.exchange(in: folder, device: mac)
  precondition(back.books[id]?.bookmarks == [illustration])
  precondition(back.books[id]?.cursor?.point == left)
  precondition(Place(chapter: Int.max, offset: 0).validated(in: book) == nil)
  precondition(Place(chapter: 85, offset: Int.min).validated(in: book) == nil)
  let suite = UUID().uuidString
  let defaults = UserDefaults(suiteName: suite)!
  defer { defaults.removePersistentDomain(forName: suite) }
  defaults.set(try JSONEncoder().encode(right), forKey: "anna.place")
  defaults.set(try JSONEncoder().encode([left]), forKey: "anna.marks")
  MainActor.assumeIsolated {
    let store = ReadingHistory(defaults: defaults)
    store.register(key: "anna", id: id)
    store.register(key: "icloud-series", id: id)
    precondition(store.state(id).cursor?.point == right && store.state(id).bookmarks == [left])
    store.save(left, percent: 36, id: id)
    store.bookmark(left, removed: true, id: id)
    let reopened = ReadingHistory(defaults: defaults)
    precondition(reopened.state(id).bookmarks.isEmpty && reopened.state(id).cursor?.point == left)
    precondition(defaults.integer(forKey: "icloud-series.percent") == 36)
  }
  for w in [375, 430, 1024] {
    let layout = Typesetter(
      book: book, plates: [illustration], size: CGSize(width: w, height: 715), fontSize: 19)
    let page = layout.order.resolve(right)
    precondition(page <= right && layout.page(page) != nil)
    precondition(layout.order.resolve(illustration) == illustration)
    let head = layout.page(Place(chapter: chapter, offset: 0))!
    let lines = CTFrameGetLines(head.columns[0].0) as! [CTLine]
    for line in lines.dropFirst() {
      for run in CTLineGetGlyphRuns(line) as! [CTRun] {
        let attributes = CTRunGetAttributes(run) as NSDictionary
        if let style = attributes[NSAttributedString.Key.paragraphStyle] as? NSParagraphStyle {
          precondition(style.alignment != .justified)
        }
      }
    }
  }
  print("Reading: three-device merge, backward jump, offline removal, migration and reflow passed.")
}
