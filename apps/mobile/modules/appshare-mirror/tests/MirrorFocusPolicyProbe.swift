import Foundation

// Offline seam probe for MirrorFocusPolicy and the permission-gated
// MirrorFocusEventAdapter. No view, session, socket or user data:
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorFocusPolicy.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorFocusPolicyProbe.swift \
//     -o /tmp/MirrorFocusPolicyProbe && /tmp/MirrorFocusPolicyProbe

/// The permission seam a test can drive. Production binds the same protocol
/// to the session's armed control lease and route focus.
private final class ProbePermission: MirrorFocusPermission {
  var permitted = true
  func permitsFocusKeyboard(scope: MirrorFocusScope) -> Bool { permitted }
}

/// A synthetic mounted mirror surface: one adapter, one permission gate, one
/// mounted scope. It models the calls the real view would make, with no UIKit.
private final class MountedMirror {
  let permission = ProbePermission()
  private(set) var scope: MirrorFocusScope
  private(set) var adapter: MirrorFocusEventAdapter
  private(set) var log: [MirrorFocusDecision] = []

  init(scope: MirrorFocusScope) {
    self.scope = scope
    adapter = MirrorFocusEventAdapter(permission: permission)
    record(adapter.mount(scope: scope))
  }

  var keyboardVisible: Bool { adapter.keyboardVisible }
  var hideScope: MirrorHideScope { adapter.policy.hideScope }
  var editor: String? { adapter.policy.editor }
  var kind: MirrorFocusKind? { adapter.policy.kind }

  func focus(_ sequence: UInt64, _ editor: String?, _ kind: MirrorFocusKind = .editable) {
    record(
      adapter.receive(
        MirrorFocusEvent(scope: scope, sequence: sequence, editor: editor, kind: kind)))
  }

  func foreignFocus(_ foreign: MirrorFocusScope, _ sequence: UInt64, _ editor: String?) {
    record(
      adapter.receive(
        MirrorFocusEvent(scope: foreign, sequence: sequence, editor: editor, kind: .editable)))
  }

  func hide() { record(adapter.manualHide()) }
  func show() { record(adapter.explicitShow()) }
  func blur() { record(adapter.blur()) }

  func revoke() {
    permission.permitted = false
    record(adapter.permissionChanged())
  }

  @discardableResult
  func permissionChanged() -> MirrorFocusDecision {
    let decision = adapter.permissionChanged()
    record(decision)
    return decision
  }

  func grant() { permission.permitted = true }

  func changeScope(_ next: MirrorFocusScope) {
    record(adapter.unmount())
    scope = next
    record(adapter.mount(scope: next))
  }

  func unmount() {
    record(adapter.unmount())
  }

  private func record(_ decision: MirrorFocusDecision) {
    log.append(decision)
  }
}

private final class Probe {
  private(set) var checks = 0

  func check(_ condition: Bool, _ message: @autoclosure () -> String = "") {
    precondition(condition, message())
    checks += 1
  }

  func event(
    _ scope: MirrorFocusScope, _ sequence: UInt64, _ editor: String?,
    _ kind: MirrorFocusKind = .editable
  ) -> MirrorFocusEvent {
    MirrorFocusEvent(scope: scope, sequence: sequence, editor: editor, kind: kind)
  }

  func run() {
    editableShowsAndRepeats()
    notEditableAndUnknown()
    manualHideBoundToEditor()
    unresolvedHideWithoutIdentity()
    staleAndForeign()
    staleEventCannotClearBoundHide()
    unknownPreservesOrderingWatermark()
    blurAndReentry()
    scopeLifetime()
    mountedRepeatTapKeepsHide()
    mountedDifferentFieldClearsHide()
    mountedRevokeDismisses()
    mountedRestoredGrantNeverOpensWithoutHide()
    mountedSessionChangeResets()
    mountedNoIdentityKeepsHide()
    mountedExplicitShow()
    mountedNilIdentityNeverRebindsHide()
    mountedConflictingRepeatIsIgnored()
    mountedDeniedEventKeepsHideAndEditor()
    mountedUnauthorizedEventCannotClearHide()
    mountedUnknownNeverClearsHide()
    mountedUnknownNilResetsConfirmedEditor()
    mountedUnmountIsolatesEvents()
    noFieldContent()
  }

