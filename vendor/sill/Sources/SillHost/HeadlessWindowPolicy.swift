import CoreGraphics
import Foundation
import StreamProtocol

/// An approved window on a logged-in Mac that has no functioning physical display
/// (Saffsanity/sill#395, #61, #200, #298, #380). AppShare still publishes that one window.
/// It does not publish the desktop, and it does not grow a virtual-desktop mode.
///
/// Integration seam. `DisplayTopology` owns creation, provenance and teardown for the
/// window stage and for a later owned desktop. This policy only decides when the approved
/// window needs the stage. It does not store a viewer grant (connection, pairing
/// fingerprint, generation or capture epoch): that stays on `ScopedPublication`.
/// - A display is classified by `DesktopDisplays.role` (vendor, product, and whether this
///   run's stage made that ID). Sill's vendor number alone is not a role and cannot
///   authorize capture. Product 0x0002 is an owned-desktop surface. This policy never
///   creates it. Virtual Desktop attaches to `DisplayTopology.Lane.ownedDesktop` later.
/// - The window, when it has to leave the stand-in, is placed by the existing `VirtualStage`
///   at `VirtualStage.windowSize` / `envelope`. This policy does not choose a desktop size.
///   Closed-lid and display-sleep behavior stays here: an online physical panel counts
///   even when it is not drawing, and a dark stand-in does not.
/// - Darkening reads `DisplayTopology.Census` (including `functioningPhysical` and the
///   topology revision) and keeps its own sign-in geometry revision. This policy does not
///   dim a panel, hide the pointer, or register for display reconfiguration.
/// - The stage display comes down, and the window is restored, on stop, disconnect,
///   off-console, capture failure, a returned physical screen, and the system removing
///   the display. Nothing is published from macOS's 1x stand-in in those cases.
///
/// Pure. Checked by Tests/checks/headless-window.
enum HeadlessWindowPolicy {
    /// What a listed display is to this rule. `kind` maps `DesktopDisplays.role` and whether
    /// the display is online. Offline is `.gone` whatever the role was: a stage ID that now
    /// reads vendor 0xFFFFFFFF must not count as a physical screen (#200, defect 3).
    enum Kind: Equatable {
        case real
        case sills
        case standIn
        case stage
        case gone
    }

    static func kind(_ role: DesktopDisplays.Role, online: Bool) -> Kind {
        guard online else { return .gone }
        switch role {
        case .screen: return .real
        case .sillDesktop: return .sills
        case .standIn: return .standIn
        case .stage: return .stage
        }
    }

    /// A functioning physical display: online, and a screen. An asleep monitor is still one
    /// (it keeps its windows and the lock-screen field). The stage, macOS's stand-in, another
    /// product's desktop display, and a display that has gone are not.
    static func countsAsPhysical(_ kind: Kind) -> Bool { kind == .real }

    struct Listed: Equatable {
        var id: UInt32
        var role: DesktopDisplays.Role
        var online: Bool
        var active: Bool
    }

    struct Census: Equatable {
        var functioningPhysical: Int
        var activePhysical: Int
        var onlineStandIn: Int
        var activeStandIn: Int
        var ownStage: Int
        var foreignDesktop: Int
        var gone: Int
    }

    /// Production reads `DisplayTopology.census` and converts. The roles stay separate: a window
    /// stage is not an owned desktop, and a sleeping panel stays physical.
    static func census(from shared: DisplayTopology.Census) -> Census {
        Census(functioningPhysical: shared.functioningPhysical, activePhysical: shared.physical,
               onlineStandIn: shared.standIn, activeStandIn: shared.activeStandIn,
               ownStage: shared.windowStage, foreignDesktop: shared.ownedDesktop, gone: shared.removed)
    }

    static func census(_ displays: [Listed]) -> Census {
        var census = Census(functioningPhysical: 0, activePhysical: 0, onlineStandIn: 0, activeStandIn: 0,
                            ownStage: 0, foreignDesktop: 0, gone: 0)
        for display in displays {
            switch kind(display.role, online: display.online) {
            case .real:
                census.functioningPhysical += 1
                if display.active { census.activePhysical += 1 }
            case .standIn:
                census.onlineStandIn += 1
                if display.active { census.activeStandIn += 1 }
            case .stage:
                census.ownStage += 1
            case .sills:
                census.foreignDesktop += 1
            case .gone:
                census.gone += 1
            }
        }
        return census
    }

