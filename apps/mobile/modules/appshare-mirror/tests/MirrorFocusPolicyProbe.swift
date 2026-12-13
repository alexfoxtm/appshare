import Foundation

// Offline seam probe for MirrorFocusPolicy and the permission-gated
// MirrorFocusEventAdapter. No view, session, socket or user data:
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorFocusPolicy.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorFocusPolicyProbe.swift \
//     -o /tmp/MirrorFocusPolicyProbe && /tmp/MirrorFocusPolicyProbe

/// The permission seam a test can drive. Production binds the same protocol
/// to the session's armed control lease and route focus.
private final class ProbePermission: MirrorFocusPermission {
  var allowed = true
  func permitsFocusKeyboard(session: String) -> Bool { allowed }
}

private final class Probe {
  private(set) var checks = 0

  func check(_ condition: Bool, _ message: @autoclosure () -> String = "") {
    precondition(condition, message())
    checks += 1
  }

  func event(
    _ session: String, _ generation: UInt64, _ kind: MirrorFocusKind
  ) -> MirrorFocusEvent {
    MirrorFocusEvent(session: session, generation: generation, kind: kind)
  }

  func run() {
    editableShowsAndRepeats()
    notEditableAndUnknown()
    manualHideSuppression()
    staleAndForeign()
    blurAndDisconnect()
    sessionLifetime()
    permissionGate()
    noFieldContent()
  }

  private func editableShowsAndRepeats() {
    let s1 = "session-1"
    var policy = MirrorFocusPolicy()
    check(policy.connect(session: s1) == .none)
    check(policy.apply(event(s1, 1, .editable)) == .showKeyboard)
    check(policy.keyboardVisible)
    check(policy.apply(event(s1, 1, .editable)) == .none, "a repeat must not show twice")
    check(policy.keyboardVisible)
    check(policy.apply(event(s1, 2, .editable)) == .none, "already visible")
    check(policy.keyboardVisible)
  }

  private func notEditableAndUnknown() {
    let s1 = "session-1"
    var policy = MirrorFocusPolicy()
    policy.connect(session: s1)
    check(policy.apply(event(s1, 1, .notEditable)) == .none)
    check(!policy.keyboardVisible)
    check(policy.apply(event(s1, 2, .unknown)) == .none)
    check(!policy.keyboardVisible)
    check(policy.apply(event(s1, 3, .editable)) == .showKeyboard)
    check(policy.apply(event(s1, 3, .notEditable)) == .hideKeyboard)
    check(!policy.keyboardVisible)
    check(policy.apply(event(s1, 4, .editable)) == .showKeyboard)
    check(policy.apply(event(s1, 4, .unknown)) == .none, "unknown never closes an editor")
    check(policy.keyboardVisible)
    check(policy.apply(event(s1, 4, .notEditable)) == .hideKeyboard)
  }

  private func manualHideSuppression() {
    let s1 = "session-1"
    var policy = MirrorFocusPolicy()
    policy.connect(session: s1)
    check(policy.apply(event(s1, 1, .editable)) == .showKeyboard)
    check(policy.manualHide() == .hideKeyboard)
    check(policy.suppressed)
    check(policy.apply(event(s1, 1, .editable)) == .none, "same generation stays hidden")
    check(policy.apply(event(s1, 1, .editable)) == .none)
    check(!policy.keyboardVisible)
    check(policy.apply(event(s1, 2, .editable)) == .showKeyboard, "a new focus clears Hide")
    check(!policy.suppressed)
    check(policy.manualHide() == .hideKeyboard)
    check(policy.manualHide() == .none)
    check(policy.apply(event(s1, 2, .editable)) == .none)
  }

  private func staleAndForeign() {
    let s1 = "session-1"
    let s2 = "session-2"
    var policy = MirrorFocusPolicy()
    policy.connect(session: s1)
    check(policy.apply(event(s1, 2, .editable)) == .showKeyboard)
    check(policy.apply(event(s1, 1, .editable)) == .none, "stale generation")
    check(policy.keyboardVisible)
    policy.manualHide()
    check(policy.apply(event(s1, 1, .editable)) == .none, "stale cannot reopen")
    check(policy.suppressed)
    check(policy.apply(event(s2, 3, .editable)) == .none, "another session")
    check(policy.session == s1)
    check(!policy.keyboardVisible)
  }

