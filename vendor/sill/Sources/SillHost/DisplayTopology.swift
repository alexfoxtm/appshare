import Foundation
#if canImport(StreamProtocol)
import StreamProtocol
#endif

/// Display creation, provenance and teardown for a headless window stage and for a later
/// owned desktop (Saffsanity/sill#395, then #408/#452, then #400).
///
/// Shared seam, in that order:
/// - This ledger is the only place a display this host made is allowed to be captured from.
///   Authorization is the live object, its display ID and the revision issued when that object
///   was bound. A vendor or product match is not an input and cannot authorize capture.
/// - Virtual Desktop, when it is opted in, creates its surface on `Lane.ownedDesktop` and tears
///   it down through `tearDown`. It keeps the existing grant (connection, pairing fingerprint,
///   generation, capture epoch) on `ScopedPublication`. This ledger does not copy that grant.
///   A retained display may outlive a connection until `tearDown`; the grant itself expires
///   in the publication, not here.
/// - Darkening reads `census` (`functioningPhysical`, the surface counts and `revision`) and
///   feeds sightings to `noteLook` from its own reconfiguration callback. Its sign-in geometry
///   revision stays its own. It does not classify a display by vendor alone.
///
/// The window lane is the one this host uses today. The desktop lane can be recorded and torn
/// down so the later unit does not grow a second provenance store. Nothing here creates a
/// display, publishes a desktop, or changes lock, Screen Recording, or window restore.
///
/// Pure. Checked by Tests/checks/headless-window.
enum DisplayTopology {
    /// The two displays this host may make. A physical screen, a sleeping panel, macOS's
    /// stand-in and a display that has gone are sightings, not lanes.
    enum Lane: Equatable, CaseIterable {
        case windowStage
        case ownedDesktop
    }

    /// What a listed display is to every later display unit.
    enum Surface: Equatable {
        /// Online and drawing.
        case physical
        /// Online, not drawing: a closed lid or a sleeping panel. Still a physical panel.
        case sleeping
        case standIn
        case windowStage
        case ownedDesktop
        /// Offline, or an ID a look still lists after the display went.
        case removed
    }

    struct Sighting: Equatable {
        var id: UInt32
        var role: DesktopDisplays.Role
        var online: Bool
        var active: Bool
    }

    static func surface(_ sighting: Sighting) -> Surface {
        guard sighting.online else { return .removed }
        switch sighting.role {
        case .screen: return sighting.active ? .physical : .sleeping
        case .standIn: return .standIn
        case .stage: return .windowStage
        case .sillDesktop: return .ownedDesktop
        }
    }

    struct Census: Equatable {
        var physical: Int
        var sleeping: Int
        var standIn: Int
        var activeStandIn: Int
        var windowStage: Int
        var ownedDesktop: Int
        var removed: Int
        var revision: UInt64

        /// Awake or asleep. The stand-in, either owned lane, and a removed display are not.
        var functioningPhysical: Int { physical + sleeping }
    }

    static func census(_ sightings: [Sighting], revision: UInt64) -> Census {
        var census = Census(physical: 0, sleeping: 0, standIn: 0, activeStandIn: 0,
                            windowStage: 0, ownedDesktop: 0, removed: 0, revision: revision)
        for sighting in sightings {
            switch surface(sighting) {
            case .physical: census.physical += 1
            case .sleeping: census.sleeping += 1
            case .standIn:
                census.standIn += 1
                if sighting.active { census.activeStandIn += 1 }
            case .windowStage: census.windowStage += 1
            case .ownedDesktop: census.ownedDesktop += 1
            case .removed: census.removed += 1
            }
        }
        return census
    }

    /// The stand-in is dark and no physical panel, awake or asleep, is present.
    /// An owned stage is not a witness that the screens woke.
    static func screensAsleep(_ census: Census) -> Bool {
        census.physical == 0 && census.sleeping == 0 && census.activeStandIn == 0 && census.standIn > 0
    }