    /// The stand-in is dark and no physical panel is present, awake or asleep. A sleeping panel
    /// is still a panel, the same answer `DisplayTopology.screensAsleep` gives. Our own stage is
    /// not a witness: a display made while the screens slept comes up and still draws nothing (#298).
    static func screensAsleep(_ census: Census) -> Bool {
        census.functioningPhysical == 0 && census.activeStandIn == 0 && census.onlineStandIn > 0
    }

    struct Gate: Equatable {
        var exactWindow: Bool
        var clientConnected: Bool
        var onConsole: Bool
        var unlocked: Bool
        /// `CaptureAccessGate`'s admission for the headless gate, not a raw preflight:
        /// preflight or a fresh live `.ready`, and never over a fresh refusal.
        var screenRecording: Bool
        var appKitLoop: Bool
        var apiAvailable: Bool
        var synthetic: Bool
        /// The Mac’s virtual-display setting. Scoped mode keeps the classic path off; this is
        /// that same setting, and it is what permits an internal display for the approved window.
        var permitsDisplay: Bool
        /// `VirtualStage` already gave up (two actual display creates, or the system removed the
        /// display). Settings › Virtual Display › Try Again clears it.
        var stageDisabled: Bool
    }

    enum Refusal: Equatable {
        case offConsole
        case locked
        case noScreenRecording
        case noAPI
        case stageDisabled
        case notSettled
        case asleep
        case unknownDisplays
    }

    enum Publication: Equatable {
        /// The existing exact-window capture, on a functioning physical display.
        case inPlace
        /// Place that same window on the existing stage. The filter stays the window.
        case stage
        /// Do not capture the stand-in and do not publish the desktop.
        case refuse(Refusal)
    }

    static let publishesFullDesktop = false

    enum Surface: Equatable { case exactWindow }

    static func surface(_ publication: Publication) -> Surface {
        switch publication {
        case .inPlace, .stage, .refuse: return .exactWindow
        }
    }

    /// No functioning physical display, a connected device, this session on the console and
    /// unlocked, Screen Recording, the AppKit loop, and the private display API. A synthetic
    /// host and a stage that has already given up do not make one. A desktop source never
    /// reaches `.stage` because `exactWindow` is false.
    static func needsStage(_ gate: Gate, functioningPhysical: Int) -> Bool {
        gate.exactWindow && gate.clientConnected && gate.permitsDisplay && functioningPhysical == 0
            && gate.onConsole && gate.unlocked && gate.screenRecording
            && gate.appKitLoop && gate.apiAvailable && !gate.synthetic && !gate.stageDisabled
    }

    /// `displaysKnown` false is not an empty desktop. A failed enumeration does not authorize a display.
    static func publication(_ gate: Gate, functioningPhysical: Int, make: Watch.Make, displaysKnown: Bool = true) -> Publication {
        if !displaysKnown {
            if !gate.exactWindow || gate.synthetic || !gate.clientConnected { return .inPlace }
            return .refuse(.unknownDisplays)
        }
        if !gate.exactWindow || gate.synthetic || !gate.clientConnected || !gate.permitsDisplay || functioningPhysical > 0 {
            return .inPlace
        }
        guard gate.onConsole else { return .refuse(.offConsole) }
        guard gate.unlocked else { return .refuse(.locked) }
        guard gate.screenRecording else { return .refuse(.noScreenRecording) }
        guard gate.appKitLoop && gate.apiAvailable else { return .refuse(.noAPI) }
        guard !gate.stageDisabled else { return .refuse(.stageDisabled) }
        switch make {
        case .make: return .stage
        case .asleep: return .refuse(.asleep)
        case .wait, .no: return .refuse(.notSettled)
        }
    }

    static func refusalNote(_ why: Refusal) -> String {
        switch why {
        case .offConsole:
            return "This Mac’s session is not on the console, so AppShare did not create a display for the window."
        case .locked:
            return "This Mac is locked, so AppShare did not create a display for the window."
        case .noScreenRecording:
            return "Screen Recording is required before AppShare can share a window when no display is working."
        case .noAPI:
            return "This Mac can’t create a display for the shared window."
        case .stageDisabled:
            return "AppShare stopped creating a display after it failed. Connect a working display, then share the window again."
        case .notSettled:
            return "The Mac’s displays are still changing. Try sharing the window again in a moment."
        case .asleep:
            return "The Mac’s screens are asleep. Wake the Mac, then share the window again."
        case .unknownDisplays:
            return "AppShare couldn’t read the Mac’s displays, so it didn’t create one for the window."
        }
    }

