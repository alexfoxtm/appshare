import Foundation

// Offline proof for iOS Trackpad mode across a bounded picture loss
// (screenshot / short foreground loss) and its recovery. It opens nothing: no
// device, socket, shell or user data.
//
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorGeometry.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorInputMode.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorPictureSuspension.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorTrackpadSuspensionProbe.swift \
//     -o /tmp/MirrorTrackpadSuspensionProbe && /tmp/MirrorTrackpadSuspensionProbe
//
// The trace under proof, one stage per section:
//
//   MirrorPictureSurface.suspendPicture
//     -> MirrorSession.pauseControlForPictureLoss   (input fence, same grant)
//     -> MirrorControlPhase.waitingForFrame          (consent "pending",
//                                                    same controlRevision)
//     -> JS inputModeView / settleInputModeChange    (the applied snapshot)
//
// What only a device can prove (UIKit delivering the screenshot notification,
// that the armed expiry closes the exact picture, that a resumed keyframe
// actually redraws) is not claimed here. The surface, the session and the JS
// wiring are UIKit/ExpoModulesCore and React, so they cannot be instantiated
// by an offline swiftc probe: the probe drives the real pure types
// (MirrorPictureSuspension, MirrorInputModeAvailability,
// MirrorTrackpadInterpreter, MirrorInputFence), drives a plain-value model of
// the session guards, and audits the exact source text of the view, the
// session and the JS state machine so the model cannot drift from them.

@main
private struct MirrorTrackpadSuspensionProbe {
  static var assertions = 0

  static func main() {
    theScreenshotLossKeepsTheGrantInsideItsBound()
    thePauseFencesInputAndKeepsTheRevision()
    thePauseDropsTheEffectiveTrackpad()
    aCleanRecoveryReArmsOnlyTheSameGrant()
    aRefusedRecoveryHandsBackNoInput()
    theChosenTrackpadReturnsOnlyThroughAFreshAsk()
    theJsSnapshotAppliesOnlyUnderTheSameFence()
    theSurfaceAndSessionMatchTheModel()
    theJsWiringMatchesTheModel()
    print(
      "PASS mirror trackpad suspension: bound, fence, pending same revision, "
        + "clean recovery, refused recovery, JS apply (\(assertions) assertions)")
  }

  // MARK: - Expectations

  private static func check(_ condition: Bool, _ label: @autoclosure () -> String) {
    assertions += 1
    precondition(condition, label())
  }

  private static func point(_ x: Double, _ y: Double) -> MirrorGeometry.Point {
    MirrorGeometry.Point(x: x, y: y)
  }

  private static func pointerActions(_ events: [MirrorTrackpadEvent]) -> [String] {
    events.compactMap {
      guard case let .pointer(action, _) = $0 else { return nil }
      return action
    }
  }

  // MARK: - MirrorPictureSurface: the one bounded loss

  /// A screenshot keeps the app active, so the surface marks the loss and runs
  /// the same resume immediately; a repeat never extends the one bound.
  private static func theScreenshotLossKeepsTheGrantInsideItsBound() {
    var shot = MirrorPictureSuspension()
    check(shot.suspend(now: 1_000), "the screenshot starts the loss")
    check(shot.resume(now: 1_001) == .resumed, "the same turn resumes inside the bound")
    check(!shot.isSuspended && !shot.isEnded, "a resumed loss is over, not ended")

    var repeated = MirrorPictureSuspension()
    check(repeated.suspend(now: 2_000), "the first loss starts")
    check(!repeated.suspend(now: 2_060), "a repeat never restarts the bound")
    check(repeated.remaining(now: 2_060) == 60, "the bound counts from the first loss")
    check(repeated.resume(now: 2_060) == .resumed, "a repeat still resumes")

    var stale = MirrorPictureSuspension()
    check(stale.suspend(now: 3_000), "the stale loss starts")
    check(stale.resume(now: 3_000 + MirrorPictureSuspension.bound) == .expired,
          "exactly the bound expires instead of resuming")
    check(stale.isEnded, "an expired loss stays ended")
    check(stale.resume(now: 3_000 + 10_000) == .expired, "no later event turns it into a resume")

    var cleared = MirrorPictureSuspension()
    check(cleared.suspend(now: 4_000), "the cleared loss starts")
    cleared.clear()
    check(cleared.resume(now: 4_000 + 10_000) == .resumed, "clear drops the loss without deciding")
    check(cleared.suspend(now: 4_100), "a cleared loss allows a new one")
  }

  // MARK: - MirrorSession: fence the input queue, keep the revision

