import SwiftUI
import UIKit

extension UIColor {
  static let paper = UIColor.white
  static let ink = UIColor(white: 0.08, alpha: 1)
  static let wine = UIColor(red: 0.48, green: 0.155, blue: 0.135, alpha: 1)
}
extension Color {
  static let paper = Color(uiColor: .paper)
  static let ink = Color(uiColor: .ink)
  static let wine = Color(uiColor: .wine)
  static let brass = Color(red: 0.71, green: 0.53, blue: 0.3)
  static let gilt = Color(red: 0.95, green: 0.83, blue: 0.60)
}

struct Ornament: View {
  var body: some View {
    HStack(spacing: 10) {
      Rectangle().frame(width: 44, height: 0.6)
      Text("✧  ◆  ✧").font(.system(size: 11))
      Rectangle().frame(width: 44, height: 0.6)
    }.accessibilityHidden(true)
  }
}

struct BindingCover: View {
  let book: Novel
  var body: some View {
    GeometryReader { proxy in
      let height = proxy.size.height
      let scale = min(proxy.size.width / 390, height / 610)
      ZStack {
        LinearGradient(
          colors: [
            Color(red: 0.29, green: 0.064, blue: 0.065), .wine,
            Color(red: 0.32, green: 0.082, blue: 0.076),
          ], startPoint: .topLeading, endPoint: .bottomTrailing)
        HStack(spacing: 3) {
          Color.black.opacity(0.18).frame(width: 8)
          Color.gilt.opacity(0.22).frame(width: 1)
          Spacer()
        }
        Rectangle().stroke(
          .linearGradient(
            colors: [.gilt, .brass, .gilt], startPoint: .topLeading, endPoint: .bottomTrailing),
          lineWidth: 1.5
        ).padding(20)
        Rectangle().stroke(Color.gilt.opacity(0.75), lineWidth: 0.5).padding(25)
        ForEach([false, true], id: \.self) { flip in
          HStack {
            Image(systemName: "leaf.fill").rotationEffect(.degrees(90))
            Spacer()
            Image(systemName: "leaf.fill")
          }.padding(30).frame(maxHeight: .infinity, alignment: .top)
            .rotationEffect(.degrees(flip ? 180 : 0))
        }
        VStack(spacing: 18 * scale) {
          Spacer()
          Text(book.author.uppercased()).tracking(3 * scale).font(
            .system(size: max(11, 15 * scale), design: .serif))
          Spacer()
          Ornament()
          Text(book.title == "Анна Каренина" ? "Анна\nКаренина" : book.title)
            .font(.custom("Georgia", size: max(24, 55 * scale)))
            .foregroundStyle(Color.paper)
            .multilineTextAlignment(.center).minimumScaleFactor(0.4)
          Ornament()
          Spacer()
          Image(systemName: "book.pages").font(.system(size: 32 * scale, weight: .thin))
          Text("БУМАЖНЫЙ ТЕАТР").font(.system(size: 10 * scale)).tracking(2 * scale)
          Spacer()
        }.padding(.horizontal, 38).padding(.vertical, 32)
      }.foregroundStyle(Color.gilt)
    }
  }
}

final class Curtain: ObservableObject {
  @Published private(set) var cue = 0
  weak var stage: Stage?
  private(set) var opening: CGFloat?
  @MainActor func raise() {
    opening = nil
    cue += 1
  }
  @MainActor func seek(_ fraction: CGFloat) {
    opening = fraction
    stage?.seek(fraction)
  }
}

struct Plate: View {
  let chapter: Chapter
  let scene: Illustration
  let cards: [CardPrint]
  @ObservedObject var curtain: Curtain
  var theme: PageTheme = .original
  var body: some View {
    GeometryReader { proxy in
      let compact = proxy.size.height < 380
      VStack(spacing: 0) {
        Spacer(minLength: 0)
        if !compact && (scene.anchor ?? 0) == 0 {
          Text(chapter.displayPart.uppercased()).tracking(2.4).font(.system(size: 12))
            .foregroundStyle(
              Color.wine)
          Text(chapter.displayTitle).font(.custom("Georgia", size: 34)).padding(.top, 10)
          Ornament().foregroundStyle(Color.brass).padding(.top, 12)
          Spacer(minLength: 15)
        }
        PopUp(scene: scene, cards: cards, curtain: curtain)
          .aspectRatio(Stage.canvas.width / Stage.canvas.height, contentMode: .fit)
          .padding(.horizontal, 8)
          .frame(maxHeight: compact ? proxy.size.height : proxy.size.height * 0.57)
        if !compact {
          Spacer(minLength: 15)
          Text(scene.excerpt ?? chapter.text.components(separatedBy: "\n").first ?? "")
            .font(.custom("Georgia-Italic", size: proxy.size.width > 550 ? 23 : 18))
            .multilineTextAlignment(.center).lineSpacing(6)
            .lineLimit(4).minimumScaleFactor(0.75)
            .frame(maxWidth: 510).padding(.horizontal, 29)
        }
        Spacer(minLength: 0)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }.foregroundStyle(Color(uiColor: theme.ink)).background(Color(uiColor: theme.background))
  }
}
