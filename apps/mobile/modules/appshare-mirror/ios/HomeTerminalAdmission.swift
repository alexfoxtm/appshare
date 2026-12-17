import AppShareNetwork
import Foundation
import os

/// The Home route's single holder, published for the synchronous JS entry
/// points. The Terminal reserves it with its exact owner; every Mirror session
/// adds an exact token; Files reserves it with its exact owner. Tokens compare
/// exactly, so a stale release can never clear a replacement, and `installed`
/// is the real Home binding, not a guess.
final class HomeRouteGate: @unchecked Sendable {
  enum Kind: Equatable { case mirror, terminal, files }

  struct Token: Equatable {
    let kind: Kind
    let id: String

    static func terminal(_ owner: String) -> Token { Token(kind: .terminal, id: owner) }
    static func mirror(_ id: String) -> Token { Token(kind: .mirror, id: id) }
    static func files(_ owner: String) -> Token { Token(kind: .files, id: owner) }
  }

  enum FilesReservation: Equatable {
    case reserved
    case blockedByMirror
    case blockedByTerminal
    case blocked
    case unavailable
  }

  private struct State {
    var installed = false
    var terminal: String?
    var files: String?
    var mirrors: Set<String> = []
  }

  static let shared = HomeRouteGate()
  private let state = OSAllocatedUnfairLock(initialState: State())

  private init() {}

  static var eligible: Bool { HomeMirrorRoute.eligibleForHome }

  func setInstalled(_ installed: Bool) {
    state.withLock { $0.installed = installed }
  }

  /// Takes the route for the exact Terminal owner. Repeated calls from that
  /// owner are the same admission (React StrictMode); any other holder,
  /// including a Mirror session or Files, refuses.
  func reserveTerminal(_ owner: String) -> Bool {
    state.withLock { state in
      guard state.installed, Self.eligible else { return false }
      if let terminal = state.terminal { return terminal == owner }
      guard state.mirrors.isEmpty, state.files == nil else { return false }
      state.terminal = owner
      return true
    }
  }

  /// Takes the route for the exact Files owner, or says which other session
  /// holds it. Never ends that session: the screen says "End Terminal first."
  /// or "Close Mirror first." and the person decides.
  func reserveFiles(_ token: String) -> FilesReservation {
    state.withLock { state in
      guard state.installed, Self.eligible else { return .unavailable }
      if let files = state.files { return files == token ? .reserved : .blocked }
      if state.terminal != nil { return .blockedByTerminal }
      guard state.mirrors.isEmpty else { return .blockedByMirror }
      state.files = token
      return .reserved
    }
  }

  /// Adds one exact Mirror token while no Terminal owner and no Files owner
  /// holds the route.
  func acquireMirror() -> Token? {
    state.withLock { state in
      guard state.installed, state.terminal == nil, state.files == nil else { return nil }
      let token = Token.mirror(UUID().uuidString)
      state.mirrors.insert(token.id)
      return token
    }
  }

  func release(_ token: Token) {
    state.withLock { state in
      switch token.kind {
      case .mirror: state.mirrors.remove(token.id)
      case .terminal: if state.terminal == token.id { state.terminal = nil }
      case .files: if state.files == token.id { state.files = nil }
      }
    }
  }
}

/// The one exact, one-use Terminal owner. JS reserves the tuple before it
/// renders the view; the native view claims it once. Cancel, End and module
/// loss retire it irreversibly, and a real detach retires the owner so no late
/// mount can revive it.
///
/// The reservation is independent of the Mirror link and of the Home route's
/// focus object: it exists only while this process's AppShareMirror module is
/// live and the view that claimed it is attached. It is bound to the exact
/// module admission that admitted it; a replacement never overwrites it.
final class HomeTerminalAdmission: @unchecked Sendable {
  struct Owner: Equatable {
    let owner: String
    let macId: String
    let revision: String
    let generation: UInt64
  }

  private struct State {
    var reservation: Owner?
    var claimed = false
    var generation: UInt64 = 0
    var deliveries = DispatchGroup()
    var retired: Set<String> = []
    var admission: MirrorModuleLifecycle.Admission?
  }

  static let shared = HomeTerminalAdmission()

  private let state = OSAllocatedUnfairLock(initialState: State())

  private init() {}

