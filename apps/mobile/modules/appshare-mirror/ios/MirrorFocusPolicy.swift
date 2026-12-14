import Foundation

/// How editable the remotely focused element is, as the host reports it.
/// `unknown` is a real answer, not a synonym for `editable`: the host could
/// not classify the element, so it must never open the keyboard.
enum MirrorFocusKind: Equatable {
  case editable
  case notEditable
  case unknown
}

/// The authorized scope one focus adapter serves: one mirror session and the
/// control lease that granted the keyboard. It is opaque here; editor
/// identities are comparable only inside one scope, never across a session or
/// a lease change.
struct MirrorFocusScope: Equatable {
  let session: String
  let lease: String
}

/// One focus notification from the mirror link. `sequence` orders
/// notifications only: the host may re-publish the same editor with a bigger
/// sequence, which is not a new focus. `editor` is an opaque token, stable for
/// one editor inside one scope; it is never field text, geometry or content.
struct MirrorFocusEvent: Equatable {
  let scope: MirrorFocusScope
  let sequence: UInt64
  let editor: String?
  let kind: MirrorFocusKind
}

/// What the focus policy wants done to the local keyboard.
enum MirrorFocusDecision: Equatable {
  case showKeyboard
  case hideKeyboard
  case none
}

/// What a manual Hide is waiting on. Hide is bound to the editor that was
/// focused when the user hid the keyboard, so re-publishing that editor with a
/// bigger sequence keeps it hidden. Without an identity the Hide is
/// unresolved: only a reliable blur, re-entry, scope reset or explicit Show
/// clears it.
enum MirrorHideScope: Equatable {
  case none
  case editor(String)
  case unresolved
}

/// The pure focus policy behind the mirror keyboard. No view, session,
/// socket or field content: it decides only whether the keyboard should be
/// visible.
///
/// One authorized scope owns the policy at a time. The rules:
/// - Only an `editable` focus may open the keyboard.
/// - `notEditable` ends the editing lifetime and closes the keyboard;
///   `unknown` never opens, never closes and never clears Hide.
/// - A sequence orders events only. A bigger sequence from the same editor is
///   a repeat, never a new focus, so it never clears a manual Hide.
/// - Manual Hide is bound to the editor identity at hide time. A different
///   identity clears it; the same identity, or no identity at all, keeps it.
///   Without an identity, only a blur, re-entry or explicit Show clears it.
/// - Events outside the scope, or older than the accepted sequence, change
///   nothing.
struct MirrorFocusPolicy: Equatable {
  private(set) var scope: MirrorFocusScope?
  private(set) var sequence: UInt64 = 0
  /// The sequence at which the editing lifetime last ended (blur or a
  /// definite non-editor focus). A replayed event at or below it cannot
  /// reopen; a bigger sequence is a re-entry.
  private(set) var closedSequence: UInt64?
  private(set) var editor: String?
  private(set) var kind: MirrorFocusKind?
  private(set) var hideScope: MirrorHideScope = .none
  private(set) var keyboardVisible = false

  var suppressed: Bool { hideScope != .none }
  var isMounted: Bool { scope != nil }

  /// Bind an authorized scope and start a fresh focus lifetime. Anything
  /// shown for the previous scope is hidden first.
  @discardableResult
  mutating func connect(scope: MirrorFocusScope) -> MirrorFocusDecision {
    let decision = hide()
    self.scope = scope
    sequence = 0
    closedSequence = nil
    editor = nil
    kind = nil
    hideScope = .none
    return decision
  }

  /// Apply one focus notification. Events from another scope, older than the
  /// accepted sequence, or after teardown are ignored.
  @discardableResult
  mutating func apply(_ event: MirrorFocusEvent) -> MirrorFocusDecision {
    guard event.scope == scope else { return .none }
    guard event.sequence >= sequence else { return .none }
    if let closed = closedSequence, event.sequence <= closed { return .none }
    sequence = event.sequence

    switch event.kind {
    case .notEditable:
      // A definite non-editor focus ends the editing lifetime: a later
      // editor is a re-entry and may open again.
      editor = nil
      kind = .notEditable
      hideScope = .none
      closedSequence = event.sequence
      return hide()
    case .unknown:
      // No claim: never opens, never closes, never clears Hide.
      return .none
    case .editable:
      kind = .editable
      closedSequence = nil
    }

    if let identity = event.editor {
      if case let .editor(hidden) = hideScope, hidden != identity {
        hideScope = .none
      }
      editor = identity
    }
    guard hideScope == .none else { return .none }
    return show()
  }

  /// The user hid the keyboard from the local controls: bind Hide to the
  /// current editor (or leave it unresolved without one) and hide now.
  @discardableResult
  mutating func manualHide() -> MirrorFocusDecision {
    hideScope = editor.map { .editor($0) } ?? .unresolved
    return hide()
  }

  /// The user asked for the keyboard explicitly: clear Hide and open when the
  /// current focus is editable. Without an editable focus it only clears Hide.
  @discardableResult
  mutating func explicitShow() -> MirrorFocusDecision {
    hideScope = .none
    guard kind == .editable else { return .none }
    return show()
  }