    /// The placed window is the approved one, owned by the same process, and its live frame meets the display we made.
    static func provesPlacement(askedWindow: UInt32, askedOwner: Int32, windowID: UInt32, owner: Int32,
                                live: CGRect, display: CGRect) -> Bool {
        askedWindow == windowID && askedOwner == owner && askedWindow != 0
            && live.width > 1 && live.height > 1 && display.width > 1 && display.height > 1
            && live.intersects(display)
    }

    /// Several Accessibility windows at the same frame are not a match. The first one is not either.
    static func soleMatch<T>(_ matches: [T]) -> T? {
        matches.count == 1 ? matches[0] : nil
    }

    /// Stop revokes the grant before any restore, so a create still in flight cannot publish.
    static let stopOrder = ["revoke", "restore"]

    /// A display this attempt created is released even when the window was never recorded on it.
    /// Another attempt's placement is not enough: the generation has to be this attempt's.
    static func releasesOwnedDisplay(ownsGeneration: Bool, hasDisplay: Bool, hasPlacement: Bool) -> Bool {
        guard hasDisplay else { return false }
        _ = hasPlacement
        return ownsGeneration
    }

    /// Recovery of a suspended capture. The grant stays reserved and delivery stays off until the
    /// existing first frame calls `activateCapture`. A live grant is not required to start that frame.
    static func recoveryMayStart(callerAllows: Bool, sameGeneration: Bool, epochMatches: Bool) -> Bool {
        callerAllows && sameGeneration && epochMatches
    }

    /// View Only, and a viewer that did not ask to fit, keep the window's own size.
    static func mayFitWindow(control: Bool, fitEnabled: Bool) -> Bool {
        control && fitEnabled
    }

    /// Only a cancelled caller refuses the share. Staging disabled keeps the current window in place.
    enum PlaceEntry: Equatable {
        case cancelled
        case inPlace
        case consider
    }

    static func placeEntry(current: Bool, permitsDisplay: Bool) -> PlaceEntry {
        if !current { return .cancelled }
        if !permitsDisplay { return .inPlace }
        return .consider
    }

    /// A late cleanup may release only a display this attempt had already acquired, and only while
    /// that same display is still the one on the stage. Nothing acquired releases nothing.
    static func cleanupMayRelease(acquiredDisplay: Bool, identityStillMatches: Bool) -> Bool {
        acquiredDisplay && identityStillMatches
    }

    /// The owned stage may be restored only while this share, its generation and its consent still
    /// hold, and the display captured before the wait is still the stage's display.
    static func mayRestoreOwnedStage(shareCurrent: Bool, generationHeld: Bool, consent: Bool, ownerMatches: Bool) -> Bool {
        shareCurrent && generationHeld && consent && ownerMatches
    }

    /// In-place capture resumes only after that display is gone and the share is still authorized.
    /// The first frame is the capture pipeline's own gate; this does not activate the grant.
    static func mayResumeInPlace(shareCurrent: Bool, generationHeld: Bool, consent: Bool, displayReleased: Bool) -> Bool {
        shareCurrent && generationHeld && consent && displayReleased
    }

    /// Fit may shrink the window to the usable area. View Only and fit-off move it only when the
    /// whole window fits, and otherwise refuse.
    enum FitMove: Equatable {
        case resize(CGSize)
        case positionOnly
        case unableToFit
    }

    static func fitMove(mayFit: Bool, window: CGSize, usable: CGSize) -> FitMove {
        guard window.width.isFinite, window.height.isFinite, usable.width.isFinite, usable.height.isFinite,
              window.width > 0, window.height > 0, usable.width > 0, usable.height > 0 else { return .unableToFit }
        if mayFit {
            return .resize(CGSize(width: min(window.width, usable.width), height: min(window.height, usable.height)))
        }
        if window.width > usable.width + 0.5 || window.height > usable.height + 0.5 { return .unableToFit }
        return .positionOnly
    }

    /// Cancellation before this attempt has acquired a display releases nothing, even when a stage is already up.
    static func cancelBeforeAcquireReleases() -> Bool { false }

    /// After an await, cleanup may touch only the display this call acquired, and only while its token is still current.
    static func mayCleanOwned(acquiredToken: UUID, stageToken: UUID, acquiredGeneration: Int, stageGeneration: Int) -> Bool {
        acquiredToken == stageToken && acquiredGeneration == stageGeneration
    }

