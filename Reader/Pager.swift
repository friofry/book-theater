import SwiftUI
import UIKit

@MainActor
final class Leaf: UIHostingController<AnyView> {
  let place: Place
  let curtain = Curtain()
  private var prints: PrintRow?
  private var production: (Illustration, [CardPrint])?

  var artworkFrame: CGRect? {
    guard let art = curtain.stage ?? (prints as UIView?) else { return nil }
    return art.convert(art.bounds, to: view)
  }

  func viewer() -> IllustrationViewer? {
    if let (scene, cards) = production {
      let stage = Stage(scene: scene, cards: cards)
      stage.setCue(0, reduced: UIAccessibility.isReduceMotionEnabled)
      stage.seek(1)
      return IllustrationViewer(art: stage, size: Stage.canvas)
    }
    if let prints {
      return IllustrationViewer(art: PrintRow(prints.images), size: prints.naturalSize)
    }
    return nil
  }

  init(_ place: Place, model: Reading, layout: Typesetter) {
    self.place = place
    let view: AnyView
    if place == .cover {
      view = AnyView(BindingCover(book: model.book))
    } else if let pictures = model.activePictures[place] {
      let images = pictures.compactMap { $0.image(width: 1800) }
      if images.isEmpty {
        view = AnyView(Text("Рисунок недоступен"))
      } else {
        let row = PrintRow(images)
        prints = row
        view = AnyView(OriginalPrints(row: row)
          .aspectRatio(row.naturalSize.width / row.naturalSize.height, contentMode: .fit)
          .padding())
      }
    } else if place.isPlate, let scene = model.scenes[place],
      let cards = model.cards(for: scene)
    {
      production = (scene, cards)
      view = AnyView(
        Plate(
          chapter: model.book.chapters[place.chapter], scene: scene, cards: cards, curtain: curtain,
          theme: model.theme)
      )
    } else if let page = layout.page(place) {
      view = AnyView(PrintedPage(page: page))
    } else {
      view = AnyView(Text("Не удалось открыть страницу"))
    }
    super.init(rootView: view)
    safeAreaRegions = []
    self.view.backgroundColor = model.theme.background
  }
  @MainActor required dynamic init?(coder: NSCoder) { fatalError("No storyboard") }
}

struct CurlReader: UIViewControllerRepresentable {
  let model: Reading
  let size: CGSize
  let keysEnabled: Bool
  let open: (IllustrationViewer) -> Void
  let tapCenter: () -> Void

  func makeUIViewController(context: Context) -> TurnController {
    TurnController(model: model, size: size)
  }
  func updateUIViewController(_ controller: TurnController, context: Context) {
    controller.keysEnabled = keysEnabled
    controller.visible?.curtain.stage?.acceptsTilt = keysEnabled
    // The opening pinch still belongs to this view until both fingers lift.
    controller.view.isUserInteractionEnabled = keysEnabled || controller.opening != nil
    controller.open = open
    controller.tapCenter = tapCenter
  }
}

private struct OriginalPrints: UIViewRepresentable {
  let row: PrintRow
  func makeUIView(context: Context) -> PrintRow { row }
  func updateUIView(_ view: PrintRow, context: Context) {}
}

// A group of prints at a single EPUB anchor shares one fitted zoom surface.
final class PrintRow: UIView {
  let images: [CGImage]
  let naturalSize: CGSize
  init(_ images: [CGImage]) {
    self.images = images
    let width = images.reduce(CGFloat.zero) { $0 + CGFloat($1.width) / CGFloat($1.height) }
    naturalSize = CGSize(width: width, height: 1)
    super.init(frame: .zero)
    for image in images { addSubview(UIImageView(image: UIImage(cgImage: image))) }
  }
  required init?(coder: NSCoder) { fatalError("No storyboard") }
  override func layoutSubviews() {
    super.layoutSubviews()
    var x: CGFloat = 0
    for (image, printView) in zip(images, subviews) {
      let width = bounds.height * CGFloat(image.width) / CGFloat(image.height)
      printView.frame = CGRect(x: x, y: 0, width: width, height: bounds.height)
      x += width
    }
  }
}

