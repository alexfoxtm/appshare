import Foundation
import os

/// Expo events invalidate admission synchronously, before MainActor cleanup can run.
final class MirrorModuleLifecycle: Sendable {
  final class Admission: Sendable {
    private let ended = OSAllocatedUnfairLock<MirrorModuleError?>(initialState: nil)

    var failure: MirrorModuleError? { ended.withLock { $0 } }

    func whileActive(_ commit: () -> Bool) -> Bool {
      ended.withLock { $0 == nil && commit() }
    }

    fileprivate func end(_ error: MirrorModuleError) {
      ended.withLock { $0 = error }
    }
  }

  private struct State {
    var owner: UUID?
    var backgrounded = false
    var admission: Admission?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  func activate(_ owner: UUID) {
    state.withLock {
      guard $0.owner != owner else { return }
      $0.admission?.end(.moduleReplaced)
      $0.owner = owner
      $0.admission = $0.backgrounded ? nil : Admission()
    }
  }

  func isOwner(_ owner: UUID) -> Bool {
    state.withLock { $0.owner == owner }
  }

  func admission(for owner: UUID) -> Result<Admission, MirrorModuleError> {
    state.withLock {
      guard $0.owner == owner else { return .failure(.moduleInactive) }
      guard let admission = $0.admission else { return .failure(.appBackgrounded) }
      return .success(admission)
    }
  }

  func enterBackground(_ owner: UUID) {
    state.withLock {
      guard $0.owner == owner else { return }
      $0.backgrounded = true
      $0.admission?.end(.appBackgrounded)
      $0.admission = nil
    }
  }

  func enterForeground(_ owner: UUID) {
    state.withLock {
      guard $0.owner == owner, $0.backgrounded else { return }
      $0.backgrounded = false
      $0.admission = Admission()
    }
  }

  func destroy(_ owner: UUID) {
    state.withLock {
      guard $0.owner == owner else { return }
      $0.owner = nil
      $0.admission?.end(.moduleDestroyed)
      $0.admission = nil
    }
  }
}

/// A navigation focus lifetime, independent of the connection it can use.
final class MirrorRouteFocus: Sendable {
  let id = UUID().uuidString
  let macId: String
  private let active = OSAllocatedUnfairLock(initialState: true)

  init(macId: String) { self.macId = macId }

  var isActive: Bool { active.withLock { $0 } }

  func retire() {
    active.withLock { $0 = false }
  }

  // The synchronous blur and the actual socket handoff share this lock.
  func whileActive(_ commit: () -> Bool) -> Bool {
    active.withLock { $0 && commit() }
  }
}
