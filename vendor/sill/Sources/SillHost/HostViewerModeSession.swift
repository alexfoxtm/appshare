import Foundation
import StreamProtocol

/// One instance belongs to one authenticated socket. Offers are single-use and bound to the
/// console revision. Delayed capture, picker and PTY work retain their original selection.
final class HostViewerModeSession: @unchecked Sendable {
    struct Selection: Equatable, Sendable {
        let mode: ViewerMode
        let lockRevision: UInt64
        let display: String?
        let control: Bool
        let replacesDisplay: Bool
        let id = UUID()
        let singleRequest: String?
        /// The offer generation this dedicated Terminal request consumed, when it is one.
        let terminalRequest: String?
        /// Fixed for a window request: 60 s. A Terminal request's wait starts at its first pending
        /// list (`HostViewerModeSession.terminalDeadline`), as the contract says, never at selection.
        let deadline: ContinuousClock.Instant?

        init(mode: ViewerMode, lockRevision: UInt64, display: String? = nil, control: Bool = false,
             replacesDisplay: Bool = false, singleRequest: String? = nil, terminalRequest: String? = nil) {
            self.singleRequest = singleRequest
            self.terminalRequest = terminalRequest
            deadline = singleRequest == nil ? nil : ContinuousClock.now + .seconds(60)
            self.mode = mode
            self.lockRevision = lockRevision
            self.display = display
            self.control = control
            self.replacesDisplay = replacesDisplay
        }
    }

    /// What the granted picture's source is right now. `waiting` is temporary: the window is off
    /// screen, the window server cannot be read, or it is live at another frame while the frozen
    /// choice is retired, so no new picture or input passes, but the grant, the selection and the
    /// connection stay. A confirmed close fences the source until the watch retires the
    /// connection; other ends cancel immediately.
    enum SourceState: Equatable {
        case live
        case waiting
        case windowClosed
        case ended
    }

    static func negotiates(version: Int?, encrypted: Bool, paired: Bool, local: Bool) -> Bool {
        version == ViewerModeState.version && encrypted && paired && local
    }

    /// The dedicated Terminal channel needs the viewer-modes version and its own marker on the
    /// same encrypted pairing over Home or the verified AppShare Network ingress.
    static func negotiatesTerminalConsent(version: Int?, terminal: Int?, encrypted: Bool, paired: Bool,
                                          local: Bool) -> Bool {
        negotiates(version: version, encrypted: encrypted, paired: paired, local: local)
            && terminal == ViewerTerminalConsent.version
    }

    /// Kind 23 for the dedicated Terminal channel carries the four ordinary values, `viewerModes`
    /// and `terminalConsent` only. Every other capability is a mixed Hello and is refused, so no
    /// other grant, mode, picker, file, sign-in or legacy Terminal path can ride this link.
    static func terminalConsentHello(_ hello: Hello) -> Bool {
        guard hello.appVersion != nil, hello.build != nil, hello.device != nil,
              hello.protocol == SillProtocol.current,
              hello.viewerModes == ViewerModeState.version,
              hello.terminalConsent == ViewerTerminalConsent.version else { return false }
        return hello.audio == nil && hello.offConsoleView == nil && hello.scopedAudio == nil
            && hello.scopedMicSetup == nil && hello.scopedScroll == nil && hello.scopedSiblingFollow == nil
            && hello.scopedWindowSwitch == nil && hello.sessionCheck == nil && hello.singleWindow == nil
            && hello.mirrorAutomaticControl == nil && hello.sessionThumbnails == nil
            && hello.scopedFieldFocus == nil && hello.mirrorFieldFocus == nil && hello.mirrorFieldTap == nil
            && hello.mirrorWorkspaces == nil && hello.compactQuality == nil && hello.pipPictureOwner == nil
            && hello.viewerCredit == nil && hello.scopedDivider == nil && hello.inlineBackspace == nil
            && hello.inlineLiteralInput == nil && hello.inlineSubmit == nil && hello.scopedFieldTap == nil
            && hello.scopedSlider == nil && hello.unlockDialog == nil && hello.scopedFieldContinuation == nil
            && hello.terminalInputFeedback == nil && hello.terminalKeyExtras == nil && hello.screenSignIn == nil
            && hello.screenSignInAccount == nil && hello.screenSignInDisplay == nil
            && hello.screenSignInHandoff == nil && hello.screenSignInFeedback == nil
            && hello.fileReceive == nil && hello.fileSend == nil && hello.uploadGrantBinding == nil
            && hello.captureGeometry == nil
            && hello.virtualDesktop == nil && hello.macTerminal == nil && hello.macTerminalResume == nil
            && hello.macTerminalPersistence == nil && hello.approval == nil
    }

    /// This connection's own identity, fixed for the session. A Stop or Allow target carries it,
    /// so a row drawn for one connection never acts on another; a reconnect makes a new session
    /// and a new identity.
    let identity = UUID()

    private let lock = NSLock()
    private var generation = UUID()
    private var offered: [ViewerMode] = []
    private var revision: UInt64?
    private var selection: Selection?
    private var active: ViewerMode?
    static let recordingDenied = "permission:screenRecording"
    static let accessibilityDenied = "permission:accessibility"
    private var note: String?
    private var sentPicture: String?
    private var mirror: ViewerMirrorState?
    let automaticMirrorControl: Bool
    /// The hello's `mirrorControlConsent` 1: this viewer may be asked, and only the Mac's answer grants.
    let mirrorControlConsent: Bool

