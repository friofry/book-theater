import CoreGraphics
import CoreText
import Foundation
import ImageIO

extension Illustration {
  func pageText(in book: Novel) -> String {
    guard book.chapters.indices.contains(chapter - 1) else { return "" }
    let section = book.chapters[chapter - 1]
    let body = section.text as NSString
    let start = max(0, (anchor ?? 0) - section.title.utf16.count - 1)
    guard start < body.length else { return "" }
    let range = NSRange(location: start, length: min(2400, body.length - start))
    return body.substring(with: body.rangeOfComposedCharacterSequences(for: range))
  }

  // Older editions cut the book from an atlas that also contains furniture
  // and people. Match just that cutout, leaving custom books alone.
  var hasLegacyBook: Bool {
    guard let base = layers.first, base.drawing == .book, base.axis == 777,
      ["scene.png", "scene.heic"].contains(base.sheet ?? file)
    else { return false }
    return base.path.hasPrefix("11,708 16,690 126,538 184,405 ")
  }

  func onCleanPages(_ book: Flat) -> Illustration {
    guard hasLegacyBook, book.drawing == .book, let sheet = book.sheet else { return self }
    var updated = layers
    updated[0] = book
    for i in updated.indices.dropFirst() {
      let part = updated[i]
      let backdrop = i == 1 && (part.width ?? 0) > 1500
      let axis = backdrop ? max(457, part.axis) : min(597, part.axis)
      updated[i] = Flat(
        drawing: part.drawing, sheet: part.sheet, delay: part.delay, axis: axis,
        center: part.center, width: backdrop ? part.width.map { min(1680, $0) } : part.width,
        path: part.path)
    }
    return Illustration(
      chapter: chapter, file: updated.contains { $0.sheet == nil } ? file : sheet,
      title: title, caption: caption, excerpt: excerpt, layers: updated, anchor: anchor,
      number: number)
  }
}

// Coordinates in open-book.png. The outer margins widen towards the reader
// and both baselines follow the curved fore-edge up to the gutter.
private enum PageInk {
  static func draw(_ text: String, on g: CGContext) {
    guard !text.isEmpty else { return }
    let font = CTFontCreateWithName("TimesNewRomanPSMT" as CFString, 30, nil)
    let source = NSAttributedString(
      string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
    let setter = CTTypesetterCreateWithAttributedString(source)
    let rows = 13
    var lines = [CTLine]()
    var cursor = 0
    while cursor < source.length && lines.count < rows * 2 {
      let length = CTTypesetterSuggestLineBreak(setter, cursor, 810)
      guard length > 0 else { break }
      lines.append(CTTypesetterCreateLine(setter, CFRange(location: cursor, length: length)))
      cursor += length
    }
    g.saveGState()
    defer { g.restoreGState() }
    g.setFillColor(red: 0.29, green: 0.15, blue: 0.07, alpha: 0.22)
    let split = (lines.count + 1) / 2
    for (index, line) in lines.enumerated() {
      let left = index < split
      let row = index % split + rows - split
      let depth = CGFloat(row) / CGFloat(rows - 1)
      let width = 735 + 104 * depth
      let height = 0.39 + 0.08 * depth
      let start = left ? 1015 - width : 1155
      g.saveGState()
      g.translateBy(x: start, y: 206 + 183 * depth)
      g.scaleBy(x: width / 810, y: -height)
      for run in CTLineGetGlyphRuns(line) as! [CTRun] {
        let count = CTRunGetGlyphCount(run)
        guard count > 0 else { continue }
        let attributes = CTRunGetAttributes(run) as NSDictionary
        let face = attributes[kCTFontAttributeName] as! CTFont
        var glyphs = [CGGlyph](repeating: 0, count: count)
        var points = [CGPoint](repeating: .zero, count: count)
        CTRunGetGlyphs(run, CFRange(), &glyphs)
        CTRunGetPositions(run, CFRange(), &points)
        for i in points.indices {
          let x = abs(start + points[i].x * width / 810 - 1085)
          let curve = 57 * exp(-x / 85) + (27 + 15 * depth) * (1 - cos((x - 290) / 158)) / 2
          points[i].y -= curve / height
        }
        CTFontDrawGlyphs(face, glyphs, points, count, g)
      }
      g.restoreGState()
    }
  }
}

// The same cutouts and white-paper key serve the live theater,
// its gallery and the flat fallback printed into standard EPUB readers.
struct CardPrint {
  static let canvas = CGSize(width: 2080, height: 1070)
  let image: CGImage
  let flat: Flat
  let size: CGSize
  let x: CGFloat

