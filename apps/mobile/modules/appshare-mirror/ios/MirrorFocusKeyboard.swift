import Foundation

/// The minimal host focus metadata the keyboard reducer consumes. The host
/// never sends field text, geometry or content: `scope` names the mirror
/// session the report belongs to, `sequence` orders reports, `generation` is
/// an opaque editor identity (0 when the host cannot identify the editor),
/// and `state` is what the host could say about editability.
struct MirrorFocusMessage: Equatable {
  let scope: String
  let sequence: UInt64
  let generation: UInt64
  let state: MirrorFocusKind

  /// The policy event for one mounted scope. The wire scope must name the
  /// mounted session; the control lease stays local, so an editor identity is
  /// never compared across a lease change. A nil identity is kept nil.
  func event(for mounted: MirrorFocusScope) -> MirrorFocusEvent? {
    guard scope == mounted.session else { return nil }
    return MirrorFocusEvent(
      scope: mounted,
      sequence: sequence,
      editor: generation == 0 ? nil : String(generation),
      kind: state)
  }
}

/// Decodes the four host fields. Unknown extra fields are ignored so a newer
/// host can add metadata, but every field used here must be present and well
/// typed: a malformed report is dropped, never guessed.
enum MirrorFocusMessageDecoder {
  static func decode(_ message: [String: Any]) -> MirrorFocusMessage? {
    guard let scope = message["scope"] as? String, !scope.isEmpty,
      let sequence = uint64(message["seq"]),
      let generation = uint64(message["generation"]),
      let state = kind(message["state"])
    else { return nil }
    return MirrorFocusMessage(
      scope: scope, sequence: sequence, generation: generation, state: state)
  }

  static func decode(json: Data) -> MirrorFocusMessage? {
    guard let object = try? JSONSerialization.jsonObject(with: json),
      let message = object as? [String: Any]
    else { return nil }
    return decode(message)
  }

  private static func uint64(_ value: Any?) -> UInt64? {
    switch value {
    case let number as NSNumber:
      // JSON booleans bridge to NSNumber too; a boolean is not a sequence.
      if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
      let double = number.doubleValue
      guard double >= 0, double.rounded() == double, double < 18_446_744_073_709_551_616
      else { return nil }
      return number.uint64Value
    case let number as UInt64:
      return number
    case let number as Int:
      return number >= 0 ? UInt64(number) : nil
    default:
      return nil
    }
  }

  private static func kind(_ value: Any?) -> MirrorFocusKind? {
    guard let raw = value as? String else { return nil }
    switch raw {
    case "editable": return .editable
    case "notEditable": return .notEditable
    case "unknown": return .unknown
    default: return nil
    }
  }
}

/// One mounted mirror surface's focus reducer. It owns the pure policy and
/// the permission-gated adapter; it never touches UIKit, the responder or the
/// control lease. The session supplies the permission and executes the
/// decisions this returns.
///
/// Host focus metadata is a negotiated capability, not an assumption. Until
/// the owning gate engages it, every entry point is inert: no message, manual
/// action or permission change can alter the keyboard, so a host that never
/// sends focus metadata keeps today's behavior.
final class MirrorFocusKeyboard {
  private struct FieldHint: Decodable {
    enum State: String, Decodable { case text, secure, none }
    let scope: String
    let seq: Int64
    let state: State
    let fieldTap: String?
  }

  private var latestTap: (token: String, deadline: ContinuousClock.Instant, committed: Bool)?
  private var lastHintSequence: Int64 = 0

  /// The permission seam: true only while the exact scope holds an armed
  /// control grant and the app is active. Read live for every event.
  private final class Permission: MirrorFocusPermission {
    private let read: () -> Bool

    init(_ read: @escaping () -> Bool) {
      self.read = read
    }

    func permitsFocusKeyboard(scope: MirrorFocusScope) -> Bool {
      read()
    }
  }

  private let permission: Permission
  private let perform: (MirrorFocusDecision) -> Void
  private var adapter: MirrorFocusEventAdapter

  /// Whether the host advertised focus metadata for this connection.
  private(set) var isEngaged = false

  /// The authorized scope this bridge is mounted for; nil once unmounted.
  var scope: MirrorFocusScope? { adapter.policy.scope }

  /// Retirement is final for one connection: a late message, manual action or
  /// re-subscription from it must never revive the reducer or publish an IME
  /// intent. A reconnect is a new connection with a new bridge.
  private var retired = false

  init(permits: @escaping () -> Bool, perform: @escaping (MirrorFocusDecision) -> Void) {
    permission = Permission(permits)
    self.perform = perform
    adapter = MirrorFocusEventAdapter(permission: permission)
  }

  var keyboardVisible: Bool { adapter.keyboardVisible }
  var suppressed: Bool { adapter.policy.suppressed }

  /// The host advertised focus metadata. Only the gate that owns this bridge
  /// may engage it, and a retired connection can never re-engage.
  fileprivate func engage() {
    if !retired { isEngaged = true }
  }

  func prepareTap() -> String? {
    guard isEngaged, !retired else { return nil }
    let token = UUID().uuidString.lowercased()
    latestTap = (token, .now + .seconds(1), false)
    return token
  }

  func commitTap(_ token: String) {
    if latestTap?.token == token { latestTap?.committed = true }
  }

  func forgetTap() {
    latestTap = nil
  }

