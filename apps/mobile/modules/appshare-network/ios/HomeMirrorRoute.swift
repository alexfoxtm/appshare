import Foundation
import Network
import os

public enum HomeMirrorRouteError: Error {
    case unavailable, ambiguous, identityUnavailable, pinMismatch, protocolMismatch, connectionFailed, timeout
}

protocol HomeMirrorObservation {
    var savedOwner: HomeAuthorization { get }
    var advertisedMacID: String { get }
    var isCurrent: Bool { get }
}

extension LANRouteLease: HomeMirrorObservation {
    var advertisedMacID: String { saved.macID }
}

/// One ready Home route and its exact browser use. Closing it closes the
/// session exactly once and then releases that use.
public final class HomeMirrorConnection: @unchecked Sendable {
    private enum Source {
        case lan(LANAuthenticatedSession)
        case saved(SessionDialerSession, generation: UInt64)
    }
    private let source: Source
    private let releaseBrowser: OSAllocatedUnfairLock<(@Sendable () -> Void)?>
    private let pathToken: UInt64

    fileprivate init(session: LANAuthenticatedSession, pathToken: UInt64,
                     releaseBrowser: @escaping @Sendable () -> Void) {
        source = .lan(session)
        self.pathToken = pathToken
        self.releaseBrowser = OSAllocatedUnfairLock(initialState: releaseBrowser)
    }

    fileprivate init(session: SessionDialerSession, generation: UInt64, pathToken: UInt64,
                     releaseBrowser: @escaping @Sendable () -> Void) {
        source = .saved(session, generation: generation)
        self.pathToken = pathToken
        self.releaseBrowser = OSAllocatedUnfairLock(initialState: releaseBrowser)
    }

    /// The ready connection while its exact owner is still live. A saved
    /// pairing keeps its bridge (and so its one-use token) until `close`.
    public func connectionIfCurrent() -> NWConnection? {
        switch source {
        case .lan(let session):
            return session.connectionIfCurrent()
        case .saved(let session, let generation):
            // Stop/Logout retires the generation the dial was admitted under.
            guard NetworkEngine.generationIsCurrent(generation) else { return nil }
            return session.isReleased ? nil : session.connection
        }
    }

    public func close() {
        let release = releaseBrowser.withLock { held in
            let release = held
            held = nil
            return release
        }
        guard let release else { return }
        switch source {
        case .lan(let session): session.close()
        case .saved(let session, _): session.release()
        }
        HomePathStatus.clear(pathToken)
        release()
    }

    deinit { close() }
}

public final class HomeMirrorRoute: @unchecked Sendable {
    public static let shared = HomeMirrorRoute()
    public static var eligibleForHome: Bool { HomePolicy.eligible }

    private let lock = NSLock()
    private var browser: LANBrowseSource?
    private var users = Set<UUID>()
    private let dialQueue = DispatchQueue(label: "dev.appshare.home-route.dial")

    /// One resolution is bounded to this many eligible online Macs; each is
    /// dialed with the saved pin under the one absolute deadline. A candidate
    /// gets at most `resolvedAttempt` seconds so one unreachable Mac cannot
    /// consume the budget of the others.
    private static let maxResolvedPeers = 8
    private static let resolvedAttempt: TimeInterval = 4

    private init() {}

    public func select(macId: String, revision: String) async throws -> HomeSelection {
        let owner = try await HomePairingStore.shared.capture(macId, revision)
        return HomeSelection(owner)
    }

