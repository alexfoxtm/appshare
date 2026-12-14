import Foundation

// Offline probe for the two-finger mirror classification (the iOS port of the
// reviewed Android fix). It opens no socket, starts no shell and touches no
// user data:
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorGeometry.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorPinch.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorPinchGestureProbe.swift \
//     -o /tmp/MirrorPinchGestureProbe && /tmp/MirrorPinchGestureProbe
//
// MirrorTwoFingerGesture is the real production model the view delegates to:
// it arbitrates a two-finger stroke between a local pinch (executed by the
// zoom scroll view) and the Mac's scroll. Each bug-specific case also runs the
// exact rule the view had before this change (LegacyTwoFingerClassifier) and
// asserts the old one locks the stroke where the new one waits, so the
// regression is proven, not just described.
//
// The view is a UIKit/ExpoModulesCore subclass and cannot be instantiated by
// an offline swiftc probe, so its wiring is audited in the source.

@main
private struct MirrorPinchGestureProbe {
  private static let pane = MirrorGeometry.Size(width: 400, height: 800)
  /// Wide picture: cover 3.2, ceiling 16.
  private static let picture = MirrorGeometry.Size(width: 1440, height: 900)
  private static let slop = 8.0
  private static let mid = MirrorGeometry.Point(x: 200, y: 400)

  static func main() {
    // The two regressions first: each is the case the old rule got wrong.
    anAmbiguousFirstMoveWaitsInsteadOfLockingTheStroke()
    anAmbiguousStrokeStillDecidesAfterEnoughTravel()
    aPinchPastTheSlopClassifiesOnItsFirstDecisiveSample()
    aPanPastTheSlopClassifiesAsScroll()
    aZeroMotionFirstMoveDoesNotLockTheStroke()
    aDecidedModeNeverChanges()
    aScrollStaysScrollWhenTheFingersThenSpread()
    aPinchDisabledStrokeIsScroll()
    aFingerReLandingMeasuresFromTheNewFingers()
    reversalAfterClassificationStaysPinch()
    theViewClassifiesThroughThePureGesture()
    theViewKeepsItsGestureStreamFromAncestorIntercepts()
    thePinchSendsNoRemoteInputAndChangesNoPermissionOrResolution()
    print(
      "PASS mirror pinch gesture: ambiguity waits, travel decides, decided is final, "
        + "re-landing re-baselines, local only")
  }

  // MARK: - Expectations

  private static func expect(_ condition: Bool, _ message: @autoclosure () -> String) {
    precondition(condition, message())
  }

  // MARK: - Classification

  /// The exact rule the view used before this change: the first move decided
  /// immediately, `spread > moved` was a pinch, and the mode was locked for
  /// the rest of the stroke. No slop wait, no ambiguity window.
  private struct LegacyTwoFingerClassifier {
    let pinchEnabled: Bool
    private(set) var mode = MirrorTwoFingerGesture.Mode.undecided

    mutating func sample(
      spacing: Double, baselineSpacing: Double,
      mid: MirrorGeometry.Point, baselineMid: MirrorGeometry.Point
    ) -> MirrorTwoFingerGesture.Mode {
      if mode != .undecided { return mode }
      let moved = hypot(mid.x - baselineMid.x, mid.y - baselineMid.y)
      let spread = abs(spacing - baselineSpacing)
      mode = spread > moved && pinchEnabled ? .pinch : .scroll
      return mode
    }
  }

  private static func gesture() -> MirrorTwoFingerGesture {
    MirrorTwoFingerGesture(slop: slop, pinchEnabled: true)
  }

  private static func aPinchPastTheSlopClassifiesOnItsFirstDecisiveSample() {
    let gesture = gesture()
    gesture.rebaseline(spacing: 100, mid: MirrorGeometry.Point(x: 200, y: 400))
    // Below the slop on both signals: nothing is locked yet.
    expect(
      gesture.sample(spacing: 104, mid: MirrorGeometry.Point(x: 203, y: 400)) == .undecided,
      "a sub-slop sample must wait")
    // 12 pt of spread against 3 pt of midpoint: a pinch.
    expect(
      gesture.sample(spacing: 112, mid: MirrorGeometry.Point(x: 203, y: 400)) == .pinch,
      "a dominant spread is a pinch")
  }