    /// A restored pipeline goes live only for the epoch it installed, after that epoch's complete frame, while consent still holds.
    static func mayActivateInstalled(restarted: Bool, epochMatches: Bool, consent: Bool, frameReady: Bool,
                                     boundsMatch: Bool = true) -> Bool {
        restarted && epochMatches && consent && frameReady && boundsMatch
    }

    /// Opt-out withdraws an owned stage when the matching generation is still reserved, including one whose capture is already suspended.
    static func optOutWithdraws(ownsDisplay: Bool, generationHeld: Bool, deliveryOff: Bool) -> Bool {
        ownsDisplay && generationHeld && deliveryOff
    }

    /// A retry must not capture in place while this share still owns the staged display.
    static func retryWaitsForOwnedRelease(ownsDisplay: Bool) -> Bool { ownsDisplay }

    /// No live title: exact only when the selected window is the only CG window at that frame on every Space,
    /// actually on screen, and the only Accessibility window there.
    static func geometryWindowPick(selected: UInt32, onScreen: Bool, allSpacesIDs: [UInt32], axCount: Int) -> WindowPick {
        guard selected != 0, onScreen, axCount == 1, allSpacesIDs == [selected] else {
            if selected != 0, allSpacesIDs.contains(selected), allSpacesIDs.count > 1 || axCount > 1 { return .ambiguous }
            return .absent
        }
        return .exact
    }

    /// Position-only never writes a size, on the way onto the stage or on the way home.
    static func restoreWritesSize(positionOnly: Bool) -> Bool { !positionOnly }

    /// A position-only decision needs the window's live size. A cached frame is not a size.
    static func freshPositionSize(live: CGSize?) -> CGSize? { live }

    /// A refit that just suspended delivery has no live grant. It may start again only for the reserved
    /// generation and the epoch it installed, with the recipient, lock, capture permission and a live frame.
    static func suspendedRefitMayStart(shareCurrent: Bool, generationHeld: Bool, epochMatches: Bool,
                                       recipientCurrent: Bool, unlocked: Bool, captureAllowed: Bool,
                                       hasLiveBounds: Bool) -> Bool {
        shareCurrent && generationHeld && epochMatches && recipientCurrent && unlocked && captureAllowed && hasLiveBounds
    }

    /// While #453 is already restarting this generation, opt-out only takes the display down.
    static func recoveryOwnsRestart(recoveryGeneration: UUID?, shareGeneration: UUID) -> Bool {
        recoveryGeneration == shareGeneration
    }

    struct AttemptCleanup: Equatable {
        var endEpoch: UUID?
        var stopCapture: Bool
    }

    /// A failed restart may end and stop only the epoch that attempt installed. A successor's epoch stays up.
    static func failedAttemptCleanup(installed: UUID?, current: UUID?) -> AttemptCleanup {
        guard let installed, current == installed else { return AttemptCleanup(endEpoch: nil, stopCapture: false) }
        return AttemptCleanup(endEpoch: installed, stopCapture: true)
    }

    /// Same display object, generation and window are not enough. The token has to be the one this attempt acquired.
    static func mayReleaseAcquired(attemptToken: UUID, stageToken: UUID, sameObject: Bool,
                                   sameGeneration: Bool, sameWindow: Bool) -> Bool {
        attemptToken == stageToken && sameObject && sameGeneration && sameWindow
    }

    /// Clearing the startup reservation stops the local stream only when this share has ended and the epoch is still its own.
    static func retiresLocalCapture(reservationHeld: Bool, shareEnded: Bool, epochMatches: Bool) -> Bool {
        reservationHeld && shareEnded && epochMatches
    }

    /// A missing live title that cannot be disambiguated asks the existing sampler to try again. The sample itself is still no match.
    static func missingTitleRetries(pick: WindowPick) -> Bool { pick != .exact }

    /// Post-placement proof needs the share's live identity, not a cached window id paired with itself.
    static func acceptPlacedFrame(liveIdentityFound: Bool, onDisplay: Bool) -> Bool {
        liveIdentityFound && onDisplay
    }

    /// The first restore to ask, before it waits, restarts the generation's capture. A second one does
    /// not start capture. This is not the display's withdrawal (`claimWithdrawal`): a restore that is
    /// already restarting holds no display.
    static func claimRestoreOwner(existing: UUID?) -> Bool { existing == nil }

    /// The startup reservation comes down only for the epoch that restore installed. A loser leaves the winner's wait in place.
    static func clearsStartupReservation(heldByGeneration: Bool, installed: UUID?, current: UUID?) -> Bool {
        heldByGeneration && installed != nil && current == installed
    }