    public func open(macId: String, revision: String, deadline: ContinuousClock.Instant, isCurrent: @escaping @Sendable () -> Bool)
        async throws -> HomeMirrorConnection
    {
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        let saved = try await HomePairingStore.shared.capture(macId, revision)
        try Task.checkCancellation()
        guard isCurrent(), saved.isCurrent else { throw CancellationError() }
        guard ContinuousClock.now < deadline else { throw HomeMirrorRouteError.timeout }
        // One generation for the whole attempt: Stop/Logout retires it, so a
        // pending dial can never hand a socket to a restarted engine.
        let generation = NetworkEngine.currentGeneration
        let keep: @Sendable () -> Bool = { isCurrent() && saved.isCurrent }
        let networkCurrent: @Sendable () -> Bool = { keep() && NetworkEngine.generationIsCurrent(generation) }
        let use = UUID()
        let source = acquire(use)
        do {
            // LAN is preferred. The fallback below is reached only when this
            // window produced no usable LAN observation at all: a lease that
            // fails pin, ALPN, staleness, ambiguity or cancellation throws.
            let browseDeadline = min(deadline, ContinuousClock.now.advanced(by: .seconds(3)))
            while keep(), ContinuousClock.now < browseDeadline {
                try Task.checkCancellation()
                let observations = await source.routeLeases(for: saved)
                try Task.checkCancellation()
                guard keep(), ContinuousClock.now < browseDeadline else { break }
                if let lease = try Self.exactLease(observations, for: saved) {
                    let openStarted = DispatchTime.now().uptimeNanoseconds
                    let session = try await LANSessionOpener.open(
                        lease: lease, isCurrent: keep, identityIfPresent: { saved.identity() })
                    // The session open is the measured round trip to the Mac:
                    // TCP connect plus the pinned TLS handshake. Not a ping.
                    let openedMs = Int((DispatchTime.now().uptimeNanoseconds &- openStarted) / 1_000_000)
                    do {
                        guard try await HomePairingStore.shared.capture(macId, revision) === saved else {
                            throw HomeMirrorRouteError.unavailable
                        }
                        let current = await source.routeLeases(for: saved)
                        try Task.checkCancellation()
                        guard isCurrent() else { throw CancellationError() }
                        guard ContinuousClock.now < deadline else { throw HomeMirrorRouteError.timeout }
                        guard keep(), try Self.exactLease(current, for: saved) === lease else {
                            throw HomeMirrorRouteError.unavailable
                        }
                        let pathToken = HomePathStatus.begin(HomePathObservation(
                            kind: .local,
                            interface: session.interfaceKind,
                            localAddress: session.localAddress,
                            peerAddress: session.peerAddress,
                            generation: generation))
                        // The local LAN session dials the Mac directly over TLS/TCP.
                        HomePathStatus.noteSample(token: pathToken, rttMs: openedMs, transport: "tcp")
                        return HomeMirrorConnection(
                            session: session, pathToken: pathToken,
                            releaseBrowser: { self.release(use) })
                    } catch {
                        session.close()
                        throw error
                    }
                }
                // A terminal platform state can never produce a lease: leave
                // at once so the away fallback keeps the rest of Mirror's
                // deadline. Break, never throw: an error here skips the
                // fallback, while Android catches UNAVAILABLE and dials it.
                if source.isExhausted { break }
                try await Task.sleep(until: min(browseDeadline, ContinuousClock.now.advanced(by: .milliseconds(150))),
                                     clock: .continuous)
            }
            try Task.checkCancellation()
            guard keep() else { throw CancellationError() }
            guard ContinuousClock.now < deadline else { throw HomeMirrorRouteError.timeout }
            // The LAN window is over: release the browser BEFORE the overlay
            // dial, as Android does, so a second open cannot start a parallel
            // LAN session while this one dials the fallback. release is
            // idempotent, so the catch paths below stay correct.
            release(use)
            let opened = try await Self.openSaved(
                saved: saved, macId: macId, revision: revision, deadline: deadline,
                keep: networkCurrent, dialQueue: dialQueue)
            let pathToken = HomePathStatus.begin(HomePathObservation(
                kind: .overlay, interface: "unknown",
                localAddress: nil, peerAddress: nil, generation: generation,
                peer: opened.peer))
            return HomeMirrorConnection(
                session: opened.session, generation: generation, pathToken: pathToken, releaseBrowser: {})
        } catch let error as LANSessionOpenError {
            release(use)
            throw Self.openFailure(error)
        } catch {
            release(use)
            throw error
        }
    }

    static func openFailure(_ error: LANSessionOpenError) -> HomeMirrorRouteError {
        switch error {
        case .stale, .noPath: return .unavailable
        case .identityUnavailable: return .identityUnavailable
        case .timeout: return .timeout
        case .pinMismatch: return .pinMismatch
        case .alpnMismatch: return .protocolMismatch
        case .transport: return .connectionFailed
        }
    }

    static func exactLease<Observation: HomeMirrorObservation>(
        _ observations: [Observation], for saved: HomeAuthorization
    ) throws -> Observation? {
        let matching = observations.filter {
            $0.savedOwner === saved && $0.advertisedMacID == saved.record.macID && $0.isCurrent
        }
        guard matching.count < 2 else { throw HomeMirrorRouteError.ambiguous }
        return matching.first
    }

    // MARK: - The saved pairing over the embedded network

    /// One ready saved-Mac session and the exact engine peer that served it.
    /// The peer is the dial that succeeded, whether it was the row's own
    /// overlay peer or one resolved candidate; nothing is matched by name.
    private struct SavedOpen {
        let session: SessionDialerSession
        let peer: String
    }

