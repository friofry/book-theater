import CoreGraphics
import Foundation
import ImageIO

// The same cuts, white-paper key and page painting serve the live theater,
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

  private init(_ flat: Flat, sheet: CGImage, box: CGRect) throws {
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
    if flat.drawing == .book { Painter(g: g).pages() }
    guard let rendered = g.makeImage() else { throw BookError.limit }
    image = rendered
  }

  static func pieces(_ scene: Illustration, load: (String) throws -> Data) throws -> [CardPrint] {
    var sheets: [String: CGImage] = [:]
    var keyed: [String: CGImage] = [:]
    var pixels = 16_000_000
    for name in scene.sheets {
      guard let src = CGImageSourceCreateWithData(try load(name) as CFData, nil),
        CGImageSourceGetType(src) as String? == "public.png",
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
      return try CardPrint(flat, sheet: sheet, box: box)
    }
  }

  static func preview(_ cards: [CardPrint], width: CGFloat, opaque: Bool = false) throws -> CGImage
  {
    let scale = width / canvas.width
    let g = try context(canvas, scale: scale)
    if opaque {
      g.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
      g.fill(CGRect(origin: .zero, size: canvas))
    }
    g.translateBy(x: canvas.width / 2 - 1012, y: canvas.height / 2 - 282)
    g.setShadow(
      offset: CGSize(width: 5 * scale, height: -8 * scale), blur: 10 * scale,
      color: CGColor(red: 0.20, green: 0.11, blue: 0.06, alpha: 0.42))
    for card in cards {
      let origin = CGPoint(x: card.x - card.size.width / 2, y: card.flat.axis - card.size.height)
      draw(card.image, in: CGRect(origin: origin, size: card.size), on: g)
    }
    guard let image = g.makeImage() else { throw BookError.limit }
    return image
  }
}

private struct Painter {
  let g: CGContext
  func color(_ rgb: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
      red: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
      blue: CGFloat(rgb & 255) / 255, alpha: alpha
    )
  }
  func wash(_ path: CGMutablePath, _ colors: [Int]) {
    g.saveGState()
    g.addPath(path)
    g.clip()
    let b = path.boundingBox
    let end = CGPoint(x: b.maxX, y: b.minY)
    let ramp = CGGradient(
      colorsSpace: CGColorSpaceCreateDeviceRGB(),
      colors: colors.map { color($0) } as CFArray, locations: nil)!
    g.drawLinearGradient(ramp, start: b.origin, end: end, options: [])
    g.restoreGState()
  }
  func line(_ path: CGMutablePath, _ rgb: Int, _ width: CGFloat, _ alpha: CGFloat = 1) {
    g.setStrokeColor(color(rgb, alpha))
    g.setLineWidth(width)
    g.addPath(path)
    g.strokePath()
  }
  func pages() {
    // Leave the fore edge, binding and ribbon from the book. Lay two
    // unoccupied leaves over the printed stage, including its old shadows.
    for side in [false, true] {
      g.saveGState()
      if side {
        g.translateBy(x: 2006, y: 0)
        g.scaleBy(x: -1, y: 1)
      }
      func edge(_ t: CGFloat) -> CGMutablePath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 118 - 41 * t, y: 529 + 127 * t))
        path.addCurve(
          to: CGPoint(x: 1004, y: 500 + 129 * t),
          control1: CGPoint(x: 360, y: 581 + 115 * t),
          control2: CGPoint(x: 800, y: 397 + 156 * t))
        return path
      }
      let page = edge(1)
      page.addLine(to: CGPoint(x: 1004, y: 373))
      page.addLine(to: CGPoint(x: 115, y: 369))
      page.closeSubpath()
      wash(page, [0xe4b881, 0xffeac2, 0xf4d7a6, 0xffebc1, 0xf7d6a2, 0xad6838])
      g.setLineDash(phase: 3, lengths: [7, 3, 2, 3, 13, 6, 4, 2])
      for i in 1...16 { line(edge(CGFloat(i) / 18), 0x995724, 1.4, 0.36) }
      g.setLineDash(phase: 0, lengths: [])
      line(edge(1), 0xfff0cb, 4)
      line(edge(0.96), 0xb9824b, 1)
      g.restoreGState()
    }
  }
}
