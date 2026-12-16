import SwiftUI
import UIKit

struct PopUp: UIViewRepresentable {
  let scene: Illustration
  let cards: [CardPrint]
  @ObservedObject var curtain: Curtain
  @Environment(\.accessibilityReduceMotion) var reduce

  func makeUIView(context: Context) -> Stage {
    Stage(scene: scene, cards: cards)
  }

  func updateUIView(_ stage: Stage, context: Context) {
    curtain.stage = stage
    stage.setCue(curtain.cue, reduced: reduce)
    if let opening = curtain.opening { stage.seek(opening) }
  }

  static func dismantleUIView(_ stage: Stage, coordinator: ()) {
    stage.stop()
  }
}

private final class Panel {
  let print: CardPrint
  let face = CALayer()
  let shadow = CALayer()
  let shade = CALayer()
  let foot = CAShapeLayer()

  init(_ print: CardPrint, on stage: CALayer) {
    self.print = print
    let bounds = CGRect(origin: .zero, size: print.size)
    let isBook = print.flat.drawing == .book
    face.bounds = bounds
    face.anchorPoint = CGPoint(x: 0.5, y: 1)
    face.contents = print.image
    face.shadowColor = UIColor(red: 0.19, green: 0.065, blue: 0.015, alpha: 1).cgColor
    face.shadowOffset = CGSize(width: 6, height: isBook ? 15 : 7)
    face.shadowOpacity = isBook ? 0.38 : 0.5
    face.shadowRadius = isBook ? 15 : 6
    if !isBook {
      shadow.bounds = bounds
      shadow.anchorPoint = face.anchorPoint
      let silhouette = CALayer()
      silhouette.bounds = bounds
      silhouette.position = CGPoint(x: bounds.midX, y: bounds.midY)
      silhouette.contents = print.image
      shadow.mask = silhouette
      shadow.backgroundColor = face.shadowColor
      stage.addSublayer(shadow)
      let mask = CALayer()
      mask.frame = bounds
      mask.contents = print.image
      shade.frame = bounds
      shade.backgroundColor = UIColor(red: 0.2, green: 0.08, blue: 0.03, alpha: 1).cgColor
      shade.mask = mask
      face.addSublayer(shade)
      foot.fillColor = UIColor(red: 0.96, green: 0.81, blue: 0.59, alpha: 1).cgColor
      foot.strokeColor = UIColor(red: 0.60, green: 0.37, blue: 0.20, alpha: 1).cgColor
      foot.lineWidth = 1.4
      stage.addSublayer(foot)
    }
    // Flatten each independent hinge before compositing in stage order.
    // Otherwise Core Animation intersects the cards as they rotate.
    let mount = CALayer()
    stage.addSublayer(mount)
    mount.addSublayer(face)
  }

  func pose(_ time: Double, opening: CGFloat?, yaw: CGFloat, pitch: CGFloat) {
    let flat = print.flat
    let isBook = flat.drawing == .book
    let lift = opening.map { flat.lift(opening: $0) } ?? flat.lift(at: time)
    let rise = lift * (.pi / 2 - 0.025)
    let x = print.x - 1012
    let y = flat.axis - 545
    let z = isBook ? 0 : y * 4.2
    // Rotate around a common point in the gutter. Lift the top of each
    // card away from the page around its own bottom edge.
    let dx = isBook ? 0 : x * (cos(yaw) - 1) + z * sin(yaw)
    let dy = isBook ? 0 : (z * cos(yaw) - x * sin(yaw)) * pitch - x * sin(yaw) * 0.14
    let hinge = CGPoint(x: print.x + dx, y: flat.axis + dy)
    face.position = hinge
    guard !isBook else { return }

    var camera = CATransform3DIdentity
    camera.m34 = -1 / 3400
    camera = CATransform3DRotate(camera, -0.15 - pitch, 1, 0, 0)
    camera = CATransform3DRotate(camera, yaw, 0, 1, 0)
    face.transform = CATransform3DRotate(camera, .pi / 2 - rise, 1, 0, 0)
    shade.opacity = Float(0.44 * max(0, cos(rise)))
    face.shadowOffset = CGSize(width: 3 + 12 * sin(rise), height: 3 + 8 * sin(rise))
    face.shadowRadius = 2 + 7 * sin(rise)

    shadow.position = hinge
    shadow.setAffineTransform(
      CGAffineTransform(
        a: 1, b: -sin(yaw) * 0.14,
        c: -0.055 * sin(rise), d: -0.060 * sin(rise) + 0.14 * cos(rise), tx: 0, ty: 0))
    shadow.opacity = Float(0.19 * sin(rise))
    // Folded card stock at the hinge, visible beside the lower edge.
    let side: CGFloat = x < 0 ? -1 : 1
    let edge = min(print.size.width * 0.19, 53) * side
    let p = UIBezierPath()
    p.move(to: CGPoint(x: hinge.x + edge, y: hinge.y - 42 * sin(rise)))
    p.addLine(to: CGPoint(x: hinge.x + edge - 13, y: hinge.y + 8))
    p.addLine(to: CGPoint(x: hinge.x + edge + 19, y: hinge.y + 10))
    p.close()
    foot.path = p.cgPath
    foot.opacity = flat.drawing == nil ? Float(sin(rise)) : 0
  }
}