    private let singleWindow: Int?
    private var window: ViewerSingleWindow?
    private var pendingSent = false
    /// Generation 2: the one choose this pending window takes. A second is never another selection.
    private var chosenWindowID: String?
    // Artwork of one list: icons and stills share one viewer, one rate, one byte total and one 20 s
    // deadline. A still is asked per drawn row and served from one queue in ask order.
    private var artworkViewer: ObjectIdentifier?
    private var artworkGeneration: UUID?
    private var artworkDeadline: ContinuousClock.Instant?
    private var nextArtwork = ContinuousClock.now
    private var sentIcons = Set<String>()
    private var sentStills = Set<String>()
    private var artworkBytes = 0
    private var iconAsked = false
    private var stillQueue: [String] = []
    private var stillAsked = Set<String>()
    /// The dedicated Terminal consent this link negotiated (`Hello.terminalConsent`): the state
    /// published in `ViewerModeState.terminalConsent`, and the only flow it may run.
    private let terminalConsent: Int?
    private var terminal: ViewerTerminalConsent?
    private var terminalPendingSent = false
    private var terminalOpening = false
    private var terminalOpened = false
    /// 60 s from the first pending list, fixed: a republish, a refresh or the prompt never extends it.
    private var terminalDeadline: ContinuousClock.Instant?
    /// When the request began: the client's own budget bounds a wait whose pending list never made
    /// it onto the wire, so a dropped publication cannot hold the one viewer slot forever.
    private var terminalRequestedAt: ContinuousClock.Instant?
    /// A pending or granted Terminal list this exact selection needed was not published. The watch
    /// closes the link instead of trusting a state the peer never saw.
    private var terminalHandoffLost = false
    /// The selection and Mac epoch the person's one approval was given under. Bound to the
    /// attachment through the final post-await checks, so a sleep, Stop or replacement between
    /// approval and open cannot spend the grant.
    private var terminalApproval: (selection: UUID, epoch: UInt64)?
    /// The Mac's one-time Mirror control decision, pending or granted (`MirrorControlConsent`).
    /// `offered` is the coordinator's to add: it alone knows the display, pause and Accessibility.
    private var mirrorControl: MirrorControlConsent?
    /// The person at the Mac pressed Stop Control for this connection: no control is offered,
    /// granted or hinted at until Allow Control, and no other view (App Windows, Terminal) is
    /// offered either: only Mirror, to watch. Only Stop Control sets it; a pause, Space, prompt,
    /// lock, permission or display loss is not a person's no. It survives every other change and
    /// dies with the session. A paired device's Stop is kept by its pairing identity in the
    /// coordinator, saved across restarts, so a reconnect stays stopped; this mark is what a
    /// connection with no pairing key has.
    private var mirrorControlStopped = false
    /// The request of the approved Space switch running now: while it runs the grant is published
    /// as a pending consent with the same request and no scope, and only the switch's own success
    /// resumes it. A stop, a new selection or any other retirement clears it with the consent.
    private var mirrorControlSuspend: String?
    /// The pending Mirror list reached this socket: the Mac never asks before the viewer can see it.
    private var mirrorControlSent = false
    /// The pending generation minted when the ask was consumed (`N`).
    private var mirrorControlSuccessor: String?
    /// The exact generation of the pending list actually committed to this socket. Approval
    /// needs it to still be both the current and the minted generation.
    private var mirrorControlCommitted: String?
    private var sourceCurrent: (@Sendable () -> SourceState)?
    private var closedWindow: UUID?

    func windowClosed(for scope: UUID) -> Bool {
        lock.withLock { closedWindow == scope && selection?.id == scope }
    }
    // A socket used for this flow is never recycled, even between reset and NWConnection cancellation.
    private var dedicated = false
    /// A single window's flow ended with a note while its connection was kept for the picker: the
    /// next offer presents the one window again, beside that note, so the device can choose a second
    /// time. Only such a kept picker sets it; a selection or another reset clears it.
    private var singleWindowRetry = false

    init(automaticMirrorControl: Bool = false, singleWindow: Int? = nil, terminalConsent: Int? = nil,
         mirrorControlConsent: Bool = false) {
        self.automaticMirrorControl = automaticMirrorControl
        self.singleWindow = singleWindow
        self.terminalConsent = terminalConsent
        self.mirrorControlConsent = mirrorControlConsent
    }

    /// This link runs the dedicated Terminal consent, never the legacy Terminal flow.
    var supportsTerminalConsent: Bool { terminalConsent == ViewerTerminalConsent.version }

    /// Build from an allowlist before any legacy side-channel registrations take place.
    static func singleWindowList(_ state: ViewerModeState, macName: String, launchID: String,
                                 info: WindowInfo?) -> WindowList? {
        // A note beside an offer is the reason to choose again (a kept picker after a failed
        // restart), never a refusal: only a note on a pending or granted window refuses it.
        guard let single = state.singleWindow, single.version == 1 || single.version == 2,
              state.mirror == nil, state.offered.contains(.windows),
              state.note == nil || single.phase == .offered
                  || (state.note == recordingDenied && single.version == 2
                      && single.phase == .pending && single.choices?.isEmpty == true),
              ViewerMirrorState.isDisplayID(state.generation) else { return nil }
        var list = WindowList(macName: macName, windows: [], active: .none,
                              launchID: launchID.lowercased(), protocol: SillProtocol.current)
        list.scopedWindow = true
        list.viewerModes = state
        switch single.phase {
        case .offered:
            guard state.active == nil, info == nil, single.request == nil,
                  single.windowId == nil, single.pictureScope == nil,
                  single.choices == nil, single.control == nil else { return nil }
        case .pending, .granted:
            guard state.offered == [.windows], let request = single.request,
                  ViewerMirrorState.isDisplayID(request), request != state.generation else { return nil }
            if single.version == 1 {
                guard single.choices == nil, single.control == nil else { return nil }
            } else if single.phase == .pending {
                // Pending may carry the frozen list, or no field while the Mac is still looking.
                guard single.control == nil,
                      single.choices.map({ ViewerSingleWindow.validChoices($0, request: request,
                                                                           generation: state.generation) }) ?? true
                else { return nil }
            } else {
                // Granted names the window and its fresh picture scope; input only when truly offered.
                guard single.choices == nil, single.control == nil || single.control == true else { return nil }
            }
            if single.phase == .pending {
                guard state.active == nil, info == nil, single.windowId == nil, single.pictureScope == nil else { return nil }
            } else {
                guard state.active == .windows, let info, info.id > 0, single.windowId == info.id,
                      let scope = single.pictureScope, ViewerMirrorState.isDisplayID(scope),
                      scope != state.generation, scope != request else { return nil }
                list.windows = [info]
                list.active = .window(info.id)
            }
        }
        return list
    }

    /// The dedicated Terminal channel's one list: no windows, no source, no other capability, only
    /// the consent state. Offered names nothing; pending names the consumed request; granted names
    /// the request and the single attachment the one kind 210 open must carry.
    static func terminalConsentList(_ state: ViewerModeState, macName: String, launchID: String) -> WindowList? {
        guard let terminal = state.terminalConsent, terminal.valid, state.singleWindow == nil,
              state.offered == [.terminal], state.mirror == nil, state.note == nil,
              ViewerMirrorState.isDisplayID(state.generation) else { return nil }
        switch terminal.phase {
        case .offered:
            guard state.active == nil else { return nil }
        case .pending:
            guard state.active == nil, let request = terminal.request, request != state.generation else { return nil }
        case .granted:
            guard state.active == .terminal, let request = terminal.request, let attachment = terminal.attachment,
                  request != state.generation, attachment != state.generation else { return nil }
        }
        var list = WindowList(macName: macName, windows: [], active: .none,
                              launchID: launchID.lowercased(), protocol: SillProtocol.current)
        list.scopedWindow = true
        list.viewerModes = state
        return list
    }

