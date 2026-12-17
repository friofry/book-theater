import CoreText

#if canImport(UIKit)
  import SwiftUI
  import UIKit
  private typealias PageFont = UIFont
#else
  import AppKit
  private typealias PageFont = NSFont
  private let headingColor = NSColor.black
  private let textColor = NSColor.black
#endif

enum PageTheme: String, CaseIterable {
  case original = "Книга"
  case night = "Сумерки"
  case paper = "Бумага"
  case bold = "Жирный"
  case warm = "Тепло"
  case focus = "Фокус"
  #if canImport(UIKit)
    var background: UIColor {
      switch self {
      case .night: return UIColor(white: 0.16, alpha: 1)
      case .warm: return UIColor(red: 0.96, green: 0.90, blue: 0.80, alpha: 1)
      case .paper: return UIColor(white: 0.935, alpha: 1)
      case .focus: return UIColor(red: 1, green: 0.99, blue: 0.95, alpha: 1)
      default: return .white
      }
    }
    var ink: UIColor { self == .night ? UIColor(white: 0.9, alpha: 1) : .ink }
  #endif
}

struct PageStyle: Hashable {
  var theme = PageTheme.original
  var spread = true
  var spacing: CGFloat = 0.2
}

struct TypesetPage {
  let columns: [(CTFrame, CGRect)]
  let text: String
}

final class Typesetter {
  let book: Novel
  let plates: [Int: [Int]]
  let size: CGSize
  let fontSize: CGFloat
  let style: PageStyle
  private var cache: [Int: [Int: TypesetPage]] = [:]
  lazy var order = PageOrder(chapterCount: book.chapters.count) { [unowned self] index in
    self.layout(index)
    let anchors = Set(self.plates[index] ?? [])
    let starts = self.cache[index]!.keys
    return Set(starts).union(anchors).sorted().flatMap { offset -> [Int] in
      (anchors.contains(offset) ? [~offset] : []) + (starts.contains(offset) ? [offset] : [])
    }
  }

  func allPages() -> [Place] {
    var result = [Place.cover]
    for i in book.chapters.indices {
      guard !Task.isCancelled else { return [] }
      autoreleasepool {
        result += order.offsets(i).map { Place(chapter: i, offset: $0) }
      }
    }
    return result
  }

  init(
    book: Novel, plates: Set<Place>, size: CGSize, fontSize: CGFloat, style: PageStyle = PageStyle()
  ) {
    self.style = style
    self.book = book
    self.plates = Dictionary(grouping: plates, by: \.chapter).mapValues {
      $0.map(\.textOffset).sorted()
    }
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
    body.lineSpacing = fontSize * style.spacing
    body.paragraphSpacing = fontSize * 0.12
    body.firstLineHeadIndent = fontSize * 1.45
    body.alignment = .natural
    body.hyphenationFactor = 0.6
    let paragraphFont: PageFont
    switch style.theme {
    case .bold: paragraphFont = .boldSystemFont(ofSize: fontSize)
    case .focus: paragraphFont = .systemFont(ofSize: fontSize)
    default:
      paragraphFont = PageFont(name: "Georgia", size: fontSize) ?? .systemFont(ofSize: fontSize)
    }
    #if canImport(UIKit)
      let textColor = style.theme.ink
      let headingColor = style.theme == .night ? textColor : UIColor.wine
    #endif
    let heading = ChapterHeading(chapter.title)
    let titleStyle = NSMutableParagraphStyle()
    titleStyle.alignment = .center
    titleStyle.paragraphSpacing = 18
    let text = NSMutableAttributedString(
      string: heading.text + "\n",
      attributes: [
        .paragraphStyle: titleStyle,
        .font: PageFont(name: "Georgia", size: fontSize * 1.35) ?? paragraphFont,
        .foregroundColor: headingColor,
      ])
    text.append(
      NSAttributedString(
        string: chapter.text,
        attributes: [
          .paragraphStyle: body, .font: paragraphFont, .foregroundColor: textColor,
        ]))
    let setter = CTFramesetterCreateWithAttributedString(text as CFAttributedString)
    let count = style.spread && size.width >= max(810, fontSize * 40) ? 2 : 1
    let gap: CGFloat = count == 2 ? size.width * 0.065 : 0
    let w = max(100, min(690, (size.width * 0.87 - gap) / CGFloat(count)))
    let h = max(100, size.height - 34)
    let rect = CGRect(x: (size.width - w * CGFloat(count) - gap) / 2, y: 17, width: w, height: h)
    let path = CGPath(rect: CGRect(origin: .zero, size: rect.size), transform: nil)
    var table: [Int: TypesetPage] = [:]
    var offset = 0
    let string = text.string as NSString
    let breaks = (plates[index] ?? []).map(heading.displayOffset)
    while offset < text.length {
      let end = breaks.first { $0 > offset } ?? text.length
      let start = offset
      var columns = [(CTFrame, CGRect)]()
      for n in 0..<count where offset < end {
        let frame = CTFramesetterCreateFrame(
          setter, CFRange(location: offset, length: end - offset), path, nil)
        let visible = CTFrameGetVisibleStringRange(frame)
        guard visible.length > 0 else { break }
        columns.append((frame, rect.offsetBy(dx: CGFloat(n) * (w + gap), dy: 0)))
        offset += visible.length
      }
      guard offset > start else { break }
      let range = NSRange(location: start, length: offset - start)
      table[heading.sourceOffset(start)] = TypesetPage(
        columns: columns, text: string.substring(with: range))
    }
    cache[index] = table
  }
}

#if canImport(UIKit)
  struct PrintedPage: UIViewRepresentable {
    let page: TypesetPage
    func makeUIView(context: Context) -> SheetView { SheetView() }
    func updateUIView(_ uiView: SheetView, context: Context) {
      uiView.page = page
      uiView.backgroundColor = .clear
      uiView.isAccessibilityElement = true
      uiView.accessibilityLabel = page.text
      uiView.setNeedsDisplay()
    }
    final class SheetView: UIView {
      var page: TypesetPage?
      override func draw(_ rect: CGRect) {
        guard let page, let ctx = UIGraphicsGetCurrentContext() else { return }
        for (frame, rect) in page.columns {
          ctx.saveGState()
          ctx.textMatrix = .identity
          ctx.translateBy(x: rect.minX, y: rect.maxY)
          ctx.scaleBy(x: 1, y: -1)
          CTFrameDraw(frame, ctx)
          ctx.restoreGState()
        }
      }
    }
  }
#endif
