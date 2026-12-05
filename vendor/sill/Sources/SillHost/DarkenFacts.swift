import Foundation

/// Facts the scoped gates and the screen sign-in relay can use without taking the rest of darkening with them.
enum DarkenFacts {
    /// One click-through curtain window that is up now: its window-server id and the process that raised it.
    struct RaisedCurtain: Equatable, Sendable {
        var windowID: UInt32
        var pid: Int32
    }

    /// The exact raised curtain is not occlusion. A different window of this process, or another process's window
    /// with the same id, still occludes. A missing pid or a zero id never matches.
    static func isExactRaisedCurtain(windowID: UInt32, pid: Int32?, curtains: [RaisedCurtain]) -> Bool {
        guard windowID > 0, let pid else { return false }
        return curtains.contains { $0.windowID == windowID && $0.pid == pid }
    }

    /// Accepted interactive Screen Sign-In input. `writtenAt` is the relay clock at the send, and settlement
    /// measures the window from that instant. `generation` is the attempt that accepted the write. Opening
    /// the relay and accepting the account do not create one.
    struct SignInWitness: Equatable, Sendable {
        var connection: ObjectIdentifier
        var attempt: String
        var epoch: UInt64
        var writtenAt: Double
        var generation: UInt64
    }

    /// The attempt a write, a pending raw unlock, or settlement is bound to.
    struct SignInAttempt: Equatable, Sendable {
        var connection: ObjectIdentifier
        var attempt: String
        var epoch: UInt64
        var generation: UInt64
    }

    /// A witness exists only for interactive input the fence accepted and the relay actually wrote.
    static func signInWitness(connection: ObjectIdentifier, attempt: String, epoch: UInt64,
                              interactiveInput: Bool, fenceAccepted: Bool, written: Bool,
                              writtenAt: Double = 0, generation: UInt64 = 0) -> SignInWitness? {
        guard interactiveInput, fenceAccepted, written, !attempt.isEmpty else { return nil }
        return SignInWitness(connection: connection, attempt: attempt, epoch: epoch, writtenAt: writtenAt,
                             generation: generation)
    }

    /// The witness attributes a settled unlock only for that same connection, attempt and epoch.
    static func signInAttributesUnlock(witness: SignInWitness?, connection: ObjectIdentifier, attempt: String, epoch: UInt64) -> Bool {
        guard let witness else { return false }
        return witness.connection == connection && witness.attempt == attempt && witness.epoch == epoch
    }

    /// The write credits the settled unlock when it is still that attempt and its own age is inside the window.
    /// Settlement does not move `writtenAt`.
    static func signInCreditsUnlock(witness: SignInWitness?, connection: ObjectIdentifier, attempt: String, epoch: UInt64,
                                    settledAt: Double, window: Double) -> Bool {
        guard signInAttributesUnlock(witness: witness, connection: connection, attempt: attempt, epoch: epoch),
              let witness else { return false }
        let age = settledAt - witness.writtenAt
        return age >= 0 && age <= window
    }

    /// What happens to an accepted write before the settled reading. The raw unlock removes the relay and keeps
    /// the write. A replacement, a revoke and a relock drop it. Expiry is the window at settlement.
    enum SignInFence: Equatable, Sendable {
        case rawUnlock
        case replacement
        case revoke
        case relock
    }

    static func keepsSignInWitness(_ fence: SignInFence) -> Bool {
        if case .rawUnlock = fence { return true }
        return false
    }

    /// The relay's end cause, not a blanket raw unlock. `raw-lock-fence` keeps the write only while the
    /// raw lock has already opened (the queued frame and the raw unlock). A viewer close, a gone session
    /// and an unknown end drop it even inside the window.
    static func signInEnd(_ cause: String, rawLocked: Bool) -> SignInFence {
        switch cause {
        case "confirmed-unlock", "handoff":
            return .rawUnlock
        case "raw-lock-fence":
            return rawLocked ? .relock : .rawUnlock
        default:
            return .revoke
        }
    }

