import Foundation

/// One quality change's outcome: what was asked, whether the Mac took it, and
/// the state it answered with.
struct MirrorQualityAnswer: Equatable {
  let field: MirrorQualityField
  /// The exact value asked, or nil for Auto.
  let requested: Double?
  let applied: Bool
  let settings: MirrorHostSettings
}

/// Why a quality change could not start or was retired. `MirrorSession` maps
/// these to the module's error codes.
enum MirrorQualityFailure: Error, Equatable {
  case notConnected
  case busy
  case notOffered
  case cancelled
  case timeout
}

/// The quality state of one connection: the Mac's last kind 16, this device's
/// acknowledged change per field, and the one change waiting for its readback.
/// Pure state: it owns no socket and no clock, so the offline probe drives it
/// exactly as `MirrorSession` does.
///
/// A pin records a value this device set and the Mac confirmed, the value just
/// before it (what Auto restores) and the Home/away domain it set it in. Only a
/// real, answered change records one; a host update that moves that field or
/// the domain retires it, so Auto never reverts a choice this device did not
/// make.
final class MirrorQualityLane {
  struct Pin: Equatable {
    /// Identity, not just value: a pin retired and re-created between queueing
    /// Auto and its commit must fail the writer gate.
    let id: Int
    let value: Double
    let restore: Double?
    let away: Bool
  }

  struct Waiter: Equatable {
    let token: Int
    let field: MirrorQualityField
    let target: Double
    /// True when the target is a restore, not a value the person picked.
    let automatic: Bool
    /// The field's value just before the change; nil once a host update makes
    /// it unreliable.
    var restore: Double?
    /// The domain the change was sent in; a different answer domain
    /// invalidates `restore`.
    let away: Bool
    /// The pin Auto is undoing, by identity; nil for an explicit change.
    let pin: Int?
    /// The Mac's value when the change was queued: Auto may only write while
    /// it still runs.
    let base: Double
  }

  struct Pending: Equatable {
    let token: Int
    let waiter: Waiter
    let change: MirrorSettingsChange
  }

  enum Begin {
    case settled(MirrorQualityAnswer)
    case pending(Pending)
  }

  private(set) var settings: MirrorHostSettings?
  private(set) var waiter: Waiter?
  private var pins: [MirrorQualityField: Pin] = [:]
  private var pinSequence = 0
  private var tokenSequence = 0
  private var completion: ((Result<MirrorQualityAnswer, Error>) -> Void)?

  /// The value this device pinned for one field, or nil while Auto.
  func pinned(_ field: MirrorQualityField) -> Double? {
    pins[field]?.value
  }

  /// The target of the change waiting for its readback, or nil when none
  /// waits for this field.
  func pending(_ field: MirrorQualityField) -> Double? {
    guard let waiter, waiter.field == field else { return nil }
    return waiter.target
  }

  /// Installs the one completion for the waiting change. It settles exactly
  /// once: answer, refusal, timeout, cancellation or retirement.
  func attach(token: Int, _ completion: @escaping (Result<MirrorQualityAnswer, Error>) -> Void) {
    guard waiter?.token == token else {
      completion(.failure(MirrorQualityFailure.cancelled))
      return
    }
    self.completion = completion
  }

  /// One kind 16. Returns the answer when it settled the waiting change; a
  /// plain update returns nil but may still retire pins.
  @discardableResult
  func receive(_ next: MirrorHostSettings) -> MirrorQualityAnswer? {
    settings = next
    let away = next.away?.thisConnectionAway == true
    if let waiting = waiter, next.answering == waiting.token {
      waiter = nil
      let current = waiting.field.read(next)
      let applied = current == waiting.target
      if applied && waiting.automatic {
        pins.removeValue(forKey: waiting.field)
      } else if applied {
        pins[waiting.field] = Pin(
          id: nextPin(), value: waiting.target,
          restore: waiting.away == away ? waiting.restore : nil, away: away)
      } else if let pin = pins[waiting.field], pin.value != current || pin.away != away {
        // A refusal keeps the Mac's own value: a pin survives only while it
        // still names what the Mac runs, in the same domain.
        pins.removeValue(forKey: waiting.field)
      }
      let answer = MirrorQualityAnswer(
        field: waiting.field, requested: waiting.target, applied: applied, settings: next)
      settle(.success(answer))
      return answer
    }
    // A plain host update, or an answer to a change that is no longer
    // waiting: either can move a value or the domain under a pin.
    for field in MirrorQualityField.allCases {
      guard let pin = pins[field] else { continue }
      if pin.value != field.read(next) || pin.away != away { pins.removeValue(forKey: field) }
    }
    if var waiting = waiter, waiting.restore != waiting.field.read(next) || waiting.away != away {
      waiting.restore = nil
      waiter = waiting
    }
    return nil
  }