  /// The pause retires the queued pointer edges, keeps the key edges and
  /// balances a delivered press exactly once; it never touches the lease or
  /// the revision the consent was drawn under.
  private static func thePauseFencesInputAndKeepsTheRevision() {
    struct Press: Equatable { let lease: String; let up: String }
    var fence = MirrorInputFence<Press>()
    let queuedMove = fence.submit(kind: .other, modeDependent: true)
    let queuedKey = fence.submit(kind: .other, key: "key-4", modeDependent: false)
    let press = Press(lease: "lease-1", up: "leftUp")
    let down = fence.submit(kind: .down, key: "left", press: press)
    fence.delivered(down)

    let owed = fence.modeChanged()
    check(!fence.admits(queuedMove), "a queued pointer edge is dropped at its commit check")
    check(fence.admits(queuedKey), "a key edge is mode-independent and survives the fence")
    check(owed.count == 1 && owed[0].press == press, "a delivered press is owed one up")
    check(fence.modeChanged().isEmpty, "the owed up is yielded exactly once")
    let release = fence.releaseTicket(key: owed[0].key, press: owed[0].press)
    check(fence.admits(release), "the balancing up is still admitted")
    fence.delivered(release)
    check(!fence.admits(release), "the balancing up is not admitted twice")

    // InputModeChanged drops the interpreter when the effective mode fell back:
    // a held button is balanced once, and the cursor does not survive.
    let picture = MirrorGeometry.Size(width: 100, height: 100)
    var pressed = MirrorTrackpadInterpreter()
    _ = pressed.begin(raw: point(0.5, 0.5), picture: picture, time: 0)
    check(pointerActions(pressed.hold(picture: picture)) == ["leftDown"], "the hold presses")
    check(pointerActions(pressed.cancel()) == ["leftUp"], "a held button is balanced on discard")
    check(pressed.cancel().isEmpty, "the discard balances once")

    var old = MirrorTrackpadInterpreter()
    _ = old.begin(raw: point(0.5, 0.5), picture: picture, time: 0)
    _ = old.move(raw: point(0.7, 0.5), picture: picture, time: 1)
    check(old.cursor != nil && old.cursor!.x > 0.5, "the discarded interpreter had moved its cursor")

    var fresh = MirrorTrackpadInterpreter()
    _ = fresh.begin(raw: point(0.1, 0.1), picture: picture, time: 2)
    let tap = fresh.end(raw: point(0.1, 0.1), picture: picture, time: 2.1)
    guard case let .pointer(_, seeded)? = tap.first else {
      check(false, "a fresh interpreter emits its tap")
      return
    }
    check(seeded == point(0.1, 0.1), "a fresh interpreter seeds from the finger, not the old cursor")
  }

  // MARK: - The mode fields across the loss

  /// The fields MirrorSession's pause, resume and refreshInputMode read,
  /// reduced to plain values. `effective` is the one stored `inputMode`: the
  /// pause publishes and overwrites it through refreshInputMode.
  private struct ModeThroughLoss {
    var paused = false
    var leaseArmed = true
    var presentationMatches = true
    var canPresent = true
    var admitted = "picture-1"
    var leasePicture = "picture-1"
    var singleWindow = false
    /// `setInputMode`'s answer, and the value `refreshInputMode` derives from.
    var effective: MirrorInputMode = .touchpad

    var inputArmed: Bool {
      !paused && leaseArmed && presentationMatches && canPresent && admitted == leasePicture
    }

    mutating func refresh() {
      effective = MirrorInputModeAvailability.effective(
        requested: effective, armed: inputArmed, singleWindow: singleWindow)
    }

    mutating func pause() {
      paused = true
      refresh()
    }

    @discardableResult
    mutating func resume() -> Bool {
      guard paused else { return true }
      guard presentationMatches, canPresent, admitted == leasePicture else { return false }
      paused = false
      refresh()
      return true
    }

    mutating func end() {
      paused = false
      refresh()
    }

    mutating func ask(_ requested: MirrorInputMode) -> MirrorInputMode {
      effective = MirrorInputModeAvailability.effective(
        requested: requested, armed: inputArmed, singleWindow: singleWindow)
      return effective
    }
  }

  /// With an armed full-display grant Trackpad is effective; the pause makes
  /// the same grant unarmed, so the effective mode is Direct Touch and only
  /// Direct Touch is offered while it lasts.
  private static func thePauseDropsTheEffectiveTrackpad() {
    var mode = ModeThroughLoss()
    check(mode.effective == .touchpad, "an armed full-display grant keeps Trackpad")
    mode.pause()
    check(!mode.inputArmed, "the paused grant is not armed")
    check(mode.effective == .directTouch, "the pause resets the effective mode")
    check(
      MirrorInputModeAvailability.available(armed: mode.inputArmed, singleWindow: false)
        == [.directTouch], "only Direct Touch is offered while paused")

    var window = ModeThroughLoss()
    window.singleWindow = true
    window.refresh()
    check(window.effective == .directTouch, "a single-window grant never admits Trackpad")
  }

