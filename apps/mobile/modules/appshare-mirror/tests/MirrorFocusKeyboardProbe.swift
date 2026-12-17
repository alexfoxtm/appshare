import Foundation

// Offline probe for the host focus decoder and the focus keyboard reducer:
// synthetic host messages go through MirrorFocusMessageDecoder into
// MirrorFocusPolicy, and only the resulting IME show/hide intents are
// observed. No view, session, socket or user data:
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorFocusPolicy.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorFocusKeyboard.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorFocusKeyboardProbe.swift \
//     -o /tmp/MirrorFocusKeyboardProbe && /tmp/MirrorFocusKeyboardProbe

/// Mutable state shared with the reducer's closures.
private final class HarnessState {
  var permitted = true
  var intents: [MirrorFocusDecision] = []
}

/// One synthetic mounted surface: a decoder-fed reducer, a probe permission
/// and the IME intents the session would execute.
private final class Harness {
  let scope = MirrorFocusScope(session: "session-1", lease: "lease-1")
  let state = HarnessState()
  let keyboard: MirrorFocusKeyboard
  private let gate = MirrorHostFocusGate(currentEpoch: { 0 })

  init(engaged: Bool = true) {
    let state = self.state
    keyboard = MirrorFocusKeyboard(
      permits: { state.permitted },
      perform: { state.intents.append($0) })
    keyboard.mount(scope: scope)
    gate.mount(keyboard)
    if engaged { engage() }
    state.intents.removeAll()
  }

  /// Engages through the gate, the only path production has.
  func engage() {
    if let subscription = gate.subscription { _ = gate.engage(subscription) }
  }

  var permitted: Bool {
    get { state.permitted }
    set { state.permitted = newValue }
  }

  var intents: [MirrorFocusDecision] { state.intents }

  @discardableResult
  func send(
    _ sequence: UInt64, _ generation: UInt64, _ state: String = "editable",
    scope: String = "session-1"
  ) -> MirrorFocusDecision {
    keyboard.receive([
      "scope": scope, "seq": sequence, "generation": generation, "state": state,
    ])
  }
}

/// The queued-call identity: a subscription names one connection epoch and one
/// mounted scope. The harness reuses real bridges, so engaging is accepted
/// exactly as in production while publishing no IME intent by itself (there is
/// no transport in this layer at all).
private final class GateHarness {
  var epoch = 0
  var intents: [MirrorFocusDecision] = []
  lazy var gate = MirrorHostFocusGate(currentEpoch: { [unowned self] in self.epoch })

  func mount(_ scope: MirrorFocusScope) -> (MirrorHostFocusSubscription, MirrorFocusKeyboard) {
    let keyboard = MirrorFocusKeyboard(
      permits: { true },
      perform: { [weak self] decision in self?.intents.append(decision) })
    keyboard.mount(scope: scope)
    guard let subscription = gate.mount(keyboard) else {
      preconditionFailure("a mounted bridge must mint a subscription")
    }
    return (subscription, keyboard)
  }

  func report(
    _ sequence: UInt64, _ generation: UInt64, state: String = "editable"
  ) -> [String: Any] {
    ["scope": "session-1", "seq": sequence, "generation": generation, "state": state]
  }
}

private final class Probe {
  private(set) var checks = 0

  func check(_ condition: Bool, _ message: @autoclosure () -> String = "") {
    precondition(condition, message())
    checks += 1
  }

  func run() {
    queuedEngageFromPriorConnectionIsRefused()
    engageWithWrongScopeIsRefused()
    lateReportFromPriorConnectionIsDropped()
    retiredSubscriptionCanNeverReturn()
    currentSubscriptionAcceptedButInert()
    editableShowsOnce()
    repeatAfterHideStaysHidden()
    differentFieldClearsHide()
    noGenerationKeepsHide()
    unknownNeverActs()
    staleAndForeignDropped()
    manualHideSuppresses()
    notEditableDismisses()
    blurAndUnmountDismiss()
    permissionGatesShow()
    disengagedIsInert()
    malformedMessages()
    wireShape()
    fieldHintEntryNeedsTheLatestCommittedTap()
    onlyTheLatestTapCanEnter()
    hideShowAndBlurForgetTheTap()
    fieldHintWithoutGrantNeverOpens()
    stopRetiresTheMountedKeyboardAndFreshApprovalEntersOnOneTap()
    print("FOCUS KEYBOARD PROBE: \(checks) assertions passed")
  }