    var supportsSingleWindow: Bool { singleWindow == 1 || singleWindow == 2 }
    /// The device chooses one exact window from the Mac's frozen list (generation 2).
    var isSingleWindowV2: Bool { singleWindow == 2 }
    var isDedicated: Bool { lock.withLock { dedicated } }

    // Older iOS viewers read any note on the initial grant as a refusal.
    func sentPictureOffer(_ state: ViewerModeState) {
        lock.withLock {
            guard let scope = state.mirror?.pictureScope, scope == mirror?.pictureScope else { return }
            sentPicture = scope
        }
    }

    func pictureSent(_ scope: UUID) -> Bool {
        lock.withLock { sentPicture == scope.uuidString.lowercased() }
    }

    func sentPending(_ state: ViewerModeState) {
        lock.withLock {
            if state.singleWindow?.phase == .pending, state.singleWindow == window,
               state.generation == generation.uuidString.lowercased() { pendingSent = true }
            if state.terminalConsent == terminal, state.generation == generation.uuidString.lowercased() {
                // A Terminal state that reached the peer clears an earlier failed publication and
                // anchors the fixed wait to the first pending enqueue, never refreshing it.
                terminalHandoffLost = false
                if state.terminalConsent?.phase == .pending {
                    terminalPendingSent = true
                    if terminalDeadline == nil, let started = terminalRequestedAt {
                        terminalDeadline = min(started + .seconds(65), ContinuousClock.now + .seconds(60))
                    }
                }
            }
        }
    }

    func awaitingConsent(_ candidate: Selection) -> Bool {
        lock.withLock { selection == candidate && window?.phase == .pending && pendingSent }
    }

    func hasSingleWindow(_ candidate: Selection) -> Bool {
        lock.withLock { selection == candidate && window != nil }
    }

    /// Generation 2: the pending list without choices reached the socket, so the Mac may enumerate
    /// the exact windows now. Choices are published once; a later call never replaces them.
    var singleWindowPendingPublished: Bool {
        lock.withLock {
            isSingleWindowV2 && window?.phase == .pending && window?.choices == nil && pendingSent
        }
    }

    /// Offers the one frozen list for this pending request. The pending generation rotates so the
    /// update is a fresh list, but the request and the selection's deadline do not change.
    func publishChoices(_ choices: [ViewerSingleWindow.Choice], captureDenied: Bool = false) -> Bool {
        lock.withLock {
            guard isSingleWindowV2, let current = window, current.phase == .pending,
                  current.version == 2, current.choices == nil, let request = current.request else { return false }
            var next = UUID()
            while choices.contains(where: { $0.id == next.uuidString.lowercased() }) { next = UUID() }
            guard ViewerSingleWindow.validChoices(choices, request: request,
                                                  generation: next.uuidString.lowercased()) else { return false }
            if captureDenied {
                guard pendingSent, choices.isEmpty else { return false }
                note = Self.recordingDenied
                selection = nil
            }
            generation = next
            pendingSent = false
            window = .init(phase: .pending, request: request, version: 2, choices: choices)
            clearArtworkLocked()
            return true
        }
    }

    func requestIcons(offer: String, generation: String, viewer: ObjectIdentifier, at revision: UInt64,
                      foreground: Bool) -> [ViewerSingleWindow.Choice]? {
        lock.withLock {
            guard isSingleWindowV2, dedicated, foreground, self.revision == revision,
                  selection?.singleRequest == offer, selection?.lockRevision == revision,
                  let deadline = selection?.deadline, .now < deadline,
                  self.generation.uuidString.lowercased() == generation, pendingSent,
                  window?.phase == .pending, window?.request == offer, chosenWindowID == nil,
                  let choices = window?.choices, !choices.isEmpty, !iconAsked,
                  artworkViewer == nil || artworkViewer == viewer else { return nil }
            iconAsked = true
            if artworkViewer == nil {
                artworkViewer = viewer
                artworkGeneration = self.generation
                artworkDeadline = min(deadline, .now + .seconds(20))
            }
            return choices
        }
    }

    /// Queues one still for a drawn row: the icon gate, unchanged, plus one ask per choice and the
    /// same artwork deadline the icons started. A repeat, an unknown choice or another viewer is dropped.
    func requestStill(offer: String, generation: String, choice: String, viewer: ObjectIdentifier,
                      at revision: UInt64, foreground: Bool, now: ContinuousClock.Instant = .now) -> Bool {
        lock.withLock {
            guard isSingleWindowV2, dedicated, foreground, self.revision == revision,
                  selection?.singleRequest == offer, selection?.lockRevision == revision,
                  let deadline = selection?.deadline, now < deadline,
                  self.generation.uuidString.lowercased() == generation, pendingSent,
                  window?.phase == .pending, window?.request == offer, chosenWindowID == nil,
                  let choices = window?.choices, choices.contains(where: { $0.id == choice }),
                  artworkViewer == nil || artworkViewer == viewer,
                  artworkDeadline.map({ now < $0 }) ?? true,
                  stillAsked.insert(choice).inserted else { return false }
            if artworkViewer == nil {
                artworkViewer = viewer
                artworkGeneration = self.generation
                artworkDeadline = min(deadline, now + .seconds(20))
            }
            stillQueue.append(choice)
            return true
        }
    }

    /// Whether an artwork could still be written: past the deadline or a choice, encoding one is waste.
    var artworkDue: Bool {
        lock.withLock { artworkDeadline.map { .now < $0 } == true && artworkGeneration == generation && chosenWindowID == nil }
    }

    func invalidateArtwork() {
        lock.withLock { artworkDeadline = nil }
    }

    /// The next still to capture, in ask order, taken from the queue. Nil once the list ends, a
    /// choice is taken, the deadline passes, or the ask was not this viewer's.
    func nextStill(offer: String, generation: String, viewer: ObjectIdentifier, at revision: UInt64,
                   foreground: Bool, now: ContinuousClock.Instant = .now) -> String? {
        lock.withLock {
            guard artworkViewer == viewer, foreground, self.revision == revision,
                  artworkGeneration?.uuidString.lowercased() == generation,
                  self.generation.uuidString.lowercased() == generation,
                  let deadline = artworkDeadline, now < deadline,
                  chosenWindowID == nil, window?.phase == .pending, pendingSent, window?.request == offer,
                  !stillQueue.isEmpty else { return nil }
            return stillQueue.removeFirst()
        }
    }

