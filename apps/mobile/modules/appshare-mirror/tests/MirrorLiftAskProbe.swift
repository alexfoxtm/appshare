import Foundation

// Offline probe for the one keyframe ask after a pinch settles sharper than
// fit (the iOS port of the reviewed Android lane). It opens no socket, starts
// no shell and touches no user data:
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorGeometry.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorPinch.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorLiftAskProbe.swift \
//     -o "${TMPDIR:-/tmp}/MirrorLiftAskProbe" && "${TMPDIR:-/tmp}/MirrorLiftAskProbe"
//
// MirrorLiftAsk is the real production decision the view drives; each vector
// mirrors the Kotlin MirrorLiftAskTest. The view is a UIKit/ExpoModulesCore
// subclass and cannot be instantiated by an offline swiftc probe, so its
// wiring is audited in the source.

@main
private struct MirrorLiftAskProbe {
  static func main() {
    oneAskPerSettledPinchAboveFit()
    noAskWhenTheSettleIsAtFit()
    aNewStrokeOrCancelDropsTheAsk()
    asksKeepTheOneSecondFloor()
    aThrottledAskDoesNotBlockTheNextSettle()
    anEarlyTakeIsConsumedNotReArmed()
    theViewAsksOnceThroughTheExistingKeyframePath()
    theAskIsDroppedOnEveryStalePath()
    theAskChangesNoGestureSurfaceOrWire()
    print(
      "PASS mirror lift ask: 400 ms settle, one ask per settle above fit, cancel drops it, "
        + "1 s floor, kind 44 only, no gesture/surface/wire change")
  }

  // MARK: - Expectations

  private static func expect(_ condition: Bool, _ message: @autoclosure () -> String) {
    precondition(condition, message())
  }

  // MARK: - The decision (vectors mirroring MirrorLiftAskTest.kt)

  private static func oneAskPerSettledPinchAboveFit() {
    let lift = MirrorLiftAsk()
    expect(lift.settled(2.0, now: 1_000) == 400, "a settle above fit asks 400 ms later")
    // A second settle while the first ask is pending keeps the first.
    expect(
      lift.settled(3.0, now: 1_100) == nil,
      "a second settle while the first ask is pending must keep the first")
    expect(lift.take(now: 1_400), "the ask goes out at its deadline")
    // The ask is one-shot: the same settle never asks twice.
    expect(!lift.take(now: 1_401), "a consumed ask must never re-arm")
  }

  private static func noAskWhenTheSettleIsAtFit() {
    let lift = MirrorLiftAsk()
    expect(
      lift.settled(MirrorGeometry.minZoom, now: 1_000) == nil,
      "at fit there is nothing to sharpen")
    expect(!lift.take(now: 1_400), "no ask was pending")
    // A settle back at fit also drops an ask pending from an earlier one.
    expect(lift.settled(1.5, now: 2_000) == 400, "above fit asks again")
    expect(
      lift.settled(MirrorGeometry.minZoom, now: 2_100) == nil,
      "a settle back at fit must drop the pending ask")
    expect(!lift.take(now: 2_400), "the dropped ask must not go out")
  }

  private static func aNewStrokeOrCancelDropsTheAsk() {
    let lift = MirrorLiftAsk()
    expect(lift.settled(2.0, now: 1_000) == 400, "a settle above fit asks")
    // A new touch, a three-finger cancel, a hidden view or a lost route.
    lift.cancel()
    expect(!lift.take(now: 1_400), "a cancelled ask must not go out")
    // The next settle is free to ask again.
    expect(lift.settled(2.0, now: 1_500) == 400, "the next settle offers a fresh ask")
    expect(lift.take(now: 1_900), "the fresh ask goes out")
  }

  private static func asksKeepTheOneSecondFloor() {
    let lift = MirrorLiftAsk()
    expect(lift.settled(2.0, now: 0) == 400, "the first ask is the plain settle delay")
    expect(lift.take(now: 400), "the first ask goes out")
    // A settle 100 ms after the ask: the delay stretches to the floor
    // instead of asking inside it.
    expect(
      lift.settled(2.0, now: 500) == 900,
      "inside the floor the delay stretches to one second after the last ask")
    expect(lift.take(now: 1_400), "the stretched ask goes out at the floor")
    // Past the floor the plain settle delay is back.
    expect(lift.settled(2.0, now: 2_000) == 400, "past the floor the plain delay is back")
    expect(lift.take(now: 2_400), "the ask goes out")
  }

  private static func aThrottledAskDoesNotBlockTheNextSettle() {
    let lift = MirrorLiftAsk()
    expect(lift.settled(2.0, now: 0) == 400, "a settle above fit asks")
    expect(lift.take(now: 400), "the ask goes out")
    // Cancelled before its stretched deadline: nothing was asked.
    expect(lift.settled(2.0, now: 500) == 900, "the next settle stretches to the floor")
    lift.cancel()
    expect(!lift.take(now: 1_400), "the cancelled ask must not go out")
    // The floor still counts from the ask that did go out.
    expect(
      lift.settled(2.0, now: 600) == 800,
      "the floor counts from the last ask that went out, not the cancelled one")
    expect(lift.take(now: 1_400), "the ask goes out once the floor allows it")
  }

