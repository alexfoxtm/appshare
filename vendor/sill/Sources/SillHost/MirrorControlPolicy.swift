import Foundation
import StreamProtocol

/// The Mac's one-time Mirror control rule, kept pure so the wire, the offer and the grant are
/// checked without a display, a socket or a person. The coordinator fills every fact from live
/// state and acts only on `admits`: no fact it cannot check is assumed true.
enum MirrorControlPolicy {
    /// The Mac's fixed wait for its own answer, from the moment it consumes the ask. Nothing extends it.
    static let hostWait: Duration = .seconds(60)
    /// Why an ask or a grant was refused, for the Mac's log. A viewer is never told more than the
    /// ordinary rejected offer, and no scope or request token is logged.
    enum Refusal: String {
        case notNegotiated, wrongMode, controlNotFalse, wrongMarker, staleGeneration
        case noDisplay, wrongDisplay, displayGone, displayChanged, notUnlocked, notForeground
        case notPaired, notEncrypted, notLocal, noAccessibility, noCaptureAccess, paused
        case notActive, notOffered, automaticControl, scopePresent, consentPending, windowPending
        case controlStopped
        case pictureNotCommitted, pictureChanged, requestMismatch, sessionChanged, connectionChanged
        case lockChanged, epochChanged, publicationLost, expired
        case spaceChanged, promptShowing, notOwner, pendingNotCommitted
    }

    /// What the Mac knows when a marked kind 216 arrives, before it consumes the offer.
    struct Ask: Equatable {
        var negotiated = false
        var marked = false
        var mode: ViewerMode?
        var control: Bool?
        var marker: Int?
        var requestGeneration = ""
        var offerGeneration = ""
        var display: String?
        var liveDisplay = ""
        var pictureScope: String?
        var captureGeneration = ""
        var displayOnline = false
        var displayActive = false
        var displayIdentified = false
        var displayBoundsMatch = false
        var unlocked = false
        var foreground = false
        var paired = false
        var encrypted = false
        var local = false
        var accessibility = false
        var captureAllowed = false
        var paused = false
        /// The person at the Mac pressed Stop Control for this device: it holds until
        /// Allow Control, across reconnects of the same pairing identity.
        var controlStopped = false
        var activeMirror = false
        var offeredMirror = false
        var automaticControl = false
        var hasControlScope = false
        var hasPendingConsent = false
        var hasPendingWindow = false
        /// The viewer was sent the list of this exact picture: the Mac cannot attest a drawn frame,
        /// so the receivers prove that, and the host requires its own committed presentation first.
        var pictureCommitted = false
        /// The selected Space is known and pinned to the ask: a later change is a new ask.
        var spacePinned = false
        /// No other local authorization surface (pairing, desktop mode, Terminal) is up.
        var promptExcluded = false
    }

    static func refusal(_ ask: Ask) -> Refusal? {
        if !ask.negotiated { return .notNegotiated }
        if ask.mode != .mirror { return .wrongMode }
        if ask.control != false { return .controlNotFalse }
        if !ask.marked || ask.marker != MirrorControl.generation { return .wrongMarker }
        if ask.requestGeneration != ask.offerGeneration { return .staleGeneration }
        guard let display = ask.display, !display.isEmpty else { return .noDisplay }
        if display != ask.liveDisplay { return .wrongDisplay }
        if !ask.displayOnline || !ask.displayActive { return .displayGone }
        if !ask.displayIdentified || !ask.displayBoundsMatch { return .displayChanged }
        if !ask.unlocked { return .notUnlocked }
        if !ask.foreground { return .notForeground }
        if !ask.paired { return .notPaired }
        if !ask.encrypted { return .notEncrypted }
        if !ask.local { return .notLocal }
        if !ask.accessibility { return .noAccessibility }
        if !ask.captureAllowed { return .noCaptureAccess }
        if ask.paused { return .paused }
        if ask.controlStopped { return .controlStopped }
        if !ask.activeMirror { return .notActive }
        if !ask.offeredMirror { return .notOffered }
        if ask.automaticControl { return .automaticControl }
        if ask.hasControlScope { return .scopePresent }
        if ask.hasPendingConsent { return .consentPending }
        if ask.hasPendingWindow { return .windowPending }
        if !ask.pictureCommitted { return .pictureNotCommitted }
        if ask.pictureScope != ask.captureGeneration { return .pictureChanged }
        if !ask.spacePinned { return .spaceChanged }
        if ask.promptExcluded { return .promptShowing }
        return nil
    }

    static func admits(_ ask: Ask) -> Bool { refusal(ask) == nil }

    /// What the Mac rechecks when a person answers Allow, against the exact pending tuple.
    struct Grant: Equatable {
        var pendingRequest = ""
        var request = ""
        var consentPhase: MirrorControlConsent.Phase?
        var sameSession = false
        var sameConnection = false
        var foreground = false
        var lockRevisionMatches = false
        var unlocked = false
        var paired = false
        var encrypted = false
        var local = false
        var accessibility = false
        var captureAllowed = false
        var paused = false
        var displayOnline = false
        var displayActive = false
        var displayIdentified = false
        var displayBoundsMatch = false
        var displayMatches = false
        var pictureMatches = false
        var epochMatches = false
        var publicationLive = false
        var noScope = false
        /// The pending generation was actually sent to this socket before a person could allow it.
        var committedPending = false
        /// This session is still the viewer-mode owner, and Mirror is still offered to it.
        var ownerCurrent = false
        var offeredMirror = false
        /// The Space is still the one the question named.
        var spaceMatches = false
        /// No other local authorization surface is up.
        var promptExcluded = false
        var now = ContinuousClock.now
        var deadline = ContinuousClock.now
    }