    /// Serialize the last check and the nonblocking handoff with choose/reset. One image per
    /// 260 ms bounds even maximum-sized packets to <64 KiB/s, with a one-packet burst. This link
    /// has no receiver credit, so the total bounds what a slow one can buffer ahead of a picture.
    func writeIcon(_ png: Data, choice: String, to viewer: ObjectIdentifier, at revision: UInt64,
                   revoked: Bool, foreground: Bool, pendingBytes: Int, now: ContinuousClock.Instant = .now,
                   write: (Data) -> Void) {
        lock.withLock {
            guard artworkViewer == viewer, !revoked, foreground, pendingBytes == 0,
                  artworkGeneration == generation, self.revision == revision,
                  let deadline = artworkDeadline, now < deadline, now >= nextArtwork,
                  chosenWindowID == nil, window?.phase == .pending, pendingSent,
                  let offer = window?.request, window?.choices?.contains(where: { $0.id == choice }) == true,
                  let payload = ExactWindowIcon.encode(offer: offer, choice: choice, png: png),
                  artworkBytes + payload.count <= ExactWindowIcon.maxTotalBytes,
                  sentIcons.insert(choice).inserted else { return }
            artworkBytes += payload.count
            nextArtwork = now + .milliseconds(260)
            write(StreamMessage(kind: .pickerPreview, timestamp: Date().timeIntervalSince1970,
                                isKeyframe: false, payload: payload).serialized())
        }
    }

    /// A still's last check, exactly an icon's: the one viewer, the frozen list, the shared rate,
    /// total and deadline, and nothing after a choice or a revoke. JPEG, so the phone sees a still.
    func writeStill(_ jpeg: Data, choice: String, to viewer: ObjectIdentifier, at revision: UInt64,
                    revoked: Bool, foreground: Bool, pendingBytes: Int, now: ContinuousClock.Instant = .now,
                    write: (Data) -> Void) {
        lock.withLock {
            guard artworkViewer == viewer, !revoked, foreground, pendingBytes == 0,
                  artworkGeneration == generation, self.revision == revision,
                  let deadline = artworkDeadline, now < deadline, now >= nextArtwork,
                  chosenWindowID == nil, window?.phase == .pending, pendingSent,
                  let offer = window?.request, window?.choices?.contains(where: { $0.id == choice }) == true,
                  stillAsked.contains(choice),
                  let payload = ExactWindowStill.encode(offer: offer, choice: choice, jpeg: jpeg),
                  artworkBytes + payload.count <= ExactWindowIcon.maxTotalBytes,
                  sentStills.insert(choice).inserted else { return }
            artworkBytes += payload.count
            nextArtwork = now + .milliseconds(260)
            write(StreamMessage(kind: .pickerPreview, timestamp: Date().timeIntervalSince1970,
                                isKeyframe: false, payload: payload).serialized())
        }
    }

    /// A new offer, list or session starts the artwork over: nothing asked, sent or spent carries in.
    private func clearArtworkLocked() {
        artworkViewer = nil
        artworkGeneration = nil
        artworkDeadline = nil
        nextArtwork = ContinuousClock.now
        sentIcons = []
        sentStills = []
        artworkBytes = 0
        iconAsked = false
        stillQueue = []
        stillAsked = []
    }

    /// The device's one exact choice, from the list that reached it: the same pending request, the
    /// same opaque id, the live lock revision and foreground. A second choose is never a selection.
    func chooseWindow(_ id: String, offer: String, at revision: UInt64, foreground: Bool) -> ViewerSingleWindow.Choice? {
        lock.withLock {
            guard isSingleWindowV2, foreground, self.revision == revision,
                  let current = window, current.phase == .pending, current.version == 2,
                  pendingSent, current.request == offer, chosenWindowID == nil,
                  let choice = current.choices?.first(where: { $0.id == id }) else { return nil }
            chosenWindowID = choice.id
            return choice
        }
    }

    /// Kind 8 for generation 2: the exact granted window, its live selection and revision, and the
    /// grant's own control. The payload's stamp is judged by the caller.
    func windowInputScope(_ id: UInt32, generation: UUID, at revision: UInt64) -> String? {
        lock.withLock {
            guard closedWindow != generation, active == .windows, selection?.id == generation, selection?.lockRevision == revision,
                  self.revision == revision, window?.phase == .granted, window?.version == 2,
                  window?.windowId == id, window?.control == true,
                  let chosenWindowID, window?.pictureScope == chosenWindowID else { return nil }
            return chosenWindowID
        }
    }

    func awaitingTerminalConsent(_ candidate: Selection) -> Bool {
        lock.withLock { selection == candidate && terminal?.phase == .pending && terminalPendingSent }
    }

    func approve(_ candidate: Selection, windowID: UInt32, at revision: UInt64, control: Bool = false,
                 sourceCurrent: @escaping @Sendable () -> SourceState) -> Bool {
        lock.withLock {
            guard selection == candidate, let request = candidate.singleRequest, windowID > 0,
                  candidate.lockRevision == revision, self.revision == revision,
                  let deadline = candidate.deadline, ContinuousClock.now < deadline,
                  window?.phase == .pending, pendingSent, offered == [.windows] else { return false }
            let version = window?.version ?? 1
            // The capture generation remains private. A v2 viewer can only
            // confirm a grant bearing the exact opaque ID it chose.
            let scope: String
            if version == 2 {
                guard let chosenWindowID else { return false }
                scope = chosenWindowID
            } else {
                scope = candidate.id.uuidString.lowercased()
            }
            generation = UUID()
            self.sourceCurrent = sourceCurrent
            active = .windows
            // Generation 1 stays exactly as it was: a version 1 window with no control key.
            // Generation 2 carries control only as a true, and only when input was truly offered.
            window = .init(phase: .granted, request: request, windowId: windowID,
                           pictureScope: scope,
                           version: version, control: version == 2 && control ? true : nil)
            return true
        }
    }

    /// The person at the Mac allowed this exact request once. The grant names the consumed request and
    /// one fresh attachment; the pending list having gone out (which starts the fixed wait) is
    /// required, so no approval can precede the prompt or outlive its 60 s. `epoch` is the Mac's
    /// Terminal epoch the approval was made under; the open and its I/O must still match it.
    func approveTerminal(_ candidate: Selection, at revision: UInt64, epoch: UInt64) -> Bool {
        lock.withLock {
            guard supportsTerminalConsent, selection == candidate, let request = candidate.terminalRequest,
                  candidate.lockRevision == revision, self.revision == revision,
                  let deadline = terminalDeadline, ContinuousClock.now < deadline, !terminalHandoffLost,
                  terminal?.phase == .pending, terminalPendingSent, offered == [.terminal] else { return false }
            generation = UUID()
            active = .terminal
            terminal = ViewerTerminalConsent(phase: .granted, request: request,
                                             attachment: UUID().uuidString.lowercased())
            terminalApproval = (candidate.id, epoch)
            terminalOpening = false
            terminalOpened = false
            return true
        }
    }

