import SwiftUI
import UIKit

@MainActor
final class Leaf: UIHostingController<AnyView> {
  let place: Place
  let curtain = Curtain()

  init(_ place: Place, model: Reading, layout: Typesetter) {
    self.place = place
    let view: AnyView
    if place == .cover {
      view = AnyView(BindingCover(book: model.book))
    } else if place.isPlate, let scene = model.scenes[place.chapter],
      let cards = model.cards(for: scene)
    {
      view = AnyView(
        Plate(
          chapter: model.book.chapters[place.chapter], scene: scene, cards: cards, curtain: curtain)
      )
    } else if let page = layout.page(place) {
      view = AnyView(PrintedPage(page: page))
    } else {
      view = AnyView(Text("Не удалось открыть страницу"))
    }
    super.init(rootView: view)
    safeAreaRegions = []
    self.view.backgroundColor = .paper
  }
  @MainActor required dynamic init?(coder: NSCoder) { fatalError("No storyboard") }
}

struct CurlReader: UIViewControllerRepresentable {
  let model: Reading
  let size: CGSize
  let keysEnabled: Bool

  func makeUIViewController(context: Context) -> TurnController {
    TurnController(model: model, size: size)
  }
  func updateUIViewController(_ controller: TurnController, context: Context) {
    controller.keysEnabled = keysEnabled
  }
}

// A moving sheet masks the live leaf below it. A system page curl takes
// snapshots, which would freeze the hinges until the gesture finishes.
private final class SheetFold {
  let mask = CAShapeLayer()
  let roll = CAGradientLayer()
  let shadow = CALayer()
  let back = CAShapeLayer()

  init(top: UIView, parent: UIView) {
    top.layer.mask = mask
    roll.colors = [
      UIColor.brown.withAlphaComponent(0.36).cgColor, UIColor.paper.cgColor,
      UIColor.white.cgColor, UIColor(red: 0.88, green: 0.79, blue: 0.66, alpha: 1).cgColor,
    ]
    roll.locations = [0, 0.14, 0.68, 1]
    roll.mask = back
    shadow.shadowColor = UIColor(red: 0.19, green: 0.10, blue: 0.05, alpha: 1).cgColor
    shadow.shadowOpacity = 0.34
    parent.layer.insertSublayer(shadow, below: top.layer)
    parent.layer.addSublayer(roll)
  }

  func render(_ fold: Fold, in size: CGSize) {
    let w = size.width
    let h = size.height
    let t = fold.exposure
    let bend = sin(.pi * t)
    let x = w * (1 - t)
    let width = min(w * 0.19, h * 0.27) * bend
    let sign: CGFloat = fold.mirrored ? -1 : 1
    let left = fold.mirrored ? w : 0
    let edge = left + sign * x
    let front = UIBezierPath()
    front.move(to: CGPoint(x: left, y: 0))
    front.addLine(to: CGPoint(x: edge, y: 0))
    front.addQuadCurve(
      to: CGPoint(x: edge - sign * width * 0.28, y: h),
      controlPoint: CGPoint(x: edge - sign * width * 0.04, y: h * 0.45))
    front.addLine(to: CGPoint(x: left, y: h))
    front.close()
    mask.path = front.cgPath
    // The underside tapers at the top of the page.
    roll.startPoint = CGPoint(x: fold.mirrored ? 1 : 0, y: 0.5)
    roll.endPoint = CGPoint(x: fold.mirrored ? 0 : 1, y: 0.5)
    roll.frame = CGRect(x: min(edge, edge - sign * width), y: 0, width: width, height: h)
    shadow.shadowPath = front.cgPath
    shadow.shadowRadius = width * 0.13
    shadow.shadowOffset = CGSize(width: sign * width * 0.085, height: 0)
    let path = UIBezierPath()
    path.move(to: CGPoint(x: 0.76 * width, y: 0))
    path.addLine(to: CGPoint(x: width, y: 0))
    path.addQuadCurve(
      to: CGPoint(x: width * 0.72, y: h),
      controlPoint: CGPoint(x: width * 0.96, y: h * 0.45))
    path.addLine(to: CGPoint(x: 0, y: h))
    path.close()
    if fold.mirrored { path.apply(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: width, ty: 0)) }
    back.path = path.cgPath
  }

  func clear() {
    roll.removeFromSuperlayer()
    shadow.removeFromSuperlayer()
  }
}

