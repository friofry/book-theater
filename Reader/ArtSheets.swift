import Foundation
import ImageIO

// Keep the current edition intact until the approved drawings arrive.
struct Storyboard: Codable {
  let selection: IllustrationSelection
  let positions: [Int: [Int]]?
  var scenes = [Direction]()
  var additions = [Actor]()

  func validate(in draft: CastDraft, ids: [Int]) throws {
    var cast = draft
    cast.actors += additions
    guard cast.ready, scenes.map(\.chapter) == ids, Set(ids).count == ids.count,
      cast.valid(scenes, for: ids),
      scenes.allSatisfy({
        $0.staging != nil && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          && !$0.caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      })
    else { throw WorkshopError.shape }
  }
}

// The names and reading order of all slots are determined locally.
struct ArtSheet: Encodable {
  let file: String
  let rows: [[String]]

  static func portraits(start: Int, count: Int) -> [Self] {
    stride(from: start, to: start + count, by: 6).map { first in
      let slots = (first..<min(first + 6, start + count)).map { "actor-\($0)" }
      let columns = slots.count == 4 ? 2 : min(slots.count, 3)
      let rows = stride(from: 0, to: slots.count, by: columns).map {
        Array(slots.dropFirst($0).prefix(columns))
      }
      return Self(file: "cast-\(first).png", rows: rows)
    }
  }

  static func scenes(_ list: [Direction], revision: Bool) -> [Self] {
    stride(from: 0, to: list.count, by: 2).map { start in
      var rows = [[String]]()
      for item in list.dropFirst(start).prefix(2) {
        let id = item.chapter
        rows.append(["set-\(id)"])
        var figures = item.actors.map { revision ? "figure-\($0)" : "figure-\(id)-\($0)" }
        if item.staging?.prop != nil { figures.insert("prop-\(id)", at: 1) }
        rows.append(figures)
      }
      return Self(file: "scenes-\(list[start].chapter).png", rows: rows)
    }
  }