  private static func aPanPastTheSlopClassifiesAsScroll() {
    let gesture = gesture()
    gesture.rebaseline(spacing: 100, mid: MirrorGeometry.Point(x: 200, y: 400))
    expect(
      gesture.sample(spacing: 100, mid: MirrorGeometry.Point(x: 260, y: 400)) == .scroll,
      "a dominant midpoint move is the Mac's scroll")
  }

  private static func anAmbiguousFirstMoveWaitsInsteadOfLockingTheStroke() {
    let gesture = gesture()
    gesture.rebaseline(spacing: 100, mid: MirrorGeometry.Point(x: 200, y: 400))
    // 11 pt of spread against 12 pt of midpoint: neither signal dominates,
    // so the first (noisiest) sample must not decide.
    expect(
      gesture.sample(spacing: 111, mid: MirrorGeometry.Point(x: 212, y: 400)) == .undecided,
      "an ambiguous first move must not lock the stroke")

    // The old rule locked scroll right here...
    var legacy = LegacyTwoFingerClassifier(pinchEnabled: true)
    expect(
      legacy.sample(
        spacing: 111, baselineSpacing: 100, mid: MirrorGeometry.Point(x: 212, y: 400),
        baselineMid: MirrorGeometry.Point(x: 200, y: 400)) == .scroll,
      "the old rule locks the ambiguous first move into scroll")

    // ...and could never zoom again; the next sample is a clear pinch.
    expect(
      gesture.sample(spacing: 140, mid: MirrorGeometry.Point(x: 214, y: 400)) == .pinch,
      "the earlier ambiguity is not a lock")
    expect(
      legacy.sample(
        spacing: 140, baselineSpacing: 100, mid: MirrorGeometry.Point(x: 214, y: 400),
        baselineMid: MirrorGeometry.Point(x: 200, y: 400)) == .scroll,
      "the old lock is permanent")
  }

  private static func aZeroMotionFirstMoveDoesNotLockTheStroke() {
    let gesture = gesture()
    gesture.rebaseline(spacing: 100, mid: MirrorGeometry.Point(x: 200, y: 400))
    // A first move with no displacement at all must not decide either.
    expect(
      gesture.sample(spacing: 100, mid: MirrorGeometry.Point(x: 200, y: 400)) == .undecided,
      "a zero-motion first move must wait")

    var legacy = LegacyTwoFingerClassifier(pinchEnabled: true)
    expect(
      legacy.sample(
        spacing: 100, baselineSpacing: 100, mid: MirrorGeometry.Point(x: 200, y: 400),
        baselineMid: MirrorGeometry.Point(x: 200, y: 400)) == .scroll,
      "the old rule turns a zero-motion move into scroll")

    expect(
      gesture.sample(spacing: 160, mid: MirrorGeometry.Point(x: 200, y: 400)) == .pinch,
      "the later clear pinch still classifies")
  }

  private static func aDecidedModeNeverChanges() {
    let gesture = gesture()
    gesture.rebaseline(spacing: 100, mid: MirrorGeometry.Point(x: 200, y: 400))
    expect(
      gesture.sample(spacing: 160, mid: MirrorGeometry.Point(x: 200, y: 400)) == .pinch,
      "a clear spread is a pinch")
    // A pure pan afterwards is still the same stroke: no reclassification.
    expect(
      gesture.sample(spacing: 160, mid: MirrorGeometry.Point(x: 400, y: 400)) == .pinch,
      "a decided pinch never flips")
    // A re-landing re-baselines but never reopens a decided stroke.
    gesture.rebaseline(spacing: 400, mid: MirrorGeometry.Point(x: 400, y: 400))
    expect(
      gesture.sample(spacing: 100, mid: MirrorGeometry.Point(x: 200, y: 400)) == .pinch,
      "a re-landing never reopens a decided stroke")
  }