    /// The grant's fixed wait expired (the watch loop closes the link when it does). A wait whose
    /// pending list never went out falls back to the client's original request budget.
    var terminalWaitExpired: Bool {
        lock.withLock { terminalWaitExpiredLocked() }
    }

    /// The handoff may continue: its exact publication did not fail and, until the attachment
    /// opens, the bounded wait has not expired. An opened PTY is never timed out here.
    var terminalHandoffLive: Bool {
        lock.withLock {
            if terminalOpened { return true }
            if terminalHandoffLost { return false }
            return !terminalWaitExpiredLocked()
        }
    }

    private func terminalWaitExpiredLocked() -> Bool {
        let now = ContinuousClock.now
        if active == .terminal {
            // Granted: the handoff to the attachment is bounded by the client's original budget.
            return terminalRequestedAt.map { now >= $0 + .seconds(65) } ?? false
        }
        if let terminalDeadline { return now >= terminalDeadline }
        if let terminalRequestedAt { return now >= terminalRequestedAt + .seconds(65) }
        return false
    }

    /// A request for an open consumes the one grant. It stays revocable
    /// throughout startup until its matching opened response is enqueued.
    func markTerminalOpen(_ id: UUID) -> Bool {
        lock.withLock {
            guard terminalOpening, !terminalOpened, !terminalHandoffLost,
                  !terminalWaitExpiredLocked(), active == .terminal, terminal?.phase == .granted,
                  terminal?.attachment == id.uuidString.lowercased(),
                  let selected = selection, selected.id == terminalApproval?.selection
            else { return false }
            terminalOpening = false
            terminalOpened = true
            return true
        }
    }

    var terminalAttachmentIsOpen: Bool { lock.withLock { terminalOpened } }

    /// One exact, still-unconsumed Terminal offer is on this link: the only kind 216 it may send.
    var terminalRequestIsLive: Bool {
        lock.withLock { selection == nil && terminal?.phase == .offered }
    }

    /// The publication of this exact Terminal state was dropped (not sent). Reported from the
    /// network queue, so the handoff watch can close a link the peer never heard from.
    func publicationDropped(_ state: ViewerModeState) {
        lock.withLock {
            guard state.generation == generation.uuidString.lowercased(),
                  let published = state.terminalConsent, published == terminal else { return }
            terminalHandoffLost = true
        }
    }

    /// The first kind 210 open for the granted attachment, once, under the approval's selection and
    /// epoch. A matching close withdraws the grant, also before that open: the attachment can never
    /// open later. Any other open, before the grant or after this one, is refused: a grant permits
    /// exactly one open, and an ended PTY never reopens.
    func terminalFrameAdmitted(_ frame: MacTerminal.Frame, generation: UUID?, at revision: UInt64,
                               epoch: UInt64) -> Bool {
        lock.withLock {
            switch frame.command {
            case .open:
                guard active == .terminal, selection?.id == generation, selection?.lockRevision == revision,
                      self.revision == revision, let terminal, terminal.phase == .granted,
                      terminal.attachment == frame.id.uuidString.lowercased(),
                      let approval = terminalApproval, approval.selection == generation,
                      approval.epoch == epoch, !terminalOpening, !terminalOpened,
                      !terminalHandoffLost, !terminalWaitExpiredLocked() else { return false }
                terminalOpening = true
                return true
            case .input, .resize:
                return terminalOpened && admitsTerminalAttachmentLocked(frame.id, generation: generation, revision: revision,
                                                      epoch: epoch)
            case .close:
                guard let terminal, terminal.phase == .granted,
                      terminal.attachment == frame.id.uuidString.lowercased() else { return false }
                // Before the open this is a withdrawal: the attachment can never open later. After
                // it, the PTY's own finish retires the grant (the completion), so it stays live
                // until then and the close reaches it.
                if !terminalOpened {
                    terminalOpening = false
                    self.terminal = nil
                    active = nil
                    terminalApproval = nil
                    terminalDeadline = nil
                    terminalRequestedAt = nil
                    terminalHandoffLost = false
                }
                return true
            case .start, .reattach, .detach, .opened, .output, .ended:
                return false
            }
        }
    }

    /// A running attachment's later frames: the same grant, still the selected generation, the open
    /// already made, and the approval's epoch still current.
    func admitsTerminalAttachment(_ id: UUID, generation: UUID?, at revision: UInt64, epoch: UInt64) -> Bool {
        lock.withLock { admitsTerminalAttachmentLocked(id, generation: generation, revision: revision, epoch: epoch) }
    }

    /// The nonresumable open this attachment answers, for its one completion: the grant still names
    /// the attachment and the approval's original selection.
    func terminalAttachmentMatches(_ id: UUID) -> Bool {
        lock.withLock {
            terminal?.phase == .granted && terminal?.attachment == id.uuidString.lowercased()
                && selection?.id == terminalApproval?.selection
        }
    }

    private func admitsTerminalAttachmentLocked(_ id: UUID, generation: UUID?, revision: UInt64,
                                                epoch: UInt64) -> Bool {
        active == .terminal && selection?.id == generation && selection?.lockRevision == revision
            && self.revision == revision && terminal?.phase == .granted
            && terminal?.attachment == id.uuidString.lowercased()
            && (terminalOpened || (terminalOpening && !terminalHandoffLost && !terminalWaitExpiredLocked()))
            && terminalApproval?.selection == generation && terminalApproval?.epoch == epoch
    }

    /// Recheck on the sending queue, including after credit backpressure. Never call
    /// the window server while holding the mode lock. A missed identity is terminal, and so is a
    /// confirmed close or a move: only a temporary wait leaves the grant's fields in place.
    func sourceStillLive(for scope: UUID) -> SourceState {
        let check = lock.withLock { selection?.id == scope ? sourceCurrent : nil }
        guard let check else { return .ended }
        let state = check()
        return lock.withLock {
            guard selection?.id == scope, active == .windows else { return .ended }
            // The picture queue can see the close before the coordinator's watch. Fence the
            // source immediately, but leave the socket to the watch for its final notice.
            if state == .windowClosed { closedWindow = scope }
            if closedWindow == scope { return .windowClosed }
            if state == .ended {
                active = nil
                window = nil
                sourceCurrent = nil
            }
            return state
        }
    }