  // Allow uneven gutters, but never cut across an opaque figure. PNG coordinates
  // and the alpha mask both have the first scanline at the top of the sheet.
  func split(_ data: Data) throws -> [String: Data] {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      CGImageSourceGetType(source) as String? == "public.png",
      CGImageSourceGetCount(source) == 1,
      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let w = props[kCGImagePropertyPixelWidth] as? Int,
      let h = props[kCGImagePropertyPixelHeight] as? Int,
      (64...4096).contains(w), (64...4096).contains(h), w * h <= 9_000_000,
      props[kCGImagePropertyHasAlpha] as? Bool == true,
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
      let mask = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          | CGBitmapInfo.byteOrder32Big.rawValue),
      let buffer = mask.data
    else { throw WorkshopError.sheet }
    mask.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    let alpha = buffer.assumingMemoryBound(to: UInt8.self)
    defer { withExtendedLifetime(mask) {} }
    var scan = [Int](repeating: 0, count: h)
    for y in 0..<h {
      for x in 0..<w where alpha[(y * w + x) * 4 + 3] >= 32 { scan[y] += 1 }
    }
    let bands = try Self.bands(scan, count: rows.count)
    var output = [String: Data]()
    for (row, ys) in zip(rows, bands) {
      var columns = [Int](repeating: 0, count: w)
      for y in ys {
        for x in 0..<w where alpha[(y * w + x) * 4 + 3] >= 32 { columns[x] += 1 }
      }
      guard let slots = try? Self.bands(columns, count: row.count) else {
        let parts = try Self.outlines(pixels: alpha, width: w, ys: ys, names: row)
        output.merge(parts) { old, _ in old }
        continue
      }
      for (name, xs) in zip(row, slots) {
        var left = w
        var right = -1
        var top = h
        var bottom = -1
        var solid = 0
        var clear = 0
        for y in ys {
          for x in xs {
            let a = alpha[(y * w + x) * 4 + 3]
            if a < 16 { clear += 1 }
            if a >= 128 { solid += 1 }
            if a < 32 { continue }
            left = min(left, x)
            right = max(right, x)
            top = min(top, y)
            bottom = max(bottom, y)
          }
        }
        let area = xs.count * ys.count
        guard clear > area / 50, solid > max(256, area / 100),
          left > 0, top > 0, right < w - 1, bottom < h - 1,
          right - left >= 31, bottom - top >= 31
        else { throw WorkshopError.sheet }
        let x = max(xs.lowerBound, left - 2)
        let y = max(ys.lowerBound, top - 2)
        let rect = CGRect(
          x: x, y: y, width: min(xs.upperBound, right + 3) - x,
          height: min(ys.upperBound, bottom + 3) - y)
        guard let cut = image.cropping(to: rect) else { throw WorkshopError.sheet }
        output[name] = try Self.png(cut)
      }
    }
    return output
  }

  private static func bands(_ counts: [Int], count: Int) throws -> [Range<Int>] {
    let step = counts.count / count
    var edges = [0]
    for i in 1..<count {
      let center = counts.count * i / count
      let radius = step / 3
      guard
        let split = ((center - radius)...(center + radius)).filter({
          $0 > 0 && $0 + 1 < counts.count && counts[$0 - 1] == 0 && counts[$0] == 0
            && counts[$0 + 1] == 0
        }).min(by: { abs($0 - center) < abs($1 - center) })
      else { throw WorkshopError.sheet }
      edges.append(split)
    }
    edges.append(counts.count)
    return zip(edges, edges.dropFirst()).map { $0..<$1 }
  }

  // A hand can reach over a trunk. Isolate connected silhouettes when their
  // horizontal bounds overlap, but refuse to guess when two silhouettes touch.
  private static func outlines(
    pixels: UnsafePointer<UInt8>, width: Int, ys: Range<Int>,
    names: [String]
  ) throws -> [String: Data] {
    let size = ys.count * width
    let start = ys.lowerBound * width
    var visited = [Bool](repeating: false, count: size)
    var parts = [(x: Int, image: Data)]()
    for seed in 0..<size where !visited[seed] && pixels[4 * (start + seed) + 3] >= 32 {
      var indices = [seed]
      var cursor = 0
      visited[seed] = true
      var x0 = width
      var y0 = ys.count
      var x1 = 0
      var y1 = 0
      var solid = 0
      while cursor < indices.count {
        let i = indices[cursor]
        let x = i % width
        let y = i / width
        cursor += 1
        if pixels[4 * (start + i) + 3] >= 128 { solid += 1 }
        x0 = min(x0, x)
        y0 = min(y0, y)
        x1 = max(x1, x)
        y1 = max(y1, y)
        for dy in -1...1 where y + dy >= 0 && y + dy < ys.count {
          for dx in -1...1 where x + dx >= 0 && x + dx < width {
            let j = i + dy * width + dx
            if !visited[j] && pixels[4 * (start + j) + 3] >= 32 {
              indices.append(j)
              visited[j] = true
            }
          }
        }
      }
      if indices.count < 64 { continue }
      let w = x1 - x0 + 5
      let h = y1 - y0 + 5
      guard solid > max(256, size / names.count / 100), w >= 36, h >= 36, x0 > 0, y0 > 0,
        x1 < width - 1, y1 < ys.count - 1, parts.count < names.count,
        let ctx = CGContext(
          data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            | CGBitmapInfo.byteOrder32Big.rawValue), let data = ctx.data
      else { throw WorkshopError.sheet }
      for i in indices {
        let offset = (i / width - y0 + 2) * w + (i % width - x0 + 2)
        data.advanced(by: 4 * offset).copyMemory(
          from: pixels.advanced(by: 4 * (start + i)), byteCount: 4)
      }
      guard let cut = ctx.makeImage() else { throw WorkshopError.sheet }
      parts.append((x0 + x1, try png(cut)))
    }
    guard parts.count == names.count else { throw WorkshopError.sheet }
    var output = [String: Data]()
    for (name, part) in zip(names, parts.sorted(by: { $0.x < $1.x })) { output[name] = part.image }
    return output
  }

  private static func png(_ image: CGImage) throws -> Data {
    let scale = min(
      2048 / Double(max(image.width, image.height)),
      (2_400_000 / Double(image.width * image.height)).squareRoot())
    let factor = min(scale, max(1, 64 / Double(min(image.width, image.height))))
    let width = Int(Double(image.width) * factor)
    let height = Int(Double(image.height) * factor)
    guard min(width, height) >= 64 else { throw WorkshopError.sheet }
    var result = image
    if width != image.width || height != image.height {
      guard
        let ctx = CGContext(
          data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { throw WorkshopError.sheet }
      ctx.interpolationQuality = .high
      ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      guard let scaled = ctx.makeImage() else { throw WorkshopError.sheet }
      result = scaled
    }
    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
    else { throw WorkshopError.sheet }
    CGImageDestinationAddImage(dest, result, nil)
    guard CGImageDestinationFinalize(dest) else { throw WorkshopError.sheet }
    return data as Data
  }
}