  private static func aScrollStaysScrollWhenTheFingersThenSpread() {
    let gesture = gesture()
    gesture.rebaseline(spacing: 100, mid: MirrorGeometry.Point(x: 200, y: 400))
    expect(
      gesture.sample(spacing: 100, mid: MirrorGeometry.Point(x: 260, y: 400)) == .scroll,
      "a clear midpoint move is scroll")
    expect(
      gesture.sample(spacing: 400, mid: MirrorGeometry.Point(x: 260, y: 400)) == .scroll,
      "a decided scroll never flips")
  }

  private static func aPinchDisabledStrokeIsScroll() {
    let gesture = MirrorTwoFingerGesture(slop: slop, pinchEnabled: false)
    gesture.rebaseline(spacing: 100, mid: MirrorGeometry.Point(x: 200, y: 400))
    expect(
      gesture.sample(spacing: 140, mid: MirrorGeometry.Point(x: 200, y: 400)) == .scroll,
      "with pinch disabled a spread is still the Mac's scroll")
  }

  private static func anAmbiguousStrokeStillDecidesAfterEnoughTravel() {
    let gesture = gesture()
    gesture.rebaseline(spacing: 100, mid: MirrorGeometry.Point(x: 200, y: 400))
    var legacy = LegacyTwoFingerClassifier(pinchEnabled: true)
    var mode = MirrorTwoFingerGesture.Mode.undecided
    // Midpoint and spread grow together, 10 pt at a time: never dominant.
    for step in 1...3 {
      mode = gesture.sample(
        spacing: 100 + Double(step) * 10, mid: MirrorGeometry.Point(x: 200 + Double(step) * 10, y: 400))
      if Double(step) * 10 < slop * MirrorTwoFingerGesture.ambiguityTravel {
        expect(mode == .undecided, "step \(step) must still wait")
      }
    }
    // 30 pt of travel is past the wait; a tie stays the Mac's scroll.
    expect(mode == .scroll, "an ambiguous stroke must decide after enough travel")
    // The old rule decided at the very first ambiguous sample.
    expect(
      legacy.sample(
        spacing: 110, baselineSpacing: 100, mid: MirrorGeometry.Point(x: 210, y: 400),
        baselineMid: MirrorGeometry.Point(x: 200, y: 400)) == .scroll,
      "the old rule decides on the first ambiguous sample")
  }

  private static func aFingerReLandingMeasuresFromTheNewFingers() {
    let gesture = gesture()
    gesture.rebaseline(spacing: 100, mid: MirrorGeometry.Point(x: 200, y: 400))
    expect(
      gesture.sample(spacing: 104, mid: MirrorGeometry.Point(x: 203, y: 400)) == .undecided,
      "a sub-slop sample waits")
    // A finger lifted and landed elsewhere: the old baseline is gone.
    gesture.rebaseline(spacing: 150, mid: MirrorGeometry.Point(x: 300, y: 300))
    expect(
      gesture.sample(spacing: 154, mid: MirrorGeometry.Point(x: 302, y: 300)) == .undecided,
      "the re-landed fingers measure from their own baseline")
    expect(
      gesture.sample(spacing: 200, mid: MirrorGeometry.Point(x: 300, y: 300)) == .pinch,
      "and decide from it")
  }

  private static func reversalAfterClassificationStaysPinch() {
    let gesture = gesture()
    gesture.rebaseline(spacing: 100, mid: MirrorGeometry.Point(x: 200, y: 400))
    expect(
      gesture.sample(spacing: 160, mid: MirrorGeometry.Point(x: 200, y: 400)) == .pinch,
      "a spread is a pinch")
    // Fingers close past the landing spacing: still the same pinch, now out.
    expect(
      gesture.sample(spacing: 40, mid: MirrorGeometry.Point(x: 200, y: 400)) == .pinch,
      "reversal stays the same pinch")
  }

  // MARK: - The view wiring (source audit)