final class TurnController: UIViewController, UIGestureRecognizerDelegate {
  let layout: Typesetter
  let model: Reading
  private(set) var visible: Leaf?
  private var target: Leaf?
  private var fold: SheetFold?
  private var arrival = Arrival()
  private var progress: CGFloat = 0
  private var clock: CADisplayLink?
  private var start = 0.0
  private var duration = 0.0
  private var initial: CGFloat = 0
  private var completing = true
  private var pending: Place?
  private let reduced = UIAccessibility.isReduceMotionEnabled

  init(model: Reading, size: CGSize) {
    self.model = model
    layout = Typesetter(
      book: model.book, plates: Set(model.scenes.keys), size: size, fontSize: model.fontSize)
    super.init(nibName: nil, bundle: nil)
    model.turns = self
    view.backgroundColor = .paper
    view.clipsToBounds = true
    visible = attach(layout.order.resolve(model.place))
    let pan = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
    pan.allowedScrollTypesMask = .continuous
    pan.delegate = self
    view.addGestureRecognizer(pan)
    view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap(_:))))
  }

  required init?(coder: NSCoder) { fatalError("No storyboard") }

  private func attach(_ place: Place) -> Leaf {
    let leaf = Leaf(place, model: model, layout: layout)
    addChild(leaf)
    leaf.view.frame = view.bounds
    leaf.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.addSubview(leaf.view)
    leaf.didMove(toParent: self)
    leaf.view.layoutIfNeeded()
    return leaf
  }

  var keysEnabled = true {
    didSet {
      guard oldValue != keysEnabled else { return }
      if keysEnabled && view.window != nil { becomeFirstResponder() }
      if !keysEnabled { resignFirstResponder() }
    }
  }
  override var canBecomeFirstResponder: Bool { keysEnabled }
  override var keyCommands: [UIKeyCommand]? {
    guard keysEnabled else { return [] }
    return [UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow].map { input in
      let command = UIKeyCommand(input: input, modifierFlags: [], action: #selector(turnKey(_:)))
      command.wantsPriorityOverSystemBehavior = true
      command.discoverabilityTitle =
        input == UIKeyCommand.inputRightArrow ? "Следующая страница" : "Предыдущая страница"
      return command
    }
  }

  @objc private func turnKey(_ command: UIKeyCommand) {
    guard keysEnabled else { return }
    step(command.input == UIKeyCommand.inputRightArrow)
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    becomeFirstResponder()
    if arrival.current == nil { commit(initial: true) }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    pending = nil
    if target != nil { finish(false) }
  }

  private func commit(initial: Bool) {
    guard model.turns === self, let leaf = visible else { return }
    if arrival.commit(leaf.place, completed: true) && initial { leaf.curtain.raise() }
    let starts = leaf.place == .cover ? [0] : layout.order.offsets(leaf.place.chapter)
    let n = (starts.firstIndex(of: leaf.place.offset) ?? 0) + 1
    model.record(leaf.place, page: n, total: starts.count)
  }

  private func begin(_ place: Place) {
    guard let current = visible, target == nil else { return }
    let next = attach(place)
    next.view.accessibilityElementsHidden = true
    target = next
    let state = Fold(from: current.place, to: place, progress: 0)
    let top = state.destinationOnTop ? next : current
    view.bringSubviewToFront(top.view)
    if !reduced { fold = SheetFold(top: top.view, parent: view) }
    render(0)
  }

  private func render(_ value: CGFloat) {
    guard let current = visible, let next = target else { return }
    progress = max(0, min(1, value))
    let state = Fold(from: current.place, to: next.place, progress: progress)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if reduced {
      let distance = view.bounds.width * (next.place > current.place ? 1 : -1)
      current.view.transform = CGAffineTransform(translationX: -distance * progress, y: 0)
      next.view.transform = CGAffineTransform(translationX: distance * (1 - progress), y: 0)
    } else {
      fold?.render(state, in: view.bounds.size)
    }
    if current.place.isPlate { current.curtain.seek(reduced ? 1 : state.outgoing) }
    if next.place.isPlate { next.curtain.seek(reduced ? 1 : state.incoming) }
    CATransaction.commit()
  }

  private func settle(_ completed: Bool) {
    guard let next = target, let current = visible else { return }
    initial = progress
    completing = completed
    let time = current.place.isPlate || next.place.isPlate ? 1.35 : 0.42
    duration = time * (completed ? 1 - initial : initial)
    if reduced || duration < 0.015 {
      finish(completed)
      return
    }
    start = CACurrentMediaTime()
    clock = CADisplayLink(target: self, selector: #selector(tick))
    clock?.add(to: .main, forMode: .common)
  }

  @objc private func tick() {
    let t = min(1, (CACurrentMediaTime() - start) / duration)
    let eased = 0.5 * t + 0.5 * t * t * (3 - 2 * t)
    render(initial + ((completing ? 1 : 0) - initial) * eased)
    if t >= 1 { finish(completing) }
  }

  private func finish(_ completed: Bool) {
    clock?.invalidate()
    clock = nil
    guard let next = target, let current = visible else { return }
    render(completed ? 1 : 0)
    fold?.clear()
    fold = nil
    let old = completed ? current : next
    old.willMove(toParent: nil)
    old.view.removeFromSuperview()
    old.removeFromParent()
    visible = completed ? next : current
    visible?.view.layer.mask = nil
    visible?.view.accessibilityElementsHidden = false
    target = nil
    if completed { commit(initial: false) }
    if let queued = pending {
      pending = nil
      go(queued)
    }
  }

  func step(_ forward: Bool) {
    guard target == nil, let current = visible,
      let next = layout.order.next(current.place, forward: forward)
    else { return }
    go(next)
  }

  func go(_ proposed: Place) {
    if target != nil {
      pending = proposed
      return
    }
    guard let current = visible else { return }
    let place = layout.order.resolve(proposed)
    guard place != current.place else {
      replay()
      return
    }
    begin(place)
    settle(true)
  }

  func replay() {
    if target == nil, visible?.place.isPlate == true { visible?.curtain.raise() }
  }

  func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
    // Mouse events in Catalyst can report a displacement with zero velocity.
    let delta = pan.translation(in: view)
    let v = delta == .zero ? pan.velocity(in: view) : delta
    return target == nil && abs(v.x) >= abs(v.y)
  }

  @objc private func drag(_ pan: UIPanGestureRecognizer) {
    guard let current = visible, clock == nil else { return }
    let delta = pan.translation(in: view)
    if target == nil && (pan.state == .began || pan.state == .changed) {
      guard abs(delta.x) > abs(delta.y) else { return }
      let forward = delta.x < 0
      guard let place = layout.order.next(current.place, forward: forward) else { return }
      begin(place)
    }
    guard let next = target else { return }
    let sign: CGFloat = next.place > current.place ? -1 : 1
    let w = max(1, view.bounds.width)
    render(sign * delta.x / (0.85 * w))
    switch pan.state {
    case .ended: settle(progress + sign * pan.velocity(in: view).x * 0.15 / w > 0.43)
    case .failed, .cancelled: settle(false)
    default: break
    }
  }

  @objc private func tap(_ tap: UITapGestureRecognizer) {
    let x = tap.location(in: view).x / max(1, view.bounds.width)
    if x < 0.2 || x > 0.8 { step(x > 0.8) }
  }

  override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
    switch direction {
    case .left, .next: step(true)
    case .right, .previous: step(false)
    default: return false
    }
    return true
  }
}
