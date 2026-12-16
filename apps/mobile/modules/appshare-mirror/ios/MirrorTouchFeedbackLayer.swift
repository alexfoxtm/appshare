import UIKit

/// Paints `MirrorTouchFeedback` marks over the Mirror picture with Core
/// Animation. It is a bare `CALayer`: it takes no touches (layers never do)
/// and is not in the accessibility tree, so VoiceOver never reads it.
///
/// The view sizes it to the drawn picture rectangle and hands it picture
/// fractions, so zoom, pan, letterboxing and rotation place every mark right
/// by construction. No display link runs: each mark is one short animation
/// whose completion removes its layer, so nothing redraws once the marks end.
/// Reduce Motion swaps motion for a brief static mark (see the model).
final class MirrorTouchFeedbackLayer: CALayer {
  private let feedback = MirrorTouchFeedback()
  private var holdRing: CAShapeLayer?
  private var holdDragged = false

  override init() {
    super.init()
    masksToBounds = false
  }

  override init(layer: Any) {
    super.init(layer: layer)
  }

  required init?(coder: NSCoder) {
    fatalError("MirrorTouchFeedbackLayer is created in code")
  }

  // Porthole's one accent (#78A8FF), the reference for this feedback; the
  // app's theme accent lives in JS and never reaches this native layer.
  private static let accent = UIColor(
    red: 0x78 / 255, green: 0xA8 / 255, blue: 1, alpha: 1)

  private var now: Int64 { Int64(CACurrentMediaTime() * 1000) }

  private var animationsEnabled: Bool { !UIAccessibility.isReduceMotionEnabled }

  private func refreshMotion() {
    feedback.animationsEnabled = animationsEnabled
  }

  private func position(_ at: MirrorGeometry.Point) -> CGPoint {
    CGPoint(x: bounds.width * CGFloat(at.x), y: bounds.height * CGFloat(at.y))
  }

  // MARK: - The marks a sent input leaves

  /// A click was sent: one ripple at the picture fraction.
  func tap(at point: MirrorGeometry.Point) {
    refreshMotion()
    let time = now
    feedback.tick(now: time)
    let first = feedback.ripples.count
    feedback.tap(at: point, now: time)
    drawRipples(from: first)
  }

  /// A secondary click was sent: a distinct ripple, doubled when animated.
  func secondaryTap(at point: MirrorGeometry.Point) {
    refreshMotion()
    let time = now
    feedback.tick(now: time)
    let first = feedback.ripples.count
    feedback.secondaryTap(at: point, now: time)
    drawRipples(from: first)
  }

  /// The press became a real down: a ring grows under the finger.
  func beginHold(at point: MirrorGeometry.Point) {
    refreshMotion()
    let time = now
    feedback.tick(now: time)
    feedback.beginHold(at: point, now: time)
    showHoldRing(at: point)
  }

  /// The press turned into a drag: the ring tightens into a dot.
  func beginDrag() {
    refreshMotion()
    feedback.beginDrag(now: now)
    guard let ring = holdRing, !holdDragged else { return }
    holdDragged = true
    let tightened = circle(radius: 16.5)
    let fill = UIColor.white.withAlphaComponent(0.45).cgColor
    let stroke = UIColor.white.withAlphaComponent(0.95).cgColor
    guard feedback.animationsEnabled else {
      withoutActions {
        ring.path = tightened
        ring.fillColor = fill
        ring.strokeColor = stroke
      }
      return
    }
    let path = CABasicAnimation(keyPath: "path")
    path.fromValue = ring.presentation()?.path ?? ring.path
    path.toValue = tightened
    path.duration = 0.18
    path.timingFunction = CAMediaTimingFunction(name: .easeOut)
    let fillColor = CABasicAnimation(keyPath: "fillColor")
    fillColor.fromValue = ring.presentation()?.fillColor ?? ring.fillColor
    fillColor.toValue = fill
    fillColor.duration = 0.18
    let strokeColor = CABasicAnimation(keyPath: "strokeColor")
    strokeColor.fromValue = ring.presentation()?.strokeColor ?? ring.strokeColor
    strokeColor.toValue = stroke
    strokeColor.duration = 0.18
    ring.path = tightened
    ring.fillColor = fill
    ring.strokeColor = stroke
    ring.add(path, forKey: "tighten")
    ring.add(fillColor, forKey: "tightenFill")
    ring.add(strokeColor, forKey: "tightenStroke")
  }