  /// A reconnect advances the epoch and mounts a replacement, here under the
  /// very same scope string. Only the epoch tells the two apart, so a queued
  /// engage minted for the old connection must be refused, never redirected.
  private func queuedEngageFromPriorConnectionIsRefused() {
    let harness = GateHarness()
    let scope = MirrorFocusScope(session: "session-1", lease: "lease-1")
    let (first, firstBridge) = harness.mount(scope)
    check(harness.gate.engage(first))
    check(firstBridge.isEngaged)
    check(harness.intents.isEmpty, "engaging publishes no IME intent")

    harness.epoch = 1
    check(!harness.gate.engage(first), "a reconnect alone refuses the queued engage")
    let (second, secondBridge) = harness.mount(scope)
    check(!harness.gate.engage(first), "a queued engage from the old epoch is refused")
    check(!secondBridge.isEngaged)
    check(harness.gate.engage(second), "the current subscription still engages")
    check(secondBridge.isEngaged)
    check(harness.intents.isEmpty)
  }

  /// A subscription that does not name the mounted session and lease engages
  /// nothing.
  private func engageWithWrongScopeIsRefused() {
    let harness = GateHarness()
    let (current, bridge) = harness.mount(
      MirrorFocusScope(session: "session-1", lease: "lease-1"))
    check(
      !harness.gate.engage(
        MirrorHostFocusSubscription(
          epoch: current.epoch,
          scope: MirrorFocusScope(session: "session-1", lease: "lease-2"))))
    check(
      !harness.gate.engage(
        MirrorHostFocusSubscription(
          epoch: current.epoch,
          scope: MirrorFocusScope(session: "session-2", lease: "lease-1"))))
    check(!bridge.isEngaged)
    check(harness.gate.engage(current))
    check(bridge.isEngaged)
  }

  /// The wire scope names only the session, and a reconnect may reuse it. A
  /// report queued from the prior connection carries that same session string,
  /// so without the subscription epoch it would land on the replacement.
  private func lateReportFromPriorConnectionIsDropped() {
    let harness = GateHarness()
    let (first, firstBridge) = harness.mount(
      MirrorFocusScope(session: "session-1", lease: "lease-1"))
    check(harness.gate.engage(first))
    check(harness.gate.receive(first, harness.report(1, 7)) == .showKeyboard)
    check(firstBridge.keyboardVisible)

    harness.epoch = 1
    let (second, secondBridge) = harness.mount(
      MirrorFocusScope(session: "session-1", lease: "lease-2"))
    check(harness.gate.engage(second))
    check(harness.gate.receive(first, harness.report(2, 7)) == .none)
    check(!secondBridge.keyboardVisible)
    check(
      harness.gate.receive(second, harness.report(2, 7)) == .showKeyboard,
      "the replacement's own report still applies")
    check(secondBridge.keyboardVisible)
  }

  /// Retirement is final: the old subscription can neither engage nor deliver
  /// again, and the gate keeps no bridge to redirect it to.
  private func retiredSubscriptionCanNeverReturn() {
    let harness = GateHarness()
    let (subscription, bridge) = harness.mount(
      MirrorFocusScope(session: "session-1", lease: "lease-1"))
    check(harness.gate.engage(subscription))
    harness.gate.retire()
    check(harness.gate.subscription == nil)
    check(!harness.gate.engage(subscription))
    check(harness.gate.receive(subscription, harness.report(1, 1)) == .none)
    check(!bridge.keyboardVisible)
  }