    /// A write callback installs only for the live generation and the relay or the pending raw unlock of that
    /// same attempt. A callback queued across revoke, Stop or replacement does not.
    static func signInAcceptsWrite(liveGeneration: UInt64, eventGeneration: UInt64, relay: SignInAttempt?,
                                   pending: SignInAttempt?, connection: ObjectIdentifier, attempt: String,
                                   epoch: UInt64) -> Bool {
        guard liveGeneration == eventGeneration else { return false }
        let event = SignInAttempt(connection: connection, attempt: attempt, epoch: epoch, generation: eventGeneration)
        if let relay, relay == event { return true }
        if let pending, pending == event { return true }
        return false
    }

    /// Settlement credits the witness only when it is still the live attempt: the pending raw unlock or the
    /// relay, at the same generation. Comparing the witness with itself does not.
    static func signInSettles(witness: SignInWitness, liveGeneration: UInt64, pending: SignInAttempt?,
                              relay: SignInAttempt?) -> Bool {
        guard witness.generation == liveGeneration else { return false }
        let event = SignInAttempt(connection: witness.connection, attempt: witness.attempt, epoch: witness.epoch,
                                  generation: witness.generation)
        if let pending, pending == event { return true }
        if let relay, relay == event { return true }
        return false
    }

    /// What a raw fence look means for the attempt that is open now. A locked sample that still carries a pending
    /// unlock is the earlier look the fence keeps, not a new lock. Read loss is never an unlock.
    enum RawWitness: Equatable, Sendable { case no, pending, own }
    enum FenceKind: Equatable, Sendable {
        case pendingUnlock
        case rawUnlock
        case relock
        case readLoss
        case steady
    }

    /// The attempt settlement and the write callback share. The write is stored here before the callback returns.
    /// Settlement retires it in the same lock, including when no write arrived.
    struct SignInBook: Equatable, Sendable {
        var generation: UInt64 = 0
        var witness: SignInWitness?
        var pending: SignInAttempt?
        var relay: SignInAttempt?
        /// A viewer close, a session loss, a relock or a read loss. Settlement will not credit over it.
        var terminal: SignInFence?
        /// The fence transition bound to this attempt when it was observed. A later end does not re-read the lock.
        var observed: FenceKind?
        /// Looks the producer recorded, in that order, before a deferred consumer or settlement runs.
        var queuedLooks: [FenceLook] = []
    }

    static func classifyFence(rawLocked: Bool, unlock: RawWitness, attemptEpoch: UInt64?, fenceEpoch: UInt64) -> FenceKind {
        if rawLocked, unlock == .pending { return .pendingUnlock }
        if !rawLocked, unlock == .pending || unlock == .own { return .rawUnlock }
        if !rawLocked, unlock == .no { return .readLoss }
        if rawLocked, let attemptEpoch, fenceEpoch != attemptEpoch { return .relock }
        return .steady
    }

    /// A queued frame. An exact viewer close or a session loss is terminal before any raw-unlock preserve.
    static func frameDisposition(viewerClose: Bool, sessionLost: Bool, confirmedUnlock: Bool,
                                rawLocked: Bool, unlock: RawWitness, readingLocked: Bool) -> SignInFence {
        if viewerClose || sessionLost { return .revoke }
        if confirmedUnlock { return .rawUnlock }
        if rawLocked, unlock == .pending { return .rawUnlock }
        if !rawLocked, readingLocked, unlock == .pending || unlock == .own { return .rawUnlock }
        if !rawLocked, unlock == .no { return .revoke }
        return .relock
    }

    static func dropAttempt(_ book: inout SignInBook, connection: ObjectIdentifier? = nil, attempt: String? = nil) {
        if let connection {
            let witnessHit = book.witness?.connection == connection && (attempt == nil || book.witness?.attempt == attempt)
            let pendingHit = book.pending?.connection == connection && (attempt == nil || book.pending?.attempt == attempt)
            let relayHit = book.relay?.connection == connection && (attempt == nil || book.relay?.attempt == attempt)
            guard witnessHit || pendingHit || relayHit else { return }
        }
        book.generation &+= 1
        book.pending = nil
        book.relay = nil
        if let witness = book.witness {
            if let connection, witness.connection != connection { return }
            if let attempt, witness.attempt != attempt { return }
            book.witness = nil
        }
    }