    /// Pause invalidated this reservation's epoch. A successor that already owns the reservation stays up.
    static func retiresOwnedReservation(held: Bool, installed: UUID?, liveReservation: UUID?, currentEpoch: UUID?) -> Bool {
        guard held, let installed, liveReservation == installed else { return false }
        return currentEpoch == installed || currentEpoch == nil
    }

    /// Stop has taken the token. The prepare that captured the previous one can no longer destroy the display.
    static func prepareMayDestroy(prepareToken: UUID, stageToken: UUID) -> Bool { prepareToken == stageToken }

    /// The token Stop took is the one that may release, before full screen and after every wait.
    static func holdsTransferredRelease(stopToken: UUID, stageToken: UUID, sameObject: Bool) -> Bool {
        stopToken == stageToken && sameObject
    }

    /// After a wait, the same object with no placement is not enough. A successor's token is left alone.
    static func mayDestroyWhileWaiting(stopToken: UUID, stageToken: UUID, sameObject: Bool, placementClear: Bool) -> Bool {
        holdsTransferredRelease(stopToken: stopToken, stageToken: stageToken, sameObject: sameObject) && placementClear
    }

    /// Menu Stop and sleep keep the host running. Only quit removes the display immediately.
    enum HostStop: Equatable { case menu, sleep, quit }

    static func stopExitsProcess(_ stop: HostStop) -> Bool { stop == .quit }

    /// Read the exact visible window after the wait. When a frame is required, a move invalidates that sample.
    static func resumeBounds(live: CGRect?, matching required: CGRect? = nil) -> CGRect? {
        guard let live, live.width >= 1, live.height >= 1 else { return nil }
        if let required, live != required { return nil }
        return live
    }

    /// A scoped sibling replaces the staged window on the same display. A window a restore can reach goes home
    /// at the replacement. One in a full-screen Space cannot be put back from there: its record stays with the
    /// stage until the sibling's prepare has taken it out of full screen, or Stop or a withdrawal sends it home.
    enum SiblingOutgoing: Equatable { case homeNow, keepRecord }

    static func siblingOutgoing(fullScreen: Bool) -> SiblingOutgoing { fullScreen ? .keepRecord : .homeNow }

    enum FullScreenPlacement: Equatable { case staged, placeNormally, refuse }

    static func fullScreenPlacement(freshScoped: Bool, coversStage: Bool, intersectsStage: Bool,
                                    axFullScreen: Bool) -> FullScreenPlacement {
        if coversStage { return .staged }
        if axFullScreen && freshScoped { return .refuse }
        if axFullScreen && intersectsStage { return .staged }
        return .placeNormally
    }

    /// Before the sibling reuses or replaces the display, the outgoing window sent home from it is waited for
    /// (bounded, under the sibling prepare's token). The window being placed is never waited for: it is moved back.
    static func siblingWaitsForOutgoing(sentHomeFromThisDisplay: Bool, sameWindow: Bool) -> Bool {
        sentHomeFromThisDisplay && !sameWindow
    }

    /// #453 waits only for the restore of its own generation, and for a withdrawal of it that someone
    /// is inside. Another share's restore is not this withdrawal, and a parked one waits for #453's own
    /// placement to run it.
    static func withdrawalPending(restoreGeneration: UUID?, shareGeneration: UUID, hold: WithdrawalHold = .none) -> Bool {
        restoreGeneration == shareGeneration || hold == .running
    }

    /// A withdrawal is claimed for the display it sends home, takes a new release token, and only then
    /// waits. Opt-out does both in the call that turned the setting off, so the prepare it just
    /// canceled wakes holding a token that no longer releases.
    static let withdrawalOrder = ["claim", "token", "wait"]

    /// Who holds the way home of the stage's display. Parked: decided, its token taken, and waiting for
    /// someone who may run it (the recipient is in the background, or a start is still binding).
    enum WithdrawalHold: Equatable { case none, parked, running }

    /// A withdrawal is this display's only while it names the stage's display and generation and its
    /// token is the stage's. A new prepare, or Stop, takes the token and with it the display.
    static func withdrawalIsLive(sameDisplay: Bool, sameDisplayGeneration: Bool, tokenCurrent: Bool) -> Bool {
        sameDisplay && sameDisplayGeneration && tokenCurrent
    }

    /// A claim asks only about this display's own withdrawal. A restore that sent an earlier display home
    /// and is now restarting capture holds none, so the display that restart made is claimed, with a new
    /// token, like any other. A parked withdrawal of the same grant is taken over with the token it has.
    enum WithdrawalClaim: Equatable { case take, adopt, leave }