  /// The exact current subscription is accepted, and accepting it is inert:
  /// it only names a bridge, and no transport or keyboard activation exists in
  /// this layer.
  private func currentSubscriptionAcceptedButInert() {
    let harness = GateHarness()
    let (subscription, bridge) = harness.mount(
      MirrorFocusScope(session: "session-1", lease: "lease-1"))
    check(harness.gate.engage(subscription))
    check(bridge.isEngaged)
    check(harness.intents.isEmpty, "engage publishes no IME intent")
    check(harness.gate.receive(subscription, harness.report(1, 1)) == .showKeyboard)
    check(harness.intents == [.showKeyboard])
  }

  /// The first editable report opens the IME; a re-publication of the same
  /// editor never re-opens it, whatever its sequence.
  private func editableShowsOnce() {
    let harness = Harness()
    check(harness.send(1, 7) == .showKeyboard)
    check(harness.keyboard.keyboardVisible)
    check(harness.send(2, 7) == .none, "same editor, bigger sequence is a repeat")
    check(harness.send(2, 9) == .none, "an equal sequence changes nothing")
    check(harness.send(3, 7) == .none)
    check(harness.intents == [.showKeyboard])
  }

  /// Hide is bound to the editor that was focused: a bigger sequence for it
  /// stays hidden.
  private func repeatAfterHideStaysHidden() {
    let harness = Harness()
    check(harness.send(1, 7) == .showKeyboard)
    harness.keyboard.recordManualHide()
    check(!harness.keyboard.keyboardVisible)
    check(harness.keyboard.suppressed)
    check(harness.send(2, 7) == .none, "a re-published editor never clears Hide")
    check(harness.send(3, 7) == .none)
    check(!harness.keyboard.keyboardVisible)
  }

  private func differentFieldClearsHide() {
    let harness = Harness()
    check(harness.send(1, 7) == .showKeyboard)
    harness.keyboard.recordManualHide()
    check(harness.send(2, 7) == .none)
    check(harness.send(3, 8) == .showKeyboard, "a genuinely different field clears Hide")
    check(!harness.keyboard.suppressed)
    check(harness.keyboard.keyboardVisible)
  }

  /// Generation zero is no identity, not editor zero: it must not rebind Hide
  /// to the previous editor, and a later identity is not a confirmed change.
  private func noGenerationKeepsHide() {
    let harness = Harness()
    check(harness.send(1, 5) == .showKeyboard)
    harness.keyboard.recordManualHide()
    check(harness.send(2, 0) == .none)
    check(harness.keyboard.suppressed)
    check(harness.send(3, 6) == .none, "an identity after a nil report is not a change")
    harness.keyboard.recordExplicitShow()
    check(!harness.keyboard.suppressed)
  }

  /// Unknown never opens, never closes and never clears Hide.
  private func unknownNeverActs() {
    let harness = Harness()
    check(harness.send(1, 5) == .showKeyboard)
    check(harness.send(2, 5, "unknown") == .none, "unknown never closes")
    check(harness.keyboard.keyboardVisible)
    harness.keyboard.recordManualHide()
    check(harness.send(3, 5, "unknown") == .none)
    check(harness.keyboard.suppressed, "unknown never clears Hide")
    check(harness.send(4, 6, "unknown") == .none, "unknown never opens")
    check(!harness.keyboard.keyboardVisible)
  }

  private func staleAndForeignDropped() {
    let harness = Harness()
    check(harness.send(5, 1) == .showKeyboard)
    check(harness.send(4, 2) == .none, "an older sequence is stale")
    check(harness.send(5, 2, scope: "session-2") == .none, "another session is foreign")
    check(harness.keyboard.keyboardVisible)
    check(harness.intents == [.showKeyboard])
  }

  private func manualHideSuppresses() {
    let harness = Harness()
    check(harness.send(1, 1) == .showKeyboard)
    harness.keyboard.recordManualHide()
    check(!harness.keyboard.keyboardVisible)
    check(harness.keyboard.suppressed)
    check(harness.send(2, 1) == .none, "manual Hide survives the same-field repeat")
    harness.keyboard.recordExplicitShow()
    check(!harness.keyboard.suppressed, "explicit Show clears Hide")
  }

