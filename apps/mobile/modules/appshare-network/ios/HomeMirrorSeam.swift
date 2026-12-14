// The pure LAN-first decision of HomeMirrorRoute's browse window.
//
// HomeMirrorRoute owns the platform work: one shared LAN browse, snapshots,
// the pinned dial and the saved-pairing fallback. This file owns only the
// choices those snapshots feed, so the exact policy (a LAN lease first, the
// fallback only after the window saw nothing usable, cancellation and
// ambiguity never falling back) is provable on macOS without
// Network.framework. HomeMirrorProof drives it.

/// Why a Home route attempt ended without a ready connection.
public enum HomeMirrorRouteError: Error, Equatable {
    case unavailable, ambiguous, identityUnavailable, pinMismatch, protocolMismatch, connectionFailed, timeout
}

/// One browser observation as the route decision sees it. The owner is the
/// exact saved authorization object, never merely an equal record.
protocol HomeMirrorObservation {
    associatedtype Owner: AnyObject
    var savedOwner: Owner { get }
    var advertisedMacID: String { get }
    var isCurrent: Bool { get }
}

enum HomeMirrorSeam {
    /// What one browse snapshot decides inside the LAN window.
    enum Step<Lease> {
        /// Dial this lease. A failed authenticated attempt throws: it never
        /// returns to the window or reaches the fallback.
        case lan(Lease)
        /// Nothing usable in this snapshot: sleep and browse again.
        case wait
        /// The window is over (or the browse can never yield a lease).
        case fallback
        /// The caller stopped or the saved owner was revoked.
        case cancelled
        /// The absolute Mirror deadline passed.
        case timeout
    }

    /// After the window, the saved pairing may start only while the attempt
    /// is still wanted and before the absolute deadline.
    enum Handoff: Equatable {
        case fallback, cancelled, timeout
    }

    /// The one lease that is the exact captured owner, advertises its Mac and
    /// is still current. Two such rows are ambiguous: no guess is made.
    static func exactLease<Observation: HomeMirrorObservation>(
        _ observations: [Observation], owner: Observation.Owner, macID: String
    ) throws -> Observation? {
        let matching = observations.filter {
            $0.savedOwner === owner && $0.advertisedMacID == macID && $0.isCurrent
        }
        guard matching.count < 2 else { throw HomeMirrorRouteError.ambiguous }
        return matching.first
    }

    /// One iteration of the LAN-first window. A usable exact lease wins; a
    /// snapshot at or past the window end never selects one (the boundary
    /// snapshot is not usable); Stop/revocation leave before the fallback;
    /// an exhausted browse leaves at once with the rest of the deadline.
    static func step<Observation: HomeMirrorObservation>(
        observations: [Observation],
        owner: Observation.Owner,
        macID: String,
        exhausted: Bool,
        keep: Bool,
        now: ContinuousClock.Instant,
        windowEnds: ContinuousClock.Instant,
        deadline: ContinuousClock.Instant,
        cancelled: Bool
    ) throws -> Step<Observation> {
        if cancelled || !keep { return .cancelled }
        guard now < deadline else { return .timeout }
        guard now < windowEnds else { return .fallback }
        if let lease = try exactLease(observations, owner: owner, macID: macID) { return .lan(lease) }
        return exhausted ? .fallback : .wait
    }

    /// The post-window checks in the shipped order: Stop/revocation first,
    /// then the absolute deadline.
    static func handoff(
        keep: Bool, now: ContinuousClock.Instant, deadline: ContinuousClock.Instant, cancelled: Bool
    ) -> Handoff {
        if cancelled || !keep { return .cancelled }
        return now < deadline ? .fallback : .timeout
    }
}
