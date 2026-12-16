import CoreText
import SwiftUI
import UIKit

struct TypesetPage {
  let frame: CTFrame
  let rect: CGRect
  let text: String
}

final class Typesetter {
  let book: Novel
  let plates: Set<Int>
  let size: CGSize
  let fontSize: CGFloat
  private var cache: [Int: [Int: TypesetPage]] = [:]
  lazy var order = PageOrder(chapterCount: book.chapters.count) { [unowned self] index in
    self.layout(index)
    return (self.plates.contains(index) ? [-1] : []) + self.cache[index]!.keys.sorted()
  }

  init(book: Novel, plates: Set<Int>, size: CGSize, fontSize: CGFloat) {
    self.book = book
    self.plates = plates
    self.size = size
    self.fontSize = fontSize
  }
  func page(_ place: Place) -> TypesetPage? {
    guard place.chapter >= 0 && !place.isPlate else { return nil }
    layout(place.chapter)
    return cache[place.chapter]?[place.offset]
  }
  func layout(_ index: Int) {
    if cache[index] != nil { return }
    cache = cache.filter { abs($0.key - index) <= 2 }
    let chapter = book.chapters[index]
    let body = NSMutableParagraphStyle()
    body.lineSpacing = fontSize * 0.27
    body.paragraphSpacing = fontSize * 0.5
    body.hyphenationFactor = 0.6
    let paragraphFont = UIFont(name: "Georgia", size: fontSize) ?? .systemFont(ofSize: fontSize)
    let titleStyle = NSMutableParagraphStyle()
    titleStyle.alignment = .center
    titleStyle.paragraphSpacing = 18
    let text = NSMutableAttributedString(
      string: chapter.title + "\n",
      attributes: [
        .paragraphStyle: titleStyle,
        .font: UIFont(name: "Georgia", size: fontSize * 1.35) ?? paragraphFont,
        .foregroundColor: UIColor.wine,
      ])
    text.append(
      NSAttributedString(
        string: chapter.text,
        attributes: [
          .paragraphStyle: body, .font: paragraphFont, .foregroundColor: UIColor.ink,
        ]))
    let setter = CTFramesetterCreateWithAttributedString(text as CFAttributedString)
    let w = max(100, min(690, size.width * 0.87))
    let h = max(100, size.height - 34)
    let rect = CGRect(x: (size.width - w) / 2, y: 17, width: w, height: h)
    let path = CGPath(rect: CGRect(origin: .zero, size: rect.size), transform: nil)
    var table: [Int: TypesetPage] = [:]
    var offset = 0
    let string = text.string as NSString
    while offset < text.length {
      let frame = CTFramesetterCreateFrame(setter, CFRange(location: offset, length: 0), path, nil)
      let visible = CTFrameGetVisibleStringRange(frame)
      guard visible.length > 0 else { break }
      let range = NSRange(location: offset, length: visible.length)
      table[offset] = TypesetPage(frame: frame, rect: rect, text: string.substring(with: range))
      offset += visible.length
    }
    cache[index] = table
  }
}

struct PrintedPage: UIViewRepresentable {
  let page: TypesetPage
  func makeUIView(context: Context) -> SheetView { SheetView() }
  func updateUIView(_ uiView: SheetView, context: Context) {
    uiView.page = page
    uiView.backgroundColor = .paper
    uiView.isAccessibilityElement = true
    uiView.accessibilityLabel = page.text
    uiView.setNeedsDisplay()
  }
  final class SheetView: UIView {
    var page: TypesetPage?
    override func draw(_ rect: CGRect) {
      guard let page, let ctx = UIGraphicsGetCurrentContext() else { return }
      ctx.saveGState()
      ctx.textMatrix = .identity
      ctx.translateBy(x: page.rect.minX, y: page.rect.maxY)
      ctx.scaleBy(x: 1, y: -1)
      CTFrameDraw(page.frame, ctx)
      ctx.restoreGState()
    }
  }
}