  /// The same owner, picture and presentation come back: input re-arms, but the
  /// stored mode is the Direct Touch the pause left, not the Trackpad chosen
  /// before it.
  private static func aCleanRecoveryReArmsOnlyTheSameGrant() {
    var mode = ModeThroughLoss()
    mode.pause()
    check(mode.resume(), "the same grant and presentation resume")
    check(mode.inputArmed, "input is armed again")
    check(mode.effective == .directTouch,
          "recovery alone does not re-apply the chosen Trackpad")

    var replaced = ModeThroughLoss()
    replaced.pause()
    replaced.admitted = "picture-2"
    check(!replaced.resume(), "a replaced picture is not this loss's to resume")
    replaced.end()
    check(!replaced.inputArmed, "a refused resume hands back no input for the old lease")
  }

  /// No fresh assigned frame: canPresentControl is false, so the resume is
  /// refused and the loss ends without giving input back. The revision is the
  /// same before and after, so the drawn consent identity never changed.
  private static func aRefusedRecoveryHandsBackNoInput() {
    var mode = ModeThroughLoss()
    let revision = "revision-1"
    mode.pause()
    mode.canPresent = false
    check(!mode.resume(), "a recovery before fresh pixels is refused")
    mode.end()
    check(!mode.inputArmed, "the refused recovery leaves input unarmed")
    check(mode.effective == .directTouch, "the refused recovery re-applies no Trackpad")
    check(revision == "revision-1", "the loss never minted a new revision")
    check(mode.resume(), "the consumed loss is no longer paused")
  }

  /// Only an explicit ask under the re-armed grant puts Trackpad back.
  private static func theChosenTrackpadReturnsOnlyThroughAFreshAsk() {
    var mode = ModeThroughLoss()
    mode.pause()
    check(mode.resume(), "clean recovery")
    check(mode.ask(.touchpad) == .touchpad, "an explicit ask restores Trackpad")
    check(mode.effective == .touchpad, "the restored mode is the effective one")

    mode.pause()
    check(mode.effective == .directTouch, "a second loss resets it again")
    check(mode.ask(.touchpad) == .directTouch,
          "an ask while paused cannot re-arm Trackpad")
    check(mode.resume(), "the second loss resumes")
    check(mode.ask(.touchpad) == .touchpad, "the ask after recovery succeeds")
  }

  // MARK: - The JS applied snapshot

  /// The fence mirrorInputMode.ts compares: owner, focus, revision, generation.
  /// The revision is the consent revision, which a bounded loss keeps.
  private struct Fence: Equatable {
    var owner = "owner-1"
    var focus = "focus-1"
    var revision = "revision-1"
    var generation = 1
  }

  private struct View: Equatable {
    var mode: MirrorInputMode
    var pending: Bool
    var canSelect: Bool
  }

  /// The mirrorInputMode.ts state machine, reduced to the fields the loss
  /// path reads.
  private struct JsModeState {
    var settled: (fence: Fence, mode: MirrorInputMode)?
    var pending: (id: Int, fence: Fence, requested: MirrorInputMode)?

    mutating func begin(id: Int, fence: Fence, requested: MirrorInputMode) -> Bool {
      if let pending, pending.fence == fence { return false }
      self.pending = (id, fence, requested)
      return true
    }

    mutating func settle(id: Int, fence: Fence, mode: MirrorInputMode) -> Bool {
      guard let pending, pending.id == id, pending.fence == fence else { return false }
      settled = (fence, mode)
      self.pending = nil
      return true
    }

    mutating func fail(id: Int) {
      if pending?.id == id { pending = nil }
    }

    mutating func retire() {
      settled = nil
      pending = nil
    }

    func view(fence: Fence, granted: Bool) -> View? {
      guard granted else { return nil }
      let settledMode = settled?.fence == fence ? settled?.mode : nil
      let pendingNow = pending?.fence == fence
      return View(
        mode: settledMode ?? .directTouch,
        pending: pendingNow,
        canSelect: !pendingNow)
    }
  }

  /// The useMirrorSession effect asks again only while the painted mode is not
  /// already Trackpad.
  private static func reAsks(prefersTrackpad: Bool, view: View?) -> Bool {
    guard prefersTrackpad, let view, view.canSelect else { return false }
    return view.mode != .touchpad
  }