  /// Kind 207 names the control scope. Only the text reply to this lease's
  /// latest committed tap can show the keyboard. A tap token is not an editor ID.
  func receiveFieldHint(_ payload: Data, controlScope: String) {
    guard isEngaged, !retired, let scope, payload.count <= 512,
      let hint = try? JSONDecoder().decode(FieldHint.self, from: payload),
      hint.scope == controlScope, hint.seq > lastHintSequence
    else { return }
    lastHintSequence = hint.seq
    if hint.state == .text {
      guard let tap = latestTap, tap.committed, tap.token == hint.fieldTap, .now < tap.deadline
      else { return }
    }
    // The host may send none while its post-tap accessibility lookup retries.
    if hint.state != .none { forgetTap() }
    apply(adapter.receive(MirrorFocusEvent(
      scope: scope, sequence: UInt64(hint.seq), editor: nil,
      kind: hint.state == .text ? .editable : .notEditable)))
  }

  /// Mount one authorized scope. A lease replacement is an unmount followed
  /// by a mount, never an in-place adopt.
  func mount(scope: MirrorFocusScope) {
    guard !retired else { return }
    apply(adapter.mount(scope: scope))
  }

  func unmount() {
    guard !retired else { return }
    retired = true
    apply(adapter.unmount())
  }

  /// One host focus report. Malformed, foreign, stale or inert input changes
  /// nothing.
  @discardableResult
  func receive(_ message: [String: Any]) -> MirrorFocusDecision {
    guard !retired, isEngaged, let decoded = MirrorFocusMessageDecoder.decode(message),
      let scope = adapter.policy.scope, let event = decoded.event(for: scope)
    else { return .none }
    return apply(adapter.receive(event))
  }

  /// The person pressed Hide: suppression binds to the confirmed editor. The
  /// caller already owns the keyboard action, so the decision is recorded,
  /// not executed here.
  func recordManualHide() {
    guard !retired, isEngaged else { return }
    forgetTap()
    _ = adapter.manualHide()
  }

  /// The person pressed Show: suppression clears. The caller shows the
  /// keyboard; the policy records only the visibility it can confirm.
  func recordExplicitShow() {
    guard !retired, isEngaged else { return }
    forgetTap()
    _ = adapter.explicitShow()
  }

  /// The responder ended on its own (system dismissal or focus loss). The
  /// keyboard is already gone, so this clears the lifetime without acting.
  func recordBlur() {
    guard !retired, isEngaged else { return }
    forgetTap()
    _ = adapter.blur()
  }

  /// The grant changed outside an event: a revoke hides now, a restored grant
  /// opens nothing by itself. A new lease is a new scope instead.
  @discardableResult
  func permissionChanged() -> MirrorFocusDecision {
    guard !retired, isEngaged else { return .none }
    return apply(adapter.permissionChanged())
  }

  @discardableResult
  private func apply(_ decision: MirrorFocusDecision) -> MirrorFocusDecision {
    if decision != .none { perform(decision) }
    return decision
  }
}

/// The exact identity one queued host-focus call acts on: the connection
/// epoch and the mounted session/lease scope. It is minted with the bridge and
/// passed back with every engage or report, so a call queued for an earlier
/// lease is revalidated against this identity instead of reaching whatever is
/// mounted when it runs.
struct MirrorHostFocusSubscription: Equatable {
  let epoch: Int
  let scope: MirrorFocusScope
}

/// Owns the one focus bridge host-focus calls may reach and the subscription
/// that names it. A mount replaces both; retirement latches the old bridge
/// unmounted. A call for any other subscription is refused, never redirected
/// to a replacement, and an epoch advance alone is enough to refuse it.
///
/// Identity is all this gate decides. The bridge still reads the live control
/// permission for every event before the policy sees it, so a revalidated
/// subscription can never widen what the keyboard is allowed to do.
final class MirrorHostFocusGate {
  private struct Mounted {
    let subscription: MirrorHostFocusSubscription
    let bridge: MirrorFocusKeyboard
  }

  private let currentEpoch: () -> Int?
  private var mounted: Mounted?

  init(currentEpoch: @escaping () -> Int?) {
    self.currentEpoch = currentEpoch
  }

  /// The identity of the mounted bridge, or nil when none is mounted.
  var subscription: MirrorHostFocusSubscription? { mounted?.subscription }

  /// The mounted bridge, for paths that already own the session lock and
  /// revalidate the lease themselves.
  var bridge: MirrorFocusKeyboard? { mounted?.bridge }

  /// The bridge only when `subscription` names it under the current epoch.
  func bridge(for subscription: MirrorHostFocusSubscription) -> MirrorFocusKeyboard? {
    guard let mounted, let epoch = currentEpoch(), subscription.epoch == epoch,
      subscription == mounted.subscription
    else { return nil }
    return mounted.bridge
  }

  /// Registers an already mounted bridge. Returns the exact subscription a
  /// caller must carry back, or nil when the bridge is not mounted.
  @discardableResult
  func mount(_ bridge: MirrorFocusKeyboard) -> MirrorHostFocusSubscription? {
    retire()
    guard let scope = bridge.scope, let epoch = currentEpoch() else { return nil }
    let subscription = MirrorHostFocusSubscription(epoch: epoch, scope: scope)
    mounted = Mounted(subscription: subscription, bridge: bridge)
    return subscription
  }

  /// Engages only the exact current bridge; a stale subscription engages
  /// nothing.
  @discardableResult
  func engage(_ subscription: MirrorHostFocusSubscription) -> Bool {
    guard let bridge = bridge(for: subscription) else { return false }
    bridge.engage()
    return true
  }

  /// Delivers only to the exact current bridge; a stale report is dropped.
  @discardableResult
  func receive(
    _ subscription: MirrorHostFocusSubscription, _ message: [String: Any]
  ) -> MirrorFocusDecision {
    bridge(for: subscription)?.receive(message) ?? .none
  }

  /// Retires the mounted bridge exactly once; it can never be mounted again.
  func retire() {
    guard let mounted else { return }
    self.mounted = nil
    mounted.bridge.unmount()
  }
}
