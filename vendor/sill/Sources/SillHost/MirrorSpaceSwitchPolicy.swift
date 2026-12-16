import Foundation
import StreamProtocol

/// One approved phone's Space switch under a live Mirror control grant, kept pure so the request,
/// the start, the resume and every end are checked without a display, a socket or a person.
///
/// The grant's own scope (`C`) is dead while the switch runs: the consent is suspended (published
/// pending with the same request `R`), nothing may be injected, and no one else may be asked or
/// granted. Only the switch that the Mac itself started, and still owns, may resume it with a new
/// scope (`C2`) on the new desktop. Everything else ends control as it did before.
enum MirrorSpaceSwitchPolicy {
    /// The contract's bound for the one kind 28 request.
    static let maxPayloadBytes = 512
    /// The Mac's wait for a result, from the moment the switch starts. Nothing extends it.
    static let hostWait: Duration = .seconds(10)

    /// The exact request the consent takes: the gesture, the target desktop and the offer revision
    /// the phone read it from.
    struct Request: Equatable {
        let space: String
        let spaceRevision: String
    }

    /// Keys exactly `{gesture, space, spaceRevision, scopedWindowSwitch}`, all strings: the
    /// selectSpace gesture, a canonical positive UInt64 desktop, a lowercase UUID revision and the
    /// live input scope. Every other gesture, key, type or scope is not this request.
    static func request(_ payload: Data, scope: String) -> Request? {
        guard payload.count <= maxPayloadBytes,
              let object = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any],
              Set(object.keys) == ["gesture", "space", "spaceRevision", "scopedWindowSwitch"],
              object["gesture"] as? String == TrackpadGesture.selectSpace,
              let space = object["space"] as? String,
              UInt64(space).map({ $0 > 0 && String($0) == space }) == true,
              let revision = object["spaceRevision"] as? String,
              WindowPickerMessage.isLowercaseUUID(revision),
              object["scopedWindowSwitch"] as? String == scope else { return nil }
        return Request(space: space, spaceRevision: revision)
    }

    /// What the Mac knows when the request arrives under the live grant.
    struct Start: Equatable {
        /// The full existing live grant check: scope, owner, pinned Space, permissions, no prompt.
        var authorized = false
        var offerRevision: String?
        var spaceRevision: String?
        var listed = false
        var current = false
        var running = false
    }

    /// Why a request was refused, or why a running switch ended. A first-second refusal leaves
    /// control exactly as it is; an end retires it as a Space change did before.
    enum Refusal: String {
        // The start: control stays as it is.
        case notAuthorized, staleRevision, unlistedDesktop, currentDesktop, alreadySwitching
        // The end: control ends as it did before this feature.
        case timedOut, switchFailed, requestChanged, scopePresent, connectionChanged
        case pictureChanged, displayChanged, lockChanged, backgrounded, unpaired
        case noAccessibility, captureLost, ownerChanged, promptShowing
        case desktopUnreadable, wrongDesktop, desktopListChanged, secondTransition
    }

    /// Nil when the switch may start. Checked in the contract's order: the full live grant, the
    /// current offer revision, a listed desktop that is not current, and no switch running.
    static func refusal(_ start: Start) -> Refusal? {
        if !start.authorized { return .notAuthorized }
        if start.spaceRevision == nil || start.spaceRevision != start.offerRevision { return .staleRevision }
        if !start.listed { return .unlistedDesktop }
        if start.current { return .currentDesktop }
        if start.running { return .alreadySwitching }
        return nil
    }

    /// What the Mac knows after the AX switch returns, before it may give control back.
    struct Resume: Equatable {
        var switched = false
        var wanted: String?
        var fresh: String?
        /// Every desktop's Space ids, before and after: the list may only be the same one.
        var desktopsBefore: [String] = []
        var desktopsAfter: [String] = []
        var transitionsSinceStart = 0
        var sameConnection = false
        var sameEpoch = false
        var sameDisplay = false
        var sameBounds = false
        var sameLock = false
        var foreground = false
        var paired = false
        var accessibility = false
        var captureAllowed = false
        var ownerCurrent = false
        var noLocalPrompt = false
        /// The consent is still suspended for this exact request.
        var requestStillSuspended = false
        /// Nothing of the old scope is left.
        var scopeGone = false
        var withinDeadline = false
    }

    /// Nil when control may be granted again on the new desktop. Every fact is required; the first
    /// one missing names the end. A late result after an end grants nothing, because the caller
    /// checks this before minting anything.
    static func refusal(_ resume: Resume) -> Refusal? {
        if !resume.withinDeadline { return .timedOut }
        if !resume.switched { return .switchFailed }
        if !resume.requestStillSuspended { return .requestChanged }
        if !resume.scopeGone { return .scopePresent }
        if !resume.sameConnection { return .connectionChanged }
        if !resume.sameEpoch { return .pictureChanged }
        if !resume.sameDisplay || !resume.sameBounds { return .displayChanged }
        if !resume.sameLock { return .lockChanged }
        if !resume.foreground { return .backgrounded }
        if !resume.paired { return .unpaired }
        if !resume.accessibility { return .noAccessibility }
        if !resume.captureAllowed { return .captureLost }
        if !resume.ownerCurrent { return .ownerChanged }
        if !resume.noLocalPrompt { return .promptShowing }
        guard let wanted = resume.wanted, let fresh = resume.fresh else { return .desktopUnreadable }
        if fresh != wanted { return .wrongDesktop }
        if resume.desktopsAfter != resume.desktopsBefore { return .desktopListChanged }
        // Exactly the switch's own one transition: none means it cannot be proven ours, two means
        // someone at the Mac moved too.
        if resume.transitionsSinceStart != 1 { return .secondTransition }
        return nil
    }

    /// The one deadline, set when the switch starts.
    static func deadline(startedAt now: ContinuousClock.Instant) -> ContinuousClock.Instant {
        now + hostWait
    }
}