    static func claimWithdrawal(hold: WithdrawalHold, sameGeneration: Bool) -> WithdrawalClaim {
        switch hold {
        case .none: return .take
        case .parked: return sameGeneration ? .adopt : .take
        case .running: return .leave
        }
    }

    /// A placement meets its own grant's withdrawal: one in its waits is waited for, a parked one is this
    /// caller's to run before it captures in place.
    enum PlaceHold: Equatable { case proceed, wait, restore }

    static func placeHold(_ hold: WithdrawalHold) -> PlaceHold {
        switch hold {
        case .none: return .proceed
        case .running: return .wait
        case .parked: return .restore
        }
    }

    /// A prepare that ended because staging was turned off, or because a withdrawal took its release, is
    /// not a refusal. While its caller still wants the share it goes on in place, as it did before there
    /// was a stage. Stop, a lock and a sibling switch still end it.
    static func canceledPrepareContinues(current: Bool, siblingSwitch: Bool, permitsDisplay: Bool,
                                         withdrawalClaimed: Bool) -> Bool {
        current && !siblingSwitch && (!permitsDisplay || withdrawalClaimed)
    }

    /// A start whose capture came up while its stage was being withdrawn goes round once more, in place.
    static func startRepeatsInPlace(hold: WithdrawalHold) -> Bool { hold != .none }

    /// What a restore does when the capture it restarted did not go live. A withdrawal claimed during
    /// that restart is its next turn when parked, and its holder's when running. An epoch that is no
    /// longer this restore's was cleared by a pause, or replaced by a restart that needed a live grant
    /// and found none: while the resume is still owed and consent holds, again. Only an attempt that
    /// failed as the current one stops the share.
    enum RestoreTurn: Equatable { case again, leave, stop }

    static func restoreTurn(hold: WithdrawalHold, held: Bool, consent: Bool, installedIsCurrent: Bool,
                            resumeOwed: Bool) -> RestoreTurn {
        switch hold {
        case .running: return .leave
        case .parked: return held && consent ? .again : .leave
        case .none:
            if installedIsCurrent { return .stop }
            return held && consent && resumeOwed ? .again : .leave
        }
    }

    /// The recipient returns to the foreground. A live grant restarts as before. A grant that is still
    /// reserved and whose delivery a withdrawal suspended finishes that withdrawal and restarts in
    /// place. Anything else ended while it was away.
    enum ForegroundResume: Equatable { case restart, finishWithdrawal, ended }

    static func foregroundResume(grantLive: Bool, generationHeld: Bool, resumeOwed: Bool) -> ForegroundResume {
        if grantLive { return .restart }
        return generationHeld && resumeOwed ? .finishWithdrawal : .ended
    }

    /// #453 and a withdrawal of the same generation. The Accessibility restore runs before the home
    /// timer starts, so a clock of recovery's own ended a share whose window was still going home.
    /// Recovery waits for as long as its consent holds, and the withdrawal bounds its own waits.
    enum WithdrawalWait: Equatable { case proceed, wait, stop }

    static func withdrawalWait(pending: Bool, consent: Bool) -> WithdrawalWait {
        guard consent else { return .stop }
        return pending ? .wait : .proceed
    }

    /// The window moved while recovery held an older sample. Both the bounds and the window have to be read again.
    static func sampleCrossedWithdrawal(sampled: CGRect, live: CGRect?) -> Bool {
        guard let live else { return false }
        return live != sampled
    }

    /// A withdrawal crossed the restart that follows recovery's proof of its window: one already under
    /// way at the proof (claimed during recovery's last lookup, the window not yet moved), one claimed
    /// during the last drain, or the restore that restart ran itself. An overlap requires a new lookup
    /// even when the window came back to the same rectangle.
    static func withdrawalOverlapped(claimsAtProof: Int, claimsNow: Int, pendingAtProof: Bool) -> Bool {
        pendingAtProof || claimsNow != claimsAtProof
    }

    /// What recovery does with the window it looked up once a withdrawal has overlapped it, read after the
    /// last drain and any move, with no wait before the filter. A withdrawal rebinds the share's frame to
    /// where it left the window, so a live frame that is not the share's is not recovery's to adopt.
    /// The window in hand is kept only when ScreenCaptureKit listed it after the withdrawal returned:
    /// a home that coincides with the staged rectangle still needs that one lookup.
    enum RecoveredWindow: Equatable { case keep, reacquire, refuse }