final class TurnController: UIViewController, UIGestureRecognizerDelegate {
  let layout: Typesetter
  let model: Reading
  private(set) var visible: Leaf?
  private var target: Leaf?
  var tapCenter: (() -> Void)?
  var open: ((IllustrationViewer) -> Void)?
  private(set) weak var opening: IllustrationViewer?
  private let shade = UIView()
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
      book: model.book, plates: model.plates, size: size, fontSize: model.fontSize,
      style: model.style)
    super.init(nibName: nil, bundle: nil)
    model.turns = self
    view.backgroundColor = model.theme.background
    view.clipsToBounds = true
    visible = attach(layout.order.resolve(model.anchor))
    let pan = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
    pan.allowedScrollTypesMask = .continuous
    pan.maximumNumberOfTouches = 1
    pan.delegate = self
    let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:)))
    pinch.delegate = self
    view.addGestureRecognizer(pinch)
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
    model.record(leaf.place, page: n, total: starts.count, initial: initial)
  }

  private func begin(_ place: Place) {
    guard let current = visible, target == nil else { return }
    let next = attach(place)
    next.view.accessibilityElementsHidden = true
    target = next
    shade.frame = current.view.bounds
    shade.backgroundColor = .black
    shade.isUserInteractionEnabled = false
    current.view.addSubview(shade)
    render(0)
  }

  private func render(_ value: CGFloat) {
    guard let current = visible, let next = target else { return }
    progress = max(0, min(1, value))
    let state = Fold(from: current.place, to: next.place, progress: progress)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let distance = view.bounds.width * (next.place > current.place ? 1 : -1)
    current.view.transform = CGAffineTransform(translationX: -distance * progress * 0.32, y: 0)
    shade.alpha = 0.23 * progress
    next.view.transform = CGAffineTransform(translationX: distance * (1 - progress), y: 0)
    if current.place.isPlate { current.curtain.seek(reduced ? 1 : state.outgoing) }
    if next.place.isPlate { next.curtain.seek(reduced ? 1 : state.incoming) }
    CATransaction.commit()
  }

  private func settle(_ completed: Bool) {
    guard let next = target, let current = visible else { return }
    initial = progress
    completing = completed
    let time = model.isAnimated(current.place) || model.isAnimated(next.place) ? 0.46 : 0.21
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
    shade.removeFromSuperview()
    let old = completed ? current : next
    old.willMove(toParent: nil)
    old.view.removeFromSuperview()
    old.removeFromParent()
    visible = completed ? next : current
    visible?.view.transform = .identity
    visible?.view.accessibilityElementsHidden = false
    target = nil
    if completed { commit(initial: false) }
    if let queued = pending {
      pending = nil
      go(queued)
    }
  }

  func step(_ forward: Bool) {
    if let target, clock != nil {
      pending = layout.order.next(target.place, forward: forward)
      return
    }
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
    if let pinch = gestureRecognizer as? UIPinchGestureRecognizer {
      return keysEnabled && target == nil && visible?.artworkFrame?.contains(pinch.location(in: view)) == true
    }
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

  @objc private func pinch(_ pinch: UIPinchGestureRecognizer) {
    if pinch.state == .began, let frame = visible?.artworkFrame, let viewer = visible?.viewer() {
      let point = pinch.location(in: view)
      viewer.focus = CGPoint(
        x: (point.x - frame.minX) / frame.width, y: (point.y - frame.minY) / frame.height)
      opening = viewer
      open?(viewer)
    }
    if pinch.state == .began || pinch.state == .changed {
      opening?.magnify(pinch.scale, at: pinch.location(in: nil))
    } else {
      opening = nil
      view.isUserInteractionEnabled = keysEnabled
    }
  }

  @objc private func tap(_ tap: UITapGestureRecognizer) {
    if target == nil, let visible, let frame = visible.artworkFrame,
      frame.contains(tap.location(in: view)), let viewer = visible.viewer()
    {
      open?(viewer)
      return
    }
    let x = tap.location(in: view).x / max(1, view.bounds.width)
    if x < 0.2 || x > 0.8 { step(x > 0.8) } else { tapCenter?() }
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
