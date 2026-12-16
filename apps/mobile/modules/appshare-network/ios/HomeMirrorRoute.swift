import Foundation
import os

public enum HomeMirrorRouteError: Error {
    case unavailable, ambiguous, identityUnavailable, pinMismatch, protocolMismatch, connectionFailed, timeout
}

protocol HomeMirrorObservation {
    var savedOwner: PairedMacs.Authorization { get }
    var advertisedMacID: String { get }
    var isCurrent: Bool { get }
}

extension LANRouteLease: HomeMirrorObservation {
    var advertisedMacID: String { candidate.macID }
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

    private let lock = NSLock()
    private var browser: LANBrowseSource?
    private var users = Set<UUID>()

    private init() {}

    public func open(macId: String, deadline: ContinuousClock.Instant, isCurrent: @escaping @Sendable () -> Bool)
        async throws -> HomeMirrorConnection
    {
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        let owner = await PairedMacs.store.homeOwner(macId: macId, identityKnownMissing: {
            DeviceIdentity.knownMissing() || DeviceIdentity.existing() == nil
        })
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        guard ContinuousClock.now < deadline else { throw HomeMirrorRouteError.timeout }
        let saved: PairedMacs.Authorization
        switch owner {
        case .saved(let value): saved = value
        case .unavailable: throw HomeMirrorRouteError.unavailable
        case .identityUnavailable: throw HomeMirrorRouteError.identityUnavailable
        }
        let use = UUID()
        let source = acquire(use)
        let keep: @Sendable () -> Bool = { isCurrent() && saved.isCurrent }
        do {
            // Leave time for the pinned handshake and hello within the original open budget.
            let browseDeadline = min(deadline, ContinuousClock.now.advanced(by: .seconds(3)))
            while keep(), ContinuousClock.now < browseDeadline {
                try Task.checkCancellation()
                let observations = await source.routeLeases()
                try Task.checkCancellation()
                guard keep(), ContinuousClock.now < browseDeadline else { break }
                if let lease = try Self.exactLease(observations, for: saved) {
                    let session = try await LANSessionOpener.open(
                        lease: lease, isCurrent: keep, identityIfPresent: { DeviceIdentity.existing() })
                    do {
                        let current = await source.routeLeases()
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
        _ observations: [Observation], for saved: PairedMacs.Authorization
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