  /// The Kotlin `take` consumes a pending ask even when it runs early; the
  /// next settle is what offers another. Mirrored here because the view's
  /// dispatch can fire before the deadline under load.
  private static func anEarlyTakeIsConsumedNotReArmed() {
    let lift = MirrorLiftAsk()
    expect(lift.settled(2.0, now: 0) == 400, "a settle above fit asks")
    expect(!lift.take(now: 399), "an early run asks nothing")
    expect(!lift.take(now: 400), "the early take consumed the ask; it is never re-armed")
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

  private static func theViewAsksOnceThroughTheExistingKeyframePath() {
    let view = source("ios/AppShareMirrorView.swift")
    let end = body(view, "private func endStroke()")
    guard let settle = end.range(of: "scheduleLiftAsk(settled)") else {
      preconditionFailure("endStroke must offer the settled zoom to the lift ask")
    }
    // Only the pinch branch reaches it: every other mode returns before.
    guard let pinchOnly = end.range(of: "guard mode == .pinch else") else {
      preconditionFailure("endStroke must keep its pinch-only early return")
    }
    expect(
      pinchOnly.lowerBound < settle.lowerBound,
      "the lift ask must sit after the pinch-only early return")

    let schedule = body(view, "private func scheduleLiftAsk(_ settledZoom: Double)")
    expect(
      schedule.contains("liftAsk.settled(settledZoom, now: Self.monotonicMillis())"),
      "the schedule must be the pure decision")
    expect(
      schedule.contains("DispatchQueue.main.asyncAfter"),
      "the view owns the dispatch, the decision owns nothing")

    let run = body(view, "private func runLiftAsk()")
    expect(
      run.contains("session.requestPictureKeyframe"),
      "the ask must use the existing keyframe request path")
    for forbidden in [
      "MirrorInput", ".send(", "paneDidChange", "changeQuality", "beginControlStroke",
      "sendViewportChange", "applyTransform", "zoom =", "pan =", "strokeMode = .",
    ] {
      expect(!run.contains(forbidden), "the lift ask must not send or change \(forbidden)")
    }
    expect(
      run.contains("strokeMode == .none") && run.contains("activeTouches.isEmpty"),
      "the ask must run only when no stroke is active")
    expect(run.contains("zoom > MirrorGeometry.minZoom"), "the ask must run only above fit")
    expect(
      run.contains("UIApplication.shared.applicationState == .active"),
      "a hidden (backgrounded) view must not ask")
    expect(
      run.contains("!isHidden") && run.contains("alpha > 0.01"),
      "a hidden view must not ask")
  }

  private static func theAskIsDroppedOnEveryStalePath() {
    let view = source("ios/AppShareMirrorView.swift")
    // The iOS names for the Android lane's sites: detach is the window hide,
    // applyFirstFrame is the picture replacement, clearPicture carries both
    // Clear and a share end, cancelStroke is the three-finger cancel.
    let owners = [
      ("func detach()", "detach (and a hidden window)"),
      (
        "private func applyFirstFrame(id: Int, size: MirrorGeometry.Size, target: ShareTarget)",
        "picture replacement"
      ),
      ("private func clearPicture()", "clear"),
      ("private func cancelStroke()", "cancel"),
      ("override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?)", "a new touch"),
      (
        "override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?)",
        "a system cancel"
      ),
    ]
    for (signature, label) in owners {
      expect(
        body(view, signature).contains("cancelLiftAsk()"),
        "\(label) must drop the pending lift ask")
    }

    // Route loss: the session ends the share and the view clears its picture.
    expect(
      body(view, "func attach()").contains(
        "session.onShareEnded = { [weak self] in self?.clearPicture() }"),
      "a share end must reach clearPicture, which drops the ask")
    expect(
      body(
        source("ios/MirrorSession.swift"),
        "private func retireConnection(error: MirrorModuleError)"
      ).contains("onShareEnded?()"),
      "a lost route must end the share, which drops the ask")
  }

  private static func theAskChangesNoGestureSurfaceOrWire() {
    let view = source("ios/AppShareMirrorView.swift")
    // The decision is pure: no UIKit, no session, no wire.
    let ask = body(source("ios/MirrorPinch.swift"), "final class MirrorLiftAsk")
    for forbidden in ["import UIKit", "MirrorSession", "MirrorInput", "MirrorWireKind"] {
      expect(!ask.contains(forbidden), "the ask decision must stay pure: found \(forbidden)")
    }
    // The gesture path never consults the ask: classification, samples and
    // the pinch arithmetic are unchanged.
    for signature in [
      "private func classifyTwoFinger() -> StrokeMode",
      "private func applyPinchSample(spacing: Double, mid: MirrorGeometry.Point)",
      "private func startPinch()",
    ] {
      expect(
        !body(view, signature).contains("liftAsk"),
        "\(signature) must not consult the lift ask")
    }

    // The one write is the existing kind 44, through the same request path.
    expect(
      source("ios/MirrorTransport.swift").contains("case keyframeRequest = 44"),
      "the ask keeps the existing kind-44 wire")
    let session = source("ios/MirrorSession.swift")
    let request = body(
      session, "func requestKeyframe(origin: PictureGrant, isCurrent: @escaping @MainActor () -> Bool)"
    )
    expect(
      request.contains("enqueueWrite(.keyframeRequest"), "the request path writes kind 44")
    expect(
      !request.contains("MirrorInput") && !request.contains("paneDidChange"),
      "the keyframe request must carry no input or viewport change")
    let pictureRequest = body(
      session, "func requestPictureKeyframe(isCurrent: @escaping @MainActor () -> Bool)")
    expect(
      pictureRequest.contains("requestKeyframe(origin: grant"),
      "the lift ask must delegate to the existing request path")
    expect(
      !pictureRequest.contains("enqueueWrite"),
      "the lift ask must add no second write")
  }
}