    @discardableResult
    static func beginAttempt(_ book: inout SignInBook, connection: ObjectIdentifier, attempt: String, epoch: UInt64) -> UInt64 {
        dropAttempt(&book)
        book.terminal = nil
        book.observed = nil
        book.witness = nil
        book.pending = nil
        book.queuedLooks.removeAll()
        let generation = book.generation
        book.relay = SignInAttempt(connection: connection, attempt: attempt, epoch: epoch, generation: generation)
        return generation
    }

    /// Records the send. False once this generation was retired, replaced, or closed.
    @discardableResult
    static func acceptWrite(_ book: inout SignInBook, connection: ObjectIdentifier, attempt: String, epoch: UInt64,
                            writtenAt: Double, generation: UInt64) -> Bool {
        guard generation == book.generation else { return false }
        if let terminal = book.terminal, !keepsSignInWitness(terminal) { return false }
        let event = SignInAttempt(connection: connection, attempt: attempt, epoch: epoch, generation: generation)
        guard book.relay == event || book.pending == event else { return false }
        guard let witness = signInWitness(connection: connection, attempt: attempt, epoch: epoch,
                                          interactiveInput: true, fenceAccepted: true, written: true,
                                          writtenAt: writtenAt, generation: generation) else { return false }
        book.witness = witness
        return true
    }

    /// The send and the timestamp share the attempt's lock. Settlement cannot retire the attempt between them.
    /// The clock is read only after the attempt is still the live one, and only a send that returns is stored.
    @discardableResult
    static func commitSend(_ book: inout SignInBook, connection: ObjectIdentifier, attempt: String, epoch: UInt64,
                          generation: UInt64, clock: () -> Double, send: () -> Bool) -> Bool {
        guard generation == book.generation else { return false }
        if let terminal = book.terminal, !keepsSignInWitness(terminal) { return false }
        let event = SignInAttempt(connection: connection, attempt: attempt, epoch: epoch, generation: generation)
        guard book.relay == event || book.pending == event else { return false }
        let writtenAt = clock()
        guard send() else { return false }
        guard let witness = signInWitness(connection: connection, attempt: attempt, epoch: epoch,
                                          interactiveInput: true, fenceAccepted: true, written: true,
                                          writtenAt: writtenAt, generation: generation) else { return false }
        book.witness = witness
        return true
    }

    /// The live relay or the pending write for this connection and token, after the relay object is gone.
    static func currentAttempt(_ book: SignInBook, connection: ObjectIdentifier, attempt: String) -> SignInAttempt? {
        if let relay = book.relay, relay.connection == connection, relay.attempt == attempt { return relay }
        if let pending = book.pending, pending.connection == connection, pending.attempt == attempt { return pending }
        if let witness = book.witness, witness.connection == connection, witness.attempt == attempt {
            return SignInAttempt(connection: witness.connection, attempt: witness.attempt, epoch: witness.epoch,
                                generation: witness.generation)
        }
        return nil
    }

    /// Consumes the attempt. An empty book still retires, so a write that arrives afterwards cannot install.
    static func settle(_ book: inout SignInBook, settledAt: Double, window: Double) -> SignInWitness? {
        let generation = book.witness?.generation ?? book.pending?.generation ?? book.relay?.generation
        if let generation { applyRecordedLooks(&book, generation: generation) }
        let witness = book.witness
        let event = witness.map {
            SignInAttempt(connection: $0.connection, attempt: $0.attempt, epoch: $0.epoch, generation: $0.generation)
        }
        let terminalBlocks = book.terminal.map { !keepsSignInWitness($0) } ?? false
        let blocked = terminalBlocks || book.observed == .relock || book.observed == .readLoss
        let bound = event != nil && (book.pending == event || book.relay == event)
        let credits = witness != nil && !blocked && bound && witness?.generation == book.generation
            && signInCreditsUnlock(witness: witness, connection: witness!.connection, attempt: witness!.attempt,
                                  epoch: witness!.epoch, settledAt: settledAt, window: window)
        let credited = credits ? witness : nil
        book.generation &+= 1
        book.witness = nil
        book.pending = nil
        book.relay = nil
        book.terminal = nil
        book.observed = nil
        return credited
    }

