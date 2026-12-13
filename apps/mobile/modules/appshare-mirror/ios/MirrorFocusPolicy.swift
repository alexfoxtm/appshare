import Foundation

/// How editable the remotely focused element is, as the host reports it.
/// `unknown` is a real answer, not a synonym for `editable`: the host could
/// not classify the element, so it must never open the keyboard.
enum MirrorFocusKind: Equatable {
  case editable
  case notEditable
  case unknown
}

/// One focus notification from the mirror link: which session produced it,
/// its focus generation, and how editable the focused element is. It carries
/// no field text; the keyboard shows for a focus lifetime, never for remote
/// content.
struct MirrorFocusEvent: Equatable {
  let session: String
  let generation: UInt64
  let kind: MirrorFocusKind
}

/// What the focus policy wants done to the local keyboard.
enum MirrorFocusDecision: Equatable {
  case showKeyboard
  case hideKeyboard
  case none
}

/// The pure focus policy behind the mirror keyboard. No view, session,
/// socket or field content: it decides only whether the keyboard should be
/// visible.
///
/// One session owns the policy at a time. The rules:
/// - Only an `editable` focus may open the keyboard.
/// - `notEditable` closes it; `unknown` never opens and never closes, so an
///   unclassified focus cannot steal the keyboard from a live editor.
/// - Manual Hide suppresses the current generation. Same-generation repeats
///   never reopen; a newer generation clears the suppression.
/// - A stale generation, or any event from another session, changes nothing.
/// - Blur closes the generation; disconnect ends the session.
struct MirrorFocusPolicy: Equatable {
  private(set) var session: String?
  private(set) var generation: UInt64 = 0
  private(set) var kind: MirrorFocusKind?
  private(set) var suppressed = false
  private(set) var keyboardVisible = false

  /// Bind a session and start a fresh focus lifetime. Anything shown for the
  /// previous session is hidden first.
  @discardableResult
  mutating func connect(session: String) -> MirrorFocusDecision {
    let decision = hide()
    self.session = session
    generation = 0
    kind = nil
    suppressed = false
    return decision
  }

  /// Apply one focus notification. Events from another session, older than
  /// the current generation, or for a generation that was already blurred
  /// are ignored.
  @discardableResult
  mutating func apply(_ event: MirrorFocusEvent) -> MirrorFocusDecision {
    guard event.session == session else { return .none }
    guard event.generation >= generation else { return .none }

    if event.generation > generation {
      // A new focus lifetime: it always clears manual-Hide suppression.
      generation = event.generation
      kind = event.kind
      suppressed = false
      switch event.kind {
      case .editable: return show()
      case .notEditable: return hide()
      case .unknown: return .none
      }
    }

    // Same generation. A blurred lifetime (kind nil) never reopens.
    guard kind != nil else { return .none }
    switch event.kind {
    case .editable:
      kind = .editable
      guard !suppressed, !keyboardVisible else { return .none }
      return show()
    case .notEditable:
      kind = .notEditable
      return hide()
    case .unknown:
      return .none
    }
  }

  /// The user hid the keyboard from the local controls: hide now and keep the
  /// current generation from reopening until a newer focus arrives.
  @discardableResult
  mutating func manualHide() -> MirrorFocusDecision {
    suppressed = true
    return hide()
  }

  /// Hide without suppressing. Permission loss and teardown use this; a user
  /// choice uses `manualHide`.
  @discardableResult
  mutating func hide() -> MirrorFocusDecision {
    guard keyboardVisible else { return .none }
    keyboardVisible = false
    return .hideKeyboard
  }

  /// The remote field lost focus: hide and close the generation so a repeat of
  /// the same generation cannot reopen it.
  @discardableResult
  mutating func blur(session: String) -> MirrorFocusDecision {
    guard session == self.session else { return .none }
    kind = nil
    suppressed = false
    return hide()
  }

  /// The session ended: hide and forget everything. Later events are ignored
  /// until `connect` names the next session.
  @discardableResult
  mutating func disconnect(session: String) -> MirrorFocusDecision {
    guard session == self.session else { return .none }
    let decision = hide()
    self.session = nil
    generation = 0
    kind = nil
    suppressed = false
    return decision
  }

  private mutating func show() -> MirrorFocusDecision {
    guard !keyboardVisible else { return .none }
    keyboardVisible = true
    return .showKeyboard
  }
}

/// The live permission the focus keyboard needs: an armed control grant for
/// the exact session, with the app active. Production binds this to the
/// session lease and route focus; the adapter reads it for every event and
/// never caches it.
protocol MirrorFocusPermission: AnyObject {
  func permitsFocusKeyboard(session: String) -> Bool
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

  @discardableResult
  mutating func connect(session: String) -> MirrorFocusDecision {
    policy.connect(session: session)
  }

  @discardableResult
  mutating func receive(_ event: MirrorFocusEvent) -> MirrorFocusDecision {
    guard policy.session == event.session else { return .none }
    let wasVisible = policy.keyboardVisible
    let decision = policy.apply(event)
    guard permission.permitsFocusKeyboard(session: event.session) else {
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

  /// The grant changed outside an event. A revoked grant hides now; a
  /// restored grant waits for the next focus report, so it can never open for
  /// a field the host no longer owns.
  @discardableResult
  mutating func permissionChanged(session: String) -> MirrorFocusDecision {
    guard policy.session == session,
      !permission.permitsFocusKeyboard(session: session)
    else { return .none }
    return policy.hide()
  }

  @discardableResult
  mutating func blur(session: String) -> MirrorFocusDecision {
    policy.blur(session: session)
  }

  @discardableResult
  mutating func disconnect(session: String) -> MirrorFocusDecision {
    policy.disconnect(session: session)
  }
}