    static func refusal(_ grant: Grant) -> Refusal? {
        if grant.request != grant.pendingRequest { return .requestMismatch }
        if grant.consentPhase != .pending { return .consentPending }
        if !grant.committedPending { return .pendingNotCommitted }
        if !grant.sameSession { return .sessionChanged }
        if !grant.sameConnection { return .connectionChanged }
        if !grant.foreground { return .notForeground }
        if !grant.lockRevisionMatches || !grant.unlocked { return .lockChanged }
        if !grant.paired { return .notPaired }
        if !grant.encrypted { return .notEncrypted }
        if !grant.local { return .notLocal }
        if !grant.accessibility { return .noAccessibility }
        if !grant.captureAllowed { return .noCaptureAccess }
        if grant.paused { return .paused }
        if !grant.displayOnline || !grant.displayActive { return .displayGone }
        if !grant.displayIdentified || !grant.displayBoundsMatch { return .displayChanged }
        if !grant.displayMatches { return .wrongDisplay }
        if !grant.pictureMatches { return .pictureChanged }
        if !grant.epochMatches { return .epochChanged }
        if !grant.publicationLive { return .publicationLost }
        if !grant.noScope { return .scopePresent }
        if !grant.ownerCurrent { return .notOwner }
        if !grant.offeredMirror { return .notOffered }
        if !grant.spaceMatches { return .spaceChanged }
        if grant.promptExcluded { return .promptShowing }
        if grant.now >= grant.deadline { return .expired }
        return nil
    }

    static func admits(_ grant: Grant) -> Bool { refusal(grant) == nil }

    /// Whether a Space pinned for a question or grant still holds: a current composed read names
    /// it, and no local Space transition happened since. A switch away and back reads the same
    /// Space, so the transition count, not the Space alone, is what proves it did not move.
    static func spaceHolds(pinned: String?, pinnedTransitions: Int?, transitions: Int, fresh: String?) -> Bool {
        guard let pinned, let pinnedTransitions, let fresh else { return false }
        return pinned == fresh && pinnedTransitions == transitions
    }

    /// Who a Mirror tap at `point` may act on, in CG (top-left) coordinates. A point on the Mac's
    /// menu bar is the frontmost app's: the bar is the window server's window, not the app whose
    /// menus it shows, so its owner is no app a device may control. Any other point is the front
    /// window's owner's. `menuBarHeight` is the display's (0 when it has no menu bar). Nil outside
    /// the display, or with the owner it needs unknown.
    static func inputOwner(at point: CGPoint, in display: CGRect, menuBarHeight: CGFloat,
                           frontmost: pid_t?, frontWindow: pid_t?) -> pid_t? {
        let inside = point.x >= display.origin.x && point.x <= display.origin.x + display.size.width
            && point.y >= display.origin.y && point.y <= display.origin.y + display.size.height
        guard inside else { return nil }
        if menuBarHeight > 0, point.y < display.origin.y + menuBarHeight { return frontmost }
        return frontWindow
    }

    /// The one deadline, set when the ask is consumed. A refresh, a list or a second ask never moves it.
    static func deadline(consumedAt now: ContinuousClock.Instant) -> ContinuousClock.Instant {
        now + hostWait
    }

    /// What is left of the deadline, or nil once it is reached.
    static func remaining(_ deadline: ContinuousClock.Instant, now: ContinuousClock.Instant) -> Duration? {
        now < deadline ? now.duration(to: deadline) : nil
    }

    /// The person's Stop Control answers, kept by pairing identity rather than by connection:
    /// a Wi-Fi drop and reconnect of the same device is still the device they said no to, and
    /// another device is never affected. Cleared only by Allow Control for that device or by
    /// removing its pairing. Saved beside the app's other per-device state, so quitting,
    /// updating or restarting the Mac keeps it.
    struct StopHolds: Equatable {
        /// The saved form. Keys are base64url pairing fingerprints; they are never logged.
        struct Saved: Codable, Equatable {
            static let version = 1
            var version = Self.version
            var stopped: [String] = []
        }

        private var stopped: Set<Data> = []
        mutating func stop(_ key: Data) { stopped.insert(key) }
        mutating func allow(_ key: Data) { stopped.remove(key) }
        mutating func pairingRemoved(_ key: Data) { stopped.remove(key) }
        func holds(_ key: Data) -> Bool { stopped.contains(key) }

        func encodedSnapshot() -> Data? {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return try? encoder.encode(Saved(stopped: stopped.map(Base64URL.encode).sorted()))
        }

        /// Restores the saved holds, keeping only devices still paired. A saved list that cannot
        /// be read is never taken as empty: every paired device starts stopped instead, because a
        /// device the person stopped must not get control back from a corrupt file. True when the
        /// holds changed and the saved copy should be rewritten.
        @discardableResult
        mutating func restore(_ data: Data?, pairedKeys: Set<Data>) -> Bool {
            let before = stopped
            guard let data else { return false }
            if let saved = try? JSONDecoder().decode(Saved.self, from: data), saved.version == Saved.version,
               saved.stopped.allSatisfy({ Base64URL.decode($0) != nil }) {
                stopped = Set(saved.stopped.compactMap(Base64URL.decode)).intersection(pairedKeys)
            } else {
                stopped = pairedKeys
            }
            return stopped != before
        }
    }
}
