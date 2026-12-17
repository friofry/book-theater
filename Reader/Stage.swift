import SwiftUI
import UIKit
#if !targetEnvironment(macCatalyst)
  import CoreMotion
#endif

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
  let shade = CALayer()
  let shadow = CALayer()

  init(_ print: CardPrint, on stage: CALayer, shadows: CALayer?) {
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
      if let shadows, let projection = print.castShadow() {
        shadow.bounds = CGRect(x: 0, y: 0, width: projection.width, height: projection.height)
        shadow.contents = projection
        shadows.addSublayer(shadow)
      }
      let mask = CALayer()
      mask.frame = bounds
      mask.contents = print.image
      shade.frame = bounds
      shade.backgroundColor = UIColor(red: 0.2, green: 0.08, blue: 0.03, alpha: 1).cgColor
      shade.mask = mask
      face.addSublayer(shade)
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
    // Limit parallax at the hinge so the feet stay inside the printed page.
    let hinge = CGPoint(x: print.x + dx * 0.3, y: flat.axis + dy * 0.3)
    face.position = hinge
    guard !isBook else { return }

    var camera = CATransform3DIdentity
    camera.m34 = -1 / 3400
    camera = CATransform3DRotate(camera, -0.15 - pitch, 1, 0, 0)
    camera = CATransform3DRotate(camera, yaw, 0, 1, 0)
    face.transform = CATransform3DRotate(camera, .pi / 2 - rise, 1, 0, 0)
    shade.opacity = Float(0.44 * max(0, cos(rise)))
    shadow.position = hinge
    shadow.opacity = Float(sin(rise))
    shadow.setAffineTransform(
      CGAffineTransform(
        a: 1, b: -sin(yaw) * 0.04, c: 0, d: 0.25 + 0.75 * sin(rise), tx: 0, ty: 0))
    face.shadowOffset = CGSize(width: 2 + 2 * sin(rise), height: 2 + 2 * sin(rise))
    face.shadowRadius = 2 + 4 * sin(rise)
    face.shadowOpacity = Float(0.18 + 0.14 * sin(rise))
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
    var shadows: CALayer?
    for card in cards {
      panels.append(Panel(card, on: stage, shadows: shadows))
      if let paper = card.pageSurface {
        let plane = CALayer()
        plane.frame = CGRect(origin: .zero, size: Self.canvas)
        let mask = CAShapeLayer()
        mask.frame = plane.bounds
        mask.path = paper
        plane.mask = mask
        stage.addSublayer(plane)
        shadows = plane
      }
      let flat = card.flat
      end = max(end, flat.delay / 1000 + Flat.duration)
    }
    addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
  }
  required init?(coder: NSCoder) { fatalError("No storyboard") }

  var acceptsTilt = true {
    didSet { if oldValue != acceptsTilt { updateTilt() } }
  }

  #if !targetEnvironment(macCatalyst)
    private static let motion = CMMotionManager()
    private static let observers = NSHashTable<Stage>.weakObjects()
    private var reference: CMAttitude?
    private var orientation = UIInterfaceOrientation.unknown

    override func didMoveToWindow() {
      super.didMoveToWindow()
      let center = NotificationCenter.default
      center.removeObserver(self, name: UIScene.didActivateNotification, object: nil)
      center.removeObserver(self, name: UIScene.willDeactivateNotification, object: nil)
      center.removeObserver(self, name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
      if let scene = window?.windowScene {
        let refresh = #selector(tiltStateChanged(_:))
        center.addObserver(self, selector: refresh, name: UIScene.didActivateNotification, object: scene)
        center.addObserver(self, selector: refresh, name: UIScene.willDeactivateNotification, object: scene)
        center.addObserver(self, selector: refresh,
          name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
      }
      updateTilt()
    }

    @objc private func tiltStateChanged(_ notification: Notification) {
      if notification.name == UIScene.willDeactivateNotification { pauseTilt() }
      else { updateTilt() }
    }

    private func pauseTilt() {
      guard Self.observers.contains(self) else { return }
      Self.observers.remove(self)
      if Self.observers.allObjects.isEmpty { Self.motion.stopDeviceMotionUpdates() }
      reference = nil
      aim = .zero
      eye = .zero
      drawStage()
    }

    private func tilt(_ attitude: CMAttitude) {
      guard let scene = window?.windowScene else { return }
      let direction = scene.interfaceOrientation
      guard let reference, direction == orientation else {
        orientation = direction
        reference = attitude.copy() as? CMAttitude
        aim = .zero
        if eye != .zero { play() }
        return
      }
      guard let relative = attitude.copy() as? CMAttitude else { return }
      relative.multiply(byInverseOf: reference)
      let matrix = relative.rotationMatrix
      let turns: Int
      switch direction {
      case .landscapeRight: turns = 1
      case .portraitUpsideDown: turns = 2
      case .landscapeLeft: turns = 3
      default: turns = 0
      }
      let next = SceneTilt.aim(x: matrix.m13, y: matrix.m23, quarterTurns: turns)
      guard hypot(next.x - aim.x, next.y - aim.y) > 0.0007 else { return }
      aim = next
      play()
    }
  #endif

  private func updateTilt() {
    #if !targetEnvironment(macCatalyst)
      guard acceptsTilt, window?.windowScene?.activationState == .foregroundActive,
        !reduced, !UIAccessibility.isReduceMotionEnabled,
        opening == 1 || (opening == nil && (cue ?? 0) > 0),
        Self.motion.isDeviceMotionAvailable
      else { pauseTilt(); return }
      Self.observers.add(self)
      guard !Self.motion.isDeviceMotionActive else { return }
      Self.motion.deviceMotionUpdateInterval = 1.0 / 30
      Self.motion.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: .main) { sample, _ in
        guard let sample else { return }
        for stage in Stage.observers.allObjects { stage.tilt(sample.attitude) }
      }
    #endif
  }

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
    updateTilt()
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
    updateTilt()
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