  private func editableShowsAndRepeats() {
    let s1 = MirrorFocusScope(session: "session-1", lease: "lease-1")
    var policy = MirrorFocusPolicy()
    check(policy.connect(scope: s1) == .none)
    check(policy.apply(event(s1, 1, "editor-A")) == .showKeyboard)
    check(policy.keyboardVisible)
    check(
      policy.apply(event(s1, 2, "editor-A")) == .none,
      "a bigger sequence for the same editor is a repeat")
    check(policy.keyboardVisible)
    check(policy.apply(event(s1, 2, "editor-A")) == .none, "an equal sequence changes nothing")
    check(policy.apply(event(s1, 3, "editor-A")) == .none)
    check(policy.sequence == 3)
  }

  private func notEditableAndUnknown() {
    let s1 = MirrorFocusScope(session: "session-1", lease: "lease-1")
    var policy = MirrorFocusPolicy()
    policy.connect(scope: s1)
    check(policy.apply(event(s1, 1, "editor-A", .notEditable)) == .none)
    check(!policy.keyboardVisible)
    check(policy.apply(event(s1, 2, "editor-A", .unknown)) == .none)
    check(!policy.keyboardVisible)
    check(policy.apply(event(s1, 3, "editor-A")) == .showKeyboard)
    check(policy.apply(event(s1, 4, "editor-A", .unknown)) == .none, "unknown never closes")
    check(policy.keyboardVisible)
    check(policy.apply(event(s1, 5, "editor-A", .notEditable)) == .hideKeyboard)
    check(!policy.keyboardVisible)
    check(
      policy.apply(event(s1, 5, "editor-A")) == .none,
      "an equal replay cannot reopen")
    check(policy.apply(event(s1, 6, "editor-A")) == .showKeyboard, "re-entry")
  }

  private func manualHideBoundToEditor() {
    let s1 = MirrorFocusScope(session: "session-1", lease: "lease-1")
    var policy = MirrorFocusPolicy()
    policy.connect(scope: s1)
    check(policy.apply(event(s1, 1, "editor-A")) == .showKeyboard)
    check(policy.manualHide() == .hideKeyboard)
    check(policy.hideScope == .editor("editor-A"))
    check(policy.apply(event(s1, 2, "editor-A")) == .none, "same editor, bigger sequence")
    check(policy.apply(event(s1, 3, "editor-A")) == .none)
    check(!policy.keyboardVisible)
    check(policy.apply(event(s1, 4, "editor-B")) == .showKeyboard, "different editor clears")
    check(policy.hideScope == .none)
    check(policy.keyboardVisible)
    check(policy.manualHide() == .hideKeyboard)
    check(policy.apply(event(s1, 5, "editor-B")) == .none)
    check(policy.apply(event(s1, 6, "editor-A")) == .showKeyboard)
  }

  private func unresolvedHideWithoutIdentity() {
    let s1 = MirrorFocusScope(session: "session-1", lease: "lease-1")
    var policy = MirrorFocusPolicy()
    policy.connect(scope: s1)
    check(policy.manualHide() == .none)
    check(policy.hideScope == .unresolved)
    check(policy.apply(event(s1, 1, "editor-A")) == .none, "no identity keeps Hide")
    check(policy.apply(event(s1, 2, "editor-A")) == .none)
    check(!policy.keyboardVisible)
    check(policy.explicitShow() == .showKeyboard, "explicit Show clears")
    check(policy.hideScope == .none)

    var noHide = MirrorFocusPolicy()
    noHide.connect(scope: s1)
    check(
      noHide.apply(event(s1, 1, nil)) == .showKeyboard,
      "no identity opens only when no Hide is active")
  }

