import Foundation

// Adapted from AppShare's Apache-2.0 Sill sources (iOSClient/AppleFileSender.swift).
// See apps/mobile/modules/appshare-network/README.md for the upstream notice.

/// One picker handoff owned by exactly one caller token. Pure state, so a probe can
/// drive every terminal case without UIKit or a picker.
struct AppShareFileSessionState: Equatable {
    let owner: UUID
    private(set) var isCancelled = false
    private(set) var isConsumed = false

    init(owner: UUID) { self.owner = owner }

    /// The first callback of the live owner wins. A cancelled or consumed session
    /// refuses every later callback, including the picker's own dismissal.
    mutating func consume(_ callbackOwner: UUID) -> Bool {
        guard !isCancelled, !isConsumed, callbackOwner == owner else { return false }
        isConsumed = true
        return true
    }

    mutating func cancel() { isCancelled = true }
}

/// Thread-safe owner of one handoff: cancel and the picker callback may race, and
/// exactly one of them may proceed to read or write files.
final class AppShareFileSession: @unchecked Sendable {
    let owner: UUID
    private let lock = NSLock()
    private var state: AppShareFileSessionState

    init(owner: UUID) {
        self.owner = owner
        state = AppShareFileSessionState(owner: owner)
    }

    var isCancelled: Bool { lock.withLock { state.isCancelled } }

    func consume(_ callbackOwner: UUID) -> Bool { lock.withLock { state.consume(callbackOwner) } }

    func cancel() { lock.withLock { state.cancel() } }
}
