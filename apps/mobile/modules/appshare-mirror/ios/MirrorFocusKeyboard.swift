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
/// `isEngaged` is set by the lane that negotiates it, every entry point is
/// inert: no message, manual action or permission change can alter the
/// keyboard, so a host that never sends focus metadata keeps today's behavior.
final class MirrorFocusKeyboard {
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

  /// Whether the host advertised focus metadata for this session.
  var isEngaged = false

  init(permits: @escaping () -> Bool, perform: @escaping (MirrorFocusDecision) -> Void) {
    permission = Permission(permits)
    self.perform = perform
    adapter = MirrorFocusEventAdapter(permission: permission)
  }

  var keyboardVisible: Bool { adapter.keyboardVisible }
  var suppressed: Bool { adapter.policy.suppressed }

  /// Mount one authorized scope. A lease replacement is an unmount followed
  /// by a mount, never an in-place adopt.
  func mount(scope: MirrorFocusScope) {
    apply(adapter.mount(scope: scope))
  }

  func unmount() {
    apply(adapter.unmount())
  }

  /// One host focus report. Malformed, foreign, stale or inert input changes
  /// nothing.
  @discardableResult
  func receive(_ message: [String: Any]) -> MirrorFocusDecision {
    guard isEngaged, let decoded = MirrorFocusMessageDecoder.decode(message),
      let scope = adapter.policy.scope, let event = decoded.event(for: scope)
    else { return .none }
    return apply(adapter.receive(event))
  }

  /// The person pressed Hide: suppression binds to the confirmed editor. The
  /// caller already owns the keyboard action, so the decision is recorded,
  /// not executed here.
  func recordManualHide() {
    guard isEngaged else { return }
    _ = adapter.manualHide()
  }

  /// The person pressed Show: suppression clears. The caller shows the
  /// keyboard; the policy records only the visibility it can confirm.
  func recordExplicitShow() {
    guard isEngaged else { return }
    _ = adapter.explicitShow()
  }

  /// The responder ended on its own (system dismissal or focus loss). The
  /// keyboard is already gone, so this clears the lifetime without acting.
  func recordBlur() {
    guard isEngaged else { return }
    _ = adapter.blur()
  }

  /// The grant changed outside an event: a revoke hides now, a restored grant
  /// opens nothing by itself. A new lease is a new scope instead.
  @discardableResult
  func permissionChanged() -> MirrorFocusDecision {
    guard isEngaged else { return .none }
    return apply(adapter.permissionChanged())
  }

  @discardableResult
  private func apply(_ decision: MirrorFocusDecision) -> MirrorFocusDecision {
    if decision != .none { perform(decision) }
    return decision
  }
}