  private func staleAndForeign() {
    let s1 = MirrorFocusScope(session: "session-1", lease: "lease-1")
    let s2 = MirrorFocusScope(session: "session-2", lease: "lease-2")
    let s1b = MirrorFocusScope(session: "session-1", lease: "lease-2")
    var policy = MirrorFocusPolicy()
    policy.connect(scope: s1)
    check(policy.apply(event(s1, 2, "editor-A")) == .showKeyboard)
    check(policy.apply(event(s1, 1, "editor-A")) == .none, "stale sequence")
    check(policy.apply(event(s1, 1, "editor-B")) == .none, "stale even for another editor")
    check(policy.apply(event(s1, 2, "editor-B")) == .none, "conflicting equal sequence")
    check(policy.editor == "editor-A")
    check(policy.keyboardVisible)
    check(policy.apply(event(s2, 3, "editor-B")) == .none, "another session")
    check(policy.apply(event(s1b, 3, "editor-B")) == .none, "another lease")
    check(policy.scope == s1)
    check(policy.keyboardVisible)
  }

  /// Hide bound to A, then a stale event from B: ordering alone must reject
  /// it, before its different identity could clear Hide or show.
  private func staleEventCannotClearBoundHide() {
    let s1 = MirrorFocusScope(session: "session-1", lease: "lease-1")
    var policy = MirrorFocusPolicy()
    policy.connect(scope: s1)
    check(policy.apply(event(s1, 2, "editor-A")) == .showKeyboard)
    check(policy.manualHide() == .hideKeyboard)
    check(policy.hideScope == .editor("editor-A"))
    check(policy.apply(event(s1, 1, "editor-B")) == .none, "stale event from another editor")
    check(policy.hideScope == .editor("editor-A"), "stale event cannot clear Hide")
    check(policy.editor == "editor-A", "stale event cannot replace the editor")
    check(!policy.keyboardVisible, "stale event cannot show")
  }

  /// An unknown report is an accepted event: it advances the ordering
  /// watermark, so an older event after it is still stale.
  private func unknownPreservesOrderingWatermark() {
    let s1 = MirrorFocusScope(session: "session-1", lease: "lease-1")
    var policy = MirrorFocusPolicy()
    policy.connect(scope: s1)
    check(policy.apply(event(s1, 5, "editor-A", .unknown)) == .none)
    check(policy.sequence == 5, "unknown keeps the watermark")
    check(
      policy.apply(event(s1, 1, "editor-B")) == .none,
      "an older event after unknown is stale")
    check(!policy.keyboardVisible)
    check(policy.editor == nil)

    check(policy.apply(event(s1, 6, "editor-B")) == .showKeyboard)
    check(policy.manualHide() == .hideKeyboard)
    check(policy.apply(event(s1, 7, "editor-B", .unknown)) == .none)
    check(
      policy.apply(event(s1, 2, "editor-C")) == .none,
      "a stale event after unknown cannot clear Hide")
    check(policy.hideScope == .editor("editor-B"))
    check(!policy.keyboardVisible)
  }

  private func blurAndReentry() {
    let s1 = MirrorFocusScope(session: "session-1", lease: "lease-1")
    let s2 = MirrorFocusScope(session: "session-2", lease: "lease-2")
    var policy = MirrorFocusPolicy()
    policy.connect(scope: s1)
    check(policy.apply(event(s1, 1, "editor-A")) == .showKeyboard)
    check(policy.blur(scope: s2) == .none, "another scope's blur")
    check(policy.keyboardVisible)
    check(policy.blur(scope: s1) == .hideKeyboard)
    check(!policy.keyboardVisible)
    check(policy.apply(event(s1, 1, "editor-A")) == .none, "an equal replay cannot reopen")
    check(policy.apply(event(s1, 2, "editor-A")) == .showKeyboard, "re-entry")
  }

  private func scopeLifetime() {
    let s1 = MirrorFocusScope(session: "session-1", lease: "lease-1")
    let s1b = MirrorFocusScope(session: "session-1", lease: "lease-2")
    var policy = MirrorFocusPolicy()
    policy.connect(scope: s1)
    check(policy.apply(event(s1, 1, "editor-A")) == .showKeyboard)
    check(policy.connect(scope: s1b) == .hideKeyboard, "a lease change hides")
    check(policy.sequence == nil)
    check(policy.apply(event(s1, 2, "editor-A")) == .none, "old scope ignored")
    check(policy.apply(event(s1b, 1, "editor-A")) == .showKeyboard)
    check(policy.teardown(scope: s1) == .none, "another scope's teardown")
    check(policy.isMounted)
    check(policy.teardown(scope: s1b) == .hideKeyboard)
    check(!policy.isMounted)
    check(policy.teardown() == .none)
  }