  private func notEditableDismisses() {
    let harness = Harness()
    check(harness.send(1, 1) == .showKeyboard)
    check(harness.send(2, 1, "notEditable") == .hideKeyboard)
    check(!harness.keyboard.keyboardVisible)
    check(harness.send(3, 1) == .showKeyboard, "the next editor is a re-entry")
  }

  private func blurAndUnmountDismiss() {
    let harness = Harness()
    check(harness.send(1, 1) == .showKeyboard)
    harness.keyboard.recordBlur()
    check(!harness.keyboard.keyboardVisible)
    check(!harness.keyboard.suppressed)
    check(harness.send(2, 1) == .showKeyboard, "re-entry after blur")
    harness.keyboard.unmount()
    check(!harness.keyboard.keyboardVisible)
    check(harness.send(3, 1) == .none, "events after unmount are isolated")
  }

  /// A denied report advances only the replay watermark: it cannot open, and
  /// its sequence cannot be replayed later.
  private func permissionGatesShow() {
    let harness = Harness()
    harness.permitted = false
    check(harness.send(1, 1) == .none)
    check(!harness.keyboard.keyboardVisible)
    harness.permitted = true
    check(harness.send(1, 1) == .none, "the denied sequence is watermarked")
    check(harness.send(2, 1) == .showKeyboard)
  }

  /// Host focus metadata is a negotiated capability: without it nothing a
  /// host sends can change the keyboard.
  private func disengagedIsInert() {
    let harness = Harness(engaged: false)
    check(harness.send(1, 1) == .none)
    check(!harness.keyboard.keyboardVisible)
    check(harness.keyboard.prepareTap() == nil, "a disengaged keyboard mints no tap")
    harness.keyboard.recordManualHide()
    check(!harness.keyboard.suppressed)
    harness.engage()
    check(harness.send(1, 1) == .showKeyboard)
  }

  private func malformedMessages() {
    let harness = Harness()
    check(harness.keyboard.receive([:]) == .none)
    check(
      harness.keyboard.receive(["scope": "session-1", "seq": 1, "generation": 1]) == .none,
      "missing state")
    check(
      harness.keyboard.receive([
        "scope": "session-1", "seq": true, "generation": 1, "state": "editable",
      ]) == .none, "a boolean is not a sequence")
    check(
      harness.keyboard.receive([
        "scope": "session-1", "seq": -1, "generation": 1, "state": "editable",
      ]) == .none, "a negative sequence")
    check(
      harness.keyboard.receive([
        "scope": "session-1", "seq": 1.5, "generation": 1, "state": "editable",
      ]) == .none, "a fractional sequence")
    check(
      harness.keyboard.receive([
        "scope": "", "seq": 1, "generation": 1, "state": "editable",
      ]) == .none, "an empty scope")
    check(
      harness.keyboard.receive([
        "scope": "session-1", "seq": 1, "generation": 1, "state": "maybe",
      ]) == .none, "an unknown state")
    // Extra fields are forward compatible; the four used fields still decide.
    check(
      harness.keyboard.receive([
        "scope": "session-1", "seq": 1, "generation": 1, "state": "editable",
        "host": "studio",
      ]) == .showKeyboard)
    let json = #"{"scope":"session-1","seq":2,"generation":3,"state":"notEditable"}"#
    check(
      MirrorFocusMessageDecoder.decode(json: Data(json.utf8))
        == MirrorFocusMessage(scope: "session-1", sequence: 2, generation: 3, state: .notEditable)
    )
  }

  /// The host message carries no field text, geometry or content, and the
  /// reducer exposes no editor identity to the session.
  private func wireShape() {
    let message = MirrorFocusMessage(
      scope: "session-1", sequence: 1, generation: 1, state: .editable)
    let labels = Mirror(reflecting: message).children.compactMap(\.label)
    check(labels == ["scope", "sequence", "generation", "state"], "message shape: \(labels)")
    let forbidden = ["content", "text", "geometry", "field"]
    check(!labels.contains { label in forbidden.contains { label.lowercased().contains($0) } })
  }