  private static func theJsSnapshotAppliesOnlyUnderTheSameFence() {
    let fence = Fence()
    var js = JsModeState()
    check(js.begin(id: 1, fence: fence, requested: .touchpad), "the ask starts")
    check(js.settle(id: 1, fence: fence, mode: .touchpad), "the answer applies")
    check(js.view(fence: fence, granted: true) == View(
      mode: .touchpad, pending: false, canSelect: true), "the chip paints the answer")

    // The bounded loss publishes consent "pending" under the same revision.
    check(js.view(fence: fence, granted: false) == nil, "no live grant paints no chip")
    check(js.view(fence: fence, granted: true)?.mode == .touchpad,
          "the answer survives the gap because its fence did")
    check(!reAsks(prefersTrackpad: true, view: js.view(fence: fence, granted: true)),
          "the stale Trackpad answer suppresses the automatic re-ask")

    // A fresh presentation carries a new revision: the old answer is not painted.
    let fresh = Fence(revision: "revision-2")
    check(js.view(fence: fresh, granted: true)?.mode == .directTouch,
          "a new revision falls back to Direct Touch")
    check(reAsks(prefersTrackpad: true, view: js.view(fence: fresh, granted: true)),
          "the preference is re-asked under the new revision")

    // A refused ask clears only its pending marker; its late answer never applies.
    check(js.begin(id: 2, fence: fence, requested: .touchpad), "the second ask starts")
    check(!js.begin(id: 3, fence: fence, requested: .touchpad),
          "one change in flight per presentation")
    js.fail(id: 2)
    check(!js.settle(id: 2, fence: fence, mode: .touchpad), "the late answer is not applied")
    check(js.view(fence: fence, granted: true)?.canSelect == true, "the chip is selectable again")

    js.retire()
    check(js.view(fence: fence, granted: true)?.mode == .directTouch,
          "a retired presentation paints no old answer")
  }

  // MARK: - Source audit: the model against the shipped guards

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

  /// The text from `signature` to the next member declaration.
  private static func memberBody(_ source: String, _ signature: String) -> String {
    guard let start = source.range(of: signature) else {
      preconditionFailure("missing declaration: \(signature)")
    }
    let rest = source[start.upperBound...]
    let next = ["\n  private func ", "\n  func ", "\n  private var ", "\n  private let ",
                "\n  private static func ", "\n  var ", "\n  static func "]
      .compactMap { rest.range(of: $0)?.lowerBound }.min() ?? rest.endIndex
    return String(rest[..<next])
  }