  static func validToken(_ value: String, maxBytes: Int) -> Bool {
    !value.isEmpty && value.utf8.count <= maxBytes
      && value == value.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Reserves the exact tuple for this exact module admission and Home route.
  /// Repeated calls for the same live reservation are the same admission
  /// (React StrictMode), never a second one; a different admission is refused,
  /// never overwritten.
  func reserve(
    owner: String, macId: String, revision: String, admission: MirrorModuleLifecycle.Admission
  ) -> Bool {
    guard admission.failure == nil, Self.validToken(owner, maxBytes: 256),
      Self.validToken(macId, maxBytes: 1024), Self.validToken(revision, maxBytes: 1024)
    else { return false }
    return state.withLock { state in
      guard admission.failure == nil else { return false }
      if let current = state.reservation {
        guard current.owner == owner, current.macId == macId, current.revision == revision,
          state.admission === admission, !state.retired.contains(owner),
          admission.failure == nil
        else { return false }
        return HomeRouteGate.shared.reserveTerminal(owner)
      }
      guard !state.retired.contains(owner), HomeRouteGate.shared.reserveTerminal(owner) else {
        return false
      }
      state.generation &+= 1
      state.reservation = Owner(
        owner: owner, macId: macId, revision: revision, generation: state.generation)
      state.claimed = false
      state.admission = admission
      return true
    }
  }

  /// Claims the exact reservation for one native view. The second view cannot
  /// take it, and a reservation cancelled before it bound cannot start.
  func claim(owner: String, macId: String, revision: String) -> Owner? {
    state.withLock { state in
      guard !state.retired.contains(owner), state.admission?.failure == nil,
        let current = state.reservation, current.owner == owner, current.macId == macId,
        current.revision == revision, !state.claimed
      else { return nil }
      state.claimed = true
      return current
    }
  }

  /// True only while this exact claimed owner is live and unretired.
  func isActive(owner: String, generation: UInt64) -> Bool {
    state.withLock { state in
      guard !state.retired.contains(owner), state.claimed,
        state.admission?.failure == nil, let current = state.reservation,
        current.owner == owner, current.generation == generation
      else { return false }
      return true
    }
  }

  /// The last non-UI validity check and the socket handoff in one step: a
  /// synchronous Cancel, module loss or retirement cannot return between
  /// them. `commit` must be short and must not touch UI or take these locks.
  func whileActive(owner: String, generation: UInt64, _ commit: () -> Bool) -> Bool {
    state.withLock { state in
      guard !state.retired.contains(owner), state.claimed,
        let admission = state.admission, admission.failure == nil,
        let current = state.reservation, current.owner == owner,
        current.generation == generation
      else { return false }
      return admission.whileActive(commit)
    }
  }

  // VT output can synchronously generate a reply. Mark only the lifetime
  // under the admission lock, then release it before calling the renderer.
  @MainActor
  func deliver(_ owner: Owner, _ present: () -> Void) -> Bool {
    let admitted = state.withLock { state -> DispatchGroup? in
      guard state.claimed, state.reservation == owner, let admission = state.admission,
        admission.failure == nil else { return nil }
      state.deliveries.enter()
      return state.deliveries
    }
    guard let admitted else { return false }
    defer { admitted.leave() }
    present()
    return true
  }

  private static func clear(_ state: inout State, _ owner: String) -> DispatchGroup {
    let pending = state.deliveries
    state.deliveries = DispatchGroup()
    state.reservation = nil
    state.claimed = false
    state.admission = nil
    HomeRouteGate.shared.release(.terminal(owner))
    return pending
  }

  @discardableResult
  func retire(owner: String) -> Bool {
    let prior = state.withLock { state -> DispatchGroup? in
      state.retired.insert(owner)
      guard state.reservation?.owner == owner else { return nil }
      return Self.clear(&state, owner)
    }
    // A renderer failure can retire itself from inside its own delivery.
    if !Thread.isMainThread { prior?.wait() }
    return prior != nil
  }

  func retireEnded() -> [String] {
    let retired = state.withLock { state -> (String, DispatchGroup)? in
      guard let current = state.reservation, state.admission?.failure != nil else { return nil }
      state.retired.insert(current.owner)
      return (current.owner, Self.clear(&state, current.owner))
    }
    guard let (owner, prior) = retired else { return [] }
    if !Thread.isMainThread { prior.wait() }
    return [owner]
  }
}

/// The one exact Files owner, bound like the Terminal's: JS reserves the tuple
/// before the session dials, and cancel, close or module loss retires it
/// irreversibly. It shares `HomeRouteGate` with Mirror and Terminal, so only
/// one of the three runs on this phone; a refusal says which one is in the way
/// and never ends that session.
final class HomeFilesAdmission: @unchecked Sendable {
  struct Owner: Equatable {
    let owner: String
    let macId: String
    let revision: String
    let generation: UInt64
  }