    func admitsWindow(_ id: UInt32, generation: UUID, at revision: UInt64) -> Bool {
        lock.withLock {
            closedWindow != generation && active == .windows && selection?.id == generation && selection?.lockRevision == revision
                && self.revision == revision && window?.phase == .granted && window?.windowId == id
        }
    }

    var selected: Selection? { lock.withLock { selection } }
    var activeMode: ViewerMode? { lock.withLock { active } }

    func admitsMirror(generation: UUID?, at revision: UInt64) -> Bool {
        lock.withLock { active == .mirror && selection?.lockRevision == revision && selection?.id == generation }
    }

    func publishes(_ state: ViewerModeState) -> Bool {
        lock.withLock {
            // A running viewer treats a grantless refresh as a withdrawal. Only the replacement
            // selection may skip that refresh, while Mirror is still offered on this socket.
            if let selection, selection.replacesDisplay, selection.lockRevision == revision,
               active == nil, mirror == nil, note == nil, offered.contains(.mirror) { return false }
            // A cached Mirror list carrying a pending or granted consent never outlives the
            // consent here. An offered one carries no authority and may be republished while this
            // session holds none.
            let consent = publishedMirrorControlLocked
            let consentMatches = state.mirror?.controlConsent == consent
                || (consent == nil && state.mirror?.controlConsent?.phase == .offered)
            return state.generation == generation.uuidString.lowercased() && state.active == active
                && state.mirror == mirror && state.note == note && state.offered == offered
                && state.singleWindow == window && state.terminalConsent == terminal
                && (!dedicated || window != nil || terminal != nil) && consentMatches
        }
    }

    func offer(_ modes: [ViewerMode], at revision: UInt64, mirror: ViewerMirrorState? = nil,
               allowSingleWindow: Bool = true, allowTerminalConsent: Bool = true,
               accessibilityMissing: Bool = false) -> ViewerModeState {
        lock.withLock {
            if note == Self.accessibilityDenied { note = nil }
            if !modes.contains(.mirror), !dedicated, note == Self.recordingDenied { note = nil }
            if accessibilityMissing, !mirrorControlStopped, note == nil, modes.contains(.mirror), active == .mirror,
               let mirror, let scope = mirror.pictureScope, scope == sentPicture,
               !mirror.canControl, mirror.inputPaused != true, mirror.controlScope == nil,
               mirror.controlConsent == nil, mirrorControlConsent, !automaticMirrorControl {
                note = Self.accessibilityDenied
            }
            let priorWindow = window
            let priorTerminal = terminal
            if !dedicated {
                // Preserve a Mirror failure until a new selection or reset clears it. A generation 2
                // link offers the exact-window marker at version 2, a generation 1 link as before.
                // A kept single-window picker offers its one window beside the note that kept it.
                window = supportsSingleWindow && allowSingleWindow && selection == nil
                    && (note == nil || singleWindowRetry) && modes.contains(.windows)
                    ? .init(phase: .offered, version: singleWindow ?? 1) : nil
                terminal = supportsTerminalConsent && allowTerminalConsent && selection == nil && note == nil
                    && modes.contains(.terminal)
                    ? ViewerTerminalConsent(phase: .offered) : nil
            } else if supportsTerminalConsent {
                if !modes.contains(.terminal) || selection?.lockRevision != revision {
                    terminal = nil
                    active = nil
                    terminalOpening = false
                    terminalOpened = false
                    terminalApproval = nil
                    terminalDeadline = nil
                    terminalRequestedAt = nil
                    terminalHandoffLost = false
                }
            } else if !modes.contains(.windows)
                        || (note == Self.recordingDenied ? self.revision : selection?.lockRevision) != revision {
                window = nil
                active = nil
            }
            // A question, or the ability to ask, belongs to the offer it was shown under: a
            // change of consent availability or of Space invalidates an older view-only request
            // instead of leaving it current. Phases of a live consent are not compared: the
            // pending list itself must keep the generation its stop correlates with.
            let consentAvailabilityChanged = (self.mirror?.controlConsent == nil) != (mirror?.controlConsent == nil)
            let spaceChanged = self.mirror?.spaces != mirror?.spaces
            let displayOfferChanged = self.mirror?.displays != mirror?.displays || self.mirror?.display != mirror?.display
                || self.mirror?.canControl != mirror?.canControl || self.mirror?.controlScope != mirror?.controlScope
                || self.mirror?.inputPaused != mirror?.inputPaused || consentAvailabilityChanged || spaceChanged
                || self.mirror?.controlHold != mirror?.controlHold
            if mirror == nil {
                // No picture, no question: a consent never outlives what it was asked about.
                clearMirrorControlLocked()
            }
            if self.revision != revision || offered != modes || displayOfferChanged
                || priorWindow != window || priorTerminal != terminal {
                generation = UUID()
                offered = modes
                self.revision = revision
                if mirrorControl?.phase == .pending {
                    // The question was published under the old offer. Retire it rather than let a
                    // rotated generation be approved for a list the viewer never answered.
                    clearMirrorControlLocked()
                }
            }
            self.mirror = mirror
            return ViewerModeState(generation: generation.uuidString.lowercased(), offered: offered,
                                   active: active, note: note, mirror: mirror, singleWindow: window,
                                   terminalConsent: terminal)
        }
    }

    // A legacy offer can include Mirror and Terminal together. Removing only Terminal
    // preserves the live picture and ensures a later Terminal offer gets a fresh generation.
    func withdrawLegacyTerminalOffer() {
        lock.withLock { offered.removeAll { $0 == .terminal } }
    }

    func rejected(_ request: ViewerModeRequest) {
        lock.withLock {
            guard !dedicated else { return }
            if request.generation == generation.uuidString.lowercased() {
                generation = UUID()
                // A rejected request rotates the offer the question was sent under: the
                // question can no longer be approved for the generation the viewer saw.
                if mirrorControl?.phase == .pending { clearMirrorControlLocked() }
            }
            if window != nil || terminal != nil { return }
            note = Self.viewGoneNote
        }
    }

    /// The one note a device gets when a view it asked for is no longer offered.
    static let viewGoneNote = "The Mac’s available views changed. Choose again."