extension Workshop {
  static let planBrief = """
    TEXT ONLY. Do not generate or edit images, run image tools or create PNGs. The reader will
    review and edit this storyboard before a separate drawing job. Read input.json. For every
    supplied passage, in order, return one record in the response.json array:
    {"chapter":1,"title":"scene title","caption":"concrete action, setting and subtext",
    "setting":0,"actors":[0,1],"staging":{"mood":"what changes and what is hidden",
    "gesture":"gaze, hands, body language and distance","palette":"light source, dominant hue,
    shadows, contrast and one meaningful accent","figures":[{"x":620,"foot":565,"height":510},
    {"x":1410,"foot":580,"height":480}],"prop":{"x":1010,"foot":590,"height":230}}}.
    Chapter values are illustration IDs, possibly sparse. Suffixes 1/3, 2/3 etc mark moments
    in the same chapter. Read all passages before planning the sequence. Vary poses, actions,
    distances and compositions. Use plannedAction when consistent. For a revision address
    feedback, keeping unspecified details of current. If restoredFromBook, use reference.jpg
    for likeness and scenery instead of inferring a cast from placeholder IDs.
    Use a short title (110 characters maximum), caption up to 600 characters, each staging
    text field up to 500. Describe a specific change, a visible action and its emotional cause.
    Identify people by aliases, pronouns, inflections and patronymics. Use one or two distinct
    actor indices per scene from left to right. Only depict people actually present. For contact
    use one group under one lead ID and name the others in gesture. Use one placement per actor
    ID in that order. Choose x from 310 to 1710, foot 495 (far) to 595 (near), height 80 to 620,
    all integers. A held item or chair belongs with the figure. Only include prop for a separate
    meaningful object, naming it in gesture. Setting must be a valid settings index.
    For missing named actors create new-cast.json, an array of {"name":"canonical name",
    "detail":"role and stable visual traits","aliases":["nickname"]} in first appearance order.
    Use each new ID in actors at least once. Begin at the number of supplied actors, maximum ID 63.
    Never duplicate the existing cast, include unnamed extras or add people merely mentioned.
    Plan the color arc across the whole sequence and consider previousPalette and nextPalette
    from finished neighbours. At a change in feeling shift at least two of dominant hue,
    light/dark balance, saturation and shadow temperature. Keep the change visible at thumbnail
    size. Use large areas of light and shade for monochrome or restricted styles. Preserve
    time, costume identity, location and medium. Warm paper and sepia ink can carry cool washes.
    """

  static let sheetBrief = """
    Use the built-in image generation tool. Its automatic output directory is expected. Copy
    each returned original transparent PNG into this folder. No API keys, CLI image fallback,
    third-party services, scripts for drawing, cropping, packing, or erasing backgrounds.
    Swift will separate and validate the cutouts locally. Generate each complete sheet in ONE
    image call, real alpha, no white matte, checkerboard, labels, grid lines, floor, book,
    loose shadows or text. Leave clear transparent gutters at every row and column division
    and a margin at the canvas edges. All rows have equal height. Within each row divide
    the width equally among its slots. Center exactly one complete, uncut asset in each cell.
    Use the largest practical resolution up to 4096 per side and 9 megapixels total.
    Portraits: up to SIX full-length people per sheet. Number by zero-based actor index.
    Use cast-FIRST.png where FIRST is the first index on that sheet. Read left to right,
    top to bottom. For 1 to 3 people use one row, for 4 use 2+2, for 5 use 3+2, for 6 use 3+3.
    Example: 8 people use cast-0.png and cast-6.png. No filler figures. Match style-*.jpg
    if supplied for technique, pigments, linework and edge treatment only.
    """

  static let renderBrief = """
    Follow approvedScenes in input.json exactly, including the reader's edits. These override
    earlier suggestions. Do not replan or renumber. The sheets array defines exact filenames
    and rows in order. First generate the listed cast sheets for additions, using the new IDs
    after actors. Reuse these faces and identity-I.jpg as references for age, hair, costume and
    proportions, never for poses. If revising, inspect reference.jpg when available.
    Generate TWO successive scenes on ONE portrait-oriented sheet, four horizontal rows.
    Each scene occupies two rows. First draw one continuous panoramic backdrop without figures
    across the row, then one row of the indicated separate figures in actor order and optional
    prop directly after the FIRST figure, exactly as listed in rows. For an odd last scene use one sheet with just two rows. No blank rows.
    In the prompt for each sheet describe each moment independently: gaze, hands, weight,
    expression, the exact action and visual subtext. Draw a fresh pose each time. Keep held
    objects and seats attached to their person. Never duplicate the prop in other slots.
    Apply the approved light and palette to scenery, figures and props together, varying large
    color areas and shadow contrast between beats. Preserve the series technique and likeness.
    Check that scenes differ at thumbnail size. Never change the approved plan or cast.
    After all available sheets are saved write response.json containing only {"complete":true}.
    If generation stops early still write that marker for finished sheets and report omissions.
    """
}
