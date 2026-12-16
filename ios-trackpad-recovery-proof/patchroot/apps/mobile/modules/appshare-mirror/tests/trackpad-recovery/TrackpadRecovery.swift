// Offline, portable proof that the real MirrorSession keeps the same control
// revision across a bounded picture loss and re-applies the chosen Trackpad on
// recovery. It opens nothing: no device, socket, shell or user data.
//
// This is NOT a run-probes.sh probe. It is appended to a disposable compile
// copy of the real MirrorSession.swift because the state it seeds (link,
// window list, lease, presentation) is private to that file:
//
//   bash apps/mobile/modules/appshare-mirror/tests/trackpad-recovery/regression.sh
//
// The fixture supplies stand-ins for the two types that cannot build offline
// on macOS (AppShareMirrorView from ExpoModulesCore/UIKit and HomeRouteGate
// from AppShareNetwork), installs an approved full-display lease, selects
// Trackpad, pauses for picture loss, and resumes the exact owner/grant. Every
// check calls the session's own lease, pause, resume, revision and mode code;
// there is no source-text audit and no fixture value is user data.
//
// What only a device can prove (UIKit delivering the screenshot notification,
// a real keyframe redrawing the resumed picture, rendered gestures) is not
// claimed here.

final class HomeRouteGate {
  struct Token {}
  static let shared = HomeRouteGate()
  func acquireMirror() -> Token? { fatalError() }
  func release(_ token: Token) { fatalError() }
}

@MainActor final class AppShareMirrorView {
  enum ShareTarget { case window, screen }
  func inputModeChanged() {}
  func clearControlInput() {}
  func setControlKeyboard(_ visible: Bool) -> Bool { false }
  func tapHIDKey(_ usage: UInt32, modifiers: UInt32) -> Bool { false }
}

@MainActor final class TestLink: MirrorLink {
  func send(kind: MirrorWireKind, payload: Data?, commit: @escaping MirrorWriteCommit) async throws {
    _ = commit {}
  }
  func close() async {}
}

@main extension MirrorSession {
  static func main() async throws {
    let s = MirrorSession()
    let host = AppShareMirrorView()
    let focus = MirrorRouteFocus(macId: "fixture")
    let display = UUID().uuidString.lowercased()
    let request = UUID().uuidString.lowercased()
    let generation = UUID().uuidString.lowercased()
    let scope = UUID().uuidString.lowercased()
    let picture = PictureGrant(owner: s.ownerEpoch, generation: 1,
      scope: UUID().uuidString.lowercased(), display: display)
    let json = """
    {"macName":"fixture","active":{"desktop":{}},"windows":[],"scopedWindow":true,
      "viewerModes":{"generation":"\(generation)","active":"mirror","offered":["mirror"],
        "mirror":{"display":"\(display)","displays":[{"id":"\(display)","name":"test"}],
          "canControl":true,"pictureScope":"\(picture.scope)","controlScope":"\(scope)",
          "controlConsent":{"version":1,"phase":"granted","request":"\(request)"}}}}
    """
    s.windowList = try JSONDecoder().decode(MirrorWindowList.self, from: Data(json.utf8))
    s.link = TestLink()
    s.connection = .connected(macId: focus.macId, macName: "fixture", route: "test")
    s.registrationFocus = focus
    s.controlFocus = focus
    s.controlIsAppActive = { true }
    s.liveViewHost = host
    s.viewCallbackOwner = UUID()
    s.picturePresentation = s.viewCallbackOwner
    s.runningPicture = picture
    s.canPresentControl = { true }
    precondition(s.installAdmissionSource { 2 })
    s.controlLease = MirrorControlLease(request: request, display: display, picture: picture,
      controlScope: scope, pendingGeneration: UUID().uuidString.lowercased(),
      grantedGeneration: generation, fence: 2, epoch: s.controlEpoch,
      focusId: focus.id, presentation: s.viewCallbackOwner)
    s.publishControlChange()
    s.armControl(if: picture, sequence: 1)
    precondition(!s.controlInputArmed && s.inputMode == .directTouch, "no arm before the fence")
    s.armControl(if: picture, sequence: 2)
    precondition(s.controlInputArmed, "the lease arms after the fence")

    let revision = s.sources.controlRevision!
    let answer = try s.setInputMode(
      owner: s.ownerToken!, focus: focus, mode: "touchpad", revision: revision)
    precondition(answer["mode"] as? String == "touchpad" && s.inputMode == .touchpad,
                 "Trackpad is selected under the armed grant")

    s.pauseControlForPictureLoss(owner: picture.owner)
    precondition(!s.controlInputArmed, "the pause disarms input")
    precondition(s.inputMode == .directTouch, "the pause drops the effective Trackpad")
    precondition(s.sources.controlState == "pending", "the pause reads pending")
    precondition(s.sources.controlRevision == revision, "the pause keeps the revision")

    precondition(!s.resumeControlAfterPictureLoss(owner: picture.owner + 1, grant: picture),
                 "a stale owner cannot resume")
    precondition(!s.controlInputArmed && s.inputMode == .directTouch,
                 "the refused resume hands back no input")

    precondition(s.resumeControlAfterPictureLoss(owner: picture.owner, grant: picture),
                 "the exact owner and grant resume")
    precondition(s.controlInputArmed, "input is armed again")
    precondition(s.sources.controlState == "active", "the resumed consent is active")
    precondition(s.sources.controlRevision == revision, "recovery keeps the same revision")
    precondition(s.inputMode == .touchpad, "recovery re-applies the chosen Trackpad")

    s.pauseControlForPictureLoss(owner: picture.owner)
    _ = try s.setInputMode(
      owner: s.ownerToken!, focus: focus, mode: "directTouch", revision: revision)
    precondition(s.resumeControlAfterPictureLoss(owner: picture.owner, grant: picture))
    precondition(s.inputMode == .directTouch, "a new selection is not overridden by recovery")

    print("PASS same-revision Trackpad recovery on the real MirrorSession")
  }
}
