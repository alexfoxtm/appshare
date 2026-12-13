import Foundation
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

/// The ready session and the matching browser use retire together.
public final class HomeMirrorConnection: Sendable {
    public let session: LANAuthenticatedSession
    private let releaseBrowser: OSAllocatedUnfairLock<(@Sendable () -> Void)?>

    fileprivate init(session: LANAuthenticatedSession, releaseBrowser: @escaping @Sendable () -> Void) {
        self.session = session
        self.releaseBrowser = OSAllocatedUnfairLock(initialState: releaseBrowser)
    }

    public func close() {
        let release = releaseBrowser.withLock { held in
            let release = held
            held = nil
            return release
        }
        guard let release else { return }
        session.close()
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
        let use = UUID()
        let source = acquire(use)
        let keep: @Sendable () -> Bool = { isCurrent() && saved.isCurrent }
        do {
            // Leave time for the pinned handshake and hello within the original open budget.
            let browseDeadline = min(deadline, ContinuousClock.now.advanced(by: .seconds(3)))
            while keep(), ContinuousClock.now < browseDeadline {
                try Task.checkCancellation()
                let observations = await source.routeLeases(for: saved)
                try Task.checkCancellation()
                guard keep(), ContinuousClock.now < browseDeadline else { break }
                if let lease = try Self.exactLease(observations, for: saved) {
                    let session = try await LANSessionOpener.open(
                        lease: lease, isCurrent: keep, identityIfPresent: { saved.identity() })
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
                        return HomeMirrorConnection(session: session, releaseBrowser: { self.release(use) })
                    } catch {
                        session.close()
                        throw error
                    }
                }
                try await Task.sleep(until: min(browseDeadline, ContinuousClock.now.advanced(by: .milliseconds(150))),
                                     clock: .continuous)
            }
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            guard ContinuousClock.now < deadline else { throw HomeMirrorRouteError.timeout }
            throw HomeMirrorRouteError.unavailable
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
    public func observe(_ close: @escaping @Sendable () -> Void) -> (@Sendable () -> Void)? {
        saved.observeRevocation(close)
    }
    public func removed() { HomePairingStore.shared.removed(saved) }
}