  private static func context(_ size: CGSize, scale: CGFloat) throws -> CGContext {
    guard
      let g = CGContext(
        data: nil, width: Int(ceil(size.width * scale)),
        height: Int(ceil(size.height * scale)), bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw BookError.limit }
    g.translateBy(x: 0, y: CGFloat(g.height))
    g.scaleBy(x: scale, y: -scale)
    g.interpolationQuality = .high
    return g
  }

  private static func draw(_ image: CGImage, in frame: CGRect, on g: CGContext) {
    g.saveGState()
    g.translateBy(x: frame.minX, y: frame.maxY)
    g.scaleBy(x: 1, y: -1)
    g.draw(image, in: CGRect(origin: .zero, size: frame.size))
    g.restoreGState()
  }

  private init(_ flat: Flat, sheet: CGImage, box: CGRect, text: String?) throws {
    self.flat = flat
    let width = flat.width ?? box.width
    x = flat.center ?? box.midX
    size = CGSize(width: width, height: width * box.height / box.width)
    let g = try Self.context(box.size, scale: min(1, 2 * width / box.width))
    g.translateBy(x: -box.minX, y: -box.minY)
    g.addLines(between: flat.points)
    g.closePath()
    g.clip()
    Self.draw(sheet, in: CGRect(x: 0, y: 0, width: sheet.width, height: sheet.height), on: g)
    if let text { PageInk.draw(text, on: g) }
    guard let rendered = g.makeImage() else { throw BookError.limit }
    image = rendered
  }

  static func pieces(_ scene: Illustration, in book: Novel? = nil, load: (String) throws -> Data)
    throws -> [CardPrint]
  {
    var sheets: [String: CGImage] = [:]
    var keyed: [String: CGImage] = [:]
    var pixels = 16_000_000
    for name in scene.sheets {
      guard let src = CGImageSourceCreateWithData(try load(name) as CFData, nil),
        CGImageSourceGetType(src) as String?
          == (name.hasSuffix(".heic") ? "public.heic" : "public.png"),
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
        let w = props[kCGImagePropertyPixelWidth] as? Int,
        let h = props[kCGImagePropertyPixelHeight] as? Int,
        (1...4096).contains(w), (1...4096).contains(h), w * h <= pixels,
        let image = CGImageSourceCreateImageAtIndex(src, 0, nil)
      else { throw BookError.invalid }
      sheets[name] = image
      pixels -= w * h
    }
    var cuts = 12_000_000
    return try scene.layers.map { flat in
      let name = flat.sheet ?? scene.file
      guard var sheet = sheets[name] else { throw BookError.invalid }
      let path = CGMutablePath()
      path.addLines(between: flat.points)
      let box = path.boundingBox.integral
      guard !box.isEmpty, box.minX >= 0, box.minY >= 0,
        box.maxX <= CGFloat(sheet.width), box.maxY <= CGFloat(sheet.height)
      else { throw BookError.invalid }
      cuts -= Int(box.width * box.height)
      guard cuts >= 0 else { throw BookError.limit }
      if flat.drawing == nil {
        if keyed[name] == nil {
          keyed[name] = sheet.copy(maskingColorComponents: [248, 255, 248, 255, 248, 255])
        }
        sheet = keyed[name] ?? sheet
      }
      let pages = flat.drawing == .book && ["open-book.png", "open-book.heic"].contains(name)
      return try CardPrint(
        flat, sheet: sheet, box: box, text: pages ? book.map(scene.pageText) : nil)
    }
  }