    /// Dials the exact saved Mac without a LAN observation. A Network row uses
    /// its exact overlay peer; a row without one resolves eligible online Macs
    /// from the current running engine status and still accepts only the saved
    /// pin at TLS. No start, login, name match or sole-peer guess is involved.
    private static func openSaved(
        saved: HomeAuthorization, macId: String, revision: String,
        deadline: ContinuousClock.Instant, keep: @escaping @Sendable () -> Bool,
        dialQueue: DispatchQueue
    ) async throws -> SavedOpen {
        try Task.checkCancellation()
        guard keep() else { throw CancellationError() }
        guard ContinuousClock.now < deadline else { throw HomeMirrorRouteError.timeout }
        guard let identity = saved.identity() else { throw HomeMirrorRouteError.identityUnavailable }
        let pin = saved.record.pin
        guard pin.count == 32 else { throw HomeMirrorRouteError.pinMismatch }
        let exactPeer = saved.record.overlay.flatMap { $0.peer.isEmpty ? nil : $0.peer }
        let peers: [String]
        if let overlay = saved.record.overlay, !overlay.peer.isEmpty {
            guard Base64URL.decode(overlay.fingerprint) == pin else {
                throw HomeMirrorRouteError.pinMismatch
            }
            peers = [overlay.peer]
        } else if saved.record.source == "wifi" {
            peers = try await resolutionCandidates(deadline: deadline, keep: keep)
        } else {
            // A legacy projection has no embedded peer of its own.
            throw HomeMirrorRouteError.unavailable
        }

        var lastFailure = HomeMirrorRouteError.unavailable
        for peer in peers {
            try Task.checkCancellation()
            guard keep() else { throw CancellationError() }
            guard ContinuousClock.now < deadline else { throw HomeMirrorRouteError.timeout }
            do {
                let session = try await dialPinned(
                    peer: peer, pin: pin, identity: identity, deadline: deadline,
                    keep: keep, owner: saved, queue: dialQueue,
                    cap: exactPeer == nil ? resolvedAttempt : PairingWire.wholeDial)
                do {
                    // The connection is handed over only to the same owner,
                    // revision and engine generation that admitted this dial.
                    try Task.checkCancellation()
                    guard keep() else { throw CancellationError() }
                    guard ContinuousClock.now < deadline else { throw HomeMirrorRouteError.timeout }
                    guard try await HomePairingStore.shared.capture(macId, revision) === saved else {
                        throw HomeMirrorRouteError.unavailable
                    }
                    guard keep() else { throw CancellationError() }
                    return SavedOpen(session: session, peer: peer)
                } catch {
                    session.release()
                    throw error
                }
            } catch let error as DialError {
                switch error {
                case .identityMismatch:
                    // The pin is the only identity: a different Mac is not a
                    // mismatch of the saved one unless its peer was exact.
                    if let exactPeer, exactPeer == peer { throw HomeMirrorRouteError.pinMismatch }
                    lastFailure = .unavailable
                case .tlsFailed:
                    lastFailure = .connectionFailed
                case .bridgeUnavailable:
                    lastFailure = .unavailable
                case .alpnMismatch, .helloRequired:
                    throw HomeMirrorRouteError.protocolMismatch
                case .identityUnavailable:
                    throw HomeMirrorRouteError.identityUnavailable
                case .timeout:
                    // A per-candidate cap may expire while the absolute
                    // deadline still leaves room for the next Mac.
                    if ContinuousClock.now >= deadline { throw HomeMirrorRouteError.timeout }
                    lastFailure = .timeout
                case .cancelled:
                    if ContinuousClock.now >= deadline { throw HomeMirrorRouteError.timeout }
                    throw CancellationError()
                case .notPaired:
                    throw HomeMirrorRouteError.unavailable
                }
            }
        }
        throw lastFailure
    }

    /// The immutable inputs of one pinned dial. `RemoteIdentity` holds
    /// `SecKey`/`sec_identity_t` values, which are safe to use across queues
    /// but are not annotated Sendable.
    private struct PinnedDial: @unchecked Sendable {
        let peer: String
        let pin: Data
        let identity: RemoteIdentity
        let deadline: ContinuousClock.Instant
        let keep: @Sendable () -> Bool
        let queue: DispatchQueue
    }