  private func mountedRepeatTapKeepsHide() {
    let s1 = MirrorFocusScope(session: "session-1", lease: "lease-1")
    let mounted = MountedMirror(scope: s1)
    mounted.focus(1, "editor-A")
    check(mounted.keyboardVisible)
    mounted.hide()
    check(!mounted.keyboardVisible)
    check(mounted.hideScope == .editor("editor-A"))
    mounted.focus(2, "editor-A")
    mounted.focus(3, "editor-A")
    check(!mounted.keyboardVisible, "a re-published editor never clears Hide")
    check(
      mounted.log == [.none, .showKeyboard, .hideKeyboard, .none, .none],
      "mounted repeat log: \(mounted.log)")
  }

  private func mountedDifferentFieldClearsHide() {
    let s1 = MirrorFocusScope(session: "session-1", lease: "lease-1")
    let mounted = MountedMirror(scope: s1)
    mounted.focus(1, "editor-A")
    mounted.hide()
    mounted.focus(2, "editor-B")
    check(mounted.keyboardVisible, "a genuinely different field clears Hide")
    check(mounted.hideScope == .none)
  }

  private func mountedRevokeDismisses() {
    let s1 = MirrorFocusScope(session: "session-1", lease: "lease-1")
    let mounted = MountedMirror(scope: s1)
    mounted.focus(1, "editor-A")
    check(mounted.keyboardVisible)
    mounted.revoke()
    check(!mounted.keyboardVisible, "revoke dismisses")
    mounted.focus(2, "editor-A")
    check(!mounted.keyboardVisible, "no keyboard without the grant")
    mounted.grant()
    mounted.focus(2, "editor-A")
    check(!mounted.keyboardVisible, "the denied sequence is watermarked")
    mounted.focus(3, "editor-A")
    check(mounted.keyboardVisible)

    mounted.hide()
    mounted.revoke()
    check(mounted.hideScope == .editor("editor-A"), "revoke keeps the editor and Hide")
    mounted.grant()
    check(
      mounted.permissionChanged() == .none,
      "a restored grant opens nothing by itself")
    check(!mounted.keyboardVisible)
    mounted.focus(4, "editor-A")
    check(!mounted.keyboardVisible, "same editor keeps Hide")
    mounted.show()
    check(mounted.keyboardVisible, "explicit Show clears Hide")
  }

  /// A restored grant is not a focus report: with no Hide it must not open
  /// either.
  private func mountedRestoredGrantNeverOpensWithoutHide() {
    let s1 = MirrorFocusScope(session: "session-1", lease: "lease-1")
    let mounted = MountedMirror(scope: s1)
    mounted.focus(1, "editor-A")
    check(mounted.keyboardVisible)
    mounted.revoke()
    check(!mounted.keyboardVisible)
    check(mounted.hideScope == .none)
    mounted.grant()
    check(
      mounted.permissionChanged() == .none,
      "a restored grant opens nothing by itself without a Hide")
    check(!mounted.keyboardVisible)
  }

  private func mountedSessionChangeResets() {
    let s1 = MirrorFocusScope(session: "session-1", lease: "lease-1")
    let s2 = MirrorFocusScope(session: "session-2", lease: "lease-2")
    let mounted = MountedMirror(scope: s1)
    mounted.focus(1, "editor-A")
    check(mounted.keyboardVisible)
    mounted.changeScope(s2)
    check(!mounted.keyboardVisible, "a session change hides")
    mounted.foreignFocus(s1, 2, "editor-A")
    check(!mounted.keyboardVisible, "foreign events are ignored")
    mounted.focus(1, "editor-B")
    check(mounted.keyboardVisible)
  }

  private func mountedNoIdentityKeepsHide() {
    let s1 = MirrorFocusScope(session: "session-1", lease: "lease-1")
    let mounted = MountedMirror(scope: s1)
    mounted.focus(1, "editor-A")
    mounted.hide()
    mounted.focus(2, nil)
    mounted.focus(3, nil)
    check(!mounted.keyboardVisible, "no identity keeps Hide")
    mounted.blur()
    mounted.focus(4, "editor-A")
    check(mounted.keyboardVisible, "re-entry after blur")
  }