  // Clip all projected shadows to the paper, above the binding and ribbon.
  var pageSurface: CGPath? {
    guard flat.drawing == .book, let sheet = flat.sheet,
      ["open-book.png", "open-book.heic"].contains(sheet)
    else { return nil }
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 220, y: 192))
    path.addLine(to: CGPoint(x: 87, y: 447))
    path.addCurve(
      to: CGPoint(x: 1085, y: 476), control1: CGPoint(x: 560, y: 495),
      control2: CGPoint(x: 810, y: 345))
    path.addCurve(
      to: CGPoint(x: 2083, y: 447), control1: CGPoint(x: 1360, y: 345),
      control2: CGPoint(x: 1610, y: 495))
    path.addLine(to: CGPoint(x: 1950, y: 192))
    path.addLine(to: CGPoint(x: 1085, y: 232))
    path.closeSubpath()
    var transform = CGAffineTransform(translationX: x - size.width / 2, y: flat.axis - size.height)
      .scaledBy(x: size.width / 2172, y: size.height / 477).translatedBy(x: 0, y: -150)
    return path.copy(using: &transform)
  }

  // Project a cutout from its bottom edge. Draw the source offscreen so
  // only the blurred shadow is left, shared by the live hinge and the EPUB.
  func castShadow() -> CGImage? {
    guard flat.drawing != .book else { return nil }
    let depth = min(34, size.height * 0.065)
    let shift = depth * 1.5
    let bounds = CGSize(width: size.width + 2 * (shift + 24), height: 2 * (depth + 24))
    guard let g = try? Self.context(bounds, scale: 1) else { return nil }
    let offset = ceil(bounds.width) + 64
    g.setShadow(
      offset: CGSize(width: offset, height: 0), blur: 12,
      color: CGColor(red: 0.20, green: 0.09, blue: 0.025, alpha: size.width > 1400 ? 0.16 : 0.27))
    g.translateBy(x: bounds.width / 2 - offset, y: bounds.height / 2 - 2)
    g.concatenate(CGAffineTransform(a: 1, b: 0, c: -1.5, d: -1, tx: 0, ty: 0))
    Self.draw(
      image, in: CGRect(x: -size.width / 2, y: -depth, width: size.width, height: depth), on: g)
    return g.makeImage()
  }

  static func preview(
    _ cards: [CardPrint], width: CGFloat, opaque: Bool = false, trim: Bool = false
  ) throws -> CGImage {
    let scale = width / canvas.width
    // Only the animated stage needs headroom for the recoil of the cards.
    let offset = canvas.height / 2 - 282
    let top = (cards.map { $0.flat.axis - $0.size.height }.min() ?? -offset) + offset
    let inset = trim ? max(0, floor(top - 24)) : 0
    let viewport = CGSize(width: canvas.width, height: canvas.height - inset)
    guard viewport.height >= 1 else { throw BookError.invalid }
    let g = try context(viewport, scale: scale)
    if opaque {
      g.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
      g.fill(CGRect(origin: .zero, size: viewport))
    }
    g.translateBy(x: canvas.width / 2 - 1012, y: offset - inset)
    g.setShadow(
      offset: CGSize(width: 5 * scale, height: -8 * scale), blur: 10 * scale,
      color: CGColor(red: 0.20, green: 0.11, blue: 0.06, alpha: 0.42))
    for card in cards {
      let origin = CGPoint(x: card.x - card.size.width / 2, y: card.flat.axis - card.size.height)
      draw(card.image, in: CGRect(origin: origin, size: card.size), on: g)
      if let paper = card.pageSurface {
        g.saveGState()
        g.setShadow(offset: .zero, blur: 0, color: nil)
        g.addPath(paper)
        g.clip()
        for part in cards {
          guard let shadow = part.castShadow() else { continue }
          let size = CGSize(width: shadow.width, height: shadow.height)
          let point = CGPoint(x: part.x - size.width / 2, y: part.flat.axis - size.height / 2)
          draw(shadow, in: CGRect(origin: point, size: size), on: g)
        }
        g.restoreGState()
      }
    }
    guard let image = g.makeImage() else { throw BookError.limit }
    return image
  }
}