    @discardableResult
    static func queuedFrame(_ book: inout SignInBook, viewerClose: Bool, sessionLost: Bool, confirmedUnlock: Bool,
                           rawLocked: Bool, unlock: RawWitness, readingLocked: Bool, attempt: SignInAttempt) -> SignInFence {
        let end = frameDisposition(viewerClose: viewerClose, sessionLost: sessionLost, confirmedUnlock: confirmedUnlock,
                                  rawLocked: rawLocked, unlock: unlock, readingLocked: readingLocked)
        if keepsSignInWitness(end) {
            if let terminal = book.terminal, !keepsSignInWitness(terminal) { return terminal }
            book.pending = attempt
            book.terminal = .rawUnlock
            return .rawUnlock
        }
        book.terminal = end == .relock ? .relock : .revoke
        dropAttempt(&book, connection: attempt.connection, attempt: attempt.attempt)
        return book.terminal ?? .revoke
    }

    @discardableResult
    static func observeFence(_ book: inout SignInBook, rawLocked: Bool, unlock: RawWitness, fenceEpoch: UInt64) -> FenceKind {
        let attemptEpoch = book.witness?.epoch ?? book.pending?.epoch ?? book.relay?.epoch
        let kind = classifyFence(rawLocked: rawLocked, unlock: unlock, attemptEpoch: attemptEpoch, fenceEpoch: fenceEpoch)
        guard book.relay != nil || book.witness != nil || book.pending != nil else { return kind }
        let supersedes = kind == .relock || kind == .readLoss
        if let observed = book.observed, observed != .steady, !supersedes { return observed }
        guard kind != .steady else { return book.observed ?? kind }
        book.observed = kind
        if supersedes {
            book.terminal = kind == .relock ? .relock : .revoke
            dropAttempt(&book)
            return kind
        }
        if let terminal = book.terminal, !keepsSignInWitness(terminal) { return kind }
        switch kind {
        case .pendingUnlock, .rawUnlock:
            if let relay = book.relay { book.pending = relay }
            book.terminal = .rawUnlock
        case .relock:
            book.terminal = .relock
            dropAttempt(&book)
        case .readLoss:
            book.terminal = .revoke
            dropAttempt(&book)
        case .steady:
            break
        }
        return kind
    }

    /// The relay's end uses the transition already bound to this attempt. It does not sample the lock again.
    @discardableResult
    static func relayEnded(_ book: inout SignInBook, cause: String, attempt: SignInAttempt) -> SignInFence {
        if let terminal = book.terminal, !keepsSignInWitness(terminal) {
            book.relay = nil
            return terminal
        }
        let end: SignInFence
        if cause == "raw-lock-fence", let observed = book.observed {
            switch observed {
            case .pendingUnlock, .rawUnlock: end = .rawUnlock
            case .relock: end = .relock
            case .readLoss: end = .revoke
            case .steady: end = .relock
            }
        } else if cause == "raw-lock-fence" {
            end = .relock
        } else {
            end = signInEnd(cause, rawLocked: book.observed == .relock)
        }
        if keepsSignInWitness(end) {
            book.pending = attempt
            book.relay = nil
            book.terminal = .rawUnlock
        } else {
            book.terminal = end == .relock ? .relock : .revoke
            dropAttempt(&book, connection: attempt.connection, attempt: attempt.attempt)
            book.relay = nil
        }
        return book.terminal ?? end
    }