    static func recoveredWindow(sampled: CGRect, live: CGRect?, shareFrame: CGRect, lookedUpSince: Bool) -> RecoveredWindow {
        guard let live, live.width >= 1, live.height >= 1, live == shareFrame else { return .refuse }
        return lookedUpSince && !sampleCrossedWithdrawal(sampled: sampled, live: live) ? .keep : .reacquire
    }

    /// The stage's way home is the frame from before the fit. The fitted frame is not one.
    static func stagedHome(preShare: CGRect?, fitted: CGRect) -> CGRect? {
        _ = fitted
        return preShare
    }

    /// The fit record stays until staging has succeeded and the stage is keeping that pre-share home.
    static func retainsPreFitRecord(stagingSucceeded: Bool) -> Bool { !stagingSucceeded }

    /// Ordinary Stop waits for the window to leave. Exit still removes the display immediately. A sibling keeps it.
    enum StopStage: Equatable { case none, synchronous, waitForHome, keepForSibling }

    static func scopedStopStage(ownsDisplay: Bool, siblingReplacement: Bool, processExiting: Bool) -> StopStage {
        guard ownsDisplay else { return .none }
        if siblingReplacement { return .keepForSibling }
        if processExiting { return .synchronous }
        return .waitForHome
    }

    struct SeenWindow: Equatable {
        var id: UInt32
        var title: String
        var onScreen: Bool
    }

    /// The selected window's live title, unique among same-frame windows on every Space.
    enum WindowPick: Equatable { case exact, ambiguous, absent }

    static func liveWindowPick(selected: UInt32, liveTitle: String, sameFrame: [SeenWindow]) -> WindowPick {
        guard selected != 0, !liveTitle.isEmpty else { return .absent }
        let chosen = sameFrame.filter { $0.id == selected }
        guard chosen.count == 1, let only = chosen.first, only.onScreen, only.title == liveTitle else { return .absent }
        if sameFrame.contains(where: { $0.id != selected && $0.title == liveTitle }) { return .ambiguous }
        return .exact
    }

    /// The first confirmed look with no physical panel starts the settle clock. Later confirmed
    /// looks keep that time. An unknown look neither starts it nor clears it, so it cannot authorize
    /// a display. A physical panel or display sleep clears it.
    static func noteHeadlessWant(existing: Double?, physical: Int, asleep: Bool, known: Bool, now: Double) -> Double? {
        guard known else { return existing }
        if physical > 0 || asleep { return nil }
        return existing ?? now
    }

    /// What the watcher does with one confirmed or unknown look. Unknown never creates and never
    /// treats the last screen as gone. Sleep and a returned screen both release a stage we own.
    /// A confirmed loss of the last physical screen is the other direction.
    enum WatchAction: Equatable {
        case keep
        case releaseForScreen
        case releaseForSleep
        case stageForHeadless
    }

    static func watchAction(owned: Bool, known: Bool, physical: Int, asleep: Bool,
                            make: Watch.Make, release: Watch.Release, permitsDisplay: Bool = true) -> WatchAction {
        guard known else { return .keep }
        // An opted-out host never starts a stage. One it already owns can still come down.
        guard permitsDisplay || owned else { return .keep }
        if owned {
            if asleep { return .releaseForSleep }
            if case .release = release { return .releaseForScreen }
            return .keep
        }
        if asleep || physical > 0 { return .keep }
        if case .make = make { return .stageForHeadless }
        return .keep
    }

    /// Durable count of actual display creation only. An Accessibility refusal is not one.
    /// `interruptedExit` counts a marker left armed when the process died during creation.
    struct CreateLatch: Equatable {
        var armed = false
        var count = 0
        var held: Bool { count >= 2 }

        mutating func arm() { armed = true }

        mutating func created() {
            armed = false
            count = 0
        }

        mutating func creationFailed() {
            armed = false
            count += 1
        }

        mutating func interruptedExit() {
            if armed { creationFailed() }
        }

        mutating func tryAgain() {
            armed = false
            count = 0
        }

        /// The create was abandoned because the share ended. Not a failure, and not a success.
        mutating func disarmed() { armed = false }
    }

    enum CreateEvent: Equatable { case armed, created, failed, disarmed }