  /// The ring follows the finger, in picture fractions like the aim dot.
  func moveHold(at point: MirrorGeometry.Point) {
    feedback.moveHold(at: point)
    guard let ring = holdRing else { return }
    withoutActions { ring.position = position(point) }
  }

  /// The press was released: the ring fades, or goes at once with no
  /// animations.
  func endHold() {
    refreshMotion()
    feedback.endHold(now: now)
    guard let ring = holdRing else { return }
    holdRing = nil
    holdDragged = false
    guard feedback.holdFade > 0 else {
      ring.removeFromSuperlayer()
      return
    }
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = ring.presentation()?.opacity ?? ring.opacity
    fade.toValue = 0
    fade.duration = TimeInterval(feedback.holdFade) / 1000
    ring.opacity = 0
    withCompletion(on: ring) { ring.add(fade, forKey: "fade") }
  }

  /// Stop, detach, lost control, mode or source change: every mark goes now.
  func clear() {
    feedback.clear()
    holdRing = nil
    holdDragged = false
    for mark in sublayers ?? [] {
      mark.removeAllAnimations()
      mark.removeFromSuperlayer()
    }
  }

  // MARK: - Drawing

  private func drawRipples(from index: Int) {
    guard index < feedback.ripples.count else { return }
    let fresh = feedback.ripples[index...]
    let base = fresh.first?.start ?? 0
    for ripple in fresh {
      addRipple(
        at: ripple.at, kind: ripple.kind,
        delay: TimeInterval(ripple.start - base) / 1000)
    }
  }

  private func addRipple(
    at point: MirrorGeometry.Point, kind: MirrorTouchFeedback.ClickKind, delay: TimeInterval
  ) {
    let animated = feedback.animationsEnabled
    let length = TimeInterval(feedback.rippleLength) / 1000
    let radius: CGFloat = kind == .primary ? 26 : 24
    let color = kind == .primary ? UIColor.white : Self.accent

    let mark = CAShapeLayer()
    mark.path = circle(radius: radius)
    mark.fillColor = color.withAlphaComponent(0.22).cgColor
    mark.strokeColor = color.withAlphaComponent(0.95).cgColor
    mark.lineWidth = 2
    mark.position = position(point)
    mark.opacity = 0
    addSublayer(mark)

    let scale = CABasicAnimation(keyPath: "transform.scale")
    scale.fromValue = animated ? 0.35 : 1
    scale.toValue = animated ? 1.25 : 1
    scale.beginTime = delay
    scale.duration = length
    scale.timingFunction = CAMediaTimingFunction(name: animated ? .easeOut : .linear)

    let fade = CAKeyframeAnimation(keyPath: "opacity")
    fade.values = animated ? [0.95, 0.7, 0] : [0.8, 0.8, 0]
    fade.keyTimes = animated ? [0, 0.4, 1] : [0, 0.7, 1]
    fade.beginTime = delay
    fade.duration = length

    let group = CAAnimationGroup()
    group.animations = [scale, fade]
    group.duration = delay + length

    withCompletion(on: mark) { mark.add(group, forKey: "ripple") }
  }

  private func showHoldRing(at point: MirrorGeometry.Point) {
    holdRing?.removeFromSuperlayer()
    holdDragged = false
    let ring = CAShapeLayer()
    ring.path = circle(radius: 30)
    ring.fillColor = Self.accent.withAlphaComponent(0.18).cgColor
    ring.strokeColor = Self.accent.withAlphaComponent(0.95).cgColor
    ring.lineWidth = 2
    ring.position = position(point)
    addSublayer(ring)
    holdRing = ring
    guard feedback.animationsEnabled else { return }
    let grow = CABasicAnimation(keyPath: "path")
    grow.fromValue = circle(radius: 12)
    grow.toValue = circle(radius: 30)
    grow.duration = 0.22
    grow.timingFunction = CAMediaTimingFunction(name: .easeOut)
    ring.add(grow, forKey: "grow")
  }

  private func circle(radius: CGFloat) -> CGPath {
    UIBezierPath(
      ovalIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)
    ).cgPath
  }

  /// Run `add` so its animations' completion removes the mark: no mark layer
  /// outlives its animation, and none is left repainting.
  private func withCompletion(on mark: CALayer, _ add: () -> Void) {
    CATransaction.begin()
    CATransaction.setCompletionBlock { [weak mark] in mark?.removeFromSuperlayer() }
    add()
    CATransaction.commit()
  }

  private func withoutActions(_ change: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    change()
    CATransaction.commit()
  }
}