    /// One raw-fence look, captured when the fence changed. `generation` is the attempt it may invalidate.
    /// `epoch` is that fence's position. A later attempt does not take an earlier look.
    struct FenceLook: Equatable, Sendable {
        var rawLocked: Bool
        var unlock: RawWitness
        var epoch: UInt64
        var generation: UInt64
    }

    /// The producer records the look before any deferred consumer or settlement runs.
    @discardableResult
    static func recordLook(_ book: inout SignInBook, rawLocked: Bool, unlock: RawWitness, fenceEpoch: UInt64) -> FenceLook {
        let look = FenceLook(rawLocked: rawLocked, unlock: unlock, epoch: fenceEpoch, generation: book.generation)
        book.queuedLooks.append(look)
        return look
    }

    /// Settlement and a late consumer apply only the looks recorded for this attempt, in producer order.
    /// A look from an earlier fence position does not touch an attempt opened later.
    static func applyRecordedLooks(_ book: inout SignInBook, generation: UInt64) {
        let mine = book.queuedLooks.filter { $0.generation == generation }
        book.queuedLooks.removeAll { $0.generation == generation }
        for look in mine { _ = deliverLook(&book, look: look) }
    }

    /// A deferred look. It changes the book only when it is still the attempt and fence position it was recorded for.
    @discardableResult
    static func deliverLook(_ book: inout SignInBook, look: FenceLook) -> FenceKind {
        let attemptGeneration = book.witness?.generation ?? book.pending?.generation ?? book.relay?.generation
        let attemptEpoch = book.witness?.epoch ?? book.pending?.epoch ?? book.relay?.epoch
        let kind = classifyFence(rawLocked: look.rawLocked, unlock: look.unlock, attemptEpoch: attemptEpoch, fenceEpoch: look.epoch)
        guard let attemptGeneration, look.generation == attemptGeneration else { return kind }
        if let attemptEpoch, look.epoch < attemptEpoch { return kind }
        return observeFence(&book, rawLocked: look.rawLocked, unlock: look.unlock, fenceEpoch: look.epoch)
    }

    /// Applies producer-captured looks in order. A terminal look lands even when a later look is already queued behind it.
    static func applyQueuedLooks(_ book: inout SignInBook, looks: [FenceLook]) {
        for look in looks {
            _ = observeFence(&book, rawLocked: look.rawLocked, unlock: look.unlock, fenceEpoch: look.epoch)
        }
    }

    /// Attempt-owned state. The relay queue records a write before returning; settlement takes the same lock.
    final class SignInLedger: @unchecked Sendable {
        private let lock = NSLock()
        private var book = SignInBook()

        func generation() -> UInt64 {
            lock.lock(); defer { lock.unlock() }
            return book.generation
        }

        @discardableResult
        func begin(connection: ObjectIdentifier, attempt: String, epoch: UInt64) -> UInt64 {
            lock.lock(); defer { lock.unlock() }
            return DarkenFacts.beginAttempt(&book, connection: connection, attempt: attempt, epoch: epoch)
        }

        @discardableResult
        func accept(connection: ObjectIdentifier, attempt: String, epoch: UInt64, writtenAt: Double, generation: UInt64) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return DarkenFacts.acceptWrite(&book, connection: connection, attempt: attempt, epoch: epoch,
                                           writtenAt: writtenAt, generation: generation)
        }