  private func blurAndDisconnect() {
    let s1 = "session-1"
    let s2 = "session-2"
    var policy = MirrorFocusPolicy()
    policy.connect(session: s1)
    check(policy.apply(event(s1, 1, .editable)) == .showKeyboard)
    check(policy.blur(session: s1) == .hideKeyboard)
    check(!policy.keyboardVisible)
    check(policy.apply(event(s1, 1, .editable)) == .none, "a blurred generation never reopens")
    check(policy.apply(event(s1, 2, .editable)) == .showKeyboard)
    check(policy.blur(session: s2) == .none, "another session's blur")
    check(policy.keyboardVisible)
    check(policy.disconnect(session: s1) == .hideKeyboard)
    check(policy.session == nil)
    check(policy.apply(event(s1, 3, .editable)) == .none, "disconnected session")
    check(!policy.keyboardVisible)
  }

  private func sessionLifetime() {
    let s1 = "session-1"
    let s2 = "session-2"
    var policy = MirrorFocusPolicy()
    policy.connect(session: s1)
    check(policy.apply(event(s1, 1, .editable)) == .showKeyboard)
    check(policy.connect(session: s2) == .hideKeyboard, "switching session hides")
    check(policy.session == s2)
    check(policy.generation == 0)
    check(policy.apply(event(s1, 2, .editable)) == .none, "old session ignored")
    check(policy.apply(event(s2, 1, .editable)) == .showKeyboard)
  }

  private func permissionGate() {
    let s1 = "session-1"
    let s2 = "session-2"
    let gate = ProbePermission()
    gate.allowed = false
    var adapter = MirrorFocusEventAdapter(permission: gate)
    adapter.connect(session: s1)
    check(adapter.receive(event(s1, 1, .editable)) == .none, "no grant, no keyboard")
    check(!adapter.keyboardVisible)

    gate.allowed = true
    check(adapter.receive(event(s1, 1, .editable)) == .showKeyboard, "repeat opens once permitted")
    check(adapter.keyboardVisible)

    gate.allowed = false
    check(adapter.permissionChanged(session: s1) == .hideKeyboard, "revoked grant hides")
    check(!adapter.keyboardVisible)
    check(adapter.receive(event(s1, 1, .editable)) == .none)
    gate.allowed = true
    check(adapter.permissionChanged(session: s1) == .none, "a restored grant opens nothing alone")
    check(!adapter.keyboardVisible)
    check(adapter.receive(event(s1, 1, .editable)) == .showKeyboard)

    check(adapter.manualHide() == .hideKeyboard)
    gate.allowed = false
    gate.allowed = true
    check(adapter.receive(event(s1, 1, .editable)) == .none, "manual Hide survives the grant")
    check(adapter.receive(event(s1, 2, .editable)) == .showKeyboard)

    gate.allowed = false
    check(adapter.receive(event(s2, 1, .editable)) == .none)
    check(adapter.keyboardVisible, "a foreign event cannot hide the current keyboard")
    check(adapter.receive(event(s1, 2, .editable)) == .hideKeyboard, "unauthorized repeat hides")
    check(!adapter.keyboardVisible)
    gate.allowed = true
    check(adapter.receive(event(s1, 2, .editable)) == .showKeyboard)

    gate.allowed = false
    check(
      adapter.receive(event(s1, 2, .notEditable)) == .hideKeyboard,
      "an unauthorized non-editable focus still reports the hide")
    check(!adapter.keyboardVisible)
    gate.allowed = true
    check(
      adapter.receive(event(s1, 2, .editable)) == .showKeyboard,
      "a same-generation correction may show again")
  }

  private func noFieldContent() {
    let event = MirrorFocusEvent(session: "session-1", generation: 1, kind: .editable)
    let eventLabels = Mirror(reflecting: event).children.compactMap(\.label)
    check(eventLabels == ["session", "generation", "kind"], "event shape: \(eventLabels)")
    let policyLabels = Mirror(reflecting: MirrorFocusPolicy()).children.compactMap(\.label)
    check(
      policyLabels == ["session", "generation", "kind", "suppressed", "keyboardVisible"],
      "policy shape: \(policyLabels)")
    let forbidden = ["content", "text", "field"]
    check(!eventLabels.contains { label in
      forbidden.contains { label.lowercased().contains($0) }
    })
    check(!policyLabels.contains { label in
      forbidden.contains { label.lowercased().contains($0) }
    })
  }
}

@main
struct MirrorFocusPolicyProbe {
  static func main() {
    let probe = Probe()
    probe.run()
    print("FOCUS POLICY PROBE: \(probe.checks) assertions passed")
  }
}