  enum Reservation: Equatable {
    case reserved(Owner)
    case blockedByMirror
    case blockedByTerminal
    case blocked
    case unavailable
  }

  private struct State {
    var reservation: Owner?
    var generation: UInt64 = 0
    var retired: Set<String> = []
    var admission: MirrorModuleLifecycle.Admission?
  }

  static let shared = HomeFilesAdmission()
  private let state = OSAllocatedUnfairLock(initialState: State())

  private init() {}

  /// Reserves the exact tuple for this exact module admission and Home route.
  /// Repeated calls for the same live reservation are the same admission. A
  /// dead admission (background, module replacement) may be replaced for the
  /// same owner so the picks and the link reservation survive; a live one never.
  func reserve(
    owner: String, macId: String, revision: String, admission: MirrorModuleLifecycle.Admission
  ) -> Reservation {
    guard admission.failure == nil,
      HomeTerminalAdmission.validToken(owner, maxBytes: 256),
      HomeTerminalAdmission.validToken(macId, maxBytes: 1024),
      HomeTerminalAdmission.validToken(revision, maxBytes: 1024)
    else { return .unavailable }
    return state.withLock { state in
      guard admission.failure == nil else { return .unavailable }
      if let current = state.reservation {
        guard current.owner == owner, current.macId == macId, current.revision == revision,
          !state.retired.contains(owner)
        else { return .blocked }
        if state.admission !== admission {
          guard state.admission?.failure != nil else { return .blocked }
          state.admission = admission
        }
        switch HomeRouteGate.shared.reserveFiles("\(owner)#\(current.generation)") {
        case .reserved: return .reserved(current)
        case .blockedByMirror: return .blockedByMirror
        case .blockedByTerminal: return .blockedByTerminal
        case .blocked: return .blocked
        case .unavailable: return .unavailable
        }
      }
      guard !state.retired.contains(owner) else { return .blocked }
      // The generation is part of the gate token, so a late release of an old
      // attempt can never clear a newer reservation.
      state.generation &+= 1
      let candidate = Owner(
        owner: owner, macId: macId, revision: revision, generation: state.generation)
      switch HomeRouteGate.shared.reserveFiles("\(owner)#\(candidate.generation)") {
      case .reserved: break
      case .blockedByMirror: return .blockedByMirror
      case .blockedByTerminal: return .blockedByTerminal
      case .blocked: return .blocked
      case .unavailable: return .unavailable
      }
      state.reservation = candidate
      state.admission = admission
      return .reserved(candidate)
    }
  }

  /// True only while this exact reservation is live and unretired.
  func isActive(owner: String, generation: UInt64) -> Bool {
    state.withLock { state in
      guard !state.retired.contains(owner), state.admission?.failure == nil,
        let current = state.reservation, current.owner == owner,
        current.generation == generation
      else { return false }
      return true
    }
  }

  /// The last non-UI validity check and the socket handoff in one step.
  func whileActive(owner: String, generation: UInt64, _ commit: () -> Bool) -> Bool {
    state.withLock { state in
      guard !state.retired.contains(owner), state.admission?.failure == nil,
        let admission = state.admission, let current = state.reservation,
        current.owner == owner, current.generation == generation
      else { return false }
      return admission.whileActive(commit)
    }
  }

  private static func clear(_ state: inout State, _ current: Owner) {
    state.reservation = nil
    state.admission = nil
    // The exact generation: a late release of an old attempt never clears a newer one.
    HomeRouteGate.shared.release(.files("\(current.owner)#\(current.generation)"))
  }

  @discardableResult
  func retire(owner: String) -> Bool {
    state.withLock { state in
      state.retired.insert(owner)
      guard let current = state.reservation, current.owner == owner else { return false }
      Self.clear(&state, current)
      return true
    }
  }

  /// Frees the current reservation without retiring the owner: the same owner
  /// may reserve again for another Mac or pairing revision. Only `retire`, a
  /// close or an ended admission is final.
  @discardableResult
  func release(owner: String) -> Bool {
    state.withLock { state in
      guard let current = state.reservation, current.owner == owner else { return false }
      Self.clear(&state, current)
      return true
    }
  }

  func retireEnded() -> [String] {
    state.withLock { state in
      guard let current = state.reservation, state.admission?.failure != nil else { return [] }
      state.retired.insert(current.owner)
      Self.clear(&state, current)
      return [current.owner]
    }
  }
}