    func begin(_ request: ViewerModeRequest, at revision: UInt64) -> Selection? {
        lock.withLock {
            guard !dedicated, self.revision == revision, offered.contains(request.mode),
                  request.generation == generation.uuidString.lowercased() else { return nil }
            if let display = request.display, mirror?.displays.contains(where: { $0.id == display }) != true { return nil }
            // A true is never a selection and never a retarget: only the Mac's one-time consent
            // grants input. Refuse it before touching the offer or a live decision.
            if request.mode == .mirror, request.control == true { return nil }
            if request.singleWindow != nil || request.terminalConsent != nil {
                guard request.singleWindow == nil || request.terminalConsent == nil else { return nil }
            }
            var terminalRequest: String?
            if request.singleWindow != nil {
                // The marker must be this link's own generation: 1 stays the Mac-chosen window,
                // 2 the exact device choice. A 2 on a 1 link (or the reverse) is refused.
                guard request.mode == .windows, request.singleWindow == singleWindow,
                      window?.phase == .offered, selection == nil, request.display == nil,
                      request.control == nil else { return nil }
                dedicated = true
            } else if request.terminalConsent != nil {
                guard supportsTerminalConsent, request.mode == .terminal,
                      request.terminalConsent == ViewerTerminalConsent.version, request.display == nil,
                      request.control == nil, terminal?.phase == .offered, selection == nil else { return nil }
                dedicated = true
                terminalRequest = request.generation
                terminalRequestedAt = ContinuousClock.now
            } else if singleWindow != nil && request.mode == .windows {
                return nil
            } else if supportsTerminalConsent && request.mode == .terminal {
                // A link that negotiated the consent marker never falls back to the legacy
                // Terminal elevation: the request must carry the marker and pass the prompt.
                return nil
            }
            window = dedicated && request.singleWindow != nil
                ? .init(phase: .pending, request: request.generation, version: request.singleWindow ?? 1) : nil
            chosenWindowID = nil
            clearArtworkLocked()
            if let terminalRequest { terminal = ViewerTerminalConsent(phase: .pending, request: terminalRequest) }
            let control = false
            let replacesDisplay = request.mode == .mirror && active == .mirror && request.display != nil
                && request.display != mirror?.display && selection?.lockRevision == revision
                && mirror?.pictureScope == selection?.id.uuidString.lowercased()
            let next = Selection(mode: request.mode, lockRevision: revision, display: request.display,
                                 control: control, replacesDisplay: replacesDisplay,
                                 singleRequest: dedicated && request.singleWindow != nil ? request.generation : nil,
                                 terminalRequest: terminalRequest)
            generation = UUID()
            selection = next
            active = nil
            note = nil
            singleWindowRetry = false
            mirror = nil
            clearMirrorControlLocked()
            return next
        }
    }

    /// The current offer generation, for a pending consent's stop correlation.
    var offerGeneration: String { lock.withLock { generation.uuidString.lowercased() } }
    /// The Mac's pending or granted Mirror control as the viewer is told it: a running Space
    /// switch suspends a grant into a pending list with the same request, never another question.
    var mirrorControlState: MirrorControlConsent? { lock.withLock { publishedMirrorControlLocked } }
    var mirrorControlGranted: Bool { lock.withLock { mirrorControl?.phase == .granted } }
    /// The request of the running Space switch, while the consent is suspended for it.
    var mirrorControlSuspended: String? { lock.withLock { mirrorControlSuspend } }
    var hasPendingControls: Bool { lock.withLock { mirrorControl != nil || window?.phase == .pending } }

    /// Whether the person at the Mac stopped control for this connection.
    var mirrorControlIsStopped: Bool { lock.withLock { mirrorControlStopped } }

    /// Stop Control at the Mac: end the question or grant and keep control off this connection
    /// until Allow Control. The offer generation rotates, so every cached list built on the old
    /// consent is invalid now.
    func markMirrorControlStopped() {
        lock.withLock {
            mirrorControlStopped = true
            generation = UUID()
            clearMirrorControlLocked()
        }
    }

    /// Allow Control at the Mac: the exact connection the row was drawn for may be offered
    /// control again. False for another connection's identity, or when nothing was stopped.
    @discardableResult
    func allowMirrorControl(_ connection: UUID) -> Bool {
        lock.withLock {
            guard connection == identity, mirrorControlStopped else { return false }
            mirrorControlStopped = false
            generation = UUID()
            return true
        }
    }

    /// The consent as published. Call with the lock held.
    private var publishedMirrorControlLocked: MirrorControlConsent? {
        mirrorControlSuspend.map { MirrorControlConsent(phase: .pending, request: $0) } ?? mirrorControl
    }

    /// Suspends a granted consent for the approved viewer's Space switch: the list is published
    /// as pending with the same request and no scope, so nothing is injected meanwhile and no one
    /// else may be asked or granted. Returns the request, or nil when there is no grant to suspend.
    func suspendMirrorControlForSwitch() -> String? {
        lock.withLock {
            guard let current = mirrorControl, current.phase == .granted,
                  let request = current.request, mirrorControlSuspend == nil else { return nil }
            mirrorControlSuspend = request
            generation = UUID()
            return request
        }
    }

    /// The switch reached the asked desktop: the same request is granted again under a new list
    /// generation. The input scope is the coordinator's to mint first. False when anything else
    /// moved (a stop, a replacement selection, another suspension), so a late result grants nothing.
    func resumeMirrorControlForSwitch(request: String) -> Bool {
        lock.withLock {
            guard mirrorControlSuspend == request, mirrorControl?.phase == .granted else { return false }
            mirrorControlSuspend = nil
            generation = UUID()
            return true
        }
    }

    /// A claim that did not move control: the list it answered is spent, so the next one carries a
    /// new generation. No note: the picture and its offers did not change.
    func refusedMirrorClaim() {
        lock.withLock { generation = UUID() }
    }

    /// Drops the Mirror control decision and every send correlation attached to it. The caller
    /// rotates the offer generation when the old decision must stop being approvable.
    /// Call with the lock held.
    private func clearMirrorControlLocked() {
        mirrorControl = nil
        mirrorControlSuspend = nil
        mirrorControlSent = false
        mirrorControlSuccessor = nil
        mirrorControlCommitted = nil
    }

    /// Marks the pending Mirror list as committed to this socket, after `sendScoped` queued it.
    func sentMirrorControlPending(_ state: ViewerModeState) {
        lock.withLock {
            if state.mirror?.controlConsent?.phase == .pending,
               state.mirror?.controlConsent == mirrorControl,
               state.generation == generation.uuidString.lowercased() {
                mirrorControlSent = true
                mirrorControlCommitted = state.generation
            }
        }
    }

    /// Whether the pending question for `request` reached the viewer: the Mac never asks before the
    /// viewer can see what it is answering. A rotated offer is no longer the committed question.
    func awaitingMirrorControlConsent(request: String) -> Bool {
        lock.withLock {
            mirrorControlSent && mirrorControl?.phase == .pending && mirrorControl?.request == request
                && mirrorControlCommitted == generation.uuidString.lowercased()
        }
    }