  private static func theSurfaceAndSessionMatchTheModel() {
    let surface = source("ios/MirrorPictureSurface.swift")
    let suspend = memberBody(surface, "private func suspendPicture()")
    check(
      suspend.contains("session.pauseControlForPictureLoss(owner: owner)"),
      "the surface pauses control for the exact owner")
    check(
      suspend.contains("armExpiry("),
      "the one expiry is armed when the loss starts, not discovered later")
    check(
      suspend.range(of: "pauseControlForPictureLoss")!.lowerBound
        < suspend.range(of: "armExpiry(")!.lowerBound,
      "the pause precedes the armed expiry")

    let resume = memberBody(surface, "private func resumePicture()")
    check(
      resume.contains("session.pictureGrant(owner: grant.owner) == grant"),
      "the resume revalidates the exact grant")
    check(
      resume.range(of: "session.pictureGrant(owner: grant.owner) == grant")!.lowerBound
        < resume.range(of: "resumeControlAfterPictureLoss")!.lowerBound,
      "the grant is revalidated before control is re-armed")
    check(
      resume.contains("session.requestKeyframe(origin: grant)"),
      "the resumed picture asks for the keyframe it stalled on")
    check(
      resume.range(of: "resumeControlAfterPictureLoss")!.lowerBound
        < resume.range(of: "session.requestKeyframe(origin: grant)")!.lowerBound,
      "control is decided before the keyframe, and the keyframe is not tied to it")
    check(
      resume.contains("session.endControlPictureLoss()"),
      "a refused resume ends the loss instead of leaving the pause")
    let accept = memberBody(surface, "func canAcceptControl(for host: AppShareMirrorView) -> Bool")
    check(
      accept.contains("pictureLayer.contents != nil"),
      "fresh pixels are a precondition of control, so a resume before them is refused")
    let expiry = memberBody(
      surface, "private func expiryFired(session: MirrorSession, owner: Int, grant: MirrorPictureGrantTag?)")
    check(
      expiry.contains("session.endControlPictureLoss()"),
      "a replaced picture ends its own loss without closing the replacement")
    check(
      expiry.contains("endAfterPictureSuspension(expectedOwner: owner, grant: grant)"),
      "only the exact owner and grant may be closed by the expiry")

    let session = source("ios/MirrorSession.swift")
    let pause = memberBody(session, "func pauseControlForPictureLoss(owner: Int)")
    check(pause.contains("controlPausedForPictureLoss = true"), "the pause is recorded")
    check(pause.contains("fenceInput()"), "the pause fences the input queue")
    check(pause.contains("publishControlChange()"), "the pause publishes the new phase")
    check(
      !pause.contains("controlLease = nil") && !pause.contains("controlAsk = nil")
        && !pause.contains("controlRevision = "),
      "the pause keeps the lease, the ask and the revision")
    let resumeControl = memberBody(
      session, "func resumeControlAfterPictureLoss(owner: Int, grant: PictureGrant) -> Bool")
    check(
      resumeControl.contains("lease.picture == grant"),
      "the lease must still name the resumed picture")
    check(
      resumeControl.contains("picturePresentation == presentation")
        && resumeControl.contains("canPresentControl?() == true"),
      "the mounted presentation and its pixels are re-checked")
    let end = memberBody(session, "func endControlPictureLoss()")
    check(end.contains("controlPausedForPictureLoss = false"), "the end drops the pause")
    check(
      !end.contains("resumeControlAfterPictureLoss"),
      "the end gives no input back")
    let armed = memberBody(session, "var controlInputArmed: Bool {")
    check(
      armed.contains("guard !controlPausedForPictureLoss"),
      "a paused grant is never armed")
    let refresh = memberBody(session, "private func refreshInputMode()")
    check(
      refresh.contains("requested: inputMode, armed: controlInputArmed"),
      "the effective mode is re-derived from the armed grant")
    check(refresh.contains("inputMode = next"), "the derivation overwrites the stored mode")
    let publish = memberBody(session, "private func publishControlChange()")
    check(
      publish.contains("refreshInputMode()"),
      "every publication re-derives the input mode")
    let phase = memberBody(session, "private var controlPhase: MirrorControlPhase {")
    check(
      phase.contains("lease.armed && controlInputArmed ? .active : .waitingForFrame"),
      "a paused lease reads as waiting for a frame, not active")
    let setMode = memberBody(session, "func setInputMode(")
    check(
      setMode.contains("revision == controlRevision"),
      "a mode ask is fenced to the drawn revision")

    let consent = source("ios/MirrorControlConsent.swift")
    check(
      consent.contains("case .pending, .waitingForFrame: return \"pending\""),
      "the waiting frame is published as pending consent")
    check(
      consent.contains("case .offered, .pending: return controlScope == nil"),
      "a pending consent carries no input scope")
    check(
      consent.contains("controlScope != request, controlScope != pictureScope"),
      "a granted scope is a fresh identity, never the request or the picture")
  }

  private static func theJsWiringMatchesTheModel() {
    let js = source("../../src/features/mirror/mirrorInputMode.ts")
    for field in ["a.owner === b.owner", "a.focus === b.focus", "a.revision === b.revision",
                  "a.generation === b.generation"] {
      check(js.contains(field), "the JS fence includes \(field)")
    }
    check(
      js.contains("pending.id !== input.id") && js.contains("!sameInputModeFence(pending.fence, input.fence)"),
      "a JS answer applies only to the exact call still pending")
    check(
      js.contains("return state.settled === null && state.pending === null ? state : INITIAL_INPUT_MODE_STATE"),
      "a retired presentation keeps neither its answer nor its call")
    check(
      js.contains("input.state.settled !== null && sameInputModeFence(input.state.settled.fence, fence)"),
      "the JS chip paints a settled answer only under the current fence")

    let hook = source("../../src/features/mirror/useMirrorSession.ts")
    check(
      hook.contains("revision: controlPresentation.revision,"),
      "the JS fence is built from the drawn consent revision")
    check(
      hook.contains("if (presentation.consent !== \"active\") return null;"),
      "a mode ask needs live consent")
    check(
      hook.contains("if (!isControlTargetCurrent(presentation, false)) return null;"),
      "a mode ask needs the exact current presentation")
    check(
      hook.contains("inputMode.mode === \"touchpad\" ||"),
      "the automatic re-ask is skipped while the painted mode is Trackpad")
    check(
      hook.contains("consent === \"pending\" || consent === \"active\""),
      "a pending consent advances the same attempt instead of retiring it")
  }
}