  /// One row's pick: an exact value, or Auto. Settles at once when there is
  /// nothing to send (Auto without a pin, or a pick of the running value).
  func beginChange(field: MirrorQualityField, value: Double?) throws -> Begin {
    guard let state = settings else { throw MirrorQualityFailure.notConnected }
    guard waiter == nil else { throw MirrorQualityFailure.busy }
    let away = state.away?.thisConnectionAway == true
    let choices = field.choices(in: state)
    let exact: Double?
    if let value {
      guard let validated = field.exact(value), choices.contains(validated) else {
        throw MirrorQualityFailure.notOffered
      }
      exact = validated
    } else {
      exact = nil
    }
    let pin = pins[field]
    let current = field.read(state)
    let target: Double?
    if let exact {
      // A no-op is not ownership: selecting the running value records
      // nothing, so Auto has nothing of its own to undo.
      if current == exact {
        if let pin, pin.value != exact || pin.away != away { pins.removeValue(forKey: field) }
        target = nil
      } else {
        target = exact
      }
    } else if let pin {
      if current != pin.value || away != pin.away {
        // The Mac's value or domain moved on: drop the pin and leave the
        // Mac's own choice alone.
        pins.removeValue(forKey: field)
        target = nil
      } else if pin.restore == nil || pin.restore == pin.value
        || !choices.contains(pin.restore!)
      {
        // Nothing safe to restore: the value before it is gone or no longer
        // offered.
        pins.removeValue(forKey: field)
        target = nil
      } else {
        target = pin.restore
      }
    } else {
      target = nil
    }
    guard let target else {
      return .settled(
        MirrorQualityAnswer(field: field, requested: exact, applied: true, settings: state))
    }
    tokenSequence += 1
    let token = tokenSequence
    let waiting = Waiter(
      token: token, field: field, target: target, automatic: exact == nil,
      restore: exact == nil ? nil : current, away: away,
      pin: exact == nil ? pins[field]?.id : nil, base: current)
    waiter = waiting
    return .pending(Pending(token: token, waiter: waiting, change: field.change(to: target)))
  }

  /// The writer gate, run again just before the bytes. For Auto it proves the
  /// exact pin, the Mac's value and the domain it was queued under still hold:
  /// a kind 16 that moved any of them retired the pin first, and the old
  /// restore would overwrite the Mac's newer choice. For an explicit value it
  /// only proves this change still owns the slot.
  func writerGate(token: Int) -> Bool {
    guard let waiting = waiter, waiting.token == token else { return false }
    guard waiting.automatic else { return true }
    guard let pin = pins[waiting.field], pin.id == waiting.pin, let settings else { return false }
    let away = settings.away?.thisConnectionAway == true
    return waiting.field.read(settings) == waiting.base && away == waiting.away
  }

  /// Settles the waiting change with a failure, once. True when this token was
  /// the one waiting.
  @discardableResult
  func failWaiter(token: Int, error: MirrorQualityFailure) -> Bool {
    guard let waiting = waiter, waiting.token == token else { return false }
    waiter = nil
    settle(.failure(error))
    return true
  }

  /// The connection is gone: settle whatever waits and forget the Mac's state.
  func clear(error: MirrorQualityFailure) {
    if waiter != nil {
      waiter = nil
      settle(.failure(error))
    }
    settings = nil
    pins.removeAll()
    completion = nil
  }

  private func nextPin() -> Int {
    pinSequence += 1
    return pinSequence
  }

  private func settle(_ result: Result<MirrorQualityAnswer, Error>) {
    guard let completion else { return }
    self.completion = nil
    completion(result)
  }
}