    /// Whether the question for `request` is still exactly pending, for the prompt's loop.
    func stillPendingMirrorControl(request: String) -> Bool {
        lock.withLock { mirrorControl?.phase == .pending && mirrorControl?.request == request }
    }

    /// Consumes the current offer for a marked request. One ask per offer: it rotates the offer to
    /// the pending generation and keeps the request generation for correlation.
    func beginMirrorControl(_ request: ViewerModeRequest, at revision: UInt64) -> String? {
        lock.withLock {
            guard mirrorControlConsent, !dedicated, !mirrorControlStopped, self.revision == revision,
                  offered.contains(.mirror),
                  active == .mirror, selection?.mode == .mirror, request.mode == .mirror,
                  request.control == false, request.mirrorControlConsent == MirrorControl.generation,
                  let display = request.display, mirror?.display == display, mirror?.controlScope == nil,
                  mirrorControl == nil, request.generation == generation.uuidString.lowercased() else { return nil }
            generation = UUID()
            let successor = generation.uuidString.lowercased()
            mirrorControl = .init(phase: .pending, request: request.generation)
            mirrorControlSent = false
            mirrorControlSuccessor = successor
            mirrorControlCommitted = nil
            return successor
        }
    }

    /// The Mac allowed `request`: rotates to the granted generation. The coordinator mints the input
    /// scope first, so this never grants by itself.
    func approveMirrorControl(_ request: String, at revision: UInt64) -> String? {
        lock.withLock {
            // The pending generation must be the one minted for this ask and the one actually
            // committed to this socket: an approval for a question the viewer never received, or
            // for an offer rotated since, is refused.
            let current = generation.uuidString.lowercased()
            guard self.revision == revision, mirrorControlSent,
                  mirrorControl?.phase == .pending, mirrorControl?.request == request,
                  mirrorControlCommitted == current, mirrorControlSuccessor == current else { return nil }
            generation = UUID()
            mirrorControl = .init(phase: .granted, request: request)
            mirrorControlSent = false
            mirrorControlSuccessor = nil
            mirrorControlCommitted = nil
            return generation.uuidString.lowercased()
        }
    }

    /// The Mac said no, or no one answered: a fresh offer, no scope, the picture kept.
    func denyMirrorControl(_ request: String) -> String? {
        lock.withLock {
            guard mirrorControl?.phase == .pending, mirrorControl?.request == request else { return nil }
            generation = UUID()
            clearMirrorControlLocked()
            return generation.uuidString.lowercased()
        }
    }

    /// A stop at the current offer generation withdraws the pending or granted consent before its
    /// list. False for a stale generation: the caller fails closed rather than trust a stop.
    func withdrawMirrorControl(generation request: String) -> Bool {
        lock.withLock {
            guard mirrorControl != nil, request == self.generation.uuidString.lowercased() else { return false }
            self.generation = UUID()
            clearMirrorControlLocked()
            return true
        }
    }

    /// Ends a grant whose scope the Mac has already cleared (pause, loss, blur, Stop Control). The
    /// offer generation rotates too, so every cached list built on the old consent is invalid now.
    func retireIdleControlOffer() {
        lock.withLock {
            guard mirrorControlConsent, mirrorControl == nil, active == .mirror else { return }
            generation = UUID()
        }
    }

    func revokeMirrorControl() {
        lock.withLock {
            guard mirrorControl != nil else { return }
            generation = UUID()
            clearMirrorControlLocked()
        }
    }

    /// Consume the current offer for an ordinary same-display request. A false is a stop and ends
    /// any consent. A true is refused without touching the offer or the live decision: control
    /// comes only from the Mac's one-time approval of a marked ask, never from a selection.
    func regrantMirrorControl(_ request: ViewerModeRequest, at revision: UInt64) -> Bool {
        lock.withLock {
            guard request.mode == .mirror, let control = request.control, let mirror,
                  let selected = selection, selected.lockRevision == revision,
                  active == .mirror, self.revision == revision, offered.contains(.mirror),
                  request.generation == generation.uuidString.lowercased(),
                  request.display == mirror.display else { return false }
            guard !control else { return false }
            clearMirrorControlLocked()
            generation = UUID()
            note = nil
            return true
        }
    }

    func permitsPicker(_ action: WindowPickerMessage.Action, under candidate: Selection) -> Bool {
        lock.withLock {
            guard selection == candidate else { return false }
            // Generation 2 takes one choose and a separately parsed one-shot app icon request.
            // Never a generic request, a page, window previews or a chooser interaction at the Mac.
            if isSingleWindowV2 {
                return action == .choose && window?.phase == .pending
            }
            return !dedicated && (active == .windows || (active == .mirror && action != .choose))
        }
    }

    @discardableResult
    func mirrorFocusNote(_ message: String?, under candidate: Selection, replacing expected: String? = nil) -> Bool {
        lock.withLock {
            guard selection == candidate, active == .mirror, expected == nil || note == expected else { return false }
            let bounded = message.map { String($0.prefix(WindowPickerState.maxNote)) }
            guard note != bounded else { return false }
            note = bounded
            return true
        }
    }

    @discardableResult
    func activate(_ candidate: Selection) -> Bool {
        lock.withLock {
            guard !dedicated, selection == candidate else { return false }
            active = candidate.mode
            return true
        }
    }

    /// Replaces the note beside an app share that keeps its Windows selection after retry
    /// exhaustion. Unlike `reset` it never ends the selection, so the device can choose again.
    @discardableResult
    func retryNote(_ message: String) -> Bool {
        lock.withLock {
            guard !dedicated else { return false }
            let bounded = String(message.prefix(WindowPickerState.maxNote))
            guard note != bounded else { return false }
            note = bounded
            return true
        }
    }

    func reset(note: String? = nil, keepingSingleWindowPicker: Bool = false) {
        lock.withLock {
            closedWindow = nil
            generation = UUID()
            revision = nil
            offered = []
            selection = nil
            window = nil
            pendingSent = false
            chosenWindowID = nil
            terminal = nil
            terminalPendingSent = false
            terminalOpening = false
            terminalOpened = false
            terminalDeadline = nil
            terminalRequestedAt = nil
            terminalHandoffLost = false
            terminalApproval = nil
            sourceCurrent = nil
            active = nil
            self.note = note
            singleWindowRetry = false
            // A connection kept for another pick of the same one-window flow must leave the
            // one-flow mark behind, or no offer, list or second choice can ever pass it. Every
            // other reset keeps it: a socket used for a flow is never recycled.
            if keepingSingleWindowPicker, singleWindow != nil {
                dedicated = false
                singleWindowRetry = true
            }
            sentPicture = nil
            mirror = nil
            clearArtworkLocked()
            clearMirrorControlLocked()
        }
    }
}