  private func mountedExplicitShow() {
    let s1 = MirrorFocusScope(session: "session-1", lease: "lease-1")
    let mounted = MountedMirror(scope: s1)
    mounted.focus(1, "editor-A")
    mounted.hide()
    mounted.show()
    check(mounted.keyboardVisible)
    mounted.hide()
    mounted.revoke()
    mounted.show()
    check(!mounted.keyboardVisible, "explicit Show still needs the grant")
    mounted.grant()
    mounted.show()
    check(mounted.keyboardVisible)
  }

  /// Known A, then an editable report with no identity: Hide must not bind to
  /// A, and a later discovery of B is not a confirmed change.
  private func mountedNilIdentityNeverRebindsHide() {
    let s1 = MirrorFocusScope(session: "session-1", lease: "lease-1")
    let mounted = MountedMirror(scope: s1)
    mounted.focus(1, "editor-A")
    mounted.hide()
    check(mounted.hideScope == .editor("editor-A"))
    mounted.focus(2, nil)
    check(mounted.hideScope == .unresolved, "a nil identity must not rebind Hide to A")
    check(mounted.editor == nil)
    mounted.focus(3, "editor-B")
    check(!mounted.keyboardVisible, "B for a previously-undefined editor is not a change")
    check(mounted.hideScope == .unresolved)
    mounted.show()
    check(mounted.keyboardVisible)

    // The same edge without an earlier Hide: Hide taken after the nil report
    // must be unresolved, not bound to the old A.
    mounted.blur()
    mounted.focus(4, "editor-A")
    mounted.focus(5, nil)
    mounted.hide()
    check(mounted.hideScope == .unresolved, "Hide after a nil report is unresolved")
  }

  /// An equal sequence is a repeat: conflicting content changes nothing.
  private func mountedConflictingRepeatIsIgnored() {
    let s1 = MirrorFocusScope(session: "session-1", lease: "lease-1")
    let mounted = MountedMirror(scope: s1)
    mounted.focus(1, "editor-A")
    mounted.hide()
    mounted.focus(1, "editor-B")
    check(mounted.hideScope == .editor("editor-A"), "the repeat's B is ignored")
    check(mounted.editor == "editor-A")
    check(!mounted.keyboardVisible)
    mounted.focus(2, "editor-B")
    check(mounted.keyboardVisible)

    mounted.focus(2, "editor-B", .notEditable)
    check(mounted.keyboardVisible, "a conflicting kind at the same sequence is ignored")
    check(mounted.kind == .editable)
  }

  /// A denied event may only advance the replay watermark: its claimed editor
  /// or kind never changes state, and it cannot be replayed to open later.
  private func mountedDeniedEventKeepsHideAndEditor() {
    let s1 = MirrorFocusScope(session: "session-1", lease: "lease-1")
    let mounted = MountedMirror(scope: s1)
    mounted.focus(1, "editor-A")
    mounted.hide()
    mounted.revoke()
    mounted.focus(2, "editor-B", .notEditable)
    check(mounted.hideScope == .editor("editor-A"), "a denied event cannot change Hide")
    check(mounted.editor == "editor-A", "a denied event cannot change the editor")
    check(mounted.kind == .editable, "a denied event cannot change the kind")
    check(!mounted.keyboardVisible)
    mounted.grant()
    mounted.focus(2, "editor-B")
    check(mounted.hideScope == .editor("editor-A"), "the denied sequence is watermarked")
    check(!mounted.keyboardVisible)
    mounted.focus(3, "editor-B")
    check(mounted.keyboardVisible, "a newer confirmed identity clears Hide")
  }