final class Stage: UIView {
  static let canvas = CardPrint.canvas
  private let stage = CALayer()
  private var panels: [Panel] = []
  private var clock: CADisplayLink?
  private var cue: Int?
  private var opening: CGFloat?
  private var reduced = false
  private var start = 0.0
  private var elapsed = 0.0
  private var rewind = 0.0
  private var end = Flat.duration
  private var aim = CGPoint.zero
  private var eye = CGPoint.zero

  init(scene: Illustration, cards: [CardPrint]) {
    super.init(frame: .zero)
    isAccessibilityElement = true
    accessibilityLabel = scene.caption
    accessibilityTraits = .image
    layer.addSublayer(stage)
    for card in cards {
      panels.append(Panel(card, on: stage))
      let flat = card.flat
      end = max(end, flat.delay / 1000 + Flat.duration)
    }
    addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
  }
  required init?(coder: NSCoder) { fatalError("No storyboard") }

  override func layoutSubviews() {
    super.layoutSubviews()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let scale = min(bounds.width / Self.canvas.width, bounds.height / Self.canvas.height)
    stage.position = CGPoint(x: bounds.midX - 1012 * scale, y: bounds.midY - 282 * scale)
    stage.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
    CATransaction.commit()
  }

  func seek(_ fraction: CGFloat) {
    let value = reduced ? 1 : fraction
    guard opening != value else { return }
    stop()
    opening = value
    elapsed = end * value
    aim = .zero
    eye = .zero
    drawStage()
  }

  func setCue(_ next: Int, reduced: Bool) {
    guard cue != next || self.reduced != reduced else { return }
    self.reduced = reduced
    let replay = next != 0 && elapsed > 0 && !reduced
    opening = nil
    cue = next
    start = CACurrentMediaTime()
    rewind = replay ? elapsed : 0
    if reduced || next == 0 {
      stop()
      aim = .zero
      eye = .zero
      elapsed = reduced ? end : 0
      drawStage()
    } else {
      if !replay { elapsed = 0 }
      drawStage()
      play()
    }
  }

  @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
    guard !reduced, opening == 1 || (opening == nil && cue != 0), bounds.width > 0,
      bounds.height > 0
    else { return }
    let p = gesture.location(in: self)
    aim =
      gesture.state == .ended || gesture.state == .cancelled
      ? .zero
      : CGPoint(x: (p.x / bounds.width - 0.5) * 0.23, y: (p.y / bounds.height - 0.5) * 0.105)
    play()
  }
  private func play() {
    guard clock == nil else { return }
    let link = CADisplayLink(target: self, selector: #selector(tick))
    link.add(to: .main, forMode: .common)
    clock = link
  }
  func stop() {
    clock?.invalidate()
    clock = nil
  }
  @objc private func tick() {
    let t = CACurrentMediaTime() - start
    let closing = rewind > 0 ? 0.62 : 0
    if opening == nil {
      if t < closing {
        elapsed = rewind * (1 + cos(.pi * t / closing)) / 2
      } else {
        elapsed = min(end, t - closing)
      }
    }
    eye.x += (aim.x - eye.x) * 0.13
    eye.y += (aim.y - eye.y) * 0.13
    drawStage()
    if elapsed >= end && hypot(eye.x - aim.x, eye.y - aim.y) < 0.0002 { stop() }
  }
  private func drawStage() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let sweep = (1 + cos(.pi * elapsed / end)) / 2
    for panel in panels {
      panel.pose(elapsed, opening: opening, yaw: eye.x - 0.105 * sweep, pitch: eye.y + 0.08 * sweep)
    }
    CATransaction.commit()
  }
}