    /// Provenance of one display this host bound. There is no vendor or product field.
    struct Claim: Equatable {
        var lane: Lane
        var object: UInt64
        var id: UInt32
        var revision: UInt64
    }

    enum Cause: Equatable {
        case stop
        case disconnect
        case offConsole
        case captureFailure
        case screenReturned
        case displayLost
        case quit
    }

    /// Both lanes come down for every one of these. A later desktop uses the same list.
    static func mustTearDown(_ cause: Cause, lane: Lane) -> Bool {
        switch cause {
        case .stop, .disconnect, .offConsole, .captureFailure, .screenReturned, .displayLost, .quit:
            switch lane {
            case .windowStage, .ownedDesktop: return true
            }
        }
    }

    /// Interrupted creates that latch the host for this run. The same threshold VirtualStage uses.
    static let interruptLimit = 2

    struct Ledger {
        private(set) var revision: UInt64 = 0
        private(set) var live: [Lane: Claim] = [:]
        private(set) var retired: [Claim] = []
        private(set) var interruptedCreates = 0
        private(set) var held = false
        private var lastLook: [String]?

        var mayCreate: Bool { !held }

        /// Binds `object` at `id` on `lane` and returns the only claim that can authorize it.
        /// Replacing a live claim retires the previous one, so an ID the window server reused
        /// does not keep the old object's revision. A held ledger creates nothing.
        mutating func noteCreated(lane: Lane, object: UInt64, id: UInt32) -> Claim? {
            guard mayCreate, object != 0, id != 0 else { return nil }
            if let previous = live[lane] { retired.append(previous) }
            revision += 1
            let claim = Claim(lane: lane, object: object, id: id, revision: revision)
            live[lane] = claim
            interruptedCreates = 0
            return claim
        }

        mutating func noteInterruptedCreate() {
            interruptedCreates += 1
            if interruptedCreates >= DisplayTopology.interruptLimit { held = true }
        }

        /// Host-local Try Again. Clears the in-run latch only. No marker is written, and no
        /// grant is restored: a share after this still has to bind a new live object.
        mutating func tryAgain() {
            held = false
            interruptedCreates = 0
        }

        /// True only when this lane's live claim is still this object, this ID and this revision.
        /// A retired claim, a reused ID, a stale revision, or the other lane does not pass.
        func authorizes(lane: Lane, object: UInt64, id: UInt32, revision claimed: UInt64) -> Bool {
            guard let current = live[lane] else { return false }
            return current.object == object && current.id == id && current.revision == claimed
        }

        /// Records that the classified list changed. Live claims stay valid: a monitor arriving
        /// is not a new object. Darkening watches `revision`.
        mutating func noteLook(_ tokens: [String]) {
            if let lastLook, lastLook != tokens { revision += 1 }
            lastLook = tokens
        }

        @discardableResult
        mutating func tearDown(_ cause: Cause, lane: Lane) -> Claim? {
            guard DisplayTopology.mustTearDown(cause, lane: lane) else { return nil }
            guard let claim = live.removeValue(forKey: lane) else { return nil }
            revision += 1
            retired.append(claim)
            return claim
        }

        /// The owning desktop's delayed teardown must still name the same live display.
        @discardableResult
        mutating func tearDown(_ cause: Cause, lane: Lane, object: UInt64, revision expected: UInt64) -> Claim? {
            guard let claim = live[lane], claim.object == object, claim.revision == expected else { return nil }
            return tearDown(cause, lane: lane)
        }

        mutating func tearDownAll(_ cause: Cause) {
            for lane in Lane.allCases { tearDown(cause, lane: lane) }
        }
    }

    /// The recipient may see the marker painted in the approved window, and not the marker
    /// painted outside it. A display-sized frame fails even when the inside marker is named.
    static func recipientSeesSelectedMarker(frameIsSelectedWindow: Bool, captured: String,
                                            inside: String, outside: String) -> Bool {
        frameIsSelectedWindow && !inside.isEmpty && inside != outside && captured == inside
    }
}