        /// Holds the attempt lock across the clock and the send. A settlement on this ledger waits until the write is stored.
        @discardableResult
        func commitSend(connection: ObjectIdentifier, attempt: String, epoch: UInt64, generation: UInt64,
                       clock: () -> Double, send: () -> Bool) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return DarkenFacts.commitSend(&book, connection: connection, attempt: attempt, epoch: epoch,
                                         generation: generation, clock: clock, send: send)
        }

        func current(connection: ObjectIdentifier, attempt: String) -> SignInAttempt? {
            lock.lock(); defer { lock.unlock() }
            return DarkenFacts.currentAttempt(book, connection: connection, attempt: attempt)
        }

        func settle(settledAt: Double, window: Double) -> SignInWitness? {
            lock.lock(); defer { lock.unlock() }
            return DarkenFacts.settle(&book, settledAt: settledAt, window: window)
        }

        @discardableResult
        func queued(viewerClose: Bool, sessionLost: Bool, confirmedUnlock: Bool, rawLocked: Bool, unlock: RawWitness,
                   readingLocked: Bool, attempt: SignInAttempt) -> SignInFence {
            lock.lock(); defer { lock.unlock() }
            return DarkenFacts.queuedFrame(&book, viewerClose: viewerClose, sessionLost: sessionLost,
                                          confirmedUnlock: confirmedUnlock, rawLocked: rawLocked, unlock: unlock,
                                          readingLocked: readingLocked, attempt: attempt)
        }

        @discardableResult
        func observe(rawLocked: Bool, unlock: RawWitness, fenceEpoch: UInt64) -> FenceKind {
            lock.lock(); defer { lock.unlock() }
            return DarkenFacts.observeFence(&book, rawLocked: rawLocked, unlock: unlock, fenceEpoch: fenceEpoch)
        }

        /// The consumer applies every look the producer queued, in that order, after the hop.
        func applyQueued(looks: [FenceLook]) {
            lock.lock(); defer { lock.unlock() }
            DarkenFacts.applyQueuedLooks(&book, looks: looks)
        }

        /// Records a look on the producer side. Settlement consumes it even if the deferred consumer has not run.
        @discardableResult
        func record(rawLocked: Bool, unlock: RawWitness, fenceEpoch: UInt64) -> FenceLook {
            lock.lock(); defer { lock.unlock() }
            return DarkenFacts.recordLook(&book, rawLocked: rawLocked, unlock: unlock, fenceEpoch: fenceEpoch)
        }

        /// The ordering point shared with raw-fence publication. The fence lock is taken only inside `body`.
        func whileLocked(_ body: () -> Void) {
            lock.lock(); defer { lock.unlock() }
            body()
        }

        /// Records while `whileLocked` already holds this lock. A second lock here would deadlock.
        @discardableResult
        func recordHeld(rawLocked: Bool, unlock: RawWitness, fenceEpoch: UInt64) -> FenceLook {
            DarkenFacts.recordLook(&book, rawLocked: rawLocked, unlock: unlock, fenceEpoch: fenceEpoch)
        }

        /// Publication and settlement share this lock, so a read loss cannot be visible before it is attributed.
        func attributeThenSettle(rawLocked: Bool, unlock: RawWitness, fenceEpoch: UInt64,
                                settledAt: Double, window: Double) -> SignInWitness? {
            lock.lock(); defer { lock.unlock() }
            _ = DarkenFacts.recordLook(&book, rawLocked: rawLocked, unlock: unlock, fenceEpoch: fenceEpoch)
            return DarkenFacts.settle(&book, settledAt: settledAt, window: window)
        }

        /// A delayed look. A newer attempt, or a look from an earlier fence, is left alone.
        @discardableResult
        func deliver(_ look: FenceLook) -> FenceKind {
            lock.lock(); defer { lock.unlock() }
            book.queuedLooks.removeAll { $0 == look }
            return DarkenFacts.deliverLook(&book, look: look)
        }

        @discardableResult
        func ended(cause: String, attempt: SignInAttempt) -> SignInFence {
            lock.lock(); defer { lock.unlock() }
            return DarkenFacts.relayEnded(&book, cause: cause, attempt: attempt)
        }

        func drop(connection: ObjectIdentifier? = nil, attempt: String? = nil) {
            lock.lock(); defer { lock.unlock() }
            DarkenFacts.dropAttempt(&book, connection: connection, attempt: attempt)
        }
    }
}

/// The click-through curtains that are up, so the scoped gates can skip those exact windows and nothing else.
enum RaisedCurtainRegistry {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stored: [DarkenFacts.RaisedCurtain] = []

    static func replace(_ curtains: [DarkenFacts.RaisedCurtain]) {
        lock.lock()
        stored = curtains
        lock.unlock()
    }

    static func current() -> [DarkenFacts.RaisedCurtain] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}