  /// Hide without suppressing. Permission loss and teardown use this; a user
  /// choice uses `manualHide`.
  @discardableResult
  mutating func hide() -> MirrorFocusDecision {
    guard keyboardVisible else { return .none }
    keyboardVisible = false
    return .hideKeyboard
  }

  /// The control authority changed: hide, and stop trusting the editor
  /// identity from the old lease. A bound Hide becomes unresolved, so the same
  /// editor cannot reopen it after the grant returns.
  @discardableResult
  mutating func revoke() -> MirrorFocusDecision {
    let decision = hide()
    editor = nil
    if case .editor = hideScope { hideScope = .unresolved }
    return decision
  }

  /// The remote field lost focus: hide and close the generation so a repeat
  /// cannot reopen it. The next focus is a re-entry.
  @discardableResult
  mutating func blur(scope: MirrorFocusScope) -> MirrorFocusDecision {
    guard scope == self.scope else { return .none }
    let decision = hide()
    if kind != nil || editor != nil { closedSequence = sequence }
    editor = nil
    kind = nil
    hideScope = .none
    return decision
  }

  /// The mounted surface ended: hide and forget everything.
  @discardableResult
  mutating func teardown(scope: MirrorFocusScope) -> MirrorFocusDecision {
    guard scope == self.scope else { return .none }
    return teardown()
  }

  /// Unconditional teardown for unmount paths that own the whole surface.
  @discardableResult
  mutating func teardown() -> MirrorFocusDecision {
    let decision = hide()
    scope = nil
    sequence = 0
    closedSequence = nil
    editor = nil
    kind = nil
    hideScope = .none
    return decision
  }

  private mutating func show() -> MirrorFocusDecision {
    guard !keyboardVisible else { return .none }
    keyboardVisible = true
    return .showKeyboard
  }
}

/// The live permission the focus keyboard needs: an armed control grant for
/// the exact scope, with the app active. Production binds this to the session
/// lease and route focus; the adapter reads it for every event and never
/// caches it.
protocol MirrorFocusPermission: AnyObject {
  func permitsFocusKeyboard(scope: MirrorFocusScope) -> Bool
}

/// Adapts focus notifications from the mirror link to the pure policy under
/// the live control permission. It owns no field content and no view.
///
/// No event can open the keyboard while the grant is absent, and a revoked
/// grant hides it immediately. Dropping events while unauthorized would let a
/// stale repeat reopen later, so the policy still records the event and only
/// the decision is gated.
struct MirrorFocusEventAdapter {
  private let permission: MirrorFocusPermission
  private(set) var policy = MirrorFocusPolicy()

  init(permission: MirrorFocusPermission) {
    self.permission = permission
  }

  var keyboardVisible: Bool { policy.keyboardVisible }

  /// Mount the adapter for one authorized scope. A mount is a fresh keyboard
  /// lifetime, so any manual Hide from the previous one ends here.
  @discardableResult
  mutating func mount(scope: MirrorFocusScope) -> MirrorFocusDecision {
    policy.connect(scope: scope)
  }

  /// Unmount: hide and forget the scope. Safe to call twice.
  @discardableResult
  mutating func unmount() -> MirrorFocusDecision {
    policy.teardown()
  }

  @discardableResult
  mutating func receive(_ event: MirrorFocusEvent) -> MirrorFocusDecision {
    guard event.scope == policy.scope else { return .none }
    let wasVisible = policy.keyboardVisible
    let decision = policy.apply(event)
    guard permission.permitsFocusKeyboard(scope: event.scope) else {
      // Never show without the grant. If the event itself already hid the
      // keyboard, keep that decision; otherwise hide anything still up.
      guard policy.keyboardVisible else { return decision }
      _ = policy.hide()
      return wasVisible ? .hideKeyboard : .none
    }
    return decision
  }

  @discardableResult
  mutating func manualHide() -> MirrorFocusDecision {
    policy.manualHide()
  }

  /// Explicit Show is a user action but still needs the grant: without it the
  /// keyboard cannot type, and Hide stays in force until it can.
  @discardableResult
  mutating func explicitShow() -> MirrorFocusDecision {
    guard let scope = policy.scope,
      permission.permitsFocusKeyboard(scope: scope)
    else { return .none }
    return policy.explicitShow()
  }

  /// The grant changed outside an event. A revoked grant hides now and stops
  /// trusting the old editor identity; a restored grant waits for the next
  /// focus report, so it can never open for a field the host no longer owns.
  @discardableResult
  mutating func permissionChanged() -> MirrorFocusDecision {
    guard let scope = policy.scope,
      !permission.permitsFocusKeyboard(scope: scope)
    else { return .none }
    return policy.revoke()
  }

  @discardableResult
  mutating func blur() -> MirrorFocusDecision {
    guard let scope = policy.scope else { return .none }
    return policy.blur(scope: scope)
  }
}