  /// F1: a lapsed grant without `permissionChanged()`, then an event claiming
  /// B, must not clear the Hide bound to A. When the grant returns, A stays
  /// hidden.
  private func mountedUnauthorizedEventCannotClearHide() {
    let s1 = MirrorFocusScope(session: "session-1", lease: "lease-1")
    let mounted = MountedMirror(scope: s1)
    mounted.focus(1, "editor-A")
    mounted.hide()
    mounted.permission.permitted = false
    mounted.focus(2, "editor-B")
    check(mounted.hideScope == .editor("editor-A"), "an unauthorized event cannot clear Hide")
    check(mounted.editor == "editor-A", "an unauthorized event cannot replace the editor")
    mounted.grant()
    mounted.focus(3, "editor-A")
    check(!mounted.keyboardVisible, "the hidden editor cannot reopen after the grant returns")
    check(mounted.hideScope == .editor("editor-A"))
  }

  /// F5: an unknown editability is not evidence about the editor, so it must
  /// never clear an active Hide.
  private func mountedUnknownNeverClearsHide() {
    let s1 = MirrorFocusScope(session: "session-1", lease: "lease-1")
    let mounted = MountedMirror(scope: s1)
    mounted.focus(1, "editor-A")
    mounted.hide()
    mounted.focus(2, "editor-A", .unknown)
    check(mounted.hideScope == .editor("editor-A"))
    check(!mounted.keyboardVisible)
    mounted.focus(3, "editor-B", .unknown)
    check(mounted.hideScope == .editor("editor-A"), "unknown never clears Hide")
    check(!mounted.keyboardVisible)
    check(mounted.editor == nil, "unknown never installs an unconfirmed editor")
  }

  /// An unknown report with no identity must not keep a confirmed editor for a
  /// later Hide decision, while the Hide itself survives untouched.
  private func mountedUnknownNilResetsConfirmedEditor() {
    let s1 = MirrorFocusScope(session: "session-1", lease: "lease-1")
    let mounted = MountedMirror(scope: s1)
    mounted.focus(1, "editor-A")
    check(mounted.keyboardVisible)
    mounted.focus(2, nil, .unknown)
    check(mounted.keyboardVisible, "unknown never closes the keyboard")
    check(mounted.editor == nil, "unknown + nil must not keep the confirmed editor")

    mounted.hide()
    check(mounted.hideScope == .unresolved, "a later Hide must not rebind to the stale A")
    check(!mounted.keyboardVisible)

    mounted.focus(3, "editor-A")
    check(mounted.hideScope == .unresolved, "B for a previously-undefined editor keeps Hide")
    check(!mounted.keyboardVisible)
    mounted.focus(4, nil, .unknown)
    check(mounted.hideScope == .unresolved, "unknown never removes Hide")

    mounted.show()
    check(mounted.keyboardVisible)
    mounted.focus(5, "editor-B")
    mounted.hide()
    check(mounted.hideScope == .editor("editor-B"))
    mounted.focus(6, nil, .unknown)
    check(mounted.hideScope == .editor("editor-B"), "unknown keeps a bound Hide")
    check(mounted.editor == nil)
    mounted.hide()
    check(mounted.hideScope == .unresolved, "the rebound Hide cannot use the stale B")
  }

  /// F4: after unmount, no event for the old scope may be processed, even
  /// without a remount.
  private func mountedUnmountIsolatesEvents() {
    let s1 = MirrorFocusScope(session: "session-1", lease: "lease-1")
    let mounted = MountedMirror(scope: s1)
    mounted.focus(1, "editor-A")
    check(mounted.keyboardVisible)
    mounted.unmount()
    check(!mounted.keyboardVisible)
    mounted.focus(2, "editor-A")
    check(!mounted.keyboardVisible, "events after unmount are isolated")
    check(mounted.adapter.policy.isMounted == false)
    check(mounted.adapter.policy.sequence == nil)
  }

  private func noFieldContent() {
    let event = MirrorFocusEvent(
      scope: MirrorFocusScope(session: "session-1", lease: "lease-1"),
      sequence: 1, editor: "editor-A", kind: .editable)
    let eventLabels = Mirror(reflecting: event).children.compactMap(\.label)
    check(eventLabels == ["scope", "sequence", "editor", "kind"], "event shape: \(eventLabels)")
    let policyLabels = Mirror(reflecting: MirrorFocusPolicy()).children.compactMap(\.label)
    check(
      policyLabels
        == ["scope", "sequence", "editor", "kind", "hideScope", "keyboardVisible"],
      "policy shape: \(policyLabels)")
    let forbidden = ["content", "text", "geometry", "field"]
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