  private static func moduleRoot() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent() // tests
      .deletingLastPathComponent() // appshare-mirror
  }

  private static func source(_ relative: String) -> String {
    let url = moduleRoot().appendingPathComponent(relative)
    guard let text = try? String(contentsOf: url, encoding: .utf8) else {
      preconditionFailure("cannot read \(url.path)")
    }
    return text
  }

  /// The body of the first declaration containing `signature`, brace-matched.
  private static func body(_ source: String, _ signature: String) -> String {
    guard let start = source.range(of: signature) else {
      preconditionFailure("missing declaration: \(signature)")
    }
    guard let open = source[start.upperBound...].firstIndex(of: "{") else {
      preconditionFailure("missing body: \(signature)")
    }
    var depth = 0
    var index = open
    while index < source.endIndex {
      switch source[index] {
      case "{": depth += 1
      case "}":
        depth -= 1
        if depth == 0 {
          return String(source[source.index(after: open)..<index])
        }
      default: break
      }
      index = source.index(after: index)
    }
    preconditionFailure("unbalanced body: \(signature)")
  }

  private static func theViewClassifiesThroughThePureGesture() {
    let view = source("ios/AppShareMirrorView.swift")
    let classify = body(view, "private func classifyTwoFinger()")
    expect(
      classify.contains("twoFinger?.sample(spacing: spacingNow, mid: midNow)"),
      "classifyTwoFinger must consult MirrorTwoFingerGesture so an ambiguous first sample cannot lock the stroke")
    let rebaseline = body(view, "private func rebaselineTwoFinger()")
    expect(
      rebaseline.contains("twoFinger?.rebaseline("),
      "a finger re-landing must re-baseline the two-finger classifier")
    expect(
      view.contains(
        "twoFinger = MirrorTwoFingerGesture(slop: Self.touchSlop, pinchEnabled: pinchEnabled)"),
      "a two-finger landing must open the classifier")
    for signature in [
      "private func cancelStroke()", "private func discardGesture(balancePress: Bool)",
      "private func endStroke()",
    ] {
      expect(
        body(view, signature).contains("twoFinger = nil"),
        "\(signature) must drop the classifier")
    }
  }

  private static func theViewKeepsItsGestureStreamFromAncestorIntercepts() {
    let view = source("ios/AppShareMirrorView.swift")
    let hook = body(
      view, "override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer)")
    expect(
      hook.contains("activeTouches.count >= 2"),
      "the hook must only refuse an ancestor while the two-finger stream is live")
    expect(hook.contains("return false"), "an ancestor recognizer must fail, not steal the stream")
    expect(
      hook.contains("owner !== self") && hook.contains("isDescendant(of: self)"),
      "recognizers on this view or its subviews must keep working")
  }

  private static func thePinchSendsNoRemoteInputAndChangesNoPermissionOrResolution() {
    let view = source("ios/AppShareMirrorView.swift")
    // The scroll view executes the pinch now: the mirror's pinch entry points
    // may not touch the wire, the permission or the resolution.
    for signature in [
      "func scrollViewWillBeginZooming(",
      "func scrollViewDidZoom(",
    ] {
      let member = body(view, signature)
      for forbidden in [
        "MirrorInput", ".send(", "scroll(", "paneDidChange", "beginControlStroke",
      ] {
        expect(
          !member.contains(forbidden),
          "\(signature) must stay local: found \(forbidden)")
      }
    }
    // Classification may only release the captured lease when it turns the
    // stroke into a local pinch; it never acquires one.
    let classify = body(view, "private func classifyTwoFinger()")
    expect(
      !classify.contains("beginControlStroke"),
      "classifying a pinch must never acquire control input")
    expect(
      !classify.contains("paneDidChange"),
      "classifying a pinch must never change the stream resolution")
    // The retired per-sample arithmetic is gone from the view.
    for retired in ["MirrorPinchStroke", "applyPinchSample", "applyTwoFingerMove", "startPinch"] {
      expect(!view.contains(retired), "the view must not keep \(retired)")
    }
  }
}