    /// The size passed to `VirtualStage.prepare` is the stage's own window size, and the
    /// envelope is at least that size and at least the stage's own envelope. A desktop-sized
    /// substitute (upstream's 1920×1080 fallback, or a device-filling desktop) does not pass.
    static func usesStageSize(window: CGSize, envelope: CGSize, stageWindow: CGSize, stageEnvelope: CGSize) -> Bool {
        guard finite(window), finite(envelope), finite(stageWindow), finite(stageEnvelope) else { return false }
        guard window.width > 0, window.height > 0, envelope.width > 0, envelope.height > 0 else { return false }
        guard abs(window.width - stageWindow.width) <= 0.5, abs(window.height - stageWindow.height) <= 0.5 else { return false }
        guard envelope.width + 0.5 >= stageWindow.width, envelope.height + 0.5 >= stageWindow.height else { return false }
        return envelope.width + 0.5 >= stageEnvelope.width && envelope.height + 0.5 >= stageEnvelope.height
    }

    private static func finite(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite
    }

    enum Cause: Equatable {
        case stop
        case disconnect
        case offConsole
        case captureFailure
        case screenReturned
        case displayLost
    }

    /// Every one of these restores the window and removes a stage display this rule made.
    static func mustRelease(_ cause: Cause) -> Bool {
        switch cause {
        case .stop, .disconnect, .offConsole, .captureFailure, .screenReturned, .displayLost:
            return true
        }
    }

    /// When the stage may be made, and when a returned physical screen sends it away.
    /// Times are seconds on the coordinator's clock. The first look only records what it found.
    struct Watch: Equatable {
        static let settle: Double = 1
        static let settleCap: Double = 3
        static let hysteresis: Double = 2

        private(set) var real = 0
        private(set) var list: [String]?
        private(set) var listChangedAt: Double?
        private(set) var realGoneAt: Double?
        private(set) var realBackAt: Double?
        private(set) var cameBackAt: Double?
        private(set) var asleep = false

        init() {}

        mutating func saw(real: Int, list: [String], asleep: Bool = false, at now: Double) {
            if let before = self.list, before != list { listChangedAt = now }
            if self.list != nil, self.real > 0, real == 0 { realGoneAt = now }
            if self.list != nil, self.real == 0, real > 0 { realBackAt = now }
            if self.list != nil, self.asleep, !asleep { cameBackAt = now }
            self.list = list
            self.real = real
            self.asleep = asleep
        }

        mutating func cameBack(at now: Double) { cameBackAt = now }

        enum Make: Equatable { case no, asleep, wait(until: Double), make }

        func make(wantedSince: Double, now: Double) -> Make {
            guard real == 0 else { return .no }
            guard !asleep else { return .asleep }
            let settled = max(listChangedAt ?? -.infinity, wantedSince) + Self.settle
            let noScreen = max(realGoneAt ?? -.infinity, cameBackAt ?? -.infinity) + Self.hysteresis
            let ready = min(max(settled, noScreen), wantedSince + Self.settleCap)
            return now >= ready ? .make : .wait(until: ready)
        }

        /// Settling uses the first confirmed empty look. A missing confirmation waits.
        /// An unknown list does not borrow the overall timeout. The give-up clock is separate.
        func settleMake(confirmedEmptySince: Double?, displaysKnown: Bool, now: Double) -> Make {
            guard displaysKnown else { return .wait(until: now + 1) }
            guard let confirmedEmptySince else { return .wait(until: now + Self.settle) }
            return make(wantedSince: confirmedEmptySince, now: now)
        }

        static func giveUp(started: Double) -> Double { started + settleCap }

        enum Release: Equatable { case keep, wait(until: Double), release }

        func release(now: Double) -> Release {
            guard real > 0 else { return .keep }
            let ready = (realBackAt ?? -.infinity) + Self.hysteresis
            return now >= ready ? .release : .wait(until: ready)
        }
    }

    /// What a scoped generation does once its capture is live. Settlement comes before the catalog
    /// on a path that publishes one. Mirror start is not one of these paths.
    enum ScopedLiveStep: Equatable {
        case settle
        case publishCatalog
    }

    /// `activated` is the capture going live. Matching bounds do not skip settlement. `catalog` is
    /// false when the caller publishes the catalog for a reason other than this activation.
    static func scopedGenerationLive(activated: Bool, boundsMatch: Bool, mirror: Bool, catalog: Bool) -> [ScopedLiveStep] {
        guard activated, !mirror else { return [] }
        let skipSettlementWhenBoundsMatch = false
        if boundsMatch && skipSettlementWhenBoundsMatch { return [] }
        var steps: [ScopedLiveStep] = [.settle]
        if catalog { steps.append(.publishCatalog) }
        return steps
    }
}