  // MARK: - Single-tap field entry (kind 207)

  /// One kind-207 hint: scope names the control lease, seq orders replies and
  /// fieldTap is the token of the tap that asked.
  private func fieldHint(
    _ state: String, seq: Int, tap: String? = nil, scope: String = "control-1",
    extra: [String: Any] = [:]
  ) -> Data {
    var object: [String: Any] = ["scope": scope, "seq": seq, "state": state]
    if let tap { object["fieldTap"] = tap }
    for (key, value) in extra { object[key] = value }
    return try! JSONSerialization.data(withJSONObject: object)
  }

  /// Only the latest committed tap, for this control scope and a newer
  /// sequence, may enter a text field. The temporary `none` neither shows nor
  /// spends the tap, and one tap enters once.
  private func fieldHintEntryNeedsTheLatestCommittedTap() {
    let harness = Harness()
    let keyboard = harness.keyboard
    let first = keyboard.prepareTap()
    check(first != nil, "an engaged mounted keyboard mints a tap")
    // Not committed yet: the tap may still be queued behind the pointer write.
    keyboard.receiveFieldHint(
      fieldHint("text", seq: 1, tap: first), controlScope: "control-1")
    check(harness.intents.isEmpty, "an uncommitted tap enters nothing")
    keyboard.commitTap(first!)
    // A foreign control scope is never this lease's reply.
    keyboard.receiveFieldHint(
      fieldHint("text", seq: 2, tap: first, scope: "other"), controlScope: "control-1")
    check(harness.intents.isEmpty, "a foreign scope enters nothing")
    // The host may send none while its post-tap lookup retries: it neither
    // shows nor spends the tap.
    keyboard.receiveFieldHint(fieldHint("none", seq: 3), controlScope: "control-1")
    check(harness.intents.isEmpty, "none alone opens nothing")
    // An oversized payload is ignored before it advances the sequence.
    keyboard.receiveFieldHint(
      fieldHint("text", seq: 4, tap: first, extra: ["pad": String(repeating: "x", count: 600)]),
      controlScope: "control-1")
    check(harness.intents.isEmpty, "an oversized hint enters nothing")
    keyboard.receiveFieldHint(
      fieldHint("text", seq: 4, tap: first), controlScope: "control-1")
    check(harness.intents == [.showKeyboard], "the committed tap enters after none")
    // The same sequence never replays, and the tap was spent on entry.
    keyboard.receiveFieldHint(
      fieldHint("text", seq: 4, tap: first), controlScope: "control-1")
    keyboard.receiveFieldHint(
      fieldHint("text", seq: 5, tap: first), controlScope: "control-1")
    check(harness.intents == [.showKeyboard], "one tap enters once")
  }

  /// A second tap replaces the first: committing the older token is inert.
  private func onlyTheLatestTapCanEnter() {
    let harness = Harness()
    let keyboard = harness.keyboard
    let first = keyboard.prepareTap()!
    let second = keyboard.prepareTap()!
    keyboard.commitTap(first)
    keyboard.receiveFieldHint(
      fieldHint("text", seq: 1, tap: first), controlScope: "control-1")
    check(harness.intents.isEmpty, "a superseded tap enters nothing")
    keyboard.receiveFieldHint(
      fieldHint("text", seq: 2, tap: second), controlScope: "control-1")
    check(harness.intents.isEmpty, "committing the older token does not commit the latest")
    keyboard.commitTap(second)
    keyboard.receiveFieldHint(
      fieldHint("text", seq: 3, tap: second), controlScope: "control-1")
    check(harness.intents == [.showKeyboard], "the latest committed tap enters")
  }