    /// One pinned dial raced against the absolute deadline, the exact saved
    /// owner's revocation and caller cancellation. The bridge is retained by
    /// the returned session until its exact release.
    private static func dialPinned(
        peer: String, pin: Data, identity: RemoteIdentity, deadline: ContinuousClock.Instant,
        keep: @escaping @Sendable () -> Bool, owner: HomeAuthorization, queue: DispatchQueue,
        cap: TimeInterval
    ) async throws -> SessionDialerSession {
        let remaining = seconds(until: deadline)
        guard remaining > 0 else { throw HomeMirrorRouteError.timeout }
        let request = PinnedDial(peer: peer, pin: pin, identity: identity, deadline: deadline,
                                 keep: keep, queue: queue)
        let timeout = min(remaining, cap)
        let dial = Task {
            try await SessionDialer.dialBridge(
                peer: request.peer, pin: request.pin, identity: request.identity,
                alpn: PairingWire.sessionALPN, queue: request.queue, timeout: timeout,
                isCurrent: { request.keep() && ContinuousClock.now < request.deadline })
        }
        guard let unobserve = owner.observeRevocation({ dial.cancel() }) else {
            dial.cancel()
            throw CancellationError()
        }
        defer {
            unobserve()
            dial.cancel()
        }
        return try await withTaskCancellationHandler {
            try await dial.value
        } onCancel: {
            dial.cancel()
        }
    }

    /// Eligible online Macs from one current running-engine status, bounded and
    /// in engine order. Names are never read: only the stable peer IDs, and the
    /// TLS pin decides which one is the saved Mac.
    private struct EnginePeerSnapshot: Sendable {
        let ok: Bool
        let state: String
        let peers: [String]
    }

    private static func resolutionCandidates(
        deadline: ContinuousClock.Instant, keep: @escaping @Sendable () -> Bool
    ) async throws -> [String] {
        try Task.checkCancellation()
        guard keep() else { throw CancellationError() }
        guard ContinuousClock.now < deadline else { throw HomeMirrorRouteError.timeout }
        let snapshot: EnginePeerSnapshot = await withCheckedContinuation { next in
            NetworkEngine.queue.async {
                let status = NetworkEngine.statusForSignIn().status
                var ids: [String] = []
                for row in status["peers"] as? [[String: Any]] ?? [] {
                    guard row["online"] as? Bool == true,
                          let id = row["id"] as? String, !id.isEmpty,
                          !ids.contains(id) else { continue }
                    ids.append(id)
                    if ids.count == maxResolvedPeers { break }
                }
                next.resume(returning: EnginePeerSnapshot(
                    ok: status["ok"] as? Bool == true,
                    state: status["state"] as? String ?? "",
                    peers: ids))
            }
        }
        try Task.checkCancellation()
        guard keep() else { throw CancellationError() }
        guard ContinuousClock.now < deadline else { throw HomeMirrorRouteError.timeout }
        guard snapshot.ok, snapshot.state == "running", !snapshot.peers.isEmpty else {
            throw HomeMirrorRouteError.unavailable
        }
        return snapshot.peers
    }

    /// Seconds left on the monotonic clock; zero at or past the deadline.
    private static func seconds(until deadline: ContinuousClock.Instant) -> TimeInterval {
        let now = ContinuousClock.now
        guard now < deadline else { return 0 }
        let parts = now.duration(to: deadline).components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1_000_000_000_000_000_000
    }

    private func acquire(_ use: UUID) -> LANBrowseSource {
        lock.withLock {
            users.insert(use)
            if let browser { return browser }
            let browser = LANBrowseSource()
            self.browser = browser
            browser.start()
            return browser
        }
    }

    private func release(_ use: UUID) {
        lock.withLock {
            guard users.remove(use) != nil, users.isEmpty else { return }
            browser?.stop()
            browser = nil
        }
    }
}

public final class HomeSelection: Sendable {
    private let saved: HomeAuthorization
    fileprivate init(_ saved: HomeAuthorization) { self.saved = saved }
    public var isCurrent: Bool { saved.isCurrent }
    /// A durable row of the Home file, not a network or legacy projection.
    public var isSavedWiFi: Bool {
        saved.isCurrent && saved.record.source == "wifi" && saved.record.overlay == nil
    }
    /// A durable Network row: an embedded peer saved by AppShare pairing.
    public var isSavedNetwork: Bool {
        saved.isCurrent && saved.record.source == "network" && saved.record.overlay != nil
    }
    public func observe(_ close: @escaping @Sendable () -> Void) -> (@Sendable () -> Void)? {
        saved.observeRevocation(close)
    }
    public func removed() { HomePairingStore.shared.removed(saved) }

    /// Best-effort admission fact for a retry after a transport loss: this
    /// exact saved owner is current, its durable Home row still exists, and
    /// the embedded engine is running with no reset in flight. The engine is
    /// read on its own queue (`NetworkEngine.retryEngineState`), never from a
    /// cached main-thread status; a stale true costs at most one bounded
    /// attempt.
    public func canRetry(macId: String, revision: String) -> Bool {
        HomeRetrySeam.admits(
            ownerCurrent: saved.record.macID == macId && saved.revision == revision && saved.isCurrent,
            durableRow: isSavedWiFi || isSavedNetwork,
            engine: { NetworkEngine.retryEngineState() })
    }
}