  /// Manual Hide, explicit Show and a responder blur each spend the tap: a
  /// hint arriving after them can never enter on the old token.
  private func hideShowAndBlurForgetTheTap() {
    func armed() -> (Harness, String) {
      let harness = Harness()
      let tap = harness.keyboard.prepareTap()!
      harness.keyboard.commitTap(tap)
      return (harness, tap)
    }
    let (hidden, hiddenTap) = armed()
    hidden.keyboard.recordManualHide()
    hidden.keyboard.receiveFieldHint(
      fieldHint("text", seq: 1, tap: hiddenTap), controlScope: "control-1")
    check(hidden.intents.isEmpty, "manual Hide forgets the tap")
    let (shown, shownTap) = armed()
    shown.keyboard.recordExplicitShow()
    shown.keyboard.receiveFieldHint(
      fieldHint("text", seq: 1, tap: shownTap), controlScope: "control-1")
    check(shown.intents.isEmpty, "explicit Show forgets the tap")
    let (blurred, blurredTap) = armed()
    blurred.keyboard.recordBlur()
    blurred.keyboard.receiveFieldHint(
      fieldHint("text", seq: 1, tap: blurredTap), controlScope: "control-1")
    check(blurred.intents.isEmpty, "blur forgets the tap")
  }

  /// A kind-207 text hint can never open the IME without the grant: the
  /// permission is read before the hint reaches the policy (a view-only or
  /// revoked presentation permits nothing), and the denied sequence is
  /// watermarked, so it cannot replay after the grant returns. The tap that
  /// asked is spent either way; entry after restoration needs a fresh tap.
  private func fieldHintWithoutGrantNeverOpens() {
    let harness = Harness()
    let keyboard = harness.keyboard
    let tap = keyboard.prepareTap()!
    keyboard.commitTap(tap)
    harness.permitted = false
    keyboard.receiveFieldHint(fieldHint("text", seq: 1, tap: tap), controlScope: "control-1")
    check(harness.intents.isEmpty, "a text hint without the grant opens nothing")
    check(!keyboard.keyboardVisible)
    harness.permitted = true
    keyboard.receiveFieldHint(fieldHint("text", seq: 1, tap: tap), controlScope: "control-1")
    check(harness.intents.isEmpty, "the denied sequence is watermarked")
    keyboard.receiveFieldHint(fieldHint("text", seq: 2, tap: tap), controlScope: "control-1")
    check(harness.intents.isEmpty, "the denied hint spent its tap")
    let fresh = keyboard.prepareTap()!
    keyboard.commitTap(fresh)
    keyboard.receiveFieldHint(fieldHint("text", seq: 3, tap: fresh), controlScope: "control-1")
    check(harness.intents == [.showKeyboard], "a fresh committed tap enters after the grant returns")
  }

  /// Stop retires the mounted keyboard and its tap; a fresh approval is a new
  /// bridge under a new lease, entered by one new tap. A token never crosses.
  private func stopRetiresTheMountedKeyboardAndFreshApprovalEntersOnOneTap() {
    let stopped = Harness()
    let oldTap = stopped.keyboard.prepareTap()!
    stopped.keyboard.commitTap(oldTap)
    stopped.keyboard.unmount()
    stopped.keyboard.receiveFieldHint(
      fieldHint("text", seq: 1, tap: oldTap), controlScope: "control-1")
    check(stopped.intents.isEmpty, "a stopped keyboard enters nothing")
    check(stopped.keyboard.prepareTap() == nil, "a retired bridge mints no tap")
    // Fresh approval: the next lease mounts a new bridge.
    let fresh = Harness()
    let newTap = fresh.keyboard.prepareTap()!
    fresh.keyboard.commitTap(newTap)
    fresh.keyboard.receiveFieldHint(
      fieldHint("text", seq: 1, tap: oldTap), controlScope: "control-1")
    check(fresh.intents.isEmpty, "the old lease's token never enters the new one")
    fresh.keyboard.receiveFieldHint(
      fieldHint("text", seq: 2, tap: newTap), controlScope: "control-1")
    check(fresh.intents == [.showKeyboard], "one tap enters after fresh approval")
  }
}

@main
struct MirrorFocusKeyboardProbe {
  static func main() {
    Probe().run()
  }
}
