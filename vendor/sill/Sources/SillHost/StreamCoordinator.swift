import ApprovalCore
import Foundation
import AppKit
import Network
import os
import ScreenCaptureKit
import StreamProtocol

/// The snapshot and look from one publication. Not shared with any other publication.
private final class ScreenSignInRecorded: @unchecked Sendable {
    var snapshot: ScreenSignInFence.Snapshot?
    var look: DarkenPolicy.FenceLook?
}

/// Owns the pipeline for the life of the process and points it at whatever source the client
/// picks. Threading: this class is main-actor; frames flow capture queue → VT thread → network
/// queue without touching it. Network callbacks hop here with Task { @MainActor }.
@MainActor
package final class StreamCoordinator {
    /// The knobs (HostConfig.swift): the CLI's `standard` values and flag, or the app's Settings.
    /// A new value is taken only between pipelines, inside `select` (see `setTarget`), so one
    /// pipeline never mixes two. The knob properties below read it, so every existing read keeps
    /// its text.
    package private(set) var config: HostConfig
    /// The sudo request id last handed to a paired phone. The phone signs it.
    package private(set) var phoneApprovalID: Data?
    /// Settings from the app or a device that wait for the next `select` (a restart, or a switch in
    /// flight). This, else `config`, is the `target`: what the Mac's menu and the devices show.
    private var pendingConfig: HostConfig?
    /// Ceiling for the stream rate (HostConfig). Each device asks for its own panel's rate
    /// through the viewport: 120 on ProMotion, 60 elsewhere, 60 while Low Power Mode caps it.
    private var maxFPS: Int { config.maxFPS }
    /// The rate the current pipeline runs at, re-read from `wantedFPS` at every select. Capture
    /// interval, encoder session and virtual display refresh all follow it.
    private(set) var fps: Int = 60
    /// Each connected client's wanted rate (60 for one that has not said). The stream runs at the
    /// highest, so a ProMotion device is not held to a 60 Hz one beside it; a re-sent viewport
    /// from either is then a no-op instead of a restart. Cleared when the client leaves.
    private var clientFPS: [ObjectIdentifier: Int] = [:]
    private var wantedFPS: Int { min(maxFPS, max(24, clientFPS.values.max() ?? 60)) }
    /// What the next pipeline will run at: the software encoder is not asked for more than 60.
    private var effectiveFPS: Int { useSoftwareEncoder ? min(wantedFPS, 60) : wantedFPS }
    /// The rate the next pipeline for `source` runs at: the devices' (`wanted`, `effectiveFPS` unless
    /// said), and the Desktop's held to its stop's refresh rate (DesktopDisplays.rate): a 60 Hz monitor's
    /// Desktop streams at 60, at the 60 fps bitrate, to a 120 Hz iPad, since its capture gives no more. A
    /// test host's test pattern only under SILL_TEST_DISPLAYS, whose stops say their rate.
    private func streamRate(for source: StreamSource, wanted: Int? = nil) -> Int {
        let wanted = wanted ?? effectiveFPS
        guard source == .desktop, !synthetic || catalog.testDisplays != nil else { return wanted }
        return DesktopDisplays.rate(wanted, refreshHz: catalog.desktopStop?.refreshHz)
    }
    /// The rate the running pipeline asks of the encoder and the capture: `fps`, or less where a
    /// hardware encoder does not keep up at the stream's size (StreamRate, Saffsanity/sill#122). `fps`
    /// stays the devices' rate, which every restart rule compares against; set with `encoder`.
    private var pipelineFPS: Int = 60
    /// The bitrate knob is per 60 fps; a faster stream gets proportionally more so each frame
    /// keeps its share of bits. At the rate the pipeline runs (`pipelineFPS`): the remote ceiling the
    /// adaptive bitrate climbs back to is the running encoder's.
    private var streamBitrate: Int { bitrate * pipelineFPS / 60 }
    /// The quality the pipeline runs: the away pair while it runs the away quality (`awayRunning`),
    /// else the home pair (HostConfig.effective).
    private var scale: CGFloat { config.effective(away: awayRunning).captureScale }
    private var bitrate: Int { config.effective(away: awayRunning).bitrate }
    private var prioritizeSpeed: Bool { config.prioritizeSpeed }

    let server: StreamServer
    package let scopedWindowMode: Bool
    private let sessionLog = Logger(subsystem: "dev.appshare.mac", category: "session")
    private var scopedShare: ScopedWindowShare?
    private var viewerModes: [ObjectIdentifier: HostViewerModeSession] = [:]
    private var viewerModeOwner: ObjectIdentifier?
    private struct MirrorCapture {
        let recipient: ObjectIdentifier
        let generation: UUID
        let epoch: UUID
        let display: CGDirectDisplayID
        let filter: SCContentFilter
        let displayUUID: String
        let displays: [ViewerMirrorState.Display]
        let bounds: CGRect
        let includedApplications: [pid_t: Date]?

        @MainActor func admitsInput(to pid: pid_t?) -> Bool {
            guard pid != WindowCatalog.ownPID else { return false }
            guard let includedApplications else { return true }
            guard let pid, let launched = includedApplications[pid],
                  let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return false }
            return app.launchDate == launched
        }
    }
    private struct MirrorRetarget {
        let stream: SCStream
        let previous: MirrorCapture
    }
    private var mirrorCapture: MirrorCapture?
    private var mirrorRetargetFailed = false
    private var mirrorActivation: (epoch: UUID, publishFirstFrame: () -> Void)?
    private var mirrorWatch: Task<Void, Never>?
    private var mirrorSpaces: (snapshot: MirrorSpaces.Snapshot, offer: ViewerMirrorState.Spaces)?
    private var mirrorWorkspaces: ViewerMirrorState.Workspaces?
    private var mirrorWorkspaceTopology: [ViewerMirrorState.WorkspaceDisplay] = []
    private var mirrorWorkspaceRevision = UUID().uuidString.lowercased()
    private struct MirrorWorkspaceDestination {
        let display: String
        let space: String
        let topology: [ViewerMirrorState.WorkspaceDisplay]
    }
    private var mirrorSpaceSwitch: Task<Void, Never>?
    private var mirrorWindowFocus: (id: UUID, task: Task<Void, Never>)?
    private var mirrorFocusedKeyboard: ScopedFocusedKeyboard?
    private struct MirrorKeyboardWindow: Equatable {
        let epoch: UUID
        let scope: String
        let window: CGWindowID
        let pid: pid_t
        let launched: WindowOwnerLaunch
    }
    private var mirrorKeyboardWindow: MirrorKeyboardWindow?
    private var mirrorFieldFocusAttempt: UUID?
    private var mirrorFieldFocusSequence: Int64 = 0
    private var mirrorInputHeldForSpaces = false
    private var mirrorInputPaused: Bool { mirrorInputHeldForSpaces || (mirrorWorkspaces != nil && mirrorSpaces == nil) }
    /// Reconnect consent and viewport for one paired viewer. The departing share restores its window.
    private struct ScopedBackgroundHold {
        static let duration: TimeInterval = 300
        let fingerprint: Data
        let route: ClientRoute
        let windowID: CGWindowID
        let owner: NSRunningApplication
        let launched: WindowOwnerLaunch
        let generation: UUID
        let info: WindowInfo
        let pointer: Bool
        let terminal: Bool
        let clipboard: Bool
        let microphone: Bool
        let appAudio: Bool
        /// Nil when no route was in effect. The Bool records which approval supplied it.
        let defaultInputFromPicker: Bool?
        let viewport: Viewport?
        let expiresAt: TimeInterval
        var fit: ScopedFitHome?
    }
    /// Geometry from a departing grant, available only to its exact reconnect.
    private struct ScopedFitHome {
        let placement: WindowSizer.Placement
        let record: WindowRestore.Record
        let pendingUntil: ContinuousClock.Instant?

        func owns(_ live: CGRect) -> Bool {
            if WindowRestore.same(live, placement.originalFrame) { return false }
            return WindowRestore.same(live, record.set)
                || (WindowRestore.same(live.origin, record.set.origin) && WindowRestore.same(live.size, record.asked))
        }
    }
    /// A brief successor's teardown must not let an older fit retry start again.
    private var lastScopedGeneration: UUID?
    private var backgroundHold: ScopedBackgroundHold?
    private var backgroundHoldTask: Task<Void, Never>?
    private var explicitDisconnects = Set<ObjectIdentifier>()
    private weak var scopedLockedRecipient: NWConnection?
    private var scopedCleanup = false
    /// The owner of a suspended setup, even after Stop removes its share. Its capture must drain
    /// before another grant can reuse the coordinator's capture object.
    private var scopedStarting: UUID?
    /// The capture epoch that owns `scopedStarting`. Pause of that epoch retires it. A successor's epoch does not.
    private var scopedStartingEpoch: UUID?
    private var scopedWatch: Task<Void, Never>?
    private var scopedCaptureRecovery: UUID?
    private var scopedHardwareReturn: (generation: UUID, attempt: UUID, task: Task<Void, Never>)?
    private var scopedCaptureRetryPolicy: [UUID: ScopedCaptureRecovery] = [:]
    /// AppShare: the connections whose hello said they play a one-window share's app sound
    /// (`StreamServer.playsScopedAudio`), by identity, so a reused identifier never inherits one.
    private var scopedAudioHellos: [ObjectIdentifier: NWConnection] = [:]
    private var fileSendHellos: [ObjectIdentifier: (connection: NWConnection, bindsGrant: Bool)] = [:]
    private lazy var fileReceiver = HostFileReceiver(server: server, gate: lockGate)
    private var fileReceiveHellos: [ObjectIdentifier: NWConnection] = [:]
    /// Host-approved Virtual Desktop. Off until Settings names one paired device. Not part of
    /// HostConfig, so a device cannot turn it on. `scopedWindowMode` stays on.
    package var virtualDesktopApproval = VirtualDesktopMode.Approval() {
        didSet {
            guard oldValue != virtualDesktopApproval else { return }
            stopVirtualDesktop(reason: .approval)
            republishPickers()
        }
    }
    private let virtualDesktopHost = VirtualDesktopHost()
    private var virtualDesktopHellos: [ObjectIdentifier: NWConnection] = [:]
    private var virtualDesktopOwners: [ObjectIdentifier: UInt64] = [:]
    private var virtualDesktopNextOwner: UInt64 = 1
    private var virtualDesktopGrant: UUID?
    private var virtualDesktopEpoch: UUID?
    private var virtualDesktopPlacements: [(placement: WindowSizer.Placement, display: UInt32, placed: CGRect, landed: Bool)] = []
    private var virtualDesktopHold: Task<Void, Never>?
    private var virtualDesktopAttempt: VirtualDesktopMode.AttemptFence?
    private var virtualDesktopForeground: (@Sendable () -> Bool)?
    private var virtualDesktopCurtainHandoff = false
    private var virtualDesktopAttemptConnection: (id: ObjectIdentifier, connection: NWConnection, ticket: WindowPickerBroker.Ticket?, windowID: UInt32)?
    private var virtualDesktopStop: UInt64 = 0
    private var virtualDesktopCaptureToken: UUID?
    /// Every pipeline, virtual or scoped, replaces this before it installs a frame callback.
    private var streamCallbackEpoch = UUID()
    private var virtualDesktopElement: AXUIElement?
    private var virtualDesktopBoundCrop = CGRect.zero
    private let virtualDesktopFrames = VirtualDesktopFrameGate()
    private var virtualDesktopWindow = (id: UInt32(0), local: CGRect.zero)
    private var virtualDesktopPID: Int32 = 0
    private var virtualDesktopAttemptSerial: UInt64 = 1
    private var virtualDesktopTicketByRevision: [UInt64: WindowPickerBroker.Ticket] = [:]
    /// Revisions whose picked window is the one placed on the display. Only such a pick can be inherited.
    private var virtualDesktopPickReady: Set<UInt64> = []
    /// A pick whose outcome a later revision of the same owner and connection decides, by that revision.
    private var virtualDesktopPickOwed: [UInt64: WindowPickerBroker.Ticket] = [:]
    /// Tickets a successor took over. The start that brought one reports nothing for it.
    private var virtualDesktopPickHandedOff: Set<UUID> = []
    /// The launch of the process whose window is placed. A reused PID is a different launch.
    private var virtualDesktopLaunch: WindowOwnerLaunch?
    private var virtualDesktopViewports: [ObjectIdentifier: (connection: NWConnection, viewport: Viewport)] = [:]
    private var virtualDesktopPresented = (title: "", app: "", bundle: "")
    /// Window metadata a completed binding has published. Placement stages the next window in
    /// `virtualDesktopWindow` and `virtualDesktopPresented`. Catalog producers, including the picker
    /// expiry tick, read only this committed copy.
    private var virtualDesktopCommittedCatalog = (id: UInt32(0), local: CGRect.zero, title: "", app: "", bundle: "")
    private var virtualDesktopGeometryWatch: Task<Void, Never>?
    /// When the armed binding began to wait for a proven frame, or was last seen proven (system uptime).
    private var virtualDesktopProofSince: TimeInterval?
    /// The binding the last completed virtual start left for its pipeline. A retarget disarms it before its
    /// first change. The watcher, a contents notice and input act only on an armed binding.
    private var virtualDesktopCapture: VirtualDesktopMode.CaptureArm?
    private var virtualDesktopLastKeyframe: TimeInterval = 0
    package var onVirtualDesktopApprovalChange: ((VirtualDesktopMode.Approval) -> Void)?
    /// True while a verified surface is starting or published, so Mac Stop is visible.
    package var virtualDesktopActive: Bool { virtualDesktopGrant != nil || virtualDesktopAttempt != nil }
    package var virtualDesktopRecipientName: String? {
        guard let recipient = virtualDesktopHost.session?.recipient else { return nil }
        return routes.first(where: { $0.value.fingerprint.map(Base64URL.encode) == recipient })?.value.pairedName
    }
    private var viewerUpdateChecks: [ObjectIdentifier: TimeInterval] = [:]
    private var appleUpdateOffers: [ObjectIdentifier: PendingAppleUpdate] = [:]

    package struct AppleUpdateCandidate {
        let udid: String
        let version: String
        let build: Int
        let install: @MainActor (@escaping @MainActor () -> Bool, @escaping @MainActor (Bool) -> Void) -> Bool

        package init(udid: String, version: String, build: Int,
                     install: @escaping @MainActor (@escaping @MainActor () -> Bool, @escaping @MainActor (Bool) -> Void) -> Bool) {
            self.udid = udid
            self.version = version
            self.build = build
            self.install = install
        }
    }

    private struct PendingAppleUpdate {
        let id: String
        let ticket: String
        let target: AppleUpdateCandidate
        let pairedAt: Double
        let cableDevice: String
        let lock: LockGate.Snapshot
        let foreground: UUID
        let expires: TimeInterval
    }

    /// Installed by the Mac app. The CLI and synthetic hosts have no Apple installation service.
    package var stagedAppleUpdates: (@MainActor () -> [AppleUpdateCandidate])?

    private lazy var fileTransfer = HostFileTransfer(server: server)
    private var macTerminalHellos: [ObjectIdentifier: (connection: NWConnection, resume: Bool, persistence: Bool)] = [:]
    private var macTerminalPairings: [ObjectIdentifier: HostMacTerminal.ResumeOwner] = [:]
    private let bundledTerminalHost: Bool
    private lazy var macTerminal = HostMacTerminal(server: server,
        keeper: !synthetic && scopedWindowMode ? MacTerminalKeeperClient.standard : nil,
        requiresKeeper: bundledTerminalHost) { [weak self] count in
        self?.status.update { $0.activeTerminalCount = count }
    }
    private let macTerminalEpoch = OSAllocatedUnfairLock(initialState: UInt64(0))
    package private(set) var allowsMacTerminal = false
    private var scopedMicSetupHellos: [ObjectIdentifier: NWConnection] = [:]
    /// AppShare: connections whose hello said `scopedScroll` 1 (ScopedScroll): their scrolls are continuous.
    private var scopedSiblingFollowHellos: Set<ObjectIdentifier> = []
    private var scopedWindowSwitchHellos: [ObjectIdentifier: NWConnection] = [:]
    private var scopedFieldFocusHellos: Set<ObjectIdentifier> = []
    /// Mirror viewers that tag their releases and read the echo (`ScopedFieldTap.mirrorGeneration`).
    private var mirrorFieldTapHellos: [ObjectIdentifier: NWConnection] = [:]
    private var mirrorFieldFocusHellos: [ObjectIdentifier: NWConnection] = [:]
    private var mirrorWorkspaceHellos: [ObjectIdentifier: NWConnection] = [:]
    private var scopedScrollHellos: [ObjectIdentifier: NWConnection] = [:]
    /// AppShare: connections whose hello said `scopedDivider` 1 (ScopedDividerDriver): they may drag Claude's divider.
    private var scopedDividerHellos: [ObjectIdentifier: NWConnection] = [:]
    private var sessionThumbnailHellos: [ObjectIdentifier: NWConnection] = [:]
    private var sessionCheckHellos: [ObjectIdentifier: NWConnection] = [:]
    private var terminalInputFeedbackHellos: [ObjectIdentifier: NWConnection] = [:]
    private var terminalKeyExtrasHellos: [ObjectIdentifier: NWConnection] = [:]
    /// Devices whose hello said `inlineBackspace` 1, by the connection that said it: only their own inline grant
    /// advertises Backspace, and only their own Backspace requests are taken (scopedInlineBackspace).
    private var inlineBackspaceHellos: [ObjectIdentifier: NWConnection] = [:]
    private var inlineLiteralInputHellos: [ObjectIdentifier: NWConnection] = [:]
    private var inlineSubmitHellos: [ObjectIdentifier: NWConnection] = [:]
    private var scopedFieldTapHellos: [ObjectIdentifier: NWConnection] = [:]
    /// Connections whose hello said `scopedSlider` 1 (kind 219, `ScopedSlider`).
    private var scopedSliderHellos: [ObjectIdentifier: NWConnection] = [:]
    /// Connections whose hello said `unlockDialog` 2 (kind 221). The card is the Mac's existing unlock dialog.
    private var unlockDialogHellos: [ObjectIdentifier: NWConnection] = [:]
    private var unlockDialogSession: UnlockDialogSession?
    private var scopedFieldContinuationHellos: [ObjectIdentifier: NWConnection] = [:]
    /// AppShare: connections whose hello said `screenSignIn` 1 (ScreenSignIn), the sign-in offers and the one attempt.
    /// `includesDisplay`: the hello also said `screenSignInAccount` 1 and `screenSignInDisplay` 1 (the interactive view).
    private var screenSignInHellos: [ObjectIdentifier: (connection: NWConnection, includesAccount: Bool, includesDisplay: Bool,
                                                      includesFeedback: Bool, includesHandoff: Bool)] = [:]
    private var screenSignInOffers = ScreenSignInPolicy.Offers()
    private var screenSignInRelay: ScreenSignInRelay?
    /// The attempt the write callback and settlement share. The relay records a write here before it returns.
    private let screenSignInLedger = DarkenPolicy.SignInLedger()
    /// AppShare: the sign-in handoff's held Screen Sharing socket (ScreenSignInHandoffHolder), the AppShare connection
    /// it belongs to and its lease, and what was seen of this connection's chooser and share since the unlock.
    private var screenSignInHeld: (holder: ScreenSignInHandoffHolder, connection: NWConnection, lease: ScreenSignInPolicy.Handoff.Lease,
                                   pickerSeen: Bool, shareSeen: Bool, gateUnlockedSeen: Bool)?
    private var screenSignInHeldTick: Task<Void, Never>?
    /// A `release` of a pending handoff's token that came before its holder was adopted: the holder is released at once.
    private var screenSignInReleasedToken: String?
    /// The sign-in handoff holds (or is verifying for) a device's authenticated Screen Sharing session while that
    /// device chooses or uses one window: the Mac's menu offers Stop (`stopScopedShareAtMac`) for it.
    package var screenSignInHandoffHeld: Bool { screenSignInHeld != nil || screenSignInRelay?.handingOff == true }
    private var scopedSleepObserver: NSObjectProtocol?
    private var scopedMenuSubscribers: Set<ObjectIdentifier> = []
    /// AppShare: each paired connection's last viewport that asked for the shared window's fit
    /// (`Viewport.fitSharedWindow`), with the connection itself so a reused identifier never inherits one. Only
    /// the share's own recipient's ever sizes its window; another peer's geometry is never used.
    private var scopedViewports: [ObjectIdentifier: (connection: NWConnection, viewport: Viewport)] = [:]
    private var scopedFrameRates: [ObjectIdentifier: Int] = [:]

    package var adaptiveAppFrames = false {
        didSet {
            if adaptiveAppFrames != oldValue, let share = scopedShare {
                updateAdaptiveFrames(for: share)
                sendScopedCatalog()
            }
        }
    }
    private var stoppedITermRestore: (generation: UUID, task: Task<Void, Never>)?
    private let publication = ScopedPublication()
    /// AppShare device-side window choice (kind 202): pure state and its expiry tick. Pairing authorizes it
    /// (Alex, 2026-11-21): no approval at the Mac per pick. Advertised only while `windowPickerPolicy` is set
    /// (Sill.app), so the CLI fixture never offers it.
    private var pickerBroker = WindowPickerBroker()
    private let pickerPreviewInterests = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: UUID]())
    private var installedPickerScan: Task<[WindowPickerBroker.Source], Never>?
    private var pickerTick: Task<Void, Never>?
    /// AppShare's Mac Dock (kind 218): the catalogs given out, each session's read under way, the last request per
    /// key, a tap's fresh read of the Dock and its app, the Mirror open under way, and the apps' icons by verified
    /// installation (bounded).
    private var macDockOffers = MacDockOffers()
    private var macDockReads: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var macDockRequestedAt: [Data: TimeInterval] = [:]
    private var macDockOpenCheck: (id: UUID, task: Task<Void, Never>)?
    private var macDockMirrorOpen: (id: UUID, task: Task<Void, Never>)?
    private var macDockWindowLookup: (id: UUID, task: Task<Void, Never>)?
    private var macDockIcons: [String: Data] = [:]
    /// Signed per-pairing host record of each paired device's exact last confirmed shared app.
    private var lastSharedApps = LastSharedAppStore()
    package var onLastSharedAppsChanged: ((Data) -> Void)?
    package var windowPickerPolicy: WindowPickerPolicy? {
        didSet {
            if microphoneRouteFromPicker, windowPickerPolicy?.routeDefaultInput != true { endMicrophoneRoute() }
            if windowPickerPolicy != oldValue { republishPickers() }
        }
    }
    package var sharingOneWindow: Bool {
        scopedShare != nil || scopedStarting != nil || scopedCleanup || virtualDesktopGrant != nil || virtualDesktopAttempt != nil
            || viewerModeOwner.flatMap { viewerModes[$0]?.selected?.mode } == .mirror
    }
    /// The route a held handoff was made over, so a cut-off of that route voids it with no session left.
    private var pickerHandoffRoute: (key: Data, route: ClientRoute, controls: WindowPickerControls?)?
    /// Each key's pick grant under way (WindowPickerBroker.Ticket), cancelled by Stop, lock and revocation.
    private var pickTasks: [Data: (ticket: UUID, task: Task<Void, Never>, liveConnection: NWConnection?)] = [:]
    /// Rises with every Stop, lock, sleep, quit and manual grant: a grant begun before it publishes nothing.
    private var grantEpoch: UInt64 = 0
    /// Manual grants (the Mac's Share One Window…) between their start and their end.
    private var manualGrantsInFlight = 0
    /// A device's choice (a sheet, a ready list, a pick in flight or a handoff) or a manual grant is under
    /// way: the Mac's menu offers to cancel it even before anything streams.
    package var windowChoiceInProgress: Bool { pickerBroker.inProgress || manualGrantsInFlight > 0 || screenSignInHandoffHeld || viewerModeOwner != nil }
    package var mirrorRecipientName: String? {
        guard let mirror = mirrorCapture, publication.grant?.generation == mirror.generation else { return nil }
        return routes[mirror.recipient]?.pairedName
    }
    package var terminalModeRecipientName: String? {
        guard let id = viewerModeOwner, viewerModes[id]?.activeMode == .terminal else { return nil }
        return routes[id]?.pairedName
    }
    package private(set) var scopedWindowNote: String?
    /// Whether AppShare may capture now (CaptureAccessGate): every scoped capture guard asks it, so the Mac's
    /// idle status, the local picker, a grant, the live share and a device's pick agree.
    private var captureGate = CaptureAccessGate()
    private var captureProbeTask: Task<CaptureReadiness, Never>?
    /// TEST seam: the live query. Production asks ScreenCaptureKit, bounded (CaptureAccessProbe).
    package var captureProbe: @Sendable (TimeInterval) async -> CaptureProbeOutcome = { await CaptureAccessProbe.run(timeout: $0) }

    /// The menu bar reports the recipient of the currently published grant. A prepared or
    /// revoking share never appears as a viewer receiving frames.
    package var publishedWindowRecipientName: String? {
        guard let share = scopedShare, publication.grant == share.publication else { return nil }
        return routes[share.publication.recipient]?.pairedName
            ?? status.snapshot.devices.first(where: { $0.id == share.publication.recipient })?.name
            ?? "Paired device"
    }

    /// Holds (or releases) new sessions at every door, and says how many are connected now
    /// (StreamServer.holdNewSessions): the automatic update's last look before it installs.
    package func holdNewSessions(_ hold: Bool) -> Int { server.holdNewSessions(hold) }
    /// A sleeping display gives the stream black frames (issue #134): a device's session connecting,
    /// and what a person does to the Mac from it, are user activity on the Mac, declared as a key press
    /// would be (`deviceActive`). DisplayWake alone decides which messages count and when (`handle`
    /// forwards every one); DisplayActivity makes the call, off the main actor. Nothing is held: the
    /// display sleeps again by the Mac's own setting once no device uses it. A test host
    /// (`--synthetic`, as `injector.dryRun`) only counts `disp.wakeDry`.
    private var displayWake: DisplayWake
    private let displayActivity: DisplayActivity
    /// The parameter sets that last went out, forgotten as each stream starts (`select`): a stream's
    /// first, and any that differ, are a new frame size for the devices (`parameterSetsSent`).
    private var lastParameterSets: Data?
    let catalog = WindowCatalog()
    let capture = WindowCapture()
    /// `--synthetic`: the Desktop source streams a test pattern instead of the screen.
    let synthetic: Bool
    /// AppShare.app itself, not the CLI or a test host (DarkenPolicy.darkensForReal). Whole-desktop capture while
    /// darkening refuses to stream until this process is excluded.
    private let hostDarkensForReal: Bool
    let syntheticCapture = SyntheticCapture()
    /// A locked Mac's placeholder (LockPolicy): a black still, no ScreenCaptureKit.
    let stillCapture = StillCapture()
    let injector = InputInjector()
    let sizer = WindowSizer()
    /// The Mac's pointer (PointerWatch): who moves it, and where it is in the streamed source, for
    /// the devices that are not moving it (kind 26, sent by StreamServer). Its geometry follows the
    /// source (`pointerGeometry`); InputInjector and VirtualStage note Sill's own motion there.
    let pointer: PointerWatch
    /// The test pattern's size in points (a synthetic host's Desktop), and the space the TEST ONLY
    /// scripted pointer moves in.
    static let testPatternRect = CGRect(x: 0, y: 0, width: 1512, height: 949)
    /// TEST ONLY (SILL_TEST_SOFTWARE_ENCODER=1, a synthetic host): every stream runs on the software
    /// encoder, the launch probe never runs and the re-check never starts, so no test touches the
    /// Mac's one hardware encoder while Noah streams (PointerTestHooks).
    private let softwareOnly: Bool
    /// The TEST ONLY hooks' lines (PointerTestHooks, InputInjector.testInputLog, `keyframeIgnoreHook`,
    /// FirewallCheck.TestHook), printed as `start` begins; empty without them.
    private let testHookLines: [String]
    /// The macOS firewall (FirewallRule, a user's report of 2026-10-29): the paths a rule may name
    /// for this process, the TEST ONLY answers a test host takes instead of asking, and one check at
    /// a time (`checkFirewall`), with one more after it when asked meanwhile.
    private let firewallPaths: FirewallRule.Paths
    private let firewallHook: FirewallCheck.TestHook?
    private var firewallChecking = false
    private var firewallAgain = false
    /// A picked window streams from its own HiDPI display (see VirtualStage): the CLI's
    /// `--virtual-display`, or the app's setting. Every branch this adds is behind this flag;
    /// without it the coordinator behaves as before. It changes only inside `select` (`adopt`).
    private var virtualDisplay: Bool { config.virtualDisplay }
    /// This process runs NSApplication's event loop (the app always, the CLI under
    /// --virtual-display), so `NSWorkspace.frontmostApplication` is current (see `activePID`).
    /// The virtual display needs that loop too: without it the setting is forced off.
    private let appKitLoop: Bool
    let stage: VirtualStage
    /// The installed exact-list capture, including while the stage prepares a replacement.
    private var exactOrdinaryStage: (token: UUID, epoch: UUID, stream: SCStream)?
    /// The real-window fallback still owes the selected launch an exact AX match.
    private struct ExactStageFallback {
        let resolvedWindow: SCWindow
        var window: CGWindowID { resolvedWindow.windowID }
        let owner: VirtualStage.StageOwner
        let epoch: UUID
        let stream: SCStream
    }
    private var exactStageFallback: ExactStageFallback?
    private let stageActionFence = OSAllocatedUnfairLock(initialState: StageActionFence())
    /// Headless window seam (`HeadlessWindowPolicy`). Set only when this scoped share placed the
    /// approved window on the existing stage because no physical display was working. Darkening and
    /// Virtual Desktop do not own this flag, and the classic virtual-display path does not set it.
    private var headlessWatch = HeadlessWindowPolicy.Watch()
    private var headlessWantedSince: Double?
    private var headlessOwnedStage = false
    private var headlessAPIChecked = false
    private var headlessAPIReady = false
    /// Provenance for a display this host made. The window lane is bound here. The desktop lane
    /// stays empty until Virtual Desktop opts in. Neither lane stores a viewer grant.
    private var displayLedger = DisplayTopology.Ledger()
    private var headlessClaim: DisplayTopology.Claim?
    /// Generation bound when a headless display object exists, including before a window is placed.
    private var headlessDisplayGeneration: Int?
    /// The prepare currently allowed to publish that generation. An older attempt keeps its own record.
    private var headlessPrepareToken: UUID?
    /// Identity of a display the window server removed, captured before the window is restored.
    private struct HeadlessLost {
        var generation: Int
        var displayID: CGDirectDisplayID
        var grant: UUID?
    }
    private var headlessLost: HeadlessLost?
    /// The virtual-display setting, kept while scoped mode forces the classic path off.
    private var headlessWindowPermitted = false
    /// The restore that restarts this generation's capture, from before its first wait. A second restore
    /// does not start capture; it leaves the work to this one.
    private var headlessRestoreOwner: UUID?
    /// Counts every withdrawal taken or adopted, so capture recovery can tell that one crossed its last drain.
    private var headlessWithdrawalClaims = 0
    private var headlessRestoreGeneration: UUID?
    /// The way home of the stage's display, from the call that decided it until that display is gone.
    /// Not the restore above: a restore that is restarting capture holds no display, so the display its
    /// restart makes is claimed on its own. `running`: someone is inside its waits, or about to be.
    private var headlessWithdrawal: (claim: HeadlessWithdrawalClaim, running: Bool)?
    /// The reserved generation whose delivery a withdrawal suspended and no capture has taken live since.
    private var headlessResumeOwed: UUID?
    /// That generation's recipient came back to the foreground meanwhile. Its clipboard and microphone
    /// follow once the generation is live.
    private var headlessForegroundOwed: UUID?
    private var createLatch = HeadlessWindowPolicy.CreateLatch()
    private var createLatchLoaded = false
    /// What the menu bar app shows. Written here, at the moment things happen; never read back.
    package let status: HostStatus
    /// Lock this Mac when the last device leaves (PrivacyLock, PrivacyPolicy; docs/privacy-mode-plan.md, part 1): the
    /// server's count of registered sessions, each session's route as it registers, the switches (at once, from
    /// `setTarget`), the lock's reading and a quit go to it. Only Sill.app's own (`testHooks` false, not `synthetic`:
    /// PrivacyPolicy.locksForReal) locks; the CLI's, the bare SillMenuBar binary's and a test host's lock nothing and
    /// put no display to sleep: they say what they would do.
    private let privacy: PrivacyLock
    /// Darken this Mac's screen while a device uses it (PrivacyScreen, DarkenPolicy). Only AppShare.app
    /// itself draws the black; every other host says what it would do. Off until the Mac's user turns it on.
    private let darken: PrivacyScreen
    /// Set by the signal handler: a select in flight when Ctrl-C lands must not stage anything new.
    private var shuttingDown = false
    private var stageLosses = 0
    /// The private CGVirtualDisplay API is checked once per run, the first time the mode is on.
    private var apiChecked = false
    /// Why that check failed, if it did: the virtual display then stays off for the whole run.
    private var apiProblem: String?
    private var encoder: HEVCEncoder? { didSet { encoderBox.current = encoder } }
    /// The display's own pixel scale under the running pipeline (CaptureScale): ScreenCaptureKit's for
    /// its filter (`pointPixelScale`), Sill's virtual display's (2) for a staged window, nil for the
    /// test pattern. Set with `active` as a pipeline starts (`startPipeline`); the injector lands
    /// input on that display's last pixel row and column at most (InputLanding).
    private var streamDisplayScale: CGFloat?
    /// Hardware HEVC normally. When a hardware session stops returning frames, or the launch probe
    /// gets no answer, the stream runs on the software encoder at 1x (Standard: half the scale each
    /// way on a Retina display, the hardware's own on a 1x one) and up to 60 fps, slow but alive
    /// (`enterSoftwareFallback`), until a re-check finds the hardware keeping up with the stream
    /// again (`recheckLoop`, `hardwareIsBack`). The hardware has been stuck for hours (2026-09-22)
    /// and busy for seconds (2026-09-24, when this used to last until the host relaunched: 3 h at
    /// half resolution, a Retina display's Standard, after a 1.8 s stall).
    private var useSoftwareEncoder = false
    private var softwareRestarts = 0
    private var lastSoftwareHangAt: CFAbsoluteTime = 0
    /// The re-check while on the software encoder. It runs only while a device is connected, so an
    /// idle host opens no hardware session. Only the task itself clears it, when its loop has ended
    /// (`stopRecheck` only cancels), so there is never a second loop, and never two tests at once;
    /// `recheckToken` keeps an ended task from clearing a newer one.
    private var recheckTask: Task<Void, Never>?
    private var recheckToken = 0
    /// Seconds from one re-check to the next: 30 at first, doubled up to 300 by a check where the
    /// hardware did not keep up (no answer, or too slow) or by a hardware hang within 5 min of a
    /// return (the busy spell was still on), and back to 30 when a return had lasted 10 min.
    private var recheckInterval = StreamCoordinator.recheckFirstInterval
    /// When the next re-check may run, and when the last one ran (or the fallback began).
    private var recheckDue: CFAbsoluteTime = 0
    private var lastRecheck: CFAbsoluteTime = 0
    /// The re-check found `maxStuckProbes` probes still stuck and said so; cleared by a return.
    private var recheckHeldBack = false
    /// When the stream last went back to the hardware encoder (0: never), and the newest encoder
    /// at that moment: a hang reported by an encoder no newer than that is stale and must not put
    /// the host back on the software encoder.
    private var lastReturnAt: CFAbsoluteTime = 0
    private var returnSerial = 0
    /// 30 s, and 300 s at most. TEST ONLY: `SILL_TEST_RECHECK_SECONDS=N` makes them N and 10 N, so
    /// the backoff and the stuck-probe limit can be run through in a minute.
    private static let recheckFirstInterval = TimeInterval(ProcessInfo.processInfo.environment["SILL_TEST_RECHECK_SECONDS"] ?? "") ?? 30
    private static let recheckMaxInterval = recheckFirstInterval * 10
    /// A hang this soon after a return doubles the interval; a return that lasted this long resets it.
    private static let returnDidNotLast: TimeInterval = 300
    private static let returnLasted: TimeInterval = 600
    /// What the encoder engine does alone, in pixels a second, for the rate a return needs
    /// (`EncoderProbe.returnBar`): the best any re-check's test measured this run, and until then
    /// an assumed rate below what this Mac's engine does.
    private var enginePixelRate = EncoderProbe.assumedEnginePixelRate
    /// TEST ONLY. `SILL_TEST_PROBE_SIZE=WxH`: the re-check tests this size instead of the stream's,
    /// as for a Retina 5K or 6K Desktop on a smaller screen. Read once; nil without it.
    private static let testProbeSize: (width: Int, height: Int)? = {
        let parts = (ProcessInfo.processInfo.environment["SILL_TEST_PROBE_SIZE"] ?? "").split(separator: "x").compactMap { Int($0) }
        guard parts.count == 2, parts[0] >= 64, parts[1] >= 64 else { return nil }
        return (parts[0] & ~1, parts[1] & ~1)
    }()
    /// Probes whose frame never came back each hold a blocked thread (a stuck encoder never lets
    /// go); with this many out, the re-check stops probing until one comes back. A busy encoder
    /// hands them back within seconds, so only a stuck one reaches it (after 22–28 min of checks
    /// with no answer).
    private static let maxStuckProbes = 8
    /// The current encoder, readable off the main actor: the network queue asks it for a keyframe
    /// after dropping a delta. A lock instead of an actor hop keeps that request immediate.
    private let encoderBox = EncoderBox()
    private final class EncoderBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: HEVCEncoder?
        var current: HEVCEncoder? {
            get { lock.lock(); defer { lock.unlock() }; return value }
            set { lock.lock(); value = newValue; lock.unlock() }
        }
    }
    package private(set) var active: StreamSource = .none {
        didSet {
            if case .window(let id) = active { catalog.activeWindowID = id } else { catalog.activeWindowID = nil }
            if active == .none { status.update { $0.stream = nil } }
            server.setStreaming(active != .none)   // link keepalive ticks while a source is live
            // The Mac's cursor shape, never while it is locked (LockPolicy: another user's, or the lock screen's).
            cursorShapes.running = !scopedWindowMode && active != .none && lockAllowed.pointer
            pointer.setGeometry(scopedWindowMode ? nil : pointerGeometry(), fps: fps)   // also on a restart of the same source
            menuTargetChanged()                     // the menus' app follows the source (only for devices that asked)
            audioFollow()                           // and the sound (the same app keeps its stream)
            noteDarkenWholeHost(from: oldValue)
        }
    }

    /// Whole-host capture started or stopped. A lock, and the last device leaving, do not lift here:
    /// the lock screen stays above the black, and a departure keeps its short wait.
    private func noteDarkenWholeHost(from old: StreamSource, failedStart: Bool = false) {
        guard !scopedWindowMode else { return }
        if active != .none, old == .none {
            darken.sharing(true)
        } else if active == .none, (old != .none || failedStart), !routes.isEmpty, !lockReading.locked {
            darken.sharing(false)
        }
    }
    private var rectCache: (id: CGWindowID, rect: CGRect, at: CFAbsoluteTime)?
    private var pendingLaunch: String?
    private var switching = false
    private var switchingToWindow = false
    /// A restart of the active source is in flight (a settings change, a resize, a rate change,
    /// the encoder fallback, a lost display): the source being restarted. Nil during a switch to
    /// another source.
    private var restartOf: StreamSource?
    /// A device's pick of a different source that came in during that restart (`handlePick`);
    /// taken by select's defer. Never set during a switch to another source: the device's automatic
    /// Desktop request can land then (StreamClient's window list handling) and must not override
    /// the user's pick.
    private var pickArrivedWhileSwitching: StreamSource?
    /// The display the Desktop's capture was built on (`desktopCapture`). When the catalog's Desktop
    /// display moves off it (the display a device stepped to plugged in again, a new ID after a sleep),
    /// the Desktop restarts there, so input never lands on a display the devices are not shown.
    private var desktopStreamDisplay: UInt32?
    /// The running desktop filter excludes this process. Turning darkening on does not restart that stream.
    private var desktopExcludesOwn = false
    /// TEST ONLY (SILL_TEST_DISPLAYS, DesktopDisplaysHook): each test stop's pixel scale, for the test
    /// pattern's size. Empty on every other host.
    private var testDisplayScales: [UInt32: CGFloat] = [:]
    /// The client's last stream panel size and text scale. One stream, so with several clients
    /// the last one to report wins. Only ever one a host takes (ViewportBounds); a refused one
    /// leaves it as it was.
    private var viewport: Viewport?
    /// When each connection's last "Viewport from … refused" line was printed: one a second at most.
    private var viewportRefusedLineAt: [ObjectIdentifier: CFAbsoluteTime] = [:]
    /// Each connection's last viewport scale, nil for none: Aa going from a scale to Off puts the windows back.
    private var fitScales: [ObjectIdentifier: Double] = [:]
    /// The windows Sill sized for a device in regular mode, each with its way back (WindowRestore,
    /// issue #57): recorded at the first fit (`fitToViewport`), put back when the window stops
    /// streaming (`restoreFits`), handed to the virtual display's stage when it takes the window.
    private var fits = WindowRestore.Ledger<WindowSizer.Placement>()
    /// The window streaming in regular mode was in full screen when the catalog last listed it (its
    /// frame covered a display), or when it was picked: off the list, it may be leaving full screen
    /// (`windowsChanged`, WindowRestore.keepsStreaming).
    private var listedFullScreen: CGWindowID?
    /// The app of the window `select` last resolved, so the sound still finds it while a regular-mode
    /// window streams on off the catalog's list (`windowsChanged`'s looks, issue #57; `audioKey`).
    private var streamedPID: (window: CGWindowID, pid: pid_t)?
    /// Each connection's kind 17 changes of the last second (applied or refused), and when its
    /// "ignored" line was last printed: `settingsPerSecond` a second, one line a second at most.
    private var settingsArrivals: [ObjectIdentifier: [CFAbsoluteTime]] = [:]
    private var settingsIgnoredLineAt: [ObjectIdentifier: CFAbsoluteTime] = [:]
    static let settingsPerSecond = 4
    /// Trackpad gestures (kind 28, docs/trackpad-gestures-plan.md §7): the view Sill's last gesture
    /// opened, which the opposite gesture closes (GestureChords), and each connection's gestures of
    /// the last second: `gesturesPerSecond` a second, the rest dropped with one line a minute.
    private var gestureChords = GestureChords()
    private var gestureArrivals: [ObjectIdentifier: [CFAbsoluteTime]] = [:]
    static let gesturesPerSecond = 4
    private lazy var gestureDrops = RefusalSummary(queue: .main, categories: ["gestures"]) { counts in
        "Gestures ignored: \(counts["gestures"] ?? 0) in a minute, from devices sending more than \(StreamCoordinator.gesturesPerSecond) a second."
    }
    /// A device's keyframe requests (kind 44, issue #101: its picture was interrupted): when each
    /// connection's last one was taken, at most one a second, the rest dropped with one line a minute.
    /// A device asks once per interruption, again only when the keyframe has not come in 4 s or more,
    /// 2 s apart at least (KeyframeRecovery), and each costs a keyframe to every device.
    private var keyframeRequestAt: [ObjectIdentifier: CFAbsoluteTime] = [:]
    /// TEST ONLY. `SILL_TEST_KEYFRAME_IGNORE=<n>` on a --synthetic host: the first n keyframe requests
    /// it takes are ignored, with a line each, as a Mac from before kind 44 skips every one, so a
    /// device's ask again after its wait runs for real (`keyframeIgnoreHook`). Zero otherwise.
    private var keyframeRequestsToIgnore: Int
    /// TEST ONLY. `SILL_TEST_DISPLAY_ASLEEP=<file>` on a --synthetic host: its display reads asleep
    /// while the file exists, so a test client's press shows DisplayWake.pass at work
    /// (`pressLandsAsleep`). Nil otherwise: a test host's display never reads asleep.
    private let testDisplayAsleepFile: String?
    /// TEST ONLY. `SILL_TEST_DESKTOP_FAIL=<n>` on a --synthetic host: the first n starts of the
    /// Desktop's capture fail, as ScreenCaptureKit's "Start stream failed … The stream is nil" did on
    /// 2026-10-28 (CatalogLook), so the host's one more try (n = 1) and a device's second ask (n = 2:
    /// the try fails too) run for real (`desktopFailHook`). Zero otherwise.
    private var desktopStartsToFail: Int
    static let keyframeRequestSpacing: CFTimeInterval = 1
    private lazy var keyframeRequestDrops = RefusalSummary(queue: .main, categories: ["keyframes"]) { counts in
        "Keyframe requests ignored: \(counts["keyframes"] ?? 0) in a minute, from devices asking more than once a second."
    }
    /// Gestures waiting for a switch in flight to finish, in arrival order, with the connection that
    /// sent each, and the task posting them.
    private var pendingGestures: [(gesture: TrackpadGesture, device: String, id: ObjectIdentifier)] = []
    private var gestureDrain: Task<Void, Never>?
    /// A host that does not advertise (the synthetic test hosts, which tests reach by port) posts no
    /// gesture's chord: it logs the one it would post, "(not posted: a test host)", and counts
    /// `in.gestureDry`, so a test can send gestures without touching this Mac.
    private let gesturesDry: Bool
    /// TEST ONLY: a test host's SILL_TEST_HOTKEYS table (GestureChords.testTable), used instead of
    /// this Mac's Keyboard Shortcuts; nil on every other host.
    private let testHotKeys: [Int: HotKey]?
    /// This macOS had no getters for its Keyboard Shortcuts at a gesture: said once.
    private var saidHotKeysMissing = false
    /// A viewport that came in mid-switch, when `active` still names the old source: applied once
    /// the switch is done, so a rotation during a restart is not lost.
    private var viewportArrivedWhileSwitching = false
    /// The last client left mid-switch, when `select(.none)` would have been refused (or `active`
    /// still named the old source): applied once the switch settles, if the room is still empty.
    /// Matters most with `--virtual-display`, where a switch can take seconds and would otherwise
    /// leave the window on the virtual display, streaming to nobody.
    private var deselectWhenSettled = false
    /// The Mac's cursor shape, streamed to the clients that draw the pointer themselves.
    let cursorShapes = CursorShapeWatcher()
    private let macName: String
    /// In every window list (`WindowList.launchID`): a device moving its session from AWDL to the
    /// network checks that the new connection reaches this same running host, since the Bonjour
    /// name it found it by can belong to another Mac too. Per launch, so nothing is stored.
    private let launchID: String
    /// In every window list (`WindowList.hostVersion`, with `protocol`): Sill.app's version; nil
    /// from the CLI, which has no bundle. For later devices, which can then say which Mac to update.
    private let hostVersion: String?
    /// Remote access (RemoteAccess): Sill.app always, SillHost only with --remote or --pairing
    /// (with --pairing alone, an identity for the TLS home door and no remote door). Nil: no
    /// identity, no TXT tag, no kind 18, no remote door, no `away` in kind 16: exactly the host
    /// as before.
    package let remote: RemoteAccess?
    /// Each admitted connection's route (home and its origin, or the remote door's), from the server.
    private var routes: [ObjectIdentifier: ClientRoute] = [:]
    /// Connections the Mac no longer serves (StreamServer.closeSessions: a pairing removed, Remote
    /// Access or internet access off, Require pairing on), from the moment the server marks them until
    /// they leave: nothing they send lands but the up of a key or a button they hold down on the Mac
    /// (RevokedInput), whether it comes now, waits in the input held for an activation or waits for a
    /// switch (a gesture). Security scan finding 10.
    private var revoked: Set<ObjectIdentifier> = []
    /// This Mac's screen locked, or another user, the login window or nobody on its console (LockPolicy,
    /// docs/locked-mac-plan.md, Noah's finding of 2026-10-31): SessionLock's gate has the reading, set the
    /// moment a witness changes it on SessionLock's own queue, and every decision here reads it then
    /// (`lockReading`); `lockActedOn` is the reading `lockChanged` last acted on, `restore` the window
    /// that streamed when the lock began, picked again after the unlock.
    private let lockGate = SessionLock.shared.gate
    private var lockActedOn: LockPolicy.Reading?
    /// The off-console view `lockChanged` last acted on (docs/off-console-plan.md).
    private var lockActedView = false
    private var restore = LockPolicy.Restore()
    /// The Desktop streams the placeholder (a black still, no capture: StillCapture), not the display:
    /// what a locked Mac streams.
    private var placeholderStreams = false
    /// The last window list built was a locked one (`listMessage`): an unlock `lockChanged` missed (its
    /// changes coalesced) still sends the devices the unlocked one.
    private var lockedListSent = false
    /// The connections whose catalog brought the icons and the installed apps (`sendCatalog` while
    /// unlocked): one that connected while this Mac was locked gets all of them at the unlock.
    private var appsAndIconsSent: Set<ObjectIdentifier> = []
    /// The requests the lock refused: one line a minute at most for each kind, the first at once.
    private lazy var lockRefusals: [LockPolicy.Refusal: RefusalSummary] = Dictionary(uniqueKeysWithValues:
        LockPolicy.Refusal.allCases.map { kind in
            (kind, RefusalSummary(queue: .main, categories: [kind.rawValue]) { counts in
                LockPolicy.refusedLine(kind, count: counts[kind.rawValue] ?? 0)
            })
        })
    /// Away from home (docs/remote-bundle-plan.md §5; AwayPolicy): every connected device is away,
    /// so the away quality is the target. Kept while no device is connected; the next to register
    /// decides (`routesChanged`). What the Mac's card, menu and every device are told.
    private var awayWanted = false
    /// The away quality runs: the value the last `select` (or `adopt`) took. The pipeline reads it.
    private(set) var awayRunning = false
    /// A device that joined and flipped `awayWanted` (`routesChanged`): its first viewport, which
    /// carries its rate and which a device sends as soon as it is connected, takes the flip in the
    /// same restart as the rate; without one within a second (a test client), the flip goes alone.
    /// Nothing else applies the flip meanwhile but a `select` that runs anyway, which takes it.
    private var flipWait: ObjectIdentifier?
    private var flipWaitToken = 0
    /// Each connection whose catalog went out (`sendCatalog`): the ones settings states reach.
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    /// Each connection's link while it does not keep up (LinkJudge, docs/remote-bundle-plan.md §6.5):
    /// its kind 16's `link`, and the card's. A state leaves out a report whose bitrate (the running
    /// one when it was judged) is no longer the target's, so the answer to the pick that lowers it
    /// already carries none (the restart's reset follows). The bitrate alone: a change of the capture
    /// scale alone may restart nothing (the software encoder runs at points).
    private var linkReports: [ObjectIdentifier: LinkReport] = [:]
    /// The quality the devices' links are judged at: the running stream's (`select`'s commit), nil
    /// while nothing streams. A restart that keeps it keeps their judgement (LinkJudge.judgedAfresh).
    private var judgedQuality: LinkJudge.Quality?
    /// Live adaptive bitrate for a remote (5G/Tailscale) scoped stream: drops cleanly on
    /// congestion without restarting capture, then steps back up once the link stays fine.
    private var adaptiveRemoteBitrate: Int?
    private var adaptiveRecoveryTask: Task<Void, Never>?
    /// When each connection last asked for a pairing code (kind 21): once per 30 s.
    private var lastPairingWanted: [ObjectIdentifier: CFAbsoluteTime] = [:]
    /// The streamed app's menus, for the devices that asked for them (kinds 24, 25 and 27,
    /// MenuMirror). Reads and presses nothing for a device that never asked.
    let menus: MenuMirror
    /// The clipboard both ways (kind 32, HostClipboard; docs/clipboard-plan.md), for the devices that
    /// subscribed, while Share clipboard with devices (`HostConfig.shareClipboard`) is on. Looks at
    /// nothing while nobody subscribes.
    let clipboard: HostClipboard
    /// The devices' microphones (kind 48, MicrophoneReceiver on its own queue `sill.mic`; docs/microphone-plan.md):
    /// nil on the CLI, which cannot feed Sill Microphone and never says `microphone`, and in Sill.app until Sill
    /// Microphone (the plan's next part); a TEST ONLY output's on a test host (SILL_TEST_MIC_SINK).
    private let microphone: MicrophoneReceiver?
    /// What the window list says of the microphone: the receiver's word (1, or 0 while the switch is off or Sill
    /// Microphone is not set up), nil without a receiver. LockPolicy.list leaves it out while locked.
    private var micAdvertised: Int?
    /// Each connection's kind 16 microphone as the receiver last said it (absent: none).
    private var micStates: [ObjectIdentifier: MicrophoneState] = [:]
    /// The share's optional, temporary default-input route (MicrophoneRoute; mic/README.md): only with AppShare
    /// Microphone in scoped mode, only on the person's opt-in for one share, restored at every exit and at launch.
    private var microphoneRoute: MicrophoneRoute?
    private var microphoneRouteSystem: CoreAudioMicrophoneRouteSystem?
    /// Ends a route kept through an authorized window handoff that never arrived.
    private var microphoneRouteLapse: Task<Void, Never>?
    private var microphoneRouteFromPicker = false
    /// The one reason a route may outlive its share: the recipient's own window switch. `key` is the device whose
    /// handoff is held; `claim` its claimed pick once its next session takes it. Anything else with no share
    /// (Stop, lock, sleep, quit, a removal, a failed or voided handoff) ends the route at once.
    private var microphoneRouteHold: (key: Data, claim: WindowPickerBroker.Ticket?)?
    /// The Mac's sound (kind 43, AudioPipeline): the sound of what streams, to the devices that play
    /// it, while Send Audio is on. It follows the source from `active`'s didSet, as the pointer and
    /// the menus do, so the picture always starts first, and nothing of it waits on the picture or the
    /// other way round.
    let audio = AudioPipeline()
    /// Connected devices that play the sound (the server's count, from their hellos).
    private var audioListeners = 0
    /// TEST ONLY. `SILL_TEST_MENU_PID=<pid>` on a --synthetic host: the test pattern's menus are that
    /// process's (the gates' fixture, Scripts/menufixture.swift), read and pressed through the same
    /// code, never activated (the Desktop's rule). Nil otherwise; `testMenuLine` is what `start`
    /// prints about it, only when the variable is set.
    private let testMenuPID: pid_t?
    private let testMenuLine: String?
    /// The Desktop's frontmost app is looked at again 0.3 s after a device's click or key, at most
    /// once per 0.5 s (a click on another app's window activates it 50–200 ms later).
    private var menuFrontCheckAt: CFAbsoluteTime = 0
    private var menuFrontCheckPending = false
    /// Under the AppKit loop, while a device subscribes: app activations on the Mac.
    private var frontmostObserver: NSObjectProtocol?

    /// `config` is validated, and its virtual display forced off without the AppKit loop, which
    /// the display needs (VirtualDisplay.swift, "Event loop"). `appKitLoop`: see the property.
    /// `homePairing`: the home door speaks TLS with `remote`'s identity and trust list
    /// (docs/home-pairing-plan.md §4.9; Sill.app, SillHost --pairing), or remains closed when the
    /// identity could not be loaded. With home pairing disabled the door is plain (the
    /// CLI's default). `testHooks`: false for Sill.app's own executable, which honours no TEST ONLY
    /// hook that bears on who gets in or what pairing needs (§4.3): with it false, or on a host
    /// that advertises, those hooks are ignored with one line each. `hostVersion`: Sill.app's
    /// version for the window lists, when it has one that parses.
    package init(config: HostConfig, synthetic: Bool = false, appKitLoop: Bool, remote: RemoteAccess? = nil,
                 homePairing: Bool = false, testHooks: Bool = true, hostVersion: String? = nil,
                 scopedWindowMode: Bool = false, advertisedName: String? = nil) throws {
        self.scopedWindowMode = scopedWindowMode
        bundledTerminalHost = !testHooks
        macName = advertisedName ?? Host.current().localizedName ?? "Mac"
        var config = config.validated()
        let askedForDisplay = config.virtualDisplay
        if !appKitLoop || scopedWindowMode { config.virtualDisplay = false }
        if scopedWindowMode { config.offConsoleView = false }
        self.config = config
        self.headlessWindowPermitted = scopedWindowMode && appKitLoop && askedForDisplay
        self.synthetic = synthetic
        self.hostDarkensForReal = DarkenPolicy.darkensForReal(synthetic: synthetic, bundled: !testHooks)
        self.appKitLoop = appKitLoop
        self.hostVersion = hostVersion
        let env = ProcessInfo.processInfo.environment
        let path = PointerTestHooks.pointerPath(synthetic: synthetic, environment: env)
        let software = PointerTestHooks.softwareEncoder(synthetic: synthetic, environment: env)
        let inputLog = InputInjector.testInputLog(synthetic: synthetic, environment: env)
        let noScreen = PointerTestHooks.noScreen(synthetic: synthetic, environment: env)
        WindowCatalog.screenless = noScreen.on
        let keyframeIgnore = Self.keyframeIgnoreHook(synthetic: synthetic, environment: env)
        let desktopFail = Self.desktopFailHook(synthetic: synthetic, environment: env)
        let displaysHook = DesktopDisplaysHook.read(testHost: DoorPolicy.isTestHost(advertises: !synthetic, bundled: !testHooks),
                                                    environment: env)
        // TEST ONLY: a test host's Sill Microphone (MicrophoneTestHook), with its switch on.
        let micHook = MicrophoneTestHook.read(testHost: DoorPolicy.isTestHost(advertises: !synthetic, bundled: !testHooks),
                                              environment: env)
        if micHook.hook != nil { config.deviceMicrophone = true; self.config = config }
        pointer = PointerWatch(synthetic: synthetic, path: path.path)
        softwareOnly = software.on
        let userActive = DisplayWake.userActive(environment: env, testHost: synthetic)
        displayActivity = DisplayActivity(remote: userActive.remote)
        keyframeRequestsToIgnore = keyframeIgnore.count
        let displayAsleep = DisplayWake.testDisplayAsleep(environment: env, testHost: synthetic)
        testDisplayAsleepFile = displayAsleep.path
        // The firewall's TEST ONLY answers, for a test host alone (StreamServer's own rule).
        let firewallTest = FirewallCheck.TestHook.read(testHost: DoorPolicy.isTestHost(advertises: !synthetic, bundled: !testHooks),
                                                       environment: env)
        firewallHook = firewallTest.hook
        firewallPaths = FirewallRule.paths(executable: FirewallCheck.executablePath())
        desktopStartsToFail = desktopFail.count
        testHookLines = [path.line, software.line, inputLog.line, userActive.line, keyframeIgnore.line, desktopFail.line,
                         noScreen.line, firewallTest.line, displayAsleep.line, displaysHook.line, micHook.line].compactMap { $0 }
        status = HostStatus()
        privacy = PrivacyLock(on: config.lockAfterSession, sleeps: config.lockSleepsDisplay, onlyAway: config.lockOnlyAfterAway,
                              real: PrivacyPolicy.locksForReal(synthetic: synthetic, bundled: !testHooks),
                              testHost: DoorPolicy.isTestHost(advertises: !synthetic, bundled: !testHooks),
                              status: status, gate: SessionLock.shared.gate)
        darken = PrivacyScreen(config: config,
                               real: PrivacyPolicy.locksForReal(synthetic: synthetic, bundled: !testHooks),
                               testHost: DoorPolicy.isTestHost(advertises: !synthetic, bundled: !testHooks),
                               status: status, gate: SessionLock.shared.gate)
        var home = StreamServer.HomeDoorMode.plain
        if homePairing, let remote {
            if let identity = remote.identity {
                home = .tls(StreamServer.HomeTLS(identity: identity, trust: remote.trust))
            } else {
                home = .closed("AppShare couldn’t use its key \(remote.keyPlace) (\(remote.identityProblem ?? "no identity"))")
            }
        }
        // The test pattern is for test clients, not devices.
        server = try StreamServer(advertise: !synthetic, home: home, testHooks: testHooks, serviceName: macName)
        server.scopedPublication = scopedWindowMode ? publication : nil
        catalog.localWindowsOnly = scopedWindowMode
        server.macName = macName                           // the update goodbye names this Mac (DeviceGate)
        TestHooks.reportIgnored(testHost: server.isTestHost)
        // A host that does not advertise, `--synthetic` in the CLI and in the app alike (as
        // `injector.dryRun` below), not `server.isTestHost`, which also leaves out Sill.app's own
        // executable: that narrowing is for the door and pairing hooks (TestHooks), and a gesture's
        // chord must never be posted from the test pattern.
        gesturesDry = synthetic                            // a test host never posts a gesture (§7.4)
        displayWake = DisplayWake(testHost: synthetic)     // nor declares user activity (issue #134)
        testHotKeys = synthetic ? Self.testHotKeyTable() : nil
        menus = MenuMirror(server: server)
        let launch = UUID().uuidString
        launchID = launch
        // A synthetic host shares a pasteboard of its own, never this Mac's clipboard.
        clipboard = HostClipboard(server: server, enabled: config.shareClipboard && !scopedWindowMode, launchID: launch, synthetic: synthetic)
        if let hook = micHook.hook {
            let micQueue = DispatchQueue(label: "sill.mic", qos: .userInteractive)
            microphone = MicrophoneReceiver(queue: micQueue, output: MicrophoneTestOutput(hook: hook, queue: micQueue),
                                            gate: lockGate, testLog: hook.log)
        } else if appKitLoop && !synthetic {
            let micQueue = DispatchQueue(label: "sill.mic", qos: .userInteractive)
            // A scoped share binds demand to its granted app; the whole-host mode keeps any reader.
            microphone = MicrophoneReceiver(queue: micQueue, output: HALMicrophoneOutput(queue: micQueue,
                                            binding: scopedWindowMode ? .none : .anyReader), gate: lockGate)
            if scopedWindowMode {
                let system = CoreAudioMicrophoneRouteSystem()
                let route = MicrophoneRoute(system: system, journal: FileMicrophoneRouteJournal.standard())
                microphoneRouteSystem = system
                microphoneRoute = route
                // A route left by a crash, a kill or a power loss during a share is restored now.
                switch route.recover() {
                case .restored(let uid): print("Microphone: restored the Mac’s default input (\(uid)) after AppShare stopped during a share.")
                case .noTarget: print("Microphone: AppShare Microphone is still the Mac’s default input; choose an input in Sound settings.")
                default: break
                }
                system.watchDefaultInput { [weak route] in route?.observe() }
            }
        } else {
            microphone = nil
        }
        let hook = Self.testMenuHook(synthetic: synthetic)
        testMenuPID = hook.pid
        testMenuLine = hook.line
        self.remote = remote
        // Direct Wireless is the listener's: built with it at start, replaced when it changes (adopt).
        server.setPeerToPeer(config.directWireless)
        stage = VirtualStage(sizer: sizer, catalog: catalog)
        // Sill's own motion is Sill's: the server counts each device's input, the injector notes
        // each post just before it (and a synthetic host posts nothing: the test pattern is not the
        // screen, docs/pointer-visibility-plan.md Q10), the stage its warp home.
        server.pointerWatch = pointer
        injector.watch = pointer
        injector.onForeignPointer = { [weak self] in self?.scopedShare?.actions?.dropWheel() }
        injector.dryRun = synthetic
        injector.testLog = synthetic && inputLog.on
        // A held key repeats (KeyRepeat) only while its device is heard from: a network can hold the
        // key's up back for seconds before the device is given up.
        injector.heardFrom = { [server] id in server.lastHeard(from: id) }
        stage.onWarp = { [pointer, darken] in
            pointer.sillMoved()
            // The warp can show the pointer again. Hide it on the next turn, once, while the screen is dark.
            Task { @MainActor in darken.warped() }
        }
        // A locked Mac (LockPolicy, docs/locked-mac-plan.md): SessionLock's gate is what the server drops
        // by on its own queue, and what each part that reads or posts on this Mac's behalf asks first,
        // whatever the main actor is doing. Its witnesses start now, before any door opens: until their
        // first reading the gate reads off console.
        let gate = lockGate
        server.lockGate = gate
        // Show this account while another user is on the screen (docs/off-console-plan.md): the gate has the
        // switch before its first reading, so that reading's line and the first frames already follow it.
        gate.setOffConsoleView(config.offConsoleView)
        // An icon or the apps that raced the lock (the gate withheld them on the network queue after this
        // side had sent them): the device they were for gets every icon and the apps at the unlock.
        server.onCatalogWithheld = { [weak self] id in
            Task { @MainActor in
                guard let self else { return }
                if let id { self.appsAndIconsSent.remove(id) } else { self.appsAndIconsSent.removeAll() }
            }
        }
        server.onPhoneApproval = { [weak self] frame in
            Task { @MainActor in
                guard let self, let parsed = ApprovalCodec.parseFrame(frame) else { return }
                self.phoneApprovalID = parsed.requestID
            }
        }
        catalog.isLocked = { !gate.allowed.windows }    // the off-console view lists windows and takes thumbnails
        // TEST ONLY: a test host's stops in place of this Mac's displays (SILL_TEST_DISPLAYS).
        if let stops = displaysHook.stops {
            catalog.testDisplays = stops.map(\.display)
            testDisplayScales = Dictionary(stops.map { ($0.display.id, $0.scale) }, uniquingKeysWith: { a, _ in a })
        }
        if scopedWindowMode {
            let publication = self.publication
            clipboard.scopedGeneration = { gate.locked ? nil : publication.grant.flatMap { $0.clipboard ? $0.generation : nil } }
            clipboard.isLocked = { gate.locked || publication.grant?.clipboard != true }
        } else {
            clipboard.isLocked = { gate.locked }
        }
        menus.isLocked = { gate.locked }
        injector.lockReading = { gate.reading }
        stage.mayWarp = { gate.reading != .offConsole }       // the cursor is the console's then, never moved from here
        stage.mayMakeDisplay = { !gate.locked }
        let scopedPublication = scopedWindowMode ? publication : nil
        SessionLock.shared.onChange = { [weak self] change in
            if change?.to.locked == true {
                scopedPublication?.revokeCurrent()
                scopedPublication?.setOffers([:])
            }
            Task { @MainActor in await self?.lockChanged(change) }
        }
        // AppShare's screen sign-in ends at any raw lock witness, before SessionLock's settle (ScreenSignInFence).
        // One registration is captured for the whole publication. It holds this ledger's lock, takes the fence lock
        // inside it (the same order as an accepted send), and hands that publication's look to the deferred callback.
        let ledger = screenSignInLedger
        ScreenSignInFence.shared.install(ScreenSignInFence.Registration { [weak self, ledger] write in
            let recorded = ScreenSignInRecorded()
            ledger.whileLocked {
                recorded.snapshot = write()
                if let snapshot = recorded.snapshot {
                    recorded.look = ledger.recordHeld(rawLocked: snapshot.rawLocked,
                                                     unlock: Self.rawWitness(snapshot.unlock),
                                                     fenceEpoch: snapshot.epoch)
                }
            }
            if let snapshot = recorded.snapshot, let look = recorded.look {
                Task { @MainActor in self?.screenSignInFenceChanged(observed: snapshot, boundTo: look) }
            }
        })
        SessionLock.shared.start(testHost: server.isTestHost)
        // The identity's TXT record (its tag, and `p` on a TLS home door) must be in the first
        // registration: set before `server.start()`.
        remote?.attach(server: server, status: status, macName: macName, requirePairing: config.requirePairing)
        stage.onLost = { [weak self] exactOrdinaryCapture in
            guard let self else { return }
            let recoveryEpoch = self.switching ? nil : self.streamCallbackEpoch
            Task { @MainActor in await self.stageLost(exactOrdinaryCapture: exactOrdinaryCapture, recoveryEpoch: recoveryEpoch) }
        }
        stage.onLosing = { [weak self] lostDisplay, gen in
            MainActor.assumeIsolated {
                guard let self, self.headlessDisplayGeneration == gen else { return }
                let grant = self.scopedShare?.publication.generation
                self.headlessLost = HeadlessLost(generation: gen, displayID: lostDisplay.displayID, grant: grant)
                if let grant { self.publication.revoke(grant) }
            }
        }
        status.update { $0.synthetic = synthetic; $0.virtualDisplayOn = config.virtualDisplay }
        // Every change of the snapshot re-publishes the devices' settings state (deduplicated, so
        // the once-a-second stats send nothing). One before `server.start()` reaches nobody, and
        // every device gets a fresh state in `sendCatalog`, so early calls are harmless.
        status.onChange = { [weak self] in self?.publishSettings() }
        injector.repeatLanding = { [weak self] in self?.keyRepeatLanding() ?? .nowhere }
        menus.prepare = { [weak self] in await self?.focusForMenus() ?? true }
        menus.exactTargetElement = { [weak self] target, focused in
            guard let self, let fallback = self.exactStageFallback, fallback.epoch == target.exactEpoch,
                  fallback.window == target.window, fallback.owner.pid == target.pid else { return nil }
            return self.exactFallbackActionElement(fallback, focused: focused)
        }
        menus.stageActionCheck = { [stageActionFence] in
            let arrival = stageActionFence.withLock { $0 }
            return { stageActionFence.withLock { $0.admits(arrival) } }
        }
        menus.currentTarget = { [weak self] in self?.menuTarget() }
        menus.onSubscribersChanged = { [weak self] any in self?.watchFrontmostApp(any) }
        catalog.onPolled = { [weak self] in self?.catalogPolled() }
        // The sound's messages go straight from its queue to the network queue; its status to the Mac's.
        let server = self.server
        audio.onFormat = { data, epoch in server.broadcastAudio(format: data, epoch: epoch) }
        audio.onPackets = { data, epoch in server.broadcastAudio(packets: data, epoch: epoch) }
        audio.onScopedFormat = { data, epoch, stamp in server.sendScopedAudio(format: data, epoch: epoch, stamp: stamp) }
        audio.onScopedPackets = { data, epoch, stamp in server.sendScopedAudio(packets: data, epoch: epoch, stamp: stamp) }
        audio.onStatus = { [weak self] _ in self?.showAudio() }
        // A sound that failed or ended by itself, due to be tried again (issue #365): what it should be of
        // now, from the source, the display and the lock as they are (`audioKey`), never the key it had. Not
        // during a switch, whose end asks anyway (`active`'s didSet, set on every path of `select`), and
        // whose stage may have just taken the display that sound was built on away.
        audio.onRetry = { [weak self] in
            guard let self, !self.switching else { return }
            self.audioFollow()
        }
        server.onAudioListenersChanged = { [weak self] count in
            Task { @MainActor in
                guard let self else { return }
                self.audioListeners = count
                self.audioFollow()
                self.showAudio()
            }
        }

        server.onClientConnected = { [weak self] connection, route, link, pairedAt in
            Task { @MainActor in
                guard let self else { return }
                let id = ObjectIdentifier(connection)
                self.routes[id] = route
                if let fingerprint = route.fingerprint, let pairedAt {
                    self.macTerminalPairings[id] = .init(fingerprint: fingerprint, pairedAt: pairedAt)
                }
                // Lock this Mac when the last device leaves, Only after a device away from home: this visit had one
                // (after the count that took it, which the server reported first).
                self.privacy.joined(away: route.isAway)
                // A paired device shows its paired name until its own stats arrive, and a remote one
                // its route; a home device its link (Wired, Wi-Fi, Direct) as soon as it is known.
                self.status.update {
                    $0.devices.append(HostStatusSnapshot.Device(id: id, endpoint: "\(connection.endpoint)", name: route.pairedName,
                                                                route: link, remoteRoute: route.label))
                }
                // Admitted while the Mac was deciding a change that cuts it off (Remove, Require pairing,
                // Remote Access or internet access: the decision saved it, a keychain write or its prompt,
                // while this registration waited behind it, out of `cutOff`'s sight): cut off now, before
                // any message of it, which all come after this (security scan finding 10, the review of
                // PR #254). The server says goodbye to it as to the others. Nothing of it wakes the display
                // or counts as the paired device's last connection.
                if let remote = self.remote, !remote.stillServes(route) { self.markRevoked(id) }
                let cut = self.revoked.contains(id)
                // A paired key's session, at either door: the pane's "last connected", and over the
                // cable the iPhone or iPad the key runs on (learned once).
                if !cut, let fp = route.fingerprint, route.pairedName != nil {
                    let words = route.label ?? Self.homeRouteWords(route, link: link)
                    self.remote?.sessionStarted(fingerprint: fp, route: words, cableDevice: route.cableDevice)
                }
                // A device got in from the network while the firewall's verdict said none could:
                // that verdict is stale (FirewallRule.asksAgain). One through a relay on this Mac came
                // from this Mac itself, as one over loopback does, which says nothing of the firewall.
                let arrivedOnLoopback = route.origin == .loopback || route.origin == .relay || route.origin == .tailscale
                if FirewallRule.asksAgain(after: self.status.snapshot.firewall, fromLoopback: arrivedOnLoopback) {
                    self.checkFirewall()
                }
                // Home or away before its catalog: its settings state says which quality it sets.
                self.routesChanged(joined: id, endpoint: "\(connection.endpoint)")
                // Darken before the wake, so a sleeping panel lights up black (rule 5).
                self.darkenSessions()
                // A sleeping display gives black frames: the session's start wakes it, as a key would
                // (not at a locked Mac, which streams none of it: DisplayWake's gate in `deviceActive`).
                if !cut && !self.scopedWindowMode { self.deviceActive(.connect, connection) }
                // The microphone knows the session before its catalog says `microphone`, so before any kind 48 of it.
                self.microphone?.joined(connection, key: route.fingerprint, paired: !cut && !self.scopedWindowMode && self.sessionPaired(id),
                                        name: route.pairedName ?? "\(connection.endpoint)", away: route.isAway)
                // Catalog first: the client's UI needs it even if the keyframe is slow to come. A locked
                // Mac's has no windows, icons or apps from the first (the gate's reading now, LockPolicy).
                self.catalog.thumbnailsWanted = !self.scopedWindowMode
                self.sendCatalog(to: connection)
                if let encoder = self.encoder { self.capture.recoverKeyframe(using: encoder) }
            }
        }
        // A device the Mac no longer serves: from now on nothing of it lands but what lets go of what it
        // holds (RevokedInput), in the same order as its messages, which the server hands on after this.
        server.onClientRevoked = { [weak self] connection in
            Task { @MainActor in self?.clientRevoked(connection) }
        }
        // The same devices, marked as the Mac decides (RemoteAccess, on the main actor): before any of
        // their messages already waiting here, which the server's mark above would only follow.
        remote?.onCutOff = { [weak self] matching in self?.cutOff(matching) }
        remote?.canChangeFileFolder = { [weak self] in self?.fileReceiver.canChangeFolder == true }
        remote?.onFilesChanged = { [weak self] key, invalidate in self?.refreshFilesConsent(for: key, invalidateLegacyGrant: invalidate) }
        server.onUploadForegroundEnded = { [weak self] connection, stamp in
            DispatchQueue.main.async { self?.fileReceiver.interrupt(ObjectIdentifier(connection), foreground: stamp) }
        }
        server.onUpload = { [weak self] frame, conn, grant, lock, foreground, done in
            DispatchQueue.main.async {
                let id = ObjectIdentifier(conn)
                guard let self, let authority = self.server.uploadGrant(for: id, at: lock), authority.id == grant,
                      let folder = self.uploadFolder(conn) else { done(); return }
                if case .offer(let offer) = frame, !authority.admits(offer) { done(); return }
                self.fileReceiver.receive(frame, connection: conn, grant: grant, folder: folder, lock: lock, foreground: foreground,
                    authorized: { [weak self] in
                        self?.server.uploadGrant(for: id, at: lock) == authority && self?.uploadFolder(conn) == folder
                    }, done: done)
            }
        }
        remote?.onPairingInvalidated = { [weak self] key in self?.pairingInvalidated(key) }
        // Each device's link (LinkJudge): the report its kind 16 carries, the card's row, one line.
        server.onClientLinkChanged = { [weak self] connection, verdict in
            let id = ObjectIdentifier(connection)
            Task { @MainActor in self?.linkChanged(id, verdict) }
        }
        server.onAwayVideoTargets = { [weak self] connection, scope, target in
            Task { @MainActor in
                guard let self, let share = self.scopedShare, share.connection === connection,
                      share.publication.generation == scope else { return }
                share.awayVideoTarget = target
                self.updateAdaptiveFrames(for: share)
                // A long-path trial's pulse lasts under half a second: a bitrate alone goes to the
                // encoder now, not at the watch's next 350 ms look.
                self.applyAwayBitrateOnly(share)
            }
        }
        server.onAwayProbeCadence = { [weak self] connection, scope, probing in
            Task { @MainActor in
                guard let self, let share = self.scopedShare, share.connection === connection,
                      share.publication.generation == scope else { return }
                share.awayVideoProbing = probing
                self.updateAdaptiveFrames(for: share)
            }
        }
        server.onKeyframeNeeded = { [weak self] in
            guard let self, let encoder = self.encoderBox.current else { return }
            self.capture.recoverKeyframe(using: encoder)
        }
        server.onClientDisconnected = { [weak self] connection in
            Task { @MainActor in
                guard let self else { return }
                self.clientFPS[ObjectIdentifier(connection)] = nil
                self.fitScales[ObjectIdentifier(connection)] = nil
                self.settingsArrivals[ObjectIdentifier(connection)] = nil
                self.settingsIgnoredLineAt[ObjectIdentifier(connection)] = nil
                let id = ObjectIdentifier(connection)
                self.gestureArrivals[id] = nil
                let usedViewerModes = self.viewerModes[id] != nil
                self.resetViewerMode(id)
                self.viewerModes[id] = nil
                self.keyframeRequestAt[id] = nil
                self.viewportRefusedLineAt[id] = nil
                if self.scopedLockedRecipient === connection { self.scopedLockedRecipient = nil }
                self.scopedMenuSubscribers.remove(id)
                self.forgetPicker(id)
                self.scopedAudioHellos[id] = nil
                self.server.revokeUploadGrant(for: id)
                self.fileSendHellos[id] = nil
                self.fileReceiveHellos[id] = nil
                if self.virtualDesktopOwned(by: id) {
                    self.stopVirtualDesktop(reason: .stopped, owner: self.virtualDesktopOwners[id])
                }
                self.virtualDesktopHellos[id] = nil
                self.virtualDesktopOwners[id] = nil
                self.virtualDesktopViewports[id] = nil
                self.viewerUpdateChecks[id] = nil
                self.appleUpdateOffers[id] = nil
                self.fileTransfer.peerDisconnected(id)
                self.fileReceiver.interrupt(id)
                self.macTerminalHellos[id] = nil
                self.macTerminalPairings[id] = nil
                self.macTerminal.disconnect(id)
                self.scopedMicSetupHellos[id] = nil
                self.scopedSiblingFollowHellos.remove(id)
                self.scopedWindowSwitchHellos[id] = nil
                self.scopedFieldFocusHellos.remove(id)
                self.mirrorFieldFocusHellos[id] = nil
                self.mirrorFieldTapHellos[id] = nil
                self.mirrorWorkspaceHellos[id] = nil
                self.scopedScrollHellos[id] = nil
                self.scopedDividerHellos[id] = nil
                self.terminalInputFeedbackHellos[id] = nil
                self.sessionCheckHellos[id] = nil
                self.sessionThumbnailHellos[id] = nil
                self.terminalKeyExtrasHellos[id] = nil
                let supportsExplicitDisconnect = self.inlineSubmitHellos[id] === connection
                self.inlineBackspaceHellos[id] = nil
                self.inlineLiteralInputHellos[id] = nil
                self.inlineSubmitHellos[id] = nil
                self.scopedFieldTapHellos[id] = nil
                self.scopedSliderHellos[id] = nil
                self.scopedFieldContinuationHellos[id] = nil
                self.unlockDialogHellos[id] = nil
                if self.scopedShare?.publication.recipient == id { self.unlockDialogSession = nil }
                self.screenSignInGone(id)
                let coordinatorDisconnect = self.explicitDisconnects.remove(id) != nil
                let transportDisconnect = self.server.takeExplicitDisconnect(id)
                let manualDisconnect = coordinatorDisconnect || transportDisconnect
                let savedViewport = self.scopedViewports[id]?.viewport
                if let share = self.scopedShare, share.connection === connection, share.publication.recipient == id {
                    let route = self.routes[id]
                    let paired = self.sessionPaired(id)
                    let remoteDropHold = route?.isRemote == true && supportsExplicitDisconnect
                    if !usedViewerModes, !manualDisconnect,
                       (share.backgroundPaused
                            ? self.backgroundHold?.generation == share.publication.generation
                            : remoteDropHold),
                       share.wasPublished,
                       let route,
                       let fp = route.fingerprint,
                       paired,
                       !self.revoked.contains(id),
                       self.lockReading == .unlocked,
                       !self.shuttingDown,
                       !share.process.isTerminated,
                       share.liveBounds() != nil {
                        let remaining = share.backgroundPaused
                            ? self.backgroundHold?.expiresAt
                            : (ProcessInfo.processInfo.systemUptime + 60)
                        self.sessionLog.notice("disconnect.hold win=\(share.window.windowID) paused=\(share.backgroundPaused) remoteDrop=\(remoteDropHold) hasViewport=\(savedViewport != nil)")
                        self.startBackgroundHold(for: share, fingerprint: fp, route: route,
                                                 viewport: savedViewport ?? self.backgroundHold?.viewport,
                                                 preserveExpiry: remaining)
                        self.stopScopedShare(reason: "disconnect.hold", windowSwitch: false, keepFitForReconnect: true)
                    } else {
                        self.sessionLog.notice("disconnect.stop win=\(share.window.windowID) manual=\(manualDisconnect) hasRoute=\(route != nil) paired=\(paired)")
                        self.cancelBackgroundHold()
                        self.stopScopedShare(reason: "disconnect", windowSwitch: false)
                    }
                }
                let departureLock = self.lockGate.snapshot
                var handoff: ButtonHandoff?
                if departureLock.reading == .unlocked, !manualDisconnect, !self.revoked.contains(id), self.sessionPaired(id),
                   let key = self.routes[id]?.fingerprint,
                   let successor = self.buttonHandoffSuccessor(excluding: id, key: key) {
                    handoff = (successor, key, departureLock)
                }
                self.routes[id] = nil
                self.scopedViewports[id] = nil
                self.scopedFrameRates[id] = nil
                self.lastPairingWanted[id] = nil
                self.connections[id] = nil
                if usedViewerModes { self.republishPickers() }
                self.appsAndIconsSent.remove(id)
                self.lastPublished[id] = nil
                self.linkReports[id] = nil
                if self.flipWait == id { self.flipWait = nil }
                self.menus.clientLeft(connection)
                self.clipboard.clientLeft(connection)
                self.microphone?.left(connection)
                self.micStates[id] = nil
                self.displayWake.forget(id)
                // Retire this connection's held input. A route move can carry its buttons
                // to the same paired device's live connection.
                self.releaseDepartedInput((connection, handoff))
                self.revoked.remove(id)
                self.status.update { $0.devices.removeAll { $0.id == id } }
                // The last device at home left devices away behind: the away quality, at once.
                let flipped = self.routesChanged(joined: nil, endpoint: nil)
                // The last session that darkens leaving starts its wait. A disconnect does not lift at once.
                self.darkenSessions()
                // A 120 Hz device left a 60 Hz one behind: come down to its rate. The restart takes
                // the flip too (select's commit), so a device that leaves costs one.
                if self.active != .none, self.catalog.clientCount > 1, self.streamRate(for: self.active) != self.fps {
                    await self.select(self.active)
                } else if flipped {
                    await self.applyPending()
                }
            }
        }
        server.onClientCountChanged = { [weak self] count in
            Task { @MainActor in
                guard let self else { return }
                let wasEmpty = self.catalog.clientCount == 0
                // Lock this Mac when the last device leaves: every registered session counts, and only those (a
                // pairing connection, one the device gate refuses and one an update's hold sends away never are).
                self.privacy.sessions(count)
                // SessionLock looks once a second while someone watches, and at once as the first comes.
                SessionLock.shared.devices(count)
                self.catalog.clientCount = count          // the catalog idles itself at 0
                // Nobody is watching: stop capturing and encoding. The next client picks afresh.
                if count == 0 { self.viewport = nil; self.clientFPS = [:]; self.fitScales = [:] }   // the next device starts from scratch
                if count == 0 { self.gestureChords.forget() }                 // and did not open a view it could close
                // On the software encoder, the hardware is checked only while someone watches.
                if count == 0 { self.stopRecheck() } else { self.devicesPresent(firstArrived: wasEmpty) }
                // With nobody left, no window comes back at the unlock (LockPolicy.Restore).
                if count == 0 { self.restore.devicesLeft() }
                if count > 0 {
                    self.deselectWhenSettled = false
                } else if self.switching {
                    self.deselectWhenSettled = true     // `select` would refuse it now; its tail applies it
                } else if self.active != .none {
                    await self.select(.none)
                }
            }
        }
        cursorShapes.onChange = { [weak self] blob in
            self?.server.broadcast(StreamMessage(kind: .cursorShape, timestamp: Date().timeIntervalSince1970,
                                                 isKeyframe: false, payload: blob))
        }
        catalog.onInstalledAppsReady = { [weak self] apps in
            guard let self else { return }
            self.server.broadcast(StreamMessage(kind: .appList, timestamp: Date().timeIntervalSince1970,
                                                isKeyframe: false, payload: Wire.encode(apps)))
        }
        // The devices' microphones (MicrophoneReceiver): kind 48 straight from the network queue to `sill.mic`, the
        // receiver's word on kind 16 and the list back here when it changes, never per packet.
        if let microphone {
            server.onMicrophoneMessage = { [microphone] message, connection, arrived, admitted in
                microphone.received(message, from: connection, arrived: arrived, admitted: admitted)
            }
            microphone.onStates = { [weak self] states in Task { @MainActor in self?.micStatesChanged(states) } }
            microphone.onAdvertised = { [weak self] value in Task { @MainActor in self?.micAdvertisedChanged(value) } }
            microphone.start(switchOn: config.deviceMicrophone)
        }
        // Judge each message against the lock at arrival and at dispatch. A scoped session survives a
        // screen lock, so queued messages from before it must never act against a new grant.
        server.onMessage = { [weak self, stageActionFence] message, connection, arrived in
            let stageArrival: StageActionFence?
            switch message.kind {
            case .input, .windowCommand, .fetchMenu, .pressMenuItem:
                stageArrival = stageActionFence.withLock { $0 }
            default:
                stageArrival = nil
            }
            Task { @MainActor in
                if message.kind == .screenSignIn { self?.handleScreenSignIn(message, from: connection, arrived: arrived); return }
                guard let self, !self.scopedWindowMode || self.lockGate.snapshot == arrived else { return }
                await self.handle(message, from: connection, arrived: arrived.reading, stageArrival: stageArrival)
            }
        }
        server.onScopedPicker = { [weak self] message, connection, arrived, selection, foreground in
            Task { @MainActor in
                guard let self, self.scopedWindowMode, self.lockGate.snapshot == arrived,
                      self.viewerModes[ObjectIdentifier(connection)]?.selected == selection,
                      self.viewerModes[ObjectIdentifier(connection)] == nil || foreground?() == true else { return }
                self.handleScoped(message, from: connection, arrived: arrived.reading, pickerForeground: foreground)
            }
        }
        server.onMacDock = { [weak self] message, connection, arrived, selection, foreground in
            Task { @MainActor in
                guard let self, self.scopedWindowMode, self.lockGate.snapshot == arrived,
                      self.viewerModes[ObjectIdentifier(connection)]?.selected == selection, foreground() else { return }
                self.handleMacDock(message, from: connection, lock: arrived, selection: selection, foreground: foreground)
            }
        }
        server.onScopedGrantMessage = { [weak self] message, connection, arrived, generation in
            Task { @MainActor in
                guard let self, self.lockGate.snapshot == arrived, self.publication.grant?.generation == generation else { return }
                self.handleScoped(message, from: connection, arrived: arrived.reading)
            }
        }
        server.onMirrorMessage = { [weak self] message, connection, arrived, generation, foreground in
            Task { @MainActor in
                guard let foreground else { return }
                self?.handleMirrorMessage(message, from: connection, generation: generation, lock: arrived, foreground: foreground)
            }
        }
        server.onViewerMode = { [weak self] request, modes, connection, lock, foreground, done in
            Task { @MainActor in
                defer { done() }
                self?.requestViewerMode(request, session: modes, connection: connection, lock: lock, foreground: foreground)
            }
        }
        server.onViewerMirrorBackground = { [weak self] connection, selection in
            Task { @MainActor in
                let id = ObjectIdentifier(connection)
                guard let self, self.viewerModes[id]?.selected == selection else { return }
                self.resetViewerMode(id)
                self.forgetPicker(id)
            }
        }
        // Verified-surface input keeps the grant, recipient, capture and window the network queue admitted
        // it under. A retarget that runs before this task does not hand the event the new window.
        server.onVerifiedInput = { [weak self] message, connection, arrived, admission in
            Task { @MainActor in
                guard let self, !self.scopedWindowMode || self.lockGate.snapshot == arrived else { return }
                await self.handle(message, from: connection, arrived: arrived.reading, admitted: admission)
            }
        }
        catalog.onWindowsChanged = { [weak self] infos in
            Task { @MainActor in await self?.windowsChanged(infos) }
        }
        catalog.onDesktopDisplaysChanged = { [weak self] in
            guard let self else { return }
            self.broadcastList()
            Task { @MainActor in await self.followDesktopStop() }
        }
        catalog.onThumbnail = { [weak self] id, jpeg in
            self?.server.broadcast(StreamMessage(kind: .thumbnail, timestamp: Date().timeIntervalSince1970, isKeyframe: false,
                                                 payload: ImageBlob.encodeThumbnail(windowID: id, jpeg: jpeg)))
        }
        catalog.onNewIcon = { [weak self] id, png in
            self?.server.broadcast(StreamMessage(kind: .appIcon, timestamp: Date().timeIntervalSince1970, isKeyframe: false,
                                                 payload: ImageBlob.encodeIcon(bundleID: id, png: png)))
        }
        capture.onAccessRefused = { [weak self] in Task { @MainActor in self?.captureRefused() } }
        capture.onStopped = { [weak self] error, stopped, exactStage in
            print("Capture stopped: \(error.localizedDescription)")
            // A user switch takes this session's displays away before its notifications arrive (0.12 s on
            // 2026-11-01), and a device asks for the Desktop again the moment nothing streams: the lock is
            // read again first, so that pick meets the new reading (LockPolicy; the placeholder off console).
            SessionLock.shared.lookNow(cause: "the capture stopped")
            Task { @MainActor in
                guard let self else { return }
                if exactStage {
                    guard let installed = self.exactOrdinaryStage, installed.stream === stopped,
                          installed.epoch == self.streamCallbackEpoch else { return }
                } else if let fallback = self.exactStageFallback {
                    guard fallback.stream === stopped, fallback.epoch == self.streamCallbackEpoch else { return }
                }
                await self.select(.none)
            }
        }
        // Status for the menu bar app. The server's callbacks hop here from its network queue; the
        // stats tick runs on the main queue, which under the CLI's dispatchMain is drained by a
        // worker thread, so it hops too instead of assuming main-actor isolation (that traps).
        server.onListenerState = { [weak self] state in
            let network: HostStatusSnapshot.Network
            switch state {
            case .ready: network = .registering          // refined in `listenerChanged`
            case .waiting(let e): network = .waiting("\(e)")
            case .failed(let e): network = .failed("\(e)")
            default: return
            }
            Task { @MainActor in self?.listenerChanged(network) }
        }
        server.onServiceRegistered = { [weak self] name in
            Task { @MainActor in self?.serviceRegistered(name) }
        }
        // Display only: the menu card's word for how the device reaches this Mac.
        server.onClientRouteChanged = { [weak self] connection, route in
            let id = ObjectIdentifier(connection)
            Task { @MainActor in
                self?.status.update {
                    guard let i = $0.devices.firstIndex(where: { $0.id == id }) else { return }
                    $0.devices[i].route = route
                }
            }
        }
        // A device's hello names it before its first stats (a second later): the card shows
        // "iPad (iPad14,1)" from the first moment instead of an address. Its stats replace it, as
        // they always did; a remote device keeps its paired name meanwhile.
        let terminalEpoch = macTerminalEpoch
        let terminalLock = lockGate
        server.onMacTerminalFrame = { [weak self] frame, connection, arrived, isForeground, done in
            let epoch = terminalEpoch.withLock { $0 }
            let live: @Sendable () -> Bool = {
                terminalEpoch.withLock { $0 == epoch } && terminalLock.snapshot == arrived && isForeground()
            }
            Task { @MainActor [weak self] in
                defer { done() }
                guard let self else { return }
                let id = ObjectIdentifier(connection)
                guard let pairing = self.currentMacTerminalPairing(for: id) else { return }
                let owner = self.macTerminalResumeOwner(for: id, connection)
                if frame.command == .detach, owner == nil { return }
                if frame.command.requiresPersistence, self.macTerminalHellos[id]?.persistence != true { return }
                await self.macTerminal.receive(frame, from: connection, resumableOwner: owner,
                                               hostIdentity: self.remote?.identity?.fingerprint, live: live) { [weak self] in
                    guard let self else { return false }
                    return self.currentMacTerminalPairing(for: id) == pairing && self.offersMacTerminal(to: id, connection)
                }
            }
        }
        server.onClientHello = { [weak self] connection, hello, modes in
            let id = ObjectIdentifier(connection)
            Task { @MainActor in
                guard let self, self.scopedWindowMode, self.connections[id] === connection, !self.revoked.contains(id) else { return }
                if let modes {
                    self.viewerModes[id] = modes
                    self.publishPicker(id)
                } else {
                    self.claimPickerHandoff(connection)
                    self.claimBackgroundHold(connection)
                }
            }
            if hello.scopedMicSetup == ScopedMicrophoneSetup.generation {
                Task { @MainActor in
                    guard let self, self.scopedWindowMode, self.connections[id] === connection else { return }
                    self.scopedMicSetupHellos[id] = connection
                    if self.scopedShare?.connection === connection { self.sendScopedCatalog() }
                }
            }
            if ScopedPublication.playsAudio(scopedAudio: hello.scopedAudio, codecs: hello.audio) {
                Task { @MainActor in
                    guard let self, self.scopedWindowMode, self.connections[id] === connection else { return }
                    self.scopedAudioHellos[id] = connection
                    if self.scopedShare?.connection === connection { self.sendScopedCatalog() }
                }
            }
            if hello.macTerminal == MacTerminal.generation {
                Task { @MainActor in
                    guard let self, self.scopedWindowMode, self.connections[id] === connection,
                          self.routes[id]?.encrypted == true, self.sessionPaired(id) else { return }
                    let resume = hello.macTerminalResume == MacTerminal.resumeGeneration
                    self.macTerminalHellos[id] = (connection, resume,
                        resume && hello.macTerminalPersistence == MacTerminal.persistenceGeneration)
                    if self.allowsMacTerminal { self.publishPicker(id) }
                }
            }
            if hello.fileSend == UploadWire.generation {
                Task { @MainActor in
                    guard let self, self.connections[id] === connection, !self.revoked.contains(id) else { return }
                    self.fileSendHellos[id] = (connection, hello.uploadGrantBinding == UploadWire.grantBindingGeneration)
                    self.sendFilesList(connection)
                }
            }
            if hello.fileReceive == FileTransfer.generation {
                Task { @MainActor in
                    guard let self, self.connections[id] === connection, !self.revoked.contains(id),
                          self.sessionPaired(id), self.routes[id]?.encrypted == true else { return }
                    self.fileReceiveHellos[id] = connection
                    if self.scopedWindowMode { self.publishPicker(id) }
                }
            }
            if hello.virtualDesktop == VirtualDesktopMode.helloGeneration {
                Task { @MainActor in
                    guard let self, self.scopedWindowMode, self.connections[id] === connection, !self.revoked.contains(id),
                          self.sessionPaired(id), self.routes[id]?.encrypted == true else { return }
                    self.virtualDesktopHellos[id] = connection
                    self.publishPicker(id)
                }
            }
            if hello.scopedDivider == ScopedDivider.generation {
                Task { @MainActor in
                    guard let self, self.scopedWindowMode, self.connections[id] === connection else { return }
                    self.scopedDividerHellos[id] = connection
                }
            }
            if hello.inlineBackspace == InlineFieldEdit.backspaceGeneration {
                Task { @MainActor in
                    guard let self, self.scopedWindowMode, self.connections[id] === connection else { return }
                    self.inlineBackspaceHellos[id] = connection
                    if self.scopedShare?.connection === connection { self.sendScopedCatalog() }
                }
            }
            if hello.inlineLiteralInput == InlineFieldGrant.literalInputGeneration {
                Task { @MainActor in
                    guard let self, self.scopedWindowMode, self.connections[id] === connection else { return }
                    self.inlineLiteralInputHellos[id] = connection
                    if self.scopedShare?.connection === connection { self.sendScopedCatalog() }
                }
            }
            if hello.inlineSubmit == InlineFieldEdit.submitGeneration {
                Task { @MainActor in
                    guard let self, self.scopedWindowMode, self.connections[id] === connection else { return }
                    self.inlineSubmitHellos[id] = connection
                    if self.scopedShare?.connection === connection { self.sendScopedCatalog() }
                }
            }
            if hello.scopedFieldTap == ScopedFieldTap.generation {
                Task { @MainActor in
                    guard let self, self.scopedWindowMode, self.connections[id] === connection else { return }
                    self.scopedFieldTapHellos[id] = connection
                    if self.scopedShare?.connection === connection { self.sendScopedCatalog() }
                }
            }
            if hello.scopedSlider == ScopedSlider.generation {
                Task { @MainActor in
                    guard let self, self.scopedWindowMode, self.connections[id] === connection else { return }
                    self.scopedSliderHellos[id] = connection
                    if self.scopedShare?.connection === connection { self.sendScopedCatalog() }
                }
            }
            if hello.unlockDialog == UnlockDialog.generation {
                Task { @MainActor in
                    guard let self, self.scopedWindowMode, self.connections[id] === connection else { return }
                    self.unlockDialogHellos[id] = connection
                }
            }
            if hello.scopedFieldContinuation == ScopedFieldEditReply.continuationGeneration {
                Task { @MainActor in
                    guard let self, self.scopedWindowMode, self.connections[id] === connection else { return }
                    self.scopedFieldContinuationHellos[id] = connection
                }
            }
            if hello.sessionThumbnails == 1, modes == nil {
                Task { @MainActor [weak self] in
                    guard let self, self.connections[id] === connection, self.sessionPaired(id) else { return }
                    self.sessionThumbnailHellos[id] = connection
                }
            }
            if hello.sessionCheck == SessionCheck.version {
                Task { @MainActor [weak self] in
                    guard let self, self.connections[id] === connection else { return }
                    self.sessionCheckHellos[id] = connection
                    self.sendScopedCatalog()
                }
            }
            if hello.terminalInputFeedback == 1 || hello.terminalKeyExtras == TerminalShortcut.generation {
                Task { @MainActor in
                    guard let self, self.scopedWindowMode, self.connections[id] === connection else { return }
                    if hello.terminalInputFeedback == 1 { self.terminalInputFeedbackHellos[id] = connection }
                    if hello.terminalKeyExtras == TerminalShortcut.generation { self.terminalKeyExtrasHellos[id] = connection }
                    if self.scopedShare?.connection === connection { self.sendScopedCatalog() }
                }
            }
            if hello.screenSignIn == ScreenSignIn.generation {
                Task { @MainActor in
                    guard let self, self.scopedWindowMode, self.connections[id] === connection else { return }
                    let account = hello.screenSignInAccount == ScreenSignIn.accountGeneration
                    let display = account && hello.screenSignInDisplay == ScreenSignIn.displayGeneration
                    self.screenSignInHellos[id] = (connection, account, display,
                                                   hello.screenSignInFeedback == ScreenSignIn.feedbackGeneration,
                                                   display && hello.screenSignInHandoff == ScreenSignIn.handoffGeneration)
                    if self.lockReading == .screenLocked { self.publishPicker(id) }
                }
            }
            if hello.scopedSiblingFollow == 1 {
                Task { @MainActor in
                    guard let self, self.scopedWindowMode, self.connections[id] === connection else { return }
                    self.scopedSiblingFollowHellos.insert(id)
                }
            }
            if hello.scopedWindowSwitch == ScopedWindowSwitch.generation {
                Task { @MainActor in
                    guard let self, self.scopedWindowMode, self.connections[id] === connection else { return }
                    guard self.scopedWindowSwitchHellos[id] !== connection else { return }
                    self.scopedWindowSwitchHellos[id] = connection
                    if hello.mirrorWorkspaces == ViewerMirrorState.Workspaces.version {
                        self.mirrorWorkspaceHellos[id] = connection
                    }
                    if hello.scopedFieldFocus == ScopedFieldFocus.generation { self.scopedFieldFocusHellos.insert(id) }
                    if hello.scopedFieldFocus == ScopedFieldFocus.generation, hello.mirrorFieldFocus == 1 {
                        self.mirrorFieldFocusHellos[id] = connection
                        self.mirrorFieldTapHellos[id] =
                            hello.mirrorFieldTap == ScopedFieldTap.mirrorGeneration ? connection : nil
                    }
                    if let share = self.publishedScopedShare, share.connection === connection {
                        if share.pointerRequested, !self.synthetic, share.fitElement == nil,
                           ScopedReveal.hasAXWindows(pid: share.process.processIdentifier) == false,
                           ScopedAXActions.usesPanelPointer(process: share.process, window: nil, noAXWindows: true) {
                            share.usesPanelPointer = true
                            if self.scopedWindowNote == Self.unidentifiedScopedWindowNote { self.scopedWindowNote = nil }
                        }
                        self.sendScopedCatalog()
                        if let encoder = self.encoder { self.capture.recoverKeyframe(using: encoder) }
                    }
                }
            }
            if hello.scopedScroll == ScopedScroll.generation {
                Task { @MainActor in
                    guard let self, self.scopedWindowMode, self.connections[id] === connection else { return }
                    self.scopedScrollHellos[id] = connection
                    self.publishPicker(id)
                }
            }
            // A device that shows the off-console view (docs/off-console-plan.md): its hello is read after its first
            // window list went out (the plain one: the server knew no better yet), so while the view applies it is
            // sent the view's list now (StreamServer picks it by the hello, as every list from here on).
            if (hello.offConsoleView ?? 0) >= LockedMac.viewGeneration {
                Task { @MainActor in
                    guard let self, let view = self.listMessages().view else { return }
                    self.server.send(view, to: connection)
                }
            }
            let name = SafeText.label(hello.device ?? "")
            guard !name.isEmpty else { return }
            Task { @MainActor in
                self?.status.update {
                    guard let i = $0.devices.firstIndex(where: { $0.id == id }), $0.devices[i].name == nil else { return }
                    $0.devices[i].name = name
                }
            }
        }
        server.onClientStats = { [weak self] connection, stats in
            let id = ObjectIdentifier(connection)
            // The device's own words, cleaned before the menu, Settings or a log line shows them.
            let name = SafeText.label(stats.device)
            Task { @MainActor in
                self?.status.update {
                    guard let i = $0.devices.firstIndex(where: { $0.id == id }) else { return }
                    $0.devices[i].name = name.isEmpty ? nil : name
                    $0.devices[i].fps = stats.fps
                    $0.devices[i].frameAgeMs = stats.frameAgeMs
                    $0.devices[i].rttMs = stats.rttMs
                }
                // How long this device waits for a menu (the second's worst round trip; the median
                // from an older device): a request whose turn comes later is not read.
                self?.menus.clientStats(connection, rttMs: stats.rttMaxMs ?? stats.rttMs)
            }
        }
        Stats.shared.onTick = { [weak self] counts in
            let encoded = counts["enc.out"] ?? 0
            Task { @MainActor in self?.status.update { $0.encodedFPS = encoded } }
        }
        // A check's frame came back late (on a utility queue): the encoder may not be stuck after all.
        EncoderProbe.onStalledProbeBack = { [weak self] seconds in
            Task { @MainActor in self?.stalledProbeCameBack(after: seconds) }
        }
    }

    /// How the Devices pane says a paired device last connected at home: "over the USB cable",
    /// "on this Mac", "directly" (peer-to-peer Wi-Fi), "over Wi‑Fi", "over Ethernet", else "at home".
    static func homeRouteWords(_ route: ClientRoute, link: ClientLink.Route?) -> String {
        if route.cableDevice != nil { return "over the USB cable" }
        if route.origin == .loopback { return "on this Mac" }
        switch link {
        case .direct?: return "directly"
        case .wifi?: return "over Wi\u{2011}Fi"
        case .wired?: return "over Ethernet"
        case nil: return route.origin == .direct ? "directly" : "at home"
        }
    }

    /// The listener is up, waiting or failed. Up means registering until Bonjour confirms a name,
    /// or not advertised at all in synthetic mode; a late "ready" never undoes a registered name.
    private func listenerChanged(_ network: HostStatusSnapshot.Network) {
        status.update {
            guard network == .registering else { $0.network = network; return }
            if synthetic {
                $0.network = .notAdvertised(port: Int(server.port ?? 0))
            } else if case .closed = server.homeMode {
                return  // the remote status shows why the host is unavailable
            } else if case .advertising = $0.network {
                return
            } else {
                $0.network = .registering
            }
        }
        // The listener is up, at launch or replaced (Direct Wireless): whether the macOS firewall
        // lets devices reach it.
        if network == .registering { checkFirewall() }
    }

    /// Bonjour registered this name (nil: the registration went away, to come back).
    private func serviceRegistered(_ name: String?) {
        status.update {
            if let name {
                $0.network = .advertising(name)
            } else if case .advertising = $0.network {
                $0.network = .registering
            }
        }
    }

    // MARK: The macOS firewall

    /// Asks the macOS firewall, read-only, whether it blocks this process (FirewallCheck, then
    /// FirewallRule's verdict into the status: Sill.app's Settings › General and its menu say so), and
    /// prints one line when the verdict changes (none for a first one that blocks nothing). At launch,
    /// whenever the listener comes up, when Sill.app's status menu opens (a block that came after
    /// launch; the menu is built before the answer, so its item shows from the next opening), when
    /// its Settings › General opens or Sill becomes active over it, and when a device gets in from
    /// the network while the verdict says none can; never on a timer. One check at a time: one asked
    /// for meanwhile runs once more after it, so its answer is never older than the request.
    package func checkFirewall() {
        guard !firewallChecking else { firewallAgain = true; return }
        firewallChecking = true
        let paths = firewallPaths, hook = firewallHook
        Task { @MainActor in
            let raw = await FirewallCheck.read(paths, hook: hook)
            let verdict = FirewallRule.verdict(raw, paths: paths)
            if let line = FirewallRule.Copy.logLine(from: status.snapshot.firewall, to: verdict) { print(line) }
            status.update { $0.firewall = verdict }
            firewallChecking = false
            if firewallAgain {
                firewallAgain = false
                checkFirewall()
            }
        }
    }

    /// `preselect` is the optional command-line match; without it nothing streams until a client picks.
    /// `promptForPermissions: false` (the app) asks for nothing at launch: no Accessibility alert,
    /// and no window list before Screen Recording is granted, because the first ScreenCaptureKit
    /// call raises the system's Screen Recording alert. That should follow a click in Settings or
    /// a device connecting, not a login.
    package func start(preselect: String?, promptForPermissions: Bool = true) async {
        for line in testHookLines { print(line) }
        if let line = clipboard.testHookLine { print(line) }   // TEST ONLY, and only with one of its variables set
        // TEST ONLY, on a test host with one of SessionLock's variables set.
        for line in SessionLock.testHookLines(testHost: server.isTestHost, environment: ProcessInfo.processInfo.environment) { print(line) }
        // Show this account while another user is on the screen (docs/off-console-plan.md): one line, only when on.
        if config.offConsoleView { print(LockPolicy.offConsoleViewStartLine) }
        // Lock this Mac when the last device leaves: a test host's hooks, and one line, only when on.
        for line in privacy.startLines { print(line) }
        for line in darken.startLines { print(line) }
        let closedHome: Bool
        if case .closed = server.homeMode, appKitLoop {
            closedHome = true
            server.start()
        } else {
            closedHome = false
        }
        checkFirewall()                                         // at launch, beside the listener's own check
        if !synthetic, !scopedWindowMode, promptForPermissions { InputInjector.ensureAccessibility() }   // prompts once; input is dropped silently without it
        if softwareOnly {
            // TEST ONLY: a gate that must never touch the Mac's one hardware encoder (Noah may be
            // streaming): the software encoder from the start, no probe, no re-check.
            useSoftwareEncoder = true
            status.update { $0.softwareEncoder = true }
        } else {
            // One small frame through the hardware encoder before anything streams. If the Mac's
            // hardware encoder is stuck or busy, start on the software encoder now, instead of
            // hanging the first stream for 1.5 s and restarting it; the re-check comes back to the
            // hardware once it answers.
            let hardwareResponds = await Task.detached(priority: .userInitiated) { EncoderProbe.hardwareResponds() }.value
            if !hardwareResponds { enterSoftwareFallback(afterHang: false) }
        }
        if virtualDisplay { enableVirtualDisplay() }
        let scanExternalApps = !scopedWindowMode && !synthetic
        catalog.start(volumes: scanExternalApps)
        if appKitLoop && scanExternalApps { catalog.watchVolumes() }
        if scopedWindowMode {
            let publication = self.publication
            let terminalEpoch = macTerminalEpoch
            scopedSleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.willSleepNotification, object: nil, queue: nil
            ) { [weak self] _ in
                terminalEpoch.withLock { $0 &+= 1 }
                publication.revokeCurrent()
                publication.setOffers([:])   // no list with titles leaves from here on, before the main actor runs
                Task { @MainActor in
                    self?.stopScopedShareAtMac(processExiting: HeadlessWindowPolicy.stopExitsProcess(.sleep), sleeping: true)
                }
            }
        }
        // The only startup line Direct Wireless adds, and only when it is on: the default path
        // prints what it always printed.
        if config.directWireless {
            print("Direct wireless connection on: also advertised over peer-to-peer Wi-Fi (AWDL), which takes this Mac's Wi-Fi off its channel for up to ~100 ms twice a second.")
        }
        if let testMenuLine { print(testMenuLine) }   // TEST ONLY, and only with SILL_TEST_MENU_PID set
        if config.sendAudio && !scopedWindowMode { audio.prepare() }       // the codec, loaded before the first chunk needs it
        if !closedHome { server.start() }
        remote?.apply(config)        // the remote door, when Remote Access is on (or a pairing window opens later)
        if !scopedWindowMode && (promptForPermissions || CGPreflightScreenCaptureAccess()) { await catalog.refreshWindows() }
        if let match = preselect?.lowercased(),
           let w = catalog.infos.first(where: { $0.appName.lowercased().contains(match) || $0.title.lowercased().contains(match) }) {
            await select(.window(w.id), bringForward: true)   // a pick, made on the command line
        }
    }

    // MARK: Settings (the app's menu and Settings window, and devices through .changeSettings, on both hosts)

    /// The virtual display's parts, for the CLI's flag at launch or the app's setting turning on.
    /// The private API is checked on the first call only, printing what the CLI always printed.
    /// Every call clears a run-level disable left by repeated display losses (the app's Try
    /// Again); a missing API stays a disable for the whole run.
    private func enableVirtualDisplay() {
        if !apiChecked {
            apiChecked = true
            // Decide once whether the private API is there; a picked window falls back to plain
            // window capture (with a log line) when it is not.
            let problems = VirtualDisplay.checkPrivateAPI()
            if problems.isEmpty {
                print("Virtual display: private CGVirtualDisplay API present (\(VirtualDisplay.privateAPISurface.count) selectors); a picked window streams from its own HiDPI display.")
            } else {
                apiProblem = problems.joined(separator: "; ")
                print("Virtual display unavailable: \(apiProblem!). Streaming real windows as before.")
            }
        }
        stageLosses = 0
        stage.disabledReason = apiProblem
        status.update {
            $0.virtualDisplayProblem = apiProblem
            $0.virtualDisplayAPIMissing = apiProblem != nil
        }
    }

    /// What the host is set to: a value still waiting for its restart, else the running one. What
    /// the Mac's menu checks and what devices are told. (Private: the app merges over its own
    /// settings, never over this.)
    private var target: HostConfig { pendingConfig ?? config }

    /// Who keeps the settings when a device changes one. Sill.app lays the change over its
    /// HostSettings (saved, shown in its menu and Settings) and returns the result: over the away
    /// quality (`applyingAway`) for a device away from home (`away`), else over the home one
    /// (`applying`). Unset (the CLI): the change lands on `target` the same way and lasts until the
    /// process ends. Set it before `start`.
    package var onDeviceSettingsChange: (@MainActor (HostSettingsChange, _ away: Bool) -> HostConfig)?

    /// New settings from the app or a device, applied live. Synchronous: validated, the virtual
    /// display kept off without the AppKit loop, compared with the target, told to every device.
    /// The pipeline takes them in a Task: at once when nothing streaming depends on what changed,
    /// otherwise through one restart of the current source, `select` taking them between the old
    /// pipeline and the new one. A value that arrives mid-switch waits (select's defer comes back
    /// to `applyPending`), and a newer value replaces one still waiting, so requests that arrive
    /// out of order still converge on the last. Returns whether the target moved.
    ///
    /// Why the pipeline work is scheduled rather than awaited: the device handler must answer
    /// before any await; a burst of changes that arrives before the Task runs is one restart; and
    /// `applyPending` tolerates repeated calls (it returns while switching, and a later Task finds
    /// `pendingConfig` already consumed).
    @discardableResult
    package func setTarget(_ requested: HostConfig) -> Bool {
        guard !shuttingDown else { return false }
        let askedDisplay = requested.virtualDisplay
        var new = requested.validated()
        if !appKitLoop || scopedWindowMode { new.virtualDisplay = false }
        if scopedWindowMode { new.offConsoleView = false }
        if scopedWindowMode {
            let wasPermitted = headlessWindowPermitted
            headlessWindowPermitted = appKitLoop && askedDisplay
            if wasPermitted && !headlessWindowPermitted {
                headlessWantedSince = nil
                headlessPrepareToken = nil
                if let share = scopedShare,
                   let ownerGeneration = headlessDisplayGeneration,
                   stage.display != nil,
                   stage.displayGeneration == ownerGeneration,
                   headlessOwnedStage || headlessDisplayIsOurs() {
                    let generation = share.publication.generation
                    let off = publication.suspendDelivery(generation)
                    if HeadlessWindowPolicy.optOutWithdraws(
                        ownsDisplay: true, generationHeld: publication.contains(generation), deliveryOff: off) {
                        // The prepare this just canceled wakes on its own timer, before or after the task
                        // below. The withdrawal takes the release here, in the same call, so that wake
                        // finds a token that is no longer its own and leaves the display to the way home.
                        // The claim is for this display. A restore that sent an earlier display home and is
                        // still restarting capture does not stand in its way. Nil only when someone is
                        // already inside this display's withdrawal: that one holds the token.
                        let claimed = claimHeadlessWithdrawal(generation: generation)
                        Task { @MainActor [weak self, weak share] in
                            guard let self else { return }
                            guard let share else {
                                if let claimed { self.parkHeadlessWithdrawal(claimed) }
                                return
                            }
                            await self.restoreSuspendedStageInPlace(share, cause: .stop, claimed: claimed)
                        }
                    }
                }
            }
        }
        // Share clipboard with devices, at once rather than between pipelines: off must stop what goes
        // out now, not after a restart. The lists say `clipboard` again (or no longer).
        if !scopedWindowMode, clipboard.setEnabled(new.shareClipboard) { broadcastList() }
        // Use iPhone and iPad microphones, at once too (MicrophoneReceiver: the lists and kind 16 follow its word).
        let microphoneChanged = new.deviceMicrophone != target.deviceMicrophone
        microphone?.setSwitch(new.deviceMicrophone)
        if microphoneChanged, !new.deviceMicrophone { endMicrophoneRoute() }
        // Show this account while another user is on the screen (docs/off-console-plan.md), at once too: the
        // gate takes it now (off stops this session's pictures before the next frame), the stream follows.
        let view = lockGate.setOffConsoleView(new.offConsoleView)
        if view.was != view.now {
            print(LockPolicy.viewChangedLine(view.now))
            Task { @MainActor in await self.lockChanged() }
        }
        // Lock this Mac when the last device leaves and its two switches, at once too: off ends a wait under way now.
        privacy.switched(on: new.lockAfterSession, sleeps: new.lockSleepsDisplay, onlyAway: new.lockOnlyAfterAway)
        let darkenWasOff = target.darkenScreen == .off
        darken.switched(new)
        // Turning darkening on clears a pause left by Stop, so a device already connected goes dark now.
        if darkenWasOff, new.darkenScreen != .off { darken.sharing(true) }
        // Desktop layout is the next fit's, not the pipeline's. It lands on the running config now,
        // including while a bitrate change waits, so a fit reads it and the switch itself is never
        // pending and never restarts anything. A live share is not refit for it.
        var layoutMoved = false
        if config.desktopLayout != new.desktopLayout {
            var live = config
            live.desktopLayout = new.desktopLayout
            print("Settings: " + config.changes(to: live))
            config = live
            layoutMoved = true
        }
        if var waiting = pendingConfig, waiting.desktopLayout != config.desktopLayout {
            waiting.desktopLayout = config.desktopLayout
            pendingConfig = waiting == config ? nil : waiting
        }
        guard new != target else {
            if layoutMoved { publishSettings() }
            return layoutMoved
        }
        pendingConfig = new
        if scopedWindowMode, microphoneChanged { sendScopedCatalog() }
        publishSettings()
        Task { @MainActor in await self.applyPending() }   // a burst before it runs is one restart
        return true
    }

    /// Takes what waits for the pipeline: settings (`pendingConfig`), and a flip between the home and
    /// the away quality (`awayWanted` against `awayRunning`) unless it waits for a joined device's
    /// first viewport (`flipWait`), which then brings both in one restart. At once when nothing
    /// streaming depends on it, else through one restart of the current source.
    private func applyPending() async {
        let flip = awayWanted != awayRunning && flipWait == nil
        guard pendingConfig != nil || flip, !switching, !shuttingDown else { return }   // select's defer calls it again
        let new = pendingConfig ?? config
        // A flip still waiting for its viewport stays out of a settings change that needs no restart;
        // a restart takes it anyway (select's commit).
        let away = flipWait == nil ? awayWanted : awayRunning
        guard restartNeeded(for: new, away: away) else { pendingConfig = nil; adopt(new, away: away); return }
        // A restart, not a pick. Turning the virtual display off still brings the staged window
        // forward as it comes home: select's commit decides that, from the value it actually takes.
        await select(active)   // committed inside select
    }

    /// Home or away (docs/remote-bundle-plan.md §5.4): a device registered (`joined`, before its
    /// catalog) or one left (nil). The away quality becomes the target once every connected device
    /// is away, the home one once any is at home; with nobody connected the flag stays (AwayPolicy).
    /// A flip prints its line; one from a device that joined waits for that device's first viewport
    /// (`flipAwaits`), one from a device that left is the caller's to apply. Returns whether it
    /// flipped.
    @discardableResult
    private func routesChanged(joined: ObjectIdentifier?, endpoint: String?) -> Bool {
        let before = awayWanted
        awayWanted = AwayPolicy.wanted(devicesAway: routes.values.map(\.isAway), current: awayWanted)
        let flipped = awayWanted != before
        if flipped {
            print(awayWanted ? AwayPolicy.awayLine(target) : AwayPolicy.homeLine(target, endpoint: endpoint ?? "a device"))
            if let joined { flipAwaits(joined) } else { flipWait = nil }
        }
        status.update { $0.away = awayWanted && !routes.isEmpty }   // publishes (status.onChange)
        return flipped
    }

    /// Darken this Mac's screen: the registered sessions now, away from home and at home. Sessions the
    /// Mac no longer serves (`revoked`) are left out.
    private func darkenSessions() {
        let live = routes.filter { id, route in
            DarkenPolicy.routeCounts(scoped: scopedWindowMode, route: DarkenPolicy.RouteFacts(
                revoked: revoked.contains(id), paired: sessionPaired(id), encrypted: route.encrypted, away: route.isAway))
        }.values
        darken.sessions(away: live.filter(\.isAway).count, home: live.filter { !$0.isAway }.count)
    }

    /// Stop, revoke, or a capture failure lights the screens while a device may still be connected.
    /// A lock, a disconnect, and a window handoff do not: the lock screen stays above the black, and a
    /// departure keeps the short wait.
    private func noteDarkenShareEnded(reason: String, windowSwitch: Bool) {
        guard DarkenPolicy.shareEndLiftsCurtain(reason: reason, windowSwitch: windowSwitch,
                                               routesEmpty: routes.isEmpty, locked: lockReading.locked) else { return }
        darken.sharing(false)
    }

    /// Explicit Stop, or the current attempt dying before a grant. A replacement that still has a valid share does not
    /// come here as a pause: `pausesDark` keeps that coverage.
    private func noteDarkenAttemptEnded(_ end: DarkenPolicy.AttemptEnd, shareExists: Bool, replacing: Bool) {
        guard DarkenPolicy.pausesDark(end: end, shareExists: shareExists, replacing: replacing) else { return }
        darken.sharing(false)
    }

    /// One restoration after the retry is done. A desktop start that never left `.none` still pauses. A picker
    /// pauses only when no share remains and the failure is access or the catalog. A lock and a departure do not.
    private func noteDarkenTerminalRestoration(end: DarkenPolicy.AttemptEnd?, shareRemains: Bool, replacing: Bool,
                                              desktopStart: Bool) {
        if desktopStart {
            let wasNone = active == .none
            active = .none
            if wasNone { noteDarkenWholeHost(from: .none, failedStart: true) }
            return
        }
        guard let end, !shareRemains, !replacing, !lockReading.locked else { return }
        noteDarkenAttemptEnded(end, shareExists: false, replacing: false)
    }

    /// Settled unlock. The ledger retires this attempt even when it holds no write, then a credit uses the
    /// timestamp taken at send.
    private func noteScopedScreenSignInUnlock() {
        guard scopedWindowMode, lockReading == .unlocked else { return }
        let settledAt = Self.screenSignInClock()
        guard let witness = screenSignInLedger.settle(settledAt: settledAt, window: DarkenPolicy.remoteUnlockWindow) else { return }
        let name = connections[witness.connection].map { deviceName($0) } ?? "a device"
        darken.deviceInputAtLockedScreen(name, age: settledAt - witness.writtenAt)
    }

    private func screenSignInAttempt(connection: ObjectIdentifier, attempt: String, epoch: UInt64) -> DarkenPolicy.SignInAttempt {
        DarkenPolicy.SignInAttempt(connection: connection, attempt: attempt, epoch: epoch,
                                  generation: screenSignInLedger.generation())
    }

    nonisolated private static func rawWitness(_ unlock: ScreenSignInFence.Unlock) -> DarkenPolicy.RawWitness {
        switch unlock {
        case .pending: return .pending
        case .own: return .own
        case .no: return .no
        }
    }

    private func rawWitness(_ unlock: ScreenSignInFence.Unlock) -> DarkenPolicy.RawWitness {
        Self.rawWitness(unlock)
    }

    private func noteDarkenShareBegan() {
        darken.sharing(true)
    }

    /// The flip waits for `id`'s first viewport, which carries its rate, so the two go in one
    /// restart; after a second without one (a test client) it goes alone.
    private func flipAwaits(_ id: ObjectIdentifier) {
        flipWaitToken += 1
        let token = flipWaitToken
        flipWait = id
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            guard self.flipWaitToken == token, self.flipWait == id else { return }
            self.flipWait = nil
            await self.applyPending()
        }
    }

    /// Whether the running pipeline would come out different under `new` with the home or the away
    /// quality (`away`): its rate (the devices' highest under the new limit, 60 at most on the
    /// software encoder), capture scale and bitrate (the pair `away` picks), encoder speed, or, for a
    /// window, the virtual display. The Desktop never uses the display. Direct Wireless is
    /// deliberately absent: it is the listener's (`adopt` hands it over). The capture scale is the
    /// knob's: on a 1x display Retina and Standard are one capture (CaptureScale), and a change between
    /// them still restarts once, to the same size, so the devices' links are judged afresh at a new
    /// setting as everywhere else (`judgeLinks`).
    ///
    /// A new bitrate needs a new encoder session. VideoToolbox accepts AverageBitRate on a live
    /// session and reads it back, but the hardware HEVC encoder's rate control does not follow it
    /// (measured 2026-09-25 on this M2 Pro, 1512×948 at 60 fps: raised from 8 to 40 Mbps the output
    /// stayed at 9.6 Mbps for 5 s and across a keyframe, against 28 Mbps for a session made at 40;
    /// lowered from 40 to 8 it dropped 41 of the next 60 frames). Only the software encoder and
    /// low-latency rate control follow a live change.
    private func restartNeeded(for new: HostConfig, away: Bool) -> Bool {
        guard active != .none else { return false }
        let wanted = min(new.maxFPS, max(24, clientFPS.values.max() ?? 60))
        let newFPS = streamRate(for: active, wanted: useSoftwareEncoder ? min(wanted, 60) : wanted)
        let pair = new.effective(away: away)
        let newScale = useSoftwareEncoder ? min(pair.captureScale, 1.0) : pair.captureScale
        if newFPS != fps || newScale != captureScale { return true }
        if pair.bitrate != bitrate || new.prioritizeSpeed != config.prioritizeSpeed { return true }
        if new.virtualDisplay != config.virtualDisplay, case .window = active { return true }
        // Darkening turning on rebuilds a desktop only when that stream is not already excluding this process.
        if hostDarkensForReal, case .desktop = active, config.darkenScreen == .off, new.darkenScreen != .off,
           !desktopExcludesOwn {
            return true
        }
        return false
    }

    /// Makes `next` the running settings, and `away` the quality the pipeline runs, inside `select`
    /// or at once when nothing running depends on what changed. Logs one "Settings:" line when the
    /// settings changed; a flip alone prints nothing here (`routesChanged` said it).
    private func adopt(_ next: HostConfig, away: Bool) {
        awayRunning = away
        let old = config
        guard next != old else { return }
        config = next
        // The listener's, not the pipeline's: StreamServer replaces it and connected devices keep streaming.
        if old.directWireless != next.directWireless { server.setPeerToPeer(next.directWireless) }
        // The doors', not the pipeline's: RemoteAccess starts, stops or moves the remote door, and
        // Require pairing changes who the home door admits (and its TXT record).
        if old.remoteAccess != next.remoteAccess || old.remotePort != next.remotePort || old.internetAccess != next.internetAccess
            || old.requirePairing != next.requirePairing {
            remote?.apply(next)
        }
        if old.virtualDisplay && !next.virtualDisplay {
            stage.release()        // idempotent: select has already sent a staged window home
            status.update { $0.lastStageFailure = nil }
        }
        if !old.virtualDisplay && next.virtualDisplay { enableVirtualDisplay() }
        status.update { $0.virtualDisplayOn = next.virtualDisplay }
        print("Settings: " + old.changes(to: next))
        // The sound's own stream's, not the pipeline's: at once when nothing is switching; inside a
        // select, `active`'s didSet follows once the picture has started. Turned on, the codec loads
        // in the background, before the first chunk needs it.
        if !old.sendAudio, next.sendAudio { audio.prepare() }
        if old.sendAudio != next.sendAudio, !switching { audioFollow() }
    }

    /// Settings › Virtual Display › Try Again: clear a run-level disable, and stage the streamed
    /// window again.
    package func retryVirtualDisplay() async {
        loadCreateLatchIfNeeded()
        createLatch.tryAgain()
        persistCreateLatch()
        displayLedger.tryAgain()
        stage.allowCreateAgain()
        enableVirtualDisplay()
        status.update { $0.virtualDisplayProblem = stage.disabledReason }
        if virtualDisplay, case .window = active { await select(active) }
    }

    package func retryHeadlessDisplay() {
        Task { @MainActor in await self.retryVirtualDisplay() }
    }

    /// The app keeps running when the Bonjour listener fails, with the failure in its menu; the
    /// CLI exits as it always has. Call before `start`.
    package func keepRunningOnListenerFailure() {
        server.onListenerFailed = { [weak self] error in
            Task { @MainActor in self?.status.update { $0.network = .failed("\(error)") } }
        }
    }

    /// Windows in the catalog's last look, for the CLI's startup line.
    package var windowCount: Int { catalog.infos.count }

    /// A window is staged on the virtual display and in a full-screen Space there. The app's Quit
    /// takes it out of full screen first (`beginLeavingFullScreenForQuit`), or it cannot go home.
    package var stagedWindowIsFullScreen: Bool {
        guard let p = stage.placement else { return false }
        return WindowSizer.isFullScreen(p.element)
    }

    /// Presses the staged window's full-screen button; the app's Quit then waits for
    /// `stagedWindowSettled`.
    package func beginLeavingFullScreenForQuit() {
        guard let p = stage.placement else { return }
        _ = WindowSizer.perform(.fullScreen, element: p.element)
    }

    /// The staged window (if any) is out of full screen and back on a window list, so it can be
    /// put back where it was. Leaving full screen, a window is off every list for about a second;
    /// the same test as `VirtualStage.leaveFullScreenIfNeeded`.
    package var stagedWindowSettled: Bool {
        guard let p = stage.placement else { return true }
        return !WindowSizer.isFullScreen(p.element) && WindowSizer.liveBounds(of: p.windowID) != nil
    }

    /// Whether `id` is a Sill virtual display, which the app keeps its own windows off.
    package static func isSillVirtualDisplay(_ id: CGDirectDisplayID) -> Bool {
        CGDisplayVendorNumber(id) == VirtualStage.vendorID
    }

    // MARK: Each device's link (docs/remote-bundle-plan.md §6)

    /// The stream's quality as `select` commits it (nil: nothing streams). The devices' links are
    /// judged afresh when it changes (LinkJudge.judgedAfresh: another bitrate, rate or resolution, or
    /// no stream), and keep their judgement through a restart that keeps it, so a device's report,
    /// line and callout neither go nor come back for a window picked or a rotation.
    private func judgeLinks(_ quality: LinkJudge.Quality?) {
        if LinkJudge.judgedAfresh(from: judgedQuality, to: quality) { server.resetLinks() }
        judgedQuality = quality
    }

    /// A device's link changed: behind or stalled becomes its report (the running quality, what was
    /// withheld, the carried rate and what would fit at the running pair and the stream's rate), a
    /// line when the state is new, and the card's row; a report that only moves the carried rate
    /// prints nothing, and changes nothing unless it changes the suggestion; fine clears it, with
    /// "keeping up again" only for a judged recovery, never for a restart's reset. The snapshot
    /// change publishes, and each connection's state carries its own.
    private func resetAdaptiveRemoteBitrate() {
        adaptiveRecoveryTask?.cancel()
        adaptiveRecoveryTask = nil
        adaptiveRemoteBitrate = nil
    }

    private func adaptRemoteBitrate(for id: ObjectIdentifier, verdict v: LinkJudge.Verdict) {
        guard scopedWindowMode, let share = scopedShare, share.publication.recipient == id,
              share.awayVideoTarget == nil, !share.backgroundPaused, routes[id]?.isRemote == true, let enc = encoder else { return }
        let ceiling = streamBitrate
        let current = adaptiveRemoteBitrate ?? ceiling
        switch v.state {
        case .behind, .stalled:
            adaptiveRecoveryTask?.cancel()
            adaptiveRecoveryTask = nil
            let supportsCompact = server.compactPath(for: share.connection) != nil
            let next = CompactQuality.lowerBitrate(current: current, ceiling: ceiling,
                                                   carriedKbps: v.carriedKbps, supported: supportsCompact)
            guard next < current else { return }
            adaptiveRemoteBitrate = next
            enc.updateBitrate(next)
            sessionLog.notice("net.adapt down \(current / 1000)k -> \(next / 1000)k carried=\(v.carriedKbps ?? -1)k")
        case .fine:
            guard !v.reset, adaptiveRemoteBitrate != nil else { return }
            scheduleAdaptiveRecovery(for: share)
        }
    }

    private func scheduleAdaptiveRecovery(for share: ScopedWindowShare) {
        adaptiveRecoveryTask?.cancel()
        adaptiveRecoveryTask = Task { @MainActor [weak self, weak share] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled, let self, let share, self.scopedShare === share,
                      !share.backgroundPaused, self.linkReports[share.publication.recipient] == nil,
                      let enc = self.encoder, let current = self.adaptiveRemoteBitrate else { return }
                let ceiling = self.streamBitrate
                let next = min(ceiling, max(current + 500_000, Int(Double(current) * 1.35)))
                self.sessionLog.notice("net.adapt up \(current / 1000)k -> \(next / 1000)k")
                if next >= ceiling {
                    self.adaptiveRemoteBitrate = nil
                    enc.updateBitrate(ceiling)
                    return
                }
                self.adaptiveRemoteBitrate = next
                enc.updateBitrate(next)
            }
        }
    }

    private func linkChanged(_ id: ObjectIdentifier, _ v: LinkJudge.Verdict) {
        guard routes[id] != nil else { return }       // gone meanwhile
        adaptRemoteBitrate(for: id, verdict: v)
        let device = status.snapshot.devices.first { $0.id == id }
        let who = device?.name ?? device?.endpoint ?? "a device"
        switch v.state {
        case .fine:
            let had = linkReports.removeValue(forKey: id) != nil
            status.update {
                guard let i = $0.devices.firstIndex(where: { $0.id == id }) else { return }
                $0.devices[i].link = nil
            }
            if had, !v.reset { print(LinkJudge.fineLine(device: who)) }
        case .behind, .stalled:
            let behind = v.state == .behind
            let fps = status.snapshot.stream?.fps ?? self.fps
            // Against what the capture runs at: on a 1x display Standard would change nothing.
            let suggestion = LinkJudge.suggestion(carriedKbps: v.carriedKbps, bitrate: bitrate, fps: fps, captureScale: Double(streamPixelScale))
            let report = LinkReport(state: behind ? LinkReport.behind : LinkReport.stalled, withheldPerSecond: v.withheld,
                                    bitrate: bitrate, carriedKbps: v.carriedKbps,
                                    suggestedBitrate: suggestion?.bitrate, suggestedCaptureScale: suggestion?.captureScale)
            let previous = linkReports[id]
            // The same state with the same suggestion (the judge reporting its rate as it moves): the
            // device and the card have nothing new to show, so nothing is published.
            if let previous, previous.state == report.state, previous.suggestedBitrate == report.suggestedBitrate,
               previous.suggestedCaptureScale == report.suggestedCaptureScale { return }
            linkReports[id] = report
            let shown = HostStatusSnapshot.LinkStatus(state: behind ? .behind : .stalled, withheld: v.withheld, bitrate: bitrate,
                                                      carriedKbps: v.carriedKbps, suggestedBitrate: suggestion?.bitrate,
                                                      suggestedCaptureScale: suggestion?.captureScale)
            status.update {
                guard let i = $0.devices.firstIndex(where: { $0.id == id }) else { return }
                $0.devices[i].link = shown
            }
            guard previous?.state != report.state else { return }
            print(behind ? LinkJudge.behindLine(device: who, bitrate: bitrate, withheld: v.withheld, offered: v.offered,
                                                carriedKbps: v.carriedKbps, suggestion: suggestion)
                         : LinkJudge.stalledLine(device: who, waiting: v.waiting))
        }
    }

    // MARK: Client messages

    /// `arrived`: the lock's reading as the network queue read the message (StreamServer.onMessage).
    private func handle(_ message: StreamMessage, from connection: NWConnection, arrived: LockPolicy.Reading,
                        admitted: VirtualDesktopMode.InputAdmission? = nil,
                        stageArrival: StageActionFence? = nil) async {
        // Input the network queue stamped for a verified surface takes the scoped path whatever the mode
        // is by now. Its own grant's check is the only thing that can land it.
        if (scopedWindowMode || admitted != nil) && message.kind != .pairingWanted {
            handleScoped(message, from: connection, arrived: arrived, admitted: admitted)
            return
        }
        // Input decoded once, for the display's rule and for its case below.
        let input = message.kind == .input ? Wire.decode(InputEvent.self, from: message.payload) : nil
        if case .terminalShortcut = input { return }
        let sender = ObjectIdentifier(connection)
        let actionFence = stageActionFence.withLock { $0 }
        let admitsStageAction = actionFence.admits(stageArrival)
        // An up already queued for the outgoing capture may clear its rejection, but cannot
        // release a button first pressed after the replacement was published.
        if let input, let stageArrival, !admitsStageAction, Self.isPointerUp(input) {
            injector.settleStalePointerUp(input, from: sender, arrived: stageArrival, live: actionFence,
                                          successorOf: { self.isButtonHandoffSuccessor(sender, of: $0) })
            return
        }
        // A device the Mac no longer serves (`revoked`): only the up of a key or a button it holds down
        // on the Mac still goes, where the pointer is; nothing else of it acts, wakes the display or
        // raises a window. Its connection closes within 0.25 s.
        if revoked.contains(sender) {
            if let input, injector.releasesWhatItHolds(input, from: sender) {
                deliver(input, in: .null, from: sender)
            } else if message.kind == .input || message.kind == .gesture {
                Stats.shared.bump("in.revoked")
            }
            return
        }
        // A locked Mac (LockPolicy, docs/locked-mac-plan.md), judged by the more restrictive of the gate's
        // reading as the message arrived and now, so nothing sent while the Mac read locked acts after an
        // unlock: a window picked, an app launched, a window's buttons, a menu fetched or chosen, a gesture
        // and a device's clipboard text are refused; input lands only from whom the reading lets type (a
        // paired session at a locked screen, nobody off console), and from any other only the up of what
        // it holds down, where the pointer is. What the lock refuses wakes nothing either.
        let reading = LockPolicy.restrictive(arrived, lockReading)
        switch lockDecision(message, input: input, from: sender, arrived: arrived) {
        case .take:
            // A paired device's input taken at the locked screen makes the unlock that follows the device's.
            if reading == .screenLocked, input != nil { darken.deviceInputAtLockedScreen(deviceName(connection)) }
        case .letGo:
            if let input { deliver(input, in: .null, from: sender) }
            return
        case .refuse(let why):
            if let input { injector.discardPointerUp(input, from: sender) }
            refusedWhileLocked(why, message, from: connection)
            return
        }
        if message.kind == .fileTransfer {
            guard !arrived.locked, !lockReading.locked else { return }
            handleFileTransfer(message, from: connection)
            return
        }
        if let input, !admitsStageAction {
            if case .pointer = input {
                rejectStageInput(input, from: sender)
            } else if injector.releasesWhatItHolds(input, from: sender) {
                deliver(input, in: .null, from: sender)
            }
            return
        }
        if let input, Self.interactionProbePosition(input, allScrollPhases: true) != nil,
           stageInputFenced, !exactStageInputReady {
            deviceActive(.message(message.kind, input), connection, reading: reading)
            rejectStageInput(input, from: sender)
            return
        }
        // A press on a display that reads asleep wakes it and goes no further, nor does its release
        // (DisplayWake.pass, PR #228): a tap on a black picture clicks nothing out of sight. Only input the
        // lock took gets here, so what the lock refuses or lets go is never held back.
        let passed = input.map { event in
            displayWake.pass(event, from: sender, at: CFAbsoluteTimeGetCurrent(),
                             asleep: { pressLandsAsleep(event) })
        }
        if passed?.waking == true { Stats.shared.bump(DisplayWake.heldKey) }
        // Every message goes to DisplayWake, which alone says which of them is a person at the device
        // (a pick never is: the device asks for the Desktop by itself), issue #134; a press held back
        // declares at once; at the lock's reading.
        deviceActive(passed?.waking == true ? .wakingPress : .message(message.kind, input), connection, reading: reading)
        switch message.kind {
        case .selectSource:
            guard let source = Wire.decode(StreamSource.self, from: message.payload) else { return }
            // A window picked comes forward on the Mac, which closes a view a gesture opened; the
            // Desktop picked (as a device does before a gesture made over a window) leaves it.
            if case .window = source { gestureChords.forget() }
            // A pick from the device's switcher, or the device's own request (StreamClient's window
            // list: the Desktop at a connection's start or once the Mac stopped it, and after a move
            // what it watched, the Desktop or a window).
            await handlePick(source)
        case .nextDisplay:
            // The Desktop button tapped while the Desktop streams (DesktopDisplays). A synthetic host's
            // Desktop is the test pattern, which has stops only under SILL_TEST_DISPLAYS.
            guard !synthetic || catalog.testDisplays != nil else { return }
            await nextDesktopDisplay(askedBy: deviceName(connection))
        case .windowCommand:
            // The bar's long-press menu: the window's own traffic lights, pressed through
            // Accessibility. The staged window's element is already matched; others are looked up.
            guard let cmd = Wire.decode(WindowCommand.self, from: message.payload) else { return }
            gestureChords.forget()              // a window's own button: a view a gesture opened is left behind
            let outcome: WindowSizer.CommandOutcome
            if !admitsStageAction {
                outcome = .refused
            } else if let fallback = exactStageFallback {
                if fallback.window == cmd.id, let element = exactFallbackActionElement(fallback, unobstructed: true) {
                    outcome = WindowSizer.perform(cmd.action, element: element, allowsAction: {
                        self.exactFallbackActionElement(fallback, unobstructed: true).map { CFEqual($0, element) } == true
                    })
                } else {
                    outcome = .refused
                }
            } else if virtualDisplay, let p = stage.placement, p.windowID == cmd.id {
                outcome = WindowSizer.perform(cmd.action, element: p.element)
            } else if let w = catalog.window(id: cmd.id) {
                outcome = sizer.perform(cmd.action, on: w)
            } else {
                outcome = .refused
            }
            print("Window \(cmd.id) \(cmd.action.rawValue): \(outcome.words(for: cmd.action))")
            Stats.shared.bump("win.\(cmd.action.rawValue)")
            await catalog.refreshWindows()      // show the result now, not at the next poll
        case .launchApp:
            guard let req = Wire.decode(LaunchApp.self, from: message.payload),
                  let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: req.bundleID)
                    ?? catalog.installedAppURL(for: req.bundleID) else { return }
            gestureChords.forget()              // the app comes forward, which closes a view a gesture opened
            let launched = WindowPickerBroker.Source(windowID: 0, pid: 0, launched: .launchServices(.distantPast),
                                                     app: req.bundleID, title: "", bundleID: req.bundleID, kind: .app(hidden: false))
            switch await consumeVirtualDesktop(launched, connection: connection, ticket: nil, open: url) {
            case .denied, .inherited, .granted:
                return
            case .scoped:
                break
            }
            pendingLaunch = req.bundleID
            let config = NSWorkspace.OpenConfiguration()
            // The launch itself takes no focus on the Mac. Its first window is then picked for the
            // device (`windowsChanged`), which in regular mode brings it forward like any pick.
            config.activates = false
            NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
                if let error { print("Launch failed: \(error.localizedDescription)") }
            }
        case .input:
            let device = ObjectIdentifier(connection)
            if let input, Self.isPointerUp(input), stageInputFenced, !exactStageInputReady {
                rejectStageInput(input, from: device)
                return
            }
            guard let event = passed?.event else { return }     // it does not decode, or a release held back
            guard let rect = currentSourceRect() else {
                // Nothing streams (between sources, or the stream stopped: the window closed under a
                // drag): input has nowhere to land. The up of a key or a button the Mac has down still
                // goes (DroppedInput), a button's where the pointer is (`.null`), so no modifier this
                // device pressed stays down to make a later click a ⌘-click, and no button to make
                // every later move a drag. A held key no longer repeats (KeyRepeat).
                injector.stopRepeating()
                if stageInputFenced, Self.interactionProbePosition(event, allScrollPhases: true) != nil || Self.isPointerUp(event) {
                    rejectStageInput(event, from: device)
                    return
                }
                if injector.isUpOfSomethingDown(event) {
                    deliver(event, in: .null, from: device)
                } else if Self.isPointerUp(event) {
                    // A capture-retired press still owes its physical up after the stream stops.
                    rejectStageInput(event, from: device)
                }
                return
            }
            // A click, a key or text may close a view a gesture opened; a move or a scroll does not.
            gestureChords.input(Self.gestureInput(event))
            // A synthetic host acts on nothing: it posts no event (InputInjector.dryRun), so it
            // activates and raises nothing either.
            if !synthetic { raiseIfInteracting(event) }
            deliver(event, in: rect, from: device)
            desktopInputMayActivate(event)
        case .gesture:
            // A three- or four-finger gesture (docs/trackpad-gestures-plan.md §7.4), which the Mac
            // turns into its own shortcut. At most `gesturesPerSecond` a second per connection: a
            // stroke makes one, so more is a runaway or hostile client.
            guard let gesture = Wire.decode(TrackpadGesture.self, from: message.payload) else { return }
            let id = ObjectIdentifier(connection)
            let now = CFAbsoluteTimeGetCurrent()
            var recent = (gestureArrivals[id] ?? []).filter { now - $0 < 1 }
            guard recent.count < Self.gesturesPerSecond else {
                gestureArrivals[id] = recent
                gestureDrops.count("gestures")
                return
            }
            recent.append(now)
            gestureArrivals[id] = recent
            queueGesture(gesture, from: deviceName(connection), id: id)
        case .keyframeRequest:
            // A device's picture was interrupted (its display layer failed, or iOS stopped it while
            // Sill was away) and waits for a keyframe, which a still window never sends. The encoder
            // makes one from the next repaint, or encodes a still window's last frame again
            // (HEVCEncoder.requestKeyframe); every device gets it, as when a device joins. Never a
            // restart or a pick: nothing else streams again and no window comes forward.
            let id = ObjectIdentifier(connection)
            let now = CFAbsoluteTimeGetCurrent()
            if let last = keyframeRequestAt[id], now >= last, now - last < Self.keyframeRequestSpacing {
                keyframeRequestDrops.count("keyframes")
                return
            }
            keyframeRequestAt[id] = now
            if keyframeRequestsToIgnore > 0 {      // TEST ONLY: SILL_TEST_KEYFRAME_IGNORE
                keyframeRequestsToIgnore -= 1
                print("Test keyframes: ignored a keyframe request from \(deviceName(connection)) (\(keyframeRequestsToIgnore) more to ignore).")
                return
            }
            guard active != .none, let encoder else { return }     // nothing streams: the next stream starts with one
            print("Keyframe for \(deviceName(connection)): its picture was interrupted.")
            capture.recoverKeyframe(using: encoder)
        case .viewport:
            // A device's panel and text scale. One outside what a host takes (ViewportBounds), or a
            // payload that does not decode, is refused whole, with a line: the last viewport stands and
            // nothing of the message is taken, its rate neither. Until 2026-10-29 a side of 1e300 points
            // reached the window's fit and the virtual display's window size, whose lines trapped in
            // Int(), and the host died with every device's session (security scan, finding 4).
            guard let v = Wire.decode(Viewport.self, from: message.payload) else {
                refuseViewport("it does not decode as a viewport", from: connection)
                return
            }
            guard v.scopedFrameRate == nil else { return }
            if let why = ViewportBounds.refusal(v) {
                refuseViewport(why, from: connection)
                return
            }
            let id = ObjectIdentifier(connection)
            // Aa set to Off by the device that had fitted a window: the windows Sill sized go back to
            // their own frames now, as when they stop streaming, not at the end of the session (#179).
            // Per connection: another device's viewport without a scale ends nobody's fit.
            let previousScale = fitScales[id]
            fitScales[id] = v.scale
            var restored = false
            if TextScale.endsFit(from: previousScale, to: v.scale) {
                Stats.shared.bump("win.fitOff")
                restored = restoreFits(keeping: nil)
            }
            viewport = v
            clientFPS[id] = v.fps ?? 60
            // The flip its connection made waited for this, its rate (`flipAwaits`): the restart the
            // rate needs takes the flip too, and the flip alone restarts once when the rate needs none.
            let flipWaited = flipWait == id
            if flipWaited { flipWait = nil }
            if switching { viewportArrivedWhileSwitching = true; return }   // select's defer applies both
            // The streamed window went back to its own size: the stream restarts at it now, as after a
            // fit (`applyViewportToActiveWindow`), not at the catalog's next look up to 2 s later.
            if restored { await catalog.refreshWindows() }
            await applyViewportToActiveWindow()
            if flipWaited { await applyPending() }
        case .pairingWanted:
            // "Show your pairing code" (Pair This iPad…): only from a device near the Mac (the home
            // door, from loopback, this network or peer-to-peer Wi-Fi), once per 30 s per connection.
            // At a TLS home door only from an unpaired session (Require pairing off), which goes
            // through the ask rule; a paired session's is ignored.
            let id = ObjectIdentifier(connection)
            guard let remote, case .home(let origin, let peer)? = routes[id], [.loopback, .lan, .direct].contains(origin) else { return }
            if server.homeTLS, peer.map({ remote.isPaired($0.fingerprint) }) ?? true { return }
            let now = CFAbsoluteTimeGetCurrent()
            if let last = lastPairingWanted[id], now - last < 30 { return }
            lastPairingWanted[id] = now
            var session: (fingerprint: Data, source: String, display: String, from: String, fromThisMac: Bool)?
            if server.homeTLS, let peer, let s = Door.source(of: connection) {
                let thisMac = DoorPolicy.isFromThisMac(source: s.bytes, ownAddresses: InterfaceSnapshot.ownAddresses())
                let source: String
                if case .hostPort(let host, _) = connection.endpoint { source = StreamServer.addressText(host).text } else { source = s.display }
                session = (peer.fingerprint, source, s.display,
                           origin == .direct ? "nearby" : (thisMac || origin == .loopback ? "on this Mac" : "on this network"), thisMac)
            }
            remote.pairingWanted(by: deviceName(connection), session: session)
        case .changeSettings:
            // A device's settings control. No `await` in this case: the answer leaves in request
            // order, per device and across devices, and before any restart (setTarget schedules the
            // pipeline work). Malformed JSON has no token to answer, so it gets nothing.
            guard let change = Wire.decode(HostSettingsChange.self, from: message.payload) else { return }
            let who = deviceName(connection)
            // At most `settingsPerSecond` changes a second per connection: a panel's control sends
            // one per tap, so more is a runaway or hostile client, and each could cost a restart.
            // The excess applies nothing and is answered with the state as it stands, so the
            // device's ledger still hears back.
            let id = ObjectIdentifier(connection)
            let now = CFAbsoluteTimeGetCurrent()
            var recent = (settingsArrivals[id] ?? []).filter { now - $0 < 1 }
            if recent.count >= Self.settingsPerSecond {
                settingsArrivals[id] = recent
                if now - (settingsIgnoredLineAt[id] ?? 0) >= 1 {
                    settingsIgnoredLineAt[id] = now
                    print("Settings from \(who) ignored: more than \(Self.settingsPerSecond) changes a second.")
                }
                server.send(settingsMessage(settingsState(for: id, answering: change.token)), to: connection)
                return
            }
            recent.append(now)
            settingsArrivals[id] = recent
            // A connection whose route is not known (never: it is set before any message is
            // handled) counts as remote and unpaired, so nothing it sends can widen exposure. Paired:
            // its key on the trust list as the Mac's status has it now (`sessionPaired`).
            let (ok, refused) = DeviceSettings.accepted(change, virtualDisplayAvailable: appKitLoop,
                                                        fromRemote: routes[id].map { $0.isRemote } ?? true,
                                                        paired: sessionPaired(id))
            if !refused.isEmpty { print("Settings from \(who) refused: \(refused.joined(separator: ", "))") }
            if !ok.isEmpty, !shuttingDown {
                let before = target
                // A device away from home sets the away quality, never the home one (§5.1).
                let away = routes[id]?.isAway ?? false
                // The app: the hook assigns its settings, whose didSet has already set the target
                // (this call then finds it equal). The CLI: the change lands on the target.
                setTarget(onDeviceSettingsChange?(ok, away) ?? (away ? before.applyingAway(ok) : before.applying(ok)))
                if target != before { print("Settings from \(who): " + before.changes(to: target)) }
            }
            // Exactly one answer, to this device alone: the settings as they now stand, so a
            // refused or ignored field goes back to the Mac's value on the device.
            server.send(settingsMessage(settingsState(for: id, answering: change.token)), to: connection)
        case .fetchMenu:
            // The Mac's menus (MenuMirror): no `await` here either; the mirror schedules its reads
            // and answers this device alone. JSON that does not decode has no token to answer.
            guard let r = Wire.decode(FetchMenu.self, from: message.payload) else { return }
            // A subscription can still register while the switch withholds its target.
            guard r.id == nil || admitsStageAction else { menus.refuse(r, from: connection, note: MenuRefusal.changedNote); return }
            menus.fetch(r, from: connection, who: deviceName(connection))
        case .clipboard:
            // The clipboard (HostClipboard): a subscription, a device's text, or its stop. No `await`:
            // it reads and writes the pasteboard at once, and says nothing per copy. A text that came while
            // this Mac read locked was refused above; one the gate turned locked since, HostClipboard
            // drops itself (its own look at the gate), said here, a line a minute at most.
            if !clipboard.received(message.payload, from: connection, who: deviceName(connection)) {
                refusedWhileLocked(.clipboard, message, from: connection)
            }
        case .pressMenuItem:
            guard let r = Wire.decode(PressMenuItem.self, from: message.payload) else { return }
            // One of the Mac's menu items chosen from a device acts as a click on it would, and may
            // bring a window forward: a view a gesture opened is left behind, as after a click.
            gestureChords.forget()
            guard admitsStageAction else { menus.refuse(r, from: connection, note: MenuRefusal.changedNote); return }
            menus.press(r, from: connection, who: deviceName(connection))
        default:
            break
        }
    }

    /// A device's session connected, or it sent a message: DisplayWake says whether someone is using
    /// the Mac from it, as a key press on it would say (issue #134), and whether this one declares it;
    /// DisplayActivity makes the call on its own queue and says "Woke the display for …" only when the
    /// display read asleep before and on half a second later. A test host counts `disp.wakeDry` and
    /// touches nothing. A locked Mac (LockPolicy.allowed, at `reading`, by default the gate's now): off
    /// console nothing is declared (the console and its display are another user's); at a locked screen a
    /// session's start declares nothing (none of the screen streams), a person's activity a paired
    /// session's taken input brought still does, as the Mac's own keyboard would.
    private func deviceActive(_ event: DisplayWake.Event, _ connection: NWConnection, reading: LockPolicy.Reading? = nil) {
        let allowed = LockPolicy.allowed(reading ?? lockReading, offConsoleView: lockGate.offConsoleView)
        if case .connect = event { guard allowed.wakeOnConnect else { return } } else { guard allowed.wakeOnActivity else { return } }
        switch displayWake.decide(event, at: CFAbsoluteTimeGetCurrent()) {
        case .nothing: break
        case .count:
            Stats.shared.bump(DisplayWake.dryKey)
            if case .connect = event { darken.testLog("\(DisplayWake.dryKey) for \(deviceName(connection))") }
        // The line reads the display the devices are shown: the Desktop's stop, else the main display.
        case .declare(let activity): displayActivity.declare(for: deviceName(connection), activity,
                                                             display: active == .desktop && !placeholderStreams ? desktopStreamDisplay : nil)
        }
    }

    /// Whether the display a device's press lands on reads asleep (DisplayWake.pass asks only for a
    /// press): the display under the press in the streamed source, the virtual display when a window
    /// is staged there, as CoreGraphics reads it; the main display when nothing streams or the press
    /// lands on no display. A test host never reads a display: its test pattern never sleeps, but
    /// under SILL_TEST_DISPLAY_ASLEEP while that file exists.
    private func pressLandsAsleep(_ event: InputEvent) -> Bool {
        if synthetic { return testDisplayAsleepFile.map { FileManager.default.fileExists(atPath: $0) } ?? false }
        guard case .pointer(_, let x, let y) = event, let rect = currentSourceRect(), !rect.isNull else {
            return CGDisplayIsAsleep(CGMainDisplayID()) != 0
        }
        var display = CGDirectDisplayID(0)
        var count: UInt32 = 0
        let point = InputLanding.point(x: x, y: y, in: rect, displayScale: nil)
        guard CGGetDisplaysWithPoint(point, 1, &display, &count) == .success, count == 1 else {
            return CGDisplayIsAsleep(CGMainDisplayID()) != 0
        }
        return CGDisplayIsAsleep(display) != 0
    }

    /// Parameter sets went out at `time` (the encoder's callback, hopped here). A stream's first, and
    /// any that differ from the last, are a new frame size for the devices, which move their own
    /// pointer to its middle as they arrive (DisplayWake.recentre).
    private func parameterSetsSent(_ sets: Data, at time: CFAbsoluteTime) {
        guard sets != lastParameterSets else { return }
        lastParameterSets = sets
        displayWake.streamChanged(at: time)
    }

    // MARK: A locked Mac (LockPolicy; docs/locked-mac-plan.md)
    //
    // While this Mac's screen is locked, or another user, the login window or nobody is on its console,
    // the devices see none of it: a placeholder (a black still, no capture) streams in place of the
    // Desktop, and nothing else of the Mac goes out; a paired device types at a locked screen, nobody at
    // a Mac off console. SessionLock reads the witnesses on its own queue and sets the gate the moment
    // one says locked: the server withholds by it from then on, and every decision here reads it then
    // (`lockReading`). `lockChanged` follows each change: what the devices are shown, and the stream.
    // Unlocked, nothing here prints or changes anything.

    /// The gate's reading now (SessionLock's, set on its own queue).
    private var lockReading: LockPolicy.Reading { lockGate.reading }
    /// What the lock lets the devices see and do now: the gate's reading with the off-console view, the Mac's
    /// switch Show this account while another user is on the screen (LockPolicy.allowed; docs/off-console-plan.md).
    private var lockAllowed: LockPolicy.Allowed { lockGate.allowed }

    /// The gate changed (SessionLock.onChange, hopped here): what the devices are shown follows the reading
    /// as it is now, once per change however many came meanwhile. SessionLock printed its line already.
    /// Locked: the window list without windows, no thumbnail, icon or installed app, no menus' app, no
    /// sound, the clipboard paused, no pointer or cursor shape, and the placeholder in place of what
    /// streamed (`enforceLock`), whose window is remembered; unlocked (after the settle), the catalog
    /// looked at again and what streamed back (`afterUnlock`).
    private func lockChanged(_ change: LockPolicy.Change? = nil) async {
        // A lock Sill asked for (Lock this Mac when the last device leaves) is confirmed by the reading's change.
        privacy.readingChanged()
        // A lock, the device's unlock, or the Mac's own unlock (taken back). The curtain stays under the lock screen.
        // Accepted Screen Sign-In input is the device's witness only when it is still this attempt. Opening the relay
        // and accepting the account leave the local takeback.
        noteScopedScreenSignInUnlock()
        darken.readingChanged()
        let now = lockReading
        guard lockGate.established else { return }
        // A device's microphone is refused at any lock (LockPolicy); the receiver hears every reading.
        microphone?.setUnlocked(now == .unlocked)
        if scopedWindowMode {
            screenSignInLockChanged(now)
            catalog.locked = now.locked
            // A screen lock ends every grant and picker offer. A paired connection can wait for the
            // same user to unlock. If the console went away, its previous recipient is cut off.
            if now.locked || change?.to.locked == true {
                if let owner = viewerModeOwner {
                    if now == .offConsole || change?.to == .offConsole { connections[owner]?.cancel() }
                    else if viewerModes[owner]?.selected?.mode == .mirror { scopedLockedRecipient = connections[owner] }
                }
                resetViewerModes()
                stopVirtualDesktop(reason: now == .offConsole || change?.to == .offConsole ? .offConsole : .lock)
                fileTransfer.macLocked()
                fileReceiver.interrupt()
                detachMacTerminals(reason: .locked)
                let keepRecipient = now != .offConsole && change?.to != .offConsole
                if !keepRecipient { closeScopedLockedRecipient() }
                cancelBackgroundHold()
                stopScopedShare(reason: "lock", windowSwitch: false, preserveOnScreenLock: keepRecipient)
                cancelPicker(resetForLock: true)
            } else {
                republishPickers()
            }
            if !now.locked { scopedLockedRecipient = nil }
            return
        }
        let was = lockActedOn, wasView = lockActedView
        let view = lockGate.offConsoleView
        lockActedOn = now
        lockActedView = view
        // Changes coalesce (a lock and an unlock both before this ran): it acts on the reading as it is,
        // and also when nothing changed but what streams or was listed does not fit it: a select that
        // finished while the gate read locked (the placeholder) or unlocked (a window, the display) in
        // between, or a locked list sent meanwhile (LockPolicy.reconciles).
        let streams: LockPolicy.Streams = placeholderStreams ? .placeholder : Self.isWindow(active) ? .window
            : active == .desktop ? .display : .nothing
        guard now != was || view != wasView
              || LockPolicy.reconciles(now, streams: streams, lockedListSent: lockedListSent, offConsoleView: view) else {
            // A coalesced lock still expires a negotiated upload grant. Publish its replacement
            // even when the rest of the whole-Mac catalog is already correct.
            if change?.to.locked == true, now == .unlocked {
                for hello in fileSendHellos.values where hello.bindsGrant { sendFilesList(hello.connection) }
            }
            return
        }
        let allowed = LockPolicy.allowed(now, offConsoleView: view)
        let catalogWithheld = catalog.locked
        catalog.locked = !allowed.windows
        // Locked, or another user on the screen: the Desktop's one stop is the main display, whose lock
        // screen takes the password (DesktopDisplays); the stop a device chose comes back after the unlock.
        // A Desktop on another display moves now (`followDesktopStop`, from the catalog's change).
        catalog.mainOnly = now.locked
        status.update { $0.offConsoleView = view }      // the card's subtitle
        clipboard.setLocked(!allowed.clipboard)
        cursorShapes.running = active != .none && allowed.pointer
        pointer.setGeometry(pointerGeometry(), fps: fps)     // nothing of the pointer read while locked
        if now.locked {
            fileTransfer.macLocked()
            fileReceiver.interrupt()
            pendingLaunch = nil              // a launch asked for before the lock picks nothing now
            injector.stopRepeating()         // a held key repeats no more
        }
        menuTargetChanged()                  // no app's menus while locked, the source's again after
        audioFollow()                        // and no sound
        broadcastList()                      // the windows go now; they come back once looked at
        // The off-console view began after a lock (the switch on while off console, or the console's witness
        // after a note): what the lock withheld of the icons and the installed apps goes now; the catalog takes
        // every thumbnail again by itself.
        if now.locked, catalogWithheld, !catalog.locked { sendWithheldAppsAndIcons() }
        if now.locked {
            restore.lockBegan(active: active)    // a window streaming now is what comes back
            await enforceLock()
        } else if was != nil || catalog.clientCount > 0 {
            await afterUnlock()
        }
    }

    /// Locked: no picture of this Mac streams. A window gives way (it goes home: the stage's way on the
    /// virtual display, WindowRestore's in regular mode), and so does the display unless it may stream at
    /// this reading (`LockPolicy.lockScreenStreams`), to the placeholder: `select`'s Desktop makes it while
    /// locked, and its keyframe replaces every device's last picture, older devices' too. With a device
    /// connected and nothing streaming, the placeholder too. A switch under way calls this again at its end.
    private func enforceLock() async {
        // With no device left, the client count's own select(.none) stops the stream instead.
        guard lockReading.locked, !switching, catalog.clientCount > 0 else { return }
        let allowed = lockAllowed
        // The off-console view (docs/off-console-plan.md): a window streams on, never from Sill's virtual display,
        // which would join the other user's displays: a staged one is restarted where it is (`select`).
        if Self.isWindow(active), allowed.windows {
            if virtualDisplay, stage.isStaged, !allowed.virtualDisplay { await select(active) }
            return
        }
        // The Desktop already as this reading has it (the placeholder, or the display where it may stream:
        // a locked screen with `LockPolicy.lockScreenStreams`); else the Desktop again, so another user
        // taking the console turns the display into the placeholder, and this session back on it, locked,
        // turns the placeholder into the lock screen.
        // The display only on the main display (DesktopDisplays: `mainOnly`), whatever stop was chosen.
        if active == .desktop, placeholderStreams != allowed.display, placeholderStreams || desktopOnItsStop { return }
        await select(.desktop)
    }

    /// The Desktop's capture runs on the stop the catalog shows (a test host's test pattern without
    /// SILL_TEST_DISPLAYS has none, and is on it).
    private var desktopOnItsStop: Bool {
        if synthetic, catalog.testDisplays == nil { return true }
        return desktopStreamDisplay == catalog.desktopDisplayID
    }

    /// A switch to a window found this Mac locked just before the window would be staged or its pipeline
    /// started: no frame of the window goes out, no virtual display is made. Nothing streams for a moment,
    /// the window goes home (the stage's way here, WindowRestore's in `select`'s defer), the placeholder
    /// follows at once, and the window is what comes back after the unlock (unless no device is left, as
    /// `LockPolicy.Restore.devicesLeft` says). The caller returns from `select`.
    private func lockedMidSwitch(_ source: StreamSource) async {
        if catalog.clientCount > 0 { _ = restore.select(source, active: active, pick: false, reading: lockReading) }
        if virtualDisplay { await stage.releaseHome() }
        active = .none
        placeholderStreams = false
        broadcastList()
        Task { @MainActor in
            guard self.catalog.clientCount > 0 else { return }   // nobody left to stream the placeholder to
            await self.select(.desktop)
        }
    }

    /// Unlocked (SessionLock's settle over): the catalog looked at afresh; the icons and the installed apps
    /// a locked Mac withheld, and the window list, to every device (the thumbnails follow: the catalog takes
    /// every one again); then, in place of the placeholder, the window that streamed at the lock, picked
    /// again as a restart is (nothing comes forward on the Mac), if it is still listed, else the Desktop.
    /// Nothing when something else was picked since. A switch under way is waited for.
    private func afterUnlock() async {
        guard catalog.clientCount > 0 else { return }
        await catalog.refreshWindows()
        let deadline = CFAbsoluteTimeGetCurrent() + 2
        while switching, CFAbsoluteTimeGetCurrent() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        guard !lockReading.locked, !shuttingDown else { return }
        guard !switching else {
            // Still switching after 2 s: look again in a moment, the placeholder must not outlast the lock.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(200))
                await self.afterUnlock()
            }
            return
        }
        sendWithheldAppsAndIcons()
        broadcastList()
        if let next = restore.afterUnlock(listed: catalog.infos.map(\.id), active: active, placeholder: placeholderStreams,
                                          devices: catalog.clientCount, reading: lockReading) {
            await select(next)
        }
    }

    /// The icons and the installed apps a locked Mac withheld: all of them to a device that connected while
    /// it was locked, and to the others what came while it was (WindowCatalog.takeWithheld).
    private func sendWithheldAppsAndIcons() {
        let withheld = catalog.takeWithheld()
        let now = Date().timeIntervalSince1970
        let apps = StreamMessage(kind: .appList, timestamp: now, isKeyframe: false, payload: Wire.encode(catalog.installedApps))
        func icon(_ i: (bundleID: String, png: Data)) -> StreamMessage {
            StreamMessage(kind: .appIcon, timestamp: now, isKeyframe: false, payload: ImageBlob.encodeIcon(bundleID: i.bundleID, png: i.png))
        }
        var messages: [(NWConnection, StreamMessage)] = []
        for (id, connection) in connections {
            if appsAndIconsSent.insert(id).inserted {
                messages += catalog.allIcons.map { (connection, icon($0)) } + [(connection, apps)]
            } else {
                messages += withheld.icons.map { (connection, icon($0)) }
                if withheld.apps { messages.append((connection, apps)) }
            }
        }
        if !messages.isEmpty { server.send(each: messages) }
    }

    /// What the lock makes of a device's message at `reading` (LockPolicy.decide). Unlocked, nothing is
    /// decoded or looked up; locked, whether the session is paired is (input comes up to 120 times a
    /// second, and only while locked does it matter).
    private func lockDecision(_ message: StreamMessage, input: InputEvent?, from id: ObjectIdentifier,
                              arrived: LockPolicy.Reading) -> LockPolicy.Decision {
        let now = lockReading
        guard arrived.locked || now.locked else { return .take }
        let request: LockPolicy.Request
        switch message.kind {
        case .input:
            guard let input else { return .take }    // one that does not decode is dropped below
            request = .input(letsGo: injector.releasesWhatItHolds(input, from: id))
        case .selectSource:
            request = .pick(Wire.decode(StreamSource.self, from: message.payload) ?? .none)
        case .nextDisplay:
            request = .nextDisplay
        case .launchApp:
            request = .launch
        case .windowCommand:
            request = .windowCommand
        case .fetchMenu:
            request = Wire.decode(FetchMenu.self, from: message.payload)?.id == nil ? .menuSubscription : .menuRequest
        case .pressMenuItem:
            request = .menuRequest
        case .gesture:
            request = .gesture
        case .clipboard:
            request = Wire.decode(Clipboard.self, from: message.payload)?.text != nil ? .clipboardText : .clipboardSubscription
        default:
            return .take
        }
        // At the reading as it arrived and now, the off-console view as it is now: the stricter answer.
        return LockPolicy.decide(request, arrived: arrived, now: now, paired: sessionPaired(id), offConsoleView: lockGate.offConsoleView)
    }

    /// A request the lock refused: counted, a line a minute at most for its kind (the first at once), and
    /// a menu's fetch or choice answered at once with the menus' note, so the device waits for nothing.
    /// A pick, a launch, a window's buttons and a gesture are quiet on the device: its list is empty.
    private func refusedWhileLocked(_ why: LockPolicy.Refusal, _ message: StreamMessage, from connection: NWConnection) {
        Stats.shared.bump(why == .input ? "in.locked" : "lock.refused")
        lockRefusals[why]?.count(why.rawValue)
        switch message.kind {
        case .fetchMenu:
            if let r = Wire.decode(FetchMenu.self, from: message.payload) { menus.refuse(r, from: connection, note: LockPolicy.menuNote) }
        case .pressMenuItem:
            if let r = Wire.decode(PressMenuItem.self, from: message.payload) { menus.refuse(r, from: connection, note: LockPolicy.menuNote) }
        default:
            break
        }
    }

    private static func isWindow(_ source: StreamSource) -> Bool {
        if case .window = source { return true }
        return false
    }

    // MARK: Where input lands

    /// The active source's rectangle on screen, in CG global points (top-left origin), which is
    /// what the injector maps the client's fractions onto. Nil when nothing is streaming, so
    /// input that arrives between sources is dropped rather than poked at the wrong window.
    private func currentSourceRect() -> CGRect? {
        switch active {
        case .none:
            return nil
        case .desktop:
            // The test pattern with the TEST ONLY scripted pointer: its own space, where a test
            // client's input moves that pointer (a synthetic host posts nothing). Under SILL_TEST_DISPLAYS
            // the shown stop's own space instead, so the dry run's log shows where input lands on each.
            if synthetic, pointer.hasTestPointer, catalog.testDisplays == nil { return Self.testPatternRect }
            return desktopFrame
        case .window(let id):
            if virtualDesktopGrant != nil, virtualDesktopHost.grantLive, virtualDesktopWindow.id == id {
                if synthetic { return virtualDesktopHost.captureRect }
                return Self.liveBounds(of: id)
            }
            // On the virtual display the video is the captured crop, not the whole window: an app
            // that took a larger size than asked overhangs the display and the overhang is not shown.
            if fallbackOwner(for: id) != nil { return Self.liveBounds(of: id) }
            if virtualDisplay, stage.isStaged, let onScreen = stage.captureRectOnScreen { return onScreen }
            // The catalog only refreshes every 2 s, so ask the window server for live bounds —
            // but cache them briefly, or a 120 Hz Pencil drag hits it on every single event.
            let now = CFAbsoluteTimeGetCurrent()
            if let cached = rectCache, cached.id == id, now - cached.at < 0.1 { return cached.rect }
            guard let rect = Self.liveBounds(of: id) ?? catalog.window(id: id)?.frame else { return nil }
            rectCache = (id, rect, now)
            return rect
        }
    }

    /// The Desktop's rectangle: the stop its capture runs on (DesktopDisplays.landing), else the
    /// catalog's display (a test host's stop under SILL_TEST_DISPLAYS).
    private var desktopFrame: CGRect? {
        DesktopDisplays.landing(streaming: desktopStreamDisplay, among: catalog.desktopCandidates)
            ?? (catalog.testDisplays != nil ? catalog.desktopStop?.frame : catalog.display?.frame)
    }

    private static func liveBounds(of id: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let bounds = list.first?[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: bounds as CFDictionary)
    }

    private static func displayID(containing frame: CGRect) -> CGDirectDisplayID {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return CGMainDisplayID() }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return CGMainDisplayID() }
        let point = CGPoint(x: frame.midX, y: frame.midY)
        return ids.prefix(Int(count)).first { CGDisplayBounds($0).contains(point) } ?? CGMainDisplayID()
    }

    // MARK: The Mac cursor
    //
    // The video never carries the Mac cursor. The client draws the pointer where its trackpad or
    // Pencil says it is (no round trip), and `cursorShapes` streams the Mac's current cursor image
    // so that pointer takes the right shape. Toggling `showsCursor` on a running SCStream with
    // `updateConfiguration` wedged the capture on macOS 27, so it is fixed at start.
    //
    // While the Mac (its own mouse or trackpad), or another device, moves the pointer, the devices
    // draw it from where the host says it is (kind 26: `pointer`, StreamServer), in the same shape.

    /// What the Mac's pointer is judged against (docs/pointer-visibility-plan.md §4.7): the streamed
    /// source's rectangle in global points, the injector's own (`currentSourceRect`). The Desktop:
    /// its display. A window on the virtual display: the crop, or the full-screen band. A window in
    /// regular mode: its live bounds, which the watch re-reads, and it must be on screen. A
    /// synthetic host has one only for the test pattern under the TEST ONLY scripted pointer, so it
    /// never reads the real pointer (a real window picked there included).
    private func pointerGeometry() -> PointerWatch.Geometry? {
        // A locked Mac's pointer is never read (LockPolicy): off console it is the console's, another user's.
        guard lockAllowed.pointer else { return nil }
        switch active {
        case .none:
            return nil
        case .desktop:
            if synthetic { return pointer.hasTestPointer ? .rect(Self.testPatternRect) : nil }
            return desktopFrame.map { .rect($0) }
        case .window(let id):
            guard !synthetic else { return nil }
            if virtualDisplay, stage.isStaged, let onScreen = stage.captureRectOnScreen { return .rect(onScreen) }
            return currentSourceRect().map { .window(id, $0) }
        }
    }

    // MARK: Fitting the window to the client

    /// Resizes the streamed window to the client's panel at its text scale, if one is set and the
    /// window is not already there. Returns the size the window actually took, or nil if nothing
    /// changed. Mac points throughout: the panel in device points divided by the scale (device
    /// points per Mac point). Scale nil means leave the window alone, and so is a window in full
    /// screen (WindowRestore.fit). Every resize the app took, or left unanswered (a busy app may take
    /// it later), is a fit for `fits`: the window goes back to its own frame when it stops streaming
    /// (`restoreFits`, issue #57). None once the host is shutting down: nothing would put it back.
    private func fitToViewport(_ window: SCWindow, exactOwner: VirtualStage.StageOwner? = nil) -> CGSize? {
        guard !shuttingDown, let v = viewport, let textScale = v.scale, textScale > 0, v.width > 0, v.height > 0 else { return nil }
        let target = CGSize(width: (v.width / textScale).rounded(), height: (v.height / textScale).rounded())
        let current = Self.liveBounds(of: window.windowID)?.size ?? window.frame.size
        if abs(current.width - target.width) <= 2, abs(current.height - target.height) <= 2 { return nil }
        let result: WindowSizer.Fit?
        if let exactOwner {
            guard let element = exactStageFallbackElement(for: window, owner: exactOwner) else { return nil }
            result = sizer.fit(element, of: window, to: target, exactIdentity: true, allowsRestore: { [weak self] in
                self?.exactStageFallbackElement(for: window, owner: exactOwner).map { CFEqual($0, element) } == true
            })
        } else {
            result = sizer.resize(window: window, to: target)
        }
        guard let fit = result else { return nil }
        fits.fitted(window.windowID, handle: fit.placement, before: fit.before, after: fit.after, asked: target)
        let actual = fit.after.size
        // Asked again for a size the app already refused (its minimum): nothing moved.
        guard abs(actual.width - current.width) >= 1 || abs(actual.height - current.height) >= 1 else { return nil }
        Stats.shared.bump("win.resized")
        // ViewportBounds.whole prints as Int() did, without its trap (finding 4: 1e300 points got here).
        print("Resized \(window.owningApplication?.applicationName ?? "?") to \(ViewportBounds.whole(actual)) pt "
              + "(asked \(ViewportBounds.whole(target)) for a \(ViewportBounds.whole(CGSize(width: v.width, height: v.height))) panel at \(textScale)×)")
        return actual
    }

    /// A device's viewport refused (ViewportBounds; `why` its words, or that it does not decode):
    /// counted (`vp.refused` in the stats line) and said in a line that names the device, at once and
    /// then at most once a second per connection, so a device that sends nothing else costs a line a
    /// second, not one per message.
    private func refuseViewport(_ why: String, from connection: NWConnection) {
        Stats.shared.bump("vp.refused")
        let id = ObjectIdentifier(connection)
        let now = CFAbsoluteTimeGetCurrent()
        if let last = viewportRefusedLineAt[id], now >= last, now - last < 1 { return }
        viewportRefusedLineAt[id] = now
        print("Viewport from \(deviceName(connection)) refused: \(why)")
    }

    /// A new viewport while a window streams. The encoder is fixed to the old size, but the
    /// catalog's resize check (`windowsChanged`) already restarts the pipeline when the window's
    /// size changes; refreshing now just saves waiting up to two seconds for its next poll.
    /// The desktop and nothing-streaming ignore viewports.
    private func applyViewportToActiveWindow() async {
        // A different rate (a ProMotion device joined, Low Power Mode toggled) needs a new capture
        // interval and encoder session: one restart, whatever the source.
        if active != .none, streamRate(for: active) != fps { await select(active); return }
        if virtualDisplay, stage.isStaged, case .window(let id) = active {
            // One restart: prepare re-places the window on the same display (the display is only
            // recreated if the envelope grew). The client's identical re-send after a switch is a
            // no-op through the 2 pt compare.
            var found = catalog.window(id: id)
            if found == nil { found = await catalog.resolveWindow(id: id) }
            // The lookup may have suspended for up to 3 s with `switching` clear, so another
            // select can have run to completion meanwhile: only restart if `id` is still active.
            guard let w = found, case .window(let now) = active, now == id else { return }
            let want = wantedStage(for: w)
            if stage.matches(windowID: id, size: want.size) { return }
            await select(.window(id))
            return
        }
        // A locked Mac sizes no window (LockPolicy): the one streaming at the lock gives way to the placeholder.
        // Nor does the off-console view (Accessibility acts in a session nobody at the device can use).
        guard case .window(let id) = active, lockAllowed.actsOnWindows else { return }
        if let fallback = exactStageFallback, fallback.window == id {
            guard exactFallbackPublished(fallback) else { return }
            if fitToViewport(fallback.resolvedWindow, exactOwner: fallback.owner) != nil { await catalog.refreshWindows() }
        } else if let w = catalog.window(id: id), fitToViewport(w) != nil {
            await catalog.refreshWindows()
        }
    }

    /// `--virtual-display`: how big the window should be on the virtual display and how big the
    /// display must be, from the last viewport (or the window's own size before any arrived).
    private func wantedStage(for w: SCWindow) -> (size: CGSize, envelope: CGSize) {
        let own = Self.liveBounds(of: w.windowID)?.size ?? w.frame.size
        let size = VirtualStage.windowSize(for: viewport, own: own)
        // The envelope also covers the window's current size: an app's minimum is never larger
        // than what it shows now, so the "insists on a larger size, grow the display" recreate
        // (seen twice per rotation for Chrome and Claude) does not happen.
        var env = VirtualStage.envelope(for: viewport, windowSize: size)
        // Not while the window is full screen: its frame is the whole display, and growing the
        // envelope to it would recreate the display under the full-screen Space.
        if !(stage.isStaged && stage.windowStillFullScreen) {
            env = CGSize(width: max(env.width, own.width), height: max(env.height, own.height))
        }
        return (size, env)
    }

    // MARK: Source switching

    /// A pick from a device's switcher, and one that waited out a restart (select's defer): one
    /// rule for both, so a queued pick is not lost to a select that starts before its Task runs.
    /// While the active source restarts (a settings change, a resize, a rate change, the encoder
    /// fallback, a lost display), the pick waits for it and runs once it is done: the newest
    /// wins, and a pick of the source being restarted needs nothing. During a switch to another
    /// source it is dropped, as before this rule existed: the device's automatic Desktop request
    /// can land then and must not override the user's pick.
    ///
    /// The host cannot tell that request from a Desktop tap. The device holds it back when the
    /// user has picked since the watched window closed (StreamClient's window list); an older
    /// device, or a pick made before the device heard of the close, can still let it land during
    /// a restart that follows the user's pick, and then it is queued like the user's own.
    private func handlePick(_ source: StreamSource) async {
        if switching {
            if let r = restartOf, source != r { pickArrivedWhileSwitching = source }
            return
        }
        // A pick of a window the catalog lists is the person's choice of it as it shows now: a tab switch
        // still held for it (owed while it streamed, its follow held back by a switch in flight) is not
        // followed after the pick (#368's review). One the catalog no longer lists (hidden behind another
        // tab since the device's list) keeps it, and the stream follows to the tab that shows.
        if case .window(let id) = source, catalog.window(id: id) != nil { catalog.tabSwaps[id] = nil }
        await select(source, bringForward: true)
    }

    /// Streams `source` in place of whatever streams now. Also how the host restarts the current
    /// source (a resize, a rate change, the encoder fallback, a lost virtual display).
    /// `bringForward` marks a pick instead: the device's switcher, the command line, an app
    /// launched from the device. In regular mode a picked window comes forward on the Mac, and a
    /// pick that falls back from the virtual display to the real window counts as regular mode;
    /// restarts leave Mac focus where it is, and so does staging a window on the virtual display.
    /// One exception: a staged window that comes home because the virtual display was turned off
    /// comes forward too, whichever select commits that change (see `cameHome`).
    ///
    /// While this Mac is locked no picture of it streams (LockPolicy, docs/locked-mac-plan.md): a window
    /// asked for here (a restart, a launched app's first window, a pick queued before the lock) becomes the
    /// Desktop and is what comes back after the unlock; with the Desktop streaming already, nothing
    /// happens; the Desktop itself is the placeholder, a black still with no capture. A device's own pick
    /// of a window never gets here while locked (`handle` refuses it). The gate is read again after each
    /// await that could let a lock in: before a window is staged and before any capture starts. Unlocked,
    /// a pick forgets the window that would have come back.
    func select(_ source: StreamSource, bringForward: Bool = false, refreshingStageCapture: Bool = false) async {
        if scopedWindowMode {
            if source == .none { stopScopedShare(reason: "source.none", windowSwitch: false) }
            return
        }
        guard !switching, !shuttingDown else { return }
        var source = source
        switch restore.select(source, active: active, pick: bringForward, reading: lockReading, offConsoleView: lockGate.offConsoleView) {
        case .proceed: break
        case .desktop: source = .desktop
        case .stay: return
        }
        switching = true
        switchingToWindow = Self.isWindow(source)
        var changesStageCapture = stageInputFenced || exactStageFallback != nil || stage.isStaged
        if changesStageCapture {
            stageActionFence.withLock { $0.begin() }
            menuTargetChanged()
        }
        injector.retireCaptureInput()
        let starting = active == .none && source != .none
        // A pick can take longer to start capture than the idle catalog grace.
        if starting { server.setStreaming(true) }
        if source != active { missingPolls = 0 }    // a window's looks off the list are its own
        restartOf = (source == active && source != .none) ? source : nil
        defer {
            switching = false
            switchingToWindow = false
            restartOf = nil
            if changesStageCapture {
                stageActionFence.withLock { $0.finish() }
                menuTargetChanged()
            }
            var pick = pickArrivedWhileSwitching
            pickArrivedWhileSwitching = nil
            // Requests that arrived mid-switch, applied now that `switching` is clear again (every
            // return path, including the early ones). A last client leaving wins over a viewport
            // and over a queued pick: there is nobody left to fit the window to or stream to.
            if deselectWhenSettled {
                deselectWhenSettled = false
                if catalog.clientCount == 0, active != .none {
                    viewportArrivedWhileSwitching = false
                    Task { @MainActor in await self.select(.none) }
                }
            }
            if catalog.clientCount == 0 { pick = nil }
            if let pick, pick != active {
                // The pick's own select fits the latest viewport. Run after it has started, the
                // viewport tail would resize the old window, which `active` still names mid-switch.
                viewportArrivedWhileSwitching = false
                // Through the handler's rule again, not straight to `select`: another restart can
                // start before this Task runs (a viewport's new rate, an encoder hang, a lost
                // display), and `select` would drop the pick; the rule queues it behind that one.
                Task { @MainActor in await self.handlePick(pick) }
            } else if viewportArrivedWhileSwitching {
                viewportArrivedWhileSwitching = false
                Task { @MainActor in await self.applyViewportToActiveWindow() }
            }
            // Settings, or a flip between the home and the away quality, that came in meanwhile; a
            // no-op when the pick's select commits them first.
            if pendingConfig != nil || (awayWanted != awayRunning && flipWait == nil) { Task { @MainActor in await self.applyPending() } }
            // A stream that did not start (its window gone, capture refused): nothing streams, so
            // the links have nothing to be judged at, and a window sized for it goes back.
            if active == .none {
                exactOrdinaryStage = nil
                exactStageFallback = nil
                if starting { server.setStreaming(false) }
                judgeLinks(nil)
                restoreFits(keeping: nil)
            }
            // Locked while this switch was under way, and what started is a picture of the Mac (a window,
            // the display): the placeholder now (LockPolicy). The gate withheld its frames meanwhile.
            // The off-console view: the placeholder that started meanwhile gives way to this session's picture.
            if lockReading.locked, active != .none, !placeholderStreams || lockGate.offConsoleView { Task { @MainActor in await self.enforceLock() } }
        }

        await capture.stop()
        await syntheticCapture.stop()
        await stillCapture.stop()
        // Every queue drained: let the old encoder go.
        capture.onFrame = nil; capture.onAttachedFrame = nil; syntheticCapture.onFrame = nil; stillCapture.onFrame = nil
        placeholderStreams = false
        rectCache = nil
        // Input held for the old source must not replay into the new one, but what acts on the whole
        // Mac still goes, in order: a gesture's chord held behind it, and the up of a key or a button
        // the Mac has down (DroppedInput: a modifier left down makes the next click a ⌘-click, a
        // button every move a drag), a button's where the pointer is (`.null`), not where the old
        // source would have put it. A departure cleans up its remaining input in queue order.
        // A device the Mac no longer serves, or one that left meanwhile, gets only the up of what it
        // holds down itself (RevokedInput), and none of its gestures; so does an unpaired one while this
        // Mac is locked, and nobody's gesture goes then (LockPolicy).
        let dropped = heldInput
        heldInput = []; holdUntil = 0
        for item in dropped {
            switch item {
            case .input(let event, _, let device, let grant, _, _, _):
                if grant == nil, Self.isPointerUp(event) {
                    // Screen lock invalidates handoff even for paired routes.
                    if gone(device) || lockReading.locked {
                        settleRestrictedPointerUp(event, from: device)
                    } else {
                        // Ownership still has to match if a lock change invalidates the successor.
                        applyStagePointerUp(event, in: .null, from: device)
                    }
                    continue
                }
                if grant == nil, stageInputFenced, Self.interactionProbePosition(event, allScrollPhases: true) != nil {
                    refuseStagePointer(event, from: device)
                    continue
                }
                if (gone(device) || lockedOut(device)) ? injector.releasesWhatItHolds(event, from: device) : injector.isUpOfSomethingDown(event) {
                    injector.apply(event, in: .null, from: device)
                }
            case .chord(let keyCode, let flags, let device):
                if gone(device) { Stats.shared.bump("in.revoked"); continue }
                if !lockAllowed.gestures { Stats.shared.bump("in.locked"); continue }
                injector.chord(keyCode: keyCode, flags: flags)
            case .departure(let departure):
                finishDepartedInput(departure)
            case .release(let event, let device):
                if injector.releasesWhatItHolds(event, from: device) { injector.apply(event, in: .null, from: device) }
            case .refusedStagePointer(let event, let device):
                refuseStagePointer(event, from: device)
            }
        }
        leftWhileHeld.removeAll()
        injector.stopRepeating()            // nor does a held key repeat into the next source (KeyRepeat)
        encoder = nil                  // deinit invalidates the VT session
        server.resetForNewStream()          // every client waits for the next parameter sets + keyframe
        lastParameterSets = nil             // and the new stream's first go out as a new frame (DisplayWake)
        // New settings take effect here, between pipelines, before the rate, the scale and the
        // stage are worked out for the next one.
        var leftStage = false
        // The virtual display turned off (from the Mac or a device) sends a staged window home, and
        // it comes forward the way a pick does in regular mode (Q3). Decided here, from the value
        // this commit takes, not by the caller: any select can take that change, a restart
        // included (a newer value replaces the one that started it during the awaits above), and
        // a restart raises nothing on its own.
        var cameHome = false
        if let first = pendingConfig {
            if config.virtualDisplay && !first.virtualDisplay {
                // The virtual display block below is skipped once the flag reads off: send the
                // window home now, and re-read the catalog so the .window lookup below gets its
                // home frame, not the staged one.
                cameHome = stage.isStaged
                await stage.leaveFullScreenIfNeeded(); await stage.releaseHome()
                if case .window = source { await catalog.refreshWindows() }
                leftStage = true
            }
            // The newest value: another may have arrived during those awaits.
            let next = pendingConfig ?? first
            pendingConfig = nil
            adopt(next, away: awayWanted)
        } else if awayWanted != awayRunning {
            // Home or away changed (a device joined or left): the pipeline takes the other pair.
            adopt(config, away: awayWanted)
        }
        if !changesStageCapture, stageInputFenced {
            changesStageCapture = true
            stageActionFence.withLock { $0.begin() }
            menuTargetChanged()
        }
        // The devices' panel rate (highest), or 60 before any has said; the Desktop's held to its stop's
        // refresh rate (the stop as the last look has it, the main display while locked: checked again once
        // the capture is built).
        catalog.mainOnly = lockReading.locked
        fps = streamRate(for: source)
        // The devices' links: judged afresh when the stream comes back at another quality or not at
        // all, kept through a restart that keeps it (a window picked, a rotation, a resize).
        judgeLinks(source == .none ? nil : LinkJudge.Quality(bitrate: bitrate, fps: fps, captureScale: Double(captureScale)))
        let comeForward = bringForward || cameHome

        if virtualDisplay {
            // The stage follows the selection. A different window sends the staged one home first
            // and keeps the display for the newcomer; the same window keeps its place (prepare then
            // skips the move); none or desktop puts the window back and removes the display.
            if case .window(let id) = source {
                if let staged = stage.placement, staged.windowID != id {
                    await stage.leaveFullScreenIfNeeded()
                    stage.releaseWindow()
                }
            } else {
                // The display goes once the window server shows the window home (StageRelease: as it went in the
                // same millisecond, macOS moved a window still committing its move to the main display, 2026-11-12).
                await stage.leaveFullScreenIfNeeded()
                await stage.releaseHome()
            }
        }
        // In regular mode, every window Sill sized but the one about to stream goes back to its own
        // frame (WindowRestore, issue #57): another window or the Desktop picked, `.none` when the
        // last device leaves or the stream stops. A restart of the same window keeps it fitted.
        if case .window(let next) = source { restoreFits(keeping: next) } else { restoreFits(keeping: nil) }
        // The catalog's look, before a capture is built from it (CatalogLook): after a spell with no
        // device it can be hours old and its display gone (the black screen of 2026-10-28), so it is
        // looked at again first. The Desktop reads its display after this and after its own await.
        // Locked, or another user on the screen: the Desktop's stop is the main display (DesktopDisplays),
        // before the look below is taken, so its line never takes the lock for a change of displays.
        catalog.mainOnly = lockReading.locked
        let lookBefore = (display: catalog.display?.displayID, age: catalog.lookAge)
        if source != .none, !(synthetic && source == .desktop) {
            await lookAgainIfStale()
            guard !shuttingDown else { active = .none; broadcastList(); return }
        }

        var filter: SCContentFilter?     // nil only for the synthetic test pattern
        var sourceRect: CGRect? = nil    // set only when the window streams from the virtual display
        var picked: SCWindow?            // the resolved window, for the fallback after a failed start
        var stageOwner: VirtualStage.StageOwner?
        var stageCaptureToken: UUID?
        var exactStageToken: UUID?
        var exactFallbackOwner: VirtualStage.StageOwner?
        // The source's display's own pixel scale (CaptureScale): its filter's, the virtual display's
        // for a staged window, none for the test pattern. The capture runs at the knob held to it.
        var displayScale: CGFloat? = nil
        var width = 0, height = 0
        var describe = ""
        var title = ""                   // for the app's menu: "Safari — Apple Developer", "Whole Desktop"
        var kind = HostStatusSnapshot.Stream.Kind.window
        // What the frames show, for the server's gate (LockPolicy.withheld): a window's, the display's
        // (or the test pattern's), or a locked Mac's placeholder.
        var picture = LockPolicy.Picture.window
        switch source {
        case .none:
            active = .none
            broadcastList()
            return
        case .window(let id):
            // The off-console view (docs/off-console-plan.md): never Sill's virtual display; a window staged there
            // goes home first (Sill's own staging undone) and streams where it is.
            if virtualDisplay, lockAllowed.windows, !lockAllowed.virtualDisplay, stage.isStaged {
                await stage.leaveFullScreenIfNeeded(); await stage.releaseHome(); await catalog.refreshWindows(); leftStage = true
            }
            // On the virtual display the window may have left the on-screen list; look it up fully.
            var found = catalog.window(id: id)
            if found == nil, virtualDisplay || leftStage { found = await catalog.resolveWindow(id: id) }
            if found == nil, let fallback = exactStageFallback, fallback.window == id { found = fallback.resolvedWindow }
            guard !shuttingDown else { active = .none; broadcastList(); return }
            guard let w = found else {
                if virtualDisplay { await stage.releaseHome() }
                active = .none; broadcastList(); return
            }
            // Locked during this switch's awaits: nothing of the window is staged, sized, raised or
            // captured (LockPolicy), but in the off-console view, which captures it where it is.
            if !lockAllowed.windows { await lockedMidSwitch(source); return }
            print("Selecting window \(w.windowID) \(w.owningApplication?.applicationName ?? "?") — \(w.title ?? "") frame \(w.frame) onScreen \(w.isOnScreen) active \(w.isActive)")
            picked = w
            listedFullScreen = WindowRestore.coversDisplay(w.frame, WindowSizer.displayFrames()) ? id : nil
            streamedPID = w.owningApplication.map { (window: id, pid: $0.processID) }
            title = Self.menuTitle(for: w)
            var size = w.frame.size
            exactFallbackOwner = fallbackOwner(for: id)
            if exactFallbackOwner == nil, virtualDisplay, lockAllowed.virtualDisplay, stage.disabledReason != nil,
               (active == source && exactStageInput) || stage.requiresExactOrdinaryPlacement(w) {
                guard let owner = try? stage.ordinaryOwner(of: w) else {
                    status.update { $0.lastStageFailure = VirtualStage.Failure.captureTargetLost.summary }
                    active = .none; broadcastList(); return
                }
                exactFallbackOwner = owner
            }
            if virtualDisplay, stage.disabledReason == nil, lockAllowed.virtualDisplay {
                let want = wantedStage(for: w)
                // A window Sill sized in regular mode (the virtual display turned on while it
                // streamed): the stage keeps the frame it would have gone back to as its way home.
                do {
                    let owner = try stage.ordinaryOwner(of: w)
                    stageOwner = owner
                    if let exactFallbackOwner, exactFallbackOwner != owner { throw VirtualStage.Failure.captureTargetLost }
                    if (active == source && exactStageInput) || stage.requiresExactOrdinaryPlacement(owner) {
                        exactFallbackOwner = owner
                    }
                    let exactFitPlacement = exactFallbackOwner.flatMap { proveFitForExactPlacement(w, owner: $0) }
                    let home = stageHome(for: id)
                    // Sill's own display is 2x: the knob, as before (CaptureScale.virtualDisplay).
                    let stageScale = CaptureScale.effective(knob: captureScale, displayScale: CaptureScale.virtualDisplay)
                    let prepared = try await stage.prepare(window: w, wanted: want.size, envelope: want.envelope, captureScale: stageScale,
                                                           refreshHz: fps, home: home, ordinaryOwner: owner,
                                                           ordinaryFitPlacement: exactFitPlacement,
                                                           refreshingStageCapture: refreshingStageCapture,
                                                           stillWanted: { !self.shuttingDown })
                    _ = fits.take(id)     // the stage puts it back from now on; a staging that failed keeps the record
                    guard !shuttingDown else { stage.release(); active = .none; broadcastList(); return }
                    stageCaptureToken = stage.acquisitionToken
                    exactStageToken = prepared.exactWindowList ? stageCaptureToken : nil
                    filter = prepared.filter
                    sourceRect = prepared.sourceRect
                    displayScale = CaptureScale.virtualDisplay
                    size = prepared.outputSize ?? prepared.sourceRect.size
                    describe = prepared.describe + (useSoftwareEncoder ? " (software encoder)" : "")
                    status.update { $0.lastStageFailure = nil }
                } catch {
                    guard !shuttingDown else { active = .none; broadcastList(); return }
                    let failure = error as? VirtualStage.Failure
                    if case .superseded? = failure { return }
                    let token = stage.acquisitionToken
                    // Locked while the window was being staged: no display was made (or it goes now), and
                    // nothing of the window streams in its place (LockPolicy).
                    if !lockAllowed.windows { await lockedMidSwitch(source); return }
                    if stage.fullScreen { await stage.leaveFullScreenIfNeeded() }
                    guard !shuttingDown else { active = .none; broadcastList(); return }
                    guard stage.acquisitionToken == token else { return }
                    await stage.releaseOwnedHome(display: nil, generation: nil, token: token)
                    guard !shuttingDown else { active = .none; broadcastList(); return }
                    guard stage.acquisitionToken == token else { return }
                    let why = failure?.summary ?? "\(error)"
                    if case .captureTargetLost? = failure {
                        status.update { $0.lastStageFailure = why }
                        active = .none; broadcastList(); return
                    }
                    // The cached SCWindow names the pick. The live window and its original launch
                    // must still agree before the fallback can activate, fit or capture it.
                    guard stageOwner?.ownsLiveWindow(w) == true else {
                        status.update { $0.lastStageFailure = VirtualStage.Failure.captureTargetLost.summary }
                        active = .none; broadcastList(); return
                    }
                    if let stageOwner, stage.requiresExactOrdinaryPlacement(stageOwner) { exactFallbackOwner = stageOwner }
                    print("Virtual display fallback for \(w.owningApplication?.applicationName ?? "?"): \(error). Streaming the real window instead.")
                    Stats.shared.bump("vd.fallback")
                    // For the menu: why this window streams in place, and whether the stage gave up
                    // for the run (it does after repeated display creation failures).
                    status.update {
                        $0.lastStageFailure = why
                        if let off = stage.disabledReason { $0.virtualDisplayProblem = off }
                    }
                }
            }
            if sourceRect == nil {
                // Locked while the stage tried (its awaits): nothing raised or sized either. The off-console view
                // captures the window where it is, and raises and sizes nothing (LockPolicy.Allowed.actsOnWindows).
                if !lockAllowed.windows { await lockedMidSwitch(source); return }
                let acts = lockAllowed.actsOnWindows
                if acts, let exactFallbackOwner {
                    guard exactFallbackOwner.ownsLiveWindow(w) else {
                        status.update { $0.lastStageFailure = VirtualStage.Failure.captureTargetLost.summary }
                        active = .none; broadcastList(); return
                    }
                    if fits.entries[id]?.handle.exactIdentity == false {
                        _ = proveFitForExactPlacement(w, owner: exactFallbackOwner)
                    }
                    size = Self.liveBounds(of: id)?.size ?? size
                }
                if virtualDisplay, !lockAllowed.virtualDisplay { status.update { $0.lastStageFailure = "another user is on the screen" } }
                // Today's path: capture the window where it is, at most at its display's own scale
                // (a window on a 1x display drawn at 1x into a 2x buffer filled its top-left quarter).
                let windowFilter = SCContentFilter(desktopIndependentWindow: w)
                filter = windowFilter
                displayScale = Self.displayScale(of: windowFilter)
                // Regular mode raises the picked window (2026-09-23, Noah: the Mac must show the
                // picked window). A covered window stops repainting, so it would stream frozen, and
                // keys go to the active app's key window. Done before capture starts, so the first
                // frames already show it uncovered. The virtual display's fallback lands here too.
                if comeForward, !shuttingDown, acts { activateAndRaise(window: w, exactOwner: exactFallbackOwner) }
                // Fit the window to the client's panel before capture starts, so the stream comes up
                // at the new size instead of restarting once the catalog notices. `w` is a snapshot
                // with the old frame; the window server has the new one.
                if acts, let resized = fitToViewport(w, exactOwner: exactFallbackOwner) {
                    size = Self.liveBounds(of: id)?.size ?? resized
                }
                describe = "\(w.owningApplication?.applicationName ?? "?") — \(w.title ?? "")\(useSoftwareEncoder ? " (software encoder)" : "")"
            }
            if sourceRect == nil {
                // The window as it is, drawn 1:1 at its display's scale: an odd side rounds up, one black
                // column or row past the window, never its pixels shrunk into one fewer (CaptureScale.windowPixels).
                let pixels = CaptureScale.windowSize(size, knob: captureScale, displayScale: displayScale)
                width = pixels.width; height = pixels.height
            } else {
                // A crop of Sill's virtual display, which ScreenCaptureKit scales to the buffer, as a display.
                let pixelScale = CaptureScale.effective(knob: captureScale, displayScale: displayScale)
                width = evenPixels(size.width * pixelScale); height = evenPixels(size.height * pixelScale)
            }
            // Staged on the virtual display, nothing is activated or raised on select: the window
            // cannot be covered there, and the AX moves that put it there touch no focus.
        case .desktop:
            if !lockAllowed.display {
                // A locked Mac's Desktop (LockPolicy): the placeholder, a black still and no capture.
                (width, height) = placeholderSize()
                picture = .placeholder
                describe = "a placeholder (this Mac is locked: nothing of it is captured)"
                title = "Locked"; kind = .desktop
            } else if synthetic, let stop = testStop() {
                // TEST ONLY (SILL_TEST_DISPLAYS): the test pattern at the shown stop's size and scale, with
                // its number and name drawn on it, its rate held to the stop's (`streamRate`).
                desktopStreamDisplay = stop.display.id
                let pixelScale = CaptureScale.effective(knob: captureScale, displayScale: stop.scale)
                width = evenPixels(stop.display.frame.width * pixelScale); height = evenPixels(stop.display.frame.height * pixelScale)
                describe = "a synthetic test pattern of \(stop.words)\(useSoftwareEncoder ? " (software encoder)" : "")"
                title = "Test Pattern"; kind = .testPattern
                picture = .display
                syntheticCapture.label = stop.words
                let rate = DesktopDisplays.rate(effectiveFPS, refreshHz: stop.display.refreshHz)
                if rate != fps {
                    fps = rate
                    judgeLinks(LinkJudge.Quality(bitrate: bitrate, fps: fps, captureScale: Double(captureScale)))
                }
            } else if synthetic {
                // A 1512×949-point test pattern: the same size as a typical streamed window, so the
                // encoder and the fallback see realistic load without Screen Recording.
                width = evenPixels(1512 * captureScale); height = evenPixels(949 * captureScale)
                describe = "a synthetic test pattern\(useSoftwareEncoder ? " (software encoder)" : "")"
                title = "Test Pattern"; kind = .testPattern
                picture = .display
            } else {
                // The display as the newest look has it, read after every await (`desktopCapture`).
                guard let plan = await desktopCapture() else {
                    noteDarkenTerminalRestoration(end: .initialCapture, shareRemains: false, replacing: false,
                                                 desktopStart: true)
                    broadcastList()
                    return
                }
                if let line = CatalogLook.desktopLine(was: lookBefore.display, now: plan.displayID, age: lookBefore.age) { print(line) }
                filter = plan.filter
                displayScale = plan.displayScale
                width = plan.width; height = plan.height
                describe = "the whole desktop\(useSoftwareEncoder ? " (software encoder)" : "")"
                title = "Whole Desktop"; kind = .desktop
                picture = .display
                // The stop's own refresh rate, now that its display is known (a look during the awaits can
                // have moved the Desktop to a stop of another rate): judged at the rate it runs.
                let rate = DesktopDisplays.rate(effectiveFPS, refreshHz: catalog.desktopCandidates.first { $0.id == plan.displayID }?.refreshHz)
                if rate != fps {
                    fps = rate
                    judgeLinks(LinkJudge.Quality(bitrate: bitrate, fps: fps, captureScale: Double(captureScale)))
                }
            }
        }

        // Locked while this switch was under way (the gate set during its awaits): no frame of a window
        // goes out (`lockedMidSwitch`), and the display gives way to the placeholder (LockPolicy).
        if case .window = source, !lockAllowed.windows { await lockedMidSwitch(source); return }
        if picture == .display, !lockAllowed.display {
            filter = nil; displayScale = nil
            (width, height) = placeholderSize()
            picture = .placeholder
            describe = "a placeholder (this Mac is locked: nothing of it is captured)"
            title = "Locked"; kind = .desktop
        }

        let exactFallback = exactFallbackOwner.flatMap { owner in picked.map { (window: $0, owner: owner) } }
        do {
            try await startPipeline(source: source, filter: filter, sourceRect: sourceRect, displayScale: displayScale,
                                    width: width, height: height, describe: describe, title: title, kind: kind, picture: picture,
                                    exactStageToken: exactStageToken,
                                    exactFallback: sourceRect == nil ? exactFallback : nil)
        } catch {
            guard !shuttingDown else { active = .none; broadcastList(); return }
            if let token = stageCaptureToken, let owner = stageOwner, let w = picked {
                guard stage.acquisitionToken == token else { return }
                // The display filter failed to start: send the window home and stream it there.
                await stage.releaseOwnedHome(display: nil, generation: nil, window: w.windowID, token: token)
                guard !shuttingDown else { active = .none; broadcastList(); return }
                guard stage.acquisitionToken == token else { return }
                if !lockAllowed.windows { await lockedMidSwitch(source); return }
                guard owner.ownsLiveWindow(w) else {
                    status.update { $0.lastStageFailure = VirtualStage.Failure.captureTargetLost.summary }
                    active = .none; broadcastList(); return
                }
                print("Capture on the virtual display failed: \(error); retrying with the real window.")
                status.update { $0.lastStageFailure = "capture on the display failed" }
                if exactStageToken != nil || stage.requiresExactOrdinaryPlacement(owner) { exactFallbackOwner = owner }
                if comeForward, lockAllowed.actsOnWindows { activateAndRaise(window: w, exactOwner: exactFallbackOwner) }
                let fallback = "\(w.owningApplication?.applicationName ?? "?") — \(w.title ?? "")\(useSoftwareEncoder ? " (software encoder)" : "")"
                let windowFilter = SCContentFilter(desktopIndependentWindow: w)
                let windowScale = Self.displayScale(of: windowFilter)
                let size = exactFallbackOwner == nil ? w.frame.size : (Self.liveBounds(of: w.windowID)?.size ?? w.frame.size)
                let pixels = CaptureScale.windowSize(size, knob: captureScale, displayScale: windowScale)
                do {
                    try await startPipeline(source: source, filter: windowFilter, sourceRect: nil, displayScale: windowScale,
                                            width: pixels.width, height: pixels.height,
                                            describe: fallback, title: title, kind: kind, picture: .window,
                                            exactFallback: exactFallbackOwner.map { (w, $0) })
                } catch {
                    print("Could not start streaming \(fallback): \(error)")
                    active = .none
                }
            } else if picture == .placeholder {
                // The placeholder's encoder refused (no capture to retry): nothing streams; the device asks
                // for the Desktop again.
                print("Could not start streaming \(describe): \(error)")
                active = .none
            } else if source == .desktop {
                // One more try, from a new look at the displays, with one line (CatalogLook.retryLine).
                await startDesktopAgain(after: error, describe: describe, title: title, kind: kind,
                                        testPattern: (width: width, height: height))
            } else {
                print("Could not start streaming \(describe): \(error)")
                if virtualDisplay { await stage.releaseHome() }   // nothing streams: never leave a window on the virtual display
                active = .none
            }
        }
        broadcastList()
        // Mid-switch requests (a viewport, the last client leaving) are applied by the defer.
    }

    /// Kind 47: the Desktop on the Mac's next stop (DesktopDisplays: the main display first, then each
    /// display to its right, wrapping round), worked out from a fresh look at the displays, then the Mac's
    /// pointer to its centre so the device's arrow shows at once. Ignored unless the Desktop streams, and
    /// mid-switch, so a second quick tap never skips a stop. A step whose stop does not stream goes back to
    /// the choice before it. A test host steps through its SILL_TEST_DISPLAYS and never moves the pointer.
    private func nextDesktopDisplay(askedBy who: String) async {
        guard active == .desktop, !switching else { return }
        // A fresh look at the displays before every step, whatever the last one's age: a display that went since (the
        // stage's, removed as the Desktop came back: "display 1 of 3" with two screens, 2026-11-12) is no stop.
        if !synthetic { await catalog.refreshWindows() }
        let previous = catalog.desktopDisplayUUID
        // Locked during that look (LockPolicy refused kind 47 only as it was read on arrival): no step.
        guard active == .desktop, !switching, !shuttingDown, !lockReading.locked,
              let next = catalog.chooseNextDesktopDisplay() else { return }
        let candidates = catalog.desktopCandidates
        let name = Self.displayName(next)
        print("Desktop: display \(DesktopDisplays.number(of: next.id, in: candidates) ?? 0) of \(candidates.count) (\(name)), asked by \(who).")
        Stats.shared.bump("desk.next")
        // The warp below can show the pointer on the black. Hide it again when this step returns.
        // A test host warps nothing; the renewal does nothing unless the pointer is already hidden.
        defer { darken.stepped() }
        await select(.desktop)
        guard !shuttingDown else { return }
        let streamed = active == .desktop
        catalog.chooseDesktopDisplay(DesktopDisplays.afterStep(stepped: next.uuid, previous: previous, streamed: streamed))
        if !streamed {
            // Its start and the one more try failed: the Desktop goes back to the stop it was on, rather
            // than staying black where the button can no longer step from.
            print("Desktop: \(name) did not stream; back to the display it was on.")
            await select(.desktop)
            return
        }
        // Never a test host's pointer (it posts nothing: the test pattern is not the screen), nor while
        // locked or off console (the console's pointer: the stage's `mayWarp`).
        guard !synthetic, catalog.desktopDisplayID == next.id, !lockReading.locked,
              let to = DesktopDisplays.pointerTarget(pointer: CGEvent(source: nil)?.location, on: next.frame) else { return }
        pointer.sillMoved()
        CGWarpMouseCursorPosition(to)
    }

    /// A stop's name for the log and the devices (NSScreen's, cleaned), else "display 3".
    private static func displayName(_ d: DesktopDisplays.Display) -> String {
        let name = SafeText.label(d.name ?? "", limit: 64)
        return name.isEmpty ? "display \(d.id)" : name
    }

    /// TEST ONLY (SILL_TEST_DISPLAYS, DesktopDisplaysHook): the stop a test host's Desktop shows, its scale
    /// and its words ("display 2 of 3 (DELL U2723QE)"); nil on every other host.
    private func testStop() -> (display: DesktopDisplays.Display, scale: CGFloat, words: String)? {
        guard synthetic, catalog.testDisplays != nil, let stop = catalog.desktopStop,
              let n = DesktopDisplays.number(of: stop.id, in: catalog.desktopCandidates) else { return nil }
        return (stop, testDisplayScales[stop.id] ?? 1, "display \(n) of \(catalog.desktopCandidates.count) (\(Self.displayName(stop)))")
    }

    /// The Desktop streams a display other than the stop the catalog shows now (a step, the stop
    /// unplugged or back, the main display changed, this Mac locked or unlocked: `mainOnly`): restart it
    /// there. Not the placeholder, which captures no display; not mid-switch, whose own end decides.
    private func followDesktopStop() async {
        guard active == .desktop, !switching, !shuttingDown, !placeholderStreams,
              synthetic ? catalog.testDisplays != nil : true,
              let streams = desktopStreamDisplay, streams != catalog.desktopDisplayID else { return }
        await select(.desktop)
    }

    /// The catalog's look, before a capture is built from it (CatalogLook): looked at once more when it
    /// is old (the first pick after a spell with no device), there was none, or its display is no
    /// longer among the active ones. Nil when the last look will do, else why it looked again. One
    /// ScreenCaptureKit call, about 50 ms; while a device keeps the catalog polling, a pick needs none.
    @discardableResult
    private func lookAgainIfStale() async -> CatalogLook.Why? {
        guard let why = CatalogLook.lookAgain(age: catalog.lookAge, display: catalog.display?.displayID,
                                              displaysNow: WindowCatalog.activeDisplayIDs(),
                                              pollInterval: CatalogLook.seconds(WindowCatalog.pollInterval)) else { return nil }
        await catalog.refreshWindows()
        return why
    }

    /// The Desktop's capture as the catalog's newest look has it: its display's filter, with Sill's
    /// own windows left out, the display's scale and the size. The display is read after this
    /// function's own await, so a look that landed meanwhile is the one used: on 2026-10-28 the filter
    /// was built on a display read before an await, which the look that landed during it had replaced
    /// (CatalogLook). Nil when the catalog has no display, or the host is quitting.
    private func desktopCapture() async -> (filter: SCContentFilter, displayID: UInt32, displayScale: CGFloat?, width: Int, height: Int)? {
        // Locked, or another user on the screen, the Desktop is the main display (DesktopDisplays): its lock
        // screen, whatever stop a device chose, which comes back after the unlock. Read now, ahead of the
        // lock's own change (`lockChanged`), so no other display's lock screen is ever built on.
        catalog.mainOnly = lockReading.locked
        guard catalog.display != nil else { return nil }
        // Sill's own windows (Settings, Log, the pairing window with its code) never go out
        // in a Desktop stream. Fixed here at pipeline start: a running SCStream is never
        // reconfigured, so a host that can show a pairing code (remote access) looks for
        // Sill among every window when the last on-screen look missed it; excluding nothing
        // would let a pairing window opened later reach the devices. Without Sill anywhere
        // (the CLI has no windows), as before.
        var resolved: SCRunningApplication? = nil
        if catalog.ownApplication == nil, remote != nil {
            resolved = await catalog.resolveOwnApplication()
            guard !shuttingDown else { return nil }
        }
        guard let d = catalog.display else { return nil }
        let own = catalog.ownApplication ?? resolved      // the newest look's, read with its display
        let displayFilter: SCContentFilter
        switch DarkenPolicy.desktopExclusion(darkensForReal: hostDarkensForReal,
                                             darkeningOn: target.darkenScreen != .off,
                                             hasRemote: remote != nil, ownResolved: own != nil) {
        case .excludeOwn:
            guard let own else { return nil }
            desktopExcludesOwn = true
            displayFilter = SCContentFilter(display: d, excludingApplications: [own], exceptingWindows: [])
        case .emptyFallback:
            desktopExcludesOwn = false
            displayFilter = SCContentFilter(display: d, excludingWindows: [])
        case .failAndRetry:
            return nil
        }
        // At most the display's own scale: ScreenCaptureKit scales a display up to fill a larger
        // buffer (5120×2880 for a 1x 2560×1440 display: four times the pixels to encode).
        let scale = Self.displayScale(of: displayFilter)
        let pixelScale = CaptureScale.effective(knob: captureScale, displayScale: scale)
        desktopStreamDisplay = d.displayID
        return (displayFilter, d.displayID, scale, evenPixels(CGFloat(d.width) * pixelScale), evenPixels(CGFloat(d.height) * pixelScale))
    }

    /// The Desktop's one more try, after a start that failed: from a new look at the displays (the
    /// test pattern has none, so the same start again), with one line (CatalogLook.retryLine). A second
    /// failure is the line as before, and nothing streams; `select` broadcasts either way. On
    /// 2026-10-28 the first start failed on a display gone since the last look, and the host never
    /// tried again.
    private func startDesktopAgain(after error: Error, describe: String, title: String, kind: HostStatusSnapshot.Stream.Kind,
                                   testPattern: (width: Int, height: Int)) async {
        var plan: (filter: SCContentFilter?, displayID: UInt32?, displayScale: CGFloat?, width: Int, height: Int)
            = (nil, nil, nil, testPattern.width, testPattern.height)
        if !synthetic {
            await catalog.refreshWindows()
            guard !shuttingDown, let next = await desktopCapture() else {
                if !shuttingDown {
                    print("Could not start streaming \(describe): \(error)")   // no display in the new look
                    noteDarkenTerminalRestoration(end: .initialCapture, shareRemains: false, replacing: false,
                                                 desktopStart: true)
                }
                return
            }
            plan = (next.filter, next.displayID, next.displayScale, next.width, next.height)
        }
        // Locked during those awaits (LockPolicy): the placeholder, never the display.
        let locked = !lockAllowed.display
        if locked { plan = (nil, nil, nil, placeholderSize().width, placeholderSize().height) }
        print(CatalogLook.retryLine(source: describe, error: "\(error)", display: plan.displayID))
        do {
            try await startPipeline(source: .desktop, filter: plan.filter, sourceRect: nil, displayScale: plan.displayScale,
                                    width: plan.width, height: plan.height,
                                    describe: locked ? "a placeholder (this Mac is locked: nothing of it is captured)" : describe,
                                    title: locked ? "Locked" : title, kind: kind, picture: locked ? .placeholder : .display)
        } catch {
            print("Could not start streaming \(describe): \(error)")
            if !shuttingDown {
                noteDarkenTerminalRestoration(end: .initialCapture, shareRemains: false, replacing: false,
                                             desktopStart: true)
            }
        }
    }

    /// Encoder, then capture (ScreenCaptureKit for a filter, the test pattern without one), then
    /// `active`. Throws with `active` untouched if either refuses; the caller decides what to do.
    /// `title` and `kind` describe the stream in the app's menu. `displayScale`: the source's display's
    /// own pixel scale (nil for the test pattern), which `width` and `height` were held to
    /// (CaptureScale) and the injector lands input by (InputLanding). `picture`: what the frames show, for
    /// the server's gate (LockPolicy.withheld), which drops a window's and the display's from the moment
    /// the Mac reads locked; the placeholder's (a locked Mac's black still, `StillCapture`) always go.
    private func startPipeline(source: StreamSource, filter: SCContentFilter?, sourceRect: CGRect?, displayScale: CGFloat?,
                               width: Int, height: Int, describe: String,
                               title: String, kind: HostStatusSnapshot.Stream.Kind, picture: LockPolicy.Picture,
                               exactStageToken: UUID? = nil,
                               exactFallback: (window: SCWindow, owner: VirtualStage.StageOwner)? = nil,
                               scopedGeneration: UUID? = nil, scopedTarget: AwayVideoQuality.Target? = nil,
                               restartEpoch: UUID? = nil, negotiatedFPS: Int? = nil,
                               scopedStillWanted: (() -> Bool)? = nil, mirrorRetarget: MirrorRetarget? = nil) async throws {
        // A hardware encoder that makes no session of this size (VideoToolbox would quietly hand back a
        // software one): encoder and capture held to EncoderLimit (Saffsanity/sill#295).
        let asked = (width: width, height: height)
        var width = width, height = height
        if !useSoftwareEncoder {
            let fit = Self.hardwareFit(width, height)
            if fit != asked {
                print("This Mac's hardware video encoder doesn’t take \(width)×\(height): streaming \(describe) at \(fit.width)×\(fit.height), scaled down.")
                (width, height) = fit
            }
        }
        // What the encoder can keep up with at this size (StreamRate, Saffsanity/sill#122): `fps` stays
        // the devices' rate, which every restart rule compares against, and only this pipeline runs slower.
        let askedFPS = negotiatedFPS ?? fps
        let rate = StreamRate.capped(askedFPS, pixels: width * height, software: useSoftwareEncoder)
        // The bitrate knob is per 60 fps, at the rate that runs. An away target keeps its own bitrate.
        let rateBitrate = bitrate * rate / 60
        let startingBitrate = scopedTarget?.bitrate ?? (scopedGeneration != nil && fps == CompactQuality.fps
            ? min(rateBitrate, CompactQuality.bitrate) : rateBitrate)
        let scopedScale = scopedTarget.map { CGFloat($0.scale) } ?? captureScale
        let captureEpoch = scopedGeneration.map { _ in restartEpoch ?? UUID() }
        let virtualCapture = scopedGeneration != nil && scopedGeneration == virtualDesktopGrant
        let mirror: Bool
        if case .mirror(let display) = picture {
            guard !synthetic, source == .desktop, let bound = mirrorCapture, filter === bound.filter,
                  bound.display == display, bound.generation == scopedGeneration, bound.epoch == captureEpoch,
                  scopedStillWanted?() == true else { throw CancellationError() }
            mirror = true
        } else { mirror = false }
        let callbackEpoch = virtualCapture ? UUID() : captureEpoch ?? UUID()
        if let captureEpoch {
            guard virtualCapture || mirror || (virtualDesktopGrant == nil && virtualDesktopAttempt == nil
                && scopedShare?.publication.generation == scopedGeneration) else { throw CancellationError() }
            guard let scopedGeneration, publication.bindCapture(captureEpoch, generation: scopedGeneration) else {
                throw CancellationError()
            }
            if virtualCapture {
                virtualDesktopEpoch = captureEpoch
                // Announced before the stream exists. Frames of the capture this replaces prove nothing now.
                server.beginVerifiedProducer(captureEpoch)
            } else if !mirror {
                scopedShare?.captureEpoch = captureEpoch
            }
            server.resetForNewStream(scopedCaptureEpoch: captureEpoch)
        }
        streamCallbackEpoch = callbackEpoch
        let exactCapture = exactStageToken != nil || exactFallback != nil
        // The capture queue holds the latest frame until the selected window and stream can commit.
        let exactCaptureFrames = (exactCapture || mirror)
            ? OSAllocatedUnfairLock(uncheckedState: (committed: false, pending: Optional<(CVPixelBuffer, CMTime)>.none))
            : nil
        var exactCaptureStream: SCStream?
        if virtualCapture { virtualDesktopCaptureToken = callbackEpoch }
        let encoderStart = ProcessInfo.processInfo.systemUptime
        let enc = try HEVCEncoder(width: width, height: height, fps: rate, bitrate: startingBitrate, prioritizeSpeed: prioritizeSpeed,
                                  software: useSoftwareEncoder)
        if mirror { print("Mirror pipeline: encoder ready in \(Int((ProcessInfo.processInfo.systemUptime - encoderStart) * 1_000)) ms.") }
        enc.onHung = { [weak self, weak enc] in
            Task { @MainActor in
                guard let enc else { return }
                await self?.encoderHung(enc)
            }
        }
        let server = self.server
        let cropOwner: PiPPictureOwner?
        if scopedGeneration == nil, picture == .window || picture == .display {
            let stop = DesktopDisplays.number(of: catalog.desktopDisplayID, in: catalog.desktopCandidates)
            cropOwner = PiPPictureOwner(encoder: callbackEpoch, source: source, display: stop)
        } else {
            cropOwner = nil
        }
        enc.onEncoded = { [weak self] data, isKey, parameterSets, sample in
            let now = Date().timeIntervalSince1970
            if picture == .verifiedSurface {
                guard let sample, server.admitsVerifiedSurface(sample) else { return }
            }
            if let ps = parameterSets {
                let sets = ps.encoded()
                server.broadcast(StreamMessage(kind: .parameterSets, timestamp: now, isKeyframe: true, payload: sets), picture: picture, scopedGeneration: scopedGeneration, captureEpoch: captureEpoch, sample: sample)
                // Every keyframe repeats them; a new frame size goes out with the first that differ.
                let sentAt = CFAbsoluteTimeGetCurrent()
                Task { @MainActor in
                    let virtualCurrent = self?.virtualDesktopGrant == scopedGeneration && self?.virtualDesktopEpoch == captureEpoch
                    guard scopedGeneration == nil || (self?.publication.grant?.generation == scopedGeneration
                        && (self?.scopedShare?.captureEpoch == captureEpoch || virtualCurrent || (mirror && self?.mirrorCapture?.epoch == captureEpoch))) else { return }
                    self?.parameterSetsSent(sets, at: sentAt)
                }
            }
            server.broadcast(StreamMessage(kind: .frame, timestamp: now, isKeyframe: isKey, payload: data), picture: picture, scopedGeneration: scopedGeneration, captureEpoch: captureEpoch, sample: sample, cropOwner: cropOwner)
        }
        if source == .desktop, picture != .placeholder, desktopStartsToFail > 0 {
            // TEST ONLY (SILL_TEST_DESKTOP_FAIL, a --synthetic host): this start fails where the capture
            // would start, after the encoder was made, as ScreenCaptureKit's did on 2026-10-28.
            desktopStartsToFail -= 1
            throw NSError(domain: "CoreGraphicsErrorDomain", code: 1003,
                          userInfo: [NSLocalizedDescriptionKey: "Start stream failed (TEST ONLY: SILL_TEST_DESKTOP_FAIL)"])
        }
        if picture == .placeholder {
            // A locked Mac: a black still, no ScreenCaptureKit, nothing of the Mac (StillCapture).
            stillCapture.onFrame = { pixelBuffer, pts in enc.encode(pixelBuffer, pts: pts) }
            stillCapture.start(width: width, height: height)
        } else if let filter {
            // `onScreen` is the bound crop on the display rectangle the session recorded when it took the
            // display. Neither is read again for a frame: the frame's own attachment is compared with it.
            let verifiedBinding: (window: UInt32, crop: CGRect, displayID: UInt32, topology: UInt64, epoch: UUID, onScreen: CGRect)? = {
                guard picture == .verifiedSurface, virtualCapture, let captureEpoch else { return nil }
                return (virtualDesktopWindow.id, virtualDesktopBoundCrop,
                        virtualDesktopHost.session?.displayID ?? 0, virtualDesktopHost.session?.binding.topology ?? 0, captureEpoch,
                        VirtualDesktopMode.boundFrame(virtualDesktopBoundCrop, on: virtualDesktopHost.captureRect))
            }()
            // An exact capture may have only one complete frame before the picture goes idle.
            let frameHandler: (SCStream, CVPixelBuffer, CMTime) -> Void = { _, pixelBuffer, pts in
                guard verifiedBinding == nil else { return }
                let committed = exactCaptureFrames?.withLockUnchecked {
                    if !$0.committed { $0.pending = (pixelBuffer, pts) }
                    return $0.committed
                } ?? true
                guard committed else { return }
                enc.encode(pixelBuffer, pts: pts)
            }
            let attachedHandler: ((SCStream, CVPixelBuffer, CMTime, VirtualDesktopMode.FrameAttachment?) -> Void)? = verifiedBinding.map { binding in { stream, pixelBuffer, pts, attached in
                let streamID = UInt64(UInt(bitPattern: ObjectIdentifier(stream)))
                // The filter is the selected window alone, so these pixels are that window's. What
                // ScreenCaptureKit attached to this sample says where they were when it composed them.
                // A frame with no attachment, one in other units, or one somewhere else is not encoded.
                // The binding and its proof go with it in one step under the server's lock, and only when
                // they are this capture's and this stream's: a callback that outlived its stream closes
                // nothing of its successor.
                let proof = VirtualDesktopMode.frameProof(attached, expected: binding.onScreen)
                guard proof == .proven else {
                    Stats.shared.bump("vd.frame.\(proof)")
                    server.invalidateVerified(epoch: binding.epoch, stream: streamID)
                    return
                }
                // The display that holds the window, the other active displays and the window's place are also
                // read now. That later read is a second gate. It is not what ties the pixels to a place.
                let live = VirtualDesktopMode.liveSurface(window: binding.window, owned: binding.displayID)
                let observed = VirtualDesktopMode.Sample(epoch: binding.epoch, window: binding.window, display: live.display,
                                                         topology: live.topology, crop: live.crop, stream: streamID)
                let started = VirtualDesktopMode.Sample(epoch: binding.epoch, window: binding.window,
                                                        display: binding.displayID, topology: binding.topology,
                                                        crop: binding.crop, stream: streamID)
                guard VirtualDesktopMode.sampleAdmitted(observed, bound: started) else {
                    Stats.shared.bump("vd.frame.moved")
                    server.invalidateVerified(epoch: binding.epoch, stream: streamID)
                    return
                }
                // The server records the proven frame against what is published for this capture and stream.
                // Before publication it waits for the binding that names it. Only this gives a binding its proof.
                switch server.proveVerifiedFrame(observed) {
                case .admitted, .pending: enc.encode(pixelBuffer, pts: pts, sample: observed)
                case .refused, .stale: return
                }
            } }
            let publication = self.publication
            let waitsForFirstFrame = mirror || (scopedGeneration.map { scopedStarting == $0 } ?? false)
            // A full display can spend longer in ScreenCaptureKit startup than a scoped window.
            // Mirror uses ordinary desktop capture's budget while retaining the scoped first-frame fence.
            var scopedDeadline = scopedGeneration.map { _ in ContinuousClock.now + .seconds(mirror ? 5 : 2) }
            let onUnavailable: ((WindowCapture.ScopedLoss) -> Void)? = scopedGeneration.map { generation in
                { [weak self] loss in
                    guard let captureEpoch,
                          publication.endCapture(captureEpoch, generation: generation, recoverable: !mirror && loss.canRestart) else { return }
                    Task { @MainActor in
                        if mirror {
                            guard let self, let owner = self.mirrorCapture, owner.epoch == captureEpoch else { return }
                            self.resetViewerMode(owner.recipient, note: "Display capture ended. Choose Full Screen Mirror to try again.")
                            self.republishPickers()
                            return
                        }
                        if self?.virtualDesktopGrant == generation {
                            guard self?.virtualDesktopEpoch == captureEpoch else { return }
                            self?.stopVirtualDesktop(reason: .provenance, owner: self?.virtualDesktopHost.session?.owner)
                            return
                        }
                        // Initial capture failure is handled by the grant's abort path.
                        guard let self, let share = self.scopedShare,
                              share.publication.generation == generation, self.scopedStarting != generation else { return }
                        // The active retry loop handles recoverable loss near the activation boundary.
                        if loss.canRestart, self.scopedCaptureRecovery == generation { return }
                        guard share.captureEpoch == captureEpoch else {
                            if self.publication.grant == nil {
                                await self.scopedWindowDisappeared(share, trigger: loss.logReason)
                            }
                            return
                        }
                        if loss.canRestart, !share.refitting, !share.switchingSibling, share.liveBounds() != nil {
                            self.restartInterruptedScopedCapture(share)
                        } else {
                            await self.scopedWindowDisappeared(share, trigger: loss.logReason)
                        }
                    }
                }
            }
            let adaptive = scopedShare.flatMap { share -> WindowCapture.AdaptiveOptions? in
                guard !synthetic, share.publication.generation == scopedGeneration else { return nil }
                let generation = share.publication.generation
                let gate = lockGate
                let lock = gate.snapshot
                return .init(scope: generation, bundleID: share.process.bundleIdentifier,
                             viewerFPS: adaptiveCeiling(for: share), enabled: adaptiveAppFrames,
                             fullCadence: share.awayVideoProbing || share.fullFrameRate,
                             encoderID: ObjectIdentifier(enc), isCurrent: {
                                 !lock.reading.locked && gate.snapshot == lock && publication.contains(generation)
                             })
            }
            let streamStart = ProcessInfo.processInfo.systemUptime
            let mirrorBounds = mirror ? mirrorCapture?.bounds : nil
            var retargeted: SCStream?
            if let retarget = mirrorRetarget, let bounds = mirrorBounds,
               retarget.previous.bounds != bounds,
               retarget.previous.bounds.size == bounds.size,
               retarget.previous.filter.pointPixelScale == filter.pointPixelScale,
               capture.currentStream === retarget.stream {
                do {
                    let ticket = capture.reserveStart()
                    retargeted = try await capture.retargetMirror(
                        owned: retarget.stream, filter: filter, width: width, height: height, fps: rate,
                        from: retarget.previous.bounds, to: bounds, until: ContinuousClock.now + .milliseconds(550),
                        scopedUnavailable: onUnavailable, frameHandler: frameHandler, reserved: ticket)
                } catch {
                    guard !lockReading.locked, scopedStillWanted?() == true,
                          let scopedGeneration, publication.contains(scopedGeneration) else { throw CancellationError() }
                    if let failure = error as? MirrorRetargetFailure, case .failed = failure {
                        mirrorRetargetFailed = true
                    }
                    scopedDeadline = ContinuousClock.now + .seconds(5)
                    let detail = (error as? MirrorRetargetFailure).map { " (\($0))" } ?? ""
                    print("Mirror filter switch did not prove the selected display\(detail). Starting a fresh capture.")
                }
            }
            let started: SCStream
            if let retargeted {
                started = retargeted
            } else {
                if let previous = mirrorRetarget?.stream, capture.currentStream === previous {
                    await capture.stop(owned: previous)
                    guard !lockReading.locked, scopedStillWanted?() == true,
                          let scopedGeneration, publication.contains(scopedGeneration) else { throw CancellationError() }
                    scopedDeadline = ContinuousClock.now + .seconds(5)
                }
                // Reserve before the suspension, preserving the coordinator's capture order.
                let slot = capture.reserveStart()
                started = try await capture.start(filter: filter, width: width, height: height, fps: rate, showsCursor: mirror,
                                                  sourceRect: sourceRect, exactWindowList: exactStageToken != nil,
                                                  scaleWords: CaptureScale.words(knob: scopedScale, displayScale: displayScale),
                                                  waitForFirstFrame: waitsForFirstFrame, scopedDeadline: scopedDeadline,
                                                  scopedUnavailable: onUnavailable, adaptiveOptions: adaptive,
                                                  frameHandler: frameHandler, attachedHandler: attachedHandler,
                                                  reserved: slot, mirrorBounds: mirrorBounds)
            }
            let streamReady = ProcessInfo.processInfo.systemUptime
            if mirror {
                let stage = retargeted == nil ? "start" : "filter switch"
                print("Mirror pipeline: ScreenCaptureKit \(stage) in \(Int((streamReady - streamStart) * 1_000)) ms.")
            }
            if exactCapture { exactCaptureStream = started }
            if let scopedGeneration {
                if waitsForFirstFrame, let deadline = scopedDeadline {
                    while !capture.hasCompleteFrame {
                        guard ContinuousClock.now < deadline, !lockReading.locked,
                              scopedStillWanted?() ?? true,
                              publication.contains(scopedGeneration) else { throw CancellationError() }
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    guard ContinuousClock.now < deadline else { throw CancellationError() }
                    if mirror { print("Mirror pipeline: complete frame wait \(Int((ProcessInfo.processInfo.systemUptime - streamReady) * 1_000)) ms.") }
                }
                let virtualLive = virtualCapture && virtualDesktopGrant == scopedGeneration
                    && virtualDesktopEpoch == captureEpoch && virtualDesktopHost.framesAllowed()
                let mirrorLive = mirror && mirrorCapture?.epoch == captureEpoch && capture.currentStream === started
                guard !lockReading.locked,
                      virtualLive || mirrorLive || (scopedShare?.publication.generation == scopedGeneration && scopedShare?.captureEpoch == captureEpoch),
                      scopedStillWanted?() ?? true, publication.contains(scopedGeneration) else { throw CancellationError() }
                // A cadence change can arrive while the replacement stream is starting.
                if let share = scopedShare, share.publication.generation == scopedGeneration {
                    updateAdaptiveFrames(for: share)
                }
            }
        } else {
            let syntheticSample: VirtualDesktopMode.Sample? = {
                guard picture == .verifiedSurface, virtualCapture, let captureEpoch else { return nil }
                return VirtualDesktopMode.Sample(epoch: captureEpoch, window: virtualDesktopWindow.id,
                                                 display: virtualDesktopHost.session?.displayID ?? 0,
                                                 topology: virtualDesktopHost.session?.binding.topology ?? 0,
                                                 crop: virtualDesktopBoundCrop, stream: 0)
            }()
            syntheticCapture.onFrame = { pixelBuffer, pts in
                // The fixture's frames carry the binding they were started for. They go through the same
                // ledger, so a fixture session is proven by a frame too and by nothing else.
                if let syntheticSample {
                    switch server.proveVerifiedFrame(syntheticSample) {
                    case .admitted, .pending: break
                    case .refused, .stale: return
                    }
                }
                enc.encode(pixelBuffer, pts: pts, sample: syntheticSample)
            }
            syntheticCapture.start(width: width, height: height, fps: rate)
        }
        if let token = exactStageToken {
            guard streamCallbackEpoch == callbackEpoch, !shuttingDown, lockAllowed.virtualDisplay,
                  case .window(let id) = source, let sourceRect,
                  stage.mayPublishExactOrdinaryCapture(token: token, windowID: id, crop: sourceRect, installedStream: {
                      exactCaptureStream != nil && capture.currentStream === exactCaptureStream
                  }) else {
                await capture.stop(owned: exactCaptureStream)
                throw VirtualStage.Failure.notListedBySCK
            }
        }
        guard streamCallbackEpoch == callbackEpoch else { throw CancellationError() }
        let fallback: ExactStageFallback?
        if let exactFallback {
            guard !shuttingDown, lockAllowed.windows, source == .window(exactFallback.window.windowID),
                  let stream = exactCaptureStream, capture.currentStream === stream,
                  exactFallback.owner.ownsLiveWindow(exactFallback.window) else {
                await capture.stop(owned: exactCaptureStream)
                throw VirtualStage.Failure.captureTargetLost
            }
            fallback = ExactStageFallback(resolvedWindow: exactFallback.window, owner: exactFallback.owner,
                                          epoch: callbackEpoch, stream: stream)
        } else {
            fallback = nil
        }
        encoder = enc
        encoderAsked = asked
        pipelineFPS = rate
        resetAdaptiveRemoteBitrate()
        if scopedTarget == nil, startingBitrate < rateBitrate, let share = scopedShare {
            adaptiveRemoteBitrate = startingBitrate
            scheduleAdaptiveRecovery(for: share)
        }
        placeholderStreams = picture == .placeholder
        exactOrdinaryStage = exactStageToken.flatMap { token in exactCaptureStream.map { (token, callbackEpoch, $0) } }
        exactStageFallback = fallback
        active = source
        streamDisplayScale = displayScale
        injector.displayScale = displayScale
        print("Streaming \(describe) at \(width)×\(height), \(rate) fps\(rate < askedFPS ? " (of \(askedFPS): what the encoder keeps up with at this size)" : ""), \(HostConfig.mbps(startingBitrate)) Mbps")
        status.update {
            $0.stream = HostStatusSnapshot.Stream(kind: kind, title: title, width: width, height: height, fps: rate,
                                                  mbps: bitrate / 1_000_000,
                                                  onVirtualDisplay: sourceRect != nil || picture == .verifiedSurface,
                                                  softwareEncoder: useSoftwareEncoder)
        }
        let publishFirstFrame: () -> Void = {
            exactCaptureFrames?.withLockUnchecked {
                if let (pixels, pts) = $0.pending { enc.encode(pixels, pts: pts, forceKeyframe: mirror) }
                $0 = (committed: true, pending: nil)
            }
        }
        if mirror, let captureEpoch {
            mirrorActivation = (captureEpoch, publishFirstFrame)
        } else {
            publishFirstFrame()
        }
        // Frames can reach the encoder while `capture.start` is still awaiting, so its watchdog
        // may already have fired, and that report was ignored (no current encoder yet).
        if enc.isDead { Task { @MainActor in await self.encoderHung(enc) } }
    }

    // MARK: Bringing the target forward
    //
    // On select, regular mode raises the picked window (`activateAndRaise`, 2026-09-23, Noah: the
    // Mac must show the picked window). A window staged on the virtual display never touches Mac
    // focus on select (a pick that falls back to the real window is regular mode), and neither do
    // the host's own restarts. On interaction, both modes do what a real click does: a click,
    // keystroke or typed text into the streamed window first activates its app, because keys go to
    // the active app's key window and a first click into an inactive app is otherwise eaten as
    // "activate". On the regular path the window is also raised when another window covers the
    // click or scroll point, so the event reaches it and it repaints; on the virtual display a
    // cover can only be a stranger, which is moved off instead. Activation is Accessibility only
    // (the direct NSRunningApplication call is refused from a background process since macOS 14,
    // and a Launch Services "open" trips app-based Focus automations); the app comes up a moment
    // later, so the events that triggered it are held and replayed in order once it is up. A pick always goes
    // through Accessibility. Interaction stays cheap: one frontmost lookup per half second at
    // most, and Accessibility only when the app is not active or a cover is found. An app that
    // lets the activation run into its timeout (a beach ball) gets no further AX calls from
    // either: each would hold the main actor for another second.
    /// Consecutive catalog polls the streamed window has been missing from the list while it may be
    /// entering or leaving full screen: the staged full-screen window, or in regular mode one that was
    /// full screen when last listed or that Sill fitted (`windowsChanged`).
    private var missingPolls = 0
    private var lastRaiseCheck: CFAbsoluteTime = 0
    private var lastActivationAt: CFAbsoluteTime = 0
    /// Input held for an activation, replayed in order once the app is up, each with the device that
    /// sent it (its keys are its own, KeyStrokes); a gesture's chord that arrives meanwhile waits
    /// behind it, so a click just before the gesture lands first. A device the Mac no longer serves, or
    /// one that left while it waited (`gone`), gets only the up of what it holds down (RevokedInput)
    /// and none of its chords.
    private enum Held {
        case input(InputEvent, CGRect, KeyStrokes.Device, grant: UUID?, window: UInt32, epoch: UUID?, proof: UInt64)
        case chord(keyCode: UInt16, flags: UInt64, device: KeyStrokes.Device)
        /// A refused verified-surface event. Only the up of what its sender holds goes, in its place in the order.
        case release(InputEvent, KeyStrokes.Device)
        /// Refuse a stage pointer action in the same order as earlier held ups and downs.
        case refusedStagePointer(InputEvent, KeyStrokes.Device)
        case departure(DepartedInput)
    }
    private var heldInput: [Held] = []
    private var holdUntil: CFAbsoluteTime = 0
    /// Keep the old connection alive until its queued releases have been processed.
    private typealias ButtonHandoff = (connection: NWConnection, key: Data, lock: LockGate.Snapshot)
    private typealias DepartedInput = (connection: NWConnection, handoff: ButtonHandoff?)
    private var leftWhileHeld: [DepartedInput] = []
    /// How long held input waits for the app to become frontmost before it is replayed anyway.
    private static let activationTimeout: TimeInterval = 0.6

    private func deliver(_ event: InputEvent, in rect: CGRect, from device: KeyStrokes.Device,
                         admitted: VirtualDesktopMode.InputAdmission? = nil) {
        // Queue while holding, and while anything is still queued, so order is never inverted.
        // A verified-surface event keeps what the network queue admitted it under, not what is live now.
        let grant = admitted?.grant ?? virtualDesktopGrant
        let window = admitted?.window ?? (grant == nil ? UInt32(0) : virtualDesktopWindow.id)
        let epoch = admitted != nil ? admitted?.epoch : (grant == nil ? nil : virtualDesktopEpoch)
        if !heldInput.isEmpty || CFAbsoluteTimeGetCurrent() < holdUntil {
            heldInput.append(.input(event, rect, device, grant: grant, window: window, epoch: epoch,
                                    proof: admitted?.proof ?? 0))
            return
        }
        if let admitted {
            logClick(event, in: rect)
            applyVerifiedDesktopInput(event, in: rect, from: device, admitted: admitted)
        } else {
            applyOrdinaryInput(event, in: rect, from: device)
        }
    }

    private func applyVerifiedDesktopInput(_ event: InputEvent, in rect: CGRect, from device: KeyStrokes.Device,
                                           admitted: VirtualDesktopMode.InputAdmission) {
        let stillAuthorized = { [weak self] in
            guard let self, let grant = self.publication.grant, grant.verifiedSurface, grant.control,
                  grant.recipient == device, self.connections[device]?.state == .ready,
                  !self.revoked.contains(device), self.virtualDesktopHost.session?.control == true else { return false }
            return VirtualDesktopMode.inputOwns(
                admitted, sender: UInt64(UInt(bitPattern: device)), liveGrant: self.virtualDesktopGrant,
                liveRecipient: UInt64(UInt(bitPattern: grant.recipient)), liveEpoch: self.virtualDesktopEpoch,
                liveWindow: self.virtualDesktopWindow.id, armed: self.virtualDesktopCapture?.armed == true,
                liveProof: self.server.verifiedProof(epoch: self.virtualDesktopEpoch))
        }
        guard stillAuthorized() else {
            releaseOnly(event, from: device)
            return
        }
        injector.apply(event, in: rect, from: device, repeatAuthorization: stillAuthorized)
    }

    /// A verified-surface event that was refused lands nowhere. The up of a key or a button its own sender
    /// holds still goes, behind whatever already waits, so a down that waits is not left without its up.
    /// Another device's button stays down (RevokedInput).
    private func releaseOnly(_ event: InputEvent, from device: KeyStrokes.Device) {
        guard RevokedInput.mayLetGo(event) else { return }
        if !heldInput.isEmpty || CFAbsoluteTimeGetCurrent() < holdUntil {
            heldInput.append(.release(event, device))
            return
        }
        if injector.releasesWhatItHolds(event, from: device) { injector.apply(event, in: .null, from: device) }
    }

    private func releaseHeldInput() {
        holdUntil = 0
        let held = heldInput
        heldInput = []
        for item in held {
            switch item {
            case .input(let event, let rect, let device, let grant, let window, let epoch, let proof):
                // Held for the streamed window's app, which a locked Mac no longer streams (LockPolicy):
                // whoever sent it, only the up of what it holds down still goes, where the pointer is.
                if gone(device) || lockReading.locked {
                    if grant == nil, Self.isPointerUp(event) {
                        settleRestrictedPointerUp(event, from: device)
                        continue
                    }
                    if grant == nil, stageInputFenced, !gone(device) { injector.rejectPointerDown(event, from: device) }
                    if injector.releasesWhatItHolds(event, from: device) { injector.apply(event, in: .null, from: device) }
                    else { Stats.shared.bump(gone(device) ? "in.revoked" : "in.locked") }
                    continue
                }
                // A departure earlier in this batch may already have released the button.
                if Self.isPointerUp(event), !injector.isUpOfSomethingDown(event) {
                    if grant == nil { refuseStagePointer(event, from: device) }
                    continue
                }
                if let grant {
                    let token = UInt64(UInt(bitPattern: device))
                    let liveSender = publication.grant.map { UInt64(UInt(bitPattern: $0.recipient)) } ?? 0
                    let owns = VirtualDesktopMode.replayOwns(sender: token, eventSender: liveSender,
                                                            grant: grant, liveGrant: virtualDesktopGrant,
                                                            window: window, liveWindow: virtualDesktopWindow.id,
                                                            epoch: epoch ?? UUID(), liveEpoch: virtualDesktopEpoch)
                    // The frame proof the event was admitted under is read again. An event that waited
                    // here does not outlive it: a refused frame, or a binding proven again since, lets go only.
                    guard owns, let epoch,
                          VirtualDesktopMode.bindingPublishable(virtualDesktopCapture, epoch: epoch, window: window),
                          VirtualDesktopMode.proofHolds(proof, live: server.verifiedProof(epoch: epoch)),
                          let fresh = virtualDesktopReplayRect(event) else {
                        if injector.releasesWhatItHolds(event, from: device) { injector.apply(event, in: .null, from: device) }
                        continue
                    }
                    logClick(event, in: fresh)
                    applyVerifiedDesktopInput(event, in: fresh, from: device,
                                              admitted: .init(grant: grant, recipient: token, epoch: epoch,
                                                              window: window, proof: proof))
                    continue
                }
                applyOrdinaryInput(event, in: rect, from: device)
            case .chord(let keyCode, let flags, let device):
                if gone(device) { Stats.shared.bump("in.revoked"); continue }
                if !lockAllowed.gestures { Stats.shared.bump("in.locked"); continue }   // no gesture at a locked Mac
                injector.chord(keyCode: keyCode, flags: flags)
            case .departure(let departure):
                finishDepartedInput(departure)
            case .release(let event, let device):
                if injector.releasesWhatItHolds(event, from: device) { injector.apply(event, in: .null, from: device) }
            case .refusedStagePointer(let event, let device):
                refuseStagePointer(event, from: device)
            }
        }
        leftWhileHeld.removeAll()
    }

    /// A device the Mac no longer serves (`revoked`), or one that left while input was held
    /// (`leftWhileHeld`): of what it sent, only the up of a key or a button it holds down still goes.
    private func gone(_ device: KeyStrokes.Device) -> Bool {
        revoked.contains(device) || leftWhileHeld.contains { ObjectIdentifier($0.connection) == device }
    }

    /// A device the lock's reading does not let type (LockPolicy.takesInput: an unpaired one at a locked
    /// screen, every one off console): of its input only the up of a key or a button it holds down still
    /// goes, as of a device the Mac no longer serves.
    private func lockedOut(_ device: KeyStrokes.Device) -> Bool {
        let r = lockReading
        return r.locked && !LockPolicy.takesInput(r, paired: sessionPaired(device))
    }

    /// StreamServer marked this device revoked (`closeSessions`). Ignored once it has left (no route):
    /// its identifier may be a later connection's by then.
    private func clientRevoked(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        guard routes[id] != nil else { return }
        markRevoked(id)
    }

    /// RemoteAccess cut these devices off (Remove, Require pairing turned on, Remote Access or internet
    /// access turned off), on the main actor as it decided: each connection whose route `matching`
    /// names is marked now, so its messages still waiting for the main actor (read off the network
    /// while the Mac saved the change, the keychain's write) land nothing either. The server marks each
    /// again as it says goodbye (`clientRevoked`). A connection whose registration still waits here (one
    /// admitted while the Mac was saving the change) is marked as it registers, before any message of it
    /// (RemoteAccess.stillServes, `onClientConnected`).
    private func cutOff(_ matching: (ClientRoute) -> Bool) {
        // A handoff, a pick in flight or an offer of a key whose route is cut off ends, also when no session
        // of it is connected now (the handoff's own route is judged as well).
        var keys = Set(routes.values.filter(matching).compactMap(\.fingerprint))
        if let held = pickerHandoffRoute, matching(held.route) { keys.insert(held.key); pickerHandoffRoute = nil }
        if let hold = backgroundHold, matching(hold.route) { cancelBackgroundHold() }
        for (id, route) in routes where matching(route) { markRevoked(id) }
        revokePickerKeys(keys)
    }

    private func markRevoked(_ id: ObjectIdentifier) {
        guard revoked.insert(id).inserted else { return }
        let hadViewerMode = viewerModes[id] != nil
        resetViewerMode(id)
        viewerModes[id] = nil
        server.revokeUploadGrant(for: id)
        fileSendHellos[id] = nil
        fileReceiveHellos[id] = nil
        if virtualDesktopOwned(by: id) {
            stopVirtualDesktop(reason: .revoke, owner: virtualDesktopOwners[id])
        }
        virtualDesktopHellos[id] = nil
        virtualDesktopOwners[id] = nil
        viewerUpdateChecks[id] = nil
        appleUpdateOffers[id] = nil
        fileTransfer.peerRevoked(id)
        fileReceiver.interrupt(id)
        macTerminalHellos[id] = nil
        macTerminalPairings[id] = nil
        macTerminal.disconnect(id)
        if let connection = scopedLockedRecipient, ObjectIdentifier(connection) == id { scopedLockedRecipient = nil }
        screenSignInGone(id)
        forgetPicker(id)
        if scopedShare?.publication.recipient == id { stopScopedShare(reason: "recipient.revoked", windowSwitch: false) }
        if hadViewerMode { republishPickers() }
        // A menu choice or fetch of it still waiting for its turn is neither made nor read.
        menus.clientRevoked(id)
        // Its microphone is no longer Sill Microphone's (its kind 48 was dropped as revoked already).
        if let c = connections[id] { microphone?.revoked(c) }
        // TEST ONLY (SILL_TEST_INPUT_LOG, a synthetic host): where its input stops landing, so a test
        // reads what was posted for it after this line.
        if injector.testLog {
            let device = status.snapshot.devices.first { $0.id == id }
            print("Test input: \(device?.name ?? device?.endpoint ?? "a device") is no longer served: only the up of a key or a button it holds down goes from here on.")
        }
        darkenSessions()
    }

    /// Let queued ups go first. Only the departing connection's remaining input is released.
    private func releaseDepartedInput(_ departure: DepartedInput) {
        if !heldInput.isEmpty || CFAbsoluteTimeGetCurrent() < holdUntil {
            leftWhileHeld.append(departure)
            heldInput.append(.departure(departure))
            return
        }
        finishDepartedInput(departure)
    }

    private func finishDepartedInput(_ departure: DepartedInput) {
        let device = ObjectIdentifier(departure.connection)
        if let handoff = departure.handoff,
           buttonHandoffSuccessor(excluding: device, key: handoff.key) === handoff.connection,
           lockGate.snapshot == handoff.lock {
            injector.transferButtons(from: device, to: ObjectIdentifier(handoff.connection))
        }
        injector.releaseKeys(of: device, revoked: true)
    }

    private func buttonHandoffSuccessor(excluding device: KeyStrokes.Device, key: Data) -> NWConnection? {
        // A locked replay may drop the successor's queued up, so release instead of transferring.
        guard lockReading == .unlocked else { return nil }
        let successors = routes.compactMap { id, route -> NWConnection? in
            guard id != device, route.fingerprint == key, route.encrypted, !revoked.contains(id),
                  sessionPaired(id), let connection = connections[id], connection.state == .ready else { return nil }
            return connection
        }
        return successors.count == 1 ? successors.first : nil
    }

    /// The iOS route move sends queued input before it closes the old connection.
    private func isButtonHandoffSuccessor(_ device: KeyStrokes.Device, of owner: KeyStrokes.Device) -> Bool {
        guard !shuttingDown, lockReading == .unlocked, !gone(device),
              !explicitDisconnects.contains(device), !server.hasExplicitDisconnect(device),
              let successor = connections[device], let key = routes[device]?.fingerprint else { return false }
        if let departed = leftWhileHeld.first(where: { ObjectIdentifier($0.connection) == owner }) {
            guard let handoff = departed.handoff, handoff.connection === successor,
                  handoff.key == key, handoff.lock == lockGate.snapshot else { return false }
        } else {
            guard !gone(owner), !explicitDisconnects.contains(owner), !server.hasExplicitDisconnect(owner),
                  routes[owner]?.encrypted == true, routes[owner]?.fingerprint == key,
                  sessionPaired(owner) else { return false }
            // During the overlap the older route must not masquerade as the newer drag's successor.
            let registered = status.snapshot.devices
            guard let old = registered.firstIndex(where: { $0.id == owner }),
                  let next = registered.firstIndex(where: { $0.id == device }), old < next else { return false }
        }
        return buttonHandoffSuccessor(excluding: owner, key: key) === successor
    }

    /// Where a held key's repeat would land now (InputInjector.repeatLanding, KeyRepeat), as a
    /// device's input lands: nowhere while it has nowhere to land (nothing streams, or the source's
    /// rectangle cannot be read: the repeat stops), held while input waits for an app's activation (a
    /// repeat must not go out ahead of it), else on the source.
    private func keyRepeatLanding() -> KeyRepeat.Landing {
        if virtualDesktopGrant != nil, !virtualDesktopKeyboardLive() { return .nowhere }
        guard currentSourceRect() != nil else { return .nowhere }
        if !heldInput.isEmpty || CFAbsoluteTimeGetCurrent() < holdUntil { return .held }
        return .lands
    }

    private var exactStageInput: Bool {
        (Self.isWindow(active) && exactOrdinaryStage != nil) || (virtualDisplay && stage.usesOrdinaryWindowAllowlist)
    }

    private var stageInputFenced: Bool {
        if !switching, exactStageFallback != nil { return false }
        return StageCaptureWindows.fencesInput(switchingToWindow: switchingToWindow,
                                               stageEnabled: virtualDisplay || target.virtualDisplay, exact: exactStageInput)
    }

    private var exactStageInputReady: Bool {
        guard !switching, !shuttingDown, let installed = exactOrdinaryStage, installed.epoch == streamCallbackEpoch,
              installed.token == stage.acquisitionToken, capture.currentStream === installed.stream,
              case .window(let id) = active else { return false }
        return virtualDisplay && stage.usesOrdinaryWindowAllowlist && stage.placement?.windowID == id
            && catalog.tabSwaps[id] == nil && stage.display.map { $0.isAlive && CGDisplayIsActive($0.displayID) != 0 } == true
            && stage.captureRectOnScreen != nil
    }

    private func rejectStageInput(_ event: InputEvent, from device: KeyStrokes.Device) {
        switch event {
        case .pointer(.leftDown, _, _), .pointer(.rightDown, _, _),
             .pointer(.leftUp, _, _), .pointer(.rightUp, _, _):
            if !heldInput.isEmpty || CFAbsoluteTimeGetCurrent() < holdUntil {
                heldInput.append(.refusedStagePointer(event, device))
            } else {
                refuseStagePointer(event, from: device)
            }
        default: break
        }
    }

    private func refuseStagePointer(_ event: InputEvent, from device: KeyStrokes.Device) {
        if Self.isPointerUp(event) {
            applyStagePointerUp(event, in: .null, from: device)
        } else {
            injector.rejectPointerDown(event, from: device)
        }
    }

    private func applyStagePointerUp(_ event: InputEvent, in rect: CGRect, from device: KeyStrokes.Device) {
        applyOrdinaryEvent(event, in: rect, from: device, releaseOnly: true)
    }

    /// A queued release can settle an old press even when its sender can no longer act.
    private func settleRestrictedPointerUp(_ event: InputEvent, from device: KeyStrokes.Device) {
        if injector.releasesWhatItHolds(event, from: device) {
            applyStagePointerUp(event, in: .null, from: device)
        } else {
            injector.discardPointerUp(event, from: device,
                                      successorOf: { self.isButtonHandoffSuccessor(device, of: $0) })
        }
    }

    private func applyOrdinaryEvent(_ event: InputEvent, in rect: CGRect, from device: KeyStrokes.Device,
                                    epoch: UUID? = nil, releaseOnly: Bool = false,
                                    repeatAuthorization: (() -> Bool)? = nil,
                                    scrollAuthorization: ((CGPoint) -> Bool)? = nil) {
        let admission = stageActionFence.withLock { $0 }
        injector.apply(event, in: rect, from: device, stageEpoch: epoch, stageReleaseOnly: releaseOnly,
                       ordinaryAdmission: admission, stageSuccessorOf: { self.isButtonHandoffSuccessor(device, of: $0) },
                       repeatAuthorization: repeatAuthorization, scrollAuthorization: scrollAuthorization)
    }

    private func stagePointerProbePosition(_ event: InputEvent) -> (Double, Double)? {
        if case .pointer(.move, let x, let y) = event, injector.isDragging { return (x, y) }
        return Self.interactionProbePosition(event, allScrollPhases: true)
    }

    private func applyOrdinaryInput(_ event: InputEvent, in rect: CGRect, from device: KeyStrokes.Device) {
        if !stageActionFence.withLock({ $0.admits(nil) }) {
            if case .pointer = event {
                refuseStagePointer(event, from: device)
            } else if injector.releasesWhatItHolds(event, from: device) {
                injector.apply(event, in: .null, from: device)
            }
            return
        }
        if let fallback = exactStageFallback, active == .window(fallback.window) {
            applyExactFallbackInput(event, in: rect, from: device, fallback: fallback)
            return
        }
        if stageInputFenced, Self.isPointerUp(event) {
            if exactStageInputReady, rect == stage.captureRectOnScreen, let installed = exactOrdinaryStage {
                applyOrdinaryEvent(event, in: rect, from: device, epoch: installed.epoch)
            } else {
                applyStagePointerUp(event, in: .null, from: device)
            }
            return
        }
        var stageEpoch: UUID?
        // A refused or delayed eviction can still leave an unrelated window under a press or drag.
        if stageInputFenced, let (x, y) = stagePointerProbePosition(event) {
            guard exactStageInputReady, !rect.isNull, rect == stage.captureRectOnScreen,
                  let selected = stage.placement, let installed = exactOrdinaryStage else {
                injector.rejectPointerDown(event, from: device)
                return
            }
            // A drag can still be routed to the window that received the original press.
            if case .pointer(.move, _, _) = event, !injector.ownsStageDrag(from: device, epoch: installed.epoch) { return }
            let point = InputLanding.point(x: x, y: y, in: rect, displayScale: streamDisplayScale)
            guard let cover = Self.frontWindow(at: point, requiring: (selected.windowID, selected.pid, rect)),
                  stage.allowsOrdinaryWindow(id: cover.id, pid: cover.pid) else {
                injector.rejectPointerDown(event, from: device)
                return
            }
            stageEpoch = installed.epoch
        }
        logClick(event, in: rect)
        applyOrdinaryEvent(event, in: rect, from: device, epoch: stageEpoch)
    }

    private func applyExactFallbackInput(_ event: InputEvent, in rect: CGRect, from device: KeyStrokes.Device,
                                         fallback: ExactStageFallback) {
        let focused = { [weak self] in self?.exactFallbackActionElement(fallback, focused: true) != nil }
        let position: (Double, Double)?
        if case .pointer(_, let x, let y) = event { position = (x, y) }
        else { position = Self.interactionProbePosition(event, allScrollPhases: true) }
        if let (x, y) = position {
            if !rect.isNull, exactFallbackActionElement(fallback) != nil, Self.liveBounds(of: fallback.window) == rect {
                let point = InputLanding.point(x: x, y: y, in: rect, displayScale: streamDisplayScale)
                if exactFallbackIsFront(fallback, at: point, in: rect) {
                    logClick(event, in: rect)
                    applyOrdinaryEvent(event, in: rect, from: device, epoch: fallback.epoch, scrollAuthorization: { [weak self] point in
                        guard let self, self.exactFallbackActionElement(fallback) != nil,
                              Self.liveBounds(of: fallback.window) == rect else { return false }
                        return self.exactFallbackIsFront(fallback, at: point, in: rect)
                    })
                    return
                }
            }
            refuseStagePointer(event, from: device)
        } else if !rect.isNull, focused() {
            applyOrdinaryEvent(event, in: rect, from: device, repeatAuthorization: focused)
        } else if injector.releasesWhatItHolds(event, from: device) {
            injector.apply(event, in: .null, from: device)
        }
    }

    private func raiseIfInteracting(_ event: InputEvent) {
        // Nothing mid-switch, pick or restart: `active` names the old source until capture has
        // started, and by then a pick has already raised the new window. Raising or activating
        // the old one here would put it back in front of the pick (a flick's momentum scroll keeps
        // arriving through a tap on the switcher). The event itself is still delivered, so no
        // key-up or button-up goes missing.
        guard !switching, case .window(let id) = active else { return }
        // Scroll routes to the window under the cursor whatever the active app is: it only needs
        // uncovering (regular path). Clicks, keys and text need the app active and the window key.
        let needsFocus: Bool
        switch event {
        case .pointer(let action, _, _): guard action == .leftDown || action == .rightDown else { return }; needsFocus = true
        case .scroll: needsFocus = false
        case .scrollGesture(let phase, _, _): guard phase == .began else { return }; needsFocus = false
        case .key(_, let down, _): guard down else { return }; needsFocus = true
        case .text: needsFocus = true
        case .terminalShortcut: return
        }
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastRaiseCheck > 0.5 else { return }     // a burst of keys or scroll ticks is one check
        lastRaiseCheck = now
        let fallback = exactStageFallback.flatMap { $0.window == id ? $0 : nil }
        let staged = fallback == nil && virtualDisplay && stage.isStaged
        let exactStageInput = staged && stage.usesOrdinaryWindowAllowlist
        guard let pid = fallback?.owner.pid ?? (staged ? stage.placement?.pid : catalog.window(id: id)?.owningApplication?.processID) else { return }
        // `NSWorkspace.frontmostApplication` is stale in a process without an AppKit run loop
        // (measured: it named an app that had not been active for minutes), so it is only used
        // under that loop (the app; the CLI's --virtual-display). Otherwise the active app is read
        // off the window list: the owner of the topmost layer-0 window.
        let rect = currentSourceRect()
        let point = rect.flatMap { interactionProbePoint(event, in: $0) }
        let selected = exactStageInput ? stage.placement.flatMap { p in rect.map { (p.windowID, p.pid, $0) } } : nil
        let cover = point.flatMap { p in
            if exactStageInput { return Self.frontWindow(at: p, requiring: selected) }
            return fallback == nil ? Self.topmostWindow(at: p) : Self.frontWindow(at: p)
        }
        if exactStageInput, point != nil {
            guard let cover else { return }
            if cover.pid == pid, !stage.allowsOrdinaryWindow(id: cover.id, pid: cover.pid) { return }
        }
        let covered = cover.map {
            $0.id != id && !(staged && stage.allowsOrdinaryWindow(id: $0.id, pid: $0.pid))
        } ?? false
        // On the virtual display a cover is a stranger (a window left there by an earlier run):
        // move it off, then the click lands.
        if staged, covered { stage.evictForeignWindows() }
        let notActive = needsFocus && Self.activePID(trustAppKit: appKitLoop) != pid
        let needsExactKey = needsFocus && fallback.map { exactFallbackActionElement($0, focused: true) == nil } == true
        guard notActive || covered || needsExactKey else { return }
        // A failed activation must not stall every later interaction: one attempt per 2 s.
        guard now - lastActivationAt > 2 else { return }
        lastActivationAt = now
        let exactFallback: AXUIElement?
        if let fallback {
            guard let element = exactFallbackActionElement(fallback) else { return }
            exactFallback = element
        } else {
            exactFallback = nil
        }
        // An app that let the activation run into its timeout gets no more AX calls, each of which
        // would wait out another second; the hold below still applies.
        let answered = notActive ? activate(pid: pid) : true
        // The streamed window must also be the app's key window, or its first click only makes it
        // key (acceptsFirstMouse is false for most controls). Raising lifts it above the cover.
        // One window lookup serves both.
        if answered {
            if staged, let element = stage.placement?.element {
                if needsFocus { WindowSizer.makeKey(element) }
            } else if let fallback, let exactFallback {
                let stillExact = { self.exactFallbackActionElement(fallback).map { CFEqual($0, exactFallback) } == true }
                if needsFocus { WindowSizer.makeKey(exactFallback, allowsAction: stillExact) }
                if covered, stillExact(), WindowSizer.raise(exactFallback) { Stats.shared.bump("win.raised") }
            } else if let w = catalog.window(id: id), let element = sizer.element(for: w) {
                if needsFocus { WindowSizer.makeKey(element) }
                if covered, WindowSizer.raise(element) { Stats.shared.bump("win.raised") }
            }
        }
        holdUntil = now + Self.activationTimeout
        let allowsAppCover = staged && !exactStageInput
        let admission = stageActionFence.withLock { $0 }
        Task { @MainActor in
            // Replay as soon as our window is the one under the click (usually 50–200 ms), or at
            // the timeout. An allowlisted stage may still have an unrelated cover after eviction.
            let deadline = CFAbsoluteTimeGetCurrent() + Self.activationTimeout
            while CFAbsoluteTimeGetCurrent() < deadline {
                let active = Self.activePID(trustAppKit: self.appKitLoop) == pid
                let onTop = allowsAppCover || (point.flatMap { p in
                    if exactStageInput { return Self.frontWindow(at: p, requiring: selected) }
                    return fallback == nil ? Self.topmostWindow(at: p) : Self.frontWindow(at: p)
                }.map {
                    if fallback != nil { return $0.id == id && $0.pid == pid }
                    return staged ? self.stage.allowsOrdinaryWindow(id: $0.id, pid: $0.pid) : $0.pid == pid
                } ?? (staged || fallback != nil))
                if active && onTop { break }
                try? await Task.sleep(for: .milliseconds(20))
            }
            guard self.stageActionFence.withLock({ $0.admits(admission) }) else { return }
            self.releaseHeldInput()
        }
    }

    /// A pick in regular mode: the window comes forward on the Mac as if clicked there. Its app is
    /// activated, the window raised to the front and made key, so capture starts on an uncovered
    /// window and typed keys go to it. `raiseIfInteracting`'s throttle is left alone: a click
    /// right after a pick that finds the app not up yet still activates and holds as usual.
    /// Every AX call here is synchronous on the main actor, and a hung app (a beach ball, a
    /// debugger pause) holds every device's input and the catalog for a second per call: raise
    /// and key share one window lookup, and none is made once the activation ran into its timeout.
    private func activateAndRaise(window w: SCWindow, exactOwner: VirtualStage.StageOwner? = nil) {
        guard let pid = w.owningApplication?.processID else { return }
        let proved: AXUIElement?
        if let exactOwner {
            guard let element = exactStageFallbackElement(for: w, owner: exactOwner) else { return }
            proved = element
        } else {
            proved = nil
        }
        guard activate(pid: pid) else {
            print("\(w.owningApplication?.applicationName ?? "?") is not answering Accessibility; its window is not raised.")
            return
        }
        if let exactOwner, !exactOwner.ownsLiveWindow(w) { return }
        guard let element = proved ?? sizer.element(for: w) else { return }
        if WindowSizer.raise(element) { Stats.shared.bump("win.raised") }
        WindowSizer.makeKey(element)
    }

    private func fallbackOwner(for id: CGWindowID) -> VirtualStage.StageOwner? {
        guard let fallback = exactStageFallback, fallback.window == id else { return nil }
        return fallback.owner
    }

    private func exactStageFallbackElement(for window: SCWindow, owner: VirtualStage.StageOwner) -> AXUIElement? {
        guard owner.ownsLiveWindow(window), let live = Self.liveBounds(of: window.windowID),
              let element = WindowSizer.scopedElement(windowID: window.windowID, pid: owner.pid, title: window.title, bounds: live),
              owner.ownsLiveWindow(window) else { return nil }
        return element
    }

    private func exactFallbackPublished(_ fallback: ExactStageFallback) -> Bool {
        !switching && !shuttingDown && lockAllowed.actsOnWindows && active == .window(fallback.window)
            && fallback.epoch == streamCallbackEpoch && exactStageFallback?.epoch == fallback.epoch
            && capture.currentStream === fallback.stream && catalog.tabSwaps[fallback.window] == nil
    }

    private func exactFallbackActionElement(_ fallback: ExactStageFallback, focused: Bool = false,
                                            unobstructed: Bool = false) -> AXUIElement? {
        let window = fallback.resolvedWindow
        guard exactFallbackPublished(fallback),
              let element = exactStageFallbackElement(for: window, owner: fallback.owner) else { return nil }
        let targetInFront: Bool
        if focused {
            targetInFront = WindowSizer.isFocused(element, pid: fallback.owner.pid)
        } else if unobstructed, let rect = Self.liveBounds(of: fallback.window) {
            targetInFront = exactFallbackIsFront(fallback, at: nil, in: rect)
        } else {
            targetInFront = !unobstructed
        }
        guard StageActionFence.exactAction(published: exactFallbackPublished(fallback),
                                          exactElement: fallback.owner.ownsLiveWindow(window),
                                          targetInFront: targetInFront) else { return nil }
        return element
    }

    private func exactFallbackIsFront(_ fallback: ExactStageFallback, at point: CGPoint?, in rect: CGRect) -> Bool {
        // Coordinate input requires an exposed hit. A command has no coordinate, so any cover
        // across the selected window is enough to refuse it.
        guard exactFallbackPublished(fallback),
              let front = Self.frontWindow(at: point, over: point == nil ? rect : nil,
                                           requiring: (fallback.window, fallback.owner.pid, rect)) else { return false }
        return StageActionFence.frontMatches(id: fallback.window, pid: fallback.owner.pid, front: front)
    }

    /// Makes `pid` the active app, through Accessibility only: synchronous, and it touches only this
    /// app's ordering. Never through Launch Services: "opening" an already-running app that way
    /// counts as opening it, and it switched on Noah's Work Focus (an app-based Focus automation)
    /// every time (2026-09-22 and 23). If AX refuses, the app stays where it is and the raise below
    /// still runs. False when the app did not answer at all, so the caller makes no further AX
    /// calls into it. Only a call that ran out the whole timeout counts: `.cannotComplete` is also
    /// a quick refusal from a live app, whose window may still take a raise.
    private func activate(pid: pid_t) -> Bool {
        let timeout: Float = 1.0
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        let started = CFAbsoluteTimeGetCurrent()
        let err = AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        if err == .success {
            Stats.shared.bump("win.activated")
            return true
        }
        Stats.shared.bump("win.activateRefused")
        let timedOut = err == .cannotComplete && CFAbsoluteTimeGetCurrent() - started >= Double(timeout) * 0.9
        if timedOut { Stats.shared.bump("win.axTimeout") }
        return !timedOut
    }

    /// One line per second at most: where a click lands on the Mac and which window is there,
    /// against the one being streamed. The quickest way to see a mapping or ordering problem.
    private var lastClickLog: CFAbsoluteTime = 0
    private func logClick(_ event: InputEvent, in rect: CGRect) {
        guard case .pointer(let action, let x, let y) = event, action == .leftDown || action == .rightDown,
              case .window(let id) = active else { return }
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastClickLog > 1 else { return }
        lastClickLog = now
        let p = InputLanding.point(x: x, y: y, in: rect, displayScale: streamDisplayScale)
        let top = Self.topmostWindow(at: p)
        let verdict = top?.id == id ? "the streamed window" : "window \(top.map { String($0.id) } ?? "none"), not the streamed \(id)"
        print("Click at (\(Int(p.x)),\(Int(p.y))) in (\(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.width))×\(Int(rect.height))) → \(verdict)")
    }

    /// The screen point an interaction lands on (for the topmost-window check); nil for keys.
    private func interactionProbePoint(_ event: InputEvent, in rect: CGRect, allScrollPhases: Bool = false) -> CGPoint? {
        guard !rect.isNull, let (x, y) = Self.interactionProbePosition(event, allScrollPhases: allScrollPhases) else { return nil }
        return InputLanding.point(x: x, y: y, in: rect, displayScale: streamDisplayScale)
    }

    private static func interactionProbePosition(_ event: InputEvent, allScrollPhases: Bool = false) -> (Double, Double)? {
        switch event {
        case .pointer(.leftDown, let x, let y), .pointer(.rightDown, let x, let y),
             .scroll(let x, let y, _, _), .scrollGesture(.began, let x, let y), .scrollGesture(.momentumBegan, let x, let y):
            return (x, y)
        case .scrollGesture(_, let x, let y) where allScrollPhases:
            return (x, y)
        default: return nil
        }
    }

    private static func isPointerUp(_ event: InputEvent) -> Bool {
        switch event {
        case .pointer(.leftUp, _, _), .pointer(.rightUp, _, _): return true
        default: return false
        }
    }

    /// The on-screen layer-0 window under `point` (any point when nil, i.e. the frontmost normal
    /// window on screen) and its owner, or nil when unknown.
    private static func topmostWindow(at point: CGPoint?) -> (id: CGWindowID, pid: pid_t)? {
        frontWindow(at: point, normalLayerOnly: true)
    }

    /// The first visible window in WindowServer order, including elevated panels and menus.
    private static func frontWindow(at point: CGPoint?, over area: CGRect? = nil,
                                    requiring selected: (id: CGWindowID, pid: pid_t, crop: CGRect)? = nil,
                                    normalLayerOnly: Bool = false) -> (id: CGWindowID, pid: pid_t)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        if let selected, !list.contains(where: {
            guard ($0[kCGWindowNumber as String] as? CGWindowID) == selected.id,
                  ($0[kCGWindowOwnerPID as String] as? pid_t) == selected.pid,
                  let box = $0[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: box as CFDictionary) else { return false }
            return rect.insetBy(dx: -1, dy: -1).contains(selected.crop)
        }) { return nil }
        for info in list {   // front to back
            guard !normalLayerOnly || (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,   // invisible overlays are not covers
                  let b = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: b as CFDictionary),
                  let id = info[kCGWindowNumber as String] as? CGWindowID else { continue }
            if let point, !rect.contains(point) { continue }
            if let area, area.intersection(rect).isEmpty { continue }
            let pid = info[kCGWindowOwnerPID as String] as? pid_t ?? 0
            if normalLayerOnly && pid == 0 { continue }
            return (id, pid)
        }
        return nil
    }

    /// The active app's pid. AppKit's answer only when this process runs the AppKit loop (the
    /// app, or the CLI's --virtual-display); otherwise the owner of the frontmost normal window,
    /// which is what the window server considers active for input.
    private static func activePID(trustAppKit: Bool) -> pid_t? {
        if trustAppKit, let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier { return pid }
        return topmostWindow(at: nil)?.pid
    }

    /// The Resolution knob of the pair that runs: Retina normally; points when the software encoder is
    /// carrying the stream. A capture runs at it held to its display's own scale (CaptureScale).
    private var captureScale: CGFloat { useSoftwareEncoder ? min(scale, 1.0) : scale }

    /// The pixels a point the running pipeline captures at: the knob held to its display's own scale.
    private var streamPixelScale: CGFloat {
        CaptureScale.effective(knob: scopedShare?.appliedAwayVideoTarget.map { CGFloat($0.scale) } ?? captureScale,
                               displayScale: streamDisplayScale)
    }

    /// A filter's display scale as ScreenCaptureKit gives it (`pointPixelScale`: the scale it draws that
    /// content at), nil when it gives none.
    private static func displayScale(of filter: SCContentFilter) -> CGFloat? {
        CaptureScale.displayScale(pointPixelScale: filter.pointPixelScale)
    }

    /// The display scale ScreenCaptureKit has for `w` as it is, in regular mode: its filter's, made afresh.
    private static func displayScale(of w: SCWindow) -> CGFloat? {
        displayScale(of: SCContentFilter(desktopIndependentWindow: w))
    }

    /// The pixels a point a capture of `w` would run at now, in regular mode: the knob held to the
    /// scale ScreenCaptureKit has for the window as it is.
    private func capturePixelScale(of w: SCWindow) -> CGFloat {
        CaptureScale.effective(knob: captureScale, displayScale: Self.displayScale(of: w))
    }

    /// "Safari — Apple Developer" for the app's menu; just the app for an untitled window.
    private static func menuTitle(for w: SCWindow) -> String {
        let app = w.owningApplication?.applicationName ?? "?"
        let title = w.title ?? ""
        return title.isEmpty ? app : "\(app) — \(title)"
    }

    // MARK: The Mac's menus (MenuMirror; docs/menu-bar-plan.md §4.5)
    //
    // Which app's menus a device is shown: the streamed window's, or on the Desktop the frontmost
    // app's (never Sill's own: a device's "Quit Sill" would end the host). The mirror hears of a
    // change only while a device subscribes; with none, `menuTargetChanged` is one comparison.

    /// The app behind the current source, for the menus: nil for nothing streaming and for Sill, and
    /// while this Mac is locked (LockPolicy: a subscriber's top level is then empty).
    private func menuTarget() -> MenuMirror.Target? {
        guard lockAllowed.actsOnWindows, stageActionFence.withLock({ $0.admits(nil) }) else { return nil }
        switch active {
        case .none:
            return nil
        case .window(let id):
            if let fallback = exactStageFallback, fallback.window == id {
                guard exactFallbackPublished(fallback), fallback.owner.pid != WindowCatalog.ownPID else { return nil }
                var target = Self.menuTarget(pid: fallback.owner.pid, window: id)
                target.exactEpoch = fallback.epoch
                return target
            }
            if virtualDisplay, let p = stage.placement, p.windowID == id {
                return p.pid == WindowCatalog.ownPID ? nil : Self.menuTarget(pid: p.pid, window: id)
            }
            guard let app = catalog.window(id: id)?.owningApplication, app.processID != WindowCatalog.ownPID else { return nil }
            return Self.menuTarget(pid: app.processID, window: id)
        case .desktop:
            return desktopMenuTarget()
        }
    }

    /// The Desktop's: the frontmost app (AppKit's under its loop, else the owner of the topmost
    /// window; see `activePID`). A synthetic host has none, but for the TEST ONLY hook's process.
    private func desktopMenuTarget() -> MenuMirror.Target? {
        if synthetic {
            guard let pid = testMenuPID, MenuReader.alive(pid) else { return nil }
            return Self.menuTarget(pid: pid)
        }
        guard let pid = Self.activePID(trustAppKit: appKitLoop), pid != WindowCatalog.ownPID else { return nil }
        return Self.menuTarget(pid: pid)
    }

    /// One name for an app whichever source names it (the window list's and AppKit's can differ).
    private static func menuTarget(pid: pid_t, window: CGWindowID? = nil) -> MenuMirror.Target {
        let app = NSRunningApplication(processIdentifier: pid)
        return MenuMirror.Target(pid: pid, app: app?.localizedName ?? "pid \(pid)", bundleID: app?.bundleIdentifier, window: window)
    }

    /// The source, or the Desktop's frontmost app, may have changed.
    private func menuTargetChanged() {
        guard menus.hasSubscribers else { return }
        menus.setTarget(menuTarget())
    }

    /// Every catalog poll (2 s) while a device is connected: the menus, and a window streaming in
    /// regular mode that moved onto a display of another scale. That keeps its size in points, so the
    /// list does not change and `windowsChanged` never hears of it, and its capture would go on at the
    /// old display's scale (from a 2x display onto a 1x one at Retina: the window in the top-left
    /// quarter of the picture). Only the scale is compared here, never the size, which a list read
    /// before a fit landed can still give at its old value; a resize is `windowsChanged`'s.
    private func catalogPolled() {
        if scopedWindowMode { return }
        menusPolled()
        if !switching, !shuttingDown, case .window(let id) = active, catalog.tabSwaps[id] != nil {
            Task { @MainActor in _ = await self.followTabSwap(for: id) }
            return
        }
        guard !switching, !shuttingDown, case .window(let id) = active else { return }
        if virtualDisplay, stage.isStaged {
            let token = stage.acquisitionToken
            Task { @MainActor in
                guard !self.switching, !self.shuttingDown, self.catalog.clientCount > 0,
                      self.lockAllowed.virtualDisplay, self.target.virtualDisplay, self.active == .window(id),
                      self.stage.acquisitionToken == token, self.catalog.tabSwaps[id] == nil,
                      let source = self.stage.ordinaryCaptureRefresh(windowID: id) else { return }
                await self.select(source, refreshingStageCapture: source == .window(id))
            }
            return
        }
        guard let w = catalog.window(id: id), capturePixelScale(of: w) != streamPixelScale else { return }
        Task { @MainActor in
            guard !self.switching, self.active == .window(id) else { return }
            await self.select(.window(id))
        }
    }

    /// Every catalog poll (2 s) while a device is connected.
    private func menusPolled() {
        guard menus.hasSubscribers else { return }
        if active == .desktop { menuTargetChanged() }
        menus.catalogPolled()
    }

    /// A device's click or key on the Desktop can bring another app forward (50–200 ms later): its
    /// menus are looked at again 0.3 s after, at most once per 0.5 s.
    private func desktopInputMayActivate(_ event: InputEvent) {
        guard active == .desktop, menus.hasSubscribers, !menuFrontCheckPending else { return }
        switch event {
        case .pointer(let action, _, _): guard action == .leftDown || action == .rightDown else { return }
        case .key(_, let down, _): guard down else { return }
        default: return
        }
        menuFrontCheckPending = true
        let wait = max(0.3, menuFrontCheckAt + 0.5 - CFAbsoluteTimeGetCurrent())
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(wait))
            self.menuFrontCheckPending = false
            self.menuFrontCheckAt = CFAbsoluteTimeGetCurrent()
            if self.active == .desktop { self.menuTargetChanged() }
        }
    }

    /// Under the AppKit loop (Sill.app, the CLI's --virtual-display), while a device subscribes:
    /// the Desktop's menus follow an app activated on the Mac at once, not at the next poll.
    private func watchFrontmostApp(_ on: Bool) {
        guard appKitLoop else { return }
        if on, frontmostObserver == nil {
            frontmostObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.active == .desktop else { return }
                    self.menuTargetChanged()
                }
            }
        } else if !on, let observer = frontmostObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            frontmostObserver = nil
        }
    }

    /// Before a menu of a window source is read or one of its items pressed: its app active and the
    /// window key, as a click from the device makes them (`raiseIfInteracting`: Accessibility only,
    /// one activation attempt per 2 s, never Launch Services). An inactive app's states differ (its
    /// Copy, Close and Minimize read disabled: the probe), and a press must act on the streamed
    /// window, not another of the app's. No raise: a menu needs the app active, not the window
    /// uncovered. True when the app is frontmost as this returns. The Desktop's app is frontmost
    /// already, and a synthetic host's hook is never activated: true at once for both and for
    /// nothing. During a switch (`active` still names the old source) nothing is activated.
    private func focusForMenus() async -> Bool {
        guard stageActionFence.withLock({ $0.admits(nil) }) else { return false }
        guard case .window(let id) = active else { return true }
        if let fallback = exactStageFallback, fallback.window == id {
            return await focusExactFallbackForMenus(fallback)
        }
        let staged = virtualDisplay && stage.isStaged
        guard let pid = staged ? stage.placement?.pid : catalog.window(id: id)?.owningApplication?.processID else { return false }
        let frontmost = Self.activePID(trustAppKit: appKitLoop) == pid
        if switching { return frontmost }
        var answered = true
        if !frontmost {
            let now = CFAbsoluteTimeGetCurrent()
            guard now - lastActivationAt > 2 else { return false }
            lastActivationAt = now
            answered = activate(pid: pid)
        }
        // An app that let the activation run into its timeout gets no more AX calls from here.
        guard answered else { return false }
        if staged, let element = stage.placement?.element {
            WindowSizer.makeKey(element)
        } else if let w = catalog.window(id: id), let element = sizer.element(for: w) {
            WindowSizer.makeKey(element)
        }
        if frontmost { return true }
        let deadline = CFAbsoluteTimeGetCurrent() + Self.activationTimeout
        while CFAbsoluteTimeGetCurrent() < deadline {
            if Self.activePID(trustAppKit: appKitLoop) == pid { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return Self.activePID(trustAppKit: appKitLoop) == pid
    }

    private func focusExactFallbackForMenus(_ fallback: ExactStageFallback) async -> Bool {
        guard let element = exactFallbackActionElement(fallback) else { return false }
        let pid = fallback.owner.pid
        if WindowSizer.isFocused(element, pid: pid) { return exactFallbackPublished(fallback) }
        if Self.activePID(trustAppKit: appKitLoop) != pid {
            let now = CFAbsoluteTimeGetCurrent()
            guard now - lastActivationAt > 2 else { return false }
            lastActivationAt = now
            guard activate(pid: pid) else { return false }
        }
        WindowSizer.makeKey(element, allowsAction: {
            self.exactFallbackActionElement(fallback).map { CFEqual($0, element) } == true
        })
        let deadline = CFAbsoluteTimeGetCurrent() + Self.activationTimeout
        repeat {
            guard exactFallbackPublished(fallback) else { return false }
            if exactFallbackActionElement(fallback, focused: true).map({ CFEqual($0, element) }) == true { return true }
            try? await Task.sleep(for: .milliseconds(20))
        } while CFAbsoluteTimeGetCurrent() < deadline
        return false
    }

    /// TEST ONLY: `SILL_TEST_KEYFRAME_IGNORE=<n>`, honoured only by a --synthetic host, with the one
    /// line `start` prints about it. Nothing, and no line, without it.
    static func keyframeIgnoreHook(synthetic: Bool, environment env: [String: String]) -> (count: Int, line: String?) {
        guard let raw = env["SILL_TEST_KEYFRAME_IGNORE"], !raw.isEmpty else { return (0, nil) }
        let shown = SafeText.label(raw, limit: 32)
        guard synthetic else { return (0, "SILL_TEST_KEYFRAME_IGNORE=\(shown) ignored: only a --synthetic host takes it.") }
        guard let n = Int(raw), n > 0 else { return (0, "SILL_TEST_KEYFRAME_IGNORE=\(shown) ignored: a number of requests, 1 or more.") }
        let which = n == 1 ? "the first keyframe request (kind 44)" : "the first \(n) keyframe requests (kind 44)"
        return (n, "Test keyframes: \(which) ignored, as a Mac from before kind 44 skips every one (SILL_TEST_KEYFRAME_IGNORE).")
    }

    /// TEST ONLY: `SILL_TEST_DESKTOP_FAIL=<n>`, honoured only by a --synthetic host, with the one line
    /// `start` prints about it. Nothing, and no line, without it.
    static func desktopFailHook(synthetic: Bool, environment env: [String: String]) -> (count: Int, line: String?) {
        guard let raw = env["SILL_TEST_DESKTOP_FAIL"], !raw.isEmpty else { return (0, nil) }
        let shown = SafeText.label(raw, limit: 32)
        guard synthetic else { return (0, "SILL_TEST_DESKTOP_FAIL=\(shown) ignored: only a --synthetic host takes it.") }
        guard let n = Int(raw), n > 0 else { return (0, "SILL_TEST_DESKTOP_FAIL=\(shown) ignored: a number of starts, 1 or more.") }
        let which = n == 1 ? "the first start of the Desktop's capture fails" : "the first \(n) starts of the Desktop's capture fail"
        return (n, "Test Desktop: \(which), as ScreenCaptureKit's \"The stream is nil\" did on 2026-10-28 (SILL_TEST_DESKTOP_FAIL).")
    }

    /// TEST ONLY: `SILL_TEST_MENU_PID`, honoured only by a --synthetic host (which does not
    /// advertise), with the one line `start` prints about it. Nothing, and no line, without it.
    private static func testMenuHook(synthetic: Bool) -> (pid: pid_t?, line: String?) {
        guard let raw = ProcessInfo.processInfo.environment["SILL_TEST_MENU_PID"] else { return (nil, nil) }
        let shown = SafeText.label(raw, limit: 32)
        guard synthetic else { return (nil, "SILL_TEST_MENU_PID=\(shown) ignored: only a --synthetic host takes it.") }
        guard let pid = pid_t(raw), pid > 0, MenuReader.alive(pid) else {
            return (nil, "SILL_TEST_MENU_PID=\(shown) ignored: not a running process.")
        }
        let name = NSRunningApplication(processIdentifier: pid)?.localizedName.map { SafeText.label($0) } ?? "no app name"
        return (pid, "Test menus: the test pattern's menus are pid \(pid)'s (\(name)); read and pressed without activating it.")
    }

    // MARK: The Mac's sound (AudioPipeline; docs/audio-plan.md §4.7)
    //
    // One function decides what the sound is of, from Send Audio, the devices that play it, the
    // source, the display an app's sound is built on, the lock and whether Sill is quitting, and hands
    // it to the pipeline, which keeps the same app's stream through the picture's restarts (on the same
    // display) and starts another for another source. It runs in `active`'s didSet (set on every path
    // of `select`, once the picture has started, or to none), when the count of devices that play it
    // changes, in `adopt` when Send Audio changed outside a select, when the pipeline's own retry is
    // due outside a select (`onRetry`, issue #365), and at quit. The sound adds no device → host kind
    // and no per-connection state here: the server keeps each device's codec and epoch.

    /// What the sound should be of now, and why none when none: the log's reason.
    private func audioKey() -> (AudioKey, String) {
        if scopedWindowMode { return scopedAudioKey() }
        if shuttingDown { return (.none, "AppShare is quitting") }
        guard config.sendAudio else { return (.none, "Send Audio is off") }
        guard audioListeners > 0 else { return (.none, "no connected device plays sound") }
        guard lockAllowed.sound else { return (.none, "this Mac is locked") }
        switch active {
        case .none:
            return (.none, "nothing streams")
        case .desktop:
            // A filter of the same kind as the picture's; a synthetic host's Desktop is the test pattern,
            // and its sound the test tone.
            return (synthetic ? .test : .desktop, "")
        case .window(let id):
            // A synthetic host never captures a real app's sound: its tests hear only the tone.
            if synthetic { return (.none, "a test host sends only its test tone") }
            let pid: pid_t
            if virtualDisplay, let p = stage.placement, p.windowID == id {
                pid = p.pid
            } else if let app = catalog.window(id: id)?.owningApplication {
                pid = app.processID
            } else if let s = streamedPID, s.window == id {
                pid = s.pid    // off the list for a few looks (`windowsChanged`), still streaming
            } else {
                return (.none, "the streamed window's app is not known")
            }
            // Sill's own sound never goes out (and the capture leaves this process out anyway).
            guard pid != WindowCatalog.ownPID else { return (.none, "AppShare's own window streams") }
            let name = NSRunningApplication(processIdentifier: pid)?.localizedName
                ?? catalog.window(id: id)?.owningApplication?.applicationName ?? "pid \(pid)"
            return (.app(pid: pid, display: appAudioDisplay?.displayID ?? 0, name: SafeText.label(name)), "")
        }
    }

    /// AppShare's one-window share: the approved app's sound, only while the live grant includes it, its
    /// recipient said it plays it and listens (kind 204) under this very grant, and the Mac is unlocked.
    /// Never the Desktop, never Send Audio's choice: the grant is the Mac's consent.
    private func scopedAudioKey() -> (AudioKey, String) {
        if shuttingDown { return (.none, "AppShare is quitting") }
        if let mirror = mirrorCapture, let grant = publication.grant,
           grant.generation == mirror.generation, grant.appAudio, lockReading == .unlocked,
           let subscription = publication.subscription(for: mirror.generation) {
            return (.scopedDesktop(display: mirror.display, grant: mirror.generation, subscription: subscription), "")
        }
        guard let share = scopedShare, share.publication.appAudio else { return (.none, "Selected window audio is off") }
        guard let live = publication.grant, live == share.publication, active == share.source else {
            return (.none, "the approved window is not streaming")
        }
        guard lockReading == .unlocked, lockAllowed.sound else { return (.none, "this Mac is locked") }
        guard scopedAudioHellos[live.recipient] === share.connection else { return (.none, "the device does not play app sound") }
        guard let listening = publication.listeningNow, listening.generation == live.generation else {
            return (.none, "the device is not listening")
        }
        let pid = share.process.processIdentifier
        guard pid != WindowCatalog.ownPID, !share.process.isTerminated else { return (.none, "the approved app quit") }
        guard let display = share.audioDisplay else { return (.none, "no display to capture from") }
        let name = SafeText.label(share.process.localizedName ?? share.info.appName)
        return (.scopedApp(pid: pid, display: display.displayID, name: name, grant: live.generation,
                           subscription: listening.subscription), "")
    }

    /// The display an app's sound filter is built on (issue #365): Sill's virtual display while the
    /// streamed window is staged there (the app may have no window on the main display, and when Sill's
    /// display appears or goes a filter on the main display can fail or end with -3815), else the main
    /// display.
    private var appAudioDisplay: SCDisplay? {
        if case .window(let id) = active, virtualDisplay, stage.isStaged, stage.placement?.windowID == id,
           let d = stage.scDisplay {
            return d
        }
        return catalog.mainDisplay
    }

    /// Hands the pipeline what the sound should be of now.
    private func audioFollow() {
        let (key, reason) = audioKey()
        audio.follow(key, reason: reason) { [weak self] key in
            await self?.makeAudioSource(key) ?? .failed("the host is shutting down")
        }
    }

    /// The source for `key`: ScreenCaptureKit's sound of one app (on Sill's virtual display while its
    /// window is staged there, else on the main display: `appAudioDisplay`), or of every app but Sill's
    /// on the main display whatever stop the Desktop shows, so a step to another stop keeps the sound
    /// running (DesktopDisplays); or a synthetic host's test tone.
    private func makeAudioSource(_ key: AudioKey) async -> AudioPipeline.Made {
        switch key {
        case .none:
            return .failed("nothing to capture")
        case .test:
            return .source(SyntheticAudio(queue: audio.queue), line: "Audio: a test tone (440 Hz at -30 dBFS, a click at each second).")
        case .desktop:
            guard let display = catalog.mainDisplay else { return .failed("no display to capture from") }
            let filter: SCContentFilter
            if let own = catalog.ownApplication {
                filter = SCContentFilter(display: display, excludingApplications: [own], exceptingWindows: [])
            } else {
                filter = SCContentFilter(display: display, excludingWindows: [])   // the CLI: no Sill app to leave out
            }
            return .source(AudioCapture(filter: filter, queue: audio.queue), line: "Audio: capturing the whole Mac's sound (every app but AppShare).")
        case .app(let pid, let displayID, let name):
            // The display the key names while it is still Sill's, else the one `appAudioDisplay` gives now.
            guard let display = (stage.scDisplay.flatMap { $0.displayID == displayID ? $0 : nil }) ?? appAudioDisplay else { return .failed("no display to capture from") }
            let onStage = display.displayID == stage.scDisplay?.displayID ? " on virtual display \(display.displayID)" : ""
            guard let app = await runningApplication(pid) else { return .failed("\(name) is not among the apps ScreenCaptureKit lists") }
            let filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
            return .source(AudioCapture(filter: filter, queue: audio.queue), line: "Audio: capturing \(name)'s sound (every window of it)\(onStage).")
        case .scopedApp(let pid, let displayID, let name, let grant, let subscription):
            // The approved app of this grant only, by pid and launch: never the Desktop, never another app.
            func current(_ share: ScopedWindowShare) -> Bool {
                scopedShare === share && share.publication.generation == grant && publication.grant == share.publication
                    && share.publication.appAudio && share.process.processIdentifier == pid && !share.process.isTerminated
                    && NSRunningApplication(processIdentifier: pid).map(share.launched.matches) == true
                    && publication.subscription(for: grant) == subscription
            }
            guard let share = scopedShare, current(share) else { return .failed("the grant for \(name) ended") }
            guard let display = share.audioDisplay, display.displayID == displayID else { return .failed("no display to capture from") }
            guard let app = share.window.owningApplication, app.processID == pid,
                  share.process.bundleIdentifier.map({ $0 == app.bundleIdentifier }) ?? true else {
                return .failed("\(name) is not among the apps ScreenCaptureKit lists")
            }
            let filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
            let capture = self.capture
            let audioPublication = self.publication
            let source = AudioCapture(filter: filter, queue: audio.queue) { samples in
                guard capture.adaptiveIsEnabled, audioPublication.subscription(for: grant) == subscription,
                      samples.contains(where: { abs($0) >= 0.003 }) else { return }
                capture.boostAdaptive(scope: grant)
            }
            return .source(source, line: "Audio: capturing \(name)'s sound for the approved device only.")
        case .scopedDesktop(let display, let generation, let subscription):
            guard let mirror = mirrorCapture, mirror.display == display, mirror.generation == generation,
                  publication.subscription(for: generation) == subscription, lockReading == .unlocked else {
                return .failed("The listening request for this display ended.")
            }
            return .source(AudioCapture(filter: mirror.filter, queue: audio.queue), line: "Audio: capturing Mac sound for the Mirror viewer only.")
        }
    }

    /// The app with this pid as ScreenCaptureKit lists it: from the catalog's last look, else from one
    /// bounded look at every window and app (a window staged on the virtual display, or a minimized
    /// app's, can be off the on-screen list).
    private func runningApplication(_ pid: pid_t) async -> SCRunningApplication? {
        if let app = catalog.windows.first(where: { $0.owningApplication?.processID == pid })?.owningApplication { return app }
        guard let all = await WindowCatalog.shareableContent(excludingDesktopWindows: false, onScreenWindowsOnly: false, timeout: 2) else { return nil }
        return all.applications.first { $0.processID == pid }
    }

    /// The Mac's status of the sound, from the pipeline's and the devices' count.
    private func showAudio() {
        let s = audio.status
        status.update {
            $0.audio = s.map { HostStatusSnapshot.Audio(source: $0.source, devices: $0.capturing && $0.problem == nil ? audioListeners : 0,
                                                        problem: $0.problem) }
        }
    }

    // MARK: Virtual display lifecycle

    /// The window server removed the virtual display (sleep/wake, display arbitration). The stage
    /// has already put the window back; stage it again, or after repeated losses give up on the
    /// virtual display for this run and stream the real window.
    private func stageLost(exactOrdinaryCapture: Bool, recoveryEpoch: UUID?) async {
        if let lost = headlessLost {
            headlessLost = nil
            let replaced = stage.hasDisplay && stage.displayGeneration != lost.generation
            guard !replaced, headlessDisplayGeneration == lost.generation || !stage.hasDisplay else { return }
            if let grant = lost.grant, let share = scopedShare, share.publication.generation != grant { return }
            headlessOwnedStage = false
            headlessWantedSince = nil
            headlessClaim = nil
            headlessDisplayGeneration = nil
            displayLedger.tearDown(.displayLost, lane: .windowStage)
            stageLosses += 1
            sessionLog.notice("headless.displayLost id=\(lost.displayID, privacy: .public)")
            print("Headless window: the system removed the stage display. The approved window was restored and sharing stopped.")
            if scopedShare != nil, lost.grant == nil || scopedShare?.publication.generation == lost.grant {
                stopScopedShare(reason: "headless.displayLost", windowSwitch: false)
            }
            return
        }
        if headlessOwnedStage {
            headlessOwnedStage = false
            headlessWantedSince = nil
            headlessClaim = nil
            headlessDisplayGeneration = nil
            displayLedger.tearDown(.displayLost, lane: .windowStage)
            stageLosses += 1
            sessionLog.notice("headless.displayLost")
            print("Headless window: the system removed the stage display. The approved window was restored and sharing stopped.")
            if scopedShare != nil {
                stopScopedShare(reason: "headless.displayLost", windowSwitch: false)
            }
            return
        }
        stageLosses += 1
        print("The system removed the virtual display; the window is back on a real display.")
        if stageLosses > 2 {
            stage.disabledReason = "the system removed the virtual display \(stageLosses) times"
            status.update { $0.virtualDisplayProblem = stage.disabledReason }
        }
        if exactOrdinaryCapture, recoveryEpoch != streamCallbackEpoch || stage.hasDisplay { return }
        if case .window = active { await select(active) }
    }

    package func retireClosedHomeListener() async {
        guard case .closed = server.homeMode else { return }
        await server.stopClosedListener()
        stopRecheck()
        shutdownForExit()
    }

    /// Called by HostShutdown on the main queue just before `exit` (or, for the app's Quit, just
    /// before AppKit exits): every key and button a device holds down on the Mac goes up (a modifier
    /// left down would outlive Sill: the Mac's next click a ⌘-click), every connected device hears why
    /// (kind 22 "quit", at most 0.1 s), then a window Sill sized goes back to its own frame
    /// (`restoreFits`), the staged window home, display gone. Capture and encoder need no stop; the
    /// process is about to end. The CLI without --virtual-display lets go of the keys, puts a sized
    /// window back and dies of the signal with no goodbye (`releaseKeysForExit`): its devices notice
    /// by liveness.
    package func shutdownForExit() {
        server.closeUploadAdmission()
        fileTransfer.shutdown()
        fileReceiver.interrupt()
        macTerminalEpoch.withLock { $0 &+= 1 }
        macTerminal.quit()
        stopVirtualDesktop(reason: .quit)
        stopScopedShareAtMac(processExiting: HeadlessWindowPolicy.stopExitsProcess(.quit))
        endMicrophoneRoute()
        microphoneRouteSystem?.stopWatching()
        if let scopedSleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(scopedSleepObserver) }
        privacy.quit()       // nothing locks this Mac from here on (a wait under way says so)
        darken.quit()        // and its screen is lit at once
        injector.releaseAll()
        server.goodbyeAll(Goodbye(reason: Goodbye.quit), within: 0.1)
        shuttingDown = true
        audio.shutdown()   // "Audio stopped: AppShare is quitting."
        restoreFits(keeping: nil)
        displayLedger.tearDownAll(.quit)
        headlessClaim = nil
        headlessOwnedStage = false
        stage.release()
        catalog.stopWatchingVolumes()
    }

    /// The CLI's default path at a signal (HostShutdown.installKeyRelease), just before it dies of it:
    /// every key and button a device holds down on the Mac goes up, and a window Sill sized for a
    /// device goes back to its own frame (a line each, only when a window was sized); nothing else
    /// happens (no goodbye), as before, but that a lock's wait under way ends with its line (only a
    /// --synthetic host with --lock-after-session has one).
    package func releaseKeysForExit() {
        privacy.quit()       // nothing locks this Mac from here on (a wait under way says so)
        darken.quit()        // and its screen is lit at once
        injector.releaseAll()
        restoreFits(keeping: nil)
    }

    /// Sill.app's Quit began (applicationShouldTerminate, before an update's install step or a full-screen window
    /// makes it wait): Lock this Mac when the last device leaves locks nothing from here on, as at a signal.
    package func quitBegins() {
        server.closeUploadAdmission()
        fileTransfer.shutdown()
        fileReceiver.interrupt()
        privacy.quit()
        darken.quit()
        stopScopedShareAtMac(processExiting: HeadlessWindowPolicy.stopExitsProcess(.quit))
    }

    /// Settings › Devices opened: Lock this Mac when the last device leaves looks again at whether this Mac has a
    /// display to type its password at (a monitor plugged in or out since), for the warning under its switch.
    package func lookAtDisplaysForLock() {
        privacy.lookAtDisplays()
    }

    // MARK: A window Sill sized goes back (WindowRestore, issue #57)

    /// Puts back every window Sill sized but `keep` (nil: every one) as it stops streaming
    /// (`WindowRestore.Ledger.restore`, which runs `WindowRestore.stop` for each): WindowRestore decides
    /// from its frame now (gone, already home, left as it is because it is full screen or was resized on
    /// the Mac, or restored: its whole original frame, or its own size where it was moved), and it is
    /// moved through the element its first fit matched, as the virtual display's restore moves a window.
    /// A window the virtual display holds goes home with the stage, to the frame `stageHome` gave it:
    /// only when Quit or a signal lands while `select` waits in `prepare`. One line for each window acted
    /// on; none for one gone or already home. Returns whether a window was put back (a restore that
    /// went through), for Aa's Off, after which the stream restarts at the window's own size.
    @discardableResult
    private func restoreFits(keeping keep: CGWindowID?, stopping share: ScopedWindowShare? = nil,
                             keepFitForReconnect: Bool = false) -> Bool {
        let entryCount = fits.entries.count
        let entries = fits.entries
        var windows = WindowSizer.AXWindows(sizer: sizer)
        var putBack = false
        let results = fits.restore(keeping: keep, staged: stage.placement?.windowID, on: &windows)
        var verifyTargets: [(WindowSizer.Placement, CGRect)] = []
        for s in results {
            if case .restore = s.decision {
                Stats.shared.bump(s.done ? "win.restored" : "win.restoreFailed")
                putBack = putBack || s.done
            }
            if let entry = entries[s.id] {
                if let share, s.id == share.window.windowID {
                    let pending = share.pendingFitUntil
                    let home = s.decision.flatMap(WindowRestore.homeForStage)
                        ?? (s.decision == .home && pending != nil ? entry.record.original : nil)
                    if let home {
                        let fit = ScopedFitHome(placement: entry.handle.homed(at: home), record: entry.record,
                                                pendingUntil: pending)
                        if keepFitForReconnect, backgroundHold?.generation == share.publication.generation,
                           pending != nil || share.liveBounds().map({ fit.owns($0) }) == true {
                            backgroundHold?.fit = fit
                        }
                        verifyStoppedScopedFit(fit, share: share)
                    }
                } else if case .restore(let targetFrame, _) = s.decision {
                    verifyTargets.append((entry.handle.homed(at: targetFrame), targetFrame))
                }
            }
            if let line = s.line { print(line) }
            sessionLog.notice("restoreFits.item win=\(s.id) decision=\(String(describing: s.decision), privacy: .public) done=\(s.done)")
        }
        if entryCount > 0 || !results.isEmpty {
            sessionLog.notice("restoreFits.done entries=\(entryCount) restored=\(putBack)")
        }
        if !verifyTargets.isEmpty {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(180))
                guard let self, self.scopedShare == nil, self.backgroundHold == nil,
                      self.stageActionFence.withLock({ $0.admits(nil) }) else { return }
                for (placement, targetFrame) in verifyTargets {
                    guard self.fits.entries[placement.windowID] == nil,
                          let live = WindowSizer.liveBounds(of: placement.windowID) else { continue }
                    if !WindowRestore.same(live, targetFrame) {
                        if placement.exactIdentity {
                            guard !self.shuttingDown, self.lockAllowed.actsOnWindows,
                                  let exact = WindowSizer.scopedElement(windowID: placement.windowID, pid: placement.pid,
                                                                       title: placement.title, bounds: live),
                                  CFEqual(exact, placement.element) else { continue }
                        } else if self.fallbackOwner(for: placement.windowID) != nil {
                            continue
                        }
                        self.sessionLog.notice("restoreFits.retry win=\(placement.windowID) live=\(WindowRestore.text(live), privacy: .public) target=\(WindowRestore.text(targetFrame), privacy: .public)")
                        _ = self.sizer.restore(placement)
                    }
                }
            }
        }
        return putBack
    }

    private func verifyStoppedScopedFit(_ fit: ScopedFitHome, share: ScopedWindowShare) {
        let epoch = streamCallbackEpoch
        let id = fit.placement.windowID
        let home = fit.placement.originalFrame
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard let self else { return }
            while !Task.isCancelled, self.lastScopedGeneration == share.publication.generation,
                  self.streamCallbackEpoch == epoch,
                  self.scopedShare == nil, self.virtualDesktopGrant == nil, self.virtualDesktopAttempt == nil,
                  self.stage.placement?.windowID != id, self.fits.entries[id] == nil,
                  !self.shuttingDown, let live = share.liveBounds() {
                if !WindowRestore.same(live, home) {
                    guard fit.owns(live),
                          let exact = WindowSizer.scopedElement(windowID: id, pid: fit.placement.pid, title: nil, bounds: live),
                          CFEqual(exact, fit.placement.element), !WindowSizer.isFullScreen(exact),
                          share.liveBounds() == live else { return }
                    self.sessionLog.notice("restoreFits.retry win=\(id) live=\(WindowRestore.text(live), privacy: .public) target=\(WindowRestore.text(home), privacy: .public)")
                    _ = self.sizer.restore(fit.placement)
                    if self.backgroundHold?.generation == share.publication.generation,
                       let restored = share.liveBounds(), WindowRestore.same(restored, home) {
                        self.backgroundHold?.fit = nil
                    }
                    return
                }
                guard let pendingUntil = fit.pendingUntil, ContinuousClock.now < pendingUntil else {
                    if self.backgroundHold?.generation == share.publication.generation { self.backgroundHold?.fit = nil }
                    return
                }
                try? await Task.sleep(for: .milliseconds(WindowRestore.settlePollMs))
            }
        }
    }

    /// Carry a regular fit's record only when the exact placement proves the original AX handle.
    private func proveFitForExactPlacement(_ window: SCWindow, owner: VirtualStage.StageOwner) -> WindowSizer.Placement? {
        let id = window.windowID
        guard let entry = fits.entries[id] else { return nil }
        guard entry.handle.windowID == id, entry.handle.pid == owner.pid, owner.ownsLiveWindow(window),
              let fresh = sizer.placement(for: window, uniqueFrame: true),
              CFEqual(entry.handle.element, fresh.element), entry.handle.allowsRestore?() != false,
              owner.ownsLiveWindow(window) else {
            _ = fits.take(id)
            return nil
        }
        // If prepare fails, the ledger can still restore this fit through the same exact element.
        var handle = fresh
        handle.allowsRestore = { [weak self] in
            self?.exactStageFallbackElement(for: window, owner: owner).map { CFEqual($0, fresh.element) } == true
        }
        fits.confirmHandle(id, handle: handle)
        return fresh
    }

    /// Where a window Sill sized would go back to now, for the virtual display's stage to keep as its
    /// way home when it takes the window (`VirtualStage.prepare(…, home:)`); nil when it has no
    /// record, or would stay as it is.
    private func stageHome(for id: CGWindowID) -> CGRect? {
        guard let entry = fits.entries[id] else { return nil }
        var windows = WindowSizer.AXWindows(sizer: sizer)
        return WindowRestore.stageHome(entry.handle, entry.record, on: &windows)
    }

    /// An encoder's watchdog fired. A hardware hang is remembered whichever encoder reports it, as
    /// long as that encoder is newer than the last return to the hardware (an older one's report
    /// is stale and must not undo the return), but only the encoder carrying the stream may
    /// restart it: a replaced encoder whose frame is still stuck inside VideoToolbox times out
    /// later, and must not disturb its successor. A hardware hang: switch to the software encoder
    /// and restart the source; the re-check brings it back. If even the software encoder dies
    /// repeatedly, stop streaming rather than loop.
    private func encoderHung(_ enc: HEVCEncoder, attempt: Int = 0) async {
        if let mirror = mirrorCapture, enc === encoder {
            resetViewerMode(mirror.recipient, note: "The video encoder stopped. Choose Full Screen Mirror to try again.")
            republishPickers()
            return
        }
        if !enc.software, !useSoftwareEncoder, enc.serial > returnSerial {
            enterSoftwareFallback(afterHang: true)
        }
        guard enc === encoder, active != .none || virtualDesktopGrant != nil else { return }
        if switching, virtualDesktopGrant == nil {
            // Reported in the tail of a switch: `select` would drop it. Try again once it has settled.
            guard attempt < 50 else { print("Encoder hang report could not be applied: a switch never finished."); return }
            try? await Task.sleep(for: .milliseconds(100))
            await encoderHung(enc, attempt: attempt + 1)
            return
        }
        if enc.software {
            let now = CFAbsoluteTimeGetCurrent()
            if now - lastSoftwareHangAt > 60 { softwareRestarts = 0 }
            lastSoftwareHangAt = now
            softwareRestarts += 1
            guard VirtualDesktopMode.recoveryMayRestart(softwareHangs: softwareRestarts) else {
                print("Software encoder hung too; stopping the stream.")
                if virtualDesktopGrant != nil { stopVirtualDesktop(reason: .provenance) }
                await select(.none)
                return
            }
        }
        if scopedWindowMode, virtualDesktopGrant != nil {
            await restartVirtualDesktopCapture()
            return
        }
        await select(active)
    }

    // MARK: The software fallback and the way back

    /// From here the software encoder carries every stream, at 1x (its knob is 1 at most: half the
    /// scale each way on a Retina display, the hardware's own on a 1x one) and up to 60 fps: a
    /// hardware session stopped returning frames (`afterHang`), or the launch probe got no
    /// answer. Busy or stuck cannot be told apart yet (a busy engine's frame comes back seconds
    /// later, and the encoder's deinit says so), so both start the re-check. A hang soon after a
    /// return means the busy spell is still on: the next check waits longer.
    private func enterSoftwareFallback(afterHang: Bool) {
        let now = CFAbsoluteTimeGetCurrent()
        if lastReturnAt > 0 {
            let lasted = now - lastReturnAt
            if lasted < Self.returnDidNotLast {
                recheckInterval = min(recheckInterval * 2, Self.recheckMaxInterval)
            } else if lasted >= Self.returnLasted {
                recheckInterval = Self.recheckFirstInterval
            }
        }
        useSoftwareEncoder = true
        status.update { $0.softwareEncoder = true }
        Stats.shared.bump("enc.fallback")
        lastRecheck = now
        recheckDue = now + recheckInterval
        let next = Int(recheckInterval)
        // The scale the software encoder captures at, in the capture line's words ("capturing at 1x"):
        // `captureScale` is its knob from here, held to the stream's display (nothing streams yet at launch).
        let at = CaptureScale.words(knob: captureScale, displayScale: streamDisplayScale)
        if afterHang {
            print("Hardware HEVC encoder is not returning frames (busy or stuck); switching to the software encoder, \(at), until the hardware keeps up again (next check in \(next) s).")
        } else {
            print("The Mac's hardware video encoder is not answering; streaming with the software encoder, \(at), until a check finds it keeping up (every \(next) s while a device is connected).")
        }
        startRecheck()
    }

    /// A device connected (`firstArrived`: the first after none). On the software encoder a check
    /// runs at once if the last one is 30 s old, so a stream that starts now can start on the
    /// hardware, then the re-check goes on while devices stay.
    private func devicesPresent(firstArrived: Bool) {
        guard useSoftwareEncoder else { return }
        if firstArrived {
            recheckDue = min(recheckDue, max(CFAbsoluteTimeGetCurrent(), lastRecheck + Self.recheckFirstInterval))
        }
        startRecheck()
    }

    private func startRecheck() {
        guard useSoftwareEncoder, !softwareOnly, !shuttingDown, recheckTask == nil, catalog.clientCount > 0 else { return }
        recheckToken += 1
        let token = recheckToken
        recheckTask = Task { @MainActor [weak self] in
            await self?.recheckLoop()
            guard let self, self.recheckToken == token else { return }
            self.recheckTask = nil
            // A device that connected while this cancelled loop finished its test or its sleep, a
            // wake (`stalledProbeCameBack`), a fallback that came as it ended; a no-op otherwise.
            self.startRecheck()
        }
    }

    /// The last device left: no hardware session is opened while nobody watches. A test already
    /// running cannot be cut short, so the task stays `recheckTask` until its loop has ended: a
    /// device that connects meanwhile gets no second loop (two tests at once split the engine,
    /// and each backed off for the other), and the ending task's tail starts one for it.
    private func stopRecheck() {
        recheckTask?.cancel()
    }

    /// Main actor. Waits for `recheckDue`, runs a short test of the hardware at the stream's size
    /// off the main actor (`EncoderProbe.throughput`: no line, no counter), and goes back to it when
    /// it keeps up. A check where it does not (no answer, or too slow: busy) prints one line and
    /// doubles the wait. Ends when cancelled (no device), when the hardware is back, or when the
    /// host shuts down. A test running when the loop is cancelled goes on to its end: a return is
    /// still taken, and anything else is dropped without a line when no device is left.
    private func recheckLoop() async {
        while !Task.isCancelled, useSoftwareEncoder, !shuttingDown {
            let wait = recheckDue - CFAbsoluteTimeGetCurrent()
            if wait > 0 {
                try? await Task.sleep(for: .seconds(wait))
                continue      // look again: cancelled, back already, or the due time moved
            }
            let stuck = EncoderProbe.stuckProbes
            if stuck >= Self.maxStuckProbes {
                // Every further probe of a stuck encoder would block one more thread for good. The
                // menu says so: a restart of the Mac, not waiting, fixes this one.
                if !recheckHeldBack {
                    recheckHeldBack = true
                    print("Hardware encoder: \(stuck) checks never got their frame back, so it is stuck, not busy; no more checks until one comes back. Restarting the Mac fixes a stuck encoder.")
                }
                status.update { $0.hardwareEncoderStuck = true }
                recheckDue = CFAbsoluteTimeGetCurrent() + Self.recheckMaxInterval
                continue      // until then, unless a frame comes back first (`stalledProbeCameBack`)
            }
            leaveStuck(cameBackAfter: nil)   // a probe came back while this loop slept: checking again
            // At the size the stream would have on the hardware, and fast enough for it: a small
            // frame answers even while a busy engine starves a stream (EncoderProbe), and a large
            // one is asked no more than a free engine gives at its size (`returnBar`).
            let requested = hardwareProbeWorkload
            let size = Self.hardwareFit(requested.width, requested.height)
            let probedGeneration = scopedShare?.publication.generation
            let probedEpoch = scopedShare?.captureEpoch
            let pixels = size.width * size.height
            let needed = EncoderProbe.returnBar(streamFPS: requested.fps, pixels: pixels, enginePixelRate: enginePixelRate)
            let result = await withCheckedContinuation { (c: CheckedContinuation<(ok: Bool, fps: Double?, ms: Int), Never>) in
                // The probe waits on a semaphore, up to 1 s a frame: a GCD thread, not the main
                // actor or a Swift concurrency thread. Not utility: the software encoder keeps the
                // CPU busy meanwhile, and a late wake-up between frames would count against the engine.
                DispatchQueue.global(qos: .userInitiated).async {
                    c.resume(returning: EncoderProbe.throughput(width: size.width, height: size.height))
                }
            }
            let now = CFAbsoluteTimeGetCurrent()
            lastRecheck = now
            guard useSoftwareEncoder, !shuttingDown else { return }
            if probedGeneration != nil, result.ok, result.fps == nil {
                // A probe that could not allocate its buffers did not measure this stream.
                recheckDue = now + recheckInterval
                continue
            }
            if result.ok, let fps = result.fps { enginePixelRate = max(enginePixelRate, fps * Double(pixels)) }
            let measured = result.fps.map { "\(Int($0.rounded())) fps at \(size.width)×\(size.height)" } ?? "answered at \(size.width)×\(size.height)"
            if result.ok, (result.fps ?? .infinity) >= needed {
                // A scoped result only applies to the workload it measured.
                // In a task of its own, which cancelling the re-check cannot reach: the restart's
                // own waits (Task.sleep in the stage and here) must not end early.
                let back = await Task { @MainActor in
                    await self.hardwareIsBack(measured: measured, needed: needed, probeStillCurrent: {
                        guard self.scopedWindowMode || probedGeneration != nil else { return true }
                        return self.scopedShare?.publication.generation == probedGeneration
                            && self.scopedShare?.captureEpoch == probedEpoch
                            && self.hardwareProbeWorkload == requested
                    })
                }.value
                // Back: the loop ends, unless the restart's new session already hung and set the
                // flag and the next check again (then it goes on). A later hang starts a new
                // re-check (startRecheck).
                if !back { recheckDue = CFAbsoluteTimeGetCurrent() + recheckInterval }   // a switch never settled; try later
                continue
            }
            if catalog.clientCount == 0 {
                // The last device left while the test ran (this loop is cancelled): no line and no
                // backoff for a check nobody waits for. The next device's check comes 30 s after
                // this one at the earliest (`devicesPresent`).
                recheckDue = now + recheckInterval
                return
            }
            recheckInterval = min(recheckInterval * 2, Self.recheckMaxInterval)
            recheckDue = now + recheckInterval
            if result.ok {
                print("Hardware encoder answers but is busy (\(measured) in a test, under the \(Int(needed.rounded())) fps a return needs; another app is using it); next check in \(Int(recheckInterval)) s.")
            } else {
                print("Hardware encoder still not answering after \(result.ms) ms; next check in \(Int(recheckInterval)) s.")
            }
        }
    }

    /// `width`×`height`, or held to EncoderLimit when this Mac's hardware encoder makes no session of
    /// that size (Saffsanity/sill#295).
    private static func hardwareFit(_ width: Int, _ height: Int) -> (width: Int, height: Int) {
        guard let held = EncoderLimit.held(width: width, height: height),
              !HEVCEncoder.hardwareTakes(width: width, height: height) else { return (width, height) }
        return held
    }

    /// The size a hardware stream would ask for now: the running one's at the full capture scale, or
    /// the Desktop's while nothing streams (a device asks for the Desktop first); either held to its
    /// display's own scale (CaptureScale), as the stream would be.
    private var hardwareProbeWorkload: (width: Int, height: Int, fps: Int) {
        let requestedFPS = scopedShare.map { $0.awayVideoTarget?.fps ?? fps } ?? wantedFPS
        if let size = Self.testProbeSize { return (size.width, size.height, requestedFPS) }
        if let share = scopedShare {
            // Match restartScopedCapture's requested size with hardware enabled.
            let target = share.awayVideoTarget
            let displayScale = headlessOwnedStage && stage.placement?.windowID == share.window.windowID
                ? CaptureScale.virtualDisplay : Self.displayScale(of: share.window)
            let pixels = CaptureScale.windowSize(share.frame.size, knob: target.map { CGFloat($0.scale) } ?? scale,
                                                 displayScale: displayScale)
            return (pixels.width, pixels.height, requestedFPS)
        }
        if active != .none, let enc = encoder {
            // The software encoder runs at points: the hardware's stream would run at the knob, both
            // held to the display's own scale (on a 1x display the two are one size).
            let hardware = CaptureScale.effective(knob: scale, displayScale: streamDisplayScale)
            let software = CaptureScale.effective(knob: min(scale, 1.0), displayScale: streamDisplayScale)
            let factor = enc.software ? hardware / software : 1
            return (evenPixels(CGFloat(enc.width) * factor), evenPixels(CGFloat(enc.height) * factor), requestedFPS)
        }
        if synthetic { return (evenPixels(1512 * scale), evenPixels(949 * scale), requestedFPS) }
        if let d = catalog.display {
            let s = CaptureScale.effective(knob: scale, displayScale: Self.displayScale(of: SCContentFilter(display: d, excludingWindows: [])))
            return (evenPixels(CGFloat(d.width) * s), evenPixels(CGFloat(d.height) * s), requestedFPS)
        }
        return (evenPixels(1920 * scale), evenPixels(1080 * scale), requestedFPS)
    }

    /// A re-check found the hardware keeping up: the next pipeline uses it, and a running stream
    /// restarts on it now (one restart, like a settings change: Mac focus is left alone). Waits out
    /// a switch in flight first, which may be building a software encoder; false when it never
    /// settled, and the re-check tries again later.
    private func hardwareIsBack(measured: String, needed: Double, probeStillCurrent: () -> Bool) async -> Bool {
        var waited = 0
        while switching {
            guard waited < 50 else { return false }
            try? await Task.sleep(for: .milliseconds(100))
            waited += 1
        }
        guard useSoftwareEncoder, !shuttingDown else { return true }
        guard probeStillCurrent() else { return false }
        var scopedRestart: ScopedWindowShare?
        if let share = scopedShare, !share.backgroundPaused {
            // A foreground resume can be starting its software encoder without having installed it yet.
            guard let encoder else { return false }
            if encoder.software {
                let generation = share.publication.generation
                guard scopedStarting == nil, scopedCaptureRecovery == nil,
                      virtualDesktopGrant == nil, virtualDesktopAttempt == nil,
                      !share.refitting, !share.switchingSibling,
                      lockReading == .unlocked, captureAllowed(),
                      let fingerprint = routes[share.publication.recipient]?.fingerprint,
                      scopedRecipientIsCurrent(.init(connection: share.connection, fingerprint: fingerprint,
                                                     label: deviceName(share.connection))),
                      share.liveBounds() == share.frame, publication.grant == share.publication,
                      let captureEpoch = share.captureEpoch,
                      publication.endCapture(captureEpoch, generation: generation, recoverable: true) else {
                    return false
                }
                scopedRestart = share
            }
        }
        useSoftwareEncoder = false
        softwareRestarts = 0
        lastReturnAt = CFAbsoluteTimeGetCurrent()
        returnSerial = HEVCEncoder.latestSerial
        recheckHeldBack = false
        status.update { $0.softwareEncoder = false; $0.hardwareEncoderStuck = false }
        Stats.shared.bump("enc.hardwareBack")
        let test = "\(measured) in a test, \(Int(needed.rounded())) needed"
        if let scopedRestart {
            print("Hardware encoder is back (\(test)); restarting the approved window on it.")
            startScopedHardwareReturn(scopedRestart)
        } else if !scopedWindowMode, active != .none {
            print("Hardware encoder is back (\(test)); restarting the stream on it.")
            await select(active)   // nothing awaited since `switching` read false: this select runs
        } else {
            print("Hardware encoder is back (\(test)); the next stream uses it.")
        }
        return true
    }

    /// Out of "stuck": fewer than `maxStuckProbes` checks are still out, since one's frame came back
    /// (`seconds` after it went in, when the probe said). The menu stops asking for a restart of
    /// the Mac, and the log says so once, as it said "stuck" once.
    private func leaveStuck(cameBackAfter seconds: TimeInterval?) {
        guard recheckHeldBack else { return }
        recheckHeldBack = false
        status.update { $0.hardwareEncoderStuck = false }
        let after = seconds.map { " after \(String(format: "%.1f", $0)) s" } ?? ""
        print("Hardware encoder: a check's frame came back\(after), so it is not stuck; checks resume.")
    }

    /// A check's stalled frame came back (EncoderProbe's hook). While the re-check is held back as
    /// stuck and this brings the count under the limit, the menu stops saying "stuck" now, not when
    /// the held-back loop wakes (up to 300 s later, or never while no device is connected), and a
    /// check runs at once while a device is connected (the next device's first thing otherwise).
    private func stalledProbeCameBack(after seconds: TimeInterval) {
        guard recheckHeldBack, EncoderProbe.stuckProbes < Self.maxStuckProbes else { return }
        leaveStuck(cameBackAfter: seconds)
        recheckDue = CFAbsoluteTimeGetCurrent()
        recheckTask?.cancel()   // ends the held-back loop's sleep; its tail starts a new loop while a device is connected
    }

    private func windowsChanged(_ infos: [WindowInfo]) async {
        if scopedWindowMode {
            if virtualDesktopGrant != nil { noteVirtualDesktopContents() }
            return
        }
        // The pointer's rectangle follows the catalog: the Desktop's display, a window's bounds.
        defer { pointer.setGeometry(pointerGeometry(), fps: fps) }
        // Locked, with no window streaming: the devices' list has no windows whatever changed, and no
        // launched app's window is picked (LockPolicy).
        if !lockAllowed.windows, !Self.isWindow(active) { return }
        if let pending = pendingLaunch, let w = infos.first(where: { $0.bundleID == pending }) {
            pendingLaunch = nil
            await select(.window(w.id), bringForward: true)   // launched from the device to use it: a pick
            return
        }
        if case .window(let id) = active {
            if await followTabSwap(for: id) { return }
            guard let w = infos.first(where: { $0.id == id }) else {
                // The explicit fallback selection can be live outside the on-screen catalog.
                if let fallback = exactStageFallback, fallback.window == id, lockAllowed.windows,
                   fallback.owner.ownsLiveWindow(fallback.resolvedWindow) { broadcastList(); return }
                // Alive on the virtual display even if the on-screen list dropped it.
                if virtualDisplay, stage.isStaged, Self.liveBounds(of: id) != nil { broadcastList(); return }
                // Leaving full screen, a window is off every list for a second or two. Give it
                // three polls before calling it closed, then restart so the stage re-places it.
                if virtualDisplay, stage.isStaged, stage.fullScreen {
                    missingPolls += 1
                    if missingPolls <= 3 { broadcastList(); return }
                    missingPolls = 0
                } else if !(virtualDisplay && stage.isStaged) {
                    // In regular mode too: one that was full screen when last listed, or that Sill fitted
                    // and Accessibility says is full screen now, keeps streaming through three looks, so a
                    // fitted window's way back is not decided mid-change (issue #57's review).
                    missingPolls += 1
                    var windows = WindowSizer.AXWindows(sizer: sizer)
                    if WindowRestore.keepsStreaming(fits.entries[id]?.handle, looks: missingPolls, wasFullScreen: listedFullScreen == id, on: &windows) {
                        broadcastList(); return
                    }
                    missingPolls = 0
                }
                await select(.none); return
            }
            missingPolls = 0
            if !(virtualDisplay && stage.isStaged), let scw = catalog.window(id: id) {
                listedFullScreen = WindowRestore.coversDisplay(scw.frame, WindowSizer.displayFrames()) ? id : nil
            }
            if virtualDisplay, stage.isStaged {
                // Full screen: the crop is a band of the display, not the window's frame. Stay put
                // while the window still covers the display; restart once it has left full screen.
                if stage.fullScreen {
                    if stage.windowStillFullScreen { broadcastList() } else { await select(active) }
                    return
                }
                // The crop differs from the window's frame, so the encoder-size check below would
                // restart every poll; compare against the display instead.
                if stage.windowLeftDisplay { await select(active); return }   // dragged off (Mission Control): re-place it
                if let live = stage.liveCaptureRect(),
                   abs(live.width - stage.captureRect.width) > 2 || abs(live.height - stage.captureRect.height) > 2 {
                    await select(active); return                              // the app resized itself: same display, new crop
                }
                broadcastList()
                return
            }
            // The encoder is fixed to one size, so a resized window means a fresh pipeline: when the
            // size `select` would ask for it now, at the scale its capture would run at and by the same
            // rounding, is not the encoder's (CaptureScale.windowNeedsRestart: a window whose odd side
            // was rounded up never restarts at every poll; a move to a display of another scale alone
            // is `catalogPolled`'s).
            if let scw = catalog.window(id: id) {
                if CaptureScale.windowNeedsRestart(encoder: encoderAsked, points: scw.frame.size,
                                                   knob: captureScale, displayScale: Self.displayScale(of: scw)) {
                    _ = w
                    await select(active)
                    return
                }
            }
        }
        broadcastList()
    }

    /// Re-targets the stream when the active window (`id`) was replaced in place by another native tab
    /// (#366). Waits while a switch is in flight so `tabSwaps[id]` is not consumed before `select` can
    /// take it (`catalogPolled` picks it up once `!switching`).
    private func followTabSwap(for id: CGWindowID) async -> Bool {
        guard !switching, !shuttingDown, active == .window(id),
              let nextID = catalog.tabSwaps[id], let nextW = catalog.window(id: nextID) else { return false }
        catalog.tabSwaps.removeValue(forKey: id)
        let staged = virtualDisplay && stage.isStaged && stage.placement?.windowID == id
        let exact = exactStageInput || fallbackOwner(for: id) != nil || (staged && stage.requiresExactOrdinaryTab())
        if exact {
            guard staged, stage.adoptTab(nextW, exact: true) else {
                print("Could not verify native tab continuity for window \(id); stopping the exact stage.")
                await select(.none)
                return true
            }
        } else if staged {
            guard stage.matchesOrdinaryOwner(nextW) else {
                await select(.none)
                return true
            }
            _ = stage.adoptTab(nextW)
        }
        print("Tab switched in \(nextW.owningApplication?.applicationName ?? "?"): window \(id) → \(nextID) (\(nextW.title ?? "")).")
        if fits.record(id) != nil, let nextPlacement = sizer.placement(for: nextW) {
            fits.transfer(from: id, to: nextID, handle: nextPlacement)
        }
        await select(.window(nextID))
        return true
    }

    /// The size the running encoder was asked for, before a hardware encoder's limit held it
    /// (EncoderLimit): what a window's new size is compared with, so a held one never restarts at every
    /// poll. 0×0 without an encoder, as the encoder's own size was.
    private var encoderAsked: (width: Int, height: Int) {
        get { encoder == nil ? (0, 0) : encoderAskedSize }
        set { encoderAskedSize = newValue }
    }
    private var encoderAskedSize = (width: 0, height: 0)

    // MARK: Trackpad gestures

    /// Posts gestures in arrival order, once a switch in flight is done (at most 2 s later): a
    /// gesture made while a window streamed comes right after the device's Desktop pick, the
    /// window may be on its way home from the virtual display, and the view should open over the
    /// Desktop, which is the only source that shows it.
    private func queueGesture(_ gesture: TrackpadGesture, from device: String, id: ObjectIdentifier) {
        pendingGestures.append((gesture, device, id))
        guard gestureDrain == nil else { return }
        gestureDrain = Task { @MainActor [weak self] in
            guard let self else { return }
            let deadline = CFAbsoluteTimeGetCurrent() + 2
            while self.switching, CFAbsoluteTimeGetCurrent() < deadline {
                try? await Task.sleep(for: .milliseconds(20))
            }
            while !self.pendingGestures.isEmpty {
                let next = self.pendingGestures.removeFirst()
                // Its device revoked or gone while the gesture waited for the switch: it acts no more.
                if self.revoked.contains(next.id) || self.routes[next.id] == nil { Stats.shared.bump("in.revoked"); continue }
                // This Mac locked meanwhile: no gesture (LockPolicy).
                if case .refuse(let why) = LockPolicy.decide(.gesture, reading: self.lockReading, paired: true) {
                    self.lockRefusals[why]?.count(why.rawValue)
                    Stats.shared.bump("lock.refused")
                    continue
                }
                self.performGesture(next.gesture, from: next.device, id: next.id)
            }
            self.gestureDrain = nil
        }
    }

    /// One gesture: the Mac's shortcut for it as its Keyboard Shortcuts are now (GestureChords),
    /// one line saying what it did, and the chord posted, behind input held for an activation; on
    /// a host that does not advertise, only counted. Nothing is raised or activated first: these
    /// views act on the whole Mac (App Exposé on the app in front), as they do from its keyboard.
    private func performGesture(_ gesture: TrackpadGesture, from device: String, id: ObjectIdentifier) {
        guard !shuttingDown else { return }
        let outcome = gestureChords.resolve(gesture.gesture, table: hotKeyTable())
        print(GestureChords.line(device: device, gesture: gesture.gesture, fingers: gesture.fingers,
                                 outcome: outcome, dryRun: gesturesDry))
        guard case .chord(_, _, let keyCode, let flags) = outcome else { return }
        if gesturesDry {
            Stats.shared.bump("in.gestureDry")
            return
        }
        if !heldInput.isEmpty || CFAbsoluteTimeGetCurrent() < holdUntil {
            heldInput.append(.chord(keyCode: keyCode, flags: flags, device: id))
            return
        }
        injector.chord(keyCode: keyCode, flags: flags)
    }

    /// A device's input as `GestureChords` weighs it: whether it can close a view a gesture opened.
    static func gestureInput(_ event: InputEvent) -> GestureChords.Input {
        switch event {
        case .pointer(let action, _, _):
            switch action {
            case .move: return .pointerMove
            case .leftDown, .rightDown: return .buttonDown
            case .leftUp, .rightUp: return .buttonUp
            }
        case .scroll, .scrollGesture: return .scroll
        case .key(_, let down, _): return down ? .keyDown : .keyUp
        case .text, .terminalShortcut: return .text
        }
    }

    /// This Mac's Keyboard Shortcuts for the gestures, read now (SymbolicHotKeys); macOS 27's own
    /// when this macOS has no getters for them (said once); a test host's SILL_TEST_HOTKEYS table.
    private func hotKeyTable() -> [Int: HotKey] {
        if let testHotKeys { return testHotKeys }
        if let table = SymbolicHotKeys.read(GestureChords.hotKeyIDs) { return table }
        if !saidHotKeysMissing {
            saidHotKeysMissing = true
            print("Gestures: this macOS does not say what its keyboard shortcuts are; using macOS 27's own.")
        }
        return GestureChords.defaults
    }

    /// TEST ONLY: SILL_TEST_HOTKEYS, read once by a host that does not advertise: "defaults", or
    /// `ID=off` and `ID=KEYCODE:MODIFIERS` entries over them (GestureChords.testTable). A value that
    /// does not parse is ignored with one line.
    private static func testHotKeyTable() -> [Int: HotKey]? {
        guard let raw = ProcessInfo.processInfo.environment["SILL_TEST_HOTKEYS"], !raw.isEmpty else { return nil }
        guard let table = GestureChords.testTable(raw) else {
            print("SILL_TEST_HOTKEYS=\(raw) ignored: \"defaults\", or ID=off and ID=KEYCODE:MODIFIERS entries.")
            return nil
        }
        print("TEST: gestures use SILL_TEST_HOTKEYS=\(raw), not this Mac's keyboard shortcuts.")
        return table
    }

    // MARK: Catalog to clients

    /// The window list as each device is sent it (`broadcastList`, `sendCatalog`): in the off-console view
    /// (docs/off-console-plan.md) `view` is the view's list, with the windows and `offConsoleView`, for a device
    /// whose hello said it shows it, and `plain` the locked list for every other; else `view` is nil.
    private func listMessages(for connection: NWConnection? = nil) ->
        (view: StreamMessage?, plain: StreamMessage, grant: UUID?, lock: LockGate.Snapshot) {
        let lock = lockGate.snapshot
        let (plain, grant) = listMessage(for: connection, at: lock)
        guard lockGate.offConsoleView, lockReading == .offConsole else { return (nil, plain, grant, lock) }
        return (listMessage(at: lock, offConsoleView: true).message, plain, grant, lock)
    }

    private func listMessage(for connection: NWConnection? = nil, at lock: LockGate.Snapshot,
                             offConsoleView: Bool = false) -> (message: StreamMessage, grant: UUID?) {
        var list = WindowList(macName: macName, windows: catalog.infos, active: active, launchID: launchID,
                              hostVersion: hostVersion, protocol: SillProtocol.current,
                              gestures: TrackpadGesture.generation, clipboard: clipboard.advertised)
        // This host repeats a device's held key (KeyRepeat), so a device sends it a hardware keyboard's
        // characters as keys.
        let grant = connection.flatMap { advertiseUpload($0, at: lock, in: &list) }
        list.keyRepeat = KeyRepeat.generation
        // The devices' microphones: 1 while this host takes them, 0 while its switch is off or Sill Microphone is
        // not set up, nothing from a host without a receiver (the CLI); never while locked (LockPolicy.list).
        list.microphone = micAdvertised
        // The Desktop's stops (DesktopDisplays), with two or more: a device's button reads "Desktop 2" and
        // steps with kind 47, and VoiceOver names the stop. None from a synthetic host, whose Desktop is the
        // test pattern, but under SILL_TEST_DISPLAYS; none while locked or off console (LockPolicy.list).
        let stops = catalog.desktopCandidates
        if !synthetic || catalog.testDisplays != nil, stops.count > 1 {
            list.desktopDisplays = stops.count
            list.desktopDisplay = DesktopDisplays.number(of: catalog.desktopDisplayID, in: stops)
            list.desktopDisplayNames = stops.map { SafeText.label($0.name ?? "", limit: 64) }
        }
        // A locked Mac's list: no windows, no clipboard, `locked`, and off console `offConsole`
        // (LockPolicy); unlocked, as it is, byte for byte. Which went last, for `lockChanged`.
        let reading = grant == nil ? lockReading : lock.reading
        lockedListSent = reading.locked
        let message = StreamMessage(kind: .windowList, timestamp: Date().timeIntervalSince1970, isKeyframe: false,
                                    payload: Wire.encode(LockPolicy.list(list, reading: reading, offConsoleView: offConsoleView)))
        return (message, grant)
    }

    private func broadcastList() {
        if scopedWindowMode { sendScopedCatalog(); return }
        if fileSendHellos.isEmpty {
            let lists = listMessages()
            if let view = lists.view { server.broadcastList(view: view, plain: lists.plain) } else { server.broadcast(lists.plain) }
        } else {
            for connection in connections.values { sendFilesList(connection) }
        }
    }

    private func refreshFilesConsent(for fingerprint: Data?, invalidateLegacyGrant: Bool = true) {
        for (id, hello) in fileSendHellos where connections[id] === hello.connection
            && (fingerprint == nil || routes[id]?.fingerprint == fingerprint) {
            if invalidateLegacyGrant || hello.bindsGrant {
                server.revokeUploadGrant(for: id)
                fileReceiver.interrupt(id, reason: "unconsented")
            }
            // Scoped catalog publication can wait behind an inline edit. Rotate admission now.
            if hello.bindsGrant { _ = refreshUploadGrant(hello.connection, at: lockGate.snapshot) }
            sendFilesList(hello.connection)
        }
    }

    private func sendFilesList(_ connection: NWConnection) {
        if scopedWindowMode { publishPicker(ObjectIdentifier(connection)); return }
        let lists = listMessages(for: connection)
        if let grant = lists.grant { server.sendUploadList(lists.plain, to: connection, grant: grant, at: lists.lock) }
        else if let view = lists.view { server.sendList(view: view, plain: lists.plain, to: connection) }
        else { server.send(lists.plain, to: connection) }
    }

    private func uploadFolder(_ connection: NWConnection) -> String? {
        let id = ObjectIdentifier(connection)
        guard !synthetic, !shuttingDown, server.uploadAdmissionOpen,
              !revoked.contains(id), connections[id] === connection, connection.state == .ready,
              fileSendHellos[id]?.connection === connection, routes[id]?.encrypted == true,
              let pairing = macTerminalPairings[id], routes[id]?.fingerprint == pairing.fingerprint,
              let device = remote?.pairedDevice(for: pairing.fingerprint), device.pairedAt == pairing.pairedAt,
              device.allowFileReceive == true, let folder = remote?.fileFolder else { return nil }
        return folder
    }

    private func refreshUploadGrant(_ connection: NWConnection, at lock: LockGate.Snapshot) -> StreamServer.UploadGrant? {
        let id = ObjectIdentifier(connection)
        guard lock == lockGate.snapshot else { return nil }
        guard lock.reading == .unlocked, let hello = fileSendHellos[id],
              let folder = uploadFolder(connection), HostFileStore.validate(folder) else {
            server.revokeUploadGrant(for: id)
            return nil
        }
        guard let issued = server.issueUploadGrant(for: id, at: lock, bindsGrant: hello.bindsGrant) else { return nil }
        if issued.replaced { fileReceiver.interrupt(id) }
        return issued.grant
    }

    @discardableResult
    private func advertiseUpload(_ connection: NWConnection, at lock: LockGate.Snapshot, in list: inout WindowList) -> UUID? {
        guard let grant = refreshUploadGrant(connection, at: lock) else { return nil }
        list.hostFileReceive = UploadWire.generation
        guard grant.issuance != nil else { return nil }
        list.uploadGrant = grant.id.uuidString
        return grant.id
    }

    private func sendCatalog(to connection: NWConnection) {
        if scopedWindowMode {
            let id = ObjectIdentifier(connection)
            connections[id] = connection
            sendScopedList(to: connection)
            if let info = remote?.macInfoMessage() { server.send(info, to: connection) }
            return
        }
        let now = Date().timeIntervalSince1970
        // One reading for the whole catalog (the server's gate withholds the icons and apps anyway if the
        // Mac locks before they go).
        let shows = lockAllowed.appsAndIcons
        if shows {
            print("Catalog → \(connection.endpoint): \(catalog.infos.count) windows, \(catalog.allIcons.count) icons, \(catalog.installedApps.count) apps")
        } else {
            print("Catalog → \(connection.endpoint): no windows, icons or apps (this Mac is locked)")
        }
        sendFilesList(connection)
        // What the settings are, silently (the line above is the only one printed on connect). An
        // older device skips the kind. Recorded as what this connection was last sent, and only
        // then does it join the publishes: none goes out ahead of its window list, and the catalog
        // keeps its order (2, 16, 18).
        let id = ObjectIdentifier(connection)
        let state = settingsState(for: id)
        server.send(settingsMessage(state), to: connection)
        lastPublished[id] = state
        connections[id] = connection
        // Who this Mac is and how to reach it from afar (kind 18, signed), on both doors, only from
        // a host with an identity. An older device skips it too.
        if let info = remote?.macInfoMessage() { server.send(info, to: connection) }
        // The icons and the installed apps say what runs and what is installed: none while this Mac is
        // locked (LockPolicy); a device that connected then gets them at the unlock
        // (`sendWithheldAppsAndIcons`).
        if shows {
            appsAndIconsSent.insert(id)
            for (id, png) in catalog.allIcons {
                server.send(StreamMessage(kind: .appIcon, timestamp: now, isKeyframe: false,
                                          payload: ImageBlob.encodeIcon(bundleID: id, png: png)), to: connection)
            }
            server.send(StreamMessage(kind: .appList, timestamp: now, isKeyframe: false,
                                      payload: Wire.encode(catalog.installedApps)), to: connection)
        }
        // The cursor's shape says what is under it: none while locked (the gate withholds it too).
        if lockAllowed.pointer, let shape = cursorShapes.current {
            server.send(StreamMessage(kind: .cursorShape, timestamp: now, isKeyframe: false, payload: shape), to: connection)
        }
    }

    /// A locked Mac's placeholder size: the Desktop's display's shape from the catalog's last look, with no
    /// new ScreenCaptureKit call (LockPolicy.placeholderSize).
    private func placeholderSize() -> (width: Int, height: Int) {
        // A test host's shown stop under SILL_TEST_DISPLAYS (the main display while locked).
        if catalog.testDisplays != nil, let stop = catalog.desktopStop {
            return LockPolicy.placeholderSize(display: (Int(stop.frame.width), Int(stop.frame.height)))
        }
        return LockPolicy.placeholderSize(display: catalog.display.map { ($0.width, $0.height) })
    }

    // MARK: Settings to devices

    /// The last state each connection was sent: at connect (`sendCatalog`) and by each publish.
    /// Answers never touch it.
    private var lastPublished: [ObjectIdentifier: HostSettingsState] = [:]

    /// Connection `id`'s state (docs/remote-bundle-plan.md §5.4): the pair its controls set (the
    /// away quality for a device away), the home and away qualities with which one is the target
    /// (`away`, from a host with an identity, `remote`: SillHost --pairing alone too, where no
    /// connection is ever away), whether its key is paired (`sessionPaired`), and the rest shared. A
    /// pure function of the target, `awayWanted`, the connection's route, the status snapshot (its
    /// trust list too) and two constants (appKitLoop, whether the hook is set). The target changes
    /// only in `setTarget`, the snapshot only in `HostStatus.update`, and `awayWanted` only in
    /// `routesChanged`, which updates the snapshot with it; all three publish, so no change can be
    /// missed and none can stick. Never the
    /// pipeline's `awayRunning`: it changes in `adopt`, which publishes only through a snapshot
    /// change, and none comes while nothing streams.
    private func settingsState(for id: ObjectIdentifier, answering: Int? = nil) -> HostSettingsState {
        let t = target, s = status.snapshot
        let thisAway = routes[id]?.isAway ?? false
        // A report about the bitrate that runs while it is still the target's; one about a bitrate a
        // pick has just replaced is stale (the restart's reset clears it a moment later).
        let link = linkReports[id].flatMap { $0.bitrate == t.effective(away: awayWanted).bitrate ? $0 : nil }
        let away = remote.map { _ in
            AwayQuality(homeBitrate: t.bitrate, homeCaptureScale: Double(t.captureScale),
                        awayBitrate: t.awayBitrate, awayCaptureScale: Double(t.awayCaptureScale),
                        thisConnectionAway: thisAway, awayRunning: awayWanted)
        }
        var state = HostSettingsState(settings: t.streamSettings(away: thisAway),
                                 persistent: onDeviceSettingsChange != nil,
                                 virtualDisplayAvailable: appKitLoop,
                                 virtualDisplayNote: virtualDisplayNote(target: t, snapshot: s),
                                 softwareEncoder: s.softwareEncoder,
                                 stream: s.stream?.wire,
                                 answering: answering,
                                 away: away,
                                 link: link,
                                 audioNote: t.sendAudio ? s.audio?.note : nil,
                                 sessionPaired: sessionPaired(id))
        // The microphone's word for this connection (MicrophoneReceiver), while the list says `microphone`.
        if micAdvertised != nil { state.microphone = micStates[id] }
        return state
    }

    /// The receiver's kind 16 microphone for the connections whose microphone changed.
    private func micStatesChanged(_ states: [ObjectIdentifier: MicrophoneState?]) {
        for (id, s) in states { micStates[id] = s }
        publishSettings()
    }

    /// The receiver's word for the window list: the devices hear it at once.
    private func micAdvertisedChanged(_ value: Int) {
        guard micAdvertised != value else { return }
        micAdvertised = value
        broadcastList()
        publishSettings()
    }

    /// Whether connection `id`'s key is on this Mac's trust list now, as the status snapshot lists it
    /// (RemoteAccess publishes every change of the list, and each change publishes the settings): the
    /// one judgement both of what the connection may set (Direct Wireless, `DeviceSettings.accepted`)
    /// and of what its state says (`sessionPaired`, so the device's panel disables what the Mac would
    /// refuse). A pure function of the route and the snapshot, as `settingsState` is. False at the
    /// plain door (no key), for an unpaired key at a door that lets any device in, on a host without
    /// an identity (no list), and for a route not known.
    private func sessionPaired(_ id: ObjectIdentifier) -> Bool {
        let trusted = status.snapshot.remote?.paired.compactMap { Base64URL.decode($0.id) } ?? []
        return DeviceSettings.paired(key: routes[id]?.fingerprint, trusted: trusted)
    }

    /// The Mac's Virtual Display pane in its order (SettingsPanes.swift, `statusText`), without the
    /// permission lines: permissions are polled, not event-driven, and a missing one still reaches
    /// the device as the fallback reason on the next pick.
    private func virtualDisplayNote(target t: HostConfig, snapshot s: HostStatusSnapshot) -> String? {
        if !appKitLoop { return "Start SillHost with --virtual-display to use it." }
        if s.virtualDisplayAPIMissing, let p = s.virtualDisplayProblem { return "Not available on this version of macOS: \(p)" }
        guard t.virtualDisplay else { return nil }
        if let p = s.virtualDisplayProblem { return "Off for this session: \(p). Turn it off and on to try again." }
        if let f = s.lastStageFailure { return "The last window streamed where it is: \(f)" }
        return nil
    }

    private func settingsMessage(_ state: HostSettingsState) -> StreamMessage {
        StreamMessage(kind: .hostSettings, timestamp: Date().timeIntervalSince1970, isKeyframe: false,
                      payload: Wire.encode(state))
    }

    /// To every device whose catalog went out, its own state, when that differs from the last one
    /// it was sent. Prints nothing, so the CLI's output only changes when a device sends a change.
    private func publishSettings() {
        // Scoped darkening counts only paired, encrypted, unrevoked routes, so a trust-list change recomputes it.
        if scopedWindowMode { darkenSessions() }
        // The microphone follows the trust list (a device removed, or paired during its session) as kind 16 does.
        if let microphone {
            let micRecipient = publication.grant.flatMap { $0.microphone ? $0.recipient : nil }
            microphone.syncPaired(Dictionary(uniqueKeysWithValues: connections.keys.map {
                ($0, sessionPaired($0) && (!scopedWindowMode || $0 == micRecipient))
            }))
        }
        if scopedWindowMode {
            if let share = scopedShare, publication.grant != nil, share.publication.microphone {
                let id = share.publication.recipient
                var state = settingsState(for: id)
                state.stream = nil
                state.persistent = false
                state.virtualDisplayAvailable = false
                state.virtualDisplayNote = nil
                state.audioNote = nil
                state.away = nil
                state.link = nil
                guard state != lastPublished[id] else { return }
                lastPublished[id] = state
                server.sendScoped(settingsMessage(state), to: share.connection, generation: share.publication.generation)
            }
            return
        }
        var messages: [(NWConnection, StreamMessage)] = []
        for (id, connection) in connections {
            let state = settingsState(for: id)
            guard state != lastPublished[id] else { continue }
            lastPublished[id] = state
            messages.append((connection, settingsMessage(state)))
        }
        if !messages.isEmpty { server.send(each: messages) }
    }

    /// "iPad (iPad14,1)" once the device has sent its stats, its address until then.
    private func deviceName(_ connection: NWConnection) -> String {
        status.snapshot.devices.first { $0.id == ObjectIdentifier(connection) }?.name ?? "\(connection.endpoint)"
    }
}

@MainActor
extension StreamCoordinator {
    package var scopedRecipients: [ScopedRecipientChoice] {
        guard scopedWindowMode else { return [] }
        return connections.compactMap { id, connection in
            guard !revoked.contains(id), sessionPaired(id), connection.state == .ready,
                  let route = routes[id], let fingerprint = route.fingerprint else { return nil }
            let name = route.pairedName ?? "Paired device"
            let address = String(describing: connection.endpoint)
            return ScopedRecipientChoice(connection: connection, fingerprint: fingerprint,
                                         label: "\(name) · \(address)")
        }.sorted { $0.label < $1.label }
    }

    /// Whether this recipient's app said it plays a one-window share's app sound (the Mac's toggle shows why not).
    package func scopedAppAudioAvailable(for recipient: ScopedRecipientChoice) -> Bool {
        scopedAudioHellos[recipient.id] === recipient.connection
    }

    /// Paired, encrypted, unrevoked connected sessions that advertised `Hello.fileReceive == 1`.
    package var fileTransferRecipients: [ScopedRecipientChoice] {
        guard !shuttingDown, lockReading == .unlocked else { return [] }
        return connections.compactMap { id, connection in
            guard !revoked.contains(id), sessionPaired(id), connection.state == .ready,
                  fileReceiveHellos[id] === connection,
                  let route = routes[id], route.encrypted, let fingerprint = route.fingerprint else { return nil }
            let name = route.pairedName ?? "Paired device"
            let address = String(describing: connection.endpoint)
            return ScopedRecipientChoice(connection: connection, fingerprint: fingerprint,
                                         label: "\(name) · \(address)")
        }.sorted { $0.label < $1.label }
    }

    package var incomingFileStatus: IncomingFileStatus {
        lockGate.locked ? .idle : fileReceiver.status
    }
    package func dismissIncomingFile(_ token: UUID) { fileReceiver.dismiss(token) }
    package func revealIncomingFile(_ token: UUID) {
        guard case .saved(let current, let url) = incomingFileStatus, current == token else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    package var fileTransferStatus: FileTransferStatus { fileTransfer.status }

    package func startFileTransfer(fileURL: URL, to recipient: ScopedRecipientChoice) {
        let name = routes[recipient.id]?.pairedName ?? deviceName(recipient.connection)
        fileTransfer.start(fileURL: fileURL, to: recipient, recipientName: name) { [weak self] target in
            self?.fileTransferRecipientIsCurrent(target) == true
        }
    }

    package func cancelFileTransfer() {
        fileTransfer.cancelByUser()
    }

    package func dismissFileTransferStatus() {
        fileTransfer.dismissStatus()
    }

    private func fileTransferRecipientIsCurrent(_ recipient: ScopedRecipientChoice) -> Bool {
        let id = recipient.id
        return !shuttingDown && lockReading == .unlocked
            && !revoked.contains(id)
            && sessionPaired(id)
            && connections[id] === recipient.connection
            && recipient.connection.state == .ready
            && routes[id]?.fingerprint == recipient.fingerprint
            && routes[id]?.encrypted == true
            && fileReceiveHellos[id] === recipient.connection
    }

    fileprivate func handleFileTransfer(_ message: StreamMessage, from connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        guard !shuttingDown, lockReading == .unlocked, !revoked.contains(id),
              sessionPaired(id), connections[id] === connection,
              routes[id]?.encrypted == true, fileReceiveHellos[id] === connection else { return }
        if let op = message.payload.first, op >= FileTransfer.Op.updateCheck.rawValue {
            guard scopedWindowMode, !synthetic, let control = FileTransfer.Message.parse(message.payload) else { return }
            switch control {
            case .updateCheck(let check):
                let now = ProcessInfo.processInfo.systemUptime
                guard now - (viewerUpdateChecks[id] ?? -.infinity) >= 0.75 else { return }
                viewerUpdateChecks[id] = now
                let artifact = GalaxyUpdateDepot.staged()?.artifact
                server.sendFileTransfer(.updateInfo(.init(id: check.id, artifact: artifact)), to: connection)
                return
            case .updateDownload(let download):
                guard let recipient = fileTransferRecipients.first(where: { $0.connection === connection }) else { return }
                startGalaxyUpdate(download, to: recipient)
                return
            case .appleUpdateCheck(let check):
                guard let recipient = fileTransferRecipients.first(where: { $0.connection === connection }) else { return }
                offerAppleUpdate(check, to: recipient)
            case .appleUpdateInstall(let request):
                guard let recipient = fileTransferRecipients.first(where: { $0.connection === connection }) else { return }
                installAppleUpdate(request, for: recipient)
            default:
                return
            }
            return
        }
        fileTransfer.receive(message, from: connection)
    }

    private func startGalaxyUpdate(_ download: FileTransfer.UpdateDownload, to recipient: ScopedRecipientChoice) {
        let error: String
        if fileTransfer.status.isActive {
            error = "A file is already being sent. Try again when it finishes."
        } else if let staged = GalaxyUpdateDepot.staged(), staged.artifact.sha256 == download.sha256 {
            let name = routes[recipient.id]?.pairedName ?? deviceName(recipient.connection)
            fileTransfer.start(fileURL: staged.url, to: recipient, recipientName: name,
                               update: (download.id, staged.artifact)) { [weak self] target in
                self?.fileTransferRecipientIsCurrent(target) == true
            }
            return
        } else {
            error = "The Mac’s staged update changed. Check for an update again."
        }
        server.sendFileTransfer(.updateInfo(.init(id: download.id, error: error)), to: recipient.connection)
    }

    private func offerAppleUpdate(_ check: FileTransfer.AppleUpdateCheck, to recipient: ScopedRecipientChoice) {
        guard let stagedAppleUpdates,
              let foreground = server.viewerUpdateForeground(on: recipient.connection) else { return }
        let id = recipient.id
        let now = ProcessInfo.processInfo.systemUptime
        guard now - (viewerUpdateChecks[id] ?? -.infinity) >= 0.75 else { return }
        viewerUpdateChecks[id] = now
        appleUpdateOffers[id] = nil
        guard let paired = remote?.pairedDevice(for: recipient.fingerprint), let cable = paired.cableDevice,
              let config = stagedAppleUpdates().first(where: { CableLink.matchesAppleUDID($0.udid, cableDevice: cable) }) else {
            replyAppleUpdate(check.id, to: recipient, note: "Connect by cable once, add this device in the Mac’s iPhone & iPad Settings and stage an AppShare build.")
            return
        }
        guard config.build > check.build else {
            replyAppleUpdate(check.id, to: recipient, note: "This Mac has no newer AppShare build for this device.")
            return
        }
        let ticket = UUID().uuidString.lowercased()
        appleUpdateOffers[id] = PendingAppleUpdate(id: check.id, ticket: ticket, target: config,
                                                    pairedAt: paired.pairedAt, cableDevice: cable,
                                                    lock: lockGate.snapshot, foreground: foreground,
                                                    expires: now + 90)
        let offer = FileTransfer.AppleUpdateOffer(ticket: ticket, version: config.version, build: config.build)
        server.sendFileTransfer(.appleUpdateInfo(.init(id: check.id, offer: offer)), to: recipient.connection)
    }

    private func installAppleUpdate(_ request: FileTransfer.AppleUpdateInstall, for recipient: ScopedRecipientChoice) {
        guard let offer = appleUpdateOffers[recipient.id], offer.id == request.id, offer.ticket == request.ticket else { return }
        appleUpdateOffers[recipient.id] = nil
        let allowed: @MainActor () -> Bool = { [weak self] in
            guard let self, self.fileTransferRecipientIsCurrent(recipient), self.lockGate.snapshot == offer.lock,
                  self.server.viewerUpdateForeground(on: recipient.connection) == offer.foreground,
                  let paired = self.remote?.pairedDevice(for: recipient.fingerprint) else { return false }
            return paired.pairedAt == offer.pairedAt && paired.cableDevice == offer.cableDevice
        }
        guard ProcessInfo.processInfo.systemUptime < offer.expires, allowed(),
              offer.target.install(allowed, { [weak self] ok in
                  self?.replyAppleUpdate(request.id, to: recipient, note: ok
                      ? "AppShare was installed. Open the app again if it closes."
                      : "The Mac couldn’t install the update. Check iPhone & iPad in AppShare Settings on the Mac.")
              }) else {
            replyAppleUpdate(request.id, to: recipient, note: "The update could not start. Check for an update again when the device is ready.")
            return
        }
    }

    private func replyAppleUpdate(_ id: String, to recipient: ScopedRecipientChoice, note: String) {
        server.sendFileTransfer(.appleUpdateInfo(.init(id: id, note: note)), to: recipient.connection)
    }

    /// Kind 205 from the live grant's recipient: one step of a drag of the published divider. Anything that does not
    /// decode, or comes while the share cannot act, releases a stroke under way rather than leaving the button down.
    fileprivate func handleScopedDividerDrag(_ message: StreamMessage, share: ScopedWindowShare) {
        guard let divider = share.divider else { return }
        guard message.payload.count <= ScopedDividerDrag.maxPayloadBytes,
              let request = Wire.decode(ScopedDividerDrag.self, from: message.payload),
              scopedDividerRecipient(share), allowsScopedAX(share) else {
            divider.abortStroke()
            return
        }
        if divider.receive(request, allowsAction: { [weak self, weak share] in
            guard let self, let share else { return false }
            return self.scopedShare === share && self.scopedDividerRecipient(share) && self.allowsScopedAX(share)
        }) {
            capture.boostAdaptive(scope: share.publication.generation)
        }
    }

    /// Kind 222 from the live grant's recipient: one finished text stroke, replayed and released before return.
    fileprivate func handleScopedSelectDrag(_ message: StreamMessage, share: ScopedWindowShare) {
        guard message.payload.count <= ScopedSelectDrag.maxPayloadBytes,
              !share.backgroundPaused, !share.switchingSibling, !share.refitting,
              captureAllowed(), allowsScopedAX(share),
              ownsScopedControl(share, for: share.publication.recipient),
              let window = share.fitElement else { return }
        let drag = LiveScopedSelectDrag(
            window: window,
            pid: share.process.processIdentifier,
            windowID: share.window.windowID,
            frame: share.frame,
            launched: share.launched,
            sessionTap: share.usesPanelPointer,
            allowsAction: scopedActionAllowed(share),
            pointUncovered: { point, windowID, pid, expected in
                ScopedAXActions.pointUncovered(point, windowID: windowID, pid: pid,
                                               expectedBounds: expected, checkNotificationCenterOverlay: true)
            })
        if ScopedSelectDragDriver.replay(message.payload, grant: share.publication.generation,
                                         frame: share.frame, environment: drag, mouse: drag) {
            capture.boostAdaptive(scope: share.publication.generation)
        }
    }

    /// Kind 204 from the live grant's recipient: listen or stop, for this grant's token only.
    fileprivate func handleScopedAudioListen(_ message: StreamMessage, share: ScopedWindowShare) {
        guard message.payload.count <= ScopedAudioListen.maxPayloadBytes,
              let request = Wire.decode(ScopedAudioListen.self, from: message.payload),
              request.grant == share.publication.generation.uuidString.lowercased(),
              let subscription = UUID(uuidString: request.subscription),
              request.subscription == subscription.uuidString.lowercased(),
              scopedAudioHellos[share.publication.recipient] === share.connection,
              publication.setListening(request.listen, generation: share.publication.generation,
                                       subscription: subscription) else { return }
        print("Audio: \(deviceName(share.connection)) \(request.listen ? "listens to" : "stopped listening to") the approved app's sound.")
        audioFollow()
    }

    /// The share may also route the Mac's default input to AppShare Microphone (the person's opt-in).
    package var scopedDefaultInputAvailable: Bool { microphoneRoute != nil && scopedMicrophoneAvailable }

    package var scopedMicrophoneAvailable: Bool {
        target.deviceMicrophone && (micAdvertised ?? 0) > 0
    }

    // MARK: Capture readiness (CaptureAccessGate)

    /// What the Mac's panel and permission row show: `.checking` during an explicit query, an aged-out answer
    /// as `.unchecked`, and `.unavailable(.locked)` while the Mac is locked.
    package var captureReadiness: CaptureReadiness {
        guard lockReading == .unlocked else { return .unavailable(.locked) }
        if captureGate.readiness == .checking { return .checking }
        return captureGate.current(now: Self.captureNow())
    }

    /// Preflight or a fresh live `.ready`, never over a fresh refusal; no ScreenCaptureKit call.
    package var captureAccessEffective: Bool {
        captureGate.effectiveAccess(preflight: CGPreflightScreenCaptureAccess(), now: Self.captureNow())
    }

    /// Check Access, the local picker's Refresh: one bounded live ScreenCaptureKit query, then the eligible count.
    @discardableResult
    package func checkCaptureAccess() async -> CaptureReadiness {
        await scopedWindowsCheckingAccess().readiness
    }

    /// The local picker's Refresh: a live query first, so a false preflight does not hide windows macOS serves.
    package func scopedWindowsCheckingAccess() async -> (readiness: CaptureReadiness, windows: [ScopedWindowChoice]) {
        guard lockReading == .unlocked else { return (.unavailable(.locked), []) }
        _ = captureAllowed()                       // a preflight true→false is seen before the query
        let readiness = await runCaptureProbe(explicit: true)
        let token = captureGate.epoch
        guard readiness.accessGranted, lockReading == .unlocked else { return (captureReadiness, []) }
        let windows = await scopedWindows()
        captureGate.setEligible(windows.count, token: token)
        return (captureReadiness, windows)
    }

    /// The clock the gate ages answers on: it keeps counting while the Mac sleeps.
    private static func captureNow() -> TimeInterval { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000 }

    /// The cheap guard (no ScreenCaptureKit): preflight, else a fresh live `.ready`. A preflight seen true that
    /// reads false now is a genuine revocation: the published grant is revoked at once (no more frames leave),
    /// the verdict is dropped, and the live share's watch or input stops it; the next use asks macOS again.
    private func captureAllowed() -> Bool {
        switch captureGate.admit(preflight: CGPreflightScreenCaptureAccess(), now: Self.captureNow()) {
        case .allowed: return true
        case .notAllowed: return false
        case .revoked:
            print("Screen Recording: macOS no longer reports access; sharing stops until access is checked again.")
            if scopedShare != nil || mirrorCapture != nil { publication.revokeCurrent() }
            return false
        }
    }

    /// A bitrate-only away-video change (same fps and scale) goes to the encoder as it arrives, not on the next
    /// 350 ms watch tick, so an upward probe's pulse and its rollback start when the link judge decides them.
    /// Anything else (fps, scale, a refit, a paused or switching share) is left to the watch.
    @discardableResult
    private func applyAwayBitrateOnly(_ share: ScopedWindowShare) -> Bool {
        guard scopedShare === share, !share.refitting, !share.backgroundPaused, !share.switchingSibling,
              let target = share.awayVideoTarget, target != share.appliedAwayVideoTarget,
              let applied = share.appliedAwayVideoTarget, applied.fps == target.fps, applied.scale == target.scale,
              publication.grant == share.publication, lockReading == .unlocked, !switching, !shuttingDown,
              share.connection.state == .ready, captureAllowed(), let encoder else { return false }
        sessionLog.notice("net.adapt \(target.bitrate / 1000)k \(target.fps)fps scale=\(target.scale)")
        encoder.updateBitrate(target.bitrate)
        share.appliedAwayVideoTarget = target
        return true
    }

    /// The guard for a live share's watch: `captureAllowed`, and while the share stands on a live `.ready`
    /// alone (preflight false), a background query every few seconds; a refusal ends it, staleness too.
    private func scopedCaptureStillAllowed() -> Bool {
        guard captureAllowed() else { return false }
        if captureGate.wantsReverify(preflight: CGPreflightScreenCaptureAccess(), now: Self.captureNow()) {
            Task { @MainActor [weak self] in _ = await self?.runCaptureProbe(explicit: false) }
        }
        return true
    }

    /// A grant or a device's pick: the cheap guard, else one bounded live query. True only when macOS allows.
    private func requalifyCapture(until deadline: TimeInterval = .infinity) async -> Bool {
        if captureAllowed() { return true }
        guard deadline - pickerNow >= CaptureAccessGate.probeTimeout else { return false }
        let readiness = await runCaptureProbe(explicit: true)
        return readiness.accessGranted && captureAllowed()
    }

    /// One live query at a time (callers join the one in flight). A refusal revokes a published grant at once.
    private func runCaptureProbe(explicit: Bool) async -> CaptureReadiness {
        if let running = captureProbeTask { return await running.value }
        let token = captureGate.beginProbe(explicit: explicit)
        let probe = captureProbe
        let task = Task { @MainActor [weak self] () -> CaptureReadiness in
            let outcome = await probe(CaptureAccessGate.probeTimeout)
            guard let self else { return .unchecked }
            if self.captureGate.finishProbe(outcome, token: token, explicit: explicit, now: Self.captureNow()) {
                print("Screen Recording: macOS answered \(outcome) to AppShare’s capture check.")
            }
            if self.captureGate.verdict == .denied, self.scopedShare != nil || self.mirrorCapture != nil { self.publication.revokeCurrent() }
            return self.captureGate.verdict
        }
        captureProbeTask = task
        let result = await task.value
        if captureProbeTask == task { captureProbeTask = nil }
        return result
    }

    /// A stream that stopped, or would not start, because macOS refused.
    private func captureRefused() {
        captureGate.recordRefusal(now: Self.captureNow())
        if scopedShare != nil || mirrorCapture != nil { publication.revokeCurrent() }
    }

    package func scopedWindows() async -> [ScopedWindowChoice] {
        guard scopedWindowMode, lockReading == .unlocked, captureAllowed() else { return [] }
        await catalog.refreshWindows()
        guard lockReading == .unlocked else { return [] }
        return catalog.infos.compactMap { info in
            guard let window = catalog.window(id: info.id), window.isOnScreen, window.windowLayer == 0,
                  let pid = window.owningApplication?.processID,
                  let owner = NSRunningApplication(processIdentifier: pid), owner.activationPolicy == .regular,
                  !owner.isHidden, let launched = WindowOwnerLaunch(app: owner) else { return nil }
            return ScopedWindowChoice(info: info, owner: owner, launched: launched)
        }
    }

    // MARK: Headless window

    /// A confirmed list, or `.unknown` when CoreGraphics could not be read. Unknown is not an empty desktop.
    private enum HeadlessLook {
        case known(HeadlessWindowPolicy.Census, [String])
        case unknown
    }

    private func headlessCensus() -> HeadlessLook {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success else { return .unknown }
        var sightings: [DisplayTopology.Sighting] = []
        if count > 0 {
            var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
            guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return .unknown }
            for id in ids.prefix(Int(count)) {
                let displayRole = DesktopDisplays.role(vendor: CGDisplayVendorNumber(id),
                                                       product: CGDisplayModelNumber(id),
                                                       madeByStage: catalog.stageDisplayIDs.contains(id))
                sightings.append(.init(id: id, role: displayRole, online: true, active: CGDisplayIsActive(id) != 0))
            }
        }
        let census = HeadlessWindowPolicy.census(from: DisplayTopology.census(sightings, revision: displayLedger.revision))
        let tokens = sightings.map { "\($0.id):\($0.role):\($0.active)" }.sorted()
        displayLedger.noteLook(tokens)
        return .known(census, tokens)
    }

    /// The live display object, not its vendor. `ObjectIdentifier` is the object's address for
    /// this process; a later display that reuses the ID has a different one.
    private func headlessDisplayToken(_ display: VirtualDisplay) -> UInt64 {
        UInt64(UInt(bitPattern: ObjectIdentifier(display)))
    }

    /// Binds the stage's current display. Nil when the object, ID or revision cannot authorize it,
    /// or when two interrupted creates have latched the host.
    private func claimHeadlessDisplay() -> DisplayTopology.Claim? {
        guard let made = stage.display, made.isAlive, made.displayID != 0 else { return nil }
        let token = headlessDisplayToken(made)
        guard let claim = displayLedger.noteCreated(lane: .windowStage, object: token, id: made.displayID),
              displayLedger.authorizes(lane: .windowStage, object: token, id: made.displayID, revision: claim.revision) else {
            return nil
        }
        return claim
    }

    private func headlessClaimStillAuthorizes() -> Bool {
        guard let claim = headlessClaim, let made = stage.display, made.isAlive, made.displayID != 0 else { return false }
        return displayLedger.authorizes(lane: .windowStage, object: headlessDisplayToken(made),
                                        id: made.displayID, revision: claim.revision)
    }

    private static let headlessArmedKey = "appshare.headlessCreateArmed"
    private static let headlessFailuresKey = "appshare.headlessCreateFailures"

    private func loadCreateLatchIfNeeded() {
        guard !createLatchLoaded else { return }
        createLatchLoaded = true
        guard !synthetic else { return }
        var loaded = HeadlessWindowPolicy.CreateLatch(
            armed: UserDefaults.standard.bool(forKey: Self.headlessArmedKey),
            count: UserDefaults.standard.integer(forKey: Self.headlessFailuresKey))
        loaded.interruptedExit()
        createLatch = loaded
        persistCreateLatch()
        guard loaded.held else { return }
        displayLedger.noteInterruptedCreate()
        displayLedger.noteInterruptedCreate()
        if stage.disabledReason == nil {
            stage.disabledReason = "creating the display failed \(loaded.count) times"
        }
        status.update { $0.virtualDisplayProblem = stage.disabledReason }
    }

    private func persistCreateLatch() {
        guard !synthetic else { return }
        UserDefaults.standard.set(createLatch.armed, forKey: Self.headlessArmedKey)
        UserDefaults.standard.set(createLatch.count, forKey: Self.headlessFailuresKey)
    }

    private func noteCreate(_ event: HeadlessWindowPolicy.CreateEvent) {
        loadCreateLatchIfNeeded()
        switch event {
        case .armed: createLatch.arm()
        case .created: createLatch.created()
        case .failed: createLatch.creationFailed()
        case .disarmed: createLatch.disarmed()
        }
        persistCreateLatch()
        guard createLatch.held else { return }
        if !displayLedger.held {
            displayLedger.noteInterruptedCreate()
            displayLedger.noteInterruptedCreate()
        }
        stage.disabledReason = "creating the display failed \(createLatch.count) times"
        status.update { $0.virtualDisplayProblem = stage.disabledReason }
    }

    private func headlessAPIAvailable() -> Bool {
        if !headlessAPIChecked {
            headlessAPIChecked = true
            headlessAPIReady = VirtualDisplay.checkPrivateAPI().isEmpty
        }
        return headlessAPIReady
    }

    private func headlessGate() -> HeadlessWindowPolicy.Gate {
        loadCreateLatchIfNeeded()
        return HeadlessWindowPolicy.Gate(
            exactWindow: true,
            clientConnected: catalog.clientCount > 0 || scopedShare != nil || manualGrantsInFlight > 0,
            onConsole: lockReading != .offConsole,
            unlocked: lockReading == .unlocked,
            screenRecording: CGPreflightScreenCaptureAccess(),
            appKitLoop: appKitLoop,
            apiAvailable: headlessAPIAvailable(),
            synthetic: synthetic,
            permitsDisplay: headlessWindowPermitted,
            stageDisabled: stage.disabledReason != nil || displayLedger.held || createLatch.held)
    }

    /// The existing stage size for this approved window: the recipient's viewport through
    /// `VirtualStage.windowSize` and `envelope`, grown to the window's own size the way a staged
    /// window already is. Not a desktop size.
    private func headlessStageAsk(window: SCWindow, share: ScopedWindowShare) -> (size: CGSize, envelope: CGSize, stageWindow: CGSize, stageEnvelope: CGSize, mayFit: Bool)? {
        let stored = scopedViewports[share.publication.recipient]
        let mayFit = HeadlessWindowPolicy.mayFitWindow(
            control: share.publication.control,
            fitEnabled: stored?.connection === share.connection && stored?.viewport.fitSharedWindow == true)
        let own: CGSize
        if mayFit {
            own = share.liveBounds()?.size ?? window.frame.size
        } else if let live = HeadlessWindowPolicy.freshPositionSize(live: share.liveBounds()?.size) {
            own = live
        } else {
            return nil
        }
        let panel = mayFit ? stored?.viewport : nil
        let stageWindow = VirtualStage.windowSize(for: panel, own: own)
        let stageEnvelope = VirtualStage.envelope(for: panel, windowSize: stageWindow)
        var envelope = stageEnvelope
        // A sibling's outgoing window may still hold the record (full screen): it is not this window's size.
        if !(stage.isStaged && stage.placement?.windowID == window.windowID && stage.windowStillFullScreen) {
            envelope = CGSize(width: max(envelope.width, own.width), height: max(envelope.height, own.height))
        }
        return (stageWindow, envelope, stageWindow, stageEnvelope, mayFit)
    }

    private enum HeadlessPlacement {
        case inPlace
        /// The window's verified global bounds after it was placed.
        case staged(CGRect)
        case refused(String)
        /// This share still owns a stage. The caller suspends delivery before any window move.
        case needsSuspendedRestore
    }

    /// When no physical display works, place the approved window on the existing stage. The caller
    /// still captures it with `desktopIndependentWindow`. A refusal removes anything this attempt made.
    private func placeApprovedWindowIfHeadless(_ window: SCWindow, share: ScopedWindowShare,
                                               current: @escaping () -> Bool) async -> HeadlessPlacement {
        let started = ProcessInfo.processInfo.systemUptime
        let giveUp = HeadlessWindowPolicy.Watch.giveUp(started: started)
        while true {
            // A withdrawal of this grant's stage that is decided and not finished comes first. One that
            // someone is inside is waited for; it bounds its own waits. A parked one is this caller's to
            // run before it captures in place.
            if current() {
                switch HeadlessWindowPolicy.placeHold(headlessWithdrawalHold(generation: share.publication.generation)) {
                case .wait:
                    try? await Task.sleep(for: .milliseconds(Int(StageRelease.pollInterval * 1000)))
                    continue
                case .restore:
                    return .needsSuspendedRestore
                case .proceed:
                    break
                }
            }
            switch HeadlessWindowPolicy.placeEntry(current: current(), permitsDisplay: headlessWindowPermitted) {
            case .cancelled:
                // This wait has not acquired a display. One already on the stage belongs to its owner.
                if HeadlessWindowPolicy.cancelBeforeAcquireReleases() {
                    releaseHeadlessStageNow(keepingDisplay: scopedShare?.switchingSibling == true, cause: .disconnect)
                }
                return .refused("stopped")
            case .inPlace:
                if HeadlessWindowPolicy.retryWaitsForOwnedRelease(ownsDisplay: headlessOwnedStage || headlessDisplayIsOurs()) {
                    if ProcessInfo.processInfo.systemUptime < giveUp {
                        try? await Task.sleep(for: .milliseconds(50))
                        continue
                    }
                    return .needsSuspendedRestore
                }
                headlessWantedSince = nil
                return .inPlace
            case .consider:
                break
            }
            let now = ProcessInfo.processInfo.systemUptime
            let look = headlessCensus()
            let knownCensus: HeadlessWindowPolicy.Census?
            let displaysKnown: Bool
            switch look {
            case .unknown:
                knownCensus = nil
                displaysKnown = false
                headlessWantedSince = HeadlessWindowPolicy.noteHeadlessWant(
                    existing: headlessWantedSince, physical: 0, asleep: false, known: false, now: now)
            case .known(let census, let tokens):
                knownCensus = census
                displaysKnown = true
                let asleep = HeadlessWindowPolicy.screensAsleep(census)
                headlessWatch.saw(real: census.functioningPhysical, list: tokens, asleep: asleep, at: now)
                headlessWantedSince = HeadlessWindowPolicy.noteHeadlessWant(
                    existing: headlessWantedSince, physical: census.functioningPhysical,
                    asleep: asleep, known: true, now: now)
            }
            let decision = HeadlessWindowPolicy.publication(
                headlessGate(), functioningPhysical: knownCensus?.functioningPhysical ?? 0,
                make: headlessWatch.settleMake(confirmedEmptySince: headlessWantedSince,
                                               displaysKnown: displaysKnown, now: now),
                displaysKnown: displaysKnown)
            switch decision {
            case .inPlace:
                if HeadlessWindowPolicy.retryWaitsForOwnedRelease(ownsDisplay: headlessOwnedStage || headlessDisplayIsOurs()) {
                    return .needsSuspendedRestore
                }
                headlessWantedSince = nil
                return .inPlace
            case .refuse(let why):
                if (why == .notSettled || why == .asleep || why == .unknownDisplays), now + 0.05 < giveUp {
                    try? await Task.sleep(for: .milliseconds(200))
                    continue
                }
                if headlessOwnedStage || stage.isStaged || headlessDisplayIsOurs() {
                    await releaseHeadlessStageHome(cause: why == .offConsole ? .offConsole : .captureFailure)
                }
                return .refused(HeadlessWindowPolicy.refusalNote(why))
            case .stage:
                guard let ask = headlessStageAsk(window: window, share: share) else {
                    return .refused("The shared window has no live size.")
                }
                guard HeadlessWindowPolicy.usesStageSize(window: ask.size, envelope: ask.envelope,
                                                         stageWindow: ask.stageWindow, stageEnvelope: ask.stageEnvelope) else {
                    await releaseHeadlessStageHome(cause: .captureFailure)
                    return .refused("The shared window’s size didn’t match the stage.")
                }
                if headlessOwnedStage {
                    if stage.matches(windowID: window.windowID, size: ask.size), headlessClaimStillAuthorizes(),
                       let proved = provedHeadlessFrame(window, share: share) {
                        return .staged(proved)
                    }
                    if !headlessClaimStillAuthorizes() {
                        await releaseHeadlessStageHome(cause: .displayLost)
                        return .refused("The shared window’s display is no longer the one AppShare made.")
                    }
                }
                final class AttemptMark { var generation: Int?; var display: VirtualDisplay?; var token: UUID? }
                let attempt = AttemptMark()
                let token = UUID()
                headlessPrepareToken = token
                let claimsAtPrepare = headlessWithdrawalClaims
                let stillThisAttempt = { current() && self.headlessWindowPermitted }
                // Staging turned off, or a withdrawal took this prepare's release: the share goes on in
                // place from the top of the loop, which first lets that withdrawal finish.
                func goesOnInPlace() -> Bool {
                    HeadlessWindowPolicy.canceledPrepareContinues(
                        current: current(), siblingSwitch: scopedShare?.switchingSibling == true,
                        permitsDisplay: headlessWindowPermitted,
                        withdrawalClaimed: headlessWithdrawalClaims != claimsAtPrepare)
                }
                stage.onHeadlessDisplay = { [weak self] generation in
                    guard let self, self.headlessPrepareToken == token else { return }
                    attempt.generation = generation
                    attempt.display = self.stage.headlessBound
                    attempt.token = self.stage.acquisitionToken
                    guard stillThisAttempt() else { return }
                    self.headlessDisplayGeneration = generation
                }
                stage.onActualCreate = { [weak self] event in self?.noteCreate(event) }
                defer {
                    if headlessPrepareToken == token {
                        headlessPrepareToken = nil
                        stage.onHeadlessDisplay = nil
                        stage.onActualCreate = nil
                    }
                }
                // A window this attempt moved is never left on a display removed in the same step: the
                // attempt's own way out waits for it, under the attempt's token (`releaseHeadlessStageHome`).
                func releaseThisAttempt(keepingDisplay: Bool, cause: HeadlessWindowPolicy.Cause) async {
                    guard let generation = attempt.generation, let made = attempt.display, let acquired = attempt.token else { return }
                    if keepingDisplay {
                        releaseHeadlessStageNow(keepingDisplay: true, cause: cause,
                                                attemptGeneration: generation, attemptDisplay: made,
                                                attemptWindow: window.windowID, attemptToken: acquired)
                        return
                    }
                    await releaseHeadlessStageHome(cause: cause, attemptGeneration: generation, attemptDisplay: made,
                                                   attemptWindow: window.windowID, attemptToken: acquired)
                }
                do {
                    let stageScale = CaptureScale.effective(knob: captureScale, displayScale: CaptureScale.virtualDisplay)
                    let home = HeadlessWindowPolicy.stagedHome(preShare: stageHome(for: window.windowID), fitted: window.frame)
                    _ = try await stage.prepare(window: window, wanted: ask.size, envelope: ask.envelope,
                                                captureScale: stageScale, refreshHz: fps >= 24 ? fps : 60,
                                                home: home, exactWindow: true, fit: ask.mayFit,
                                                liveApprovedBounds: share.liveBounds, stillWanted: stillThisAttempt)
                    if !HeadlessWindowPolicy.retainsPreFitRecord(stagingSucceeded: true) {
                        _ = fits.take(window.windowID)
                    }
                    guard stillThisAttempt(), scopedShare?.switchingSibling != true else {
                        await releaseThisAttempt(keepingDisplay: scopedShare?.switchingSibling == true, cause: .stop)
                        if goesOnInPlace() { continue }
                        return .refused("stopped")
                    }
                    guard let claim = claimHeadlessDisplay() else {
                        await releaseThisAttempt(keepingDisplay: false, cause: .captureFailure)
                        return .refused("AppShare couldn’t prove the display it made for the shared window.")
                    }
                    headlessClaim = claim
                    headlessOwnedStage = true
                    guard let proved = provedHeadlessFrame(window, share: share) else {
                        await releaseThisAttempt(keepingDisplay: false, cause: .captureFailure)
                        return .refused("AppShare couldn’t prove the display it made for the shared window.")
                    }
                    sessionLog.notice("headless.staged win=\(window.windowID, privacy: .public)")
                    return .staged(proved)
                } catch let failure as VirtualStage.Failure {
                    if case .superseded = failure {
                        await releaseThisAttempt(keepingDisplay: scopedShare?.switchingSibling == true, cause: .stop)
                        if goesOnInPlace() { continue }
                        return .refused("stopped")
                    }
                    await releaseThisAttempt(keepingDisplay: false, cause: .captureFailure)
                    return .refused(failure.summary)
                } catch {
                    await releaseThisAttempt(keepingDisplay: false, cause: .captureFailure)
                    return .refused("The shared window couldn’t be placed on a display.")
                }
            }
        }
    }

    /// Global bounds of the approved window on the display this claim names. Nil when the identity does not prove it.
    private func provedHeadlessFrame(_ window: SCWindow, share: ScopedWindowShare) -> CGRect? {
        let recipient = share.publication.recipient
        let live = share.liveBounds()
        guard share.window.windowID == window.windowID,
              let owner = window.owningApplication?.processID, owner == share.process.processIdentifier,
              recipient == ObjectIdentifier(share.connection), connections[recipient] === share.connection,
              share.connection.state == .ready, !revoked.contains(recipient), sessionPaired(recipient),
              let made = stage.display, made.isAlive,
              HeadlessWindowPolicy.acceptPlacedFrame(
                liveIdentityFound: live != nil,
                onDisplay: live.map {
                    HeadlessWindowPolicy.provesPlacement(askedWindow: window.windowID, askedOwner: owner,
                                                         windowID: window.windowID, owner: owner,
                                                         live: $0, display: CGDisplayBounds(made.displayID))
                } ?? false),
              headlessClaimStillAuthorizes(),
              let live else { return nil }
        return live
    }

    private func headlessDisplayIsOurs() -> Bool {
        HeadlessWindowPolicy.releasesOwnedDisplay(
            ownsGeneration: headlessDisplayGeneration != nil && stage.displayGeneration == headlessDisplayGeneration,
            hasDisplay: stage.hasDisplay, hasPlacement: stage.isStaged)
    }

    private func applyPlacedFrame(_ global: CGRect, to share: ScopedWindowShare) {
        share.frame = global
        share.actions?.frame = global
        share.divider?.rebind(frame: global)
        updateScopedFit(share, to: global)
    }

    private func headlessEpochCurrent(_ share: ScopedWindowShare, epoch: UUID?) -> Bool {
        guard scopedShare === share, publication.grant == share.publication else { return false }
        if let epoch { return share.captureEpoch == epoch }
        return true
    }

    /// Stops delivery of this capture and keeps the grant reserved. False when the epoch is already gone,
    /// in which case nothing is restored.
    private func suspendMatchingCapture(_ share: ScopedWindowShare) -> Bool {
        guard let epoch = share.captureEpoch else { return false }
        return publication.endCapture(epoch, generation: share.publication.generation, recoverable: true)
    }

    /// Suspends this generation, including one capture already interrupted, then puts its window back.
    /// Does not start a pipeline. The caller waits for the installed epoch's first frame before going live.
    /// A parked withdrawal of this grant is the one it runs, with the token that one took.
    private func withdrawOwnedStage(_ share: ScopedWindowShare) async -> Bool {
        let generation = share.publication.generation
        guard let ownerGeneration = headlessDisplayGeneration, stage.display != nil,
              stage.displayGeneration == ownerGeneration else { return false }
        let off = publication.suspendDelivery(generation)
        guard HeadlessWindowPolicy.optOutWithdraws(
            ownsDisplay: true, generationHeld: publication.contains(generation), deliveryOff: off) else { return false }
        func consent() -> Bool {
            lockReading == .unlocked && !shuttingDown && !share.backgroundPaused && scopedShare === share
        }
        guard HeadlessWindowPolicy.mayRestoreOwnedStage(
            shareCurrent: scopedShare === share, generationHeld: publication.contains(generation),
            consent: consent(), ownerMatches: true) else { return false }
        guard let claim = claimHeadlessWithdrawal(generation: generation) else { return false }
        let released = await runHeadlessWithdrawal(claim, share: share, cause: .screenReturned)
        return HeadlessWindowPolicy.mayResumeInPlace(
            shareCurrent: scopedShare === share, generationHeld: publication.contains(generation),
            consent: consent(), displayReleased: released)
    }

    /// One restore of a suspended generation: the display goes home, then capture restarts in place and
    /// goes live after a current consent and the pipeline's first frame. `claimed`: the withdrawal its
    /// caller took, with the release token, in the call that decided it. A restore that may not run yet
    /// (the recipient is in the background, a start is still binding, another restore is restarting)
    /// parks that claim with its token for whoever may: the foreground, that start's placement, or the
    /// restore already at work, which takes it as its next turn.
    private func restoreSuspendedStageInPlace(_ share: ScopedWindowShare, cause: HeadlessWindowPolicy.Cause,
                                              claimed: HeadlessWithdrawalClaim?) async {
        let generation = share.publication.generation
        let fingerprint = routes[share.publication.recipient]?.fingerprint
        func consent() -> Bool {
            lockReading == .unlocked && !shuttingDown && !switching
                && !share.backgroundPaused && share.connection.state == .ready
        }
        func held() -> Bool { scopedShare === share && publication.contains(generation) }
        guard held(), consent(), let owner = claimHeadlessRestore(generation: generation) else {
            if let claimed { parkHeadlessWithdrawal(claimed) }
            return
        }
        defer { releaseHeadlessRestore(owner) }
        var claim = claimed
        while true {
            if claim == nil {
                switch headlessWithdrawalHold(generation: generation) {
                case .running: return                       // its holder restarts
                case .parked: claim = claimHeadlessWithdrawal(generation: generation)
                case .none: break
                }
            }
            if let mine = claim {
                claim = nil
                let released = await runHeadlessWithdrawal(mine, share: share, cause: cause)
                guard HeadlessWindowPolicy.mayResumeInPlace(
                    shareCurrent: scopedShare === share, generationHeld: publication.contains(generation),
                    consent: consent(), displayReleased: released) else { return }
            }
            guard headlessResumeOwed == generation, held(), consent() else { return }
            if HeadlessWindowPolicy.recoveryOwnsRestart(recoveryGeneration: scopedCaptureRecovery, shareGeneration: generation) {
                return
            }
            // A foreground asked for this restart. What a foreground reads is read here, with every
            // withdrawal of this turn returned: the exact window still listed on screen, and its frame.
            if headlessForegroundOwed == generation {
                guard let bounds = HeadlessWindowPolicy.resumeBounds(live: share.liveBounds()) else {
                    stopScopedShare(reason: "resume.windowBounds", windowSwitch: false)
                    return
                }
                // Home: the frame is read as any foreground reads it. Still staged: the placement binds it.
                if !(headlessOwnedStage || headlessDisplayIsOurs()) { applyPlacedFrame(bounds, to: share) }
            }
            share.refitting = true
            scopedStarting = generation
            scopedStartingEpoch = nil
            let retiringEpoch = streamCallbackEpoch
            let retiringStream = capture.currentStream
            var installed: UUID?
            func retireReservation() {
                let reserved = scopedStarting == generation
                let ended = scopedShare == nil
                let matches = installed.map { share.captureEpoch == $0 } ?? false
                if HeadlessWindowPolicy.retiresOwnedReservation(
                    held: reserved, installed: installed, liveReservation: scopedStartingEpoch, currentEpoch: share.captureEpoch) {
                    scopedStarting = nil
                    if scopedStartingEpoch == installed { scopedStartingEpoch = nil }
                }
                if HeadlessWindowPolicy.retiresLocalCapture(reservationHeld: reserved && matches, shareEnded: ended, epochMatches: matches) {
                    if let installed, streamCallbackEpoch == installed {
                        finishScopedCapture(epoch: installed, stream: capture.currentStream)
                    } else {
                        finishScopedCapture(epoch: retiringEpoch, stream: retiringStream)
                    }
                }
            }
            let restarted = await restartScopedCapture(for: share, bounds: share.frame, recovering: true, current: {
                self.scopedShare === share && self.publication.contains(share.publication.generation) && consent()
                    && !Task.isCancelled
            }, epochInstalled: {
                installed = $0
                if self.scopedStarting == generation { self.scopedStartingEpoch = $0 }
            })
            share.refitting = false
            let boundsMatch = share.liveBounds() == share.frame
            let recipientCurrent = fingerprint.map {
                scopedRecipientIsCurrent(.init(connection: share.connection, fingerprint: $0,
                                               label: deviceName(share.connection)))
            } ?? false
            if let installed,
               HeadlessWindowPolicy.mayActivateInstalled(
                restarted: restarted, epochMatches: share.captureEpoch == installed,
                consent: held() && consent() && !Task.isCancelled && recipientCurrent && captureAllowed(),
                frameReady: capture.hasCompleteFrame, boundsMatch: boundsMatch),
               publication.activateCapture(installed, generation: generation) {
                let live = HeadlessWindowPolicy.scopedGenerationLive(
                    activated: true, boundsMatch: boundsMatch, mirror: false, catalog: true)
                for step in live {
                    switch step {
                    case .settle:
                        headlessResumeSettled(share)
                    case .publishCatalog:
                        sendScopedCatalog()
                    }
                }
                if let encoder { capture.recoverKeyframe(using: encoder) }
                retireReservation()
                return
            }
            // Not live. Staging turned on and off again during that restart leaves a withdrawal of the
            // display it made: this restore's next turn. So does a pause and a return that both crossed
            // it, or a foreground restart that took the epoch for a grant that was no longer live.
            let turn = HeadlessWindowPolicy.restoreTurn(
                hold: headlessWithdrawalHold(generation: generation), held: held(), consent: consent(),
                installedIsCurrent: scopedShare === share && installed != nil && share.captureEpoch == installed,
                resumeOwed: headlessResumeOwed == generation)
            switch turn {
            case .again:
                retireReservation()
                continue
            case .leave:
                retireReservation()
                return
            case .stop:
                stopScopedShare(reason: cause == .stop ? "headless.optOut" : "headless.screenReturned", windowSwitch: false)
                retireReservation()
                return
            }
        }
    }

    /// `stopScopedShare` cannot await. The window goes home, then the display is removed
    /// (`VirtualStage.release`). A sibling keeps the display for the next approved window.
    /// A display this attempt created is removed even when no window was recorded on it.
    private func releaseHeadlessStageNow(keepingDisplay: Bool, cause: HeadlessWindowPolicy.Cause,
                                         attemptGeneration: Int? = nil, attemptDisplay: VirtualDisplay? = nil,
                                         attemptWindow: UInt32? = nil, attemptToken: UUID? = nil) {
        guard ownsHeadlessRelease(cause: cause, attemptGeneration: attemptGeneration, attemptDisplay: attemptDisplay,
                                  attemptWindow: attemptWindow, attemptToken: attemptToken) else { return }
        if keepingDisplay {
            // A window in a full-screen Space keeps its record: the sibling's prepare takes it out of full
            // screen and waits for it to be home before it reuses or replaces the display.
            stage.releaseWindowForSibling()
            return
        }
        headlessOwnedStage = false
        headlessWantedSince = nil
        headlessClaim = nil
        headlessDisplayGeneration = nil
        displayLedger.tearDown(displayTearDown(cause), lane: .windowStage)
        stage.release()
    }

    /// Whether the stage is this caller's to release: an attempt names the display, generation and token
    /// it acquired and the window it placed; anyone else needs the coordinator's own books.
    private func ownsHeadlessRelease(cause: HeadlessWindowPolicy.Cause, attemptGeneration: Int?,
                                     attemptDisplay: VirtualDisplay?, attemptWindow: UInt32?, attemptToken: UUID?) -> Bool {
        guard HeadlessWindowPolicy.mustRelease(cause) else { return false }
        let owns: Bool
        if let attemptGeneration, let attemptDisplay, let attemptToken {
            let sameWindow = stage.placement.map { attemptWindow == nil || $0.windowID == attemptWindow } ?? true
            if let placed = stage.placement, let attemptWindow, placed.windowID != attemptWindow { return false }
            owns = HeadlessWindowPolicy.mayReleaseAcquired(
                attemptToken: attemptToken, stageToken: stage.acquisitionToken,
                sameObject: stage.display === attemptDisplay,
                sameGeneration: stage.displayGeneration == attemptGeneration,
                sameWindow: sameWindow)
        } else if attemptToken != nil {
            owns = false
        } else {
            owns = headlessDisplayGeneration != nil && stage.displayGeneration == headlessDisplayGeneration
        }
        guard headlessOwnedStage || HeadlessWindowPolicy.releasesOwnedDisplay(
            ownsGeneration: owns, hasDisplay: stage.hasDisplay, hasPlacement: stage.isStaged) else { return false }
        return attemptGeneration == nil || owns
    }

    /// The placement's own ways out, which can wait: the same proof as `releaseHeadlessStageNow`, then the
    /// stage's one withdrawal. The window leaves full screen and goes home, and the display is removed
    /// once the window server shows the window off it or `StageRelease.commitDeadline` has passed. It
    /// runs under the attempt's proven token or takes a new one for coordinator-owned cleanup.
    /// Stop or a successor that takes the token ends this wait; Quit removes the display itself.
    private func releaseHeadlessStageHome(cause: HeadlessWindowPolicy.Cause,
                                          attemptGeneration: Int? = nil, attemptDisplay: VirtualDisplay? = nil,
                                          attemptWindow: UInt32? = nil, attemptToken: UUID? = nil) async {
        guard ownsHeadlessRelease(cause: cause, attemptGeneration: attemptGeneration, attemptDisplay: attemptDisplay,
                                  attemptWindow: attemptWindow, attemptToken: attemptToken),
              liveHeadlessWithdrawal() == nil else { return }
        guard let made = stage.display else {
            releaseHeadlessStageNow(keepingDisplay: false, cause: cause, attemptGeneration: attemptGeneration,
                                    attemptDisplay: attemptDisplay, attemptWindow: attemptWindow, attemptToken: attemptToken)
            return
        }
        let generation = stage.displayGeneration
        let token = attemptToken ?? stage.takeReleaseOwnership()
        let window = stage.placement?.windowID
        func holds() -> Bool {
            HeadlessWindowPolicy.holdsTransferredRelease(
                stopToken: token, stageToken: stage.acquisitionToken, sameObject: stage.display === made)
                && stage.displayGeneration == generation
        }
        if let window { await stage.leaveFullScreenIfNeeded(ownedWindow: window) }
        guard holds() else { return }
        await stage.releaseOwnedHome(display: made, generation: generation, window: window,
                                     requireWindow: window != nil, token: token)
        guard stage.acquisitionToken == token else { return }
        if stage.display === made, !made.isAlive { stage.release() }     // a dead object: nothing to wait on
        guard stage.display == nil else { return }
        headlessOwnedStage = false
        headlessWantedSince = nil
        headlessClaim = nil
        headlessDisplayGeneration = nil
        displayLedger.tearDown(displayTearDown(cause), lane: .windowStage)
    }

    private func displayTearDown(_ cause: HeadlessWindowPolicy.Cause) -> DisplayTopology.Cause {
        switch cause {
        case .stop: return .stop
        case .disconnect: return .disconnect
        case .offConsole: return .offConsole
        case .captureFailure: return .captureFailure
        case .screenReturned: return .screenReturned
        case .displayLost: return .displayLost
        }
    }

    private func headlessReleaseCause(_ reason: String) -> HeadlessWindowPolicy.Cause {
        if lockReading == .offConsole || reason == "headless.offConsole" { return .offConsole }
        if reason.contains("disconnect") { return .disconnect }
        if reason.contains("capture") || reason.contains("headless.displayLost") { return .captureFailure }
        return .stop
    }

    /// The Mac's own choice (Share One Window…): it supersedes every device's sheet, offer, pick in flight
    /// and handoff, and Stop (or a lock, sleep or quit) while it is under way ends it before it publishes.
    package func grantScopedWindow(_ choice: ScopedWindowChoice, to recipient: ScopedRecipientChoice,
                                   pointer: Bool, terminal: Bool, clipboard shareClipboard: Bool,
                                   microphone shareMicrophone: Bool, appAudio shareAppAudio: Bool = false,
                                   defaultInput: Bool = false) async -> Bool {
        guard !sharingOneWindow else { return false }
        cancelBackgroundHold()
        manualGrantsInFlight += 1          // first, so the lists cancelPicker republishes carry no picker
        cancelPicker()
        let epoch = grantEpoch
        defer {
            manualGrantsInFlight -= 1
            pickerChanged()                // the others' lists follow the outcome
        }
        return await performScopedGrant(choice, to: recipient, pointer: pointer, terminal: terminal,
                                        clipboard: shareClipboard, microphone: shareMicrophone,
                                        appAudio: shareAppAudio, defaultInput: defaultInput, keepConnectionOnAbort: false,
                                        focusPickedWindow: true,
                                        stillWanted: { [weak self] in self?.grantEpoch == epoch })
    }

    private static let unidentifiedScopedWindowNote = "AppShare couldn’t identify the window for control. Select it again with a unique title."

    /// `stillWanted` is judged after every await up to the grant's publication: false (Stop, a lock, a revoked
    /// pick) ends it, and nothing of it reaches a device. `keepConnectionOnAbort`: a device's own pick that
    /// fails leaves its session open, so its list can carry the terminal `denied`.
    private func performScopedGrant(_ choice: ScopedWindowChoice, to recipient: ScopedRecipientChoice,
                                    pointer: Bool, terminal: Bool, clipboard shareClipboard: Bool,
                                    microphone shareMicrophone: Bool, appAudio shareAppAudio: Bool,
                                    defaultInput: Bool, keepConnectionOnAbort: Bool, sameTicketRetry: Bool = false,
                                    requestAutomationPermission: Bool = true,
                                    focusPickedWindow: Bool = false, refreshPickedInfo: Bool = false,
                                    retryPickerCatalog: Bool = false, beforeFocus: (() -> Bool)? = nil,
                                    replacing previous: ScopedWindowShare? = nil, closingPrevious: Bool = false,
                                    restoring: (reservation: UUID, windowID: UInt32, follow: CatalogWindows.ScopedFollow,
                                                defaultInputFromPicker: Bool)? = nil,
                                    reconnecting hold: ScopedBackgroundHold? = nil,
                                    validateReplacement: () -> Bool = { true },
                                    terminalPreflightRefused: () -> Void = {},
                                    reportFailure: (AgentAppReveal.Stage) -> Void = { _ in },
                                    stillWanted: @escaping () -> Bool) async -> Bool {
        let grantLock = lockGate.snapshot
        func wanted() -> Bool {
            stillWanted() && !Task.isCancelled && !shuttingDown
                && (viewerModeOwner == nil || viewerModeOwner == recipient.id)
                && (viewerModes[recipient.id] == nil || viewerModes[recipient.id]?.selected?.mode == .windows)
                && grantLock.reading == .unlocked && lockGate.snapshot == grantLock && scopedRecipientIsCurrent(recipient)
        }
        func mayLook() -> Bool {
            guard wanted() else { return false }
            if let previous {
                return scopedShare === previous && !previous.backgroundPaused && (closingPrevious || !previous.refitting)
                    && (closingPrevious || publication.grant == previous.publication)
            }
            if let restoring {
                return choice.id == restoring.windowID && scopedShare == nil && scopedStarting == restoring.reservation
            }
            if let hold, lastScopedGeneration != hold.generation { return false }
            return !sharingOneWindow
        }
        let preflight = ScopedGrantPreflight(replacing: previous != nil)
        func notePreflight(_ note: String?) {
            preflight.report(note) { scopedWindowNote = $0 }
        }
        notePreflight(nil)
        let requiredTitle = ExactWindowGrant.requiredTitle(choice.info.title, windowID: choice.id,
                                                           restoring: restoring?.windowID)
        func notePicker(_ reason: ExactWindowGrant.Reason) {
            let note: String?
            switch reason {
            case .lock:
                guard lockReading != .unlocked else { return }
                note = keepConnectionOnAbort ? CaptureReadiness.unavailable(.locked).deviceNote
                    : CaptureReadiness.unavailable(.locked).detail
            case .route:
                note = "The device connection changed. Reconnect to choose a window."
            case .access:
                reportFailure(captureGate.verdict == .denied ? .captureDenied : .unavailable)
                note = keepConnectionOnAbort ? captureReadiness.deviceNote : captureReadiness.detail
            case .vanished:
                reportFailure(.grantVanished)
                note = ExactWindowGrant.staleNote
            case .retitled:
                reportFailure(.staleWindow)
                note = "The window’s title changed. Refresh the list to choose it again."
            case .bounds:
                reportFailure(.grantProofBounds)
                note = "The Mac couldn’t confirm the window’s position. Refresh the list to try again."
            }
            notePreflight(note)
            print("Choose App: picker \(reason.rawValue)")
        }
        func noteExactStop() {
            if lockReading != .unlocked { notePicker(.lock) }
            else if !scopedRecipientIsCurrent(recipient) { notePicker(.route) }
        }
        guard scopedWindowMode, mayLook(), #available(macOS 14.2, *) else { noteExactStop(); return false }
        // ScreenCaptureKit decides, not a false preflight alone (CaptureAccessGate).
        guard await requalifyCapture() else {
            if mayLook() {
                notePicker(.access)
                let end: DarkenPolicy.AttemptEnd = captureGate.verdict == .denied ? .captureDenied : .permissions
                noteDarkenAttemptEnded(end, shareExists: scopedShare != nil, replacing: previous != nil)
            } else { noteExactStop() }
            return false
        }
        func noteLookup(_ failure: AgentAppReveal.Failure?) {
            if let failure { reportFailure(failure.stage) }
            notePreflight(failure?.note)
        }
        let initial: (content: SCShareableContent?, failure: AgentAppReveal.Failure?)
        if retryPickerCatalog {
            let look: AgentAppReveal.Look<SCShareableContent, Never> = await AgentAppReveal.poll(
                until: pickerNow + CaptureAccessGate.probeTimeout, probeTimeout: CaptureAccessGate.probeTimeout,
                now: { pickerNow }, current: mayLook, pause: { try? await Task.sleep(for: .seconds($0)) }
            ) { timeout in
                let (content, failure) = await lookupPickerContent(timeout: timeout, wanted: mayLook)
                return .init(choice: content, failure: failure, retryLookup: content == nil && captureAllowed())
            }
            initial = (look.choice, look.failure)
        } else {
            initial = await lookupPickerContent(timeout: CaptureAccessGate.probeTimeout, wanted: mayLook)
        }
        guard mayLook() else { noteExactStop(); return false }
        guard var content = initial.content else {
            noteLookup(initial.failure)
            if mayLook() {
                noteDarkenAttemptEnded(.initialCapture, shareExists: scopedShare != nil, replacing: previous != nil)
            }
            return false
        }
        // The disclosed window only. A lock, a lost route, or a capture refusal is not "that window is gone",
        // and a transient miss retries this same id. Another window of the same app is never substituted.
        // The budget is monotonic (pickerNow). A re-read cannot run past the time still left in it.
        let settleUntil = pickerNow + ExactWindowGrant.settleBudget
        var attempts = 0
        var foundWindow: SCWindow?
        var foundShare: ScopedWindowShare?
        /// True when `content` is a newer snapshot. False when a note is already set. Nil when no monotonic
        /// time remains, so the caller classifies this snapshot as the last one.
        func again() async -> Bool? {
            guard mayLook() else { noteExactStop(); return false }
            let remaining = settleUntil - pickerNow
            guard remaining > 0 else { return nil }
            let pause = min(ExactWindowGrant.retryPause, remaining)
            if pause > 0 { try? await Task.sleep(for: .milliseconds(Int((pause * 1000).rounded()))) }
            guard mayLook() else { noteExactStop(); return false }
            let budget = settleUntil - pickerNow
            guard budget > 0 else { return nil }
            let (next, failure) = await lookupPickerContent(timeout: min(CaptureAccessGate.probeTimeout, budget),
                                                            wanted: mayLook)
            guard mayLook() else { noteExactStop(); return false }
            guard let next else {
                noteLookup(failure)
                noteDarkenAttemptEnded(.initialCapture, shareExists: scopedShare != nil, replacing: false)
                return false
            }
            content = next
            return true
        }
        while foundShare == nil {
            attempts += 1
            guard mayLook() else { noteExactStop(); return false }
            let facts = Self.exactWindowFacts(choice: choice, requiredTitle: requiredTitle, windows: content.windows,
                                              locked: lockReading != .unlocked,
                                              routeCurrent: scopedRecipientIsCurrent(recipient),
                                              captureAllowed: captureAllowed())
            let last = attempts >= ExactWindowGrant.maxLooks || pickerNow >= settleUntil
            switch ExactWindowGrant.decide(facts, lastAttempt: last) {
            case .grant:
                // Decide only nominates this id. Publication waits until the last live-bounds read still
                // proves that owner, window, any required title, and the capture frame. A nil or different rect is
                // retried or refused here and is not handed to Accessibility or capture.
                switch Self.proveExactWindow(choice, requiredTitle: requiredTitle, in: content.windows, recipient: recipient,
                                             clipboard: shareClipboard,
                                             microphone: shareMicrophone && scopedMicrophoneAvailable,
                                             control: pointer || terminal, appAudio: shareAppAudio,
                                             audioDisplay: WindowCatalog.mainDisplay(in: content.displays),
                                             refreshPickedInfo: refreshPickedInfo) {
                case .proved(let found, let made):
                    foundWindow = found
                    foundShare = made
                case .reject(let reason):
                    if last { notePicker(reason); return false }
                    switch await again() {
                    case true: continue
                    case false: return false
                    case nil: notePicker(reason); return false
                    }
                }
            case .retrySame:
                switch await again() {
                case true: continue
                case false: return false
                case nil:
                    if case .refuse(let reason) = ExactWindowGrant.decide(facts, lastAttempt: true) {
                        notePicker(reason)
                        if case .access = reason {
                            noteDarkenAttemptEnded(.permissions, shareExists: scopedShare != nil, replacing: false)
                        }
                    }
                    return false
                }
            case .refuse(let reason):
                notePicker(reason)
                if case .access = reason {
                    noteDarkenAttemptEnded(.permissions, shareExists: scopedShare != nil, replacing: false)
                }
                return false
            }
        }
        let windowFound = foundWindow
        let shareFound = foundShare
        let replacementOK = validateReplacement()
        let stillLooking = mayLook()
        guard let window = windowFound, let share = shareFound, replacementOK, stillLooking else {
            if stillLooking {
                noteDarkenAttemptEnded(.initialCapture, shareExists: scopedShare != nil, replacing: previous != nil)
            }
            return false
        }
        share.pointerRequested = pointer
        if let previous, previous.connection === share.connection, previous.launched == share.launched,
           previous.process.processIdentifier == share.process.processIdentifier {
            share.siblingPreviewsEnabled = previous.siblingPreviewsEnabled
        }
        let catalog = scopedSiblings(in: content, share: share)
        share.siblings = catalog.filter { $0.id != choice.id }.sorted { $0.id < $1.id }
        let startup = share.publication.generation
        func bind() {
            if pointer, let hold, let fit = hold.fit,
               fits.entries[choice.id] == nil, choice.id == hold.windowID, share.launched == hold.launched,
               share.process.processIdentifier == hold.owner.processIdentifier, share.liveBounds() == share.frame,
               (fit.owns(share.frame) || (fit.pendingUntil.map { ContinuousClock.now < $0 } == true
                    && WindowRestore.same(share.frame, fit.placement.originalFrame))),
               let exact = sizer.scopedElement(for: window), CFEqual(exact, fit.placement.element),
               !WindowSizer.isFullScreen(exact), share.liveBounds() == share.frame {
                fits.fitted(choice.id, handle: fit.placement, before: fit.placement.originalFrame,
                            after: fit.record.set, asked: fit.record.asked)
                share.pendingFitUntil = fit.pendingUntil
            }
            lastScopedGeneration = startup
            scopedShare = share
            noteDarkenShareBegan()
            publication.prepare(share.publication)
            scopedStarting = startup
            switching = true
        }
        if previous == nil { bind() }
        defer {
            if scopedStarting == startup {
                // Hold the capture slot until the sibling task has either restored the last window
                // under a fresh generation or finished cleaning up the failed start.
                if previous == nil || scopedShare != nil {
                    scopedStarting = nil
                    switching = false
                    if scopedShare == nil { finishScopedCapture() }
                }
            }
        }
        func abort(_ stage: AgentAppReveal.Stage? = nil) -> Bool {
            if let stage {
                reportFailure(stage)
            } else if captureGate.verdict == .denied {
                reportFailure(.captureDenied)
            }
            if scopedShare === share {
                let cause = DarkenPolicy.startupStopReason(
                    locked: lockReading != .unlocked, recipientCurrent: scopedRecipientIsCurrent(recipient),
                    stage: stage?.rawValue, captureDenied: captureGate.verdict == .denied,
                    sameTicketRetry: sameTicketRetry)
                stopScopedShare(reason: cause,
                                windowSwitch: false, keepConnection: keepConnectionOnAbort && lockReading == .unlocked
                                    && scopedRecipientIsCurrent(recipient),
                                preserveOnScreenLock: lockReading == .screenLocked)
            }
            return false
        }
        func fitCurrent() -> Bool {
            if let previous, scopedShare === previous { return mayLook() && captureAllowed() }
            return wanted() && scopedShare === share && !share.backgroundPaused && captureAllowed()
                && publication.contains(startup)
        }
        func controlFailure() -> AgentAppReveal.Stage? {
            guard fitCurrent() else {
                return captureGate.verdict == .denied ? .captureDenied : .unavailable
            }
            guard let bounds = share.liveBounds() else { return .grantVanished }
            return bounds == share.frame ? nil : .grantBounds
        }
        func controlCurrent() -> Bool { controlFailure() == nil }
        let terminalUnavailableNote = "iTerm2 keyboard unavailable. Reopen the share and check iTerm2’s Python API and AppShare’s Automation permission if it still won’t open."
        if terminal {
            share.terminalRequested = true
            let connection = share.connection
            let previousGeneration = previous?.publication.generation
            let hadTerminalInput = previous?.terminal != nil
            let resolution = await ITermSessionInput.resolve(
                windowID: window.windowID, process: share.process, askPermission: requestAutomationPermission,
                canResolve: { [publication, lockGate] in
                    guard lockGate.snapshot == grantLock, connection.state == .ready else { return false }
                    if let previousGeneration { return closingPrevious || publication.contains(previousGeneration) }
                    return publication.contains(startup)
                },
                canDispatch: { [publication, lockGate] in
                    publication.contains(startup) && lockGate.established && lockGate.reading == .unlocked
                        && connection.state == .ready
                })
            if resolution.blocksGrant(askPermission: requestAutomationPermission,
                                      hadTerminalInput: hadTerminalInput) {
                terminalPreflightRefused()
                if fitCurrent() {
                    notePreflight("Terminal input is unavailable. Check iTerm2’s API and Automation permissions, or turn off terminal input to share the window.")
                }
                if scopedShare === share {
                    // The manual terminal grant can be retried on the current connection.
                    let cause = DarkenPolicy.preflightStopReason(
                        locked: lockReading != .unlocked, recipientCurrent: scopedRecipientIsCurrent(recipient))
                    sessionLog.notice("share.stop reason=\(cause, privacy: .public) win=\(share.window.windowID, privacy: .public) cutConnection=false")
                    publication.revoke(startup)
                    scopedShare = nil
                    noteDarkenShareEnded(reason: cause, windowSwitch: false)
                }
                return false
            }
            share.terminalBinding = resolution
            share.terminal?.onFailure = { [weak self, weak share] in
                guard let self, let share, self.scopedShare === share else { return }
                share.terminalBinding = .unavailable
                self.scopedWindowNote = "Terminal input paused. Stop sharing and approve the iTerm2 window again."
                self.sendScopedCatalog()
            }
        }
        var controlNote: String?
        // The recipient's own viewport asking for the fit (never another peer's), and only with control granted (View
        // Only never resizes): the window is sized through its exact Accessibility match before the picture starts,
        // and the share binds to the bounds read back.
        let wantsFit = pointer && (scopedViewports[recipient.id].map {
            $0.connection === recipient.connection && $0.viewport.fitSharedWindow == true
        } ?? false)
        var match: AXUIElement?
        if pointer {
            if let failure = controlFailure() { return abort(failure) }
            ScopedAXActions.enableManualAccessibility(for: share.process, allowsAction: controlCurrent)
            var previous: AXUIElement?
            var titleRetryUntil: ContinuousClock.Instant?
            while true {
                if let failure = controlFailure() { return abort(failure) }
                if let titleRetryUntil, ContinuousClock.now >= titleRetryUntil { break }
                var missingCGTitle = false
                let sample = sizer.scopedElement(for: window, onMissingCGTitle: { missingCGTitle = true })
                if let failure = controlFailure() { return abort(failure) }
                if let titleRetryUntil, ContinuousClock.now >= titleRetryUntil { break }
                if let previous, let sample {
                    if CFEqual(previous, sample) { match = sample }
                    break
                }
                guard sample != nil || missingCGTitle else { break }
                // A missing title on a same-frame CG entry can settle without a new pick.
                if missingCGTitle, titleRetryUntil == nil { titleRetryUntil = ContinuousClock.now + .milliseconds(1200) }
                previous = sample
                let nextSample = ContinuousClock.now + .milliseconds(80)
                if let titleRetryUntil, nextSample >= titleRetryUntil { break }
                try? await Task.sleep(until: nextSample, clock: .continuous)
            }
            let pid = share.process.processIdentifier
            if focusPickedWindow, let element = match, !WindowSizer.isFocused(element, pid: pid) {
                // A Dock open's tile and installation, read now, immediately before the window comes forward.
                guard beforeFocus?() ?? true else { return abort(.unavailable) }
                WindowSizer.focusPickedWindow(element, app: share.process,
                                              allowsAction: { (beforeFocus?() ?? true) && controlCurrent() })
                try? await Task.sleep(for: .milliseconds(150))
                if let failure = controlFailure() { return abort(failure) }
                if let live = sizer.scopedElement(for: window), CFEqual(live, element) {
                    match = live
                    if !WindowSizer.isFocused(live, pid: pid) {
                        controlNote = "Bring the shared window to the front on the Mac to use the keyboard."
                    }
                } else {
                    match = nil
                }
            }
        }
        // Recheck the trigger and the exact frame after the last preparation await. The
        // previous picture, input and publication stay live until this point.
        guard validateReplacement() else { return abort() }
        let preparationFailure = controlFailure()
        let prepared = preflight.commit(if: preparationFailure == nil) {
            stoppedITermRestore?.task.cancel()
            stoppedITermRestore = nil
            if let previous {
                share.follow = previous.follow
                share.follow.switched(from: previous.window.windowID, closing: closingPrevious)
                stopScopedShare(reason: "sibling.replacement", windowSwitch: false, keepConnection: true, replacingWith: choice.id)
                scopedWindowNote = nil
                bind()
            }
        }
        guard prepared else { return abort(preparationFailure) }
        if let restoring {
            share.follow = restoring.follow
        }
        if let order = scopedWindowOrder(for: share) {
            _ = share.follow.observe(order: order, listed: Set(catalog.map(\.id)), active: choice.id)
        }
        if shareAppAudio { audio.prepare() }
        share.fitElement = pointer ? match : nil   // refits later need control granted, as the first fit
        if wantsFit, let match {
            if let failure = controlFailure() { return abort(failure) }
            share.refitting = true
            let bounds = await fitScopedWindow(share, element: match, allowed: fitCurrent)
            share.refitting = false
            guard let bounds else { return abort() }
            share.frame = bounds
            if let failure = controlFailure() { return abort(failure) }
        }
        if pointer, let match { installScopedAdapter(share, match: match) }
        if let failure = controlFailure() {
            share.terminal?.revoke()
            return abort(failure)
        }

        if previous != nil || restoring != nil {
            await capture.stop(owned: capture.currentStream)
            if let failure = controlFailure() { return abort(failure) }
        }
        var path = server.compactPath(for: share.connection)
        while path == .probing {
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, fitCurrent() else { return abort() }
            if let failure = controlFailure() { return abort(failure) }
            path = server.compactPath(for: share.connection)
        }
        let maxFPS = min(60, effectiveFPS)
        let ceiling = AwayVideoQuality.Target(bitrate: bitrate * maxFPS / 60, fps: maxFPS, scale: Double(captureScale))
        let target = server.configureAwayVideo(for: share.connection, ceiling: ceiling, compact: path == .relayed,
                                               scope: share.publication.generation)
        share.awayVideoTarget = target
        share.appliedAwayVideoTarget = target
        fps = target?.fps ?? (path == .relayed ? CompactQuality.fps : maxFPS)
        lastParameterSets = nil
        server.resetForNewStream()
        // Staging turned off during this start is not a refusal of the pick, which went straight to
        // the window before there was a stage. A prepare it canceled goes on in place inside the
        // placement. A capture that came up on the stage while its withdrawal was decided cannot go
        // live (delivery is suspended), so the start goes round once more: the placement runs that
        // withdrawal, with the token it took, and the window is captured where it comes home.
        while true {
            let placed = await placeApprovedWindowIfHeadless(window, share: share, current: fitCurrent)
            let usable: HeadlessPlacement
            if case .needsSuspendedRestore = placed {
                guard await withdrawOwnedStage(share) else { return abort() }
                usable = .inPlace
            } else {
                usable = placed
            }
            let filter: SCContentFilter
            let displayScale: CGFloat?
            let pointSize: CGSize
            switch usable {
            case .refused(let note):
                if fitCurrent() { notePreflight(note) }
                return abort()
            case .needsSuspendedRestore:
                return abort()
            case .inPlace:
                filter = SCContentFilter(desktopIndependentWindow: window)
                displayScale = Self.displayScale(of: filter)
                pointSize = share.frame.size
            case .staged(let placedFrame):
                applyPlacedFrame(placedFrame, to: share)
                filter = SCContentFilter(desktopIndependentWindow: window)
                displayScale = CaptureScale.virtualDisplay
                pointSize = placedFrame.size
            }
            let pixels = CaptureScale.windowSize(pointSize, knob: target.map { CGFloat($0.scale) } ?? captureScale,
                                                 displayScale: displayScale)
            do {
                try await startPipeline(source: share.source, filter: filter, sourceRect: nil, displayScale: displayScale,
                                        width: pixels.width, height: pixels.height,
                                        describe: "the approved window", title: Self.menuTitle(for: window),
                                        kind: .window, picture: .window, scopedGeneration: share.publication.generation,
                                        scopedTarget: target, scopedStillWanted: { stillWanted() && !share.backgroundPaused })
            } catch {
                guard scopedShare === share else { return abort() }
                if lockReading != .unlocked || !scopedRecipientIsCurrent(recipient) {
                    noteExactStop()
                    return abort()
                }
                if fitCurrent(), HeadlessWindowPolicy.startRepeatsInPlace(hold: headlessWithdrawalHold(generation: startup)) {
                    await capture.stop(owned: capture.currentStream)
                    guard fitCurrent() else { return abort() }
                    lastParameterSets = nil
                    server.resetForNewStream()
                    continue
                }
                if CaptureAccessProbe.isRefusal(error) { captureRefused() }
                let aborted = abort()
                if captureGate.verdict == .denied {
                    scopedWindowNote = keepConnectionOnAbort ? CaptureReadiness.denied.deviceNote : CaptureReadiness.denied.detail
                } else {
                    scopedWindowNote = "The Mac couldn’t get a picture from the selected window. Bring it to the front on the Mac, then try again."
                }
                return aborted
            }
            guard fitCurrent() else { return abort() }
            guard HeadlessWindowPolicy.startRepeatsInPlace(hold: headlessWithdrawalHold(generation: startup)) else { break }
            await capture.stop(owned: capture.currentStream)
            guard fitCurrent() else { return abort() }
            lastParameterSets = nil
            server.resetForNewStream()
        }
        // The hello may have landed while capture was starting. Decide panel routing with
        // the capability in effect for the first published list.
        let noAXWindows = pointer && match == nil
            && ScopedReveal.hasAXWindows(pid: share.process.processIdentifier) == false
        share.usesPanelPointer = pointer && !synthetic
            && ScopedAXActions.usesPanelPointer(process: share.process, window: match,
                                                noAXWindows: noAXWindows && scopedSwitchMode(share) == .live)
        if pointer, match == nil, !AXIsProcessTrusted() || !share.usesPanelPointer || !noAXWindows {
            controlNote = AXIsProcessTrusted()
                ? Self.unidentifiedScopedWindowNote
                : "Enable AppShare in System Settings › Privacy & Security › Accessibility to control this window."
        }
        // The first real sample is ready, but activation still depends on the exact window,
        // the same unlocked Mac, recipient and ticket. A capture stop revokes the generation here too.
        if let failure = controlFailure() { return abort(failure) }
        guard publication.activate(startup) else { return abort() }
        let live = HeadlessWindowPolicy.scopedGenerationLive(
            activated: true, boundsMatch: true, mirror: false, catalog: true)
        for step in live {
            switch step {
            case .settle:
                share.wasPublished = true
                headlessResumeSettled(share)
                noteConfirmedScopedShare(share)
                switching = false
                clipboard.setEnabled(shareClipboard)
                if let terminalBinding = share.terminalBinding {
                    scopedWindowNote = terminalBinding.note(controlNote: controlNote, unavailableNote: terminalUnavailableNote)
                } else {
                    scopedWindowNote = controlNote
                }
                if previous == nil {
                    startScopedMicrophone(share, defaultInput: defaultInput,
                                          pickedOnDevice: hold?.defaultInputFromPicker ?? restoring?.defaultInputFromPicker
                                              ?? keepConnectionOnAbort)
                } else if !share.publication.microphone {
                    microphone?.bind(.none)
                    endMicrophoneRoute()
                }
            case .publishCatalog:
                sendScopedCatalog()
            }
        }
        publishSettings()
        audioFollow()   // nothing until the recipient listens under this grant (kind 204)
        if scopedMenuSubscribers.contains(share.publication.recipient), let taskUI = share.taskUI {
            sendScopedMenu(taskUI.subscribe(), share: share)
        }
        if let encoder { capture.recoverKeyframe(using: encoder) }
        scopedWatch = Task { @MainActor [weak self, weak share] in
            var nextWindowLook: TimeInterval = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, let self, let share, self.scopedShare === share else { return }
                if share.refitting || share.backgroundPaused { continue }
                if !share.switchingSibling, let target = share.awayVideoTarget, target != share.appliedAwayVideoTarget,
                   self.publication.grant == share.publication, self.lockReading == .unlocked,
                   !self.switching, !self.shuttingDown, share.connection.state == .ready, self.captureAllowed() {
                    self.sessionLog.notice("net.adapt \(target.bitrate / 1000)k \(target.fps)fps scale=\(target.scale)")
                    if let applied = share.appliedAwayVideoTarget, applied.fps == target.fps,
                       applied.scale == target.scale, let encoder = self.encoder {
                        encoder.updateBitrate(target.bitrate)
                        share.appliedAwayVideoTarget = target
                        continue
                    }
                    share.refitting = true
                    _ = await self.restartScopedCapture(for: share, bounds: share.frame, current: {
                        self.scopedShare === share && self.publication.grant == share.publication
                            && self.lockReading == .unlocked && !self.shuttingDown && !Task.isCancelled
                            && !self.switching && !share.backgroundPaused && share.connection.state == .ready
                    })
                    share.refitting = false
                    if share.refitAgain, self.scopedShare === share { self.refitScopedShare(share) }
                    continue
                }
                let reading = self.lockReading
                if reading.locked {
                    self.stopScopedShare(reason: "watch.locked", windowSwitch: false,
                                         preserveOnScreenLock: reading == .screenLocked)
                    return
                }
                let stopReason = DarkenPolicy.watchStopReason(
                    captureAllowed: self.scopedCaptureStillAllowed(),
                    recipientCurrent: self.scopedRecipientIsCurrent(recipient))
                if let stopReason {
                    self.stopScopedShare(reason: stopReason, windowSwitch: false)
                    return
                }
                let headlessEpoch = share.captureEpoch
                let now = ProcessInfo.processInfo.systemUptime
                let look = self.headlessCensus()
                let headlessAction: HeadlessWindowPolicy.WatchAction
                switch look {
                case .unknown:
                    self.headlessWantedSince = HeadlessWindowPolicy.noteHeadlessWant(
                        existing: self.headlessWantedSince, physical: 0, asleep: false, known: false, now: now)
                    headlessAction = .keep
                case .known(let census, let tokens):
                    let asleep = HeadlessWindowPolicy.screensAsleep(census)
                    self.headlessWatch.saw(real: census.functioningPhysical, list: tokens, asleep: asleep, at: now)
                    self.headlessWantedSince = HeadlessWindowPolicy.noteHeadlessWant(
                        existing: self.headlessWantedSince, physical: census.functioningPhysical,
                        asleep: asleep, known: true, now: now)
                    headlessAction = HeadlessWindowPolicy.watchAction(
                        owned: self.headlessOwnedStage, known: true, physical: census.functioningPhysical, asleep: asleep,
                        make: self.headlessWatch.settleMake(confirmedEmptySince: self.headlessWantedSince,
                                                           displaysKnown: true, now: now),
                        release: self.headlessWatch.release(now: now),
                        permitsDisplay: self.headlessWindowPermitted)
                }
                switch headlessAction {
                case .keep:
                    break
                case .releaseForSleep:
                    guard self.headlessEpochCurrent(share, epoch: headlessEpoch) else { continue }
                    self.sessionLog.notice("headless.asleep")
                    self.stopScopedShare(reason: "headless.asleep", windowSwitch: false)
                    return
                case .releaseForScreen:
                    guard self.headlessEpochCurrent(share, epoch: headlessEpoch) else { continue }
                    guard let ownerGeneration = self.headlessDisplayGeneration, self.stage.display != nil,
                          self.stage.displayGeneration == ownerGeneration,
                          self.suspendMatchingCapture(share) else { continue }
                    self.sessionLog.notice("headless.screenReturned")
                    let claimed = self.claimHeadlessWithdrawal(generation: share.publication.generation)
                    await self.restoreSuspendedStageInPlace(share, cause: .screenReturned, claimed: claimed)
                    continue
                case .stageForHeadless:
                    guard self.headlessEpochCurrent(share, epoch: headlessEpoch) else { continue }
                    share.refitting = true
                    var installed: UUID?
                    let restarted = await self.restartScopedCapture(for: share, bounds: share.frame, current: {
                        self.scopedShare === share && self.publication.grant == share.publication
                            && self.lockReading == .unlocked && !self.shuttingDown && !Task.isCancelled
                            && !self.switching && !share.backgroundPaused && share.connection.state == .ready
                    }, epochInstalled: { installed = $0 })
                    share.refitting = false
                    guard self.scopedShare === share, self.publication.grant == share.publication else { continue }
                    if !restarted, let installed, share.captureEpoch == installed {
                        self.stopScopedShare(reason: "headless.screenRemoved", windowSwitch: false)
                    }
                    continue
                }
                guard let bounds = share.liveBounds(), bounds.width >= 1, bounds.height >= 1 else {
                    if share.switchingSibling { continue }
                    await self.scopedWindowDisappeared(share)
                    return
                }
                if share.switchingSibling { continue }
                if bounds != share.frame {
                    self.rebindScopedBounds(share)
                    continue
                }
                share.focusedKeyboard?.refresh()
                if share.actions?.inlineEditor?.awaitingReply != true {
                    share.actions?.fieldEditor?.refresh(allowsAction: { self.allowsScopedAX(share) })
                }
                share.actions?.inlineEditor?.refresh(allowsAction: { self.allowsScopedAX(share) })
                if let divider = share.divider,
                   divider.refresh(enabled: self.scopedDividerRecipient(share), allowsAction: { self.allowsScopedAX(share) }) {
                    self.sendScopedCatalog()
                }
                if let menu = share.taskUI?.refresh() { self.sendScopedMenu(menu, share: share) }
                self.refreshUnlockDialog(share)
                if self.pickerNow >= nextWindowLook {
                    await self.refreshScopedWindows(share)
                    nextWindowLook = self.pickerNow + 0.7
                }
            }
        }
        // A viewport that came while the grant ran (no refit then): the newest one, now the share is live; nothing
        // moves when the window already has its size.
        refitScopedShare(share)
        return true
    }

    package func stopScopedShare() {
        stopScopedShare(reason: "request", windowSwitch: false, preserveOnScreenLock: lockReading == .screenLocked)
    }

    /// The granted app's reads of AppShare Microphone become demand; with the opt-in, the Mac's default input
    /// is routed to it for this share (never over a live call: MicrophoneRoute).
    private func startScopedMicrophone(_ share: ScopedWindowShare, defaultInput: Bool, pickedOnDevice: Bool) {
        microphoneRouteLapse?.cancel()
        microphoneRouteLapse = nil
        microphoneRouteHold = nil
        guard share.publication.microphone else { endMicrophoneRoute(); return }
        let app = share.process
        microphone?.bind(.app(.init(pid: app.processIdentifier, bundleID: app.bundleIdentifier,
                                    bundlePath: app.bundleURL?.path ?? "/")))
        // A pick can wait for capture startup while the Mac's input setting changes.
        guard defaultInput, target.deviceMicrophone, let route = microphoneRoute,
              !pickedOnDevice || windowPickerPolicy?.routeDefaultInput == true else { endMicrophoneRoute(); return }
        switch route.begin() {
        case .routed:
            microphoneRouteFromPicker = pickedOnDevice
            print("Microphone: the Mac’s default input is AppShare Microphone while this window is shared.")
        case .kept: microphoneRouteFromPicker = pickedOnDevice
        case .pendingVerification:
            microphoneRouteFromPicker = pickedOnDevice
            scopedWindowNote = "AppShare couldn’t confirm the Mac’s input. Check the selected input in Sound settings."
        case .userChose: microphoneRouteFromPicker = false
        case .busy:
            scopedWindowNote = "The Mac’s input wasn’t changed because another app is using the microphone. Choose AppShare Microphone in the shared app, or end the call and share again."
        case .unavailable, .failed:
            scopedWindowNote = "The Mac’s input couldn’t be changed. Choose AppShare Microphone in the shared app’s settings."
        }
    }

    private func endMicrophoneRoute() {
        microphoneRouteFromPicker = false
        microphoneRouteLapse?.cancel()
        microphoneRouteLapse = nil
        microphoneRouteHold = nil
        guard let route = microphoneRoute else { return }
        switch route.end() {
        case .restored(let uid): print("Microphone: restored the Mac’s default input (\(uid)).")
        case .noTarget: print("Microphone: the previous input is gone; AppShare Microphone stays the default input until another is chosen.")
        case .failed: print("Microphone: could not restore the Mac’s default input; it will be retried at next launch.")
        case .nothing, .keptUserChoice: break
        }
    }

    private func resumeScopedMicrophone(_ share: ScopedWindowShare) {
        let fromPicker = share.pausedDefaultInputFromPicker
        share.pausedDefaultInputFromPicker = nil
        startScopedMicrophone(share, defaultInput: fromPicker != nil, pickedOnDevice: fromPicker == true)
    }

    /// Stop at the Mac: the share, and every device's sheet, offer, pick in flight, handoff and manual grant under
    /// way, also before anything streams.
    package func stopScopedShareAtMac(processExiting: Bool = false, sleeping: Bool = false) {
        resetViewerModes()
        stopVirtualDesktop(reason: processExiting ? .quit : .stopped)
        detachMacTerminals(reason: .paused)
        cancelBackgroundHold()
        screenSignInStopAll()
        closeScopedLockedRecipient()
        cancelPicker()
        stopScopedShare(reason: "mac.stop", windowSwitch: false, processExiting: processExiting,
                        closingNotice: sleeping ? .sleeping() : nil)
        if !viewerModes.isEmpty { republishPickers() }
    }

    private func startBackgroundHold(for share: ScopedWindowShare, fingerprint: Data, route: ClientRoute,
                                     viewport: Viewport?, preserveExpiry: TimeInterval? = nil) {
        cancelBackgroundHold()
        let now = ProcessInfo.processInfo.systemUptime
        let expiresAt = preserveExpiry ?? (now + ScopedBackgroundHold.duration)
        let remaining = max(1, expiresAt - now)
        let hold = ScopedBackgroundHold(
            fingerprint: fingerprint,
            route: route,
            windowID: share.window.windowID,
            owner: share.process,
            launched: share.launched,
            generation: share.publication.generation,
            info: share.info,
            pointer: share.pointerRequested,
            terminal: share.terminal != nil,
            clipboard: share.publication.clipboard,
            microphone: share.publication.microphone,
            appAudio: share.publication.appAudio,
            defaultInputFromPicker: share.backgroundPaused ? share.pausedDefaultInputFromPicker
                : (microphoneRoute?.hasDefaultInput == true ? microphoneRouteFromPicker : nil),
            viewport: viewport,
            expiresAt: expiresAt
        )
        backgroundHold = hold
        sessionLog.notice("bg.holdStart win=\(hold.windowID) remaining=\(Int(remaining))s hasViewport=\(viewport != nil)")
        backgroundHoldTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled, let self, self.backgroundHold?.generation == hold.generation else { return }
            self.sessionLog.notice("bg.holdExpired win=\(hold.windowID)")
            self.cancelBackgroundHold()
            if let live = self.scopedShare, live.publication.generation == hold.generation, live.backgroundPaused {
                self.stopScopedShare(reason: "background.expired", windowSwitch: false)
            }
        }
    }

    private func pauseScopedShareForBackground(_ share: ScopedWindowShare, id: ObjectIdentifier) {
        guard !share.backgroundPaused, let route = routes[id], let fp = route.fingerprint,
              sessionPaired(id), !revoked.contains(id) else { return }
        let generation = share.publication.generation
        let hardwareReturn = scopedHardwareReturn.flatMap { $0.generation == generation ? $0 : nil }
        if scopedCaptureRecovery == generation, hardwareReturn == nil {
            stopClosedScopedShare(share, reason: "background.captureRecovery")
            return
        }
        sessionLog.notice("bg.pause win=\(share.window.windowID)")
        let invalidated = share.captureEpoch
        share.pausedDefaultInputFromPicker = microphoneRoute?.hasDefaultInput == true ? microphoneRouteFromPicker : nil
        share.backgroundPaused = true
        if let hardwareReturn {
            if let epoch = share.captureEpoch {
                _ = publication.endCapture(epoch, generation: generation, recoverable: true)
            }
            hardwareReturn.task.cancel()
        }
        if headlessForegroundOwed == share.publication.generation { headlessForegroundOwed = nil }
        if HeadlessWindowPolicy.retiresOwnedReservation(
            held: scopedStarting != nil, installed: invalidated,
            liveReservation: scopedStartingEpoch, currentEpoch: nil) {
            scopedStarting = nil
            scopedStartingEpoch = nil
        }
        share.captureEpoch = nil
        share.focusedKeyboard?.refresh()
        share.divider?.stop()
        share.actions?.releaseWheel(why: "stop")
        share.actions?.endStroke()
        share.actions?.fieldEditor?.clear()
        share.actions?.inlineEditor?.revoke()
        share.slider?.forget()
        clipboard.setEnabled(false)
        microphone?.fence()
        microphone?.bind(.none)
        endMicrophoneRoute()
        audioFollow()
        encoder = nil
        lastParameterSets = nil
        server.resetForNewStream()
        startBackgroundHold(for: share, fingerprint: fp, route: route, viewport: scopedViewports[id]?.viewport)
        // A voluntary restart retires its own capture. Foreground waits for that retirement.
        if hardwareReturn != nil { return }
        let retiring = capture.currentStream
        Task { @MainActor [weak self, weak share] in
            guard let self, let share, self.scopedShare === share, share.backgroundPaused else { return }
            await self.capture.stop(owned: retiring)
        }
    }

    private func resumeScopedShareFromBackground(_ share: ScopedWindowShare) {
        guard share.backgroundPaused else { return }
        sessionLog.notice("bg.resume win=\(share.window.windowID)")
        share.backgroundPaused = false
        cancelBackgroundHold()
        let reading = lockReading
        guard !reading.locked, captureAllowed() else {
            stopScopedShare(reason: reading.locked ? "resume.locked" : "resume.captureAccess", windowSwitch: false,
                            preserveOnScreenLock: reading == .screenLocked)
            return
        }
        let generation = share.publication.generation
        let hardwareReturn = scopedHardwareReturn.flatMap { $0.generation == generation ? $0 : nil }
        if let hardwareReturn, publication.contains(generation) {
            if headlessResumeOwed == generation { headlessForegroundOwed = generation }
            Task { @MainActor [weak self, weak share] in
                await hardwareReturn.task.value
                guard let self, let share, self.scopedShare === share, !share.backgroundPaused,
                      self.scopedHardwareReturn?.attempt == hardwareReturn.attempt,
                      self.publication.contains(generation) else { return }
                let reading = self.lockReading
                guard !reading.locked, self.captureAllowed() else {
                    self.stopScopedShare(reason: reading.locked ? "resume.locked" : "resume.captureAccess",
                                         windowSwitch: false, preserveOnScreenLock: reading == .screenLocked)
                    return
                }
                if self.headlessResumeOwed == generation {
                    // The headless owner will restart with the available encoder after the window is home.
                    self.headlessForegroundOwed = generation
                    self.scopedHardwareReturn = nil
                    await self.restoreSuspendedStageInPlace(share, cause: .stop, claimed: nil)
                    return
                }
                if self.publication.grant == share.publication {
                    self.scopedHardwareReturn = nil
                    return
                }
                guard let bounds = share.liveBounds(), bounds.width >= 1, bounds.height >= 1 else {
                    self.stopScopedShare(reason: "resume.windowBounds", windowSwitch: false)
                    return
                }
                self.applyPlacedFrame(bounds, to: share)
                self.startScopedHardwareReturn(share, resumedFromBackground: true)
            }
            return
        }
        switch HeadlessWindowPolicy.foregroundResume(
            grantLive: publication.grant == share.publication, generationHeld: publication.contains(generation),
            resumeOwed: headlessResumeOwed == generation) {
        case .ended:
            stopClosedScopedShare(share, reason: "resume.captureEnded")
            return
        case .finishWithdrawal:
            // The request is recorded before anything is read. A window leaving a full-screen Space is on
            // no list until the withdrawal has brought it home, so its identity and bounds are read by the
            // restore, after that withdrawal has settled and before capture restarts.
            headlessForegroundOwed = generation
            Task { @MainActor [weak self, weak share] in
                guard let self, let share, self.scopedShare === share, !share.backgroundPaused else { return }
                await self.restoreSuspendedStageInPlace(share, cause: .stop, claimed: nil)
            }
            return
        case .restart:
            break
        }
        guard let bounds = share.liveBounds(), bounds.width >= 1, bounds.height >= 1 else {
            stopScopedShare(reason: "resume.windowBounds", windowSwitch: false)
            return
        }
        share.frame = bounds
        updateScopedFit(share, to: bounds)
        share.actions?.frame = bounds
        share.divider?.rebind(frame: bounds)
        clipboard.setEnabled(share.publication.clipboard)
        resumeScopedMicrophone(share)
        audioFollow()
        Task { @MainActor [weak self, weak share] in
            guard let self, let share, self.scopedShare === share, !share.backgroundPaused else { return }
            _ = await self.restartScopedCapture(for: share, bounds: bounds, current: {
                self.scopedShare === share && self.publication.grant == share.publication
                    && self.lockReading == .unlocked && !self.shuttingDown && !Task.isCancelled
                    && !self.switching && share.connection.state == .ready && self.captureAllowed()
                    && !share.backgroundPaused
            })
        }
    }

    private func cancelBackgroundHold() {
        backgroundHoldTask?.cancel()
        backgroundHoldTask = nil
        backgroundHold = nil
    }

    private func claimBackgroundHold(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        guard scopedWindowMode, scopedShare == nil, !sharingOneWindow, !shuttingDown,
              lockReading == .unlocked, !revoked.contains(id), sessionPaired(id),
              let route = routes[id], let fp = route.fingerprint,
              let hold = backgroundHold, hold.fingerprint == fp,
              lastScopedGeneration == hold.generation else { return }
        guard ProcessInfo.processInfo.systemUptime < hold.expiresAt else {
            cancelBackgroundHold()
            return
        }
        guard !hold.owner.isTerminated,
              let liveApp = NSRunningApplication(processIdentifier: hold.owner.processIdentifier),
              hold.launched.matches(liveApp) else {
            cancelBackgroundHold()
            return
        }
        cancelBackgroundHold()
        if scopedViewports[id] == nil, let viewport = hold.viewport {
            scopedViewports[id] = (connection, viewport)
        }
        sessionLog.notice("bg.holdClaim win=\(hold.windowID) hasViewport=\(hold.viewport != nil)")
        let recipient = ScopedRecipientChoice(connection: connection, fingerprint: fp,
                                              label: route.pairedName ?? deviceName(connection))
        let epoch = grantEpoch
        let claimLock = lockGate.snapshot
        let restore = stoppedITermRestore.flatMap { $0.generation == hold.generation ? $0.task : nil }
        Task { @MainActor [weak self] in
            guard let self else { return }
            @MainActor func current() -> Bool {
                !Task.isCancelled && !self.sharingOneWindow && !self.shuttingDown
                    && self.grantEpoch == epoch && self.lastScopedGeneration == hold.generation
                    && self.lockGate.snapshot == claimLock && claimLock.reading == .unlocked
                    && !self.explicitDisconnects.contains(id) && self.scopedRecipientIsCurrent(recipient)
            }
            guard current() else { return }
            if let restore {
                // Finish the departing window's bounded Maximized restore before proving the new fit frame.
                await restore.value
                guard current(), ProcessInfo.processInfo.systemUptime < hold.expiresAt else { return }
            }
            let (content, _) = await self.lookupPickerContent(timeout: CaptureAccessGate.probeTimeout, wanted: current)
            guard current(),
                  let liveWindow = content?.windows.first(where: {
                $0.windowID == hold.windowID && $0.owningApplication?.processID == liveApp.processIdentifier
            }) else {
                self.sessionLog.notice("bg.holdClaim.missingWindow win=\(hold.windowID)")
                return
            }
            let updatedInfo = WindowInfo(
                id: liveWindow.windowID,
                title: liveWindow.title ?? hold.info.title,
                appName: liveWindow.owningApplication?.applicationName ?? hold.info.appName,
                bundleID: liveWindow.owningApplication?.bundleIdentifier ?? hold.info.bundleID,
                width: Int(liveWindow.frame.width.rounded()),
                height: Int(liveWindow.frame.height.rounded())
            )
            let choice = ScopedWindowChoice(info: updatedInfo, owner: liveApp, launched: hold.launched)
            let ok = await self.performScopedGrant(
                choice, to: recipient,
                pointer: hold.pointer, terminal: hold.terminal,
                clipboard: hold.clipboard, microphone: hold.microphone && self.target.deviceMicrophone,
                appAudio: hold.appAudio, defaultInput: hold.defaultInputFromPicker != nil,
                keepConnectionOnAbort: true, requestAutomationPermission: false, focusPickedWindow: true,
                reconnecting: hold,
                stillWanted: { [weak self] in
                    guard let self else { return false }
                    return self.grantEpoch == epoch && !self.explicitDisconnects.contains(id)
                }
            )
            self.sessionLog.notice("bg.holdClaim.done win=\(hold.windowID) ok=\(ok)")
        }
    }

    private func closeScopedLockedRecipient() {
        guard let connection = scopedLockedRecipient else { return }
        scopedLockedRecipient = nil
        connections[ObjectIdentifier(connection)] = nil
        connection.cancel()
    }

    /// Ordinary Stop has already revoked. The release token moves to Stop before any wait, so the
    /// prepare that is still settling cannot destroy the display, and neither can a successor that
    /// reuses the same object before it records a window.
    private func releaseOwnedStageAfterStop() {
        let generation = headlessDisplayGeneration
        let made = stage.display
        let window = stage.placement?.windowID
        let hadPlacement = stage.placement != nil
        let token = stage.takeReleaseOwnership()
        headlessOwnedStage = false
        headlessWantedSince = nil
        headlessClaim = nil
        headlessDisplayGeneration = nil
        displayLedger.tearDown(.stop, lane: .windowStage)
        Task { @MainActor [weak self] in
            guard let self, let made else { return }
            guard HeadlessWindowPolicy.holdsTransferredRelease(
                stopToken: token, stageToken: self.stage.acquisitionToken,
                sameObject: self.stage.display === made) else { return }
            await self.stage.leaveFullScreenIfNeeded(ownedWindow: hadPlacement ? window : nil)
            guard HeadlessWindowPolicy.holdsTransferredRelease(
                stopToken: token, stageToken: self.stage.acquisitionToken,
                sameObject: self.stage.display === made) else { return }
            await self.stage.releaseOwnedHome(display: made, generation: generation, window: window,
                                              requireWindow: hadPlacement, token: token)
        }
    }

    /// One restore restarts the generation's capture, from before its first wait until it returns.
    private func claimHeadlessRestore(generation: UUID) -> UUID? {
        guard HeadlessWindowPolicy.claimRestoreOwner(existing: headlessRestoreOwner) else { return nil }
        let owner = UUID()
        headlessRestoreOwner = owner
        headlessRestoreGeneration = generation
        return owner
    }

    private func releaseHeadlessRestore(_ owner: UUID) {
        if headlessRestoreOwner == owner {
            headlessRestoreOwner = nil
            headlessRestoreGeneration = nil
        }
    }

    /// What one withdrawal holds from before its first wait: the display it sends home, the window on
    /// it, and the stage's release token (`HeadlessWindowPolicy.withdrawalOrder`). `holder` names
    /// whoever is to run it; taking a parked one over keeps its token and changes the holder.
    private struct HeadlessWithdrawalClaim {
        let holder: UUID
        let generation: UUID
        let display: VirtualDisplay
        let displayGeneration: Int
        let window: UInt32?
        let hadPlacement: Bool
        let token: UUID
    }

    /// The recorded withdrawal while it is still this display's: same object, same generation, and its
    /// token the stage's. A new prepare or Stop has the display otherwise.
    private func liveHeadlessWithdrawal() -> (claim: HeadlessWithdrawalClaim, running: Bool)? {
        guard let held = headlessWithdrawal,
              HeadlessWindowPolicy.withdrawalIsLive(
                sameDisplay: stage.display === held.claim.display,
                sameDisplayGeneration: stage.displayGeneration == held.claim.displayGeneration
                    && headlessDisplayGeneration == held.claim.displayGeneration,
                tokenCurrent: stage.acquisitionToken == held.claim.token) else { return nil }
        return held
    }

    /// For those who wait on this grant's withdrawal or run a parked one. Someone inside its waits counts
    /// until they return, even once the display is gone. A parked one that lost the display is dropped.
    private func headlessWithdrawalHold(generation: UUID) -> HeadlessWindowPolicy.WithdrawalHold {
        guard let held = headlessWithdrawal, held.claim.generation == generation else { return .none }
        if held.running { return .running }
        guard liveHeadlessWithdrawal() != nil else {
            headlessWithdrawal = nil
            return .none
        }
        return .parked
    }

    /// No awaits. The claim is for the display on the stage, whatever restore is restarting capture.
    /// None held: a new token, which an in-flight prepare does not have. A parked one of this grant:
    /// taken over with the token it took. Someone inside it: nil, and the caller takes nothing. Stop
    /// takes the token again after this (`releaseOwnedStageAfterStop`) and the withdrawal's wait ends.
    private func claimHeadlessWithdrawal(generation: UUID) -> HeadlessWithdrawalClaim? {
        guard let displayGeneration = headlessDisplayGeneration, let display = stage.display,
              stage.displayGeneration == displayGeneration else { return nil }
        let held = liveHeadlessWithdrawal()
        let hold: HeadlessWindowPolicy.WithdrawalHold = held.map { $0.running ? .running : .parked } ?? .none
        let claim: HeadlessWithdrawalClaim
        switch HeadlessWindowPolicy.claimWithdrawal(hold: hold, sameGeneration: held?.claim.generation == generation) {
        case .leave:
            return nil
        case .adopt:
            guard let parked = held?.claim else { return nil }
            claim = HeadlessWithdrawalClaim(holder: UUID(), generation: generation, display: parked.display,
                                            displayGeneration: parked.displayGeneration, window: parked.window,
                                            hadPlacement: parked.hadPlacement, token: parked.token)
        case .take:
            claim = HeadlessWithdrawalClaim(holder: UUID(), generation: generation, display: display,
                                            displayGeneration: displayGeneration, window: stage.placement?.windowID,
                                            hadPlacement: stage.placement != nil, token: stage.takeReleaseOwnership())
        }
        headlessWithdrawal = (claim, true)
        headlessWithdrawalClaims += 1
        headlessResumeOwed = generation
        return claim
    }

    /// Its holder may not run it now. The claim stays, with its token, for the next one who may.
    private func parkHeadlessWithdrawal(_ claim: HeadlessWithdrawalClaim) {
        guard headlessWithdrawal?.claim.holder == claim.holder else { return }
        headlessWithdrawal?.running = false
    }

    /// The claim's holder takes the window out of full screen, sends it home and removes the display,
    /// each only while the claim still holds the release. True once no display is left. The stage's
    /// books follow the display, whatever became of consent meanwhile.
    private func runHeadlessWithdrawal(_ claim: HeadlessWithdrawalClaim, share: ScopedWindowShare,
                                       cause: HeadlessWindowPolicy.Cause) async -> Bool {
        defer { if headlessWithdrawal?.claim.holder == claim.holder { headlessWithdrawal = nil } }
        func holds() -> Bool {
            HeadlessWindowPolicy.holdsTransferredRelease(
                stopToken: claim.token, stageToken: stage.acquisitionToken, sameObject: stage.display === claim.display)
                && stage.displayGeneration == claim.displayGeneration
                && (!claim.hadPlacement || stage.placement?.windowID == claim.window)
        }
        guard holds() else { return false }
        await stage.leaveFullScreenIfNeeded(ownedWindow: claim.hadPlacement ? claim.window : nil)
        guard holds() else { return false }
        await stage.releaseOwnedHome(display: claim.display, generation: claim.displayGeneration,
                                     window: claim.window, requireWindow: claim.hadPlacement, token: claim.token)
        guard stage.display == nil else { return false }
        if stage.acquisitionToken == claim.token, headlessDisplayGeneration == claim.displayGeneration {
            headlessOwnedStage = false
            headlessWantedSince = nil
            headlessClaim = nil
            headlessDisplayGeneration = nil
            displayLedger.tearDown(cause == .stop ? DisplayTopology.Cause.stop : .screenReturned, lane: .windowStage)
            if scopedShare === share, let home = share.liveBounds() { applyPlacedFrame(home, to: share) }
        }
        return true
    }

    /// This generation is live again. Nothing of a withdrawal is owed, and a recipient that came back
    /// while it was suspended gets what a foreground gives: its clipboard, its microphone, its sound.
    private func headlessResumeSettled(_ share: ScopedWindowShare, microphone restoresMicrophone: Bool = true) {
        let generation = share.publication.generation
        if headlessResumeOwed == generation { headlessResumeOwed = nil }
        guard headlessForegroundOwed == generation else { return }
        headlessForegroundOwed = nil
        clipboard.setEnabled(share.publication.clipboard)
        guard restoresMicrophone else { return }
        resumeScopedMicrophone(share)
        audioFollow()
    }

    /// #453 waits out this generation's move home, for as long as its own consent holds. No clock of
    /// its own: the withdrawal's Accessibility restore runs before the home timer starts, and both are
    /// the withdrawal's to bound. False once consent has gone.
    private func awaitHeadlessWithdrawal(generation: UUID, current: () -> Bool) async -> Bool {
        while true {
            let pending = HeadlessWindowPolicy.withdrawalPending(
                restoreGeneration: headlessRestoreGeneration, shareGeneration: generation,
                hold: headlessWithdrawalHold(generation: generation))
            switch HeadlessWindowPolicy.withdrawalWait(pending: pending, consent: current()) {
            case .proceed: return true
            case .stop: return false
            case .wait: try? await Task.sleep(for: .milliseconds(Int(StageRelease.pollInterval * 1000)))
            }
        }
    }

    /// #453 looked its window up before a withdrawal moved it: during `restartScopedCapture`'s drain, as
    /// the placement's own restore, or during recovery's own lookup. Once the withdrawal has returned,
    /// ScreenCaptureKit is asked for the exact window again, also when the window came home to the
    /// rectangle it was staged at: the window in hand is kept only after a lookup that began with no
    /// withdrawal under way and met none. The last pass reads the live frame against that window and
    /// returns with no wait, and the caller builds the filter before its next one. Nil: consent went,
    /// the window is gone or was moved by something else, or ScreenCaptureKit never listed it there.
    private func reacquireRecoveredWindow(_ share: ScopedWindowShare, sampled: CGRect, window: SCWindow,
                                          current: @escaping () -> Bool) async -> (window: SCWindow, bounds: CGRect)? {
        var held = (window: window, bounds: sampled)
        var lookedUpSince = false
        var lookups = 0
        while true {
            guard await awaitHeadlessWithdrawal(generation: share.publication.generation, current: current) else { return nil }
            let live = share.liveBounds()
            switch HeadlessWindowPolicy.recoveredWindow(sampled: held.bounds, live: live, shareFrame: share.frame,
                                                        lookedUpSince: lookedUpSince) {
            case .keep: return held
            case .refuse: return nil
            case .reacquire: break
            }
            guard let live, lookups < 3 else { return nil }
            lookups += 1
            let claimsAtLookup = headlessWithdrawalClaims
            let (content, _) = await lookupPickerContent(timeout: CaptureAccessGate.probeTimeout, wanted: current)
            guard current() else { return nil }
            lookedUpSince = false
            if headlessWithdrawalClaims == claimsAtLookup, let fresh = content?.windows.first(where: {
                $0.windowID == share.window.windowID && $0.owningApplication?.processID == share.process.processIdentifier
                    && $0.isOnScreen && $0.frame == live
            }) {
                held = (fresh, live)
                lookedUpSince = true
            }
        }
    }

    /// `windowSwitch`: the recipient picked another window; its socket is told "windowSwitch" and
    /// retired (StreamServer.retireForWindowSwitch) instead of cut, after the grant is already revoked.
    /// `keepConnection` preserves a waiting session after a failed pick. With a proved sibling
    /// replacement it also keeps the existing app's clipboard, microphone route and menu subscription.
    private func stopScopedShare(reason: String, windowSwitch: Bool, keepConnection: Bool = false,
                                 preserveOnScreenLock: Bool = false,
                                 keepFitForReconnect: Bool = false,
                                 replacingWith sibling: UInt32? = nil, processExiting: Bool = false,
                                 closingNotice: Goodbye? = nil) {
        guard let share = scopedShare else {
            if reason == "mac.stop" {
                noteDarkenAttemptEnded(.explicitStop, shareExists: false, replacing: false)
            }
            if headlessOwnedStage || headlessDisplayIsOurs() {
                releaseHeadlessStageNow(keepingDisplay: false, cause: headlessReleaseCause(reason))
            }
            return
        }
        share.previewTask?.cancel()
        dismissUnlockDialog(share)
        // Revoke before any restore, so a create still waiting on the display cannot publish.
        publication.revoke(share.publication.generation)
        if virtualDesktopGrant == nil, virtualDesktopAttempt == nil { capture.revokeStarts() }
        switch HeadlessWindowPolicy.scopedStopStage(
            ownsDisplay: headlessOwnedStage || headlessDisplayIsOurs(),
            siblingReplacement: sibling != nil, processExiting: processExiting) {
        case .none:
            break
        case .keepForSibling:
            releaseHeadlessStageNow(keepingDisplay: sibling != nil, cause: headlessReleaseCause(reason))
        case .synchronous:
            releaseHeadlessStageNow(keepingDisplay: false, cause: headlessReleaseCause(reason))
        case .waitForHome:
            releaseOwnedStageAfterStop()
        }
        // Lock, privacy, disconnect, and a replacement all come through here. The wheel closes even
        // when the share may no longer act.
        share.actions?.releaseWheel(why: "stop")
        let id = share.publication.recipient
        let retain = preserveOnScreenLock && connections[id] === share.connection && share.connection.state == .ready
            && !revoked.contains(id) && routes[id]?.encrypted == true && sessionPaired(id)
        let cutConnection = ScopedPublication.cutsConnection(windowSwitch: windowSwitch, keepConnection: keepConnection,
                                                             retainForLock: retain)
        sessionLog.notice("share.stop reason=\(reason, privacy: .public) win=\(share.window.windowID, privacy: .public) cutConnection=\(cutConnection, privacy: .public)")
        if scopedCaptureRecovery == share.publication.generation { scopedCaptureRecovery = nil }
        if scopedHardwareReturn?.generation == share.publication.generation {
            scopedHardwareReturn?.task.cancel()
            scopedHardwareReturn = nil
        }
        // Stop has the stage now. A withdrawal of this grant, parked or in its waits, no longer holds it.
        if headlessWithdrawal?.claim.generation == share.publication.generation { headlessWithdrawal = nil }
        if headlessResumeOwed == share.publication.generation { headlessResumeOwed = nil }
        if headlessForegroundOwed == share.publication.generation { headlessForegroundOwed = nil }
        scopedCaptureRetryPolicy[share.publication.generation] = nil
        server.clearAwayVideo(for: share.connection, scope: share.publication.generation)
        if windowSwitch {
            // The replacement socket is a different connection. The retained Apple session belonged to this
            // one and ends with it; it is not carried onto the next connection.
            if let held = screenSignInHeld, held.holder.identity.connectionID == id, held.connection === share.connection {
                screenSignInHeldEnd(token: held.holder.identity.token, because: .session)
            }
            server.retireForWindowSwitch(share.connection, followingSibling: pickerHandoffRoute?.controls != nil)
        } else if cutConnection {
            if let closingNotice, connections[id] === share.connection, !revoked.contains(id), sessionPaired(id) {
                server.retireScopedRecipient(share.connection, goodbye: closingNotice)
            } else {
                share.connection.cancel()
            }
        }
        if retain { scopedLockedRecipient = share.connection }
        share.terminal?.revoke()
        share.divider?.stop()   // a held button is released before anything else of the share goes
        restoreStoppedITermStyle(share, replacingWith: sibling)
        resetAdaptiveRemoteBitrate()
        scopedShare = nil
        // App-driven resizes can outlive the fit. Use the last live bounds to restore its original frame.
        let windowID = share.window.windowID
        if let live = share.liveBounds() {
            updateScopedFit(share, to: live)
        } else if NSRunningApplication(processIdentifier: share.process.processIdentifier).map(share.launched.matches) != true {
            _ = fits.take(windowID)
        }
        restoreFits(keeping: sibling, stopping: share, keepFitForReconnect: keepFitForReconnect)
        share.actions?.fieldEditor?.clear()
        share.actions?.inlineEditor?.revoke()
        share.slider?.forget()
        scopedWatch?.cancel()
        scopedWatch = nil
        if cutConnection {
            connections[id] = nil
            scopedMenuSubscribers.remove(id)
        }
        if retain { lastPublished[id] = nil }
        microphone?.fence()
        if cutConnection { microphone?.revoked(share.connection) }
        if sibling == nil {
            clipboard.setEnabled(false)
            microphone?.bind(.none)
        }
        if windowSwitch, microphoneRoute?.isRouted == true, let key = pickerBroker.handoffKey {
            // An authorized handoff keeps the route until the same device's next grant takes it, or it lapses.
            microphoneRouteHold = (key, nil)
            microphoneRouteLapse?.cancel()
            microphoneRouteLapse = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(WindowPickerBroker.handoffLifetime + 5))
                guard !Task.isCancelled, let self, self.scopedShare == nil else { return }
                self.endMicrophoneRoute()
            }
        } else if sibling == nil {
            endMicrophoneRoute()
        }
        audioFollow()   // the grant is revoked: its sound stops, and the server sends none of it meanwhile
        if sibling == nil, scopedStarting != share.publication.generation { finishScopedCapture() }
        noteDarkenShareEnded(reason: reason, windowSwitch: windowSwitch)
    }

    private func finishScopedCapture(epoch retiring: UUID? = nil, stream retiringStream: SCStream? = nil) {
        let token = retiring ?? streamCallbackEpoch
        func ownsCleanup() -> Bool {
            VirtualDesktopMode.cleanupOwns(virtualGrant: virtualDesktopGrant != nil || virtualDesktopAttempt != nil,
                                            epoch: token, liveEpoch: streamCallbackEpoch)
        }
        guard ownsCleanup() else { return }
        guard scopedShare == nil, scopedStarting == nil, !scopedCleanup else { return }
        let stream = retiringStream ?? capture.currentStream
        if let retiringStream, let current = capture.currentStream, current !== retiringStream { return }
        scopedCleanup = true
        guard ownsCleanup() else {
            scopedCleanup = false
            return
        }
        active = .none
        encoder = nil
        lastParameterSets = nil
        server.resetForNewStream()
        Task { @MainActor in
            guard ownsCleanup() else {
                scopedCleanup = false
                return
            }
            await capture.stop(owned: stream)
            guard ownsCleanup() else {
                scopedCleanup = false
                return
            }
            capture.clearFrameHandler(owned: stream)
            scopedCleanup = false
        }
    }

    private func scopedRecipientIsCurrent(_ recipient: ScopedRecipientChoice) -> Bool {
        let id = recipient.id
        return connections[id] === recipient.connection && recipient.connection.state == .ready
            && !revoked.contains(id) && routes[id]?.fingerprint == recipient.fingerprint && sessionPaired(id)
    }

    private func scopedSwitchMode(_ share: ScopedWindowShare) -> CatalogWindows.ScopedSwitchMode {
        let id = share.publication.recipient
        return .init(live: scopedWindowSwitchHellos[id] === share.connection,
                     legacy: scopedSiblingFollowHellos.contains(id))
    }

    private func scopedSiblings(in content: SCShareableContent, share: ScopedWindowShare) -> [WindowInfo] {
        let pid = share.process.processIdentifier
        let sameLaunch = NSRunningApplication(processIdentifier: pid).map(share.launched.matches) == true
        return content.windows.filter {
            $0.isOnScreen && CatalogWindows.scopedSibling(WindowCatalog.plain($0), ownPID: WindowCatalog.ownPID,
                                                         pid: pid, sameLaunch: sameLaunch)
        }.map(WindowCatalog.info)
    }

    private func scopedWindowDisappeared(_ share: ScopedWindowShare, trigger: String = "window.boundsUnavailable") async {
        guard scopedShare === share, !share.switchingSibling, !share.backgroundPaused else { return }
        let reading = lockReading
        if reading.locked {
            stopScopedShare(reason: DarkenPolicy.captureLossReason(locked: true, trigger: trigger),
                            windowSwitch: false, preserveOnScreenLock: reading == .screenLocked)
            return
        }
        sessionLog.notice("share.windowUnavailable trigger=\(trigger, privacy: .public) win=\(share.window.windowID, privacy: .public)")
        if scopedSwitchMode(share) == .live, captureAllowed() {
            publication.revoke(share.publication.generation)
            await refreshScopedWindows(share, closing: true)
        } else {
            stopScopedShare(reason: trigger, windowSwitch: false)
        }
    }

    private func stopClosedScopedShare(_ share: ScopedWindowShare, reason: String) {
        stopScopedShare(reason: reason, windowSwitch: false, keepConnection: true)
        publishPicker(share.publication.recipient)
    }

    private func canFollowScopedWindow(_ share: ScopedWindowShare) -> Bool {
        CatalogWindows.canFollowScopedWindow(routesInputToField: share.routesInputToField,
                                            hasAttachedDialog: hasScopedAttachedDialog(share))
    }

    private func hasScopedAttachedDialog(_ share: ScopedWindowShare) -> Bool {
        ScopedTaskUI.hasAttachedDialog(in: share.taskUI) {
            guard share.liveBounds() == share.frame,
                  let window = share.fitElement ?? WindowSizer.scopedElement(
                      windowID: share.window.windowID, pid: share.process.processIdentifier,
                      title: nil, bounds: share.frame) else { return nil }
            return ScopedTaskUI(window: window, process: share.process)
        }
    }

    private func canSendSessionThumbnails(for share: ScopedWindowShare) -> Bool {
        let id = share.publication.recipient
        return publishedScopedShare === share && !share.backgroundPaused && !share.switchingSibling &&
            !share.refitting && lockReading == .unlocked && captureAllowed() && !revoked.contains(id) &&
            connections[id] === share.connection && share.connection.state == .ready && sessionPaired(id) &&
            sessionThumbnailHellos[id] === share.connection && scopedSwitchMode(share) == .live &&
            NSRunningApplication(processIdentifier: share.process.processIdentifier).map(share.launched.matches) == true
    }

    private func scheduleSessionThumbnails(_ content: SCShareableContent, for share: ScopedWindowShare, includeSiblings: Bool = true) {
        let now = ProcessInfo.processInfo.systemUptime
        guard canSendSessionThumbnails(for: share), share.previewTask == nil,
              share.previewStartedAt.map({ now - $0 >= 4 }) ?? true else { return }
        share.previewStartedAt = now
        let ids = [share.window.windowID] + (share.siblingPreviewsEnabled && includeSiblings ? share.siblings.prefix(5).map(\.id) : [])
        let pid = share.process.processIdentifier
        let lock = lockGate.snapshot
        share.previewTask = Task { @MainActor [weak self, weak share] in
            guard let self, let share else { return }
            defer { share.previewTask = nil }
            for id in ids {
                guard !Task.isCancelled, self.lockGate.snapshot == lock, self.canSendSessionThumbnails(for: share) else { return }
                guard let window = content.windows.first(where: {
                    $0.windowID == id && $0.owningApplication?.processID == pid && $0.isOnScreen
                }) else { continue }
                guard let jpeg = await WindowCatalog.thumbnailJPEG(for: window), !Task.isCancelled,
                      self.lockGate.snapshot == lock, self.canSendSessionThumbnails(for: share),
                      id == share.window.windowID || (share.siblingPreviewsEnabled && share.siblings.contains(where: { $0.id == id })),
                      let payload = ImageBlob.encodeSessionThumbnail(scope: share.publication.generation, windowID: id, jpeg: jpeg)
                else { continue }
                self.server.sendScoped(StreamMessage(kind: .sessionThumbnail, timestamp: Date().timeIntervalSince1970,
                                                    isKeyframe: false, payload: payload), to: share.connection,
                                       generation: share.publication.generation, listLock: lock)
            }
        }
    }

    private func refreshScopedWindows(_ share: ScopedWindowShare, closing: Bool = false) async {
        let lock = lockGate.snapshot
        let current = {
            !Task.isCancelled && self.scopedShare === share && !share.backgroundPaused && !share.switchingSibling
                && (closing || self.publishedScopedShare === share)
                && lock.reading == .unlocked && self.lockGate.snapshot == lock
        }
        guard current() else { return }
        let (content, _) = await lookupPickerContent(timeout: CaptureAccessGate.probeTimeout, wanted: current)
        guard current() else { return }
        let mode = scopedSwitchMode(share)
        guard let content else {
            if closing { stopClosedScopedShare(share, reason: "window.closing.lookupFailed") }
            return
        }
        guard let order = scopedWindowOrder(for: share) else {
            if closing {
                stopClosedScopedShare(share, reason: "window.closing.lookupFailed")
            } else {
                scheduleSessionThumbnails(content, for: share, includeSiblings: false)
            }
            return
        }
        let visible = Set(order)
        let windows = scopedSiblings(in: content, share: share).filter { visible.contains($0.id) }
        let activeID = share.window.windowID
        let siblings = windows.filter { $0.id != activeID }.sorted { $0.id < $1.id }
        let changed = share.siblings != siblings
        share.siblings = siblings
        let eligible = Set(windows.map(\.id))
        let appeared = share.follow.observe(order: order, listed: eligible, active: activeID)
        if closing, !visible.contains(activeID) {
            if let fallback = share.follow.fallback(order: order.filter(eligible.contains), active: activeID),
               let sibling = siblings.first(where: { $0.id == fallback }),
               startScopedSiblingSwitch(sibling, from: share, closing: true) { return }
            stopClosedScopedShare(share, reason: "window.closed.noSibling")
            return
        }
        if changed && !closing { sendScopedCatalog() }
        if !closing { scheduleSessionThumbnails(content, for: share) }
        if mode == .live, let appeared, let sibling = siblings.first(where: { $0.id == appeared }),
           canFollowScopedWindow(share),
           startScopedSiblingSwitch(sibling, from: share, validate: { [weak self, weak share] in
               guard let self, let share else { return false }
               return self.canFollowScopedWindow(share)
           }) { return }
        if closing {
            stopClosedScopedShare(share, reason: "window.captureLost")
            return
        }
        guard !share.refitting else { return }
        let pid = share.process.processIdentifier
        guard mode != .disabled, share.iTermFitFrame == nil, !share.routesInputToField,
              let click = share.siblingClick, pickerNow - share.lastClick < 3,
              let route = routes[share.publication.recipient], let key = route.fingerprint,
              let front = order.first(where: eligible.contains),
              let sibling = siblings.first(where: { $0.id == front }),
              CatalogWindows.siblingAdvanced(front: front, atClick: click.windowOrder, eligible: eligible,
                                             becameFocused: scopedSiblingGainedFocus(sibling, pid: pid, before: click.focus)) else { return }
        if mode == .live {
            if canFollowScopedWindow(share), startScopedSiblingSwitch(sibling, from: share, validate: { [weak self, weak share] in
                guard let self, let share, self.pickerNow - share.lastClick < 3,
                      self.canFollowScopedWindow(share) else { return false }
                return self.scopedWindowOrder(for: share)?.first(where: eligible.contains) == sibling.id
                    && CatalogWindows.siblingAdvanced(front: sibling.id, atClick: click.windowOrder, eligible: eligible,
                                                      becameFocused: self.scopedSiblingGainedFocus(sibling, pid: pid, before: click.focus))
            }) { share.siblingClick = nil }
            return
        }
        guard pickerKey(for: share.publication.recipient) != nil,
              pickerSessionCurrent(share.publication.recipient, share.connection, key: key),
              let ticket = pickerBroker.beginFollow(from: share.publication.recipient, key: key, now: pickerNow) else { return }
        share.siblingClick = nil
        let source = WindowPickerBroker.Source(windowID: sibling.id, pid: pid, launched: share.launched,
                                               app: sibling.appName, title: sibling.title, bundleID: sibling.bundleID)
        startPick(ticket) { [weak self, weak share] in
            guard let self, let share else { return }
            let id = share.publication.recipient
            let wanted = {
                !Task.isCancelled && self.publishedScopedShare === share && !share.backgroundPaused
                    && !share.refitting && share.iTermFitFrame == nil
                    && self.pickerBroker.canPublish(ticket, now: self.pickerNow)
                    && self.pickerSessionCurrent(id, share.connection, key: key)
            }
            let (choice, _) = await self.pickedChoice(source, wanted: wanted)
            guard let choice, wanted(),
                  self.scopedWindowOrder(for: share)?.first(where: eligible.contains) == choice.id,
                  CatalogWindows.siblingAdvanced(front: choice.id, atClick: click.windowOrder, eligible: eligible,
                                                 becameFocused: self.scopedSiblingGainedFocus(choice.info, pid: pid, before: click.focus)),
                  wanted(),
                  self.pickerBroker.hold(ticket, source: Self.exactSource(choice, app: source.app),
                                         route: Self.handoffRoute(route), now: self.pickerNow) else {
                self.pickerBroker.finish(ticket)
                return
            }
            let grant = share.publication
            let controls = WindowPickerControls(pointer: grant.control, terminal: share.terminalRequested,
                                                clipboard: grant.clipboard, microphone: grant.microphone,
                                                defaultInput: self.microphoneRouteFromPicker, appAudio: grant.appAudio)
            self.pickerHandoffRoute = (key, route, controls)
            self.stopScopedShare(reason: "sibling.handoff", windowSwitch: true)
            self.markRevoked(id)
            self.pickerChanged()
        }
    }

    /// A sibling's exact grant is prepared on the same authenticated connection. The previous
    /// picture remains live through catalog proof. Only then is the old publication fenced.
    private func startScopedSiblingSwitch(_ sibling: WindowInfo, from share: ScopedWindowShare,
                                          closing: Bool = false, explicit: Bool = false, validate: @escaping () -> Bool = { true }) -> Bool {
        let id = share.publication.recipient
        let connection = share.connection
        guard scopedShare === share, !share.switchingSibling, (explicit || closing || !share.refitting), !share.backgroundPaused,
              scopedSwitchMode(share) == .live, let key = routes[id]?.fingerprint,
              pickerSessionCurrent(id, connection, key: key),
              let ticket = pickerBroker.beginFollow(from: id, key: key, now: pickerNow,
                                                    supersedingOffer: explicit || closing) else { return false }
        publication.setOffers(pickerBroker.liveOffers)
        share.switchingSibling = true
        let choice = ScopedWindowChoice(info: sibling, owner: share.process, launched: share.launched)
        let recipient = ScopedRecipientChoice(connection: connection, fingerprint: key, label: deviceName(connection))
        let grant = share.publication
        let lock = lockGate.snapshot
        startPick(ticket, liveConnection: connection) { [weak self, weak share] in
            guard let self, let share else { return }
            let wanted = {
                !Task.isCancelled && self.lockGate.snapshot == lock
                    && self.pickerBroker.canPublish(ticket, now: self.pickerNow)
                    && self.pickerSessionCurrent(id, connection, key: key)
            }
            while explicit && share.refitting && wanted() && self.scopedShare === share && !share.backgroundPaused {
                try? await Task.sleep(for: .milliseconds(55))
            }
            let wasRouted = self.microphoneRoute?.isRouted == true
            let defaultInputFromPicker = self.microphoneRouteFromPicker
            var triggerWithdrawn = false
            var terminalRefused = false
            let switched = await self.performScopedGrant(
                choice, to: recipient, pointer: share.pointerRequested, terminal: share.terminalRequested,
                clipboard: grant.clipboard, microphone: grant.microphone, appAudio: grant.appAudio,
                defaultInput: false, keepConnectionOnAbort: true,
                requestAutomationPermission: false, refreshPickedInfo: true, replacing: share, closingPrevious: closing,
                validateReplacement: {
                    let valid = validate()
                    if !valid { triggerWithdrawn = true }
                    return valid
                }, terminalPreflightRefused: { terminalRefused = true }, stillWanted: wanted
            )
            share.switchingSibling = false
            if switched {
                self.pickerBroker.finish(ticket)
                return
            }

            // The original window must pass the same exact grant checks on rollback. Keep the
            // failed sibling in the visibility baseline so the next catalog refresh won't retry it.
            share.follow.seen.insert(sibling.id)
            let retired = self.scopedShare == nil ? self.scopedStarting : nil
            if let restore = CatalogWindows.scopedRollbackReservation(retired, closing: closing, wanted: wanted(),
                                                                     windowLive: share.liveBounds() != nil) {
                let original = ScopedWindowChoice(info: share.info, owner: share.process, launched: share.launched)
                _ = await self.performScopedGrant(
                    original, to: recipient, pointer: share.pointerRequested, terminal: share.terminalRequested,
                    clipboard: grant.clipboard, microphone: grant.microphone, appAudio: grant.appAudio,
                    defaultInput: wasRouted, keepConnectionOnAbort: true, requestAutomationPermission: false,
                    refreshPickedInfo: true, restoring: (restore, share.window.windowID, share.follow, defaultInputFromPicker),
                    stillWanted: wanted
                )
            }
            if let retired, self.scopedStarting == retired {
                self.scopedStarting = nil
                self.switching = false
                self.finishScopedCapture()
            }
            let reportFailure = !Task.isCancelled && self.lockGate.snapshot == lock
                && self.pickerSessionCurrent(id, connection, key: key)
            self.pickerBroker.finish(ticket)
            guard reportFailure else {
                if self.scopedShare == nil, !self.explicitDisconnects.contains(id),
                   self.pickerSessionCurrent(id, connection, key: key) {
                    self.publishPicker(id)
                }
                return
            }
            if self.scopedShare === share {
                if !closing, !share.backgroundPaused, share.liveBounds() == nil {
                    await self.scopedWindowDisappeared(share)
                    return
                }
                if closing || (self.publication.grant != grant && !share.backgroundPaused) {
                    self.stopScopedShare(reason: "sibling.switchFailed", windowSwitch: false, keepConnection: true)
                } else if share.refitAgain, !share.backgroundPaused {
                    self.refitScopedShare(share)
                }
            }
            if let current = self.publishedScopedShare, current.connection === connection {
                if !triggerWithdrawn && (explicit || (!terminalRefused && !current.routesInputToField)) {
                    current.switchFailurePending = true
                }
                self.sendScopedCatalog()
            } else if self.scopedShare == nil {
                self.sendScopedList(to: connection, switchFailed: true)
            }
        }
        return true
    }

    /// Live, front to back. The IDs here are local evidence only. The catalog decides which can be shared.
    private func scopedWindowOrder(for share: ScopedWindowShare) -> [UInt32]? {
        let pid = share.process.processIdentifier
        guard let ordered = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]],
              NSRunningApplication(processIdentifier: pid).map(share.launched.matches) == true else { return nil }
        return ordered.compactMap {
            guard ($0[kCGWindowOwnerPID as String] as? pid_t) == pid else { return nil }
            return $0[kCGWindowNumber as String] as? UInt32
        }
    }

    private func scopedSiblingGainedFocus(_ sibling: WindowInfo, pid: pid_t, before: WindowSizer.Focus?) -> Bool {
        CatalogWindows.siblingGainedFocus(before: before, sameWindow: { CFEqual($0, $1) }) {
            guard let bounds = Self.liveBounds(of: sibling.id),
                  let element = WindowSizer.scopedElement(windowID: sibling.id, pid: pid, title: sibling.title, bounds: bounds),
                  WindowSizer.isFocused(element, pid: pid) else { return nil }
            return element
        }
    }

    package func stopMacTerminals(completed: @escaping @MainActor (Bool) -> Void) {
        endMacTerminals(reason: .exited, completed: completed)
    }

    /// Settings can be used before the identity and host coordinator finish starting.
    package static func requestMacTerminalCleanup(acceptDurableIntent: Bool,
                                                   completed: @escaping @MainActor (Bool) -> Void) {
        guard let keeper = MacTerminalKeeperClient.standard else {
            completed(false)
            return
        }
        keeper.clear(acceptDurableIntent: acceptDurableIntent, completed: completed)
    }

    package func setMacTerminalAllowed(_ enabled: Bool, completed: @escaping @MainActor (Bool) -> Void = { _ in }) {
        allowsMacTerminal = enabled && scopedWindowMode
        if !allowsMacTerminal, let owner = viewerModeOwner, viewerModes[owner]?.selected?.mode == .terminal {
            resetViewerMode(owner)
        }
        if allowsMacTerminal { completed(true) }
        else { endMacTerminals(reason: .unavailable, completed: completed) }
        republishPickers()
    }

    package func prepareMacTerminals(enabled: Bool) async {
        allowsMacTerminal = enabled && scopedWindowMode
        await macTerminal.reconcileKeeper(host: remote?.identity?.fingerprint,
                                          pairings: remote?.pairedAtByFingerprint ?? [:], enabled: allowsMacTerminal)
    }

    private func endMacTerminals(reason: MacTerminal.EndReason, completed: @escaping @MainActor (Bool) -> Void) {
        macTerminalEpoch.withLock { $0 &+= 1 }
        macTerminal.stopAll(reason: reason, completed: completed)
    }

    private func detachMacTerminals(reason: MacTerminal.EndReason) {
        macTerminalEpoch.withLock { $0 &+= 1 }
        macTerminal.detachAll(reason: reason)
    }

    private func macTerminalResumeOwner(for id: ObjectIdentifier, _ connection: NWConnection) -> HostMacTerminal.ResumeOwner? {
        guard let hello = macTerminalHellos[id], hello.connection === connection, hello.resume else { return nil }
        return currentMacTerminalPairing(for: id)
    }

    private func currentMacTerminalPairing(for id: ObjectIdentifier) -> HostMacTerminal.ResumeOwner? {
        guard let owner = macTerminalPairings[id],
              routes[id]?.fingerprint == owner.fingerprint,
              remote?.pairedDevice(for: owner.fingerprint)?.pairedAt == owner.pairedAt else { return nil }
        return owner
    }

    private func offersMacTerminal(to id: ObjectIdentifier, _ connection: NWConnection) -> Bool {
        allowsMacTerminal && scopedWindowMode && !synthetic && !shuttingDown
            && remote?.identity != nil
            && lockGate.established && lockReading == .unlocked && !revoked.contains(id)
            && sessionPaired(id) && routes[id]?.encrypted == true && currentMacTerminalPairing(for: id) != nil
            && connections[id] === connection && macTerminalHellos[id]?.connection === connection && connection.state == .ready
    }

    private func scopedList(share: ScopedWindowShare?, for id: ObjectIdentifier, at lock: LockGate.Snapshot) -> WindowList {
        let reading = lock.reading
        let share = reading.locked ? nil : share
        var list = WindowList(macName: macName, windows: share.map { [$0.info] + $0.siblings } ?? [], active: share?.source ?? .none,
                              launchID: launchID, hostVersion: hostVersion, protocol: SillProtocol.current,
                              gestures: nil, clipboard: share?.publication.clipboard == true ? clipboard.advertised : nil)
        list.scopedWindow = true
        if let connection = connections[id] { advertiseUpload(connection, at: lock, in: &list) }
        if reading.locked { return LockPolicy.list(list, reading: reading) }
        if let session = viewerModes[id], let connection = connections[id] {
            let mirror: ViewerMirrorState? = mirrorCapture.flatMap { capture in
                guard capture.recipient == id, session.activeMode == .mirror else { return nil }
                let canControl = AXIsProcessTrusted()
                let controlScope = canControl ? publication.mirrorInputScope(for: id, generation: capture.generation) : nil
                return ViewerMirrorState(displays: capture.displays, display: capture.displayUUID,
                                         canControl: canControl, controlScope: controlScope, spaces: mirrorSpaces?.offer,
                                         inputPaused: mirrorInputPaused ? true : nil,
                                         pictureScope: capture.generation.uuidString.lowercased(),
                                         automaticControl: session.automaticMirrorControl ? true : nil,
                                         workspaces: mirrorWorkspaceHellos[id] === connection ? mirrorWorkspaces : nil,
                                         fieldTap: controlScope != nil && mirrorFieldTaps(id, connection)
                                             ? ScopedFieldTap.mirrorGeneration : nil)
            }
            list.viewerModes = session.offer(offeredViewerModes(to: connection), at: lock.revision, mirror: mirror)
            if let mirror {
                list.active = .desktop
                if mirror.controlScope != nil { list.keyRepeat = KeyRepeat.generation }
                if let grant = publication.grant, grant.recipient == id, grant.appAudio {
                    list.scopedAudio = grant.generation.uuidString.lowercased()
                }
            }
        }
        if !synthetic, !shuttingDown, !revoked.contains(id), sessionPaired(id),
           let connection = connections[id], fileReceiveHellos[id] === connection, routes[id]?.encrypted == true {
            list.galaxyUpdate = FileTransfer.updateGeneration
            if stagedAppleUpdates != nil { list.appleUpdate = FileTransfer.appleUpdateGeneration }
        }
        if let connection = connections[id], offersMacTerminal(to: id, connection) {
            list.macTerminal = MacTerminal.generation
            if macTerminalResumeOwner(for: id, connection) != nil {
                list.macTerminalResume = MacTerminal.resumeGeneration
                if macTerminalHellos[id]?.persistence == true, macTerminal.offersPersistence {
                    list.macTerminalPersistence = MacTerminal.persistenceGeneration
                }
            }
        }
        if let share {
            if share.publication.recipient == id {
                list.scopedWindowSwitch = scopedSwitchMode(share).scope(share.publication.generation)
                list.scopedFrameRate = scopedFrameRate(for: share, to: id)
                if list.scopedWindowSwitch != nil, sessionThumbnailHellos[id] === share.connection {
                    list.siblingWindowPreviews = share.siblingPreviewsEnabled
                }
                if list.scopedWindowSwitch != nil, sessionCheckHellos[id] === share.connection {
                    list.sessionCheck = SessionCheck.version
                }
            }
            if list.scopedWindowSwitch != nil, scopedFocusRecipient(share, id: id) {
                list.scopedFieldFocus = ScopedFieldFocus.generation
            }
            list.terminalInput = share.terminalBinding?.feedback(
                supportsUnavailable: share.publication.recipient == id && terminalInputFeedbackHellos[id] === share.connection)
            if list.terminalInput == 1 {
                if !share.routesInputToField, share.publication.recipient == id,
                   terminalKeyExtrasHellos[id] === share.connection {
                    list.terminalKeyExtras = TerminalShortcut.generation
                }
            }
        }
        list.scopedField = share?.actions?.fieldEditor?.token
        if let share {
            let backspace = inlineBackspaceHellos[id] === share.connection
            let literalInput = inlineLiteralInputHellos[id] === share.connection
            let submit = inlineSubmitHellos[id] === share.connection
            let fieldTap = scopedFieldTapHellos[id] === share.connection
            let authorizedRecipient = (backspace || literalInput || submit || fieldTap) && ownsScopedControl(share, for: id)
            // The current share's identity stays valid during a refit. Editing and the tap echo
            // still require a live AX window and matching bounds.
            if authorizedRecipient, fieldTap, share.actions != nil || share.usesPanelPointer {
                list.scopedFieldTap = ScopedFieldTap.generation
                list.fieldTapScope = share.publication.generation.uuidString.lowercased()
                if scopedSliderRecipient(share, id: id) { list.scopedSlider = ScopedSlider.generation }
            }
            if let actions = share.actions {
                let authorized = authorizedRecipient && allowsScopedAX(share)
                list.inlineField = actions.inlineEditor?.grant(backspace: authorized && backspace,
                                                               literalInput: authorized && literalInput,
                                                               submit: authorized && submit)
                if authorized, fieldTap {
                    list.fieldTap = list.inlineField != nil ? actions.inlineEditor?.fieldTap : actions.fieldEditor?.fieldTap
                }
            }
        }
        if let share, share.publication.microphone {
            list.microphone = target.deviceMicrophone ? micAdvertised : 0
            list.scopedMic = share.publication.generation.uuidString.lowercased()
        }
        if let share, share.publication.recipient == id, sessionPaired(id),
           scopedMicSetupHellos[id] === share.connection {
            if !target.deviceMicrophone { list.scopedMicSetup = ScopedMicrophoneSetup.off.rawValue }
            else if !scopedMicrophoneAvailable { list.scopedMicSetup = ScopedMicrophoneSetup.driverUnavailable.rawValue }
            else if !share.publication.microphone { list.scopedMicSetup = ScopedMicrophoneSetup.reselect.rawValue }
        }
        if let share, share.publication.appAudio,
           scopedAudioHellos[share.publication.recipient] === share.connection {
            list.scopedAudio = share.publication.generation.uuidString.lowercased()
        }
        list.windowPicker = pickerState(for: id)
        if list.windowPicker != nil, offersMacDock(to: id) { list.macDock = MacDock.version }
        if !shuttingDown, sessionPaired(id) {
            list.scopedViewport = 1
            if let connection = connections[id], scopedScrollHellos[id] === connection { list.scopedScroll = ScopedScroll.generation }
            if let share, share.publication.recipient == id, scopedDividerRecipient(share), allowsScopedAX(share) {
                list.scopedDivider = share.divider?.descriptor()
            }
        }
        return list
    }

    private func sendScopedList(to connection: NWConnection, share: ScopedWindowShare? = nil, switchFailed: Bool = false) {
        let id = ObjectIdentifier(connection)
        let snapshot = lockGate.snapshot
        var list = scopedList(share: share, for: id, at: snapshot)
        if switchFailed, snapshot.reading == .unlocked, scopedWindowSwitchHellos[id] === connection, sessionPaired(id) {
            list.scopedWindowSwitchFailed = true
        }
        let fence = ScreenSignInFence.shared.snapshot
        if snapshot.reading == .screenLocked {
            let hello = screenSignInHellos[id]
            let publication = screenSignInPublication(for: id, snapshot: snapshot, fence: fence,
                                                      feedback: hello?.connection === connection && hello?.includesFeedback == true)
            list.screenSignIn = publication.token
            list.screenSignInStatus = publication.status
            if publication.token != nil, hello?.connection === connection, hello?.includesDisplay == true {
                list.screenSignInDisplay = ScreenSignIn.displayGeneration
                // The handoff only beside this same peer's display offer, only where its hello said it.
                if hello?.includesHandoff == true { list.screenSignInHandoff = ScreenSignIn.handoffGeneration }
            }
        }
        let offer = list.windowPicker?.offer.flatMap(UUID.init(uuidString:))
        let message = StreamMessage(kind: .windowList, timestamp: Date().timeIntervalSince1970, isKeyframe: false,
                                    payload: Wire.encode(list))
        let mirror = mirrorCapture.flatMap { $0.recipient == id && list.viewerModes?.active == .mirror ? $0.generation : nil }
        server.sendScoped(message, to: connection, generation: share?.publication.generation ?? mirror, offer: offer,
                          listLock: snapshot, uploadGrant: list.uploadGrant.flatMap(UUID.init(uuidString:)),
                          signInFence: list.screenSignIn != nil || list.screenSignInStatus != nil ? fence : nil, modeState: list.viewerModes)
        if let share, list.scopedFieldFocus == ScopedFieldFocus.generation, let scope = list.scopedWindowSwitch {
            if share.focusedKeyboard == nil {
                share.focusedKeyboard = ScopedFocusedKeyboard(pid: share.process.processIdentifier, scope: scope, target: {
                    [weak self, weak share] in
                    guard let self, let share, self.scopedFocusRecipient(share, id: id),
                          !share.backgroundPaused, !share.switchingSibling, self.allowsScopedAX(share),
                          let window = share.fitElement else { return nil }
                    return (window, share.frame)
                }, publish: { [weak self, weak share] hint, _, _ in
                    guard let self, let share, self.scopedFocusRecipient(share, id: id) else { return }
                    let message = StreamMessage(kind: .scopedFieldFocus, timestamp: Date().timeIntervalSince1970,
                                                isKeyframe: false, payload: Wire.encode(hint))
                    self.server.sendScoped(message, to: share.connection, generation: share.publication.generation)
                })
            }
            share.focusedKeyboard?.refresh()
        }
    }

    private var publishedScopedShare: ScopedWindowShare? {
        guard let share = scopedShare, active == share.source, publication.grant == share.publication else { return nil }
        return share
    }

    private func sendScopedCatalog() {
        guard let share = publishedScopedShare else { return }
        // Behind an edit in flight the list waits; the edit's reply publishes it (`publishDeferred`), so a
        // picker or grant change made meanwhile still reaches the recipient.
        if share.actions?.inlineEditor?.awaitingReply == true {
            share.actions?.inlineEditor?.publishDeferred = true
            return
        }
        guard share.actions?.fieldEditor?.awaitingReceipt != true else { return }
        sendScopedList(to: share.connection, share: share, switchFailed: share.switchFailurePending)
        share.switchFailurePending = false
    }

    private func refreshUnlockDialog(_ share: ScopedWindowShare) {
        guard share.publication.control, !share.backgroundPaused,
              unlockDialogHellos[share.publication.recipient] === share.connection,
              let scope = scopedSwitchMode(share).scope(share.publication.generation) else {
            dismissUnlockDialog(share)
            return
        }
        let session = unlockDialogSession ?? UnlockDialogSession()
        unlockDialogSession = session
        guard let message = session.refresh(appName: share.process.localizedName ?? "",
                                            sharedPID: share.process.processIdentifier,
                                            sharedWindowID: share.window.windowID, scope: scope) else { return }
        sendUnlockDialog(message, share: share)
    }

    private func dismissUnlockDialog(_ share: ScopedWindowShare) {
        guard let session = unlockDialogSession else { return }
        if let hide = session.stop(), share.connection.state == .ready {
            sendUnlockDialog(hide, share: share)
        }
        unlockDialogSession = nil
    }

    private func sendUnlockDialog(_ message: UnlockDialog, share: ScopedWindowShare) {
        server.sendScoped(StreamMessage(kind: .unlockDialog, timestamp: Date().timeIntervalSince1970,
                                        isKeyframe: false, payload: message.encoded), to: share.connection,
                          generation: share.publication.generation)
    }

    private func sendScopedMenu(_ menu: MacMenu, share: ScopedWindowShare) {
        server.sendScoped(StreamMessage(kind: .macMenu, timestamp: Date().timeIntervalSince1970, isKeyframe: false,
                                        payload: Wire.encode(menu)), to: share.connection,
                          generation: share.publication.generation)
    }

    // MARK: AppShare: sign in at this user's own locked Mac (ScreenSignIn; ScreenSignInPolicy, ScreenSignInRelay)
    //
    // A paired, encrypted session whose hello said `screenSignIn` 1 is offered a single-use token on its locked list
    // while this user's own screen is locked (never off console); its device runs Apple's account authentication
    // against Screen Sharing through the relay, which passes the handshake alone. Every kind 206 is judged at dispatch
    // against the token, the connection and the stamp it was offered under; the server fences what goes out again.
    // An unlock (raw or confirmed), any reading or console change, a revoked, forgotten or gone session and a stop end
    // the attempt. An accepted account is never an unlock: only macOS's confirmed reading is.

    private static func screenSignInClock() -> Double { ProcessInfo.processInfo.systemUptime }

    private func screenSignInFacts(_ id: ObjectIdentifier, gate: LockGate.Snapshot,
                                   fence: ScreenSignInFence.Snapshot) -> ScreenSignInPolicy.Facts {
        let connection = connections[id]
        return ScreenSignInPolicy.Facts(
            hello: connection != nil && screenSignInHellos[id]?.connection === connection, paired: sessionPaired(id),
            encrypted: routes[id]?.encrypted == true && routes[id]?.fingerprint != nil, ready: connection?.state == .ready,
            revoked: revoked.contains(id), shuttingDown: shuttingDown, established: lockGate.established,
            reading: gate.reading, rawStillLocked: fence.rawLocked)
    }

    private func screenSignInPublication(for id: ObjectIdentifier, snapshot: LockGate.Snapshot,
                                         fence: ScreenSignInFence.Snapshot, feedback: Bool) -> (token: String?, status: String?) {
        let eligible = scopedWindowMode && snapshot == lockGate.snapshot
            && ScreenSignInPolicy.offers(screenSignInFacts(id, gate: snapshot, fence: fence))
        return screenSignInOffers.publication(for: id, eligible: eligible, feedback: feedback,
                                              stamp: .init(revision: snapshot.revision, fence: fence.epoch),
                                              now: Self.screenSignInClock())
    }

    private func handleScreenSignIn(_ message: StreamMessage, from connection: NWConnection, arrived: LockGate.Snapshot) {
        let id = ObjectIdentifier(connection)
        guard scopedWindowMode, connections[id] === connection, message.payload.count <= ScreenSignIn.maxPayloadBytes,
              let frame = ScreenSignIn.Frame.decode(message.payload), frame.op.fromDevice else { return }
        // A `release` or `renew`: only the exact held or pending handoff of this connection and token, any lock state.
        if frame.op == .release || frame.op == .renew { screenSignInControl(frame, from: connection); return }
        let gate = lockGate.snapshot, fence = ScreenSignInFence.shared.snapshot
        let stamp = ScreenSignInPolicy.Stamp(revision: gate.revision, fence: fence.epoch)
        let relay = screenSignInRelay.flatMap { $0.token == frame.token && $0.connectionID == id ? $0 : nil }
        let facts = screenSignInFacts(id, gate: gate, fence: fence)
        let sessionLost = !facts.ready || !facts.paired || facts.revoked
        let eligibleClose = frame.op == .close && !sessionLost && arrived == gate && ScreenSignInPolicy.offers(facts)
        // An exact Close, or a session loss, matches the live relay or the pending attempt before eligibility or stamp.
        if frame.op == .close || sessionLost {
            let matched = screenSignInLedger.current(connection: id, attempt: frame.token)
            if relay != nil || matched != nil {
                let attempt = matched ?? screenSignInAttempt(connection: id, attempt: frame.token, epoch: relay?.stamp.fence ?? fence.epoch)
                _ = screenSignInLedger.queued(viewerClose: frame.op == .close, sessionLost: sessionLost && frame.op != .close,
                                             confirmedUnlock: false, rawLocked: fence.rawLocked, unlock: rawWitness(fence.unlock),
                                             readingLocked: gate.reading == .screenLocked, attempt: attempt)
                // A normal eligible Close retires the ledger and ends the channel with no error frame.
                if eligibleClose, let relay, relay.stamp == stamp {
                    relay.device(frame)
                    return
                }
                relay?.revoke(.closed, source: frame.op == .close ? .viewerClose : .sessionGone)
                if frame.op == .open { server.sendScreenSignIn(.error(.closed, token: frame.token), to: connection, stamp: stamp) }
                return
            }
        }
        guard arrived == gate, ScreenSignInPolicy.offers(facts) else {
            if let relay {
                let sessionLost = !facts.ready || !facts.paired || facts.revoked
                let viewerClose = frame.op == .close
                let source: ScreenSignInRelay.CloseSource
                if viewerClose { source = .viewerClose }
                else if sessionLost { source = .sessionGone }
                else if gate.reading == .unlocked { source = .confirmedUnlock }
                else { source = .rawLockFence }
                let attempt = screenSignInAttempt(connection: relay.connectionID, attempt: relay.token, epoch: relay.stamp.fence)
                // Close and session loss are terminal before a queued frame is preserved for the raw unlock.
                _ = screenSignInLedger.queued(viewerClose: viewerClose, sessionLost: sessionLost,
                                             confirmedUnlock: gate.reading == .unlocked && !viewerClose && !sessionLost,
                                             rawLocked: fence.rawLocked, unlock: rawWitness(fence.unlock),
                                             readingLocked: gate.reading == .screenLocked, attempt: attempt)
                relay.revoke(.closed, source: source)
            }
            if frame.op == .open { server.sendScreenSignIn(.error(.closed, token: frame.token), to: connection, stamp: stamp) }
            return
        }
        guard frame.op == .open else {
            // Only the attempt this token opened, under the stamp it opened at; anything else is dropped.
            if let relay, relay.stamp == stamp { relay.device(frame) }
            else if let relay {
                _ = screenSignInLedger.observe(rawLocked: fence.rawLocked, unlock: rawWitness(fence.unlock), fenceEpoch: fence.epoch)
                relay.revoke(.closed, source: .rawLockFence)
            }
            return
        }
        // The interactive view only where it was negotiated (and so advertised beside this offer); never consumed.
        let interactive = frame.interactiveOpen
        if interactive, screenSignInHellos[id]?.connection !== connection || screenSignInHellos[id]?.includesDisplay != true {
            server.sendScreenSignIn(.error(.denied, token: frame.token), to: connection, stamp: stamp)
            return
        }
        // The handoff ([2]) likewise only where negotiated and so advertised beside this display offer.
        let handoff = frame.handoffOpen
        if handoff, screenSignInHellos[id]?.connection !== connection || screenSignInHellos[id]?.includesHandoff != true
            || screenSignInHeld != nil {
            server.sendScreenSignIn(.error(.denied, token: frame.token), to: connection, stamp: stamp)
            return
        }
        if let refusal = screenSignInOffers.consume(frame.token, for: id, stamp: stamp, now: Self.screenSignInClock()) {
            server.sendScreenSignIn(.error(refusal, token: frame.token), to: connection, stamp: stamp)
            return
        }
        let token = frame.token
        let server = server
        let ledger = screenSignInLedger
        // A new attempt replaces any write the previous one accepted. Opening itself still records nothing.
        let generation = DarkenPolicy.keepsSignInWitness(.replacement)
            ? ledger.generation()
            : ledger.begin(connection: id, attempt: token, epoch: stamp.fence)
        let started = ScreenSignInRelay(token: token, connectionID: id, stamp: stamp,
                                        includesAccount: screenSignInHellos[id]?.includesAccount == true,
                                        interactive: interactive, handoff: handoff,
                                        writeBlockedBy: { [lockGate] in
                                            let gate = lockGate.snapshot, fence = ScreenSignInFence.shared.snapshot
                                            guard connection.state == .ready else { return .sessionGone }
                                            guard gate.reading != .unlocked else { return .confirmedUnlock }
                                            guard gate.reading == .screenLocked, gate.revision == stamp.revision,
                                                  fence.rawLocked, fence.epoch == stamp.fence else { return .rawLockFence }
                                            return nil
                                        },
                                        onInteractiveWrite: { connectionID, attempt, epoch, send in
                                            ledger.commitSend(connection: connectionID, attempt: attempt, epoch: epoch,
                                                             generation: generation,
                                                             clock: { ProcessInfo.processInfo.systemUptime }, send: send)
                                        },
                                        handoffVerdict: {
                                            let fence = ScreenSignInFence.shared.snapshot
                                            return (ScreenSignInPolicy.Handoff.verdict(unlock: fence.unlock,
                                                                                       linkReady: connection.state == .ready),
                                                    fence.epoch)
                                        },
                                        handedOff: { [weak self] holder in
                                            Task { @MainActor in
                                                guard let self else { holder.release(); return }
                                                self.screenSignInAdopt(holder, connection: connection)
                                            }
                                        },
                                        handoffGone: { [weak self] in
                                            Task { @MainActor in self?.screenSignInHeldEnd(token: token, because: .appleEnded) }
                                        },
                                        deliver: { f, live in server.sendScreenSignIn(f, to: connection, stamp: stamp, live: live) },
                                        ended: { [weak self] _, cause in
                                            Task { @MainActor in self?.screenSignInEnded(token, cause: cause) }
                                        })
        screenSignInRelay = started
        screenSignInReleasedToken = nil
        print(handoff ? "Screen sign-in: a paired device opened Apple's account sign-in and lock screen with the foreground handoff."
              : interactive ? "Screen sign-in: a paired device opened Apple's account sign-in and lock screen through Screen Sharing."
                          : "Screen sign-in: a paired device opened Apple's account sign-in through Screen Sharing.")
        started.start()
        republishPickers()
    }

    /// The attempt is over: its token retired; the session's next list, after the cool-down, offers a fresh one.
    private func screenSignInEnded(_ token: String, cause: ScreenSignInRelay.CloseSource) {
        guard let relay = screenSignInRelay, relay.token == token else { return }
        let attempt = screenSignInAttempt(connection: relay.connectionID, attempt: relay.token, epoch: relay.stamp.fence)
        screenSignInRelay = nil
        // A transition already bound to this attempt stays. The first look otherwise uses the pending-unlock
        // reading, not the raw-lock bit alone, and the end does not sample the lock again after that.
        let fence = ScreenSignInFence.shared.snapshot
        _ = screenSignInLedger.observe(rawLocked: fence.rawLocked, unlock: rawWitness(fence.unlock), fenceEpoch: fence.epoch)
        _ = screenSignInLedger.ended(cause: cause.rawValue, attempt: attempt)
        screenSignInOffers.ended(token, now: Self.screenSignInClock())
        republishPickers()
        let gate = lockGate.snapshot, nextAllowedAt = screenSignInOffers.nextAllowedAt
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(ScreenSignInPolicy.coolDown + 0.1))
            guard let self, gate.reading == .screenLocked, self.lockGate.snapshot == gate,
                  self.screenSignInOffers.nextAllowedAt == nextAllowedAt,
                  ScreenSignInFence.shared.snapshot.rawLocked else { return }
            self.republishPickers()
        }
    }

    /// The gate's reading changed: confirmed unlocked, the attempt waiting after an accepted account closes; any other
    /// change of the reading ends it.
    private func screenSignInLockChanged(_ now: LockPolicy.Reading) {
        // Settlement already consumed a matching write. Staying on the lock screen keeps it; the raw epoch
        // fence drops a relock. Leaving the lock screen without unlocking drops it too.
        if now != .unlocked, now != .screenLocked, !DarkenPolicy.keepsSignInWitness(.relock) {
            screenSignInLedger.drop()
        }
        if now == .unlocked, screenSignInHeld != nil { screenSignInHeld?.gateUnlockedSeen = true }
        screenSignInHeldCheck()
        guard let relay = screenSignInRelay else { return }
        if now == .unlocked { relay.unlocked() }
        else if relay.stamp.revision != lockGate.snapshot.revision { relay.revoke(.closed, source: .rawLockFence) }
    }

    /// A new raw epoch retires every earlier offer; a fresh locked witness can also make the next offer eligible.
    /// `boundTo` is the attempt and fence position recorded when this look was produced. The live relay and the
    /// offers follow the fence as it is now, so a delayed older loss does not close a sign-in opened after it.
    private func screenSignInFenceChanged(observed _: ScreenSignInFence.Snapshot, boundTo look: DarkenPolicy.FenceLook) {
        let gate = lockGate.snapshot
        _ = screenSignInLedger.deliver(look)
        let live = ScreenSignInFence.shared.snapshot
        if let relay = screenSignInRelay, !live.rawLocked || relay.stamp.fence != live.epoch {
            relay.rawChanged()
        }
        screenSignInHeldCheck()
        if live.rawLocked {
            screenSignInOffers.revokeStale(stamp: .init(revision: gate.revision, fence: live.epoch))
        } else {
            screenSignInOffers.revokeAll()
        }
        if lockGate.established, gate.reading == .screenLocked { republishPickers() }
    }

    private func screenSignInGone(_ id: ObjectIdentifier) {
        screenSignInHellos[id] = nil
        screenSignInOffers.forget(id)
        if !DarkenPolicy.keepsSignInWitness(.revoke) {
            screenSignInLedger.drop(connection: id)
        }
        if let relay = screenSignInRelay, relay.connectionID == id { relay.revoke(.closed, source: .sessionGone) }
        if let held = screenSignInHeld, held.holder.identity.connectionID == id {
            screenSignInHeldEnd(token: held.holder.identity.token, because: .session)
        }
    }

    private func screenSignInStopAll() {
        if !DarkenPolicy.keepsSignInWitness(.revoke) { screenSignInLedger.drop() }
        screenSignInOffers.revokeAll()
        screenSignInRelay?.revoke(.closed)
        if let held = screenSignInHeld { screenSignInHeldEnd(token: held.holder.identity.token, because: .stop) }
    }

    // MARK: The sign-in handoff (ScreenSignInPolicy.Handoff, ScreenSignInHandoffHolder)
    //
    // At this user's own verified unlock the relay of a negotiated [2] attempt hands its authenticated Screen Sharing
    // socket to a holder, which never reads or writes it: Apple's genuine session stays open only while the same paired
    // foreground device chooses or uses one window, never to keep the Mac unlocked otherwise. Nothing here captures,
    // posts input or changes a setting; the picker and capture still wait for the gate's settled unlock of this user.

    /// Why a held socket was released (a fixed word for the log; nothing of the session).
    private enum HeldEnd: String { case released, stop, session, lock, lease, share, picker, appleEnded = "apple-ended", refused }

    private func screenSignInAdopt(_ holder: ScreenSignInHandoffHolder, connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        let token = holder.identity.token
        guard scopedWindowMode, !shuttingDown, holder.identity.connectionID == id, connections[id] === connection,
              screenSignInHeld == nil, screenSignInReleasedToken != token else {
            let release = screenSignInReleasedToken == token
            screenSignInReleasedToken = nil
            holder.release()
            if !release { server.sendScreenSignIn(.init(op: .close, token: token), to: connection, stamp: holder.identity.stamp) }
            print("Screen sign-in: the handoff was not kept (reason: \(release ? HeldEnd.released.rawValue : HeldEnd.refused.rawValue)).")
            return
        }
        let now = Self.screenSignInClock()
        screenSignInHeld = (holder, connection, .init(token: token, connection: id, heldAt: now),
                            pickerSeen: false, shareSeen: false, gateUnlockedSeen: lockReading == .unlocked)
        print("Screen sign-in: the handoff holds Apple's session for the paired device's foreground choice.")
        screenSignInHeldTick?.cancel()
        screenSignInHeldTick = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, self.screenSignInHeld != nil else { return }
                self.screenSignInHeldCheck()
            }
        }
        screenSignInHeldCheck()
    }

    /// Everything that keeps the held socket, judged now (ScreenSignInPolicy.Handoff.holds); anything else releases it.
    private func screenSignInHeldCheck() {
        guard var held = screenSignInHeld else { return }
        let identity = held.holder.identity
        let id = identity.connectionID
        let now = Self.screenSignInClock()
        let fence = ScreenSignInFence.shared.snapshot
        // The lease is judged against the deadline that ran before anything this check sees (a grant, a picker): a
        // 90-second allowance or a renewal that lapsed while the main actor was busy is not revived.
        if held.lease.expired(now: now) { screenSignInHeldEnd(token: identity.token, because: .lease); return }
        let mine = scopedShare.map { $0.publication.recipient == id && $0.connection === held.connection } ?? false
        if mine, publishedScopedShare != nil { held.shareSeen = true; held.lease.grant() }
        let key = routes[id]?.fingerprint
        // This connection's own chooser: its picker on the list, or its own pick being looked up or granted (the list
        // may omit the picker for a moment then; that is never an end).
        let ownPick = key.map { pickTasks[$0] != nil } ?? false
        let picker = pickerState(for: id) != nil || ownPick
        if picker { held.pickerSeen = true }
        if lockReading == .unlocked { held.gateUnlockedSeen = true }
        screenSignInHeld = held
        let facts = ScreenSignInPolicy.Handoff.HoldFacts(
            connectionCurrent: connections[id] === held.connection, ready: held.connection.state == .ready,
            paired: sessionPaired(id), encrypted: routes[id]?.encrypted == true && key != nil, revoked: revoked.contains(id),
            shuttingDown: shuttingDown, asleep: false,
            ownUnlockSameEpoch: fence.unlock == .own && fence.epoch == identity.fenceEpoch && held.holder.held,
            gateRelocked: ScreenSignInPolicy.Handoff.gateFails(unlockedSeen: held.gateUnlockedSeen,
                                                               unlockedNow: lockReading == .unlocked,
                                                               heldFor: now - held.lease.heldAt),
            otherOwnerShare: (scopedShare.map { $0.publication.recipient != id } ?? false) || manualGrantsInFlight > 0
                || (key.map { pickerBroker.reserved(against: $0) } ?? true),
            grantedShareEnded: held.shareSeen && !mine,
            pickerEnded: held.pickerSeen && !held.shareSeen && !picker && !mine,
            leaseExpired: held.lease.expired(now: now))
        guard !ScreenSignInPolicy.Handoff.holds(facts) else { return }
        let because: HeldEnd
        if !facts.connectionCurrent || !facts.ready || !facts.paired || !facts.encrypted || facts.revoked || facts.shuttingDown {
            because = .session
        } else if !held.holder.held { because = .appleEnded }
        else if !facts.ownUnlockSameEpoch || facts.gateRelocked { because = .lock }
        else if facts.leaseExpired { because = .lease }
        else if facts.otherOwnerShare || facts.grantedShareEnded { because = .share }
        else { because = .picker }
        screenSignInHeldEnd(token: identity.token, because: because)
    }

    /// Releases the held socket of `token` (if it is the one held); the device is told `close` unless it released it.
    private func screenSignInHeldEnd(token: String, because: HeldEnd) {
        guard let held = screenSignInHeld, held.holder.identity.token == token else { return }
        screenSignInHeld = nil
        screenSignInHeldTick?.cancel()
        screenSignInHeldTick = nil
        held.holder.release()
        if because != .released {
            server.sendScreenSignIn(.init(op: .close, token: token), to: held.connection, stamp: held.holder.identity.stamp)
        }
        print("Screen sign-in: the handoff ended (reason: \(because.rawValue)).")
    }

    /// A device's `release` or `renew` (ScreenSignInPolicy.Handoff.control): the exact holder's or the pending [2]
    /// attempt's token on this same connection, from a paired, encrypted, ready, unrevoked session; anything else is
    /// dropped. It only renews or ends; it never creates anything.
    private func screenSignInControl(_ frame: ScreenSignIn.Frame, from connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        let pendingRelay = screenSignInRelay.flatMap { $0.handoff && $0.connectionID == id && $0.token == frame.token ? $0 : nil }
        let facts = ScreenSignInPolicy.Handoff.ControlFacts(
            paired: sessionPaired(id), encrypted: routes[id]?.encrypted == true && routes[id]?.fingerprint != nil,
            ready: connection.state == .ready, revoked: revoked.contains(id), sameConnection: connections[id] === connection,
            holder: screenSignInHeld.flatMap { $0.connection === connection ? ($0.holder.identity.token, $0.holder.identity.connectionID) : nil },
            pending: pendingRelay.map { ($0.token, $0.connectionID) })
        switch ScreenSignInPolicy.Handoff.control(frame, from: id, facts) {
        case .renewHolder:
            guard screenSignInHeld?.lease.renew(now: Self.screenSignInClock()) == true else {
                screenSignInHeldEnd(token: frame.token, because: .lease)
                return
            }
            screenSignInHeldCheck()
        case .releaseHolder:
            screenSignInHeldEnd(token: frame.token, because: .released)
        case .releasePending:
            screenSignInReleasedToken = frame.token
            pendingRelay?.device(frame)
        case .drop:
            break
        }
    }

    /// Whether the share's recipient may drag Claude's divider: writing granted, its hello said `scopedDivider` 1, still
    /// the paired, unrevoked, ready connection, and the shared app still the exact running Claude.
    private func scopedDividerRecipient(_ share: ScopedWindowShare) -> Bool {
        let id = share.publication.recipient
        return share.publication.control && scopedDividerHellos[id] === share.connection && connections[id] === share.connection
            && share.connection.state == .ready && !revoked.contains(id) && sessionPaired(id)
            && share.process.bundleIdentifier == ScopedDividerDriver.claudeBundleID && !share.process.isTerminated
    }

    /// Inline Backspace (kind 203's `backspace`) for `id`: the share's own paired, current recipient, on the
    /// connection whose hello opted in, while the share may act. The grant advertises it and `receive` takes it
    /// on this same proof; the field itself (qualified, nonsecure, focused) is the editor's to prove.
    private func scopedInlineBackspace(_ share: ScopedWindowShare, for id: ObjectIdentifier) -> Bool {
        inlineBackspaceHellos[id] === share.connection && scopedInlineRecipient(share, for: id)
    }

    private func scopedInlineSubmit(_ share: ScopedWindowShare, for id: ObjectIdentifier) -> Bool {
        inlineSubmitHellos[id] === share.connection && scopedInlineRecipient(share, for: id)
    }

    private func scopedInlineRecipient(_ share: ScopedWindowShare, for id: ObjectIdentifier) -> Bool {
        ownsScopedControl(share, for: id) && allowsScopedAX(share)
    }

    private func scopedFocusRecipient(_ share: ScopedWindowShare, id: ObjectIdentifier) -> Bool {
        !synthetic && !share.terminalRequested && share.terminal == nil
            && share.process.bundleIdentifier != ITermAutomation.bundleIdentifier && scopedFieldFocusHellos.contains(id)
            && scopedWindowSwitchHellos[id] === share.connection && ownsScopedControl(share, for: id)
    }

    private func ownsScopedControl(_ share: ScopedWindowShare, for id: ObjectIdentifier) -> Bool {
        share.publication.recipient == id && share.publication.control
            && connections[id] === share.connection && share.connection.state == .ready && !revoked.contains(id)
            && sessionPaired(id) && !shuttingDown && lockReading == .unlocked
            && scopedShare === share && publication.grant == share.publication && active == share.source
    }

    /// Kind 219 for `id`: the share's controlling recipient, on the connection whose hello said `scopedSlider` 1 and
    /// `scopedFieldTap` 1, with the exact-window adapter (not the panel pointer) and its slider session.
    private func scopedSliderRecipient(_ share: ScopedWindowShare, id: ObjectIdentifier) -> Bool {
        scopedSliderHellos[id] === share.connection && scopedFieldTapHellos[id] === share.connection
            && ownsScopedControl(share, for: id) && share.actions != nil && share.slider != nil && !share.usesPanelPointer
    }

    private func sendScopedSlider(_ message: ScopedSlider, share: ScopedWindowShare) {
        server.sendScoped(StreamMessage(kind: .scopedSlider, timestamp: Date().timeIntervalSince1970, isKeyframe: false,
                                        payload: message.encoded), to: share.connection,
                          generation: share.publication.generation)
    }

    /// Kind 219 `set` from the share's recipient: one write to the slider its open named, answered with `result`.
    fileprivate func handleScopedSlider(_ message: StreamMessage, share: ScopedWindowShare) {
        let id = share.publication.recipient
        guard let request = ScopedSlider.decode(message.payload), request.op == .set, let slider = share.slider else { return }
        // Control, the connection's capabilities or the lock changed: the target is stale.
        guard scopedSliderRecipient(share, id: id) else { slider.forget(); return }
        guard let reply = slider.set(request, scope: share.publication.generation.uuidString.lowercased(),
                                     allowsAction: scopedActionAllowed(share)) else { return }
        if reply.status == .set { capture.boostAdaptive(scope: share.publication.generation) }
        sendScopedSlider(reply, share: share)
    }

    private func allowsScopedAX(_ share: ScopedWindowShare) -> Bool {
        lockReading == .unlocked && scopedShare === share && publication.grant == share.publication
            && share.connection.state == .ready && !share.refitting && share.liveBounds() == share.frame
    }

    private func scopedQuitTarget(_ share: ScopedWindowShare, from id: ObjectIdentifier, pid: pid_t) -> NSRunningApplication? {
        guard !synthetic, !switching, !share.backgroundPaused, !share.switchingSibling, !share.refitting,
              !explicitDisconnects.contains(id), AXIsProcessTrusted(),
              pid != WindowCatalog.ownPID, pid == share.process.processIdentifier, share.liveBounds() == share.frame,
              let app = NSRunningApplication(processIdentifier: pid), share.launched.matches(app),
              ownsScopedControl(share, for: id) else { return nil }
        return app
    }

    /// The gate a wheel post and its later restore read. The share is captured weakly: a watchdog may run after it
    /// has gone.
    private func scopedActionAllowed(_ share: ScopedWindowShare) -> () -> Bool {
        { [weak self, weak share] in
            guard let self, let share else { return false }
            return self.allowsScopedAX(share)
        }
    }

    // MARK: AppShare: the shared window fitted to its recipient (`Viewport.fitSharedWindow`)

    /// A paired session's kind 9, waiting or active. Refused whole as anywhere (ViewportBounds). One that asks for
    /// the fit is kept for this connection, one that does not drops it; a share starting later applies the kept one
    /// (`performScopedGrant`). Only the live share's own recipient refits its window (or puts it back): another
    /// peer's geometry never touches it.
    private func scopedViewportArrived(_ message: StreamMessage, from connection: NWConnection) {
        guard let v = Wire.decode(Viewport.self, from: message.payload) else {
            refuseViewport("it does not decode as a viewport", from: connection)
            return
        }
        let idForViewport = ObjectIdentifier(connection)
        if virtualDesktopHellos[idForViewport] === connection {
            virtualDesktopViewports[idForViewport] = (connection, v)
        }
        if virtualDesktopGrant != nil || virtualDesktopAttempt != nil {
            if let why = ViewportBounds.refusal(v) { refuseViewport(why, from: connection); return }
            noteVirtualDesktopViewport(v, from: connection)
            return
        }
        if let why = ViewportBounds.refusal(v) {
            refuseViewport(why, from: connection)
            return
        }
        let id = ObjectIdentifier(connection)
        if let request = v.scopedFrameRate {
            guard let share = publishedScopedShare, share.connection === connection,
                  let current = scopedFrameRate(for: share, to: id),
                  request.scope == current.scope, request.full != current.full else { return }
            share.fullFrameRate = request.full
            updateAdaptiveFrames(for: share)
            sendScopedCatalog()
            return
        }
        let viewerRate = min(120, max(24, v.fps ?? 60))
        if scopedFrameRates[id] != viewerRate {
            scopedFrameRates[id] = viewerRate
            if let share = scopedShare, share.connection === connection { updateAdaptiveFrames(for: share) }
        }
        let previous = scopedViewports[id].flatMap { $0.connection === connection ? $0.viewport : nil }
        if v.fitSharedWindow == true {
            guard previous?.width != v.width || previous?.height != v.height else { return }
            scopedViewports[id] = (connection, v)
        } else {
            guard previous != nil else { return }
            scopedViewports[id] = nil
        }
        guard let share = scopedShare, share.connection === connection, share.publication.recipient == id else { return }
        refitScopedShare(share)
    }

    private func scopedFrameRate(for share: ScopedWindowShare, to id: ObjectIdentifier) -> ScopedFrameRate? {
        guard adaptiveAppFrames, !synthetic, !shuttingDown, lockReading == .unlocked,
              publishedScopedShare === share, share.publication.recipient == id,
              !share.backgroundPaused, !share.switchingSibling,
              routes[id]?.encrypted == true, !revoked.contains(id), sessionPaired(id),
              connections[id] === share.connection else { return nil }
        return ScopedFrameRate(scope: share.publication.generation.uuidString.lowercased(), full: share.fullFrameRate)
    }

    private func adaptiveCeiling(for share: ScopedWindowShare) -> Int? {
        let viewer = scopedFrameRates[share.publication.recipient]
        let away = share.awayVideoTarget?.fps
        return [viewer, away].compactMap { $0 }.min()
    }

    private func updateAdaptiveFrames(for share: ScopedWindowShare) {
        capture.configureAdaptive(scope: share.publication.generation, enabled: adaptiveAppFrames,
                                  viewerFPS: adaptiveCeiling(for: share),
                                  fullCadence: share.awayVideoProbing || share.fullFrameRate)
    }

    /// Sizes the share's window through `element` (its exact Accessibility match) to the one size
    /// `ScopedWindowFit` asks for that recipient's viewport: a tablet-class area, with the Mac's
    /// desktop-layout switch on and no resolved terminal session, widened to the layout floor, then
    /// shrunk whole to the visible part of its display. The live bounds are compared to that same
    /// size with `WindowRestore.same`, two points on either axis. A window already 1022 or 1023
    /// wide when the target is 1024 stays as it is. The log's "asked" is that size, and the restore
    /// record's `asked` is that size. The desktop-layout switch is the running config at this
    /// moment. With no viewport asking for the fit, puts back a fit AppShare made. Then the bounds
    /// the window server reads back once they hold still: an app may clamp to its minimum, snap to
    /// a grid, refuse or not answer, and the share binds to what it got. Nil when the window is
    /// gone, hidden or off screen.
    private func fitScopedWindow(_ share: ScopedWindowShare, element: AXUIElement, allowed: () -> Bool) async -> CGRect? {
        let windowID = share.window.windowID
        let pid = share.process.processIdentifier
        let wanted = scopedViewports[share.publication.recipient].flatMap {
            $0.connection === share.connection ? $0.viewport : nil
        }
        var reportedFit: (before: CGRect, target: CGSize, viewport: CGSize, desktopLayout: Bool)?
        var fittedTarget: (after: CGRect, target: CGSize)?
        guard let current = share.liveBounds(), current == share.frame, allowed() else { return nil }
        // Read once: the iTerm style wait below suspends, and the log must name the switch this size used.
        let desktopLayout = config.desktopLayout
        if let v = wanted, let area = WindowSizer.visibleArea(around: current),
           let target = ScopedWindowFit.size(for: v, within: area.size, terminalSession: share.terminalSession,
                                              desktopLayout: desktopLayout),
           !WindowRestore.same(current.size, target) {
            var borrowedNow = false
            if share.process.bundleIdentifier == ITermAutomation.bundleIdentifier, share.iTermFitFrame == nil,
               ITermScopedWindowStyle.marked(.maximized, of: element, pid: pid, id: windowID) {
                share.iTermFitFrame = current
                guard ITermScopedWindowStyle.select(.normal, of: element, pid: pid, id: windowID, allowed: {
                    allowed() && share.liveBounds() == current
                }) else {
                    share.iTermFitFrame = nil
                    return allowed() && share.liveBounds() == current ? current : nil
                }
                _ = fits.take(windowID)
                borrowedNow = true
                guard await waitForITermStyle(.normal, in: share, element: element, at: current,
                                              allowed: allowed) != nil else {
                    return await restoreITermStyleDuringFit(share, element: element, allowed: allowed)
                }
            }
            guard allowed(), share.liveBounds() == current else { return nil }
            guard scopedViewports[share.publication.recipient]?.connection === share.connection else {
                if share.iTermFitFrame != nil {
                    return await restoreITermStyleDuringFit(share, element: element, allowed: allowed)
                }
                return current
            }
            if let owned = share.iTermFitFrame {
                guard owned == current, ITermScopedWindowStyle.marked(.normal, of: element, pid: pid, id: windowID),
                      allowed(), share.liveBounds() == current else {
                    return allowed() && share.liveBounds() == current ? current : nil
                }
            }
            let fit = sizer.fit(element, of: share.window, to: target, exactIdentity: true)
            if let fit {
                reportedFit = (current, target, CGSize(width: v.width, height: v.height), desktopLayout)
                fittedTarget = (fit.after, target)
                if share.iTermFitFrame != nil {
                    share.iTermFitFrame = fit.after
                } else {
                    fits.fitted(windowID, handle: fit.placement, before: fit.before, after: fit.after, asked: target)
                    share.pendingFitUntil = ContinuousClock.now
                        + .milliseconds(WindowRestore.settlePollMs * WindowRestore.settleMaxPolls)
                }
            }
            if share.iTermFitFrame != nil {
                if fit != nil, let bounds = await settledITermFit(share, element: element, before: current,
                                                                  target: target, allowed: allowed), allowed() {
                    share.iTermFitFrame = bounds
                    logScopedFit(bounds, reported: reportedFit)
                    return bounds
                }
                guard allowed() else { return nil }
                if borrowedNow, share.liveBounds() == share.iTermFitFrame {
                    return await restoreITermStyleDuringFit(share, element: element, allowed: allowed)
                }
                // Neither an unexplained frame nor a speculative AX read may become the share's next frame.
                share.iTermFitFrame = current
                return share.liveBounds() == current ? current : nil
            }
        } else if wanted == nil {
            if share.iTermFitFrame != nil {
                return await restoreITermStyleDuringFit(share, element: element, allowed: allowed)
            }
            if fits.entries[windowID] != nil { restoreFits(keeping: nil) }
        } else {
            // No geometry write: the exact bounds are already known and there is nothing to settle.
            guard allowed(), share.liveBounds() == current else { return nil }
            if share.iTermFitFrame == nil { updateScopedFit(share, to: current) }
            return current
        }
        var settle = WindowRestore.SettleStepper(initial: share.liveBounds(), before: current,
                                                 fitAfter: fittedTarget?.after, target: fittedTarget?.target)
        if !settle.settledImmediately {
            for _ in 0..<WindowRestore.settleMaxPolls {
                try? await Task.sleep(for: .milliseconds(WindowRestore.settlePollMs))
                guard allowed() else { return nil }
                if settle.step(share.liveBounds()) { break }
            }
        }
        guard let last = settle.settledBounds else { return nil }
        updateScopedFit(share, to: last)
        logScopedFit(last, reported: reportedFit)
        return last
    }

    private func updateScopedFit(_ share: ScopedWindowShare, to frame: CGRect) {
        let id = share.window.windowID
        if let pendingUntil = share.pendingFitUntil, ContinuousClock.now < pendingUntil,
           let asked = fits.record(id)?.asked, !WindowRestore.same(frame.size, asked) { return }
        share.pendingFitUntil = nil
        fits.updateSettled(id, to: frame)
    }

    private func logScopedFit(_ bounds: CGRect, reported: (before: CGRect, target: CGSize, viewport: CGSize, desktopLayout: Bool)?) {
        guard let reported, !WindowRestore.same(bounds.size, reported.before.size) else { return }
        Stats.shared.bump("win.scopedFit")
        print(ScopedWindowFit.note(fitted: bounds.size, asked: reported.target, viewport: reported.viewport,
                                   desktopLayout: reported.desktopLayout))
    }

    private func settledITermFit(_ share: ScopedWindowShare, element: AXUIElement, before: CGRect,
                                 target: CGSize, allowed: () -> Bool) async -> CGRect? {
        var last: CGRect?
        for _ in 0..<WindowRestore.iTermSettleMaxPolls {
            guard allowed() else { return nil }
            if let bounds = share.liveBounds(), WindowSizer.frame(of: element) == bounds,
               bounds == share.iTermFitFrame || (bounds.origin == before.origin && WindowRestore.same(bounds.size, target)),
               !WindowRestore.same(bounds.size, before.size) {
                if last == bounds { return bounds }
                last = bounds
            } else {
                last = nil
            }
            try? await Task.sleep(for: .milliseconds(WindowRestore.settlePollMs))
        }
        return nil
    }

    private func waitForITermStyle(_ style: ITermScopedWindowStyle.Choice, in share: ScopedWindowShare,
                                   element: AXUIElement, at frame: CGRect? = nil, allowed: () -> Bool) async -> CGRect? {
        let deadline = ContinuousClock.now + .milliseconds(1350)
        repeat {
            guard allowed() else { return nil }
            if let bounds = share.liveBounds(), frame == nil || frame == bounds,
               ITermScopedWindowStyle.marked(style, of: element, pid: share.process.processIdentifier, id: share.window.windowID),
               allowed(), share.liveBounds() == bounds, WindowSizer.frame(of: element) == bounds { return bounds }
            try? await Task.sleep(for: .milliseconds(55))
        } while ContinuousClock.now < deadline
        return nil
    }

    /// Press before any geometry restore. Maximized restores iTerm's own frame and avoids a second write to it.
    private func requestITermRestore(_ share: ScopedWindowShare, element: AXUIElement,
                                     retry: Bool = false, allowed: () -> Bool) -> Bool {
        guard allowed(), let owned = share.iTermFitFrame else { return false }
        if retry {
            guard share.iTermRestorePress == .timedOut else { return false }
            // This is the one retry; keep waiting for a mark even when its reply is uncertain.
            share.iTermRestorePress = .awaitingMark
        } else if share.iTermRestorePress != nil {
            return true
        }
        let result = ITermScopedWindowStyle.press(.maximized, of: element, pid: share.process.processIdentifier,
                                                 id: share.window.windowID, allowed: {
            allowed() && share.liveBounds() == owned && WindowSizer.frame(of: element) == owned
        })
        guard result != .rejected else { return false }
        share.iTermRestorePress = result == .timedOut && !retry ? .timedOut : .awaitingMark
        return true
    }

    private func confirmITermRestore(_ share: ScopedWindowShare, element: AXUIElement,
                                     allowed: () -> Bool) async -> CGRect? {
        let owned = share.iTermFitFrame
        var stayedOwned = owned != nil
        var restored = await waitForITermStyle(.maximized, in: share, element: element, allowed: {
            let current = allowed()
            stayedOwned = stayedOwned && current && share.liveBounds() == owned
            if !stayedOwned, share.iTermRestorePress == .timedOut { share.iTermRestorePress = .awaitingMark }
            return current
        })
        if restored == nil, stayedOwned, share.iTermRestorePress == .timedOut, allowed(), share.liveBounds() == owned,
           ITermScopedWindowStyle.marked(.normal, of: element, pid: share.process.processIdentifier, id: share.window.windowID),
           requestITermRestore(share, element: element, retry: true, allowed: allowed) {
            restored = await waitForITermStyle(.maximized, in: share, element: element, allowed: allowed)
        }
        guard let bounds = restored else { return nil }
        share.iTermFitFrame = nil
        share.iTermRestorePress = nil
        print("Restored the shared iTerm2 window’s Maximized style.")
        return bounds
    }

    private func restoreITermStyleDuringFit(_ share: ScopedWindowShare, element: AXUIElement,
                                           allowed: () -> Bool) async -> CGRect? {
        guard let owned = share.iTermFitFrame, allowed() else { return nil }
        if !requestITermRestore(share, element: element, allowed: allowed) {
            guard share.liveBounds() == owned,
                  await waitForITermStyle(.normal, in: share, element: element, at: owned, allowed: allowed) != nil,
                  requestITermRestore(share, element: element, allowed: allowed) else {
                return allowed() && share.liveBounds() == owned ? owned : nil
            }
        }
        return await confirmITermRestore(share, element: element, allowed: allowed)
    }

    private func restoreStoppedITermStyle(_ share: ScopedWindowShare, replacingWith sibling: UInt32?) {
        let restoreLock = lockGate.snapshot
        guard lockGate.established, restoreLock.reading == .unlocked, !virtualDesktopActive,
              let owned = share.iTermFitFrame, let element = share.fitElement,
              share.iTermRestorePress != nil || share.refitting || share.liveBounds() == owned else { return }
        let generation = share.publication.generation
        let sent = requestITermRestore(share, element: element, allowed: {
            lockGate.established && lockGate.snapshot == restoreLock && !virtualDesktopActive
        })
        stoppedITermRestore?.task.cancel()
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            @MainActor func current() -> Bool {
                let replacement = self.scopedShare
                let sameSwitch = sibling != nil && replacement?.window.windowID == sibling
                    && replacement?.connection === share.connection && replacement?.launched == share.launched
                    && replacement?.backgroundPaused == false
                let stillDeparted = replacement == nil && self.lastScopedGeneration == generation
                return !Task.isCancelled && (stillDeparted || sameSwitch) && self.lockGate.established
                    && self.lockGate.snapshot == restoreLock && !self.shuttingDown && !self.virtualDesktopActive
            }
            if !sent {
                guard await self.waitForITermStyle(.normal, in: share, element: element, at: owned, allowed: current) != nil,
                      self.requestITermRestore(share, element: element, allowed: current) else { return }
            }
            _ = await self.confirmITermRestore(share, element: element, allowed: current)
        }
        stoppedITermRestore = (generation, task)
    }

    /// A new viewport from the live share's recipient (a rotation, a fold, a split, the fit turned off): one refit at
    /// a time, then one more to the newest if others came meanwhile. Picture-based input waits and the liveness
    /// watch holds its judgement while the bounds move; the picture and its input use the size read back.
    private func refitScopedShare(_ share: ScopedWindowShare) {
        guard let element = share.fitElement else { return }   // no exact match: the window stays as it is
        share.actions?.releaseWheel(why: "refit")
        if share.refitting || share.switchingSibling { share.refitAgain = true; return }
        share.refitting = true
        share.divider?.abortStroke()
        Task { @MainActor [weak self] in
            repeat {
                share.refitAgain = false
                guard let self, await self.refitOnce(share, element: element) else { break }
            } while share.refitAgain
            share.refitting = false
        }
    }

    /// One refit; false once the share ended or the refit stopped it.
    private func refitOnce(_ share: ScopedWindowShare, element: AXUIElement, restoreForReveal: Bool = false) async -> Bool {
        func current() -> Bool {
            scopedShare === share && publication.grant == share.publication && lockReading == .unlocked && !shuttingDown
                && !Task.isCancelled && !switching && share.connection.state == .ready && captureAllowed()
        }
        // Only from the bounds the share is bound to: a window moved or resized at the Mac is the watch's to judge.
        guard current() else { return false }
        guard let live = share.liveBounds() else {
            await scopedWindowDisappeared(share)
            return false
        }
        guard live == share.frame else { return false }
        let before = share.frame
        let fitted = restoreForReveal
            ? await restoreITermStyleDuringFit(share, element: element, allowed: current)
            : await fitScopedWindow(share, element: element, allowed: current)
        guard let bounds = fitted else {
            if current() {
                if share.liveBounds() == nil { await scopedWindowDisappeared(share) }
                else { stopScopedShare(reason: "refit.failed", windowSwitch: false) }
            }
            return false
        }
        guard current() else { return false }
        share.frame = bounds
        share.actions?.frame = bounds
        share.divider?.rebind(frame: bounds)
        guard bounds.size != before.size else { return true }   // the same size (refused, or only nudged on screen)
        return await restartScopedCapture(for: share, bounds: bounds, current: current)
    }

    /// The non-panel adapter for the exact Accessibility window of a controlled share (taps, field and inline editing,
    /// the task UI, and Claude's divider), with the callbacks that publish its changes. Installed when the share starts
    /// with a match, or later by `recoverScopedAdapter` once the same window is proved again.
    private func installScopedAdapter(_ share: ScopedWindowShare, match: AXUIElement) {
        let pid = share.process.processIdentifier
        let actions = ScopedAXActions(window: match, pid: pid, windowID: share.window.windowID,
                                      launched: share.launched, frame: share.frame)
        actions.postPointerEvents = !synthetic
        actions.cellPressIsBody = ScopedPopupClick.cellPressIsBody(bundleID: share.process.bundleIdentifier)
        actions.pointerWatch = self.pointer
        share.actions?.releaseWheel(why: "replaced")
        share.actions = actions
        share.slider = ScopedSliderAccessibility.session(window: match, pid: pid)
        actions.fieldEditor?.onSelectionChange = { [weak self, weak share] in
            guard let self, let share, self.scopedShare === share,
                  share.terminal?.setFieldInputActive(share.routesInputToField) == true else { return }
            self.sendScopedCatalog()
        }
        actions.fieldEditor?.onChange = { [weak self, weak share] in
            guard let self, let share, self.scopedShare === share else { return }
            self.sendScopedCatalog()
        }
        actions.inlineEditor?.onChange = { [weak self, weak share] in
            guard let self, let share, self.scopedShare === share else { return }
            share.terminal?.setFieldInputActive(share.routesInputToField)
            if share.actions?.inlineEditor?.awaitingReply == true { share.actions?.inlineEditor?.publishDeferred = true }
            self.sendScopedCatalog()
        }
        share.taskUI = ScopedTaskUI(window: match, process: share.process)
        // Claude's sidebar divider, dragged live (kind 205): offered for the exact Claude app only.
        if share.process.bundleIdentifier == ScopedDividerDriver.claudeBundleID {
            share.divider = ScopedDividerDriver(window: match, pid: pid, windowID: share.window.windowID,
                                                frame: share.frame, beforePointer: { [weak share] in
                share?.actions?.dropWheel(why: "divider")
            }, onPointerWarp: { [weak self] in
                // Next turn, after this step's mouse post. The post and the wheel drop stay in this turn.
                Task { @MainActor in self?.darken.warped() }
            })
        }
    }

    /// A controlled ordinary share that started before its window could be identified exactly has no adapter, and
    /// every tap refused until the window was picked again. A refused tap (itself discarded) starts one bounded retry
    /// of the start's own proof: the exact window, owner process and launch at the bounds the share is bound to, two
    /// equal samples apart, each taken while the same grant, recipient control and live frame hold. Only then is the
    /// adapter installed; a later tap uses it. A window that now needs panel routing is left as it is.
    private func recoverScopedAdapter(_ share: ScopedWindowShare, for id: ObjectIdentifier) {
        guard share.pointerRequested, !synthetic, share.actions == nil, !share.usesPanelPointer,
              !share.recoveringAdapter, !share.backgroundPaused, !share.switchingSibling,
              ownsScopedControl(share, for: id), allowsScopedAX(share) else { return }
        share.recoveringAdapter = true
        let pid = share.process.processIdentifier
        let windowID = share.window.windowID
        let bounds = share.frame
        Task { @MainActor [weak self, weak share] in
            guard let self, let share else { return }
            defer { share.recoveringAdapter = false }
            @MainActor func current() -> Bool {
                !Task.isCancelled && share.actions == nil && !share.usesPanelPointer && !share.backgroundPaused
                    && !share.switchingSibling && share.frame == bounds && self.captureAllowed()
                    && self.ownsScopedControl(share, for: id) && self.allowsScopedAX(share)
                    && share.launched.matches(share.process)
            }
            guard let match = await ScopedPopupClick.stableMatch(sample: {
                WindowSizer.scopedElement(windowID: windowID, pid: pid, title: nil, bounds: bounds)
            }, same: { CFEqual($0, $1) }, current: current, pause: {
                try? await Task.sleep(for: .milliseconds(80))
            }), !ScopedAXActions.usesPanelPointer(process: share.process, window: match, noAXWindows: false),
                current() else { return }
            share.fitElement = match   // as at the start: refits and the field keyboard need the exact window
            self.installScopedAdapter(share, match: match)
            if self.scopedWindowNote == Self.unidentifiedScopedWindowNote { self.scopedWindowNote = nil }
            self.sessionLog.notice("tap.adapter recovered")
            self.sendScopedCatalog()
        }
    }

    /// The exact approved window moved or resized itself (for example, expanding a sidebar widened
    /// the window past its fitted width). Settle its new bounds, rebind input coordinates and
    /// restart capture when the size changed, without dropping the share.
    private func rebindScopedBounds(_ share: ScopedWindowShare) {
        share.actions?.releaseWheel(why: "refit")
        if share.refitting { return }
        share.refitting = true
        share.divider?.abortStroke()
        share.actions?.endStroke()
        share.actions?.fieldEditor?.clear()
        share.actions?.inlineEditor?.revoke()
        share.slider?.forget()
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.rebindBoundsOnce(share)
            share.refitting = false
            if ok, share.refitAgain, self.scopedShare === share {
                self.refitScopedShare(share)
            }
        }
    }

    private func rebindBoundsOnce(_ share: ScopedWindowShare) async -> Bool {
        func current() -> Bool {
            scopedShare === share && publication.grant == share.publication && lockReading == .unlocked && !shuttingDown
                && !Task.isCancelled && !switching && share.connection.state == .ready && captureAllowed()
        }
        var last = share.liveBounds()
        var settled: CGRect?
        for _ in 0..<8 {
            try? await Task.sleep(for: .milliseconds(60))
            guard current() else { return false }
            guard let now = share.liveBounds(), now.width >= 1, now.height >= 1 else {
                await scopedWindowDisappeared(share)
                return false
            }
            if now == last,
               share.fitElement.map({ WindowSizer.frame(of: $0) == now }) ?? true {
                settled = now
                break
            }
            last = now
        }
        guard current() else { return false }
        guard let bounds = settled ?? share.liveBounds(), bounds.width >= 1, bounds.height >= 1 else {
            await scopedWindowDisappeared(share)
            return false
        }
        if let element = share.fitElement {
            var owner: pid_t = 0
            guard AXUIElementGetPid(element, &owner) == .success, owner == share.process.processIdentifier else {
                if scopedShare === share { stopScopedShare(reason: "refit.windowOwnerChanged", windowSwitch: false) }
                return false
            }
        }
        let before = share.frame
        share.frame = bounds
        updateScopedFit(share, to: bounds)
        share.actions?.frame = bounds
        share.divider?.rebind(frame: bounds)
        guard bounds.size != before.size else {
            sendScopedCatalog()
            return true
        }
        return await restartScopedCapture(for: share, bounds: bounds, current: current)
    }

    private func startScopedHardwareReturn(_ share: ScopedWindowShare, resumedFromBackground: Bool = false) {
        let attempt = UUID()
        if let task = restartInterruptedScopedCapture(share, hardwareReturn: attempt,
                                                      resumedFromBackground: resumedFromBackground) {
            scopedHardwareReturn = (share.publication.generation, attempt, task)
        }
    }

    /// A scoped restart try wakes the display first when `ScopedCaptureRecovery.wakesFirst` says so
    /// (Sill #453 `081aebd1`). The window's own display, else the main one. None on wakes the main
    /// display. A locked or off-console Mac does not (`wakeOnActivity`). A test host only counts.
    private func wakeScopedCaptureDisplay(_ share: ScopedWindowShare) {
        let allowed = LockPolicy.allowed(lockReading, offConsoleView: lockGate.offConsoleView)
        let asleep: Bool
        let noDisplay: Bool
        let display: CGDirectDisplayID?
        if synthetic {
            asleep = testDisplayAsleepFile.map { FileManager.default.fileExists(atPath: $0) } ?? false
            noDisplay = false
            display = nil
        } else {
            var count: UInt32 = 0
            guard CGGetActiveDisplayList(0, nil, &count) == .success else { return }
            if count == 0 {
                asleep = false
                noDisplay = true
                display = nil
            } else {
                noDisplay = false
                var found = CGDirectDisplayID(0)
                var foundCount: UInt32 = 0
                let point = CGPoint(x: share.frame.midX, y: share.frame.midY)
                let shown = CGGetDisplaysWithPoint(point, 1, &found, &foundCount) == .success && foundCount == 1
                    ? found : CGMainDisplayID()
                display = shown
                asleep = CGDisplayIsAsleep(shown) != 0
            }
        }
        guard ScopedCaptureRecovery.wakesFirst(displayAsleep: asleep, noDisplay: noDisplay,
                                                wakeAllowed: allowed.wakeOnActivity) else { return }
        if synthetic {
            Stats.shared.bump(DisplayWake.dryKey)
            return
        }
        displayActivity.declare(for: deviceName(share.connection), .captureRestart, display: noDisplay ? nil : display)
    }

    /// Keep the approved window reserved and input fenced until a fresh first frame is ready.
    @discardableResult
    private func restartInterruptedScopedCapture(
        _ share: ScopedWindowShare, hardwareReturn: UUID? = nil, resumedFromBackground: Bool = false
    ) -> Task<Void, Never>? {
        let note = hardwareReturn == nil ? "The Mac’s screen capture stopped. Reconnecting the shared window…"
            : "The Mac’s hardware encoder is back. Reconnecting the shared window…"
        let lock = lockGate.snapshot
        let epoch = grantEpoch
        let id = share.publication.recipient
        guard let fingerprint = routes[id]?.fingerprint else {
            stopScopedShare(reason: "capture.restartRecipient", windowSwitch: false)
            return nil
        }
        let recipient = ScopedRecipientChoice(connection: share.connection, fingerprint: fingerprint,
                                              label: deviceName(share.connection))
        scopedCaptureRecovery = share.publication.generation
        share.refitting = true
        share.divider?.abortStroke()
        share.actions?.releaseWheel(why: "capture")
        share.actions?.endStroke()
        share.terminal?.invalidateInput()
        share.actions?.fieldEditor?.clear()
        share.actions?.inlineEditor?.revoke()
        share.slider?.forget()
        microphone?.fence()
        audioFollow()
        return Task { @MainActor [weak self, weak share] in
            guard let self, let share else { return }
            defer {
                if self.scopedCaptureRecovery == share.publication.generation { self.scopedCaptureRecovery = nil }
                if let hardwareReturn, self.scopedHardwareReturn?.attempt == hardwareReturn, !Task.isCancelled {
                    self.scopedHardwareReturn = nil
                }
            }
            guard self.scopedShare === share,
                  self.scopedCaptureRecovery == share.publication.generation else { return }
            let current = {
                !Task.isCancelled && self.scopedShare === share && self.grantEpoch == epoch
                    && self.virtualDesktopGrant == nil && self.virtualDesktopAttempt == nil
                    && self.scopedCaptureRecovery == share.publication.generation
                    && self.publication.contains(share.publication.generation)
                    && self.lockGate.snapshot == lock && lock.reading == .unlocked && !self.shuttingDown
                    && !self.switching && !share.backgroundPaused && !share.switchingSibling
                    && self.scopedRecipientIsCurrent(recipient) && self.captureAllowed()
            }
            // A voluntary return canceled by backgrounding does not spend the loss-recovery budget.
            var retries = hardwareReturn == nil
                ? self.scopedCaptureRetryPolicy[share.publication.generation] ?? ScopedCaptureRecovery()
                : ScopedCaptureRecovery()
            guard self.virtualDesktopGrant == nil, self.virtualDesktopAttempt == nil else { return }
            let retiring = self.capture.currentStream
            var recoveryEpoch = self.streamCallbackEpoch
            var recoveryStream = retiring
            await self.capture.stop(owned: retiring)
            while let delay = retries.nextDelay(current: current()) {
                if hardwareReturn == nil { self.scopedCaptureRetryPolicy[share.publication.generation] = retries }
                try? await Task.sleep(for: .seconds(delay))
                guard current() else { break }
                self.wakeScopedCaptureDisplay(share)
                guard await self.awaitHeadlessWithdrawal(generation: share.publication.generation, current: current) else { break }
                // During a capture loss the watch is paused. The current bounds are a candidate for
                // the exact-window lookup below. A voluntary encoder return keeps its bound frame.
                let requiredFrame = hardwareReturn == nil ? nil : share.frame
                guard let bounds = HeadlessWindowPolicy.resumeBounds(live: share.liveBounds(), matching: requiredFrame) else { break }
                // No wait since the withdrawal wait above: a withdrawal taken from here on crossed the
                // lookup that proves the window, whether or not it moved it.
                var provedAt = self.headlessWithdrawalClaims
                let (content, _) = await self.lookupPickerContent(timeout: CaptureAccessGate.probeTimeout, wanted: current)
                guard current(), let window = content?.windows.first(where: {
                    $0.windowID == share.window.windowID && $0.owningApplication?.processID == share.process.processIdentifier
                        && $0.isOnScreen && $0.frame == bounds
                }) else { continue }
                // Drain the stopped capture before preparing the same authorization again. No
                // callback from that stream can withdraw the replacement's publication.
                await self.capture.stop(owned: retiring)
                guard await self.awaitHeadlessWithdrawal(generation: share.publication.generation, current: current) else { break }
                guard current() else { break }
                guard let live = HeadlessWindowPolicy.resumeBounds(live: share.liveBounds()) else { break }
                var restartBounds = bounds
                var restartWindow = window
                if HeadlessWindowPolicy.sampleCrossedWithdrawal(sampled: bounds, live: live) {
                    if live != share.frame {
                        // Independent movement invalidates this lookup. Spend the next loss retry
                        // on a fresh exact lookup, with delivery still suspended.
                        if hardwareReturn == nil, self.headlessWithdrawalClaims == provedAt { continue }
                        break
                    }
                    provedAt = self.headlessWithdrawalClaims
                    let (again, _) = await self.lookupPickerContent(timeout: CaptureAccessGate.probeTimeout, wanted: current)
                    guard current(), let fresh = again?.windows.first(where: {
                        $0.windowID == share.window.windowID && $0.owningApplication?.processID == share.process.processIdentifier
                            && $0.isOnScreen && $0.frame == live
                    }) else { continue }
                    restartBounds = live
                    restartWindow = fresh
                }
                guard current(), let beforeRestart = HeadlessWindowPolicy.resumeBounds(live: share.liveBounds()) else { break }
                if beforeRestart != restartBounds {
                    if hardwareReturn == nil, self.headlessWithdrawalClaims == provedAt { continue }
                    break
                }
                self.scopedStarting = share.publication.generation
                self.scopedWindowNote = note
                self.sessionLog.notice("capture.retry win=\(share.window.windowID, privacy: .public)")
                var installed: UUID?
                let restarted = await self.restartScopedCapture(for: share, bounds: restartBounds, recovering: true,
                                                                captureWindow: restartWindow, provedAt: provedAt,
                                                                current: current, epochInstalled: {
                    installed = $0
                    if self.scopedStarting == share.publication.generation { self.scopedStartingEpoch = $0 }
                })
                if let installed, self.streamCallbackEpoch == installed {
                    recoveryEpoch = installed
                    recoveryStream = self.capture.currentStream
                }
                if HeadlessWindowPolicy.retiresOwnedReservation(
                    held: self.scopedStarting == share.publication.generation,
                    installed: installed, liveReservation: self.scopedStartingEpoch, currentEpoch: share.captureEpoch) {
                    self.scopedStarting = nil
                    if self.scopedStartingEpoch == installed { self.scopedStartingEpoch = nil }
                }
                guard current() else { break }
                let boundsMatch = share.liveBounds() == share.frame
                if let installed, HeadlessWindowPolicy.mayActivateInstalled(
                    restarted: restarted, epochMatches: share.captureEpoch == installed,
                    consent: current(), frameReady: self.capture.hasCompleteFrame, boundsMatch: boundsMatch),
                   self.publication.activateCapture(installed, generation: share.publication.generation) {
                    retries.recovered(now: ProcessInfo.processInfo.systemUptime)
                    if hardwareReturn == nil { self.scopedCaptureRetryPolicy[share.publication.generation] = retries }
                    let restoreForegroundInput = resumedFromBackground || self.headlessForegroundOwed == share.publication.generation
                    let live = HeadlessWindowPolicy.scopedGenerationLive(
                        activated: true, boundsMatch: boundsMatch, mirror: false, catalog: true)
                    for step in live {
                        switch step {
                        case .settle:
                            self.headlessResumeSettled(share, microphone: false)   // the microphone starts below
                            share.refitting = false
                            if self.scopedWindowNote == note {
                                self.scopedWindowNote = nil
                            }
                            if hardwareReturn != nil { self.clipboard.setEnabled(share.publication.clipboard) }
                        case .publishCatalog:
                            self.sendScopedCatalog()
                        }
                    }
                    if restoreForegroundInput {
                        self.resumeScopedMicrophone(share)
                    } else {
                        self.startScopedMicrophone(share, defaultInput: self.microphoneRoute?.isRouted == true,
                                                   pickedOnDevice: self.microphoneRouteFromPicker)
                    }
                    self.audioFollow()
                    if let encoder = self.encoder { self.capture.recoverKeyframe(using: encoder) }
                    self.sessionLog.notice("capture.recovered win=\(share.window.windowID, privacy: .public)")
                    if share.refitAgain { self.refitScopedShare(share) }
                    return
                }
                let cleanup = HeadlessWindowPolicy.failedAttemptCleanup(installed: installed, current: share.captureEpoch)
                if let end = cleanup.endEpoch {
                    _ = self.publication.endCapture(end, generation: share.publication.generation, recoverable: true)
                }
                if cleanup.stopCapture { await self.capture.stop(owned: recoveryStream) }
                if let failure = self.capture.lastScopedFailure, !failure.canRestart { break }
            }
            share.refitting = false
            if let hardwareReturn, Task.isCancelled, self.scopedShare === share,
               self.scopedHardwareReturn?.attempt == hardwareReturn {
                await self.capture.stop(owned: recoveryStream)
                return
            }
            if self.scopedShare === share, self.publication.grant == nil {
                let reading = self.lockReading
                let recovery = DarkenPolicy.captureRecovery(locked: reading.locked,
                                                           screenLocked: reading == .screenLocked,
                                                           recipientCurrent: self.scopedRecipientIsCurrent(recipient),
                                                           trigger: "capture.retriesEnded",
                                                           keepsWaitingSession: true)
                if recovery.keepConnection {
                    self.scopedWindowNote = "The Mac couldn’t restart screen capture. Choose the app again to retry."
                }
                self.stopScopedShare(reason: recovery.reason, windowSwitch: false,
                                     keepConnection: recovery.keepConnection,
                                     preserveOnScreenLock: recovery.preserveOnScreenLock)
                if recovery.keepConnection { self.publishPicker(id) }
            } else if self.scopedShare == nil, !self.switching {
                self.finishScopedCapture(epoch: recoveryEpoch, stream: recoveryStream)
            }
        }
    }

    private func restartScopedCapture(for share: ScopedWindowShare, bounds: CGRect,
                                      recovering: Bool = false, captureWindow: SCWindow? = nil,
                                      provedAt: Int? = nil,
                                      current: @escaping () -> Bool, epochInstalled: ((UUID) -> Void)? = nil) async -> Bool {
        guard current(), !share.backgroundPaused,
              virtualDesktopGrant == nil, virtualDesktopAttempt == nil else { return false }
        let ownedEpoch = streamCallbackEpoch
        let ownedStream = capture.currentStream
        // `provedAt`: the withdrawal count #453 read before the lookup that proved its window. One
        // decided and not finished at this point, in its waits or parked for this restart's own
        // placement, has crossed that proof too.
        let claimsAtProof = provedAt ?? headlessWithdrawalClaims
        let pendingAtProof = HeadlessWindowPolicy.withdrawalPending(
            restoreGeneration: headlessRestoreGeneration, shareGeneration: share.publication.generation)
            || headlessWithdrawalHold(generation: share.publication.generation) != .none
        let epoch = UUID()
        share.captureEpoch = epoch
        epochInstalled?(epoch)
        server.resetForNewStream()
        await capture.stop(owned: ownedStream)
        // #453 is the caller that passes the window it looked up. A withdrawal of its generation that
        // began during that drain is waited for, so the placement below finds the stage already gone
        // and does not spend this attempt on a restore that another one owns.
        let recoversCapture = recovering && captureWindow != nil
        let attemptCurrent = {
            current() && share.captureEpoch == epoch && !share.backgroundPaused
                && self.virtualDesktopGrant == nil && self.virtualDesktopAttempt == nil
        }
        if recoversCapture {
            _ = await awaitHeadlessWithdrawal(generation: share.publication.generation, current: attemptCurrent)
        }
        guard attemptCurrent() else {
            if scopedShare == nil, !switching { finishScopedCapture(epoch: ownedEpoch, stream: ownedStream) }
            return false
        }
        lastParameterSets = nil
        let target = share.awayVideoTarget
        if let target { fps = target.fps }
        var window = captureWindow ?? share.window
        let placed = await placeApprovedWindowIfHeadless(window, share: share, current: attemptCurrent)
        guard attemptCurrent() else { return false }
        var activateInstalled = false
        let usable: HeadlessPlacement
        if case .needsSuspendedRestore = placed {
            guard await withdrawOwnedStage(share) else { return false }
            activateInstalled = true
            usable = .inPlace
        } else {
            usable = placed
        }
        // The drain and the placement are over and so is any move. In place, #453 captures the window
        // where it is now: one a withdrawal sent home since the proof is looked up again, with its bounds.
        var inPlaceBounds = bounds
        if recoversCapture, case .inPlace = usable {
            if HeadlessWindowPolicy.withdrawalOverlapped(claimsAtProof: claimsAtProof, claimsNow: headlessWithdrawalClaims,
                                                        pendingAtProof: pendingAtProof) {
                guard let again = await reacquireRecoveredWindow(share, sampled: bounds, window: window,
                                                                 current: attemptCurrent) else { return false }
                window = again.window
                inPlaceBounds = again.bounds
            } else {
                // The approved window can move while delivery is suspended. Rebind picture and input
                // only if the live window still matches the exact ScreenCaptureKit lookup after the drain.
                guard attemptCurrent(),
                      HeadlessWindowPolicy.resumeBounds(live: share.liveBounds(), matching: window.frame) == bounds else { return false }
                if share.frame != bounds { applyPlacedFrame(bounds, to: share) }
            }
        }
        let activateDirectRefit = activateInstalled && !recovering
        if activateDirectRefit {
            scopedStarting = share.publication.generation
            scopedStartingEpoch = epoch
        }
        defer {
            let held = activateDirectRefit && scopedStarting == share.publication.generation
            let ended = scopedShare == nil
            let matches = share.captureEpoch == epoch
            if HeadlessWindowPolicy.retiresOwnedReservation(
                held: held, installed: epoch, liveReservation: scopedStartingEpoch, currentEpoch: share.captureEpoch) {
                scopedStarting = nil
                if scopedStartingEpoch == epoch { scopedStartingEpoch = nil }
            }
            if HeadlessWindowPolicy.retiresLocalCapture(reservationHeld: held && matches, shareEnded: ended, epochMatches: matches) {
                if streamCallbackEpoch == epoch {
                    finishScopedCapture(epoch: epoch, stream: capture.currentStream)
                } else {
                    finishScopedCapture(epoch: ownedEpoch, stream: ownedStream)
                }
            }
        }
        let recipient = share.publication.recipient
        func resumed() -> Bool {
            HeadlessWindowPolicy.suspendedRefitMayStart(
                shareCurrent: scopedShare === share,
                generationHeld: publication.contains(share.publication.generation),
                epochMatches: share.captureEpoch == epoch,
                recipientCurrent: connections[recipient] === share.connection && share.connection.state == .ready
                    && !revoked.contains(recipient) && sessionPaired(recipient),
                unlocked: lockReading == .unlocked && !shuttingDown && !share.backgroundPaused,
                captureAllowed: captureAllowed(),
                hasLiveBounds: share.liveBounds() != nil)
        }
        if recovering || activateInstalled {
            // Withdrawal has cleared the live grant. A direct refit is still the reserved generation.
            guard HeadlessWindowPolicy.recoveryMayStart(
                callerAllows: activateDirectRefit ? resumed() : current(),
                sameGeneration: publication.contains(share.publication.generation),
                epochMatches: share.captureEpoch == epoch) else { return false }
        } else {
            guard headlessEpochCurrent(share, epoch: epoch) else { return false }
        }
        let filter: SCContentFilter
        let displayScale: CGFloat?
        let pointSize: CGSize
        switch usable {
        case .refused(let note):
            // Capture is already stopped. A real refusal (asleep, off-console, no API, a failed
            // place) ends the share. "stopped" means a switch or teardown is already doing that.
            if !recovering, note != "stopped", headlessEpochCurrent(share, epoch: epoch),
               !share.backgroundPaused, !share.switchingSibling {
                stopScopedShare(reason: "headless.refused", windowSwitch: false,
                                preserveOnScreenLock: lockReading == .screenLocked)
            }
            return false
        case .needsSuspendedRestore:
            return false
        case .inPlace:
            filter = SCContentFilter(desktopIndependentWindow: window)
            displayScale = Self.displayScale(of: filter)
            pointSize = (activateInstalled ? share.liveBounds()?.size : nil) ?? inPlaceBounds.size
        case .staged(let placedFrame):
            applyPlacedFrame(placedFrame, to: share)
            filter = SCContentFilter(desktopIndependentWindow: window)
            displayScale = CaptureScale.virtualDisplay
            pointSize = placedFrame.size
        }
        let pixels = CaptureScale.windowSize(pointSize, knob: target.map { CGFloat($0.scale) } ?? captureScale,
                                             displayScale: displayScale)
        do {
            try await startPipeline(source: share.source, filter: filter, sourceRect: nil, displayScale: displayScale,
                                    width: pixels.width, height: pixels.height,
                                    describe: "the approved window", title: Self.menuTitle(for: share.window),
                                    kind: .window, picture: .window, scopedGeneration: share.publication.generation,
                                    scopedTarget: target, restartEpoch: epoch,
                                    scopedStillWanted: { [weak self] in self?.scopedShare === share && !share.backgroundPaused })
        } catch {
            if recovering {
                let cleanup = HeadlessWindowPolicy.failedAttemptCleanup(installed: epoch, current: share.captureEpoch)
                if let end = cleanup.endEpoch {
                    _ = publication.endCapture(end, generation: share.publication.generation, recoverable: true)
                }
                if CaptureAccessProbe.isRefusal(error) { captureRefused() }
                let failure = error as NSError
                if failure.domain == SCStreamErrorDomain,
                   !ScopedCaptureRecovery.permits(errorDomain: failure.domain, code: failure.code) {
                    scopedCaptureRecovery = nil
                }
            } else if scopedShare === share, share.captureEpoch == epoch, !share.backgroundPaused {
                if share.liveBounds() == nil { await scopedWindowDisappeared(share) }
                else {
                    let reading = lockReading
                    let recovery = DarkenPolicy.captureRecovery(locked: reading.locked,
                                                               screenLocked: reading == .screenLocked,
                                                               recipientCurrent: true,
                                                               trigger: "capture.restartFailed",
                                                               keepsWaitingSession: false)
                    stopScopedShare(reason: recovery.reason, windowSwitch: false,
                                    preserveOnScreenLock: recovery.preserveOnScreenLock)
                }
            } else if scopedShare === share, share.backgroundPaused, share.captureEpoch == nil {
                let pausedStream = streamCallbackEpoch == epoch ? capture.currentStream : ownedStream
                await capture.stop(owned: pausedStream)
            } else if scopedShare == nil, !switching, virtualDesktopGrant == nil, virtualDesktopAttempt == nil {
                if streamCallbackEpoch == epoch {
                    finishScopedCapture(epoch: epoch, stream: capture.currentStream)
                } else {
                    finishScopedCapture(epoch: ownedEpoch, stream: ownedStream)
                }
            }
            return false
        }
        guard (activateDirectRefit ? resumed() : current()), share.captureEpoch == epoch else { return false }
        // A recovery caller checks the replacement bounds before reactivating delivery itself.
        if activateDirectRefit {
            guard HeadlessWindowPolicy.mayActivateInstalled(
                restarted: true, epochMatches: share.captureEpoch == epoch,
                consent: resumed(), frameReady: capture.hasCompleteFrame),
                  publication.activateCapture(epoch, generation: share.publication.generation) else { return false }
            let live = HeadlessWindowPolicy.scopedGenerationLive(
                activated: true, boundsMatch: true, mirror: false, catalog: false)
            for step in live {
                switch step {
                case .settle:
                    headlessResumeSettled(share)
                case .publishCatalog:
                    sendScopedCatalog()
                }
            }
        }
        share.appliedAwayVideoTarget = target
        if recovering { return true }
        sendScopedCatalog()
        // A live refit can take the fresh encoder's first IDR. A capture reactivated
        // after stage withdrawal can have withheld that IDR while delivery was suspended.
        if activateDirectRefit, let encoder { capture.recoverKeyframe(using: encoder) }
        return true
    }

    private func sendSessionCheck(_ code: SessionCheck.Code, for share: ScopedWindowShare, request: String? = nil) {
        let id = share.publication.recipient
        guard scopedShare === share, sessionCheckHellos[id] === share.connection,
              let scope = scopedSwitchMode(share).scope(share.publication.generation) else { return }
        if code.inputNotice != nil {
            guard ownsScopedControl(share, for: id) else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard now >= share.nextInputNotice else { return }
            share.nextInputNotice = now + 3
        }
        let status = SessionCheck(scope: scope, code: code, request: request)
        server.sendScoped(StreamMessage(kind: .sessionCheck, timestamp: Date().timeIntervalSince1970,
                                        isKeyframe: false, payload: Wire.encode(status)), to: share.connection,
                          generation: share.publication.generation)
    }

    private func checkSound(_ data: Data, share: ScopedWindowShare) {
        guard !share.backgroundPaused, sessionCheckHellos[share.publication.recipient] === share.connection,
              let check = SessionCheck.decode(data), check.code == .checkMic,
              check.scope == scopedSwitchMode(share).scope(share.publication.generation) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= share.nextSoundCheck else { return }
        share.nextSoundCheck = now + 0.5
        guard share.publication.microphone, let microphone, target.deviceMicrophone else {
            sendSessionCheck(.micOff, for: share, request: check.request)
            return
        }
        microphone.recentReceipt(from: share.connection) { [weak self, weak share] received in
            Task { @MainActor in
                guard let self, let share, self.publication.grant == share.publication,
                      self.target.deviceMicrophone else { return }
                self.sendSessionCheck(received ? .micReceived : .micWaiting, for: share, request: check.request)
            }
        }
    }

    private func handleScoped(_ message: StreamMessage, from connection: NWConnection, arrived: LockPolicy.Reading,
                              admitted: VirtualDesktopMode.InputAdmission? = nil,
                              pickerForeground: (@Sendable () -> Bool)? = nil) {
        let id = ObjectIdentifier(connection)
        guard !arrived.locked, !lockReading.locked, !revoked.contains(id), sessionPaired(id),
              connections[id] === connection else { return }
        if viewerModes[id] == nil, message.kind == .viewport || message.kind == .windowPicker {
            // Older clients can reconnect with a viewport before sending a Hello.
            if pickerBroker.handoffKey != nil { claimPickerHandoff(connection) }
            if backgroundHold != nil { claimBackgroundHold(connection) }
        }
        if message.kind == .goodbye {
            if let goodbye = Wire.decode(Goodbye.self, from: message.payload) {
                sessionLog.notice("goodbye.recv reason=\(goodbye.reason, privacy: .public) hasShare=\(self.scopedShare != nil)")
                // The rollback can be proving its window between grants. Cancel its exact ticket
                // even when there is no current share for the background or disconnect to stop.
                if goodbye.reason == "background" || goodbye.reason == "disconnect",
                   let key = routes[id]?.fingerprint, let pick = pickTasks[key], pick.liveConnection === connection {
                    pick.task.cancel()
                }
                switch goodbye.reason {
                case "disconnect":
                    explicitDisconnects.insert(id)
                    resetViewerMode(id)
                    fileTransfer.peerDisconnected(id)
                    if let key = routes[id]?.fingerprint, backgroundHold?.fingerprint == key {
                        cancelBackgroundHold()
                    }
                    if virtualDesktopOwned(by: id) {
                        stopVirtualDesktop(reason: .viewerDisconnect, owner: virtualDesktopOwners[id])
                    }
                    if scopedShare?.publication.recipient == id {
                        stopScopedShare(reason: "viewer.disconnect", windowSwitch: false)
                    }
                    if viewerModes[id] != nil { republishPickers() }
                case "background":
                    fileTransfer.peerBackgrounded(id)
                    if virtualDesktopOwned(by: id), virtualDesktopForeground?() != true {
                        stopVirtualDesktop(reason: .revoke, owner: virtualDesktopOwners[id])
                        publishPicker(id)
                    }
                    if let share = scopedShare, share.publication.recipient == id, share.connection === connection {
                        pauseScopedShareForBackground(share, id: id)
                    }
                case "foreground":
                    if let share = scopedShare, share.publication.recipient == id, share.connection === connection {
                        resumeScopedShareFromBackground(share)
                    } else if virtualDesktopHellos[id] === connection || viewerModes[id] != nil {
                        publishPicker(id)
                    }
                default:
                    break
                }
            }
            return
        }
        if message.kind == .fileTransfer {
            handleFileTransfer(message, from: connection)
            return
        }
        if message.kind == .windowPicker {
            handlePicker(message, from: connection, foreground: pickerForeground)
            return
        }
        if message.kind == .viewport {
            scopedViewportArrived(message, from: connection)
            return
        }
        if let mirror = mirrorCapture, mirror.recipient == id {
            if message.kind == .keyframeRequest, publication.grant?.generation == mirror.generation, let encoder {
                capture.recoverKeyframe(using: encoder)
            }
            return
        }
        // A stamped event was admitted under a Virtual Desktop grant. It is checked against that grant
        // even after the grant ended and an ordinary share took the connection. It never falls through
        // to that share's input below.
        if message.kind == .input,
           VirtualDesktopMode.inputRoute(stamped: admitted != nil,
                                         virtualPending: virtualDesktopGrant != nil || virtualDesktopAttempt != nil) == .verifiedSurface {
            handleVirtualDesktopInput(message, from: connection, admitted: admitted)
            return
        }
        if virtualDesktopGrant != nil || virtualDesktopAttempt != nil {
            if message.kind == .keyframeRequest {
                recoverVirtualDesktopKeyframe(from: connection)
                return
            }
        }
        if message.kind == .selectSource {
            guard let share = publishedScopedShare, share.connection === connection else { return }
            let mode = scopedSwitchMode(share)
            guard let scope = mode.scope(share.publication.generation),
                  let requested = ScopedWindowSwitch.selection(message.payload, scope: scope) else { return }
            guard mode.acceptsPick(requested, active: share.window.windowID, listed: Set(share.siblings.map(\.id))),
                  let sibling = share.siblings.first(where: { $0.id == requested }),
                  startScopedSiblingSwitch(sibling, from: share, explicit: true) else {
                share.switchFailurePending = true
                sendScopedCatalog()
                return
            }
            return
        }
        if message.kind == .fetchMenu, message.payload.count <= 4096,
           let request = Wire.decode(FetchMenu.self, from: message.payload), request.id == nil {
            scopedMenuSubscribers.insert(id)
        }
        // A listener can withdraw an existing audio subscription while capture is suspended.
        // setListening still requires a live publication before accepting any new subscription.
        if message.kind == .scopedAudioListen, let share = scopedShare, share.connection === connection,
           publication.grant == nil, publication.contains(share.publication.generation),
           share.publication.permits(message.kind, from: id) {
            handleScopedAudioListen(message, share: share)
            return
        }
        guard let share = scopedShare, share.connection === connection,
              publication.grant == share.publication, active == share.source,
              share.publication.permits(message.kind, from: id) else { return }
        if message.kind == .scopedAudioListen {
            handleScopedAudioListen(message, share: share)
            return
        }
        if message.kind == .sessionThumbnailPreference {
            guard !share.backgroundPaused, !share.switchingSibling, sessionThumbnailHellos[id] === connection,
                  let scope = scopedSwitchMode(share).scope(share.publication.generation),
                  let preference = SessionThumbnailPreference.decode(message.payload, expectedScope: scope),
                  preference.enabled != share.siblingPreviewsEnabled else { return }
            share.siblingPreviewsEnabled = preference.enabled
            share.previewStartedAt = nil
            sendScopedCatalog()
            return
        }
        if message.kind == .sessionCheck {
            checkSound(message.payload, share: share)
            return
        }
        if message.kind == .scopedDividerDrag {
            handleScopedDividerDrag(message, share: share)
            return
        }
        if message.kind == .scopedSelectDrag {
            handleScopedSelectDrag(message, share: share)
            return
        }
        if message.kind == .unlockDialog {
            guard !share.backgroundPaused, let request = UnlockDialog.decode(message.payload),
                  unlockDialogSession?.press(request, appName: share.process.localizedName ?? "",
                                             sharedPID: share.process.processIdentifier,
                                             sharedWindowID: share.window.windowID) == true else { return }
            capture.boostAdaptive(scope: share.publication.generation)
            return
        }
        if message.kind == .scopedSlider {
            // Picture input's gates first: while the share refits or is paused in the background, or without capture
            // permission or its exact bounds, the target is retired, so the set is refused and writes nothing.
            if share.refitting || share.backgroundPaused || !captureAllowed() || share.liveBounds() != share.frame {
                share.slider?.forget()
            }
            handleScopedSlider(message, share: share)
            return
        }
        let keyExtras = !share.routesInputToField && terminalKeyExtrasHellos[id] === connection
        let event = message.kind == .input && message.payload.count <= 18_432
            ? Wire.decode(InputEvent.self, from: message.payload) : nil
        var fieldTap: String? = nil
        if message.kind == .input {
            guard message.payload.count <= 18_432 else { return }
            if let scope = scopedSwitchMode(share).scope(share.publication.generation),
               !ScopedWindowSwitch.matches(message.payload, scope: scope) { return }
            guard let event else {
                share.terminal?.invalidateInput()
                return
            }
            guard keyExtras || !ITermSessionInput.requiresKeyExtras(event) else { return }
            switch event {
            case .key, .text, .pointer(.leftUp, _, _), .pointer(.rightUp, _, _), .scroll:
                break
            case .terminalShortcut where share.terminal != nil:
                break
            case .scrollGesture where scopedScrollHellos[id] === connection:
                break
            default:
                return
            }
            if case .pointer = event {
                // Authenticate the tag here. Checking the bounds below lets a stale frame trigger
                // a rebind without delivering the tap to different window geometry.
                switch ScopedFieldTap.decision(in: message.payload, expectedScope:
                    scopedFieldTapHellos[id] === connection && ownsScopedControl(share, for: id)
                        ? share.publication.generation.uuidString.lowercased() : nil) {
                case .untagged: break
                case .reject: return
                case .accepted(let identifier): fieldTap = identifier
                }
            }
        }
        if share.refitting || share.backgroundPaused {
            if !share.backgroundPaused, share.terminal == nil, let event {
                switch event {
                case .pointer(.leftUp, _, _), .key(_, true, _), .text:
                    sendSessionCheck(.windowNotReady, for: share)
                default: break
                }
            }
            if let event, !share.backgroundPaused, let terminal = share.terminal {
                ITermSessionInput.routeDuringRefit(event, windowIsLive: captureAllowed() && share.liveBounds() != nil,
                                                   apply: { _ = terminal.apply($0, keyExtras: keyExtras) }, invalidate: terminal.invalidateInput)
            }
            return
        }
        guard captureAllowed() else { stopScopedShare(reason: "message.captureAccess", windowSwitch: false); return }
        guard let bounds = share.liveBounds(), bounds.width >= 1, bounds.height >= 1 else {
            if !share.switchingSibling, scopedSwitchMode(share) != .live {
                stopScopedShare(reason: "message.windowBounds", windowSwitch: false)
            }
            return
        }
        if bounds != share.frame {
            if !share.switchingSibling { rebindScopedBounds(share) }
            return
        }
        switch message.kind {
        case .input:
            guard let event else { return }
            let boostAdaptive = { self.capture.boostAdaptive(scope: share.publication.generation) }
            switch event {
            case .key, .text, .terminalShortcut:
                if UnlockDialog.tagged(message.payload) {
                    let typed = unlockDialogSession?.apply(event, payload: message.payload,
                                                          appName: share.process.localizedName ?? "",
                                                          sharedPID: share.process.processIdentifier,
                                                          sharedWindowID: share.window.windowID) == true
                    if typed {
                        boostAdaptive()
                    } else {
                        switch event {
                        case .key(_, true, _), .text: sendSessionCheck(.keyUnconfirmed, for: share)
                        default: break
                        }
                    }
                } else if let terminal = share.terminal {
                    if terminal.apply(event, keyExtras: keyExtras) { boostAdaptive() }
                } else if scopedFocusRecipient(share, id: id), share.focusedKeyboard?.apply(event, payload: message.payload) == true {
                    boostAdaptive()
                } else {
                    switch event {
                    case .key(_, true, _), .text: sendSessionCheck(.keyUnconfirmed, for: share)
                    default: break
                    }
                }
            case .scroll(let x, let y, let dx, let dy) where scopedScrollHellos[id] === connection:
                // Continuous and proportional, no throttle: the device sends a stroke's deltas at its frame rate.
                guard bounds == share.frame else { share.actions?.endStroke(); return }
                if share.usesPanelPointer {
                    ScopedAXActions.applyPanelPointer(event, share: share, continuousScroll: true,
                                                      pointerWatch: pointer, onAccepted: boostAdaptive,
                                                      allowsAction: scopedActionAllowed(share))
                } else {
                    share.actions?.scrollContinuously(x: x, y: y, dx: dx, dy: dy, onAccepted: boostAdaptive,
                                                      allowsAction: scopedActionAllowed(share))
                }
            case .scrollGesture(let phase, _, _):
                if phase == .began || phase == .momentumEnded { share.panelScrollStroke = nil }
                share.actions?.scrollBoundary(phase)
            case .pointer, .scroll:
                guard bounds == share.frame else { return }
                let now = ProcessInfo.processInfo.systemUptime
                var recordSiblingClick: (() -> Void)?
                var refundClick: () -> Void = {}
                if case .scroll(let x, let y, _, _) = event {
                    guard ScopedPopupClick.admit(x: x, y: y, now: now, last: &share.lastScroll, spacing: 0.36) else { return }
                } else if case .pointer(_, let x, let y) = event {
                    // A point outside the picture (a parked edge cursor reaches 1.0) is refused before it is
                    // charged, so the next usable tap is not dropped by the limit.
                    let previousClick = share.lastClick
                    guard ScopedPopupClick.admit(x: x, y: y, now: now, last: &share.lastClick, spacing: 0.08) else { return }
                    // A usable point the destination still finds outside (0 is the window's leading edge, which the
                    // strict row and pointer gates refuse) gives the charge back.
                    refundClick = { [weak share] in
                        guard let share else { return }
                        ScopedPopupClick.refund(last: &share.lastClick, charged: now, previous: previousClick)
                    }
                    share.siblingClick = nil
                    if scopedSwitchMode(share) != .disabled {
                        recordSiblingClick = {
                            guard let order = self.scopedWindowOrder(for: share) else { return }
                            let focus = share.usesPanelPointer
                                ? WindowSizer.focusedWindow(pid: share.process.processIdentifier) : nil
                            share.siblingClick = (order, focus)
                        }
                    }
                }
                // A tagged release on a slider of the exact window opens the device's own adjustment instead of a
                // click (kind 219): nothing is pressed or written, and the point supplies no value.
                if case .pointer(.leftUp, let x, let y) = event, let fieldTap, let slider = share.slider,
                   scopedSliderRecipient(share, id: id), allowsScopedAX(share),
                   let open = slider.open(at: CGPoint(x: bounds.minX + x * bounds.width, y: bounds.minY + y * bounds.height),
                                          tap: fieldTap, scope: share.publication.generation.uuidString.lowercased(),
                                          allowsAction: scopedActionAllowed(share)) {
                    sendScopedSlider(open, share: share)
                    return
                }
                var identifiedEditor = false
                var tappedElement: AXUIElement?
                var tapRefused = false
                var reported = false
                let keyboardPoint: CGPoint? = {
                    guard case .pointer(.leftUp, let x, let y) = event,
                          (0..<1).contains(x), (0..<1).contains(y) else { return nil }
                    return CGPoint(x: bounds.minX + x * bounds.width, y: bounds.minY + y * bounds.height)
                }()
                let refreshKeyboard: () -> Void = { [weak share] in
                    guard let share, let keyboardPoint else { return }
                    let reopen = ScopedPopupClick.editorKeyboardRefresh(identifiedEditor: identifiedEditor,
                                                                        refused: tapRefused)
                    share.focusedKeyboard?.refresh(afterTapAt: keyboardPoint, identifiesEditor: reopen,
                                                   editor: tappedElement)
                }
                // A verified click can succeed after apply returns. The element is delivered then, and the
                // keyboard is sampled again for that field. The synchronous path samples once, below.
                let noteEditor: (AXUIElement) -> Void = { element in
                    identifiedEditor = true
                    tappedElement = element
                    if reported { refreshKeyboard() }
                }
                if share.usesPanelPointer {
                    recordSiblingClick?()
                    ScopedAXActions.applyPanelPointer(event, share: share, fieldTap: fieldTap,
                                                      pointerWatch: pointer, onAccepted: boostAdaptive,
                                                      allowsAction: scopedActionAllowed(share),
                                                      onEditor: noteEditor)
                } else {
                    let refused: (SessionCheck.Code) -> Void = { [weak self, weak share] code in
                        tapRefused = true
                        guard let self, let share else { return }
                        self.sendSessionCheck(code, for: share)
                    }
                    if let actions = share.actions {
                        actions.apply(event, fieldTap: fieldTap, beforeClick: recordSiblingClick,
                                      onAccepted: boostAdaptive, onRefused: refused, onOutside: refundClick,
                                      allowsAction: scopedActionAllowed(share),
                                      onEditor: noteEditor)
                    } else if case .pointer(.leftUp, _, _) = event {
                        sessionLog.notice("tap.refused code=tapUnconfirmed why=noAdapter")
                        refused(.tapUnconfirmed)
                        recoverScopedAdapter(share, for: id)
                    }
                }
                reported = true
                refreshKeyboard()
            }
        case .scopedFieldEdit:
            guard let editor = share.actions?.fieldEditor else { return }
            Task { @MainActor [weak self, weak share] in
                guard let self, let share, share.connection === connection, self.allowsScopedAX(share) else { return }
                let id = ObjectIdentifier(connection)
                let offersContinuation = share.publication.recipient == id && self.sessionPaired(id) &&
                    self.scopedFieldContinuationHellos[id] === connection
                guard let reply = await editor.receive(message, offersContinuation: offersContinuation, allowsAction: {
                    self.scopedShare === share && share.connection === connection && self.allowsScopedAX(share)
                }), self.scopedShare === share, share.connection === connection else { return }
                if reply.outcome == .inserted { self.capture.boostAdaptive(scope: share.publication.generation) }
                self.server.sendScoped(StreamMessage(kind: .scopedFieldEdit, timestamp: Date().timeIntervalSince1970,
                                                     isKeyframe: false, payload: Wire.encode(reply)), to: connection,
                                       generation: share.publication.generation)
                self.sendScopedCatalog()
            }
        case .inlineFieldEdit:
            // One in flight (the device's rule and the editor's); judged against the live grant.
            guard let editor = share.actions?.inlineEditor else { return }
            Task { @MainActor [weak self, weak share] in
                guard let self, let share, self.allowsScopedAX(share), share.connection === connection,
                      let reply = await editor.receive(message,
                                                       allowsBackspace: self.scopedInlineBackspace(share, for: ObjectIdentifier(connection)),
                                                       allowsSubmit: self.scopedInlineSubmit(share, for: ObjectIdentifier(connection)),
                                                       allowsAction: { self.allowsScopedAX(share) }) else { return }
                guard self.scopedShare === share, share.connection === connection else { return }
                if reply.outcome == .applied { self.capture.boostAdaptive(scope: share.publication.generation) }
                self.server.sendScoped(StreamMessage(kind: .inlineFieldEdit, timestamp: Date().timeIntervalSince1970,
                                                     isKeyframe: false, payload: Wire.encode(reply)), to: connection,
                                       generation: share.publication.generation)
                if reply.outcome != .applied || editor.publishDeferred {
                    editor.publishDeferred = false
                    self.sendScopedCatalog()
                }
            }
        case .fetchMenu, .pressMenuItem:
            let subscription = message.kind == .fetchMenu && Wire.decode(FetchMenu.self, from: message.payload)?.id == nil
            let scope = scopedSwitchMode(share).scope(share.publication.generation)
            if !subscription, message.payload.count <= 4096,
               let scope, !ScopedWindowSwitch.matches(message.payload, scope: scope) { return }
            if let menu = share.taskUI?.receive(message, now: ProcessInfo.processInfo.systemUptime, quitScope: scope,
                                                prepareQuit: { pid in
                guard let app = self.scopedQuitTarget(share, from: id, pid: pid) else { return nil }
                // The share's liveness watch notices when the window actually disappears.
                return { app.terminate() }
            }, allowsAction: { self.allowsScopedAX(share) }) {
                sendScopedMenu(menu, share: share)
            }
        case .clipboard where share.publication.clipboard:
            _ = clipboard.received(message.payload, from: connection, who: deviceName(connection))
        case .keyframeRequest:
            let now = ProcessInfo.processInfo.systemUptime
            guard now - share.lastKeyframe >= Self.keyframeRequestSpacing else { return }
            share.lastKeyframe = now
            if let encoder { capture.recoverKeyframe(using: encoder) }
        default:
            break
        }
    }
}

// MARK: AppShare device-side window choice (kind 202, WindowPickerBroker)

@MainActor
extension StreamCoordinator {
    private var pickerNow: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func offeredViewerModes(to connection: NWConnection) -> [ViewerMode] {
        let id = ObjectIdentifier(connection)
        guard scopedWindowMode, !synthetic, !shuttingDown, lockGate.established, lockReading == .unlocked,
              connections[id] === connection, connection.state == .ready, !revoked.contains(id),
              let route = routes[id], route.encrypted, !route.origin.awayFromLocalNetwork, sessionPaired(id),
              currentMacTerminalPairing(for: id) != nil, windowPickerPolicy != nil,
              viewerModeOwner == nil || viewerModeOwner == id,
              scopedShare == nil || scopedShare?.connection === connection,
              virtualDesktopGrant == nil, virtualDesktopAttempt == nil, manualGrantsInFlight == 0,
              !screenSignInHandoffHeld, !pickerBroker.inProgress || viewerModeOwner == id else { return [] }
        return offersMacTerminal(to: id, connection) ? [.mirror, .windows, .terminal] : [.mirror, .windows]
    }

    private func resetViewerMode(_ id: ObjectIdentifier, note: String? = nil) {
        guard let modes = viewerModes[id] else { return }
        let wasTerminal = modes.selected?.mode == .terminal
        modes.reset(note: note)
        guard viewerModeOwner == id else { return }
        viewerModeOwner = nil
        stopMirror(for: id)
        if wasTerminal { macTerminal.disconnect(id) }
    }

    private func resetViewerModes() {
        for id in viewerModes.keys { resetViewerMode(id) }
    }

    private func stopMirror(for id: ObjectIdentifier, retaining stream: SCStream? = nil) {
        guard let mirror = mirrorCapture, mirror.recipient == id else { return }
        publication.revoke(mirror.generation)
        injector.stopRepeating()
        injector.releaseKeys(of: id, revoked: true)
        capture.revokeStarts()
        mirrorWatch?.cancel()
        mirrorWatch = nil
        mirrorSpaceSwitch?.cancel()
        mirrorSpaceSwitch = nil
        mirrorWindowFocus?.task.cancel()
        mirrorWindowFocus = nil
        mirrorFocusedKeyboard = nil
        mirrorKeyboardWindow = nil
        mirrorFieldFocusAttempt = nil
        mirrorInputHeldForSpaces = false
        mirrorSpaces = nil
        mirrorWorkspaces = nil
        mirrorActivation = nil
        if let stream, capture.currentStream === stream {
            // The previous grant is already revoked. Leave only the SCK session available for retarget.
            capture.clearFrameHandler(owned: stream)
            audioFollow()
            return
        }
        mirrorCapture = nil
        audioFollow()
        finishScopedCapture(epoch: mirror.epoch, stream: capture.currentStream)
    }

    private func requestViewerMode(_ request: ViewerModeRequest, session: HostViewerModeSession,
                                   connection: NWConnection, lock: LockGate.Snapshot,
                                   foreground: @escaping @Sendable () -> Bool,
                                   workspace: MirrorWorkspaceDestination? = nil) {
        let id = ObjectIdentifier(connection)
        guard viewerModes[id] === session, lockGate.snapshot == lock, foreground() else { return }
        let requestedAt = ProcessInfo.processInfo.systemUptime
        let offered = offeredViewerModes(to: connection)
        if request.mode == .mirror, let control = request.control, let mirror = mirrorCapture,
           mirror.recipient == id, request.display == mirror.displayUUID, session.activeMode == .mirror {
            let accessibility = AXIsProcessTrusted()
            guard offered.contains(.mirror), !control || (accessibility && captureAllowed()),
                  CGDisplayIsActive(mirror.display) > 0, CGDisplayIsOnline(mirror.display) > 0,
                  WindowCatalog.displayUUID(mirror.display)?.lowercased() == mirror.displayUUID,
                  CGDisplayBounds(mirror.display) == mirror.bounds,
                  publication.allowsMirror(display: mirror.display, generation: mirror.generation,
                                           epoch: mirror.epoch, to: id),
                  session.regrantMirrorControl(request, at: lock.revision),
                  publication.setMirrorInput(control, generation: mirror.generation, epoch: mirror.epoch) else {
                print("Mirror Control request declined. Accessibility: \(accessibility).")
                session.rejected(request)
                publishPicker(id)
                if let encoder { capture.recoverKeyframe(using: encoder) }
                return
            }
            injector.stopRepeating()
            injector.releaseKeys(of: id, revoked: true)
            mirrorFocusedKeyboard = nil
            mirrorKeyboardWindow = nil
            mirrorFieldFocusAttempt = nil
            print("Mirror Control \(control ? "enabled" : "stopped") on the running capture.")
            publishPicker(id)
            // Older viewers rebind to the revised offer and need a fresh frame even on an idle display.
            if let encoder { capture.recoverKeyframe(using: encoder) }
            return
        }
        let retarget: MirrorRetarget? = {
            guard !mirrorRetargetFailed, request.mode == .mirror, session.activeMode == .mirror,
                  let display = request.display, let mirror = mirrorCapture, mirror.recipient == id,
                  mirror.displayUUID != display, let stream = capture.currentStream,
                  capture.canRetargetMirror(owned: stream, from: mirror.bounds) else { return nil }
            return MirrorRetarget(stream: stream, previous: mirror)
        }()
        guard offered.contains(request.mode),
              let next = session.begin(request, at: lock.revision) else {
            session.rejected(request)
            publishPicker(id)
            if let encoder { capture.recoverKeyframe(using: encoder) }
            return
        }
        viewerModeOwner = id
        stopMirror(for: id, retaining: retarget?.stream)
        macTerminal.disconnect(id)
        cancelBackgroundHold()
        if scopedShare?.connection === connection {
            stopScopedShare(reason: "viewer.mode", windowSwitch: false, keepConnection: true)
        }
        cancelPicker()
        let current = { [weak self] in
            guard let self else { return false }
            return session.selected == next && self.viewerModeOwner == id && foreground()
                && self.lockGate.snapshot == lock && self.offeredViewerModes(to: connection).contains(next.mode)
        }
        Task { @MainActor in
            let deadline = ContinuousClock.now + .seconds(6)
            while current(), (scopedStarting != nil || scopedCleanup), ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(25))
            }
            guard current(), scopedStarting == nil, !scopedCleanup else {
                if session.selected == next { resetViewerMode(id, note: "Choose a mode again."); republishPickers() }
                return
            }
            if next.mode == .mirror {
                await startViewerMirror(next, session: session, connection: connection, requestedAt: requestedAt,
                                        retarget: retarget, workspace: workspace, current: current)
            } else if session.activate(next) {
                republishPickers()
            }
        }
    }

    private func startViewerMirror(_ selection: HostViewerModeSession.Selection, session: HostViewerModeSession,
                                   connection: NWConnection, requestedAt: TimeInterval, retarget: MirrorRetarget?,
                                   workspace: MirrorWorkspaceDestination? = nil, current: @escaping () -> Bool) async {
        let id = ObjectIdentifier(connection)
        func milliseconds(since start: TimeInterval) -> Int {
            Int((ProcessInfo.processInfo.systemUptime - start) * 1_000)
        }
        func fail(_ stage: String, _ note: String, error: Error? = nil) {
            guard session.selected == selection else { return }
            let detail = error.map { " \(($0 as NSError).domain) code \(($0 as NSError).code)" } ?? ""
            print("Mirror start failed (\(stage))\(detail) after \(milliseconds(since: requestedAt)) ms.")
            resetViewerMode(id, note: note)
            republishPickers()
        }
        guard current(), await requalifyCapture(), current() else {
            fail("access", captureReadiness.deviceNote ?? "The Mac could not confirm Screen Recording access. Choose again.")
            return
        }
        let lookup = await WindowCatalog.lookupContent(excludingDesktopWindows: false, onScreenWindowsOnly: false,
                                                        timeout: CaptureAccessGate.probeTimeout)
        guard current(), captureAllowed(), let content = lookup.content else {
            fail("display catalog \(lookup.outcome)", "The Mac couldn’t list its displays. Choose Full Screen Mirror again.")
            return
        }
        let stops = catalog.mirrorStops(in: content.displays)
        let target = selection.display == nil ? stops.first : stops.first { $0.uuid.lowercased() == selection.display }
        guard let target, let display = content.displays.first(where: { $0.displayID == target.id }) else {
            fail("display selection", "That display is no longer available. Choose Full Screen Mirror again.")
            return
        }
        let displays = stops.enumerated().map { index, display in
            let name = SafeText.label(display.name ?? "", limit: 64)
            return ViewerMirrorState.Display(id: display.uuid.lowercased(), name: name.isEmpty ? "Display \(index + 1)" : name)
        }
        let accessibility = AXIsProcessTrusted()
        guard !selection.control || accessibility || session.automaticMirrorControl else {
            fail("accessibility", "Allow Accessibility for AppShare on the Mac, then try Control again.")
            return
        }
        // Exclude the host process (including present and future pairing windows) from the display filter.
        let filter: SCContentFilter
        let includedApplications: [pid_t: Date]?
        if let hostApp = await catalog.mirrorOwnApplication(in: content, wanted: current) {
            filter = SCContentFilter(display: display, excludingApplications: [hostApp], exceptingWindows: [])
            includedApplications = nil
            print("Mirror display filter excludes the AppShare process.")
        } else {
            // With no host identity to exclude, include known peer apps explicitly. A host pairing
            // window that appears after capture starts must stay outside the filter.
            let apps = content.applications + content.windows.compactMap(\.owningApplication)
            let otherApps = Dictionary(apps.filter { $0.processID != WindowCatalog.ownPID }.map { ($0.processID, $0) },
                                       uniquingKeysWith: { first, _ in first })
            guard !otherApps.isEmpty else {
                fail("capture filter", "The Mac couldn’t prepare a display preview. Choose Full Screen Mirror again.")
                return
            }
            print("Mirror display filter includes \(otherApps.count) known apps while AppShare has no capture identity.")
            filter = SCContentFilter(display: display, including: Array(otherApps.values), exceptingWindows: [])
            includedApplications = Dictionary(uniqueKeysWithValues: otherApps.keys.compactMap { pid in
                NSRunningApplication(processIdentifier: pid)?.launchDate.map { (pid, $0) }
            })
        }
        guard current(), captureAllowed() else {
            fail("filter setup", "The Mac display changed before capture was ready. Choose again.")
            return
        }
        let scale = Self.displayScale(of: filter)
        let pixels = CaptureScale.effective(knob: captureScale, displayScale: scale)
        let generation = selection.id, epoch = UUID(), displayID = display.displayID
        let grant = ScopedPublication.Grant(generation: generation, recipient: id, clipboard: false, microphone: false,
                                            appAudio: scopedAudioHellos[id] === connection,
                                            mirrorDisplay: displayID)
        let displayUUID = target.uuid.lowercased()
        let bounds = CGDisplayBounds(displayID)
        mirrorCapture = MirrorCapture(recipient: id, generation: generation, epoch: epoch, display: displayID,
                                      filter: filter, displayUUID: displayUUID, displays: displays, bounds: bounds,
                                      includedApplications: includedApplications)
        publication.prepare(grant)
        func stillOnDisplay() -> Bool {
            current() && mirrorCapture?.epoch == epoch && CGDisplayIsOnline(displayID) > 0
                && CGDisplayIsActive(displayID) > 0 && WindowCatalog.displayUUID(displayID)?.lowercased() == displayUUID
                && CGDisplayBounds(displayID) == bounds
        }
        do {
            let captureStartedAt = ProcessInfo.processInfo.systemUptime
            print("Mirror filter ready in \(milliseconds(since: requestedAt)) ms. Control requested: \(selection.control). Accessibility: \(accessibility).")
            try await startPipeline(source: .desktop, filter: filter, sourceRect: nil, displayScale: scale,
                                    width: evenPixels(CGFloat(display.width) * pixels), height: evenPixels(CGFloat(display.height) * pixels),
                                    describe: "Full Screen Mirror", title: "Full Screen Mirror", kind: .desktop, picture: .mirror(display: displayID),
                                    scopedGeneration: generation, restartEpoch: epoch, scopedStillWanted: stillOnDisplay,
                                    mirrorRetarget: retarget)
            let controls = selection.control && AXIsProcessTrusted()
            guard stillOnDisplay(), captureAllowed(), publication.activateCapture(epoch, generation: generation),
                  !selection.control || controls || session.automaticMirrorControl,
                  !controls || publication.setMirrorInput(true, generation: generation, epoch: epoch),
                  session.activate(selection) else {
                fail("capture activation", "The Mac display changed before capture was ready. Choose again.")
                return
            }
            let mirrorLive = HeadlessWindowPolicy.scopedGenerationLive(
                activated: true, boundsMatch: true, mirror: true, catalog: false)
            for step in mirrorLive {
                switch step {
                case .settle, .publishCatalog:
                    break
                }
            }
            print("Mirror capture ready in \(milliseconds(since: captureStartedAt)) ms (total \(milliseconds(since: requestedAt)) ms).")
            refreshMirrorSpaces(on: displayID)
            republishPickers()
            if let activation = mirrorActivation, activation.epoch == epoch {
                mirrorActivation = nil
                activation.publishFirstFrame()
            }
            mirrorWatch = Task { @MainActor in
                var nextSpaceLook = ContinuousClock.now + .seconds(2)
                var lastAccessibility = AXIsProcessTrusted()
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled else { return }
                    guard stillOnDisplay(), scopedCaptureStillAllowed(), publication.grant == grant else {
                        fail("live capture", "The Mac display stopped sharing. Choose Full Screen Mirror again.")
                        return
                    }
                    let accessibility = AXIsProcessTrusted()
                    let lostControl = !accessibility && publication.mirrorInputScope(for: id, generation: generation) != nil
                    if lostControl {
                        _ = publication.setMirrorInput(false, generation: generation, epoch: epoch)
                        injector.stopRepeating()
                        injector.releaseKeys(of: id, revoked: true)
                    }
                    if lastAccessibility != accessibility || lostControl {
                        lastAccessibility = accessibility
                        publishPicker(id)
                        if let encoder { capture.recoverKeyframe(using: encoder) }
                    }
                    if ContinuousClock.now >= nextSpaceLook, mirrorSpaceSwitch == nil {
                        nextSpaceLook = .now + .seconds(2)
                        let previous = mirrorSpaces?.offer
                        let previousWorkspaces = mirrorWorkspaces
                        let wasHeld = mirrorInputPaused
                        refreshMirrorSpaces(on: displayID)
                        if previous != mirrorSpaces?.offer || previousWorkspaces != mirrorWorkspaces || wasHeld != mirrorInputPaused {
                            republishPickers()
                            if let encoder { capture.recoverKeyframe(using: encoder) }
                        }
                    }
                }
            }
            if let workspace, let activeMirror = mirrorCapture,
               current(), activeMirror.epoch == epoch {
                finishMirrorWorkspace(workspace, capture: activeMirror, session: session, selection: selection,
                                      connection: connection, current: current)
            }
        } catch {
            fail("capture pipeline", "The selected display did not start streaming. Choose Full Screen Mirror again.", error: error)
        }
    }

    private func refreshMirrorSpaces(on display: UInt32) {
        if mirrorInputHeldForSpaces, MirrorSpaces.overviewHidden { mirrorInputHeldForSpaces = false }
        guard let snapshot = MirrorSpaces.snapshot(display: display), let capture = mirrorCapture else {
            // Mission Control can move windows between desktops before the compositor settles.
            // Keep the tiles for one poll only when the same displays still own the same Spaces.
            let previous = mirrorSpaces?.snapshot
            mirrorSpaces = nil
            if let previous, mirrorWorkspaces != nil, let capture = mirrorCapture,
               mirrorWorkspaceHellos[capture.recipient] != nil,
               let topology = MirrorSpaces.snapshot(display: display, composed: false),
               previous.selected.ids == topology.selected.ids,
               previous.others.map(\.display) == topology.others.map(\.display),
               previous.others.map(\.ids) == topology.others.map(\.ids) {
                retireMirrorFieldFocus()
                injector.stopRepeating()
                injector.releaseKeys(of: capture.recipient, revoked: true)
            } else {
                mirrorWorkspaces = nil
            }
            return
        }
        if mirrorSpaces?.snapshot != snapshot {
            retireMirrorFieldFocus()
            let offer = ViewerMirrorState.Spaces(revision: UUID().uuidString.lowercased(), current: snapshot.selected.current,
                                                 ids: snapshot.selected.ids)
            mirrorSpaces = offer.valid ? (snapshot, offer) : nil
        }
        let desks = [snapshot.selected] + snapshot.others
        let displays = capture.displays.compactMap { offered -> ViewerMirrorState.WorkspaceDisplay? in
            guard let desk = desks.first(where: { WindowCatalog.displayUUID($0.display)?.lowercased() == offered.id }) else { return nil }
            return .init(display: offered.id, current: desk.current, ids: desk.ids)
        }
        guard displays.count == capture.displays.count else { mirrorWorkspaces = nil; return }
        if !Self.sameWorkspaceTopology(displays, mirrorWorkspaceTopology) {
            mirrorWorkspaceTopology = displays
            mirrorWorkspaceRevision = UUID().uuidString.lowercased()
        }
        let catalog = ViewerMirrorState.Workspaces(revision: mirrorWorkspaceRevision, displays: displays)
        mirrorWorkspaces = catalog.valid ? catalog : nil
    }

    private static func sameWorkspaceTopology(_ first: [ViewerMirrorState.WorkspaceDisplay],
                                              _ second: [ViewerMirrorState.WorkspaceDisplay]) -> Bool {
        first.count == second.count && zip(first, second).allSatisfy { $0.display == $1.display && $0.ids == $1.ids }
    }

    private func selectMirrorWorkspace(_ gesture: TrackpadGesture, capture mirror: MirrorCapture,
                                       session: HostViewerModeSession, connection: NWConnection,
                                       lock: LockGate.Snapshot, foreground: @escaping @Sendable () -> Bool,
                                       authorized: @escaping @MainActor () -> Bool) {
        guard mirrorWorkspaceHellos[mirror.recipient] === connection, authorized(), let selection = session.selected,
              mirrorSpaceSwitch == nil, !mirrorInputPaused else { return }
        if session.mirrorFocusNote(nil, under: selection) { publishPicker(mirror.recipient) }
        guard let catalog = mirrorWorkspaces, catalog.revision == gesture.spaceRevision,
              let display = gesture.workspaceDisplay, let space = gesture.space,
              let offered = catalog.displays.first(where: { $0.display == display }), offered.ids.contains(space) else {
            if session.mirrorFocusNote("The Mac’s workspaces changed. Choose the desktop again.", under: selection) {
                publishPicker(mirror.recipient)
            }
            return
        }
        if display == mirror.displayUUID {
            guard let spaces = mirrorSpaces else { return }
            switchMirrorSpace(.init(gesture: TrackpadGesture.selectSpace, space: space,
                                    spaceRevision: spaces.offer.revision), capture: mirror, authorized: authorized)
            return
        }
        guard let state = scopedList(share: nil, for: mirror.recipient, at: lock).viewerModes, authorized() else { return }
        let destination = MirrorWorkspaceDestination(display: display, space: space, topology: catalog.displays)
        requestViewerMode(.init(generation: state.generation, mode: .mirror, display: display, control: true),
                          session: session, connection: connection, lock: lock, foreground: foreground,
                          workspace: destination)
    }

    private func finishMirrorWorkspace(_ destination: MirrorWorkspaceDestination, capture mirror: MirrorCapture,
                                       session: HostViewerModeSession, selection: HostViewerModeSession.Selection,
                                       connection: NWConnection, current: @escaping () -> Bool) {
        guard current(), mirrorWorkspaceHellos[mirror.recipient] === connection,
              mirror.displayUUID == destination.display,
              let scope = publication.mirrorInputScope(for: mirror.recipient, generation: mirror.generation),
              let catalog = mirrorWorkspaces, Self.sameWorkspaceTopology(catalog.displays, destination.topology),
              let spaces = mirrorSpaces, spaces.offer.ids.contains(destination.space) else {
            if current(), session.mirrorFocusNote("The Mac’s workspaces changed. Choose the desktop again.", under: selection) {
                publishPicker(mirror.recipient)
            }
            return
        }
        let authorized = { [weak self, weak connection] in
            guard let self, let connection else { return false }
            return current() && self.connections[mirror.recipient] === connection
                && self.mirrorCapture?.epoch == mirror.epoch && self.captureAllowed() && AXIsProcessTrusted()
                && self.publication.mirrorInputScope(for: mirror.recipient, generation: mirror.generation) == scope
        }
        switchMirrorSpace(.init(gesture: TrackpadGesture.selectSpace, space: destination.space,
                                spaceRevision: spaces.offer.revision), capture: mirror, authorized: authorized)
    }

    private func switchMirrorSpace(_ gesture: TrackpadGesture, capture mirror: MirrorCapture,
                                   authorized: @escaping @MainActor () -> Bool) {
        guard let offer = mirrorSpaces, gesture.spaceRevision == offer.offer.revision,
              let space = gesture.space, offer.offer.ids.contains(space), space != offer.offer.current,
              mirrorSpaceSwitch == nil, !mirrorInputPaused, authorized() else { return }
        mirrorWindowFocus?.task.cancel()
        mirrorWindowFocus = nil
        retireMirrorFieldFocus()
        mirrorInputHeldForSpaces = true
        injector.stopRepeating()
        injector.releaseKeys(of: mirror.recipient, revoked: true)
        republishPickers()
        mirrorSpaceSwitch = Task { @MainActor [weak self] in
            guard let self else { return }
            let selected = await MirrorSpaces.select(space, from: offer.snapshot, authorized: authorized, openOverview: {
                guard case .chord(_, _, let key, let flags) = GestureChords.chord(for: .missionControl, table: self.hotKeyTable()) else { return false }
                self.injector.chord(keyCode: key, flags: flags)
                return true
            }, dismissOverview: { self.injector.chord(keyCode: 53, flags: 0) })
            guard self.mirrorCapture?.epoch == mirror.epoch, !Task.isCancelled else { return }
            self.mirrorSpaceSwitch = nil
            self.refreshMirrorSpaces(on: mirror.display)
            if let session = self.viewerModes[mirror.recipient], let selection = session.selected, authorized() {
                _ = session.mirrorFocusNote(selected ? nil : "The Mac couldn’t switch to that workspace. Try again.", under: selection)
            }
            self.republishPickers()
            if let encoder = self.encoder { self.capture.recoverKeyframe(using: encoder) }
        }
    }

    private func handleMirrorMessage(_ message: StreamMessage, from connection: NWConnection, generation: UUID,
                                     lock: LockGate.Snapshot, foreground: @escaping @Sendable () -> Bool) {
        let id = ObjectIdentifier(connection)
        guard let mirror = mirrorCapture, mirror.recipient == id, mirror.generation == generation else { return }
        let current = { [weak self, weak connection] in
            guard let self, let connection, self.connections[id] === connection, connection.state == .ready,
                  foreground(), self.lockGate.snapshot == lock, lock.reading == .unlocked,
                  !self.revoked.contains(id), self.routes[id]?.encrypted == true,
                  self.routes[id]?.origin.awayFromLocalNetwork == false, self.sessionPaired(id),
                  let grant = self.publication.grant, grant.recipient == id,
                  grant.generation == generation, self.mirrorCapture?.epoch == mirror.epoch,
                  self.viewerModes[id]?.admitsMirror(generation: generation, at: lock.revision) == true,
                  CGDisplayIsOnline(mirror.display) > 0, CGDisplayIsActive(mirror.display) > 0,
                  CGDisplayBounds(mirror.display) == mirror.bounds else { return false }
            return true
        }
        if message.kind == .scopedAudioListen {
            guard current(), message.payload.count <= ScopedAudioListen.maxPayloadBytes,
                  let request = Wire.decode(ScopedAudioListen.self, from: message.payload), request.grant == generation.uuidString.lowercased(),
                  WindowPickerMessage.isLowercaseUUID(request.subscription), let subscription = UUID(uuidString: request.subscription),
                  scopedAudioHellos[id] === connection,
                  publication.setListening(request.listen, generation: generation, subscription: subscription) else { return }
            audioFollow()
            return
        }
        guard let scope = publication.mirrorInputScope(for: id, generation: generation),
              ScopedWindowSwitch.matches(message.payload, scope: scope) else { return }
        let authorized = { [weak self] in
            current() && self?.publication.mirrorInputScope(for: id, generation: generation) == scope && AXIsProcessTrusted()
        }
        guard authorized() else { return }
        if message.kind == .gesture, let gesture = Wire.decode(TrackpadGesture.self, from: message.payload) {
            if gesture.gesture == TrackpadGesture.closeSpaceOverview {
                guard mirrorInputHeldForSpaces, mirrorSpaceSwitch == nil, MirrorSpaces.overviewVisible else { return }
                injector.chord(keyCode: 53, flags: 0)
                return
            }
            guard !mirrorInputPaused else { return }
            let now = CFAbsoluteTimeGetCurrent()
            var recent = (gestureArrivals[id] ?? []).filter { now - $0 < 1 }
            guard recent.count < Self.gesturesPerSecond else { return }
            recent.append(now)
            gestureArrivals[id] = recent
            if gesture.gesture == TrackpadGesture.focusMirrorWindow {
                focusMirrorWindow(gesture, capture: mirror, connection: connection, lock: lock,
                                  foreground: foreground, authorized: authorized)
                return
            }
            if gesture.gesture == TrackpadGesture.selectSpace {
                switchMirrorSpace(gesture, capture: mirror, authorized: authorized)
                return
            }
            if gesture.gesture == TrackpadGesture.selectWorkspace, let session = viewerModes[id] {
                selectMirrorWorkspace(gesture, capture: mirror, session: session, connection: connection,
                                      lock: lock, foreground: foreground, authorized: authorized)
                return
            }
            guard let pointer = CGEvent(source: nil)?.location, mirror.bounds.contains(pointer) else { return }
            if case .chord(_, _, let key, let flags) = gestureChords.resolve(gesture.gesture, table: hotKeyTable()) {
                injector.chord(keyCode: key, flags: flags)
            }
            return
        }
        guard !mirrorInputPaused, message.kind == .input, let event = Wire.decode(InputEvent.self, from: message.payload) else { return }
        if injector.releasesWhatItHolds(event, from: id) {
            injector.apply(event, in: .null, from: id)
            if case .pointer(.leftUp, let x, let y) = event,
               let point = VirtualDesktopMode.globalTarget(x: x, y: y, window: mirror.bounds) {
                // The release always goes through, so a held button never sticks. A tag that does not verify for
                // this connection's control scope gets no hint at all.
                switch ScopedFieldTap.decision(in: message.payload,
                                               expectedScope: mirrorFieldTaps(id, connection) ? scope : nil) {
                case .untagged:
                    refreshMirrorFieldFocus(at: point, capture: mirror, connection: connection, scope: scope,
                                            authorized: authorized)
                case .accepted(let fieldTap):
                    refreshMirrorFieldFocus(at: point, capture: mirror, connection: connection, scope: scope,
                                            fieldTap: fieldTap, authorized: authorized)
                case .reject:
                    break
                }
            }
            return
        }
        let pointerAllowed: (CGPoint) -> Bool = { point in
            authorized() && mirror.bounds.contains(point)
                && mirror.admitsInput(to: Self.frontWindow(at: point)?.pid)
        }
        let keyboardAllowed = {
            guard authorized(), let app = NSWorkspace.shared.frontmostApplication,
                  mirror.admitsInput(to: app.processIdentifier),
                  case .window(let focused)? = WindowSizer.focusedWindow(pid: app.processIdentifier),
                  let frame = WindowSizer.frame(of: focused), frame.intersects(mirror.bounds) else { return false }
            return true
        }
        switch event {
        case .pointer(_, let x, let y), .scroll(let x, let y, _, _), .scrollGesture(_, let x, let y):
            guard let point = VirtualDesktopMode.globalTarget(x: x, y: y, window: mirror.bounds), pointerAllowed(point) else { return }
        case .key, .text:
            guard keyboardAllowed() else { return }
        default:
            return
        }
        injector.apply(event, in: mirror.bounds, from: id, repeatAuthorization: keyboardAllowed, scrollAuthorization: pointerAllowed)
    }

    /// Whether this Mirror recipient negotiated tagged releases on this connection (`ScopedFieldTap.mirrorGeneration`).
    private func mirrorFieldTaps(_ id: ObjectIdentifier, _ connection: NWConnection) -> Bool {
        mirrorFieldTapHellos[id] === connection && mirrorFieldFocusHellos[id] === connection
            && scopedFieldFocusHellos.contains(id)
    }

    /// `fieldTap`: the viewer's verified token for this release, echoed by the text hint that answers it.
    private func refreshMirrorFieldFocus(at point: CGPoint, capture mirror: MirrorCapture,
                                         connection: NWConnection, scope: String, fieldTap: String? = nil,
                                         authorized: @escaping () -> Bool) {
        // The tap's deadline, from when the host handles its release. The `none` for a release over no admitted
        // window carries it to the send point, as the observer's hints carry theirs.
        let deadline = ScopedTapDeadline.forTap()
        let id = mirror.recipient
        guard mirrorFieldFocusHellos[id] === connection, scopedFieldFocusHellos.contains(id),
              authorized(), captureAllowed(), !mirrorInputPaused else { return }
        guard let clicked = Self.frontWindow(at: point),
              mirror.admitsInput(to: clicked.pid),
              let app = NSRunningApplication(processIdentifier: clicked.pid),
              let launched = WindowOwnerLaunch(app: app) else {
            mirrorFocusedKeyboard = nil
            mirrorKeyboardWindow = nil
            mirrorFieldFocusAttempt = nil
            sendMirrorFieldFocus(.none, frame: nil, capture: mirror, connection: connection,
                                 scope: scope, deadline: deadline, dropped: nil, current: authorized)
            return
        }
        let watchedWindow = MirrorKeyboardWindow(epoch: mirror.epoch, scope: scope, window: clicked.id,
                                                 pid: clicked.pid, launched: launched)
        if mirrorKeyboardWindow == watchedWindow, let observer = mirrorFocusedKeyboard {
            observer.refresh(afterTapAt: point, fieldTap: fieldTap)
            return
        }
        mirrorFocusedKeyboard = nil
        mirrorKeyboardWindow = watchedWindow
        let attempt = UUID()
        mirrorFieldFocusAttempt = attempt
        let captureCurrent = { [weak self, weak connection] in
            guard let self, let connection else { return false }
            return authorized() && self.captureAllowed() && !self.mirrorInputPaused
                && self.mirrorFieldFocusAttempt == attempt
                && self.connections[id] === connection && self.mirrorCapture?.epoch == mirror.epoch
                && self.publication.mirrorInputScope(for: id, generation: mirror.generation) == scope
        }
        let current = { captureCurrent() && launched.matches(app) && !app.isHidden && !app.isTerminated }
        ScopedAXActions.enableManualAccessibility(for: app) {
            current() && Self.frontWindow(at: point)?.id == clicked.id
        }
        var provedWindow = ScopedProvedWindow<AXUIElement>()
        let target = { () -> (AXUIElement, CGRect)? in
            guard current(),
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == clicked.pid,
                  let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]],
                  let row = rows.first(where: { ($0[kCGWindowNumber as String] as? UInt32) == clicked.id }),
                  (row[kCGWindowOwnerPID as String] as? pid_t) == clicked.pid,
                  let raw = row[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: raw as CFDictionary),
                  bounds.intersects(mirror.bounds) else { return nil }
            // One validation per sample: every sample runs this check before its reads, and each validation
            // asks the app and the window server again.
            guard let element = provedWindow.current(prove: {
                WindowSizer.mirrorElement(windowID: clicked.id, pid: clicked.pid, bounds: bounds, allowsAction: current)
            }, valid: { element in
                WindowSizer.isFocused(element, pid: clicked.pid)
                    && WindowSizer.mirrorElementIsCurrent(element, windowID: clicked.id, pid: clicked.pid,
                                                          bounds: bounds, allowsAction: current)
            }) else { return nil }
            return (element, mirror.bounds)
        }
        mirrorFocusedKeyboard = ScopedFocusedKeyboard(pid: clicked.pid, scope: scope, target: target,
                                                       requiresTapForFocus: true,
                                                       admits: { $0 == .none ? captureCurrent() : current() }) {
            [weak self] hint, deadline, dropped in
            guard let self else { return }
            self.sendMirrorFieldFocus(hint.state, frame: hint.frame, fieldTap: hint.fieldTap, capture: mirror,
                                      connection: connection, scope: scope, deadline: deadline, dropped: dropped,
                                      current: captureCurrent)
        }
        mirrorFocusedKeyboard?.refresh(afterTapAt: point, fieldTap: fieldTap)
    }

    private func retireMirrorFieldFocus() {
        guard mirrorFocusedKeyboard != nil else { return }
        mirrorFocusedKeyboard = nil
        mirrorKeyboardWindow = nil
        mirrorFieldFocusAttempt = nil
        guard let mirror = mirrorCapture, let connection = connections[mirror.recipient],
              let scope = publication.mirrorInputScope(for: mirror.recipient, generation: mirror.generation) else { return }
        sendMirrorFieldFocus(.none, frame: nil, capture: mirror, connection: connection, scope: scope,
                             deadline: nil, dropped: nil) {
            self.mirrorCapture?.epoch == mirror.epoch && self.connections[mirror.recipient] === connection
        }
    }

    /// `deadline`: the Mirror tap's deadline the hint answers (`ScopedTapDeadline`), checked again at the send point,
    /// or nil for a hint no tap waits for. `dropped`: runs on the network queue if the send point drops the hint
    /// because that deadline has passed.
    /// `fieldTap`: the echo for a text hint, sent only to a recipient that negotiated tagged releases.
    private func sendMirrorFieldFocus(_ state: ScopedFieldFocus.State, frame: ScopedFieldFocus.Frame?,
                                      fieldTap: String? = nil,
                                      capture mirror: MirrorCapture, connection: NWConnection, scope: String,
                                      deadline: TimeInterval?, dropped: (@Sendable () -> Void)?, current: () -> Bool) {
        guard current(), !mirrorInputPaused,
              mirrorFieldFocusHellos[mirror.recipient] === connection,
              publication.mirrorInputScope(for: mirror.recipient, generation: mirror.generation) == scope else { return }
        mirrorFieldFocusSequence += 1
        let echo = state == .text && mirrorFieldTaps(mirror.recipient, connection) ? fieldTap : nil
        let hint = ScopedFieldFocus(scope: scope, seq: mirrorFieldFocusSequence, state: state, frame: frame,
                                    fieldTap: echo)
        let message = StreamMessage(kind: .scopedFieldFocus, timestamp: Date().timeIntervalSince1970,
                                    isKeyframe: false, payload: Wire.encode(hint))
        server.sendScoped(message, to: connection, generation: mirror.generation, deadline: deadline, dropped: dropped)
    }

    private func focusMirrorWindow(_ gesture: TrackpadGesture, capture mirror: MirrorCapture,
                                   connection: NWConnection, lock: LockGate.Snapshot,
                                   foreground: @escaping @Sendable () -> Bool,
                                   authorized: @escaping () -> Bool) {
        guard authorized(), captureAllowed(), let offer = gesture.pickerOffer, let choice = gesture.pickerChoice,
              let offerID = UUID(uuidString: offer), let session = viewerModes[mirror.recipient],
              let selection = session.selected, let key = routes[mirror.recipient]?.fingerprint,
              let source = pickerBroker.mirrorFocusSource(offer: offer, choice: choice, for: mirror.recipient,
                                                          key: key, now: pickerNow),
              mirror.admitsInput(to: source.pid) else { return }
        mirrorWindowFocus?.task.cancel()
        retireMirrorFieldFocus()
        let attempt = UUID(), deadline = pickerNow + 5
        let current = { [weak self] in
            guard let self else { return false }
            guard !Task.isCancelled, self.mirrorWindowFocus?.id == attempt, self.pickerNow < deadline,
                  !self.mirrorInputPaused, authorized(), self.captureAllowed(),
                  self.pickerBroker.canPreview(offerID, for: mirror.recipient, key: key, now: self.pickerNow),
                  let windows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements],
                                                          kCGNullWindowID) as? [[String: Any]] else { return false }
            return Self.mirrorFocusBounds(source, capture: mirror, windows: windows) != nil
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if self.mirrorWindowFocus?.id == attempt { self.mirrorWindowFocus = nil } }
            @MainActor func report(_ note: String?) {
                guard !Task.isCancelled, authorized(), session.mirrorFocusNote(note, under: selection) else { return }
                self.publishPicker(mirror.recipient)
            }
            guard current() else {
                Stats.shared.bump("mirror.focus.stale")
                report("That window or its preview is no longer available.")
                return
            }
            report(nil)
            // Ordinary on-screen windows use CG and AX directly. Restoring a retained exact window
            // reuses the picker's owner and original-window-ID checks.
            if source.kind != .window {
                let (restored, failure) = await self.resolvePick(source, budget: nil, agentApp: false,
                                                                wanted: current, exactViewerPick: true)
                guard current() else {
                    report("That window could not be brought to the desktop in time.")
                    return
                }
                guard restored != nil else {
                    report(failure?.note ?? "That window could not be brought to the desktop.")
                    return
                }
            }
            let liveBounds = { () -> CGRect? in
                guard current(),
                      let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                           kCGNullWindowID) as? [[String: Any]] else { return nil }
                return Self.mirrorFocusBounds(source, capture: mirror, windows: rows)
            }
            guard let bounds = liveBounds(),
                  let target = Self.mirrorFocusDisplay(for: bounds, capture: mirror) else {
                Stats.shared.bump("mirror.focus.display")
                if current() { report("That window is no longer available on a shared display.") }
                return
            }
            guard let element = WindowSizer.mirrorElement(windowID: source.windowID, pid: source.pid,
                                                          bounds: bounds, allowsAction: { liveBounds() == bounds }),
                  liveBounds() == bounds else {
                Stats.shared.bump("mirror.focus.ax")
                if current() { report("AppShare couldn’t match this window for control. Try it again.") }
                return
            }
            self.injector.stopRepeating()
            self.injector.releaseKeys(of: mirror.recipient, revoked: true)
            WindowSizer.makeKey(element, allowsAction: { liveBounds() == bounds })
            guard liveBounds() == bounds, self.activate(pid: source.pid), liveBounds() == bounds else {
                if current() { report("That window could not be brought to the desktop.") }
                return
            }
            guard WindowSizer.raise(element) || WindowSizer.isFocused(element, pid: source.pid), liveBounds() == bounds else {
                if current() { report("That window could not be brought to the desktop.") }
                return
            }
            WindowSizer.makeKey(element, allowsAction: { liveBounds() == bounds })
            let focusedUntil = min(deadline, self.pickerNow + 0.75)
            while current(), liveBounds() == bounds, !WindowSizer.isFocused(element, pid: source.pid),
                  self.pickerNow < focusedUntil {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard current() else { return }
            guard WindowSizer.isFocused(element, pid: source.pid), liveBounds() == bounds else {
                if current() { report("That window could not be brought to the desktop.") }
                return
            }
            report(nil)
            if target.uuid != mirror.displayUUID,
               let state = self.scopedList(share: nil, for: mirror.recipient, at: lock).viewerModes,
               current() {
                // The normal Mirror request retires the previous scope and requires a new picture.
                self.requestViewerMode(.init(generation: state.generation, mode: .mirror,
                                             display: target.uuid, control: true),
                                       session: session, connection: connection, lock: lock, foreground: foreground)
            } else if let encoder = self.encoder {
                self.capture.recoverKeyframe(using: encoder)
            }
        }
        mirrorWindowFocus = (attempt, task)
    }

    private static func mirrorFocusBounds(_ source: WindowPickerBroker.Source, capture mirror: MirrorCapture,
                                          windows: [[String: Any]],
                                          displays: [(id: UInt32, uuid: String, bounds: CGRect)]? = nil) -> CGRect? {
        guard source.isExactWindow, mirror.admitsInput(to: source.pid),
              let owner = application(matching: source), !owner.isHidden, !owner.isTerminated,
              let row = windows.first(where: { ($0[kCGWindowNumber as String] as? UInt32) == source.windowID }),
              (row[kCGWindowOwnerPID as String] as? pid_t) == source.pid,
              (row[kCGWindowLayer as String] as? Int) == 0,
              (row[kCGWindowName as String] as? String ?? "") == source.title,
              let raw = row[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: raw as CFDictionary),
              !frame.isEmpty, mirrorFocusDisplay(for: frame, capture: mirror, displays: displays) != nil else { return nil }
        // Restoring a retained window finds its AX element by title. A second CG surface with
        // that owner and title can belong to a replacement for the original ordered-out window.
        if source.kind != .window, windows.contains(where: { candidate in
            (candidate[kCGWindowNumber as String] as? UInt32) != source.windowID
                && (candidate[kCGWindowOwnerPID as String] as? pid_t) == source.pid
                && (candidate[kCGWindowLayer as String] as? Int) == 0
                && (candidate[kCGWindowName as String] as? String) == source.title
        }) {
            return nil
        }
        return frame
    }

    private static func mirrorFocusDisplays(_ mirror: MirrorCapture) -> [(id: UInt32, uuid: String, bounds: CGRect)] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0, count <= 64 else { return [] }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return [] }
        return displays.prefix(Int(count)).compactMap { id in
            guard let uuid = WindowCatalog.displayUUID(id)?.lowercased(),
                  mirror.displays.contains(where: { $0.id == uuid }) else { return nil }
            return (id, uuid, CGDisplayBounds(id))
        }
    }

    private static func mirrorFocusDisplay(for frame: CGRect, capture mirror: MirrorCapture,
                                           displays: [(id: UInt32, uuid: String, bounds: CGRect)]? = nil) -> (id: UInt32, uuid: String)? {
        let candidates = (displays ?? mirrorFocusDisplays(mirror)).compactMap { display -> (UInt32, String, CGFloat)? in
            let overlap = frame.intersection(display.bounds)
            guard !overlap.isNull, !overlap.isEmpty else { return nil }
            return (display.id, display.uuid, overlap.width * overlap.height)
        }
        let target = candidates.max { first, second in
            if first.2 != second.2 { return first.2 < second.2 }
            if first.0 == mirror.display { return false }
            if second.0 == mirror.display { return true }
            return first.0 > second.0
        }
        return target.map { ($0.0, $0.1) }
    }

    /// The key this session's list has a picker for: none without Sill.app's policy, while locked, for a
    /// session that is not paired and pinned, and for every peer but the one that can act: while another
    /// device's share is live, a manual grant is under way, or another key has a pick in flight or a handoff.
    /// The live recipient keeps its picker to change window. Pairing is the authorization: nothing is asked at
    /// the Mac (Alex, 2026-11-21).
    private func pickerKey(for id: ObjectIdentifier) -> Data? {
        guard viewerModeOwner == nil || viewerModeOwner == id else { return nil }
        if let modes = viewerModes[id] {
            switch modes.activeMode {
            case .windows: break
            case .mirror:
                guard let mirror = mirrorCapture, mirror.recipient == id, publication.grant?.generation == mirror.generation else { return nil }
            default: return nil
            }
        }
        let key = routes[id]?.fingerprint
        guard WindowPickerGate.offers(scopedMode: scopedWindowMode, policy: windowPickerPolicy != nil,
                                      unlocked: lockReading == .unlocked, shuttingDown: shuttingDown,
                                      revoked: revoked.contains(id), key: key, paired: sessionPaired(id),
                                      otherRecipientLive: (scopedShare.map { $0.publication.recipient != id } ?? false)
                                          || VirtualDesktopMode.pickerReserved(liveOwner: virtualDesktopHost.grantLive ? virtualDesktopHost.session?.owner : nil,
                                                                               connectionOwner: virtualDesktopOwners[id]),
                                      manualGrant: manualGrantsInFlight > 0,
                                      reservedByOther: key.map { pickerBroker.reserved(against: $0) } ?? true),
              let key else { return nil }
        return key
    }

    /// This session's picker as its list says it, omitted exactly when `pickerKey` is nil.
    private func pickerState(for id: ObjectIdentifier) -> WindowPickerState? {
        guard let key = pickerKey(for: id) else { return nil }
        var state = pickerBroker.state(for: id, key: key)
        state.icons = WindowPickerIcon.version
        let gallery = viewerModes[id]?.activeMode == .mirror
        if gallery {
            state.mirrorFocus = WindowPickerState.mirrorFocusVersion
            if let mirror = mirrorCapture, let offer = state.offer, let choices = state.choices {
                let rows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements],
                                                      kCGNullWindowID) as? [[String: Any]] ?? []
                let displays = Self.mirrorFocusDisplays(mirror)
                state.choices = choices.map { choice in
                    var choice = choice
                    choice.mirrorFocusable = false
                    guard let source = pickerBroker.mirrorFocusSource(offer: offer, choice: choice.id,
                                                                      for: id, key: key, now: pickerNow),
                          Self.mirrorFocusBounds(source, capture: mirror, windows: rows, displays: displays) != nil else { return choice }
                    switch source.kind {
                    case .window:
                        choice.mirrorFocusable = rows.first(where: {
                            ($0[kCGWindowNumber as String] as? UInt32) == source.windowID
                        })?[kCGWindowIsOnscreen as String] as? Bool == true
                    case .minimized, .offscreen:
                        // The offer already proved this exact retained window. AX is checked again
                        // on the explicit tap, rather than blocking every catalog publication.
                        choice.mirrorFocusable = true
                    case .app, .closedApp, .installedApp: break
                    }
                    return choice
                }
            }
        }
        if !gallery { state.reopenLast = WindowPickerState.reopenLastVersion }
        if !synthetic {
            if !gallery { state.allApps = WindowPickerState.allAppsVersion }
            if viewerModes[id] == nil || viewerModes[id]?.activeMode == .mirror
                || viewerModes[id]?.activeMode == .windows {
                state.previews = WindowPickerState.previewsVersion
                state.windowPreviews = WindowPickerState.windowPreviewsVersion
                state.offscreenPreviews = WindowPickerState.offscreenPreviewsVersion
            }
        }
        if viewerModes[id] == nil {
            state.choices = virtualDesktopChoices(state.choices, for: id, connection: connections[id])
        }
        return state
    }

    package func restoreLastSharedApps(_ data: Data?) {
        guard let remote, let identity = remote.identity else { return }
        let changed = lastSharedApps.restore(
            data,
            macID: identity.macID,
            pairedAtByFingerprint: remote.pairedAtByFingerprint,
            ownBundleID: Bundle.main.bundleIdentifier,
            verify: { identity.verifyRecord($0, signature: $1) }
        )
        if changed { persistLastSharedApps() }
    }

    private func persistLastSharedApps() {
        guard let data = lastSharedApps.encodedSnapshot() else { return }
        onLastSharedAppsChanged?(data)
    }

    private func pairingInvalidated(_ key: Data) {
        for id in macTerminalPairings.keys.filter({ macTerminalPairings[$0]?.fingerprint == key }) {
            resetViewerMode(id)
            if viewerModes[id] != nil, scopedShare?.publication.recipient == id {
                stopScopedShare(reason: "recipient.revoked", windowSwitch: false)
            }
            macTerminal.stop(id, reason: .unavailable)
            macTerminalPairings[id] = nil
            macTerminalHellos[id] = nil
        }
        macTerminal.revoke(key, host: remote?.identity?.fingerprint)
        refreshFilesConsent(for: key)
        if lastSharedApps.remove(deviceKey: key) { persistLastSharedApps() }
        revokePickerKeys([key])
        let fingerprint = Base64URL.encode(key)
        if virtualDesktopApproval.recipient == fingerprint {
            let cleared = VirtualDesktopMode.Approval(retention: virtualDesktopApproval.retention)
            virtualDesktopApproval = cleared
            onVirtualDesktopApprovalChange?(cleared)
            stopVirtualDesktop(reason: .revoke)
        }
    }

    private func noteConfirmedScopedShare(_ share: ScopedWindowShare) {
        guard scopedWindowMode, !synthetic, !shuttingDown, lockReading == .unlocked,
              let remote else { return }
        let id = share.publication.recipient
        guard sessionPaired(id), !revoked.contains(id),
              let key = routes[id]?.fingerprint,
              let paired = remote.pairedDevice(for: key) else { return }
        guard let identity = remote.identity else {
            if lastSharedApps.remove(deviceKey: key) { persistLastSharedApps() }
            return
        }
        let bundleID = share.info.bundleID
        let bundlePath: String?
        if share.process.bundleIdentifier == bundleID,
           let rawPath = share.process.bundleURL?.resolvingSymlinksInPath().path {
            bundlePath = Self.verifyClosedAppBundle(bundleID: bundleID, bundlePath: rawPath)?.url.path
        } else {
            bundlePath = nil
        }
        let previousCount = lastSharedApps.count
        let record = lastSharedApps.recordConfirmedShare(
            deviceKey: key,
            pairedAt: paired.pairedAt,
            macID: identity.macID,
            bundleID: bundleID,
            bundlePath: bundlePath,
            ownBundleID: Bundle.main.bundleIdentifier,
            confirmedAt: Date().timeIntervalSince1970,
            sign: { identity.signRecord($0) }
        )
        if record != nil || lastSharedApps.count != previousCount {
            persistLastSharedApps()
        }
    }

    private func verifiedLastSharedApp(for key: Data) -> LastSharedAppRecord? {
        guard let remote, let identity = remote.identity else { return nil }
        return lastSharedApps.verifiedRecord(
            for: key,
            macID: identity.macID,
            pairedAtByFingerprint: remote.pairedAtByFingerprint,
            ownBundleID: Bundle.main.bundleIdentifier,
            verify: { identity.verifyRecord($0, signature: $1) }
        )
    }

    private func publishPicker(_ id: ObjectIdentifier) {
        guard let connection = connections[id], !revoked.contains(id) else { return }
        if let generation = virtualDesktopGrant, virtualDesktopOwned(by: id),
           publication.grant?.verifiedSurface == true, publication.grant?.recipient == id,
           connections[id] === connection {
            sendVirtualDesktopCatalog(to: connection, generation: generation)
            return
        }
        if publishedScopedShare?.publication.recipient == id { sendScopedCatalog() }
        else { sendScopedList(to: connection) }
    }

    private func republishPickers() {
        guard scopedWindowMode else { return }
        for id in connections.keys { publishPicker(id) }
    }

    /// After every change of the broker: the server's live offers first (so a list queued with a voided offer's
    /// titles goes nowhere), then every session's list, since the slot's holder decides what the others see.
    private func pickerChanged() {
        publication.setOffers(pickerBroker.liveOffers)
        republishPickers()
        armPickerTick()
    }

    /// Stop, lock, sleep, quit or a manual grant: every lookup, list and grant under way ends before it
    /// publishes, and nothing resumes until a device asks again. A lock resets the chooser for the next unlock.
    private func cancelPicker(resetForLock: Bool = false) {
        grantEpoch &+= 1
        pickTasks.values.forEach { $0.task.cancel() }
        pickTasks = [:]
        pickerPreviewInterests.withLock { $0.removeAll() }
        pickerHandoffRoute = nil
        if resetForLock { pickerBroker = WindowPickerBroker() }
        else { pickerBroker.cancelAll(now: pickerNow) }
        cancelMacDock()
        endHeldMicrophoneRoute()
        pickerChanged()
    }

    private func forgetPicker(_ id: ObjectIdentifier) {
        pickerPreviewInterests.withLock { $0[id] = nil }
        pickerBroker.forget(id)
        macDockOffers.forget(id)
        macDockReads.removeValue(forKey: id)?.cancel()
        pickerChanged()
    }

    /// Keys cut off (pairing removed, route disabled or revoked): their list, pick and handoff end, whether or
    /// not a session of theirs is connected.
    private func revokePickerKeys(_ keys: Set<Data>) {
        guard !keys.isEmpty else { return }
        for key in keys {
            pickTasks[key]?.task.cancel()
            pickTasks[key] = nil
            pickerBroker.revoke(key: key)
            macDockOffers.revoke(key: key)
            if pickerHandoffRoute?.key == key { pickerHandoffRoute = nil }
        }
        endHeldMicrophoneRoute()
        pickerChanged()
    }

    /// A key with anything here that is no longer on the trust list loses it (a removal seen in the snapshot).
    private func prunePickerTrust() {
        let trusted = Set(status.snapshot.remote?.paired.compactMap { Base64URL.decode($0.id) } ?? [])
        revokePickerKeys(pickerBroker.keys.subtracting(trusted))
        if let remote, let identity = remote.identity,
           lastSharedApps.prune(pairedAtByFingerprint: remote.pairedAtByFingerprint,
                                macID: identity.macID,
                                ownBundleID: Bundle.main.bundleIdentifier,
                                verify: { identity.verifyRecord($0, signature: $1) }) {
            persistLastSharedApps()
        }
    }

    /// With no share, the default input goes back at once unless the recipient's own switch still holds it: its
    /// handoff still held, or the pick its next session claimed still current. Stop, lock, sleep and quit void
    /// both (cancelPicker), a removal its key's (revokePickerKeys); another device's removal leaves it alone.
    private func endHeldMicrophoneRoute() {
        guard scopedShare == nil else { return }
        if let hold = microphoneRouteHold,
           hold.claim.map({ pickerBroker.isCurrent($0) }) ?? (pickerBroker.handoffKey == hold.key) { return }
        endMicrophoneRoute()
    }

    /// Where a handoff may be claimed: the same door and origin (and cable, at home) as the session that left.
    private static func handoffRoute(_ route: ClientRoute) -> String {
        switch route {
        case .home(let origin, let peer): return "home|\(origin.rawValue)|\(peer?.cableDevice ?? "")"
        case .remote(let origin, let label, _, _): return "remote|\(origin.rawValue)|\(label)"
        case .tailscale(let ingress, _, _): return "tailscale|\(ingress.uuidString)"
        }
    }

    private func armPickerTick() {
        guard pickerTick == nil, !pickerBroker.isIdle else { return }
        pickerTick = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                let changed = self.pickerBroker.expire(now: self.pickerNow)
                self.prunePickerTrust()
                if changed {
                    if self.microphoneRouteHold != nil { self.endHeldMicrophoneRoute() }
                    self.publication.setOffers(self.pickerBroker.liveOffers)
                    self.republishPickers()
                }
                if self.pickerBroker.isIdle { self.pickerTick = nil; return }
            }
        }
    }

    /// Runs a pick's grant as the key's one tracked task, which Stop, lock and revocation cancel.
    private func startPick(_ ticket: WindowPickerBroker.Ticket, liveConnection: NWConnection? = nil, _ work: @escaping @MainActor () async -> Void) {
        pickTasks[ticket.key]?.task.cancel()
        let task = Task { @MainActor [weak self] in
            await work()
            if self?.pickTasks[ticket.key]?.ticket == ticket.id { self?.pickTasks[ticket.key] = nil }
        }
        pickTasks[ticket.key] = (ticket.id, task, liveConnection)
    }

    /// The same live, paired, pinned session on the same key, on an unlocked Mac that is not quitting.
    private func pickerSessionCurrent(_ id: ObjectIdentifier, _ connection: NWConnection, key: Data) -> Bool {
        connections[id] === connection && connection.state == .ready && !revoked.contains(id)
            && routes[id]?.fingerprint == key && sessionPaired(id) && lockReading == .unlocked && !shuttingDown
    }

    /// What a device's pick may do, from the Mac's stored settings when it is granted (never asked per pick):
    /// pointer and keyboard in that exact window (Accessibility where the Mac allows it; terminal input only for
    /// an iTerm2 window, `grantPicked`), the clipboard under Share clipboard, the device's microphone under Use
    /// device microphones, the Mac's default input only under its own opt-in, and the app's sound only to a
    /// session that plays it, under Send Audio, after it listens (kind 204).
    private func pickerControls() -> WindowPickerControls {
        // Standing consent comes from Settings. Check the receiver's current readiness at the actual grant.
        let microphone = target.deviceMicrophone
        return WindowPickerControls(pointer: true, terminal: true, clipboard: target.shareClipboard, microphone: microphone,
                                    defaultInput: microphone && (windowPickerPolicy?.routeDefaultInput ?? false),
                                    appAudio: target.sendAudio)
    }

    private func handlePicker(_ message: StreamMessage, from connection: NWConnection,
                              foreground: (@Sendable () -> Bool)?) {
        let id = ObjectIdentifier(connection)
        guard scopedShare?.switchingSibling != true,
              pickerKey(for: id) != nil, let route = routes[id], let key = route.fingerprint,
              let request = WindowPickerMessage.parse(message.payload) else { return }
        if let modes = viewerModes[id] {
            guard let selection = modes.selected, modes.permitsPicker(request.action, under: selection), foreground?() == true else { return }
        }
        switch request.action {
        case .request:
            let modes = viewerModes[id]
            let selection = modes?.selected
            let gallery = modes?.activeMode == .mirror
            let includesIcons = request.icons == true
            let includesReopenLast = !gallery && request.offer == nil && request.reopenLast == true
            let includesAllApps = request.allApps == true
            guard !includesAllApps || (!synthetic && !gallery) else { return }
            let outcome = pickerBroker.request(from: id, key: key, page: Int(request.page ?? 0), offer: request.offer,
                                               includesIcons: includesIcons, includesReopenLast: includesReopenLast,
                                               includesAllApps: includesAllApps, query: request.query, now: pickerNow)
            if outcome != .ignored, backgroundHold?.fingerprint == key {
                cancelBackgroundHold()
            }
            switch outcome {
            case .ignored:
                return
            case .paged:
                pickerChanged()
            case .lookup(let lookup):
                let windowCards = modes?.activeMode == .windows
                let wantsPreviews = (modes == nil || gallery || windowCards) && request.previews == true && !includesAllApps && !synthetic && foreground?() == true
                pickerPreviewInterests.withLock { $0[id] = wantsPreviews ? lookup : nil }
                pickerChanged()   // `pending` for the moment the catalog takes
                let epoch = grantEpoch
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    @MainActor func wanted() -> Bool {
                        self.grantEpoch == epoch && modes?.selected == selection && (modes == nil || foreground?() == true)
                            && self.pickerSessionCurrent(id, connection, key: key)
                            && self.pickerKey(for: id) != nil
                            && self.pickerBroker.isLookingUp(lookup, for: id, key: key, now: self.pickerNow)
                    }
                    let (sources, closedAppIcon) = await self.pickerCatalog(
                        for: key, includesReopenLast: includesReopenLast && !includesAllApps,
                        includesIcons: includesIcons, wanted: wanted)
                    guard wanted() else { return }
                    let listed = includesAllApps ? await self.appPickerIncludingInstalled(sources) : (gallery ? sources.filter(\.isExactWindow) : sources)
                    guard wanted() else { return }
                    let icons = includesIcons ? Self.pickerIcons(for: listed) : (pids: [:], bundles: [:])
                    let installedIcons = includesAllApps && includesIcons ? await Task.detached(priority: .utility) {
                        Self.installedPickerIcons(for: listed)
                    }.value : [:]
                    guard wanted(),
                          self.pickerBroker.fill(lookup, sources: listed, iconsByPID: icons.pids,
                                                 iconsByBundle: icons.bundles,
                                                 closedAppIcon: includesIcons ? closedAppIcon : nil,
                                                 installedIcons: installedIcons,
                                                 now: self.pickerNow) != nil else { return }
                    self.pickerChanged()
                    if self.pickerPreviewInterests.withLock({ $0[id] == lookup }), let foreground {
                        await self.sendPickerPreviews(id: id, key: key, connection: connection,
                                                      lookup: lookup, perWindow: request.windowPreviews == true,
                                                      offscreen: request.offscreenPreviews == true, foreground: foreground)
                    }
                }
            }
        case .cancelPreviews:
            pickerPreviewInterests.withLock { $0[id] = nil }
        case .choose:
            guard let offer = request.offer, let choice = request.id else { return }
            let outcome = pickerBroker.choose(offer: offer, id: choice, from: id, key: key, now: pickerNow)
            guard outcome != .ignored else { Stats.shared.bump("picker.chooseIgnored"); return }
            guard case .grant(let source, let ticket) = outcome else {
                print("Choose App: rejected an expired or invalid selection.")
                pickerChanged()   // a stale choose: `denied`
                return
            }
            if let modes = viewerModes[id] {
                guard let foreground, let selection = modes.selected, selection.mode == .windows, viewerModeOwner == id else {
                    _ = pickerBroker.fail(ticket, now: pickerNow)
                    pickerChanged()
                    return
                }
                if scopedShare?.connection === connection {
                    stopScopedShare(reason: "viewer.windowChoice", windowSwitch: false, keepConnection: true)
                }
                pickerChanged()
                startPick(ticket, liveConnection: connection) { [weak self] in
                    _ = await self?.grantPicked(source, ticket: ticket, to: connection,
                        foreground: { foreground() && modes.selected == selection })
                }
                return
            }
            let desktop = virtualDesktopHost.decide(virtualDesktopRequest(bundleID: source.bundleID, connection: connection))
            guard desktop == .scoped || foreground?() == true else {
                _ = pickerBroker.fail(ticket, note: "Choose again while the viewer is open.", now: pickerNow)
                pickerChanged()
                return
            }
            if backgroundHold?.fingerprint == key {
                cancelBackgroundHold()
            }
            print("Choose App: selection accepted.")
            pickerChanged()       // the offer is spent: its titles go nowhere from here on
            if desktop != .scoped {
                startPick(ticket) { [weak self] in
                    guard let self else { return }
                    switch await self.consumeVirtualDesktop(source, connection: connection, ticket: ticket,
                                                            foreground: foreground) {
                    case .granted:
                        self.pickerBroker.finish(ticket)
                    case .inherited:
                        return
                    case .denied(let note):
                        if self.pickerBroker.fail(ticket, note: note, now: self.pickerNow) {
                            print("Choose App: Virtual Desktop refused the selection. \(note)")
                        }
                    case .scoped:
                        if self.pickerBroker.fail(ticket, note: "That app stays a one-window share. Choose it again.", now: self.pickerNow) {
                            print("Choose App: Virtual Desktop was no longer required.")
                        }
                    }
                    self.pickerChanged()
                }
                return
            }
            if let share = scopedShare, share.publication.recipient == id, share.connection === connection {
                // A change of window: shown and checked eligible first, then the old socket is retired and the
                // exact window waits for this same pinned device's next session over the same route, once.
                startPick(ticket) { [weak self, weak share] in
                    guard let self, let share, let expires = self.pickerBroker.deadline(for: ticket) else { return }
                    let stillOn: () -> Bool = { [weak self, weak share] in
                        guard let self, let share else { return false }
                        return !Task.isCancelled && self.pickerBroker.canPublish(ticket, now: self.pickerNow) && self.scopedShare === share
                            && self.pickerSessionCurrent(id, connection, key: key)
                    }
                    var holdingITermFit = false
                    defer {
                        if holdingITermFit, self.scopedShare === share {
                            share.refitting = false
                            self.refitScopedShare(share)
                        }
                    }
                    let agentApp = Self.pickerAgentApp(source)
                    let budget = Self.genericRevealBudget(source, expires: expires, switchingWindow: true)
                    let beforeReveal: (TimeInterval) async -> Bool = { deadline in
                        guard share.process.bundleIdentifier == ITermAutomation.bundleIdentifier,
                              let element = share.fitElement else { return stillOn() }
                        // Let an existing fit settle. Keep later viewports from borrowing the style
                        // again while the selected app is being revealed.
                        while share.refitting && stillOn() && self.pickerNow + 0.055 < deadline {
                            try? await Task.sleep(for: .milliseconds(55))
                        }
                        guard stillOn(), !share.refitting, self.pickerNow < deadline else { return false }
                        share.actions?.releaseWheel(why: "refit")
                        share.refitting = true
                        holdingITermFit = true
                        guard share.iTermFitFrame != nil else { return true }
                        // Once a style press starts, bind its confirmed geometry even if the pick
                        // is superseded. Refitting itself still belongs to this exact live share.
                        let restore = Task { @MainActor in
                            guard stillOn(), self.pickerNow < deadline else { return false }
                            return await self.refitOnce(share, element: element, restoreForReveal: true)
                        }
                        return await restore.value && share.iTermFitFrame == nil && stillOn()
                    }
                    let (picked, failure): (ScopedWindowChoice?, AgentAppReveal.Failure?)
                    if let bundlePath = source.launchPath {
                        (picked, failure) = await self.resolveClosedAppPick(
                            source, bundlePath: bundlePath, key: key, expires: expires,
                            switchingWindow: true, wanted: stillOn, beforeReveal: beforeReveal)
                    } else {
                        (picked, failure) = await self.resolvePick(
                            source, budget: budget, agentApp: agentApp, wanted: stillOn, beforeReveal: beforeReveal)
                    }
                    guard let picked, stillOn(),
                          self.pickerBroker.hold(ticket, source: Self.exactSource(picked, app: source.app),
                                                 route: Self.handoffRoute(route), now: self.pickerNow,
                                                 revealedWindow: (budget != nil || source.isClosedApp) ? picked.info : nil) else {
                        let now = self.pickerNow
                        let reason = now >= expires ? AgentAppReveal.Failure(WindowPickerBroker.timeoutNote, .timeout) : failure
                        if self.pickerBroker.fail(ticket, note: reason?.note, now: now) {
                            print(AgentAppReveal.failureLine("window switch", failure: reason))
                        }
                        self.pickerChanged()
                        return
                    }
                    self.pickerHandoffRoute = (key, route, nil)
                    self.stopScopedShare(reason: "picker.handoff", windowSwitch: true)
                    self.markRevoked(id)
                    self.pickerChanged()
                }
            } else if scopedShare == nil {
                startPick(ticket) { [weak self] in
                    _ = await self?.grantPicked(source, ticket: ticket, to: connection, foreground: foreground)
                }
            } else {
                pickerBroker.fail(ticket, now: pickerNow)
                pickerChanged()
            }
        }
    }

    private func sendPickerPreviews(id: ObjectIdentifier, key: Data, connection: NWConnection,
                                    lookup: UUID, perWindow: Bool, offscreen: Bool,
                                    foreground: @escaping @Sendable () -> Bool) async {
        guard let offer = pickerBroker.liveOffers[id] else { return }
        let lock = lockGate.snapshot
        // The socket queue also checks this lookup, so a queued JPEG cannot outlive Cancel.
        let interested: @Sendable () -> Bool = { [pickerPreviewInterests] in
            foreground() && pickerPreviewInterests.withLock { $0[id] == lookup }
        }
        func current() -> Bool {
            !Task.isCancelled && interested() &&
                (viewerModes[id] == nil || viewerModes[id]?.activeMode == .mirror
                    || viewerModes[id]?.activeMode == .windows) &&
                lockGate.snapshot == lock && pickerSessionCurrent(id, connection, key: key) &&
                pickerKey(for: id) != nil && pickerBroker.canPreview(offer, for: id, key: key, now: pickerNow)
        }
        guard current(), captureAllowed() else { return }
        let choices = pickerBroker.previewSources(for: id, key: key, offerID: offer, now: pickerNow,
                                                  perWindow: perWindow, offscreen: offscreen)
        guard !choices.isEmpty else { return }
        let (content, _) = await lookupPickerContent(timeout: CaptureAccessGate.probeTimeout, wanted: current)
        guard let content, current() else { return }
        let displays = content.displays.map(\.frame)
        var remaining = PickerPreview.maxOfferBytes
        var attempted = 0
        var queued = 0
        defer {
            print("Window previews: \(choices.count) eligible, \(attempted) requested, \(queued) queued.")
        }
        for choice in choices {
            guard current(), captureAllowed() else { return }
            while WindowCatalog.pickerCaptureSaturated {
                try? await Task.sleep(for: .milliseconds(60))
                guard current(), captureAllowed() else { return }
            }
            let source = choice.source
            let wasOnScreen = source.kind == .window
            func windowIsOpen() -> Bool {
                wasOnScreen || ScopedReveal.uniqueWindowStates(pid: source.pid)[source.title] == (source.kind == .minimized)
            }
            guard let owner = Self.application(matching: source), !owner.isHidden,
                  let window = Self.exactPickerWindow(in: content.windows, id: source.windowID, pid: source.pid,
                                                      title: source.title, requireOnScreen: wasOnScreen),
                  source.ownsProcess(bundle: window.owningApplication?.bundleIdentifier),
                  !wasOnScreen || CatalogWindows.pickerVisible(window.frame, onScreen: window.isOnScreen, displays: displays),
                  source.kind != .offscreen || CatalogWindows.pickerIntersectsDisplay(window.frame, displays: displays),
                  windowIsOpen(), current(), captureAllowed() else { continue }
            attempted += 1
            guard let jpeg = await WindowCatalog.thumbnailJPEG(for: window, fitting: CGSize(width: 160, height: 104),
                                                               rejectBlank: !wasOnScreen, timeout: 0.75),
                  current(), windowIsOpen(), current(), captureAllowed(),
                  Self.application(matching: source)?.isHidden == false,
                  let payload = PickerPreview.encode(offer: offer, choice: choice.id, jpeg: jpeg) else { continue }
            guard payload.count <= remaining else { continue }
            remaining -= payload.count
            queued += 1
            server.sendScoped(StreamMessage(kind: .pickerPreview, timestamp: Date().timeIntervalSince1970,
                                            isKeyframe: false, payload: payload), to: connection,
                              generation: nil, offer: offer, listLock: lock, viewerForeground: interested)
        }
    }

    /// A window the pick resolved to, as the handoff's exact source.
    private static func exactSource(_ choice: ScopedWindowChoice, app: String) -> WindowPickerBroker.Source {
        .init(windowID: choice.id, pid: choice.owner.processIdentifier, launched: choice.launched, app: app,
              title: choice.info.title, bundleID: choice.info.bundleID)
    }

    /// A live answer for a device request, independent of the local catalog's last successful refresh.
    private func lookupPickerContent(timeout: TimeInterval, wanted: @MainActor () -> Bool) async
        -> (content: SCShareableContent?, failure: AgentAppReveal.Failure?) {
        guard wanted() else { return (nil, nil) }
        _ = captureAllowed()
        let captureEpoch = captureGate.epoch
        let began = Self.captureNow()
        let lookup = await WindowCatalog.lookupContent(excludingDesktopWindows: false, onScreenWindowsOnly: false,
                                                       timeout: timeout)
        guard wanted() else { return (nil, nil) }
        _ = captureAllowed()
        let newerVerdict = (captureGate.verdictAt ?? -.infinity) >= began
        if lookup.outcome == .refused, captureGate.epoch == captureEpoch, !newerVerdict { captureRefused() }
        if newerVerdict && captureGate.verdict == .denied {
            return (nil, .init(CaptureReadiness.denied.deviceNote, .captureDenied))
        }
        guard captureGate.epoch == captureEpoch else {
            return (nil, .init(captureReadiness.deviceNote ?? CaptureReadiness.unchecked.deviceNote,
                               captureGate.verdict == .denied ? .captureDenied : .unavailable))
        }
        switch lookup.outcome {
        case .content(let count) where count > 0: return (lookup.content, nil)
        case .content: return (nil, .init(CaptureReadiness.unavailable(.emptyCatalog).deviceNote, .emptyCatalog))
        case .timedOut:
            print("Choose App: window lookup timed out.")
            return (nil, .init(CaptureReadiness.unavailable(.timedOut).deviceNote, .timeout))
        case .failed(let code): return (nil, .init(CaptureReadiness.unavailable(.failed(code: code)).deviceNote, .catalogFailed))
        case .refused: return (nil, .init(CaptureReadiness.denied.deviceNote, .captureDenied))
        }
    }

    /// One bounded ScreenCaptureKit snapshot per fresh chooser request. The full list includes eligible
    /// on-screen windows and candidates for an exact minimized choice. If no exact choice can be verified,
    /// the running app remains available to pick without claiming anything about its windows.
    private func isScopedOwner(_ app: NSRunningApplication) -> Bool {
        guard let share = publishedScopedShare else { return false }
        return app.processIdentifier == share.process.processIdentifier && share.launched.matches(app)
    }

    private static func pickerAgentApp(_ source: WindowPickerBroker.Source) -> Bool {
        guard !source.isClosedApp, let app = application(matching: source) else { return false }
        if app.activationPolicy == .accessory { return true }
        let bundle = app.bundleURL.flatMap { Bundle(url: $0) }
        return ScopedPopupClick.isAgent(from: bundle?.object(forInfoDictionaryKey: "LSUIElement"))
    }

    nonisolated private static func plistBool(_ value: Any?) -> Bool {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        if let s = value as? String { return s == "1" || s.lowercased() == "true" }
        return false
    }

    /// Re-verifies one exact `.app` bundle on disk.
    nonisolated private static func verifyClosedAppBundle(bundleID: String, bundlePath: String) -> (url: URL, displayName: String)? {
        guard let cleanID = WindowPickerState.Choice.validBundleID(bundleID),
              cleanID != Bundle.main.bundleIdentifier,
              LastSharedAppStore.isEligibleBundlePath(bundlePath),
              let url = InstalledApps.launchURL(for: bundlePath, bundleID: cleanID) else { return nil }
        let plistURL = url.appendingPathComponent("Contents/Info.plist")
        guard let info = try? NSDictionary(contentsOf: plistURL, error: ()),
              (info["CFBundleIdentifier"] as? String) == cleanID,
              !plistBool(info["LSBackgroundOnly"]),
              !plistBool(info["NSBGOnly"]),
              let bundle = Bundle(url: url),
              let executable = bundle.executableURL,
              FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }
        var display = FileManager.default.displayName(atPath: url.path)
        if display.hasSuffix(".app") { display.removeLast(4) }
        if display.isEmpty {
            display = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? cleanID
        }
        return (url, display)
    }

    /// Only an explicit All Apps lookup reads installed bundles. Coalesce concurrent lookups
    /// so another paired device doesn't start a second file scan.
    private func appPickerIncludingInstalled(_ running: [WindowPickerBroker.Source]) async -> [WindowPickerBroker.Source] {
        let installed: [WindowPickerBroker.Source]
        if let scan = installedPickerScan {
            installed = await scan.value
        } else {
            let scan = Task.detached(priority: .utility) {
                InstalledApps.find(in: WindowCatalog.applicationFolders).compactMap { app -> WindowPickerBroker.Source? in
                    guard let verified = Self.verifyClosedAppBundle(bundleID: app.bundleID, bundlePath: app.path) else { return nil }
                    return .init(windowID: 0, pid: 0, launched: .launchServices(Date(timeIntervalSince1970: 0)),
                                 app: verified.displayName, title: "", bundleID: app.bundleID,
                                 kind: .installedApp(bundlePath: verified.url.path))
                }
            }
            installedPickerScan = scan
            installed = await scan.value
            installedPickerScan = nil
        }
        return WindowPickerCatalog.withInstalledApps(running: running, installed: installed)
    }

    nonisolated private static func installedPickerIcons(for sources: [WindowPickerBroker.Source]) -> [String: Data] {
        var icons: [String: Data] = [:]
        for source in sources.prefix(WindowPickerBroker.maxListed) {
            guard case .installedApp(let path) = source.kind,
                  icons[source.bundleID] == nil,
                  let png = closedAppIconPNG(for: URL(fileURLWithPath: path)) else { continue }
            icons[source.bundleID] = png
        }
        return icons
    }

    nonisolated private static func closedAppIconPNG(for url: URL) -> Data? {
        let image = NSWorkspace.shared.icon(forFile: url.path)
        guard let png = WindowCatalog.png(image, size: WindowPickerIcon.pixels),
              png.count <= WindowPickerIcon.maxPNGBytes else { return nil }
        return png
    }

    private func pickerCatalog(for key: Data, includesReopenLast: Bool, includesIcons: Bool,
                               wanted: @MainActor () -> Bool) async -> ([WindowPickerBroker.Source], Data?) {
        guard wanted() else { return ([], nil) }
        let own = WindowCatalog.ownPID
        // Sample the processes before the query. An app with no process identifier (Claude Desktop
        // reports pid -1) is still a running app, identified by bundle id. pid 0 is not that case.
        // A terminated app is not listed. A pid greater than 0 stays even with no bundle id.
        let sampled = NSWorkspace.shared.runningApplications.compactMap { app -> RunningApps.App? in
            guard !app.isTerminated, app.processIdentifier != own,
                  (app.activationPolicy == .regular || isScopedOwner(app)) else { return nil }
            let id = app.bundleIdentifier ?? ""
            let name = app.localizedName ?? (id.isEmpty ? "App" : id)
            if app.processIdentifier > 0 {
                guard let launched = WindowOwnerLaunch(app: app) else { return nil }
                return .init(pid: app.processIdentifier, bundleID: id, name: name,
                             isRegular: app.activationPolicy == .regular, isHidden: app.isHidden,
                             isScopedOwner: isScopedOwner(app), launched: launched)
            }
            guard app.processIdentifier == -1, !id.isEmpty, app.activationPolicy == .regular else { return nil }
            return .init(pid: -1, bundleID: id, name: name, isRegular: true, isHidden: app.isHidden,
                         isScopedOwner: false, launched: nil)
        }
        let (content, _) = await lookupPickerContent(timeout: CaptureAccessGate.probeTimeout, wanted: wanted)
        guard wanted() else { return ([], nil) }
        // Read hidden, activation policy, and name from the app after the window list. A pid greater
        // than 0 must still be the same launch. A pid -1 app is the same bundle still reporting no
        // process, not a different live copy of that bundle.
        let apps = sampled.compactMap { app -> RunningApps.App? in
            if app.pid > 0 {
                guard let launched = app.launched,
                      let current = NSRunningApplication(processIdentifier: app.pid),
                      !current.isTerminated, launched.matches(current),
                      (current.activationPolicy == .regular || isScopedOwner(current)) else { return nil }
                let name = current.localizedName ?? current.bundleIdentifier ?? "App"
                return .init(pid: current.processIdentifier, bundleID: current.bundleIdentifier ?? "",
                             name: name, isRegular: current.activationPolicy == .regular,
                             isHidden: current.isHidden, isScopedOwner: isScopedOwner(current),
                             launched: launched)
            }
            guard app.pid == -1 else { return nil }
            let id = app.bundleID.lowercased()
            guard let current = NSWorkspace.shared.runningApplications.first(where: { running in
                !running.isTerminated && running.processIdentifier == -1
                    && running.activationPolicy == .regular
                    && (running.bundleIdentifier ?? "").lowercased() == id
            }) else { return nil }
            let bundle = current.bundleIdentifier ?? app.bundleID
            return .init(pid: -1, bundleID: bundle, name: current.localizedName ?? bundle,
                         isRegular: true, isHidden: current.isHidden, isScopedOwner: false, launched: nil)
        }
        guard wanted() else { return ([], nil) }
        let displays = content?.displays.map(\.frame) ?? []
        let windows = (content?.windows ?? [])
            .filter { CatalogWindows.lists(WindowCatalog.plain($0), ownPID: own) }
            .map { window in
                let pid = window.owningApplication?.processID ?? -1
                let launched: WindowOwnerLaunch? = {
                    guard pid > 0, let owner = NSRunningApplication(processIdentifier: pid),
                          !owner.isTerminated else { return nil }
                    return WindowOwnerLaunch(app: owner)
                }()
                return RunningApps.Window(windowID: window.windowID, pid: pid,
                                          bundleID: window.owningApplication?.bundleIdentifier,
                                          appName: window.owningApplication?.applicationName,
                                          title: window.title,
                                          isOnScreen: CatalogWindows.pickerVisible(window.frame, onScreen: window.isOnScreen,
                                                                                   displays: displays),
                                          launched: launched,
                                          intersectsDisplay: CatalogWindows.pickerIntersectsDisplay(window.frame, displays: displays))
            }
        var cancelled = false
        var sources = RunningApps.sources(apps: apps, windows: windows, ownPID: own,
                                          ownBundleID: Bundle.main.bundleIdentifier,
                                          windowStates: { app in
                                              guard app.pid > 0, let launched = app.launched else { return [:] }
                                              guard !cancelled, wanted() else { cancelled = true; return [:] }
                                              let states = ScopedReveal.uniqueWindowStates(pid: app.pid)
                                              // The AX call can outlive the process. Do not list it under a reused pid.
                                              guard let current = NSRunningApplication(processIdentifier: app.pid),
                                                    launched.matches(current) else { return nil }
                                              return states
                                          })
        if cancelled || !wanted() { return ([], nil) }
        var preferredBundleID: String?
        var closedAppIcon: Data?
        if includesReopenLast, !synthetic, let record = verifiedLastSharedApp(for: key) {
            preferredBundleID = record.bundleID
            let alreadyListed = sources.contains { $0.bundleID == record.bundleID }
            let stillRunning = NSRunningApplication.runningApplications(withBundleIdentifier: record.bundleID)
                .contains { !$0.isTerminated }
            if !alreadyListed && !stillRunning,
               let verified = Self.verifyClosedAppBundle(bundleID: record.bundleID, bundlePath: record.bundlePath) {
                sources.append(.init(windowID: 0, pid: 0,
                                     launched: .launchServices(Date(timeIntervalSince1970: 0)),
                                     app: verified.displayName, title: "", bundleID: record.bundleID,
                                     kind: .closedApp(bundlePath: verified.url.path)))
                if includesIcons { closedAppIcon = Self.closedAppIconPNG(for: verified.url) }
            }
        }
        return (WindowPickerCatalog.arrange(sources, preferredBundleID: preferredBundleID), closedAppIcon)
    }

    /// Resolve only the exact running instances that can appear in this paired session's offer.
    /// A folded helper is keyed by the row's bundle id, not by the helper's process. A pid greater
    /// than 0 with no owner bundle is keyed by that process. A pid of -1 is keyed by bundle id.
    /// Neither path looks up `NSRunningApplication(processIdentifier:)` for -1, or for a helper pid
    /// when the choice names an owner bundle.
    private static func pickerIcons(for sources: [WindowPickerBroker.Source]) -> (pids: [Int32: Data], bundles: [String: Data]) {
        var seen: Set<String> = []
        var pids: [Int32: Data] = [:]
        var bundles: [String: Data] = [:]
        for source in sources.prefix(WindowPickerBroker.maxListed) {
            guard let key = WindowPickerBroker.iconKey(for: source) else { continue }
            switch key {
            case .pid(let pid):
                guard seen.insert("pid:\(pid)").inserted,
                      let app = NSRunningApplication(processIdentifier: pid),
                      source.launched.matches(app), let image = app.icon,
                      let png = WindowCatalog.png(image, size: WindowPickerIcon.pixels),
                      png.count <= WindowPickerIcon.maxPNGBytes else { continue }
                pids[pid] = png
            case .bundle(let id):
                guard seen.insert("bundle:\(id)").inserted,
                      let image = iconForUnidentifiedApp(bundleID: id),
                      let png = WindowCatalog.png(image, size: WindowPickerIcon.pixels),
                      png.count <= WindowPickerIcon.maxPNGBytes else { continue }
                bundles[id] = png
            }
        }
        return (pids, bundles)
    }

    /// The icon of a running app that has no process id. The running-applications list still has the
    /// app object; `NSRunningApplication(processIdentifier: -1)` does not.
    private static func iconForUnidentifiedApp(bundleID: String) -> NSImage? {
        let id = bundleID.lowercased()
        guard !id.isEmpty else { return nil }
        if let app = NSWorkspace.shared.runningApplications.first(where: {
            !$0.isTerminated && $0.processIdentifier == -1 && ($0.bundleIdentifier ?? "").lowercased() == id
        }) {
            if let icon = app.icon { return icon }
            if let url = app.bundleURL { return NSWorkspace.shared.icon(forFile: url.path) }
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return nil
    }

    /// The running app a choice names. pid greater than 0 is that process and launch. pid -1 is the
    /// regular app with that bundle still reporting no process id, taken from the running list.
    private static func application(matching source: WindowPickerBroker.Source) -> NSRunningApplication? {
        if source.pid > 0 {
            guard let app = NSRunningApplication(processIdentifier: source.pid),
                  source.matchesOwner(bundle: app.bundleIdentifier, launchMatches: source.launched.matches(app))
            else { return nil }
            return app
        }
        guard source.pid == -1, !source.bundleID.isEmpty else { return nil }
        let id = source.bundleID.lowercased()
        return NSWorkspace.shared.runningApplications.first { app in
            !app.isTerminated && app.processIdentifier == -1 && app.activationPolicy == .regular
                && (app.bundleIdentifier ?? "").lowercased() == id
        }
    }

    private static func exactPickerWindow(in windows: [SCWindow], id: UInt32, pid: pid_t, title: String?,
                                          requireOnScreen: Bool = true) -> SCWindow? {
        windows.first {
            $0.windowID == id && (!requireOnScreen || $0.isOnScreen)
                && CatalogWindows.matchesPick(WindowCatalog.plain($0), ownPID: WindowCatalog.ownPID, pid: pid, title: title)
        }
    }

    /// The chosen window id only. A second window of the same app, matched by name, is not this choice.
    private static func exactWindowFacts(choice: ScopedWindowChoice, requiredTitle: String?, windows: [SCWindow], locked: Bool,
                                        routeCurrent: Bool, captureAllowed: Bool) -> ExactWindowFacts {
        let pid = choice.owner.processIdentifier
        let launchMatches = NSRunningApplication(processIdentifier: pid).map(choice.launched.matches) == true
        var facts = ExactWindowFacts(locked: locked, routeCurrent: routeCurrent, captureAllowed: captureAllowed,
                                     ownerTerminated: choice.owner.isTerminated, ownerHidden: choice.owner.isHidden,
                                     launchMatches: launchMatches, exactOnScreen: false, exactOffScreen: false,
                                     retitled: false, replaced: false, boundsMatch: false)
        guard let window = windows.first(where: { $0.windowID == choice.id }) else { return facts }
        let plain = WindowCatalog.plain(window)
        // Equal frames only. A lagging capture frame is retried.
        facts.observe(windowID: window.windowID, pid: plain.pid, title: window.title ?? "", onScreen: window.isOnScreen,
                      pickedID: choice.id, pickedPID: pid, requiredTitle: requiredTitle,
                      listed: CatalogWindows.lists(plain, ownPID: WindowCatalog.ownPID),
                      liveBoundsMatch: liveBounds(of: choice.id) == window.frame)
        return facts
    }

    private enum ExactWindowProof {
        case proved(SCWindow, ScopedWindowShare)
        case reject(ExactWindowGrant.Reason)
    }

    /// The share that may be published, or why the last read refused this snapshot.
    ///
    /// `exactPickerWindow` checks the id, process, required title, and catalog eligibility. `ScopedWindowShare.liveBounds` is
    /// the last read before publication: the same owner and launch, on screen, and the capture frame
    /// exactly. A miss does not change `share.frame` and does not select another window.
    private static func proveExactWindow(_ choice: ScopedWindowChoice, requiredTitle: String?, in windows: [SCWindow],
                                        recipient: ScopedRecipientChoice, clipboard: Bool, microphone: Bool,
                                        control: Bool, appAudio: Bool, audioDisplay: SCDisplay?,
                                        refreshPickedInfo: Bool) -> ExactWindowProof {
        guard let found = exactPickerWindow(in: windows, id: choice.id, pid: choice.owner.processIdentifier,
                                            title: requiredTitle) else { return .reject(.vanished) }
        let current = refreshPickedInfo
            ? ScopedWindowChoice(info: WindowCatalog.info(found), owner: choice.owner, launched: choice.launched)
            : choice
        guard let made = ScopedWindowShare(window: found, choice: current, connection: recipient.connection,
                                           clipboard: clipboard, microphone: microphone, control: control,
                                           appAudio: appAudio, audioDisplay: audioDisplay) else { return .reject(.vanished) }
        guard let bounds = made.liveBounds(), bounds == found.frame else { return .reject(.bounds) }
        return .proved(found, made)
    }

    /// The disclosed window if the current lookup finds the same window of the same process launch.
    private func pickedChoice(_ source: WindowPickerBroker.Source, timeout: TimeInterval = CaptureAccessGate.probeTimeout,
                              wanted: @MainActor () -> Bool) async -> (choice: ScopedWindowChoice?, failure: AgentAppReveal.Failure?) {
        guard source.windowID != 0 else { return (nil, nil) }
        let (content, failure) = await lookupPickerContent(timeout: timeout, wanted: wanted)
        guard wanted(), let content, let owner = NSRunningApplication(processIdentifier: source.pid),
              source.launched.matches(owner), source.ownsProcess(bundle: owner.bundleIdentifier), !owner.isHidden,
              let window = Self.exactPickerWindow(in: content.windows, id: source.windowID, pid: source.pid,
                                                 title: source.title),
              source.ownsProcess(bundle: window.owningApplication?.bundleIdentifier) else { return (nil, failure) }
        return (ScopedWindowChoice(info: WindowCatalog.info(window), owner: owner, launched: source.launched), nil)
    }

    private static func genericRevealBudget(_ source: WindowPickerBroker.Source, expires: TimeInterval,
                                            switchingWindow: Bool) -> AgentAppReveal.Budget? {
        guard AgentAppReveal.firstStep(bundleID: source.bundleID) == .reopen else { return nil }
        switch source.kind {
        case .app: break
        case .window, .minimized, .offscreen, .closedApp, .installedApp: return nil
        }
        return AgentAppReveal.Budget(pickExpires: expires, switchingWindow: switchingWindow)
    }

    /// Opens the app at `url` and waits, at most until `deadline` and while `wanted`, for LaunchServices to answer.
    /// `wanted`, `beforeOpen` (a Dock open's tile and installation, read now) and the lock are evaluated
    /// immediately before the workspace request is made, with nothing in between: a refusal there opens nothing.
    private func openApplicationBounded(at url: URL, configuration: NSWorkspace.OpenConfiguration,
                                        deadline: TimeInterval,
                                        wanted: @escaping @MainActor () -> Bool,
                                        beforeOpen: (() -> Bool)? = nil) async -> NSRunningApplication? {
        final class LaunchBox: @unchecked Sendable {
            private let lock = NSLock()
            private var done = false
            private var app: NSRunningApplication?
            func finish(_ app: NSRunningApplication?) {
                lock.lock()
                if !done { self.app = app; done = true }
                lock.unlock()
            }
            var state: (done: Bool, app: NSRunningApplication?) {
                lock.lock(); defer { lock.unlock() }
                return (done, app)
            }
        }
        let box = LaunchBox()
        // `beforeOpen` (a Dock open's blocking Dock read) first, so the caller's predicate, the lock and the
        // deadline are read after it, immediately before the request.
        guard beforeOpen?() ?? true, wanted(), lockReading == .unlocked, pickerNow < deadline else { return nil }
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, _ in
            box.finish(app)
        }
        while wanted(), lockReading == .unlocked, pickerNow < deadline {
            let current = box.state
            if current.done { return current.app }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    /// Re-verifies the exact on-disk bundle, with a history check for a Last Shared choice.
    /// Launches the closed app after capture access is ready, then waits boundedly for an
    /// eligible on-screen window of that exact launched process. Never falls back to the desktop.
    private func resolveClosedAppPick(_ source: WindowPickerBroker.Source, bundlePath: String, key: Data,
                                      expires: TimeInterval, switchingWindow: Bool,
                                      wanted: @escaping () -> Bool,
                                      beforeReveal: ((TimeInterval) async -> Bool)? = nil,
                                      beforeAct: (() -> Bool)? = nil) async
        -> (ScopedWindowChoice?, AgentAppReveal.Failure?) {
        let launchDeadline = expires - (switchingWindow ? 8.5 : 7.5)
        guard !synthetic, wanted(), lockReading == .unlocked, !shuttingDown else { return (nil, nil) }
        guard pickerNow < launchDeadline else { return (nil, .init(WindowPickerBroker.timeoutNote, .timeout)) }
        if case .closedApp = source.kind {
            guard let record = verifiedLastSharedApp(for: key),
                  record.bundleID == source.bundleID, record.bundlePath == bundlePath else {
                return (nil, .init("\(source.app) is no longer available to open.", .unavailable))
            }
        }
        guard await requalifyCapture(until: launchDeadline) else {
            guard wanted(), lockReading == .unlocked else { return (nil, nil) }
            return (nil, .init(captureReadiness.deviceNote ?? CaptureReadiness.denied.deviceNote,
                               captureGate.verdict == .denied ? .captureDenied : .unavailable))
        }
        guard wanted(), lockReading == .unlocked else { return (nil, nil) }
        guard let verified = Self.verifyClosedAppBundle(bundleID: source.bundleID, bundlePath: bundlePath),
              verified.url.path == bundlePath else {
            return (nil, .init("\(source.app) is no longer available on this Mac.", .unavailable))
        }
        // If the exact verified bundle already started running while the chooser was open, reveal it directly.
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: source.bundleID).first(where: {
            !$0.isTerminated && InstalledApps.matchesBundle(at: $0.bundleURL, verifiedPath: verified.url.path)
        }), let launched = WindowOwnerLaunch(app: running) {
            let liveSource = WindowPickerBroker.Source(
                windowID: 0, pid: running.processIdentifier, launched: launched,
                app: source.app, title: "", bundleID: source.bundleID,
                kind: .app(hidden: running.isHidden)
            )
            let agentApp = Self.pickerAgentApp(liveSource)
            let budget = Self.genericRevealBudget(liveSource, expires: expires, switchingWindow: switchingWindow)
            return await resolvePick(liveSource, budget: budget, agentApp: agentApp, wanted: wanted,
                                     beforeReveal: beforeReveal, beforeAct: beforeAct)
        }
        if let beforeReveal, !(await beforeReveal(launchDeadline)) {
            guard wanted(), lockReading == .unlocked else { return (nil, nil) }
            return (nil, .init("AppShare couldn’t restore the shared iTerm2 window. Try again.", .unavailable))
        }
        guard wanted(), lockReading == .unlocked, pickerNow < launchDeadline else {
            return (nil, pickerNow >= launchDeadline ? .init(WindowPickerBroker.timeoutNote, .timeout) : nil)
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        configuration.allowsRunningApplicationSubstitution = false
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        guard let launchedApp = await openApplicationBounded(at: verified.url, configuration: configuration,
                                                             deadline: launchDeadline, wanted: wanted,
                                                             beforeOpen: beforeAct) else {
            guard wanted(), lockReading == .unlocked else { return (nil, nil) }
            return (nil, .init(pickerNow >= launchDeadline ? WindowPickerBroker.timeoutNote
                               : "\(source.app) couldn’t be opened on this Mac.",
                               pickerNow >= launchDeadline ? .timeout : .unavailable))
        }
        guard wanted(), lockReading == .unlocked else { return (nil, nil) }
        guard !launchedApp.isTerminated,
              launchedApp.bundleIdentifier == source.bundleID,
              InstalledApps.matchesBundle(at: launchedApp.bundleURL, verifiedPath: verified.url.path),
              let launched = WindowOwnerLaunch(app: launchedApp) else {
            return (nil, .init("\(source.app) couldn’t be verified after opening.", .unavailable))
        }
        let pid = launchedApp.processIdentifier
        let first = AgentAppReveal.firstStep(bundleID: source.bundleID)
        func sameLaunchedInstance() -> Bool {
            guard !launchedApp.isTerminated, let current = NSRunningApplication(processIdentifier: pid) else { return false }
            return launched.matches(current) && current.bundleIdentifier == source.bundleID
        }
        func current() -> Bool { wanted() && lockReading == .unlocked && sameLaunchedInstance() }
        let noWindowNote = AgentAppReveal.Failure("\(source.app) opened, but has no window that can be shared.", .unavailable)
        let closedEarly = AgentAppReveal.Failure("\(source.app) closed before opening a window.", .gone)
        let waitBegan = pickerNow
        var nudgedWindowless = false
        var finderWindowIDs: Set<CGWindowID>?
        while current(), pickerNow < launchDeadline {
            let remaining = launchDeadline - pickerNow
            guard remaining >= AgentAppReveal.Budget.pollInterval else { break }
            let (content, failure) = await lookupPickerContent(timeout: min(remaining, CaptureAccessGate.probeTimeout),
                                                               wanted: current)
            guard current() else { return (nil, sameLaunchedInstance() ? nil : closedEarly) }
            if let content {
                let mine = content.windows.filter {
                    $0.owningApplication?.processID == pid && ($0.owningApplication?.bundleIdentifier ?? "") == source.bundleID
                }
                let visibleIDs = AgentAppReveal.visibleIDs(in: mine.map {
                    ($0.windowID, WindowCatalog.plain($0), $0.isOnScreen)
                }, ownPID: WindowCatalog.ownPID)
                let newIDs = AgentAppReveal.newlyVisibleIDs(visibleIDs, after: finderWindowIDs)
                let eligible = launchedApp.isHidden ? [] : mine.filter { newIDs.contains($0.windowID) }
                let candidates: [SCWindow]
                if first == .finder {
                    candidates = eligible.filter {
                        guard let title = $0.title else { return false }
                        return ScopedReveal.isStandardFinderWindow(windowID: $0.windowID, pid: pid,
                                                                   title: title, frame: $0.frame)
                    }
                } else {
                    candidates = eligible
                }
                let main = candidates.count > 1 ? ScopedReveal.mainWindowTitle(pid: pid) : nil
                if let chosenID = AgentAppReveal.chooseAppWindow(in: candidates.map { ($0.windowID, $0.title ?? "") },
                                                                preferredMainTitle: main),
                   let window = candidates.first(where: { $0.windowID == chosenID }), current() {
                    return (ScopedWindowChoice(info: WindowCatalog.info(window), owner: launchedApp, launched: launched), nil)
                }
                if !nudgedWindowless, pickerNow - waitBegan >= 2.0,
                   first == .finder || first == .textEdit,
                   ScopedReveal.hasAXWindows(pid: pid) == false {
                    nudgedWindowless = true
                    // Once, and only while a Dock open's tile and installation, read now, still hold.
                    if beforeAct?() ?? true, current(), self.pickerNow < launchDeadline {
                        launchedApp.activate()
                        if first == .finder {
                            finderWindowIDs = ScopedReveal.newFinderWindow(launchedApp, launched: launched, allowed: {
                                (beforeAct?() ?? true) && current() && captureAllowed() && self.pickerNow < launchDeadline
                            })
                        } else if first == .textEdit {
                            _ = ScopedReveal.newBlankTextEditDocument(launchedApp, launched: launched, allowed: {
                                (beforeAct?() ?? true) && current() && self.pickerNow < launchDeadline
                            })
                        }
                    }
                }
            } else if let failure, !captureAllowed() {
                return (nil, failure)
            }
            if launchDeadline - pickerNow < AgentAppReveal.Budget.pollInterval { break }
            try? await Task.sleep(for: .milliseconds(Int((AgentAppReveal.Budget.pollInterval * 1000).rounded())))
        }
        guard current() else { return (nil, sameLaunchedInstance() ? nil : closedEarly) }
        return (nil, pickerNow >= expires ? .init(WindowPickerBroker.timeoutNote, .timeout) : noWindowNote)
    }

    /// Resolve an explicit pick against the same process, bundle and launch. An exact window
    /// choice stays on its original ID. A running app row can still reveal one of its windows.
    private func resolvePick(_ source: WindowPickerBroker.Source, budget: AgentAppReveal.Budget?, agentApp: Bool,
                             wanted: @escaping () -> Bool,
                             exactViewerPick: Bool = false,
                             beforeReveal: ((TimeInterval) async -> Bool)? = nil,
                             beforeAct: (() -> Bool)? = nil) async -> (ScopedWindowChoice?, AgentAppReveal.Failure?) {
        let first = AgentAppReveal.firstStep(bundleID: source.bundleID)
        let revealDeadline = budget?.deadline ?? .infinity
        guard wanted(), lockReading == .unlocked else { return (nil, nil) }
        guard pickerNow < revealDeadline else { return (nil, .init(nil, .timeout)) }
        // An authenticated device's explicit pick: ScreenCaptureKit decides when preflight alone says no.
        guard await requalifyCapture(until: revealDeadline) else {
            guard wanted(), lockReading == .unlocked else { return (nil, nil) }
            return (nil, .init(captureReadiness.deviceNote ?? CaptureReadiness.denied.deviceNote,
                               captureGate.verdict == .denied ? .captureDenied : .unavailable))
        }
        guard wanted(), lockReading == .unlocked else { return (nil, nil) }
        let gone = AgentAppReveal.Failure("\(source.app) is no longer open.", .gone)
        let appPick = switch source.kind {
        case .app: true
        default: false
        }
        // pid -1 has no `NSRunningApplication(processIdentifier:)`. The running list still has the app.
        guard let app = Self.application(matching: source) else { return (nil, gone) }
        func sameInstance() -> Bool {
            if source.pid > 0 {
                guard !app.isTerminated, let current = NSRunningApplication(processIdentifier: source.pid) else { return false }
                return source.matchesOwner(bundle: current.bundleIdentifier, launchMatches: source.launched.matches(current))
            }
            return Self.application(matching: source) != nil
        }
        /// The process that owns `window` for this choice. A folded helper is that helper, not the
        /// pid -1 row the window is grouped under.
        func choiceForWindow(_ window: SCWindow) -> (NSRunningApplication, WindowOwnerLaunch)? {
            let pid = window.owningApplication?.processID ?? 0
            let bundle = window.owningApplication?.bundleIdentifier
            if source.pid > 0, pid == source.pid, source.ownsProcess(bundle: bundle) {
                return (app, source.launched)
            }
            guard source.pid == -1, pid > 0,
                  let owner = NSRunningApplication(processIdentifier: pid),
                  let launched = WindowOwnerLaunch(app: owner),
                  source.ownsProcess(bundle: owner.bundleIdentifier) else { return nil }
            return (owner, launched)
        }
        func current() -> Bool { wanted() && sameInstance() && lockReading == .unlocked }
        /// Immediately before each activation, unminimize, new window or reopen: a Dock open's tile and
        /// installation, read now (`beforeAct`, a blocking Dock read), then still current after it.
        func mayAct() -> Bool { (beforeAct?() ?? true) && current() }
        let staleWindow = AgentAppReveal.Failure("That window is no longer available.", .staleWindow)
        if source.kind == .window {
            let (choice, failure) = await pickedChoice(source, wanted: current)
            guard current() else { return (nil, sameInstance() ? nil : gone) }
            return (choice, choice == nil ? failure ?? staleWindow : nil)
        }
        let unavailable = AgentAppReveal.Failure(AgentAppReveal.unavailable(bundleID: source.bundleID, app: source.app,
                                                                            appPick: appPick), .unavailable)
        @MainActor func prepareReveal() async -> (ready: Bool, failure: AgentAppReveal.Failure?) {
            guard current() else { return (false, sameInstance() ? nil : gone) }
            if let beforeReveal, !(await beforeReveal(revealDeadline)) {
                guard current() else { return (false, sameInstance() ? nil : gone) }
                return (false, .init("AppShare couldn’t restore the shared iTerm2 window. Try again.", .unavailable))
            }
            return (current(), sameInstance() ? nil : gone)
        }
        @MainActor func waitForExact(_ exact: WindowPickerBroker.Source, seconds: TimeInterval) async -> (ScopedWindowChoice?, AgentAppReveal.Failure?) {
            let end = min(pickerNow + seconds, revealDeadline)
            while current() {
                let remaining = end - pickerNow
                guard remaining >= 0.15 else { break }
                let (choice, failure) = await pickedChoice(exact, timeout: remaining, wanted: current)
                guard pickerNow < revealDeadline else { break }
                if choice != nil || failure != nil { return (choice, failure) }
                if end - pickerNow < 0.15 { break }
                try? await Task.sleep(for: .milliseconds(150))
            }
            guard current() else { return (nil, sameInstance() ? nil : gone) }
            return (nil, unavailable)
        }
        switch source.kind {
        case .window, .closedApp, .installedApp:
            return (nil, unavailable)
        case .offscreen:
            let (content, failure) = await lookupPickerContent(timeout: CaptureAccessGate.probeTimeout, wanted: current)
            guard current(), !app.isHidden else { return (nil, sameInstance() ? unavailable : gone) }
            guard let content,
                  let exact = Self.exactPickerWindow(in: content.windows, id: source.windowID, pid: source.pid,
                                                     title: source.title, requireOnScreen: false),
                  source.ownsProcess(bundle: exact.owningApplication?.bundleIdentifier) else {
                return (nil, failure ?? staleWindow)
            }
            if exact.isOnScreen {
                return (ScopedWindowChoice(info: WindowCatalog.info(exact), owner: app, launched: source.launched), nil)
            }
            guard ScopedReveal.uniqueWindowStates(pid: source.pid)[source.title] == false else {
                return (nil, staleWindow)
            }
            let preparation = await prepareReveal()
            guard preparation.ready, !app.isHidden else { return (nil, preparation.failure ?? unavailable) }
            guard ScopedReveal.uniqueWindowStates(pid: source.pid)[source.title] == false,
                  current() else { return (nil, staleWindow) }
            guard mayAct() else { return (nil, unavailable) }
            app.activate()
            let (choice, revealFailure) = await waitForExact(source, seconds: CaptureAccessGate.probeTimeout)
            if choice == nil, revealFailure?.stage == .unavailable {
                return (nil, .init("Show this window on the Mac, then choose it again.", .unavailable))
            }
            return (choice, revealFailure)
        case .minimized:
            let preparation = await prepareReveal()
            guard preparation.ready else { return (nil, preparation.failure) }
            if exactViewerPick {
                let (content, failure) = await lookupPickerContent(timeout: CaptureAccessGate.probeTimeout, wanted: current)
                guard current(), let content,
                      let window = Self.exactPickerWindow(in: content.windows, id: source.windowID, pid: source.pid,
                                                          title: source.title, requireOnScreen: false),
                      source.ownsProcess(bundle: window.owningApplication?.bundleIdentifier) else { return (nil, failure ?? staleWindow) }
                if window.isOnScreen { return await pickedChoice(source, wanted: current) }
                guard ScopedReveal.uniqueWindowStates(pid: source.pid)[source.title] == true, current() else { return (nil, staleWindow) }
            }
            guard mayAct() else { return (nil, current() ? unavailable : (sameInstance() ? nil : gone)) }
            if !ScopedReveal.unminimize(pid: source.pid, title: source.title, allowsAction: current) {
                let (choice, failure) = await pickedChoice(source, wanted: current)
                guard current() else { return (nil, sameInstance() ? nil : gone) }
                return (choice, choice == nil ? failure ?? unavailable : nil)
            }
            guard current() else { return (nil, sameInstance() ? nil : gone) }
            guard mayAct() else { return (nil, unavailable) }
            app.activate()
            return await waitForExact(source, seconds: CaptureAccessGate.probeTimeout)
        case .app:
            typealias AppLook = AgentAppReveal.Look<ScopedWindowChoice, WindowPickerBroker.Source>
            @MainActor func inspect(_ timeout: TimeInterval, newWindowAfter previous: Set<CGWindowID>? = nil,
                                    checkDocument: Bool = false) async -> AppLook {
                let (content, failure) = await lookupPickerContent(timeout: timeout, wanted: current)
                guard current(), pickerNow < revealDeadline else { return AppLook() }
                guard let content else {
                    return AppLook(failure: failure, retryLookup: first == .reopen && captureAllowed())
                }
                let mine = content.windows.filter { choiceForWindow($0) != nil }
                let visibleIDs = AgentAppReveal.visibleIDs(in: mine.map {
                    ($0.windowID, WindowCatalog.plain($0), $0.isOnScreen)
                }, ownPID: WindowCatalog.ownPID)
                let newIDs = AgentAppReveal.newlyVisibleIDs(visibleIDs, after: previous)
                let eligible = app.isHidden ? [] : mine.filter { newIDs.contains($0.windowID) }
                func pick(_ windows: [SCWindow]) -> ScopedWindowChoice? {
                    let main = windows.count > 1 && source.pid > 0
                        ? ScopedReveal.mainWindowTitle(pid: source.pid) : nil
                    let id = AgentAppReveal.chooseAppWindow(in: windows.map { ($0.windowID, $0.title ?? "") },
                                                            preferredMainTitle: main)
                    guard let window = windows.first(where: { $0.windowID == id }),
                          let (owner, launched) = choiceForWindow(window) else { return nil }
                    return ScopedWindowChoice(info: WindowCatalog.info(window), owner: owner, launched: launched)
                }
                if first == .finder {
                    if previous != nil && eligible.count != 1 { return AppLook() }
                    let standardWindows = eligible.filter {
                        guard let title = $0.title else { return false }
                        return ScopedReveal.isStandardFinderWindow(windowID: $0.windowID, pid: source.pid,
                                                                   title: title, frame: $0.frame)
                    }
                    guard wanted(), sameInstance() else { return AppLook(failure: gone) }
                    return AppLook(choice: pick(standardWindows), hasWindow: !standardWindows.isEmpty)
                }
                let windowLike = mine.filter { CatalogWindows.countsAsOpen(WindowCatalog.plain($0)) }
                let hasWindow: Bool
                if first == .reopen {
                    // A real AX standard window can be minimized or on another Space. A
                    // menu-bar element or a retained off-screen WindowServer surface cannot prove that.
                    // pid -1 is not an Accessibility application element.
                    hasWindow = !visibleIDs.isEmpty || (checkDocument && source.pid > 0 && ScopedReveal.hasDocumentWindow(
                        pid: source.pid, until: min(revealDeadline, pickerNow + 0.15)) == true)
                } else {
                    hasWindow = windowLike.contains { $0.isOnScreen || $0.title?.isEmpty == false }
                        || (!windowLike.isEmpty && source.pid > 0 && ScopedReveal.hasAXWindows(pid: source.pid) != false)
                }
                var activityWindow: WindowPickerBroker.Source?
                if source.bundleID == "com.apple.ActivityMonitor", let name = app.localizedName, !name.isEmpty {
                    let matching = windowLike.filter {
                        $0.title == name && CatalogWindows.lists(WindowCatalog.plain($0), ownPID: WindowCatalog.ownPID)
                    }
                    if matching.count == 1, let window = matching.first, !window.isOnScreen {
                        activityWindow = .init(windowID: window.windowID, pid: source.pid, launched: source.launched,
                                               app: source.app, title: name, bundleID: source.bundleID)
                    }
                }
                let picked = pick(eligible)
                guard current(), pickerNow < revealDeadline else { return AppLook() }
                return AppLook(choice: picked, hasWindow: hasWindow, activityWindow: activityWindow, onScreenIDs: visibleIDs)
            }
            @MainActor func inspectWhileAppearing(until end: TimeInterval,
                                                   newWindowAfter previous: Set<CGWindowID>? = nil) async -> AppLook {
                await AgentAppReveal.poll(until: end, probeTimeout: CaptureAccessGate.probeTimeout,
                                          now: { pickerNow }, current: current, pause: { seconds in
                    try? await Task.sleep(for: .seconds(seconds))
                }) { timeout in
                    await inspect(timeout, newWindowAfter: previous)
                }
            }
            let initialWait = first == .reopen ? AgentAppReveal.Budget.initialWait : CaptureAccessGate.probeTimeout
            let remaining = revealDeadline - pickerNow
            guard remaining >= AgentAppReveal.Budget.pollInterval else { return (nil, .init(unavailable.note, .timeout)) }
            let initial = await inspect(min(initialWait, remaining), checkDocument: true)
            guard current() else { return (nil, sameInstance() ? nil : gone) }
            if let failure = initial.failure, !initial.retryLookup { return (nil, failure) }
            guard pickerNow < revealDeadline else { return (nil, .init(unavailable.note, .timeout)) }
            let preparation = await prepareReveal()
            guard preparation.ready else { return (nil, preparation.failure) }
            guard pickerNow < revealDeadline else { return (nil, .init(unavailable.note, .timeout)) }
            guard mayAct() else { return (nil, current() ? unavailable : (sameInstance() ? nil : gone)) }
            if source.kind == .app(hidden: true) || app.isHidden { app.unhide() }
            app.activate()
            if let found = initial.choice { return (found, nil) }
            let activationWait = first == .reopen ? AgentAppReveal.Budget.activationWait : 1.5
            let revealed = await inspectWhileAppearing(until: min(pickerNow + activationWait, revealDeadline))
            if let found = revealed.choice { return (found, nil) }
            if let failure = revealed.failure, !revealed.retryLookup { return (nil, failure) }
            if let exact = revealed.activityWindow {
                _ = ScopedReveal.showActivityMonitorWindow(app, launched: source.launched,
                                                           windowID: exact.windowID, title: exact.title,
                                                           allowed: { (beforeAct?() ?? true) && wanted() && sameInstance()
                                                               && lockReading == .unlocked
                                                               && pickerNow + AgentAppReveal.Budget.pollInterval < revealDeadline })
                return await waitForExact(exact, seconds: 2.5)
            }
            guard current() else { return (nil, sameInstance() ? nil : gone) }
            guard first == .finder || (!initial.hasWindow && !revealed.hasWindow) else {
                return (nil, unavailable)
            }
            func canReveal() -> Bool { current() && pickerNow < revealDeadline }
            /// Inside each reveal helper, immediately before its native request: a Dock open's tile and installation
            /// (a blocking Dock read), then the reveal's own checks after it.
            func mayReveal() -> Bool { (beforeAct?() ?? true) && canReveal() && captureAllowed() }
            let previouslyVisible = first == .reopen ? initial.onScreenIDs.union(revealed.onScreenIDs) : nil
            var finderWindowIDs: Set<CGWindowID>?
            let result = await AgentAppReveal.resolve(first: first, budget: budget, previouslyVisible: previouslyVisible,
                                                now: { pickerNow }, allowed: canReveal,
                                                unavailable: { current() ? unavailable : (sameInstance() ? nil : gone) }) { step in
                // Each step acts only while a Dock open's tile and installation, read right before it, still hold.
                switch step {
                case .finder:
                    finderWindowIDs = ScopedReveal.newFinderWindow(app, launched: source.launched, allowed: mayReveal)
                    return finderWindowIDs != nil
                case .textEdit:
                    return ScopedReveal.newBlankTextEditDocument(app, launched: source.launched, allowed: {
                        (beforeAct?() ?? true) && canReveal()
                    })
                case .reopen:
                    guard canReveal(), captureAllowed() else { return false }
                    if source.pid == -1 {
                        guard let url = app.bundleURL else { return false }
                        return ScopedReveal.reopen(bundleID: source.bundleID, bundleURL: url, allowed: mayReveal)
                    }
                    let document = ScopedReveal.hasDocumentWindow(pid: source.pid, until: min(revealDeadline, pickerNow + 0.3))
                    guard ScopedReveal.canOpenWindow(app, hasDocument: document, agentApp: agentApp) else { return false }
                    return ScopedReveal.reopen(app, launched: source.launched, allowed: mayReveal)
                case .statusMenu:
                    guard source.pid > 0 else { return false }
                    return ScopedReveal.showStatusItemWindow(app, until: revealDeadline - AgentAppReveal.Budget.pollInterval,
                                                             agentApp: agentApp, allowed: mayReveal)
                }
            } wait: { _, end, previous in
                await inspectWhileAppearing(until: end, newWindowAfter: finderWindowIDs ?? previous)
            }
            guard current() else { return (nil, sameInstance() ? nil : gone) }
            return result
        }
    }

    /// A device's pick, granted only while its ticket is current and its session the same live, paired one on
    /// the same key, judged after every await up to the publication. What it may do comes from the Mac's stored
    /// settings (`pickerControls`); nothing is asked at the Mac. Any failure ends in `denied`, with the reason.
    private func grantPicked(_ source: WindowPickerBroker.Source, ticket: WindowPickerBroker.Ticket,
                             to connection: NWConnection, limit: WindowPickerControls? = nil,
                             revealedWindow: WindowInfo? = nil,
                             foreground: (@Sendable () -> Bool)? = nil,
                             beforeAct: (() -> Bool)? = nil) async -> Bool {
        switch await consumeVirtualDesktop(source, connection: connection, ticket: ticket, revealed: revealedWindow,
                                           foreground: foreground) {
        case .scoped:
            break
        case .granted:
            pickerBroker.finish(ticket)
            pickerChanged()
            return true
        case .inherited:
            // Not granted by this call, and not refused: the successor's stream settles the ticket.
            return false
        case .denied(let note):
            if pickerBroker.fail(ticket, note: note, now: pickerNow) {
                print("Choose App: Virtual Desktop refused the selection. \(note)")
            }
            pickerChanged()
            return false
        }
        let id = ObjectIdentifier(connection)
        let epoch = grantEpoch
        let modeSession = viewerModes[id]
        let selection = modeSession?.selected
        let wanted: () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.grantEpoch == epoch && self.pickerBroker.canPublish(ticket, now: self.pickerNow) && !Task.isCancelled
                && self.viewerModes[id] === modeSession && modeSession?.selected == selection
                && (modeSession == nil || (selection?.mode == .windows && foreground?() == true))
                && self.pickerSessionCurrent(id, connection, key: ticket.key)
        }
        var granted = false
        var failure: AgentAppReveal.Failure?
        let waitUntil = viewerModes[id] == nil ? pickerNow + 2 : pickerBroker.deadline(for: ticket) ?? pickerNow
        while sharingOneWindow && wanted() && pickerNow < waitUntil { try? await Task.sleep(for: .milliseconds(100)) }
        if wanted(), !sharingOneWindow, let expires = pickerBroker.deadline(for: ticket) {
            let agentApp = revealedWindow == nil && Self.pickerAgentApp(source)
            let budget = Self.genericRevealBudget(source, expires: expires, switchingWindow: false)
            let picked: ScopedWindowChoice?
            if let revealedWindow {
                // The ticket's handoff already chose this window. The grant verifies its title, owner,
                // launch, visibility and current bounds together, so skip the separate picker lookup.
                if let owner = NSRunningApplication(processIdentifier: source.pid), source.launched.matches(owner),
                   source.ownsProcess(bundle: owner.bundleIdentifier) {
                    picked = ScopedWindowChoice(info: revealedWindow, owner: owner, launched: source.launched)
                } else {
                    picked = nil
                    failure = .init("\(source.app) is no longer open.", .gone)
                }
            } else if let bundlePath = source.launchPath {
                (picked, failure) = await resolveClosedAppPick(source, bundlePath: bundlePath, key: ticket.key,
                                                               expires: expires, switchingWindow: false, wanted: wanted,
                                                               beforeAct: beforeAct)
            } else {
                (picked, failure) = await resolvePick(source, budget: budget, agentApp: agentApp, wanted: wanted,
                                                       exactViewerPick: viewerModes[id] != nil && source.isExactWindow,
                                                       beforeAct: beforeAct)
            }
            if let choice = picked, wanted(), !sharingOneWindow,
               let recipient = scopedRecipients.first(where: { $0.id == id }), recipient.connection === connection {
                var controls = pickerControls()
                if let limit {
                    controls.pointer = controls.pointer && limit.pointer
                    controls.terminal = controls.terminal && limit.terminal
                    controls.clipboard = controls.clipboard && limit.clipboard
                    controls.microphone = controls.microphone && limit.microphone
                    controls.defaultInput = controls.defaultInput && limit.defaultInput
                    controls.appAudio = controls.appAudio && limit.appAudio
                }
                let menuBarPick = agentApp && AgentAppReveal.firstStep(bundleID: source.bundleID) == .reopen
                let lock = lockGate.snapshot
                var grantStage: AgentAppReveal.Stage?
                func grant(_ choice: ScopedWindowChoice, stillWanted: @escaping () -> Bool) async -> Bool {
                    grantStage = nil
                    if modeSession != nil, source.isExactWindow {
                        guard choice.id == source.windowID, choice.owner.processIdentifier == source.pid,
                              source.launched.matches(choice.owner), source.ownsProcess(bundle: choice.owner.bundleIdentifier) else {
                            grantStage = .staleWindow
                            return false
                        }
                    }
                    let iTerm = controls.terminal && choice.info.bundleID == ITermAutomation.bundleIdentifier
                    return await performScopedGrant(choice, to: recipient, pointer: controls.pointer, terminal: iTerm,
                                                    clipboard: controls.clipboard, microphone: controls.microphone,
                                                    appAudio: controls.appAudio, defaultInput: controls.defaultInput,
                                                    keepConnectionOnAbort: true, sameTicketRetry: true,
                                                    requestAutomationPermission: false,
                                                    focusPickedWindow: true, refreshPickedInfo: revealedWindow != nil,
                                                    retryPickerCatalog: menuBarPick, beforeFocus: beforeAct,
                                                    reportFailure: { grantStage = $0 }, stillWanted: stillWanted)
                }
                func grantFailure(previous: AgentAppReveal.Failure? = nil) -> AgentAppReveal.Failure {
                    .init(scopedWindowNote ?? previous?.note ?? "\(source.app) couldn’t be shared. Try again.",
                          grantStage ?? .unavailable)
                }
                func recoveryCurrent() -> Bool {
                    wanted() && lockGate.snapshot == lock && lock.reading == .unlocked
                        && scopedRecipientIsCurrent(recipient) && captureAllowed()
                }
                granted = await grant(choice, stillWanted: wanted)
                if !granted {
                    failure = grantFailure()
                    if grantStage == .grantBounds {
                        // Reprove the same id, owner, launch and title before the one retry.
                        // Never take the reveal path after a bounds change.
                        while scopedCleanup && recoveryCurrent() {
                            try? await Task.sleep(for: .milliseconds(50))
                        }
                        if recoveryCurrent(), !sharingOneWindow, pickerNow < expires {
                            let exact = Self.exactSource(choice, app: source.app)
                            let (same, lookupFailure) = await pickedChoice(exact, timeout: min(expires - pickerNow, CaptureAccessGate.probeTimeout),
                                                                           wanted: recoveryCurrent)
                            if let same, recoveryCurrent(), !sharingOneWindow,
                               AgentAppReveal.canRetryGrantBounds(stage: grantStage, alreadyRetried: false,
                                                                  original: exact, candidate: Self.exactSource(same, app: source.app),
                                                                  now: pickerNow, expires: expires) {
                                granted = await grant(same, stillWanted: recoveryCurrent)
                                if !granted { failure = grantFailure(previous: failure) }
                            } else if let stage = DarkenPolicy.boundsRetryStage(
                                grantStage: failure?.stage.rawValue, lookupStage: lookupFailure?.stage.rawValue,
                                ticketExpired: pickerNow >= expires),
                                      let parsed = AgentAppReveal.Stage(rawValue: stage), parsed != failure?.stage {
                                let note = lookupFailure?.note ?? failure?.note ?? WindowPickerBroker.timeoutNote
                                failure = .init(note, parsed)
                            }
                        }
                    } else if menuBarPick, recoveryCurrent(), let budget, budget.actionFits(.reopen, now: pickerNow),
                              ScopedReveal.visibleWindowIDs(choice.owner)?.contains(choice.id) == false {
                        while scopedCleanup && recoveryCurrent() && budget.actionFits(.reopen, now: pickerNow) {
                            try? await Task.sleep(for: .milliseconds(50))
                        }
                        if recoveryCurrent(), !sharingOneWindow, budget.actionFits(.reopen, now: pickerNow) {
                            let (recovered, why) = await resolvePick(source, budget: budget, agentApp: agentApp,
                                                                     wanted: recoveryCurrent, beforeAct: beforeAct)
                            if let recovered, recoveryCurrent() {
                                granted = await grant(recovered, stillWanted: recoveryCurrent)
                                if !granted { failure = grantFailure(previous: failure) }
                            } else if let why {
                                failure = why
                            }
                        }
                    }
                }
            }
        }
        if granted {
            pickerBroker.finish(ticket)
            print("Choose App: selection granted.")
        } else {
            let now = pickerNow
            if let expires = pickerBroker.deadline(for: ticket), now >= expires {
                failure = .init(WindowPickerBroker.timeoutNote, .timeout)
            }
            let retirement = DarkenPolicy.PickerRetirement(
                ticketCurrent: wanted(), stage: failure?.stage.rawValue, shareRemains: scopedShare != nil,
                replacing: scopedShare != nil, locked: lockReading.locked)
            var retired = false
            let end = DarkenPolicy.retirePicker(retirement) {
                retired = pickerBroker.fail(ticket, note: failure?.note, now: now)
                return retired
            }
            if retired {
                print(AgentAppReveal.failureLine("selection", failure: failure))
            }
            if let end {
                noteDarkenTerminalRestoration(end: end, shareRemains: retirement.shareRemains,
                                             replacing: retirement.replacing, desktopStart: false)
            }
            endHeldMicrophoneRoute()
        }
        pickerChanged()
        return granted
    }

    /// A new session of the pinned device that changed window takes its one handoff, over the same route.
    private func claimPickerHandoff(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        guard pickerKey(for: id) != nil, let route = routes[id], let key = route.fingerprint,
              pickerBroker.handoffKey == key else { return }
        let limit = pickerHandoffRoute?.controls
        let taken = pickerBroker.takeHandoff(for: key, route: Self.handoffRoute(route), now: pickerNow)
        pickerHandoffRoute = nil
        guard let (source, ticket, revealedWindow) = taken else {
            endHeldMicrophoneRoute()
            pickerChanged()
            return
        }
        if microphoneRouteHold?.key == key { microphoneRouteHold?.claim = ticket }
        startPick(ticket) { [weak self] in
            _ = await self?.grantPicked(source, ticket: ticket, to: connection, limit: limit, revealedWindow: revealedWindow)
        }
    }
}

// MARK: Host-approved Virtual Desktop

extension StreamCoordinator {
    /// `inherited`: a later revision of the same owner and connection took the pick over. Its stream
    /// finishes or fails the ticket, so this caller reports nothing.
    private enum VirtualDesktopVerdict { case scoped, granted, denied(String), inherited }

    private func virtualDesktopRequest(bundleID: String, connection: NWConnection, owner pinned: UInt64? = nil) -> VirtualDesktopMode.Request {
        let id = ObjectIdentifier(connection)
        let who = routes[id]?.fingerprint.map(Base64URL.encode) ?? ""
        return VirtualDesktopMode.Request(
            approval: virtualDesktopApproval,
            paired: sessionPaired(id),
            recipient: who,
            peerGeneration: virtualDesktopHellos[id] === connection ? VirtualDesktopMode.helloGeneration : nil,
            bundleID: bundleID,
            locked: lockReading.locked,
            offConsole: lockReading == .offConsole,
            revoked: revoked.contains(id),
            connected: connections[id] === connection && connection.state == .ready,
            owner: pinned ?? virtualDesktopOwners[id] ?? 0)
    }

    /// A new owner for each explicit start. The previous owner stays retired.
    private func pinVirtualDesktopOwner(_ id: ObjectIdentifier) -> UInt64 {
        let next = virtualDesktopNextOwner
        virtualDesktopNextOwner &+= 1
        if virtualDesktopNextOwner == 0 { virtualDesktopNextOwner = 1 }
        virtualDesktopOwners[id] = next
        return next
    }

    private func virtualDesktopOwned(by id: ObjectIdentifier) -> Bool {
        guard let owner = virtualDesktopOwners[id], owner != 0 else { return false }
        if virtualDesktopHost.session?.owner == owner { return true }
        return virtualDesktopAttempt?.owner == owner && virtualDesktopAttemptConnection?.id == id
    }

    private static func connectionToken(_ connection: NWConnection) -> UInt64 {
        UInt64(UInt(bitPattern: ObjectIdentifier(connection)))
    }

    private func virtualDesktopStill(_ fence: VirtualDesktopMode.AttemptFence, connection: NWConnection) -> Bool {
        let id = ObjectIdentifier(connection)
        let epoch = fence.epoch == nil ? nil : virtualDesktopEpoch
        let ownTicket = virtualDesktopTicketByRevision[fence.revision]
        // A pick this revision took over from the start it replaced keeps its original ticket, and that
        // ticket's own deadline and identity bind this revision until it publishes.
        let owedTicket = virtualDesktopPickOwed[fence.revision]
        return VirtualDesktopMode.attemptCurrent(
            fence, stop: virtualDesktopStop, approval: virtualDesktopApproval,
            lockRevision: lockGate.snapshot.revision, paired: sessionPaired(id),
            connected: connections[id] === connection && connection.state == .ready,
            revoked: revoked.contains(id), locked: lockReading.locked, offConsole: lockReading == .offConsole,
            epoch: epoch)
            && VirtualDesktopMode.attemptOwns(fence, connection: Self.connectionToken(connection),
                                              liveRevision: virtualDesktopAttempt?.revision)
            && virtualDesktopHellos[id] === connection && virtualDesktopForeground?() == true
            && VirtualDesktopMode.pickHolds(own: ownTicket.map { pickerBroker.canPublish($0, now: pickerNow) },
                                            owed: owedTicket.map { pickerBroker.canPublish($0, now: pickerNow) })
    }

    private func makeVirtualDesktopFence(owner: UInt64, connection: NWConnection,
                                         ticket: WindowPickerBroker.Ticket?) -> VirtualDesktopMode.AttemptFence {
        let revision = virtualDesktopAttemptSerial
        virtualDesktopAttemptSerial &+= 1
        if virtualDesktopAttemptSerial == 0 { virtualDesktopAttemptSerial = 1 }
        if let ticket { virtualDesktopTicketByRevision[revision] = ticket }
        return VirtualDesktopMode.AttemptFence(owner: owner, stop: virtualDesktopStop,
                                               approval: virtualDesktopApproval,
                                               lockRevision: lockGate.snapshot.revision, epoch: nil,
                                               ticket: ticket?.id.uuidString ?? "",
                                               connection: Self.connectionToken(connection), revision: revision)
    }

    /// A viewport or a capture restart replaces the live attempt. When that attempt still owes a picker
    /// its outcome and its picked window is already the placed one, the debt moves to this revision:
    /// the pick is granted or refused with the stream that replaced the start.
    private func adoptVirtualDesktopAttempt(_ fence: VirtualDesktopMode.AttemptFence) {
        let replaced = virtualDesktopAttempt
        virtualDesktopAttempt = fence
        guard let replaced else { return }
        let started = virtualDesktopPickReady.contains(replaced.revision) ? virtualDesktopTicketByRevision[replaced.revision] : nil
        let carried = virtualDesktopPickOwed[replaced.revision]
        guard let owed = carried ?? started,
              VirtualDesktopMode.successorInheritsPick(replaced: replaced, owner: fence.owner, connection: fence.connection,
                                                       successorHasTicket: !fence.ticket.isEmpty, replacedOwesPick: true) else { return }
        virtualDesktopPickOwed[replaced.revision] = nil
        virtualDesktopPickOwed[fence.revision] = owed
        if carried == nil { virtualDesktopPickHandedOff.insert(owed.id) }
    }

    /// The outcome of a pick this revision took over. Nothing when a newer revision took it on, or it is settled.
    private func settleVirtualDesktopPick(_ revision: UInt64, granted: Bool) {
        guard let ticket = virtualDesktopPickOwed.removeValue(forKey: revision) else { return }
        if granted {
            pickerBroker.finish(ticket)
        } else {
            let note = String(describing: VirtualDesktopMode.Reason.provenance)
            if pickerBroker.fail(ticket, note: note, now: pickerNow) {
                print("Choose App: Virtual Desktop refused the selection. \(note)")
            }
        }
        pickerChanged()
    }

    /// The session ended with picks still owed. Each is refused once, by its ticket.
    private func failOwedVirtualDesktopPicks(note: String) {
        let owed = virtualDesktopPickOwed
        virtualDesktopPickOwed.removeAll()
        virtualDesktopPickReady.removeAll()
        guard !owed.isEmpty else { return }
        for ticket in owed.values where pickerBroker.fail(ticket, note: note, now: pickerNow) {
            print("Choose App: Virtual Desktop refused the selection. \(note)")
        }
        // The lists go out after the stop that called this has finished, not from the middle of it.
        Task { @MainActor [weak self] in self?.pickerChanged() }
    }

    private func virtualDesktopChoices(_ choices: [WindowPickerState.Choice]?, for id: ObjectIdentifier,
                                      connection: NWConnection?) -> [WindowPickerState.Choice]? {
        guard var choices, let connection else { return choices }
        let approval = virtualDesktopApproval.normalized()
        let who = routes[id]?.fingerprint.map(Base64URL.encode)
        guard approval.enabled, who == approval.recipient, virtualDesktopHellos[id] === connection else { return choices }
        for index in choices.indices {
            guard let bundle = choices[index].bundleID, approval.bundleIDs.contains(bundle) else { continue }
            choices[index].virtualDesktop = VirtualDesktopMode.helloGeneration
        }
        return choices
    }

    /// Starts or refuses a dedicated display for this exact connection. `.scoped` means the existing
    /// one-window path. A refusal does not open that path and does not capture a physical display.
    private func consumeVirtualDesktop(_ source: WindowPickerBroker.Source, connection: NWConnection,
                                       ticket: WindowPickerBroker.Ticket?, open override: URL? = nil,
                                       revealed: WindowInfo? = nil,
                                       foreground: (@Sendable () -> Bool)? = nil) async -> VirtualDesktopVerdict {
        if viewerModes[ObjectIdentifier(connection)] != nil { return .scoped }
        let verdict = await startVirtualDesktop(source, connection: connection, ticket: ticket, open: override,
                                               revealed: revealed, foreground: foreground)
        // A viewport or a capture restart of the same owner replaced this start after its window was placed.
        // What this start returns is that it was replaced, which is not the pick's outcome.
        if let ticket, virtualDesktopPickHandedOff.remove(ticket.id) != nil { return .inherited }
        return verdict
    }

    private func startVirtualDesktop(_ source: WindowPickerBroker.Source, connection: NWConnection,
                                     ticket: WindowPickerBroker.Ticket?, open override: URL?,
                                     revealed: WindowInfo?, foreground: (@Sendable () -> Bool)?) async -> VirtualDesktopVerdict {
        guard scopedWindowMode else { return .scoped }
        let revealedBundle = revealed?.bundleID ?? ""
        let bundleID = revealedBundle.isEmpty ? source.bundleID : revealedBundle
        let exactWindow = revealed?.id ?? source.windowID
        var url = override ?? Self.virtualDesktopLaunchURL(source)
        if revealed != nil { url = nil }
        let id = ObjectIdentifier(connection)
        let fingerprint = routes[id]?.fingerprint.map(Base64URL.encode) ?? ""
        let sameGrant = virtualDesktopHost.session?.recipient == fingerprint
            && publication.grant?.recipient == id
            && virtualDesktopOwners[id] == virtualDesktopHost.session?.owner
        let owner = sameGrant ? virtualDesktopHost.session!.owner : pinVirtualDesktopOwner(id)
        let first = virtualDesktopHost.decide(virtualDesktopRequest(bundleID: bundleID, connection: connection, owner: owner))
        guard first != .scoped else {
            retireVirtualDesktopAttempt(owner)
            return .scoped
        }
        if case .deny(let reason) = first {
            retireVirtualDesktopAttempt(owner)
            return .denied(String(describing: reason))
        }
        guard let foreground, foreground(), !Task.isCancelled,
              !sameGrant || virtualDesktopForeground?() == true else {
            retireVirtualDesktopAttempt(owner)
            return .denied(String(describing: VirtualDesktopMode.Reason.staleOwner))
        }
        let fence = makeVirtualDesktopFence(owner: owner, connection: connection, ticket: ticket)
        virtualDesktopForeground = foreground
        virtualDesktopAttempt = fence
        virtualDesktopAttemptConnection = (id, connection, ticket, exactWindow)
        defer {
            // This revision's own entries go when it ends, whoever the live attempt is by then.
            virtualDesktopTicketByRevision[fence.revision] = nil
            virtualDesktopPickReady.remove(fence.revision)
            let live = virtualDesktopAttempt
            if live?.revision == fence.revision, live?.connection == fence.connection,
               live?.ticket == fence.ticket, live?.epoch == fence.epoch {
                virtualDesktopAttempt = nil
                virtualDesktopAttemptConnection = nil
                if scopedShare == nil, virtualDesktopGrant == nil, virtualDesktopCurtainHandoff {
                    virtualDesktopCurtainHandoff = false
                    endVirtualDesktopCurtain(reason: .provenance, recipient: id)
                }
            }
        }
        // Declared after the cleanup above, so it runs first, while this revision is still the live one.
        var disarmed = false
        defer { if disarmed { resumeVerifiedCapture(after: fence) } }
        guard virtualDesktopStill(fence, connection: connection) else {
            retireVirtualDesktopAttempt(owner)
            return .denied(String(describing: VirtualDesktopMode.Reason.staleOwner))
        }
        let request = virtualDesktopRequest(bundleID: bundleID, connection: connection, owner: owner)
        switch virtualDesktopHost.decide(request) {
        case .scoped:
            retireVirtualDesktopAttempt(owner)
            return .scoped
        case .deny(let reason):
            retireVirtualDesktopAttempt(owner)
            return .denied(String(describing: reason))
        case .virtualDesktop: break
        }
        if let share = scopedShare {
            guard share.publication.recipient == id, share.connection === connection else {
                retireVirtualDesktopAttempt(owner)
                return .denied(String(describing: VirtualDesktopMode.Reason.staleOwner))
            }
            let outgoing = capture.currentStream
            virtualDesktopCurtainHandoff = true
            stopScopedShare(reason: "virtualDesktop.handoff", windowSwitch: false, keepConnection: true)
            // This attempt ended the ordinary grant. Retire its status and callback before any
            // candidate lookup can fail or another capture can take the slot.
            capture.revokeStarts()
            streamCallbackEpoch = UUID()
            active = .none
            encoder = nil
            lastParameterSets = nil
            server.resetForNewStream()
            let deadline = Date().addingTimeInterval(2)
            while scopedCleanup, Date() < deadline {
                guard virtualDesktopStill(fence, connection: connection) else { break }
                try? await Task.sleep(for: .milliseconds(20))
            }
            if capture.currentStream === outgoing {
                await capture.stop(owned: outgoing)
                capture.clearFrameHandler(owned: outgoing)
            }
            guard virtualDesktopStill(fence, connection: connection), scopedShare == nil, !scopedCleanup else {
                retireVirtualDesktopAttempt(owner)
                return .denied("A share is still ending.")
            }
        }
        guard let surface = virtualDesktopSurface(for: connection) else {
            retireVirtualDesktopAttempt(owner)
            return .denied(String(describing: VirtualDesktopMode.Reason.displayUnavailable))
        }
        if url != nil, exactWindow != 0 {
            retireVirtualDesktopAttempt(owner)
            return .denied(String(describing: VirtualDesktopMode.Reason.unapprovedWindow))
        }
        let minimized = if case .minimized = source.kind { true } else { false }
        if revealed == nil, exactWindow != 0, !synthetic, !minimized {
            let (choice, _) = await pickedChoice(source, wanted: { [weak self] in
                self?.virtualDesktopStill(fence, connection: connection) == true
            })
            guard let choice, choice.id == exactWindow, virtualDesktopStill(fence, connection: connection) else {
                retireVirtualDesktopAttempt(owner)
                return .denied(source.kind == .offscreen ? "Show this window on the Mac, then choose it again."
                    : String(describing: VirtualDesktopMode.Reason.unapprovedWindow))
            }
        }
        if let path = source.launchPath, revealed == nil, exactWindow == 0 {
            if case .closedApp = source.kind {
                guard let key = ticket?.key, let record = verifiedLastSharedApp(for: key),
                      record.bundleID == source.bundleID, record.bundlePath == path else {
                    retireVirtualDesktopAttempt(owner)
                    return .denied(String(describing: VirtualDesktopMode.Reason.unapprovedWindow))
                }
            }
            guard let verified = Self.verifyClosedAppBundle(bundleID: source.bundleID, bundlePath: path),
                  verified.url.path == path else {
                retireVirtualDesktopAttempt(owner)
                return .denied(String(describing: VirtualDesktopMode.Reason.unapprovedWindow))
            }
            url = verified.url
        }
        // A running row names one process. Its own bundle is opened, and Workspace must hand that process back.
        var rowPID: Int32 = 0
        if override == nil, revealed == nil, exactWindow == 0, case .app = source.kind, source.pid > 0 {
            guard let named = NSRunningApplication(processIdentifier: source.pid), !named.isTerminated,
                  source.launched.matches(named), (named.bundleIdentifier ?? "") == source.bundleID,
                  let own = named.bundleURL else {
                retireVirtualDesktopAttempt(owner)
                return .denied(String(describing: VirtualDesktopMode.Reason.unapprovedWindow))
            }
            url = own
            rowPID = source.pid
        }
        let replacingLive = virtualDesktopHost.session?.owner == owner
        if replacingLive {
            invalidateVerifiedCapture()
            disarmed = true
        }
        var placedPID = revealed == nil ? source.pid : Int32(0)
        // The launch the pick named goes with the PID to the placement, which reads it again before it
        // moves anything. A row with no process has none until the helper that owns its window is known.
        var placedLaunch: WindowOwnerLaunch? = revealed == nil && source.pid > 0 ? source.launched : nil
        if let url, exactWindow == 0, source.pid == -1 {
            // Opening may return the pid -1 app. launchedProcess does not accept that pid.
            // The helper that owns the window is resolved when the window is placed.
            _ = await openApprovedApp(url)
            guard virtualDesktopStill(fence, connection: connection) else {
                return .denied(String(describing: VirtualDesktopMode.Reason.staleOwner))
            }
        } else if let url, exactWindow == 0 {
            guard let app = await openApprovedApp(url),
                  VirtualDesktopMode.launchedProcess(bundleURL: url, returnedURL: app.bundleURL,
                                                    pid: app.processIdentifier, terminated: app.isTerminated,
                                                    identityMatches: WindowOwnerLaunch(app: app)?.matches(app) == true,
                                                    bundleID: source.bundleID, returnedBundleID: app.bundleIdentifier ?? ""),
                  rowPID == 0 || VirtualDesktopMode.rowProcess(rowPID: rowPID, returnedPID: app.processIdentifier,
                                                               rowIdentityMatches: source.launched.matches(app)) else {
                retireVirtualDesktopAttempt(owner)
                return .denied(String(describing: VirtualDesktopMode.Reason.unapprovedWindow))
            }
            placedPID = app.processIdentifier
            placedLaunch = WindowOwnerLaunch(app: app)
            guard placedLaunch != nil else {
                retireVirtualDesktopAttempt(owner)
                return .denied(String(describing: VirtualDesktopMode.Reason.unapprovedWindow))
            }
            guard virtualDesktopStill(fence, connection: connection) else {
                return .denied(String(describing: VirtualDesktopMode.Reason.staleOwner))
            }
        }
        if revealed == nil, case .minimized = source.kind {
            guard virtualDesktopStill(fence, connection: connection),
                  let ownerApp = NSRunningApplication(processIdentifier: source.pid),
                  source.launched.matches(ownerApp),
                  source.ownsProcess(bundle: ownerApp.bundleIdentifier),
                  ScopedReveal.unminimize(pid: source.pid, title: source.title) else {
                return .denied(String(describing: VirtualDesktopMode.Reason.unapprovedWindow))
            }
        }
        if let live = virtualDesktopHost.session, live.owner == owner {
            guard await retargetVirtualDesktop(request, bundleID: bundleID, exact: exactWindow, surface: surface, fence: fence, connection: connection, pid: placedPID, launch: placedLaunch, fallbackTitle: revealed?.title ?? source.title) else {
                return .denied(String(describing: VirtualDesktopMode.Reason.provenance))
            }
            disarmed = false
            return .granted
        }
        guard virtualDesktopHost.session == nil else {
            retireVirtualDesktopAttempt(owner)
            return .denied(String(describing: VirtualDesktopMode.Reason.staleOwner))
        }
        guard let started = await virtualDesktopHost.open(request, homes: [:], synthetic: synthetic, surface: surface, still: { [weak self] in
            guard let self else { return false }
            return self.virtualDesktopStill(fence, connection: connection)
        }, mayCreate: {
            loadCreateLatchIfNeeded()
            guard !createLatch.held, displayLedger.mayCreate,
                  case .known(let census, _) = headlessCensus() else { return false }
            return census.functioningPhysical > 0
        }, onActualCreate: noteCreate) else {
            retireVirtualDesktopAttempt(owner)
            return .denied(String(describing: VirtualDesktopMode.Reason.displayUnavailable))
        }
        guard virtualDesktopStill(fence, connection: connection) else {
            releaseVirtualDesktopAcquisition(started.grant, owner: owner, revision: fence.revision)
            return .denied(String(describing: VirtualDesktopMode.Reason.staleOwner))
        }
        let placed = url == nil
            ? placeOneVirtualDesktopWindow(bundleID, exact: exactWindow, pid: placedPID, launch: placedLaunch, on: virtualDesktopHost.captureRect, fallbackTitle: revealed?.title ?? source.title)
            : await waitForOneVirtualDesktopWindow(bundleID, on: virtualDesktopHost.captureRect, fence: fence, connection: connection, pid: placedPID, launch: placedLaunch, fallbackTitle: revealed?.title ?? source.title)
        guard let placed, virtualDesktopContentsAllowed(bundleID) else {
            releaseVirtualDesktopAcquisition(started.grant, owner: owner, revision: fence.revision)
            return .denied(String(describing: VirtualDesktopMode.Reason.unapprovedWindow))
        }
        guard virtualDesktopStill(fence, connection: connection) else {
            releaseVirtualDesktopAcquisition(started.grant, owner: owner, revision: fence.revision)
            return .denied(String(describing: VirtualDesktopMode.Reason.staleOwner))
        }
        let grant = ScopedPublication.Grant(generation: started.grant, recipient: id, clipboard: false,
                                            microphone: false, control: started.control, appAudio: false,
                                            verifiedSurface: true)
        publication.prepare(grant)
        guard publication.activate(started.grant), virtualDesktopStill(fence, connection: connection) else {
            releaseVirtualDesktopAcquisition(started.grant, owner: owner, revision: fence.revision)
            return .denied(String(describing: VirtualDesktopMode.Reason.displayUnavailable))
        }
        virtualDesktopGrant = started.grant
        if ticket != nil { virtualDesktopPickReady.insert(fence.revision) }
        do {
            let scale = CGFloat(surface.scale)
            let crop = placed.local
            let width = max(16, Int((crop.width * scale).rounded()))
            let height = max(16, Int((crop.height * scale).rounded()))
            let filter = try await virtualDesktopFilter(displayID: started.displayID, window: placed.windowID,
                                                        local: crop, scale: surface.scale)
            guard virtualDesktopStill(fence, connection: connection), virtualDesktopGrant == started.grant else { throw CancellationError() }
            // No source rectangle: the filter is the window, not a crop of the display it is laid out on.
            try await startPipeline(source: .window(placed.windowID), filter: filter, sourceRect: nil, displayScale: scale,
                                    width: width, height: height, describe: "Virtual Desktop",
                                    title: bundleID, kind: .window, picture: .verifiedSurface,
                                    scopedGeneration: started.grant, negotiatedFPS: surface.fps, scopedStillWanted: { [weak self] in
                                        guard let self else { return false }
                                        return self.virtualDesktopStill(fence, connection: connection)
                                            && self.virtualDesktopHost.framesAllowed()
                                    })
            // Catalog materialization and the live reads finish before the original ticket is checked
            // again. That check is the last step before the binding opens. A throw below never reports
            // the start granted; a successor that already took the ticket settles it.
            let stagedCatalog = stagedVirtualDesktopCatalog()
            let catalogDelivery = virtualDesktopCatalogDelivery(to: connection, window: stagedCatalog)
            let contentsAllowed = virtualDesktopContentsAllowed(bundleID)
            let placedCrop = readVirtualDesktopCrop()
            let framesAllowed = virtualDesktopHost.framesAllowed()
            let epoch = virtualDesktopEpoch
            guard let epoch, framesAllowed else {
                releaseVirtualDesktopAcquisition(started.grant, owner: owner, revision: fence.revision)
                return .denied(String(describing: VirtualDesktopMode.Reason.displayUnavailable))
            }
            guard contentsAllowed, let placedCrop else {
                releaseVirtualDesktopAcquisition(started.grant, owner: owner, revision: fence.revision)
                return .denied(String(describing: VirtualDesktopMode.Reason.provenance))
            }
            guard virtualDesktopGrant == started.grant,
                  virtualDesktopStill(fence, connection: connection) else { throw CancellationError() }
            guard publishCommittedVirtualDesktop(epoch: epoch, crop: placedCrop, window: placed.windowID,
                                                 fence: fence, staged: stagedCatalog, delivery: catalogDelivery,
                                                 generation: started.grant, connection: connection) else {
                releaseVirtualDesktopAcquisition(started.grant, owner: owner, revision: fence.revision)
                return .denied(String(describing: VirtualDesktopMode.Reason.provenance))
            }
        } catch {
            releaseVirtualDesktopAcquisition(started.grant, owner: owner, revision: fence.revision)
            return .denied(String(describing: VirtualDesktopMode.Reason.displayUnavailable))
        }
        return .granted
    }

    private func openApprovedApp(_ url: URL) async -> NSRunningApplication? {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        return await withCheckedContinuation { (done: CheckedContinuation<NSRunningApplication?, Never>) in
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, error in
                done.resume(returning: error == nil ? app : nil)
            }
        }
    }

    /// The capture source is the selected window itself (`desktopIndependentWindow`), the filter the
    /// ordinary one-window share uses. The dedicated display stays the surface the window is laid out
    /// on; it is not what is captured. A display filter with a crop shows whatever is inside the crop
    /// when a frame is composed, and that could not be tied to the window. This filter can show nothing else.
    /// The window ScreenCaptureKit lists has to be the placed one, where it was placed, on the listed
    /// dedicated display, drawn at the surface's own scale. Anything else is no capture at all.
    private func virtualDesktopFilter(displayID: UInt32, window id: UInt32, local: CGRect, scale: Int) async throws -> SCContentFilter? {
        if synthetic { return nil }
        guard id != 0, displayID != 0 else { throw CancellationError() }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard content.displays.contains(where: { $0.displayID == displayID }) else { throw CancellationError() }
        let listed = content.windows.filter { $0.windowID == id }
        guard listed.count == 1, let window = listed.first else { throw CancellationError() }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        guard VirtualDesktopMode.filterTarget(window: window.windowID, placed: virtualDesktopWindow.id,
                                              frame: window.frame,
                                              expected: VirtualDesktopMode.boundFrame(local, on: virtualDesktopHost.captureRect),
                                              filterScale: Double(filter.pointPixelScale), surfaceScale: scale) else {
            throw CancellationError()
        }
        return filter
    }

    private struct PlacedVirtualWindow {
        var windowID: UInt32
        var local: CGRect
    }

    /// Moves one approved window and reads its frame back. Several windows, a failed move,
    /// or a frame that is not the one asked for is a refusal. The original display and frame
    /// are recorded before the first Accessibility write.
    private func placeOneVirtualDesktopWindow(_ bundle: String, exact: UInt32, pid: Int32, launch: WindowOwnerLaunch?, on display: CGRect, fallbackTitle: String) -> PlacedVirtualWindow? {
        guard display.width > 1, display.height > 1 else { return nil }
        if synthetic {
            let frame = CGRect(x: display.minX + 8, y: display.minY + 8, width: min(80, display.width - 16), height: min(60, display.height - 16))
            guard let local = VirtualDesktopMode.localCrop(frame, display: display) else { return nil }
            virtualDesktopElement = nil
            virtualDesktopBoundCrop = local
            virtualDesktopWindow = (exact == 0 ? 1 : exact, local)
            let title = fallbackTitle.isEmpty ? bundle : fallbackTitle
            virtualDesktopPresented = (title: title, app: bundle, bundle: bundle)
            return PlacedVirtualWindow(windowID: virtualDesktopWindow.id, local: local)
        }
        guard let snaps = virtualDesktopHost.inventory() else { return nil }
        var ownerPID = pid
        var ownerLaunch = launch
        if ownerPID == -1 {
            // The choice names an app with no process id. The window belongs to the helper, and that
            // process is resolved before sourceWindow and placementOwner. launchedProcess is not asked
            // to accept pid -1, and NSRunningApplication(processIdentifier: -1) is not used.
            guard let resolved = VirtualDesktopMode.windowProcess(snaps, approved: bundle, exact: exact),
                  let app = NSRunningApplication(processIdentifier: resolved),
                  let resolvedLaunch = WindowOwnerLaunch(app: app) else { return nil }
            ownerPID = resolved
            ownerLaunch = resolvedLaunch
        }
        guard let window = VirtualDesktopMode.sourceWindow(snaps, approved: bundle, exact: exact == 0 ? nil : exact, pid: ownerPID == 0 ? nil : ownerPID),
              let element = WindowSizer.uniqueAXWindow(pid: window.pid, frame: window.frame) else { return nil }
        // The launch the pick verified came here with the PID, through any wait. It is read again now, and
        // nothing below suspends before the Accessibility move. The same PID from another launch is refused,
        // on a first placement as on a later one. With no launch carried, the process whose window is
        // already placed still has to be the launch that was recorded for it.
        let carried = ownerLaunch ?? (window.pid == virtualDesktopPID ? virtualDesktopLaunch : nil)
        let owner = NSRunningApplication(processIdentifier: window.pid)
        guard VirtualDesktopMode.placementOwner(expectedPID: ownerPID, windowPID: window.pid, launchCarried: carried != nil,
                                                launchMatches: carried.map { known in owner.map { known.matches($0) } ?? false } ?? false) else { return nil }
        let holding = Self.displayID(containing: window.frame)
        let destination = VirtualDesktopMode.placed(window.frame, from: CGDisplayBounds(holding), to: display)
        // One record per window. A window that already has a home keeps it, and the display it was on.
        let known = virtualDesktopPlacements.firstIndex { $0.placement.windowID == window.id && $0.placement.pid == window.pid }
        let before = known.map { virtualDesktopPlacements[$0] }
        let home = VirtualDesktopMode.firstHome(recorded: before?.placement.originalFrame, current: window.frame)
        let placement = WindowSizer.Placement(windowID: window.id, pid: window.pid, element: element, originalFrame: home,
                                             appName: bundle, title: "")
        let index: Int
        if let known {
            index = known
            virtualDesktopPlacements[index].placement = placement
        } else {
            virtualDesktopPlacements.append((placement, holding, destination, false))
            index = virtualDesktopPlacements.count - 1
        }
        let wrote = sizer.move(placement, to: destination) == .success
        let readBack = Self.liveBounds(of: window.id)
        let verified = VirtualDesktopMode.placementVerified(asked: destination, readBack: readBack)
        guard VirtualDesktopMode.placementKept(homeRecorded: true, writesSucceeded: wrote, readBackMatches: verified),
              let readBack, let local = VirtualDesktopMode.localCrop(readBack, display: display) else {
            if let before {
                // A later placement failed. The window goes back to the frame that was last read back, and
                // the record says so. If that cannot be read back either, the first home is restored at the end.
                var rolledBack = false
                if before.landed {
                    let restored = sizer.move(placement, to: before.placed) == .success
                    rolledBack = restored && VirtualDesktopMode.placementVerified(asked: before.placed, readBack: Self.liveBounds(of: window.id))
                }
                let now = VirtualDesktopMode.replaced(previous: before.placed, asked: destination, verified: false,
                                                      rollbackConfirmed: rolledBack)
                virtualDesktopPlacements[index].placed = now.placed
                virtualDesktopPlacements[index].landed = now.landed
                return nil
            }
            let current = Self.liveBounds(of: window.id) ?? destination
            let target = VirtualDesktopMode.restoreTarget(original: window.frame, originalDisplayAlive: CGDisplayIsActive(holding) != 0,
                                                         placed: destination, current: current, fallback: CGDisplayBounds(CGMainDisplayID()))
            var confirmed = false
            if let target {
                let restored = sizer.move(placement, to: target) == .success
                confirmed = restored && VirtualDesktopMode.placementVerified(asked: target, readBack: Self.liveBounds(of: window.id))
            }
            let keepHome = VirtualDesktopMode.failedPlacementKeepsHome(readBackMatches: verified)
                && VirtualDesktopMode.homeRecordKept(confirmed: confirmed, userMoved: false)
            if !keepHome { virtualDesktopPlacements.remove(at: index) }
            return nil
        }
        let now = VirtualDesktopMode.replaced(previous: before?.placed ?? destination, asked: destination, verified: true,
                                              rollbackConfirmed: false)
        virtualDesktopPlacements[index].placed = now.placed
        virtualDesktopPlacements[index].landed = now.landed
        virtualDesktopLaunch = carried ?? NSRunningApplication(processIdentifier: window.pid).flatMap { WindowOwnerLaunch(app: $0) }
        virtualDesktopPID = window.pid
        virtualDesktopElement = element
        virtualDesktopBoundCrop = local
        virtualDesktopWindow = (window.id, local)
        let axTitle = Self.axTitle(element)
        let app = NSRunningApplication(processIdentifier: window.pid)?.localizedName ?? bundle
        let title = axTitle.isEmpty ? (fallbackTitle.isEmpty ? app : fallbackTitle) : axTitle
        virtualDesktopPresented = (title: title, app: app, bundle: window.bundleID)
        return PlacedVirtualWindow(windowID: window.id, local: local)
    }

    private static func axTitle(_ element: AXUIElement) -> String {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &value) == .success,
              let text = value as? String else { return "" }
        return text
    }

    private static func virtualDesktopLaunchURL(_ source: WindowPickerBroker.Source) -> URL? {
        switch source.kind {
        case .window, .minimized, .offscreen: return nil
        case .app: return NSWorkspace.shared.urlForApplication(withBundleIdentifier: source.bundleID)
        case .closedApp(let path), .installedApp(let path): return URL(fileURLWithPath: path)
        }
    }

    private func retireVirtualDesktopAttempt(_ owner: UInt64) {
        if virtualDesktopHost.session?.owner == owner { return }
        virtualDesktopHost.bookRetire(owner)
    }

    /// An Apps action waits for the one standard window the launch reveals. Several windows is a refusal.
    private func waitForOneVirtualDesktopWindow(_ bundle: String, on display: CGRect,
                                                fence: VirtualDesktopMode.AttemptFence,
                                                connection: NWConnection, pid: Int32, launch: WindowOwnerLaunch?,
                                                fallbackTitle: String) async -> PlacedVirtualWindow? {
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            guard virtualDesktopStill(fence, connection: connection) else { return nil }
            if let placed = placeOneVirtualDesktopWindow(bundle, exact: 0, pid: pid, launch: launch, on: display, fallbackTitle: fallbackTitle) { return placed }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    private func virtualDesktopContentsAllowed(_ bundle: String) -> Bool {
        if synthetic, virtualDesktopWindow.id != 0 { return true }
        guard let snaps = virtualDesktopHost.windows(on: virtualDesktopHost.captureRect) else { return false }
        return VirtualDesktopMode.contentsAllowed(snaps, approved: bundle, ownBundle: Bundle.main.bundleIdentifier ?? "",
                                                  on: virtualDesktopHost.captureRect, exact: virtualDesktopWindow.id)
    }

    private func virtualDesktopSurface(for connection: NWConnection) -> VirtualDesktopMode.Surface? {
        let id = ObjectIdentifier(connection)
        guard let viewport = virtualDesktopViewports[id].flatMap({ $0.connection === connection ? $0.viewport : nil })
                ?? scopedViewports[id].flatMap({ $0.connection === connection ? $0.viewport : nil }) else { return nil }
        return VirtualDesktopMode.surface(width: viewport.width, height: viewport.height,
                                           turn: viewport.virtualDesktopTurn ?? 0,
                                           custom: viewport.virtualDesktopCustom == true,
                                           scale: viewport.scale, fps: min(120, max(24, viewport.fps ?? 60)))
    }

    private func stagedVirtualDesktopCatalog() -> (id: UInt32, local: CGRect, title: String, app: String, bundle: String) {
        (id: virtualDesktopWindow.id, local: virtualDesktopWindow.local, title: virtualDesktopPresented.title,
         app: virtualDesktopPresented.app, bundle: virtualDesktopPresented.bundle)
    }

    private struct VirtualDesktopCatalogDelivery {
        var message: StreamMessage
        var offer: UUID?
        var listLock: LockGate.Snapshot
        var uploadGrant: UUID?
    }

    /// Builds one catalog from the window it is given. Callers that have not opened a binding pass the
    /// staged window and keep the message until the binding is open. The generic sender passes the
    /// committed window, so a picker expiry cannot publish a candidate.
    private func virtualDesktopCatalogDelivery(to connection: NWConnection,
                                               window: (id: UInt32, local: CGRect, title: String, app: String, bundle: String)) -> VirtualDesktopCatalogDelivery {
        let id = ObjectIdentifier(connection)
        let snapshot = lockGate.snapshot
        var list = scopedList(share: nil, for: id, at: snapshot)
        if window.id != 0 {
            let info = WindowInfo(id: window.id, title: window.title, appName: window.app, bundleID: window.bundle,
                                  width: Int(window.local.width.rounded()), height: Int(window.local.height.rounded()))
            list.windows = [info]
            list.active = .window(window.id)
        }
        list.scopedWindow = true
        list.virtualDesktop = VirtualDesktopMode.helloGeneration
        if let grant = publication.grant, grant.verifiedSurface, grant.control, grant.recipient == id,
           grant.generation == virtualDesktopGrant, connections[id] === connection, !snapshot.reading.locked {
            list.keyRepeat = KeyRepeat.generation
        }
        list.clipboard = nil
        list.microphone = nil
        list.scopedMic = nil
        list.scopedAudio = nil
        list.windowPicker = pickerState(for: id)
        let offer = list.windowPicker?.offer.flatMap(UUID.init(uuidString:))
        let message = StreamMessage(kind: .windowList, timestamp: Date().timeIntervalSince1970, isKeyframe: false,
                                    payload: Wire.encode(list))
        return VirtualDesktopCatalogDelivery(message: message, offer: offer, listLock: snapshot,
                                             uploadGrant: list.uploadGrant.flatMap(UUID.init(uuidString:)))
    }

    private func sendVirtualDesktopCatalog(to connection: NWConnection, generation: UUID) {
        guard let foreground = virtualDesktopForeground else { return }
        let delivery = virtualDesktopCatalogDelivery(to: connection, window: virtualDesktopCommittedCatalog)
        server.sendScoped(delivery.message, to: connection, generation: generation, offer: delivery.offer,
                          listLock: delivery.listLock, uploadGrant: delivery.uploadGrant, viewerForeground: foreground)
    }

    private func noteVirtualDesktopContents() {
        guard let bundle = virtualDesktopHost.session?.bundleID else { return }
        // A retarget has the binding. It checks the contents itself before it arms the next one.
        guard let arm = virtualDesktopCapture, arm.armed else { return }
        closeVerifiedCapture()
        guard virtualDesktopHost.framesAllowed(), virtualDesktopContentsAllowed(bundle),
              let epoch = virtualDesktopEpoch, publishVerifiedCapture(epoch) else {
            stopVirtualDesktop(reason: .provenance, owner: virtualDesktopHost.session?.owner)
            return
        }
    }

    private func noteVirtualDesktopViewport(_ viewport: Viewport, from connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        guard publication.grant?.verifiedSurface == true, publication.grant?.recipient == id,
              connections[id] === connection, let owner = virtualDesktopHost.session?.owner,
              virtualDesktopOwners[id] == owner else { return }
        scopedViewports[id] = (connection, viewport)
        guard let surface = virtualDesktopSurface(for: connection),
              let bundle = virtualDesktopHost.session?.bundleID else { return }
        // Disarmed here, before the task that resizes the display and the window can run.
        invalidateVerifiedCapture()
        let resizing = makeVirtualDesktopFence(owner: owner, connection: connection, ticket: nil)
        adoptVirtualDesktopAttempt(resizing)
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard self.virtualDesktopStill(resizing, connection: connection) else {
                self.resumeVerifiedCapture(after: resizing)
                self.settleVirtualDesktopPick(resizing.revision, granted: false)
                return
            }
            let request = self.virtualDesktopRequest(bundleID: bundle, connection: connection, owner: owner)
            let granted = await self.retargetVirtualDesktop(request, bundleID: bundle, exact: self.virtualDesktopWindow.id,
                                                            surface: surface, fence: resizing, connection: connection, pid: self.virtualDesktopPID, launch: self.virtualDesktopLaunch, fallbackTitle: self.virtualDesktopPresented.title)
            if !granted {
                if self.virtualDesktopStill(resizing, connection: connection) {
                    self.stopVirtualDesktop(reason: .provenance, owner: owner)
                } else {
                    self.resumeVerifiedCapture(after: resizing)
                }
            }
            // A pick this revision took over ends with this revision's stream. Nothing if a newer one took it on.
            self.settleVirtualDesktopPick(resizing.revision, granted: granted)
        }
    }

    private func handleVirtualDesktopInput(_ message: StreamMessage, from connection: NWConnection,
                                           admitted: VirtualDesktopMode.InputAdmission?) {
        let id = ObjectIdentifier(connection)
        // The grant that admitted the event has ended, or another share has the connection now. The stop
        // already let go of what this sender held. The event lands nowhere, and this is where it ends:
        // the caller never hands it to another share's input.
        guard let grant = publication.grant, grant.verifiedSurface, grant.recipient == id,
              connections[id] === connection, virtualDesktopGrant == grant.generation,
              let session = virtualDesktopHost.session, session.owner == virtualDesktopOwners[id] else {
            if admitted != nil { Stats.shared.bump("vd.input.stale") }
            return
        }
        guard let event = Wire.decode(InputEvent.self, from: message.payload) else { return }
        // The grant, recipient, capture and window the network queue admitted the event under are still
        // the live ones, that binding is still armed, and the frame proof it was admitted under is still
        // the binding's. A retarget in between owns none of it, and neither does a binding that lost its
        // proof or was never proven.
        guard VirtualDesktopMode.inputOwns(admitted, sender: UInt64(UInt(bitPattern: id)),
                                           liveGrant: virtualDesktopGrant,
                                           liveRecipient: UInt64(UInt(bitPattern: grant.recipient)),
                                           liveEpoch: virtualDesktopEpoch, liveWindow: virtualDesktopWindow.id,
                                           armed: virtualDesktopCapture?.armed == true,
                                           liveProof: server.verifiedProof(epoch: virtualDesktopEpoch)) else {
            injector.stopRepeating()
            releaseOnly(event, from: id)
            return
        }
        let global = synthetic ? currentSourceRect() : virtualDesktopBoundGlobal()
        guard session.control, virtualDesktopHost.framesAllowed(), let global else {
            injector.stopRepeating()
            releaseOnly(event, from: id)
            return
        }
        let normalized: (Double, Double)?
        switch event {
        case .pointer(_, let x, let y): normalized = (x, y)
        case .scroll(let x, let y, _, _): normalized = (x, y)
        case .scrollGesture(_, let x, let y): normalized = (x, y)
        case .key, .text: normalized = nil
        default: return
        }
        if let normalized {
            guard let point = VirtualDesktopMode.globalTarget(x: normalized.0, y: normalized.1, window: global),
                  virtualDesktopPointerLive(point: point) else {
                injector.stopRepeating()
                releaseOnly(event, from: id)
                return
            }
        } else {
            guard virtualDesktopKeyboardLive() else {
                injector.stopRepeating()
                releaseOnly(event, from: id)
                return
            }
        }
        deliver(event, in: global, from: id, admitted: admitted)
    }

    private func virtualDesktopKeyboardLive() -> Bool {
        guard virtualDesktopWindow.id != 0, virtualDesktopHost.framesAllowed() else { return false }
        if synthetic { return true }
        guard let element = virtualDesktopElement,
              VirtualDesktopMode.focusAdmitted(sameElement: WindowSizer.isFocused(element, pid: virtualDesktopPID)),
              let ax = WindowSizer.frame(of: element),
              let local = VirtualDesktopMode.localCrop(ax, display: virtualDesktopHost.captureRect),
              VirtualDesktopMode.cropMatches(local, virtualDesktopBoundCrop) else { return false }
        return true
    }

    private func virtualDesktopBoundGlobal() -> CGRect? {
        let display = virtualDesktopHost.captureRect
        let local = virtualDesktopBoundCrop
        guard local.width >= 40, local.height >= 40, display.width > 1 else { return nil }
        return VirtualDesktopMode.boundFrame(local, on: display)
    }

    private func virtualDesktopPointerLive(point: CGPoint) -> Bool {
        if synthetic {
            return virtualDesktopWindow.id != 0 && virtualDesktopHost.captureRect.contains(point)
        }
        guard let bound = virtualDesktopBoundGlobal(),
              let front = Self.frontWindow(at: point),
              VirtualDesktopMode.hitTarget(front: front.id, approved: virtualDesktopWindow.id),
              VirtualDesktopMode.hitAdmitted(point: point, under: front.id, approved: virtualDesktopWindow.id,
                                             frame: bound, display: virtualDesktopHost.captureRect),
              let element = virtualDesktopElement, let ax = WindowSizer.frame(of: element),
              let local = VirtualDesktopMode.localCrop(ax, display: virtualDesktopHost.captureRect) else { return false }
        return VirtualDesktopMode.cropMatches(local, virtualDesktopBoundCrop)
    }

    private func virtualDesktopReplayRect(_ event: InputEvent) -> CGRect? {
        guard virtualDesktopHost.framesAllowed() else { return nil }
        let global = synthetic ? currentSourceRect() : virtualDesktopBoundGlobal()
        guard let global else { return nil }
        switch event {
        case .pointer(_, let x, let y), .scroll(let x, let y, _, _), .scrollGesture(_, let x, let y):
            guard let point = VirtualDesktopMode.globalTarget(x: x, y: y, window: global),
                  virtualDesktopPointerLive(point: point) else { return nil }
            return global
        case .key, .text:
            return virtualDesktopKeyboardLive() ? global : nil
        default:
            return nil
        }
    }

    private func recoverVirtualDesktopKeyframe(from connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        guard publication.grant?.verifiedSurface == true, publication.grant?.recipient == id,
              connections[id] === connection, virtualDesktopGrant != nil, let encoder else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - virtualDesktopLastKeyframe >= Self.keyframeRequestSpacing else { return }
        virtualDesktopLastKeyframe = now
        capture.recoverKeyframe(using: encoder)
    }

    /// The crop a binding may publish, read now. A synthetic capture has no window-server read.
    /// The live one is the read `publishVerifiedCapture` used to make after the ticket check.
    private func readVirtualDesktopCrop() -> CGRect? {
        guard virtualDesktopWindow.id != 0 else { return nil }
        if synthetic {
            return virtualDesktopBoundCrop.width >= 40 ? virtualDesktopBoundCrop : virtualDesktopWindow.local
        }
        guard let global = Self.liveBounds(of: virtualDesktopWindow.id),
              let local = VirtualDesktopMode.localCrop(global, display: virtualDesktopHost.captureRect),
              VirtualDesktopMode.cropMatches(local, virtualDesktopBoundCrop) else { return nil }
        return local
    }

    /// Finish the live topology and stream reads before checking permission to publish.
    private func openVerifiedCapture(epoch: UUID, crop: CGRect, arm: VirtualDesktopMode.CaptureArm?,
                                     publicationDeadline: () -> TimeInterval = { .infinity }) -> Bool {
        let window = virtualDesktopWindow.id
        guard virtualDesktopEpoch == epoch, window != 0,
              VirtualDesktopMode.bindingPublishable(arm, epoch: epoch, window: window),
              virtualDesktopHost.framesAllowed(),
              let displayID = virtualDesktopHost.session?.displayID, displayID != 0,
              let foreground = virtualDesktopForeground else { return false }
        let streamID = capture.currentStream.map { UInt64(UInt(bitPattern: ObjectIdentifier($0))) } ?? 0
        let topology = virtualDesktopHost.session?.binding.topology ?? 0
        let deadline = publicationDeadline()
        guard pickerNow < deadline,
              server.setVerifiedCapture(epoch: epoch, window: window, display: displayID, topology: topology,
                                        crop: crop, displayActive: true, stream: streamID,
                                        foreground: foreground, publishBefore: deadline) else { return false }
        virtualDesktopFrames.open(epoch)
        return true
    }

    @discardableResult
    private func publishVerifiedCapture(_ epoch: UUID) -> Bool {
        guard let crop = readVirtualDesktopCrop(),
              openVerifiedCapture(epoch: epoch, crop: crop, arm: virtualDesktopCapture) else {
            closeVerifiedCapture()
            return false
        }
        return true
    }

    private func closeVerifiedCapture() {
        virtualDesktopFrames.close()
        server.clearVerifiedCapture()
    }

    /// Disarms the binding and ends its watcher before anything that can move the window, change the
    /// display or replace the capture. Nothing publishes that epoch again until a completed start arms one.
    private func invalidateVerifiedCapture() {
        virtualDesktopCapture?.armed = false
        virtualDesktopGeometryWatch?.cancel()
        virtualDesktopGeometryWatch = nil
        closeVerifiedCapture()
    }

    /// A retarget that ended without a replacement pipeline. While it is still the live revision and the
    /// capture and window are the ones the disarmed binding named, that binding is armed again and
    /// checked. A newer revision arms its own. Anything else ends the session.
    private func resumeVerifiedCapture(after fence: VirtualDesktopMode.AttemptFence) {
        guard let session = virtualDesktopHost.session, session.owner == fence.owner,
              virtualDesktopStop == fence.stop, virtualDesktopAttempt?.revision == fence.revision else { return }
        // The live revision ended with no pipeline and there is no binding to arm again: the start it
        // replaced never armed one. Nothing else would publish this session, so it ends.
        guard let arm = virtualDesktopCapture else {
            stopVirtualDesktop(reason: .provenance, owner: session.owner)
            return
        }
        guard !arm.armed else { return }
        guard VirtualDesktopMode.bindingResumable(arm, revision: fence.revision,
                                                  liveRevision: virtualDesktopAttempt?.revision,
                                                  liveEpoch: virtualDesktopEpoch, window: virtualDesktopWindow.id) else {
            stopVirtualDesktop(reason: .provenance, owner: session.owner)
            return
        }
        virtualDesktopCapture?.armed = true
        guard virtualDesktopHost.framesAllowed(), virtualDesktopContentsAllowed(session.bundleID),
              publishVerifiedCapture(arm.epoch) else {
            stopVirtualDesktop(reason: .provenance, owner: session.owner)
            return
        }
        watchVirtualDesktopGeometry()
    }

    private func restartVirtualDesktopCapture() async {
        guard let connection = connections.first(where: { virtualDesktopOwned(by: $0.key) })?.value,
              let bundle = virtualDesktopHost.session?.bundleID,
              let owner = virtualDesktopHost.session?.owner,
              let surface = virtualDesktopSurface(for: connection) else {
            stopVirtualDesktop(reason: .provenance)
            return
        }
        invalidateVerifiedCapture()
        let fence = makeVirtualDesktopFence(owner: owner, connection: connection, ticket: nil)
        adoptVirtualDesktopAttempt(fence)
        let request = virtualDesktopRequest(bundleID: bundle, connection: connection, owner: owner)
        guard await retargetVirtualDesktop(request, bundleID: bundle, exact: virtualDesktopWindow.id,
                                           surface: surface, fence: fence, connection: connection, pid: virtualDesktopPID, launch: virtualDesktopLaunch, fallbackTitle: virtualDesktopPresented.title) else {
            if virtualDesktopStill(fence, connection: connection) {
                stopVirtualDesktop(reason: .provenance, owner: owner)
            } else {
                resumeVerifiedCapture(after: fence)
            }
            settleVirtualDesktopPick(fence.revision, granted: false)
            return
        }
        settleVirtualDesktopPick(fence.revision, granted: true)
        if let encoder { capture.recoverKeyframe(using: encoder) }
    }

    /// Same grant and owner, a new negotiated surface or a different approved window.
    /// Stop during the await does not publish the replacement.
    private func retargetVirtualDesktop(_ request: VirtualDesktopMode.Request, bundleID: String, exact: UInt32,
                                        surface: VirtualDesktopMode.Surface, fence: VirtualDesktopMode.AttemptFence,
                                        connection: NWConnection, pid: Int32, launch: WindowOwnerLaunch?,
                                        fallbackTitle: String) async -> Bool {
        invalidateVerifiedCapture()
        guard virtualDesktopStill(fence, connection: connection) else { return false }
        guard await virtualDesktopHost.applySurface(surface, still: { [weak self] in
            self?.virtualDesktopStill(fence, connection: connection) == true
        }), virtualDesktopStill(fence, connection: connection) else { return false }
        let previousID = virtualDesktopWindow.id
        if previousID != 0, exact == 0 || exact != previousID {
            settleVirtualDesktopHomes()
            guard virtualDesktopStill(fence, connection: connection) else { return false }
            guard let snaps = virtualDesktopHost.windows(on: virtualDesktopHost.captureRect) else { return false }
            let stillThere = snaps.contains { $0.id == previousID }
            guard VirtualDesktopMode.previousLeft(inventoryRead: true, stillThere: stillThere),
                  VirtualDesktopMode.retargetMayPlace(previousStillOnDisplay: stillThere) else { return false }
        }
        let placed: PlacedVirtualWindow?
        if exact == 0 {
            placed = await waitForOneVirtualDesktopWindow(bundleID, on: virtualDesktopHost.captureRect, fence: fence, connection: connection, pid: pid, launch: launch, fallbackTitle: fallbackTitle)
        } else {
            placed = placeOneVirtualDesktopWindow(bundleID, exact: exact, pid: pid, launch: launch, on: virtualDesktopHost.captureRect, fallbackTitle: fallbackTitle)
        }
        guard let placed, virtualDesktopContentsAllowed(bundleID),
              virtualDesktopHost.retarget(request, homes: [:]) != nil else { return false }
        if virtualDesktopTicketByRevision[fence.revision] != nil { virtualDesktopPickReady.insert(fence.revision) }
        let previous = virtualDesktopGrant
        invalidateVerifiedCapture()
        do {
            let scale = CGFloat(surface.scale)
            let width = max(16, Int((placed.local.width * scale).rounded()))
            let height = max(16, Int((placed.local.height * scale).rounded()))
            let filter = try await virtualDesktopFilter(displayID: virtualDesktopHost.session?.displayID ?? 0,
                                                        window: placed.windowID, local: placed.local, scale: surface.scale)
            guard virtualDesktopStill(fence, connection: connection), virtualDesktopGrant == previous else { return false }
            try await startPipeline(source: .window(placed.windowID), filter: filter, sourceRect: nil,
                                    displayScale: scale, width: width, height: height, describe: "Virtual Desktop",
                                    title: bundleID, kind: .window, picture: .verifiedSurface,
                                    scopedGeneration: previous, negotiatedFPS: surface.fps, scopedStillWanted: { [weak self] in
                                        guard let self else { return false }
                                        return self.virtualDesktopStill(fence, connection: connection)
                                            && self.virtualDesktopHost.framesAllowed()
                                    })
            // The pipeline is already the new one. The candidate catalog is built and the live contents
            // and geometry are read before the original ticket is checked. That check is the last step
            // before the binding opens. Only then is the candidate committed, sent, armed and watched.
            // Either failure, while this revision owns the attempt, ends that revision. Returning here
            // with the new capture armed lets recovery see the arm and leave it, and returning without
            // that teardown lets recovery resume the binding this capture replaced. A successor is left
            // alone. Any other miss resumes, as before. A throw never reports this retarget granted.
            let epoch = virtualDesktopEpoch
            let ownsRevision = virtualDesktopHost.session?.owner == fence.owner
                && virtualDesktopAttempt?.revision == fence.revision
            let stagedCatalog = stagedVirtualDesktopCatalog()
            let catalogDelivery = virtualDesktopCatalogDelivery(to: connection, window: stagedCatalog)
            let contentsAllowed = virtualDesktopContentsAllowed(bundleID)
            let placedCrop = readVirtualDesktopCrop()
            let framesAllowed = virtualDesktopHost.framesAllowed()
            let grantMatches = virtualDesktopGrant == previous
            let epochReady = epoch != nil
            let geometryMatches = synthetic || placedCrop != nil
            let attemptCurrent = virtualDesktopStill(fence, connection: connection)
            let ticketHolds = VirtualDesktopMode.pickHolds(
                own: virtualDesktopTicketByRevision[fence.revision].map { pickerBroker.canPublish($0, now: pickerNow) },
                owed: virtualDesktopPickOwed[fence.revision].map { pickerBroker.canPublish($0, now: pickerNow) })
            switch VirtualDesktopMode.retargetCommit(
                ticketHolds: ticketHolds,
                contentsAllowed: contentsAllowed,
                geometryMatches: geometryMatches,
                grantMatches: grantMatches,
                framesAllowed: framesAllowed,
                epochReady: epochReady,
                attemptCurrent: attemptCurrent,
                ownsRevision: ownsRevision) {
            case .resume:
                return false
            case .tearDown:
                if let grant = previous ?? virtualDesktopHost.session?.grant {
                    releaseVirtualDesktopAcquisition(grant, owner: fence.owner, revision: fence.revision)
                }
                return false
            case .commit:
                break
            }
            guard let epoch, let placedCrop,
                  publishCommittedVirtualDesktop(epoch: epoch, crop: placedCrop, window: placed.windowID,
                                                 fence: fence, staged: stagedCatalog, delivery: catalogDelivery,
                                                 generation: previous, connection: connection) else {
                if let grant = previous ?? virtualDesktopHost.session?.grant {
                    releaseVirtualDesktopAcquisition(grant, owner: fence.owner, revision: fence.revision)
                }
                return false
            }
            return true
        } catch {
            return false
        }
    }

    /// Opens the binding only after the final topology reads and ticket check, then commits the catalog and watcher.
    private func publishCommittedVirtualDesktop(epoch: UUID, crop: CGRect, window: UInt32,
                                                fence: VirtualDesktopMode.AttemptFence,
                                                staged: (id: UInt32, local: CGRect, title: String, app: String, bundle: String),
                                                delivery: VirtualDesktopCatalogDelivery, generation: UUID?,
                                                connection: NWConnection) -> Bool {
        guard window == virtualDesktopWindow.id else { return false }
        let arm = VirtualDesktopMode.CaptureArm(epoch: epoch, window: window, armed: true)
        guard openVerifiedCapture(epoch: epoch, crop: crop, arm: arm, publicationDeadline: {
            guard virtualDesktopGrant == generation, virtualDesktopStill(fence, connection: connection) else {
                return -.infinity
            }
            let own = virtualDesktopTicketByRevision[fence.revision]
                .map { pickerBroker.deadline(for: $0) ?? -.infinity } ?? .infinity
            let owed = virtualDesktopPickOwed[fence.revision]
                .map { pickerBroker.deadline(for: $0) ?? -.infinity } ?? .infinity
            return min(own, owed)
        }) else { return false }
        var next = fence
        next.epoch = epoch
        virtualDesktopAttempt = next
        virtualDesktopCapture = arm
        virtualDesktopCommittedCatalog = staged
        virtualDesktopCurtainHandoff = false
        noteDarkenShareBegan()
        if let generation, let foreground = virtualDesktopForeground {
            server.sendScoped(delivery.message, to: connection, generation: generation, offer: delivery.offer,
                              listLock: delivery.listLock, uploadGrant: delivery.uploadGrant, viewerForeground: foreground)
        }
        watchVirtualDesktopGeometry()
        return true
    }

    private func endVirtualDesktopCurtain(reason: VirtualDesktopMode.EndReason, recipient: ObjectIdentifier?) {
        let recipientCurrent = recipient.map { connections[$0]?.state == .ready } ?? false
        let cause: String
        switch reason {
        case .lock, .offConsole: cause = "lock"
        case .viewerDisconnect: cause = "viewer.disconnect"
        case .stopped: cause = "disconnect"
        default:
            let leaving = recipient.map { explicitDisconnects.contains($0) || server.hasExplicitDisconnect($0) } ?? false
            cause = leaving ? "viewer.disconnect" : recipientCurrent ? "virtualDesktop.ended" : "disconnect"
        }
        noteDarkenShareEnded(reason: cause, windowSwitch: false)
    }

    private func stopVirtualDesktop(reason: VirtualDesktopMode.EndReason, owner explicit: UInt64? = nil) {
        if let explicit {
            let liveOwner = virtualDesktopHost.session?.owner
            let pending = virtualDesktopAttempt?.owner
            guard explicit == liveOwner || explicit == pending else { return }
        }
        let ownedCapture = virtualDesktopGrant != nil || virtualDesktopEpoch != nil || virtualDesktopHost.session != nil
        let holding = virtualDesktopHost.resources.displays > 0 || virtualDesktopAttempt != nil
        guard ownedCapture || holding else { return }
        virtualDesktopStop &+= 1
        let recipient = publication.grant.flatMap { $0.verifiedSurface ? $0.recipient : nil }
            ?? virtualDesktopAttemptConnection?.id
        let endCurtain = scopedShare == nil && (ownedCapture || virtualDesktopCurtainHandoff)
        virtualDesktopCurtainHandoff = false
        virtualDesktopForeground = nil
        closeVerifiedCapture()
        injector.stopRepeating()
        for id in routes.keys where virtualDesktopOwned(by: id) { injector.releaseKeys(of: id, revoked: true) }
        heldInput.removeAll()
        virtualDesktopPID = 0
        virtualDesktopLaunch = nil
        virtualDesktopElement = nil
        virtualDesktopBoundCrop = .zero
        virtualDesktopPresented = ("", "", "")
        virtualDesktopCommittedCatalog = (id: 0, local: .zero, title: "", app: "", bundle: "")
        virtualDesktopGeometryWatch?.cancel()
        virtualDesktopGeometryWatch = nil
        virtualDesktopCapture = nil
        failOwedVirtualDesktopPicks(note: String(describing: reason == .provenance
            ? VirtualDesktopMode.Reason.provenance : VirtualDesktopMode.Reason.staleOwner))
        virtualDesktopTicketByRevision.removeAll()
        let endingOwner = explicit ?? virtualDesktopHost.session?.owner
        for (connectionID, owner) in virtualDesktopOwners where owner == endingOwner {
            virtualDesktopViewports[connectionID] = nil
        }
        virtualDesktopAttempt = nil
        virtualDesktopAttemptConnection = nil
        let token = UUID()
        streamCallbackEpoch = token
        virtualDesktopCaptureToken = token
        // A start of this session that reserved the slot and has not installed its stream installs nothing
        // after this. Only when the capture is this session's to end: an ordinary share's start is not.
        // No capture is announced any more: its frames prove nothing and close nothing.
        if ownedCapture, scopedShare == nil { capture.revokeStarts() }
        server.beginVerifiedProducer(nil)
        virtualDesktopProofSince = nil
        let retiringCapture = capture.currentStream
        let live = virtualDesktopHost.session
        if let grant = virtualDesktopGrant ?? live?.grant {
            publication.revoke(grant)
        }
        if endCurtain { endVirtualDesktopCurtain(reason: reason, recipient: recipient) }
        virtualDesktopGrant = nil
        virtualDesktopEpoch = nil
        virtualDesktopWindow = (0, .zero)
        if live != nil {
            virtualDesktopHold?.cancel()
            virtualDesktopHold = nil
            let ended = virtualDesktopHost.end(live?.owner, at: ProcessInfo.processInfo.systemUptime, reason: reason)
            settleVirtualDesktopHomes()
            if ended.grantRevoked && !ended.releaseDisplay {
                let seconds = live?.retention.seconds ?? virtualDesktopApproval.retention.seconds
                let claim = live?.binding
                virtualDesktopHold = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(seconds))
                    guard let self, !Task.isCancelled else { return }
                    if let claim, !self.virtualDesktopHost.allowsLease(claim) { return }
                    _ = self.virtualDesktopHost.tick(at: ProcessInfo.processInfo.systemUptime + 1)
                }
            }
        } else if reason != .stopped {
            virtualDesktopHold?.cancel()
            virtualDesktopHold = nil
            _ = virtualDesktopHost.cancelHold()
        }
        guard ownedCapture, scopedShare == nil else { return }
        active = .none
        encoder = nil
        lastParameterSets = nil
        server.resetForNewStream()
        Task { @MainActor [weak self] in
            guard let self, self.streamCallbackEpoch == token, self.virtualDesktopGrant == nil else { return }
            await self.capture.stop(owned: retiringCapture)
            guard self.streamCallbackEpoch == token, self.virtualDesktopGrant == nil else { return }
            await self.syntheticCapture.stop()
            guard self.streamCallbackEpoch == token, self.virtualDesktopGrant == nil else { return }
            self.capture.clearFrameHandler(owned: retiringCapture)
            self.syntheticCapture.onFrame = nil
        }
    }

    /// Ends the display this attempt acquired. A later owner is left alone, including after the picker ticket expired.
    private func releaseVirtualDesktopAcquisition(_ grant: UUID, owner: UInt64, revision: UInt64) {
        guard let session = virtualDesktopHost.session,
              VirtualDesktopMode.releaseAcquired(sessionOwner: session.owner, acquiredOwner: owner,
                                                acquiredRevision: revision, liveRevision: virtualDesktopAttempt?.revision),
              session.grant == grant else { return }
        stopVirtualDesktop(reason: .provenance, owner: owner)
    }

    /// Scoped catalog polling is off. Live bounds are read on their own, so a move that does not resize is still a loss.
    private func watchVirtualDesktopGeometry() {
        virtualDesktopGeometryWatch?.cancel()
        let epoch = virtualDesktopEpoch
        // Every watcher follows a binding that was just armed. Its wait for a proven frame starts here.
        virtualDesktopProofSince = ProcessInfo.processInfo.systemUptime
        virtualDesktopGeometryWatch = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                // A cancelled sleep returns at once. The cancelled watcher publishes nothing.
                guard !Task.isCancelled, let self, let epoch else { return }
                guard self.virtualDesktopGrant != nil, self.virtualDesktopEpoch == epoch else {
                    if self.server.verifiedEpoch() == epoch { self.closeVerifiedCapture() }
                    return
                }
                // Disarmed while this watcher slept: the retarget that did it owns the binding now.
                guard let arm = self.virtualDesktopCapture, arm.armed, arm.epoch == epoch else { return }
                guard let bundle = self.virtualDesktopHost.session?.bundleID,
                      self.virtualDesktopHost.framesAllowed(), self.virtualDesktopContentsAllowed(bundle),
                      self.publishVerifiedCapture(epoch) else {
                    self.stopVirtualDesktop(reason: .provenance, owner: self.virtualDesktopHost.session?.owner)
                    return
                }
                // Publishing proves nothing. A binding no frame has proven sends no picture and takes no
                // input, and it does not wait for one without end: the session ends, and says why.
                let now = ProcessInfo.processInfo.systemUptime
                switch VirtualDesktopMode.proofOutcome(proof: self.server.verifiedProof(epoch: epoch),
                                                       since: self.virtualDesktopProofSince, now: now) {
                case .proven:
                    self.virtualDesktopProofSince = now
                case .waiting:
                    break
                case .overdue:
                    Stats.shared.bump("vd.proof.overdue")
                    print("Virtual Desktop: no frame of the selected window was proven within \(Int(VirtualDesktopMode.proofWait)) s. The session ends.")
                    self.stopVirtualDesktop(reason: .provenance, owner: self.virtualDesktopHost.session?.owner)
                    return
                }
            }
        }
    }

    /// Moves recorded windows home. A record stays when the read-back does not match and the user has not moved it.
    private func settleVirtualDesktopHomes() {
        let fallback = CGDisplayBounds(CGMainDisplayID())
        virtualDesktopPlacements.removeAll { item in
            if !item.landed {
                var confirmed = false
                if CGDisplayIsActive(item.display) != 0 {
                    let restored = sizer.move(item.placement, to: item.placement.originalFrame) == .success
                    confirmed = restored && VirtualDesktopMode.placementVerified(asked: item.placement.originalFrame, readBack: Self.liveBounds(of: item.placement.windowID))
                }
                return !VirtualDesktopMode.partialHomeKept(landed: false, confirmed: confirmed)
            }
            let current = Self.liveBounds(of: item.placement.windowID) ?? item.placed
            let alive = CGDisplayIsActive(item.display) != 0
            let target = VirtualDesktopMode.restoreTarget(original: item.placement.originalFrame,
                                                          originalDisplayAlive: alive, placed: item.placed,
                                                          current: current, fallback: fallback)
            var confirmed = false
            if let target {
                let restored = sizer.move(item.placement, to: target) == .success
                confirmed = restored && VirtualDesktopMode.placementVerified(asked: target, readBack: Self.liveBounds(of: item.placement.windowID))
            }
            return !VirtualDesktopMode.homeRecordKept(confirmed: confirmed, userMoved: target == nil)
        }
    }
}

// MARK: AppShare's Mac Dock (kind 218)

extension StreamCoordinator {
    static let macDockOpenSeconds: TimeInterval = 8
    static let macDockIconCacheLimit = 128

    /// This session may have the Mac's Dock: paired, encrypted and local, in Mirror or App Windows, unlocked, on a
    /// real host (never the test fixture, whose Dock is not the user's).
    private func offersMacDock(to id: ObjectIdentifier) -> Bool {
        guard scopedWindowMode, !synthetic, !shuttingDown, lockReading == .unlocked, !revoked.contains(id),
              let connection = connections[id], connection.state == .ready, sessionPaired(id),
              let route = routes[id], route.encrypted, route.fingerprint != nil, !route.origin.awayFromLocalNetwork,
              let mode = viewerModes[id]?.activeMode, mode == .mirror || mode == .windows else { return false }
        return true
    }

    /// Stop, lock, sleep, quit or a manual grant: catalogs and Dock work under way end.
    private func cancelMacDock() {
        macDockOffers.clear()
        macDockReads.values.forEach { $0.cancel() }
        macDockReads = [:]
        macDockOpenCheck?.task.cancel()
        macDockOpenCheck = nil
        macDockMirrorOpen?.task.cancel()
        macDockMirrorOpen = nil
        macDockWindowLookup?.task.cancel()
        macDockWindowLookup = nil
    }

    private func handleMacDock(_ message: StreamMessage, from connection: NWConnection, lock: LockGate.Snapshot,
                               selection: HostViewerModeSession.Selection,
                               foreground: @escaping @Sendable () -> Bool) {
        let id = ObjectIdentifier(connection)
        guard connections[id] === connection, offersMacDock(to: id), pickerKey(for: id) != nil,
              let modes = viewerModes[id], modes.selected == selection,
              let key = routes[id]?.fingerprint, let request = MacDockRequest.parse(message.payload) else { return }
        switch request.action {
        case .request:
            sendMacDockCatalog(to: connection, key: key, lock: lock, selection: selection, modes: modes, foreground: foreground)
        case .open:
            guard let offer = request.offer, let choice = request.id else { return }
            openMacDockApp(offer: offer, choice: choice, control: request.control, connection: connection, key: key,
                           lock: lock, selection: selection, modes: modes, foreground: foreground,
                           choose: request.choose == true)
        case .openCopy:
            guard let offer = request.offer, let choice = request.id else { return }
            openMacDockCopy(offer: offer, choice: choice, control: request.control, connection: connection, key: key,
                            lock: lock, selection: selection, modes: modes, foreground: foreground)
        }
    }

    private func sendMacDock(_ dock: MacDockMessage, to connection: NWConnection, lock: LockGate.Snapshot,
                             selection: HostViewerModeSession.Selection, foreground: @escaping @Sendable () -> Bool) {
        server.sendMacDock(StreamMessage(kind: .macDock, timestamp: Date().timeIntervalSince1970, isKeyframe: false,
                                         payload: dock.payload),
                           to: connection, lock: lock, selection: selection, foreground: foreground)
    }

    /// Reads the Dock off the main thread, verifies each app bundle as the installed-app picker does, renders each
    /// app's own icon (the running app's, else the bundle's), and sends this session a fresh catalog. At most one
    /// read per key a second; a newer request of the session replaces its read.
    private func sendMacDockCatalog(to connection: NWConnection, key: Data, lock: LockGate.Snapshot,
                                    selection: HostViewerModeSession.Selection, modes: HostViewerModeSession,
                                    foreground: @escaping @Sendable () -> Bool) {
        let id = ObjectIdentifier(connection)
        if let last = macDockRequestedAt[key], pickerNow - last < 1 { return }
        macDockRequestedAt[key] = pickerNow
        if macDockRequestedAt.count > MacDockOffers.maxKeys,
           let oldest = macDockRequestedAt.min(by: { $0.value < $1.value })?.key { macDockRequestedAt[oldest] = nil }
        macDockReads[id]?.cancel()
        let cached = macDockIcons
        macDockReads[id] = Task { @MainActor [weak self] in
            let (order, entries, icons) = await Task.detached(priority: .userInitiated) {
                Self.readMacDock(cachedIcons: cached)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.macDockReads[id] = nil
            guard self.connections[id] === connection, self.offersMacDock(to: id), self.pickerKey(for: id) != nil,
                  self.lockGate.snapshot == lock, modes.selected == selection, self.viewerModes[id] === modes,
                  self.routes[id]?.fingerprint == key, foreground() else { return }
            for (iconKey, png) in icons where self.macDockIcons[iconKey] == nil {
                if self.macDockIcons.count >= Self.macDockIconCacheLimit { self.macDockIcons.removeAll() }
                self.macDockIcons[iconKey] = png
            }
            let issued = self.macDockOffers.issue(entries, for: id, key: key, scope: selection.id, now: self.pickerNow)
            let apps = zip(issued.ids, entries).map { choice, entry in
                MacDockApp(id: choice.uuidString.lowercased(), name: String(entry.name.prefix(MacDock.maxName)),
                           running: entry.running, iconPNG: icons[entry.iconKey].flatMap(WindowPickerIcon.encode))
            }
            let note: String?
            if entries.isEmpty {
                note = AXIsProcessTrusted() ? "The Mac’s Dock has no apps AppShare can open."
                    : "Allow AppShare in Accessibility on the Mac to show its Dock."
            } else {
                note = order == MacDock.savedOrder ? "Pinned Dock apps only. Allow AppShare in Accessibility on the Mac for the whole Dock." : nil
            }
            Stats.shared.bump("macDock.catalog")
            self.sendMacDock(.catalog(MacDockCatalog(offer: issued.offer.uuidString.lowercased(), apps: apps,
                                                     order: order, note: note)),
                             to: connection, lock: lock, selection: selection, foreground: foreground)
        }
    }

    /// One read of the Dock: its order, its verified apps with their installations, and their icons by installation
    /// (`MacDockEntry.iconKey`), so an app replaced or updated at the same path never shows the old one's icon.
    /// Off the main thread.
    nonisolated private static func readMacDock(cachedIcons: [String: Data]) -> (String, [MacDockEntry], [String: Data]) {
        let snapshot = MacDockReader.read()
        let running = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
        var entries: [MacDockEntry] = []
        var icons: [String: Data] = [:]
        var seen: Set<String> = []
        for item in snapshot.items {
            guard entries.count < MacDock.maxApps,
                  let verified = verifiedMacDockApp(at: item.url),
                  let installation = MacDockInstallation.read(bundlePath: verified.url.path),
                  seen.insert(verified.url.path).inserted else { continue }
            let instance = running.first {
                $0.bundleIdentifier == verified.bundleID && InstalledApps.matchesBundle(at: $0.bundleURL, verifiedPath: verified.url.path)
            }
            let entry = MacDockEntry(bundlePath: verified.url.path, bundleID: verified.bundleID,
                                     name: instance?.localizedName ?? verified.displayName, running: instance != nil,
                                     dockPath: item.url.standardizedFileURL.path, installation: installation)
            entries.append(entry)
            if let png = cachedIcons[entry.iconKey] ?? macDockIconPNG(instance: instance, url: verified.url) {
                icons[entry.iconKey] = png
            }
        }
        return (snapshot.order, entries, icons)
    }

    /// A Dock tile's app, verified as the installed-app picker verifies a bundle: an eligible `.app` path, its
    /// Info.plist's bundle id, not background-only, an executable, not AppShare itself. A tile on another volume
    /// or the network is not probed.
    nonisolated private static func verifiedMacDockApp(at url: URL) -> (url: URL, bundleID: String, displayName: String)? {
        let path = url.standardizedFileURL.path
        guard !path.hasPrefix("/Volumes/"), !path.hasPrefix("/Network/"),
              LastSharedAppStore.isEligibleBundlePath(path),
              let info = try? NSDictionary(contentsOf: URL(fileURLWithPath: path).appendingPathComponent("Contents/Info.plist"),
                                           error: ()),
              let bundleID = (info["CFBundleIdentifier"] as? String).flatMap(WindowPickerState.Choice.validBundleID),
              let verified = verifyClosedAppBundle(bundleID: bundleID, bundlePath: path) else { return nil }
        return (verified.url, bundleID, verified.displayName)
    }

    nonisolated private static func macDockIconPNG(instance: NSRunningApplication?, url: URL) -> Data? {
        let image = instance?.icon ?? NSWorkspace.shared.icon(forFile: url.path)
        guard let png = WindowCatalog.png(image, size: WindowPickerIcon.pixels),
              png.count <= WindowPickerIcon.maxPNGBytes else { return nil }
        return png
    }

    /// One tap on a Dock app. The Mac resolves the id to its own entry of this session's current catalog. Then, off
    /// the main thread, it reads the Dock and the tile's app again: the Dock must still list that tile, and the tile
    /// must still lead to the same verified bundle, the same bundle id and the same installation
    /// (`MacDockInstallation`), so an app unpinned, removed or replaced since the catalog opens nothing. Back on the
    /// main thread, with the session still the one that tapped, it finds the app's one running copy (two copies of
    /// the same app are refused, not guessed) and hands the open to the active mode.
    /// Copies a device may choose, in launch order, with the launch each row is bound to. Nil when fewer than two
    /// can be brought forward by pid. Reads window titles only. It does not activate, launch or focus anything.
    private static func choosableMacDockCopies(_ name: String, _ copies: [NSRunningApplication])
        -> (rows: [MacDockCopyLabels.Row], choices: [(pid: Int32, launched: WindowOwnerLaunch)])? {
        let facts: [(pid: Int32, launched: TimeInterval?, frontTitle: String?, hidden: Bool, launch: WindowOwnerLaunch?)] =
            copies.map { app in
                let launch = WindowOwnerLaunch(app: app)
                let title = app.processIdentifier > 0 ? macDockFrontTitle(pid: app.processIdentifier) : nil
                return (app.processIdentifier, launch?.dateForSorting.timeIntervalSince1970, title, app.isHidden, launch)
            }
        guard let rows = MacDockCopyLabels.make(name: name, copies: facts.map { ($0.pid, $0.launched, $0.frontTitle, $0.hidden) }) else {
            return nil
        }
        let choices: [(pid: Int32, launched: WindowOwnerLaunch)] = rows.compactMap { row in
            guard let launch = facts.first(where: { $0.pid == row.pid })?.launch else { return nil }
            return (row.pid, launch)
        }
        guard choices.count == rows.count else { return nil }
        return (rows, choices)
    }

    /// The front on-screen window title for one pid, or nil when it has none. The same read Mirror uses to follow a
    /// window. It does not activate the app.
    private static func macDockFrontTitle(pid: Int32) -> String? {
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let row = rows.first(where: {
                  ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
              }),
              let title = (row[kCGWindowName as String] as? String)?.pickerBounded(MacDock.maxName)
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { return nil }
        return title
    }

    private func openMacDockApp(offer: String, choice: String, control: String?, connection: NWConnection, key: Data,
                                lock: LockGate.Snapshot, selection: HostViewerModeSession.Selection,
                                modes: HostViewerModeSession, foreground: @escaping @Sendable () -> Bool,
                                choose: Bool = false) {
        let id = ObjectIdentifier(connection)
        let answer: @MainActor (Bool, String?) -> Void = { [weak self] opened, note in
            self?.sendMacDock(.result(MacDockResult(offer: offer, id: choice, opened: opened, note: note)),
                              to: connection, lock: lock, selection: selection, foreground: foreground)
        }
        let entry: MacDockEntry
        switch macDockOffers.resolve(offer: offer, id: choice, for: id, key: key, scope: selection.id, now: pickerNow) {
        case .tooSoon: return
        case .stale:
            Stats.shared.bump("macDock.stale")
            answer(false, "The Mac’s Dock changed. Try again.")
            return
        case .entry(let resolved): entry = resolved
        }
        macDockOpenCheck?.task.cancel()
        let attempt = UUID()
        let task = Task { @MainActor [weak self] in
            let (docked, verified, installation) = await Task.detached(priority: .userInitiated) {
                let docked = entry.stillDocked(in: MacDockReader.read().items)
                let verified = Self.verifiedMacDockApp(at: URL(fileURLWithPath: entry.dockPath))
                return (docked, verified, verified.flatMap { MacDockInstallation.read(bundlePath: $0.url.path) })
            }.value
            guard let self, !Task.isCancelled, self.macDockOpenCheck?.id == attempt else { return }
            self.macDockOpenCheck = nil
            guard self.connections[id] === connection, self.offersMacDock(to: id), self.pickerKey(for: id) != nil,
                  self.lockGate.snapshot == lock, modes.selected == selection, self.viewerModes[id] === modes,
                  self.routes[id]?.fingerprint == key, foreground() else { return }
            guard docked else {
                Stats.shared.bump("macDock.undocked")
                answer(false, "\(entry.name) is no longer in the Mac’s Dock.")
                return
            }
            guard let verified, entry.isStill(bundlePath: verified.url.path, bundleID: verified.bundleID,
                                              installation: installation) else {
                Stats.shared.bump("macDock.replaced")
                answer(false, "\(entry.name) is no longer available on this Mac.")
                return
            }
            let copies = NSWorkspace.shared.runningApplications.filter {
                !$0.isTerminated && $0.bundleIdentifier == entry.bundleID
                    && InstalledApps.matchesBundle(at: $0.bundleURL, verifiedPath: verified.url.path)
            }
            guard copies.count <= 1 else {
                if choose, let rows = Self.choosableMacDockCopies(entry.name, copies) {
                    let issued = self.macDockOffers.issueCopies(rows.choices, entry: entry,
                                                               verifiedPath: verified.url.path, for: id, key: key,
                                                               scope: selection.id, now: self.pickerNow)
                    let listed = zip(issued.ids, rows.rows).map { choiceID, row in
                        MacDockCopy(id: choiceID.uuidString.lowercased(), label: row.label, detail: row.detail,
                                    launched: row.launched)
                    }
                    self.sendMacDock(.result(MacDockResult(offer: offer, id: choice, opened: false,
                                                          choose: MacDockCopies(offer: issued.offer.uuidString.lowercased(),
                                                                                copies: listed))),
                                     to: connection, lock: lock, selection: selection, foreground: foreground)
                } else {
                    answer(false, "More than one copy of \(entry.name) is open. Choose it on the Mac.")
                }
                return
            }
            let act = MacDockActCheck(entry: entry) { MacDockReader.read(deadline: Self.macDockActReadSeconds).items }
            switch modes.activeMode {
            case .mirror where selection.mode == .mirror:
                self.openMacDockAppInMirror(entry, url: verified.url, running: copies.first, control: control,
                                            act: act, connection: connection, lock: lock, selection: selection,
                                            modes: modes, foreground: foreground, answer: answer)
            case .windows where selection.mode == .windows:
                self.openMacDockAppInWindows(entry, url: verified.url, running: copies.first, act: act,
                                             connection: connection, key: key, selection: selection, modes: modes,
                                             foreground: foreground, answer: answer)
            default:
                answer(false, nil)
            }
        }
        macDockOpenCheck = (attempt, task)
    }

    /// The device picked one copy from a copy offer. The offer is single-use. The same re-verify and live-state guards
    /// as `openMacDockApp` run again, then only the process whose pid and launch both still match is opened. Anything
    /// else is told the copy quit. Mirror brings that pid forward. App Windows shares only that copy's own windows.
    private func openMacDockCopy(offer: String, choice: String, control: String?, connection: NWConnection, key: Data,
                                 lock: LockGate.Snapshot, selection: HostViewerModeSession.Selection,
                                 modes: HostViewerModeSession, foreground: @escaping @Sendable () -> Bool) {
        let id = ObjectIdentifier(connection)
        let answer: @MainActor (Bool, String?) -> Void = { [weak self] opened, note in
            self?.sendMacDock(.result(MacDockResult(offer: offer, id: choice, opened: opened, note: note)),
                              to: connection, lock: lock, selection: selection, foreground: foreground)
        }
        let entry: MacDockEntry
        let verifiedPath: String
        let pid: Int32
        let launched: WindowOwnerLaunch
        switch macDockOffers.resolveCopy(offer: offer, id: choice, for: id, key: key, scope: selection.id, now: pickerNow) {
        case .tooSoon: return
        case .stale:
            Stats.shared.bump("macDock.stale")
            answer(false, "The Mac’s Dock changed. Try again.")
            return
        case .choice(let resolved, let path, let resolvedPID, let resolvedLaunch):
            entry = resolved
            verifiedPath = path
            pid = resolvedPID
            launched = resolvedLaunch
        }
        macDockOpenCheck?.task.cancel()
        let attempt = UUID()
        let task = Task { @MainActor [weak self] in
            let (docked, verified, installation) = await Task.detached(priority: .userInitiated) {
                let docked = entry.stillDocked(in: MacDockReader.read().items)
                let verified = Self.verifiedMacDockApp(at: URL(fileURLWithPath: entry.dockPath))
                return (docked, verified, verified.flatMap { MacDockInstallation.read(bundlePath: $0.url.path) })
            }.value
            guard let self, !Task.isCancelled, self.macDockOpenCheck?.id == attempt else { return }
            self.macDockOpenCheck = nil
            guard self.connections[id] === connection, self.offersMacDock(to: id), self.pickerKey(for: id) != nil,
                  self.lockGate.snapshot == lock, modes.selected == selection, self.viewerModes[id] === modes,
                  self.routes[id]?.fingerprint == key, foreground() else { return }
            guard docked else {
                Stats.shared.bump("macDock.undocked")
                answer(false, "\(entry.name) is no longer in the Mac’s Dock.")
                return
            }
            guard let verified, verified.url.path == verifiedPath,
                  entry.isStill(bundlePath: verified.url.path, bundleID: verified.bundleID,
                                installation: installation) else {
                Stats.shared.bump("macDock.replaced")
                answer(false, "\(entry.name) is no longer available on this Mac.")
                return
            }
            let copies = NSWorkspace.shared.runningApplications.filter {
                !$0.isTerminated && $0.bundleIdentifier == entry.bundleID
                    && InstalledApps.matchesBundle(at: $0.bundleURL, verifiedPath: verified.url.path)
            }
            guard let chosen = copies.first(where: {
                $0.processIdentifier == pid && WindowOwnerLaunch(app: $0) == launched
            }) else {
                answer(false, "That copy of \(entry.name) quit on the Mac.")
                return
            }
            let act = MacDockActCheck(entry: entry) { MacDockReader.read(deadline: Self.macDockActReadSeconds).items }
            switch modes.activeMode {
            case .mirror where selection.mode == .mirror:
                self.openMacDockAppInMirror(entry, url: verified.url, running: chosen, control: control,
                                            act: act, connection: connection, lock: lock, selection: selection,
                                            modes: modes, foreground: foreground, answer: answer, chosen: true)
            case .windows where selection.mode == .windows:
                self.openMacDockAppInWindows(entry, url: verified.url, running: chosen, act: act,
                                             connection: connection, key: key, selection: selection, modes: modes,
                                             foreground: foreground, answer: answer, chosen: true)
            default:
                answer(false, nil)
            }
        }
        macDockOpenCheck = (attempt, task)
    }

    /// The longest a Dock open's last check (`MacDockActCheck`) reads the Dock on the main thread before it acts;
    /// a Dock that does not answer in time is read from its saved pinned apps, as the catalog would be.
    nonisolated private static let macDockActReadSeconds: TimeInterval = 0.5

    /// The Mirror display as it is now, for `MacDockMirrorGate.sameDisplay`.
    private func macDockLiveDisplay(_ display: CGDirectDisplayID) -> MacDockMirrorGate.Display {
        MacDockMirrorGate.Display(online: CGDisplayIsOnline(display) > 0, active: CGDisplayIsActive(display) > 0,
                                  uuid: WindowCatalog.displayUUID(display), bounds: CGDisplayBounds(display))
    }

    /// Full Screen Mirror: only under the Mirror control grant the device showed when it was tapped (`control`, the
    /// grant's scope: Stop Control and Start Control again make a new one, so a tap from before is refused). Where
    /// the picture is the whole display, the Mac opens the app as a click on its Dock tile does (a running copy
    /// comes forward and reopens a window, a closed one launches), with no new instance, no substitute, no prompt
    /// and no recent-items entry. Where the picture lists its processes, it can show only an app already part of
    /// it, so a closed app is refused before anything happens and a running one is brought forward through
    /// Accessibility, as that exact process, which never launches anything. Immediately before the Mac acts, after
    /// every wait, the grant, the display (connected, awake, the same one, where it was), the Dock tile and the
    /// installation (`MacDockActCheck`) and the running copy are checked again; a whole-display open checks the grant,
    /// the display, the tile and the installation once more inside the workspace helper, right before its request.
    /// Mirror stays; when the app's front window is on another shared display,
    /// Mirror follows it there, as opening a window from the Mirror picker does.
    private func openMacDockAppInMirror(_ entry: MacDockEntry, url: URL, running: NSRunningApplication?,
                                        control: String?, act: MacDockActCheck, connection: NWConnection,
                                        lock: LockGate.Snapshot,
                                        selection: HostViewerModeSession.Selection, modes: HostViewerModeSession,
                                        foreground: @escaping @Sendable () -> Bool,
                                        answer: @escaping @MainActor (Bool, String?) -> Void,
                                        chosen: Bool = false) {
        let id = ObjectIdentifier(connection)
        guard let mirror = mirrorCapture, mirror.recipient == id, captureAllowed(), AXIsProcessTrusted(),
              modes.admitsMirror(generation: mirror.generation, at: lock.revision),
              let scope = publication.mirrorInputScope(for: id, generation: mirror.generation),
              publication.grant?.recipient == id, publication.grant?.generation == mirror.generation else {
            answer(false, "Start Control to open apps from the Dock.")
            return
        }
        guard MacDockMirrorGate.sameControl(tapped: control, current: scope) else {
            Stats.shared.bump("macDock.mirror.controlChanged")
            answer(false, "Control changed on the Mac. Try again.")
            return
        }
        guard !mirrorInputPaused else {
            answer(false, "Close Mission Control on the Mac first.")
            return
        }
        let restricted = mirror.includedApplications != nil
        if let running {
            guard mirror.admitsInput(to: running.processIdentifier) else {
                answer(false, "\(entry.name) isn’t part of this Mirror picture.")
                return
            }
        } else if restricted {
            answer(false, "This Mirror picture can’t show an app that opens now. Open \(entry.name) on the Mac, or use App Windows.")
            return
        }
        let lookedUp = running?.processIdentifier
        macDockMirrorOpen?.task.cancel()
        let attempt = UUID(), deadline = pickerNow + Self.macDockOpenSeconds
        let current = { [weak self, weak connection] () -> Bool in
            guard let self, let connection, !Task.isCancelled, self.macDockMirrorOpen?.id == attempt,
                  self.pickerNow < deadline, self.connections[id] === connection, connection.state == .ready,
                  foreground(), self.lockGate.snapshot == lock, lock.reading == .unlocked, !self.revoked.contains(id),
                  self.sessionPaired(id), self.routes[id]?.encrypted == true,
                  self.routes[id]?.origin.awayFromLocalNetwork == false,
                  self.mirrorCapture?.epoch == mirror.epoch, modes.selected == selection,
                  modes.admitsMirror(generation: mirror.generation, at: lock.revision),
                  self.publication.mirrorInputScope(for: id, generation: mirror.generation) == scope,
                  MacDockMirrorGate.sameDisplay(self.macDockLiveDisplay(mirror.display), uuid: mirror.displayUUID,
                                                bounds: mirror.bounds),
                  !self.mirrorInputPaused, AXIsProcessTrusted(), self.captureAllowed() else { return false }
            return true
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if self.macDockMirrorOpen?.id == attempt { self.macDockMirrorOpen = nil } }
            // Immediately before the Mac acts, with no wait between these checks and the act: the tile and the
            // installation (`act`, a blocking Dock read), then the grant and the display (`current`) after it.
            let verdict = act.verdict()
            guard current() else { return }
            guard verdict == .allowed else {
                Stats.shared.bump("macDock.mirror.\(verdict)")
                answer(false, act.note(verdict))
                return
            }
            let now = lookedUp.flatMap { NSRunningApplication(processIdentifier: $0) }.map {
                MacDockMirrorGate.Instance(pid: $0.processIdentifier, terminated: $0.isTerminated,
                                           bundleID: $0.bundleIdentifier,
                                           bundlePath: $0.bundleURL?.resolvingSymlinksInPath().path)
            }
            let effect = MacDockMirrorGate.effect(for: entry, lookedUp: lookedUp, now: now, restricted: restricted,
                                                  admitted: lookedUp.map { mirror.admitsInput(to: $0) } ?? false,
                                                  chosen: chosen)
            let app: NSRunningApplication
            switch effect {
            case .refuse:
                Stats.shared.bump("macDock.mirror.gone")
                answer(false, "\(entry.name) is no longer open in this Mirror picture.")
                return
            case .bringForward(let pid):
                self.injector.stopRepeating()
                self.injector.releaseKeys(of: id, revoked: true)
                self.retireMirrorFieldFocus()
                Stats.shared.bump("macDock.mirror.bringForward")
                guard self.activate(pid: pid) else {
                    answer(false, "\(entry.name) didn’t answer on the Mac.")
                    return
                }
                let settleUntil = min(deadline, self.pickerNow + 1)
                while current(), self.pickerNow < settleUntil,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                guard current() else { return }
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                      let brought = NSRunningApplication(processIdentifier: pid) else {
                    answer(false, "\(entry.name) didn’t come forward on the Mac.")
                    return
                }
                app = brought
            case .open:
                self.injector.stopRepeating()
                self.injector.releaseKeys(of: id, revoked: true)
                self.retireMirrorFieldFocus()
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                configuration.createsNewApplicationInstance = false
                configuration.allowsRunningApplicationSubstitution = false
                configuration.addsToRecentItems = false
                configuration.promptsUserIfNeeded = false
                Stats.shared.bump(now == nil || now?.terminated == true ? "macDock.mirror.launch" : "macDock.mirror.activate")
                guard let opened = await self.openApplicationBounded(at: url, configuration: configuration,
                                                                     deadline: deadline, wanted: current,
                                                                     beforeOpen: act.allows) else {
                    if self.pickerNow >= deadline {
                        answer(false, "\(entry.name) took too long to open.")
                    } else if current() {
                        answer(false, act.note(act.verdict()) ?? "\(entry.name) couldn’t be opened on this Mac.")
                    }
                    return
                }
                app = opened
            }
            guard current() else { return }
            guard !app.isTerminated, app.bundleIdentifier == entry.bundleID,
                  InstalledApps.matchesBundle(at: app.bundleURL, verifiedPath: url.path),
                  mirror.admitsInput(to: app.processIdentifier) else {
                answer(false, "\(entry.name) couldn’t be verified after opening.")
                return
            }
            answer(true, nil)
            // Follow the app's front window to another shared display, briefly, as a window focus does.
            let followUntil = min(deadline, self.pickerNow + 1.5)
            var target: (id: UInt32, uuid: String)?
            while current(), self.pickerNow < followUntil, target == nil {
                if let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                         kCGNullWindowID) as? [[String: Any]],
                   let row = rows.first(where: {
                       ($0[kCGWindowOwnerPID as String] as? Int32) == app.processIdentifier
                           && ($0[kCGWindowLayer as String] as? Int) == 0
                   }),
                   let raw = row[kCGWindowBounds as String] as? NSDictionary,
                   let bounds = CGRect(dictionaryRepresentation: raw), !bounds.isEmpty {
                    target = Self.mirrorFocusDisplay(for: bounds, capture: mirror)
                    break
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard current() else { return }
            if let target, target.uuid != mirror.displayUUID,
               let state = self.scopedList(share: nil, for: id, at: lock).viewerModes, current() {
                self.requestViewerMode(.init(generation: state.generation, mode: .mirror, display: target.uuid, control: true),
                                       session: modes, connection: connection, lock: lock, foreground: foreground)
            } else if let encoder = self.encoder {
                self.capture.recoverKeyframe(using: encoder)
            }
        }
        macDockMirrorOpen = (attempt, task)
    }

    /// A Dock tile's running app that macOS lists with no process (pid -1): still listed, at the verified installation,
    /// and the only running app with its bundle id in any case, so no other copy shares the picker's row.
    private static func macDockPIDlessApp(_ app: NSRunningApplication, bundleID: String, verifiedPath: String) -> Bool {
        guard app.processIdentifier == -1, !app.isTerminated else { return false }
        let same = NSWorkspace.shared.runningApplications.filter {
            !$0.isTerminated && $0.bundleIdentifier?.compare(bundleID, options: .caseInsensitive) == .orderedSame
        }
        guard same.count == 1, let only = same.first, only.processIdentifier == -1 else { return false }
        return InstalledApps.matchesBundle(at: only.bundleURL, verifiedPath: verifiedPath)
            && InstalledApps.matchesBundle(at: app.bundleURL, verifiedPath: verifiedPath)
    }

    /// The main app a file belongs to: the closest `.app` at or above `url`, links resolved, whose `Info.plist` names
    /// `bundleID`; an `.app` with another identifier on the way (a helper, a nested framework app) is passed over. Nil
    /// when there is none, or when an `.app` on the way has no readable identifier, so its ownership is unknown. A copy
    /// of the app nested inside another is its own owner, not the outer one's.
    nonisolated private static func macDockOwningApp(of url: URL?, bundleID: String) -> String? {
        guard let url, url.isFileURL else { return nil }
        var node = url.resolvingSymlinksInPath().standardizedFileURL
        while node.pathComponents.count > 1 {
            if node.pathExtension.compare("app", options: .caseInsensitive) == .orderedSame {
                guard let info = try? NSDictionary(contentsOf: node.appendingPathComponent("Contents/Info.plist"), error: ()),
                      let id = info["CFBundleIdentifier"] as? String, !id.isEmpty else { return nil }
                if id.compare(bundleID, options: .caseInsensitive) == .orderedSame { return node.path }
            }
            node = node.deletingLastPathComponent()
        }
        return nil
    }

    /// A helper window folded under a Dock tile's row belongs to that tile's installation: the process at `pid` is still
    /// running with this launch, and macOS reports both its bundle and its executable, and for each the closest
    /// enclosing app with the tile's bundle id (`macDockOwningApp`) is exactly the verified bundle. Path prefixes and
    /// bundle ids prove nothing here: every copy's helper has the same ids, and a second copy nested inside this one
    /// lies under its path. Without that evidence the window is not the tile's. `ifGone` is the answer when that
    /// process no longer runs with this launch: false when choosing; true while granting, where the grant's own owner
    /// checks (pid, launch and window) refuse it.
    nonisolated private static func macDockHelperInstalled(pid: Int32, launched: WindowOwnerLaunch, bundleID: String,
                                                           verifiedPath: String, ifGone: Bool = false) -> Bool {
        guard pid > 0, let live = NSRunningApplication(processIdentifier: pid), !live.isTerminated,
              launched.matches(live) else { return ifGone }
        guard let bundle = live.bundleURL, let executable = live.executableURL else { return false }
        let root = URL(fileURLWithPath: verifiedPath).resolvingSymlinksInPath().standardizedFileURL.path
        return macDockOwningApp(of: bundle, bundleID: bundleID) == root
            && macDockOwningApp(of: executable, bundleID: bundleID) == root
    }

    /// App Windows: the app's most recent eligible window, through the window picker's own grant (`grantPicked`):
    /// the first window choice of that exact running copy in the picker's order, else its minimized or off-screen
    /// window, else the app itself (shown on pick, as the picker does); a closed app launches as the installed-app
    /// picker's choice does and waits a bounded time for an eligible window, or ends with that grant's own note.
    /// The share's controls are the picker's, so a Dock tap never grants more than a pick would. After the picker's
    /// window lookup the running copy must still be running. A running app macOS lists with no process (pid -1) must be
    /// the only running app with its bundle id, at this installation, before and after that lookup, and shares only a
    /// helper's window folded under its row; the grant rechecks that helper's process and launch. Any helper window
    /// folded under the row, for either kind of running app, is a choice only while its live process's bundle and
    /// executable both belong to this installation (`macDockHelperInstalled`: the closest enclosing app with the tile's
    /// bundle id is this one), checked before choosing and again whenever the grant checks it is still wanted. Right before the grant, and inside it immediately before
    /// each launch, reopen, activation, unminimize, new window or window focus, running app or closed, the Dock must
    /// still list the tile and the installation must be the one the catalog showed (`MacDockActCheck`); the
    /// installation is also checked after every wait of the grant.
    private func openMacDockAppInWindows(_ entry: MacDockEntry, url: URL, running: NSRunningApplication?,
                                         act: MacDockActCheck, connection: NWConnection, key: Data,
                                         selection: HostViewerModeSession.Selection, modes: HostViewerModeSession,
                                         foreground: @escaping @Sendable () -> Bool,
                                         answer: @escaping @MainActor (Bool, String?) -> Void,
                                         chosen: Bool = false) {
        let id = ObjectIdentifier(connection)
        guard viewerModeOwner == id, scopedShare?.switchingSibling != true else {
            answer(false, nil)
            return
        }
        if let running, let share = scopedShare, share.connection === connection,
           share.process.processIdentifier == running.processIdentifier {
            // Already the shared app: its windows are in the header and the Dock's window list.
            answer(true, nil)
            return
        }
        macDockWindowLookup?.task.cancel()
        let attempt = UUID(), epoch = grantEpoch
        let wanted = { [weak self] () -> Bool in
            guard let self else { return false }
            return !Task.isCancelled && self.macDockWindowLookup?.id == attempt && self.grantEpoch == epoch
                && modes.selected == selection && self.viewerModes[id] === modes && foreground()
                && self.pickerSessionCurrent(id, connection, key: key) && self.pickerKey(for: id) != nil
                && self.viewerModeOwner == id
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if self.macDockWindowLookup?.id == attempt { self.macDockWindowLookup = nil } }
            let source: WindowPickerBroker.Source
            if let running {
                // macOS can list an app with no process (pid -1) while a helper owns its windows. It has no launch of
                // its own, so it must be the only running app with its bundle id, at this installation, before and
                // after the catalog read; then the picker's row for that bundle is this app.
                let launched = WindowOwnerLaunch(app: running)
                let pidless = { Self.macDockPIDlessApp(running, bundleID: entry.bundleID, verifiedPath: url.path) }
                guard launched != nil || pidless() else {
                    answer(false, "\(entry.name) couldn’t be matched on this Mac.")
                    return
                }
                let (sources, _) = await self.pickerCatalog(for: key, includesReopenLast: false, includesIcons: false,
                                                            wanted: wanted)
                guard wanted() else { return }
                if let launched {
                    let live = NSRunningApplication(processIdentifier: running.processIdentifier)
                    guard !running.isTerminated, let live, launched.matches(live) else {
                        answer(false, "\(entry.name) quit on the Mac.")
                        return
                    }
                } else if !pidless() {
                    answer(false, running.isTerminated ? "\(entry.name) quit on the Mac."
                                                       : "\(entry.name) couldn’t be matched on this Mac.")
                    return
                }
                // Filtered before choosing, so another copy's helper ranked first cannot hide this installation's.
                let own = sources.filter { candidate in
                    guard !candidate.isClosedApp,
                          candidate.bundleID.compare(entry.bundleID, options: .caseInsensitive) == .orderedSame else { return false }
                    // A helper's window folded under the row, pid -1 app or not: only when the helper's live process
                    // belongs to this installation. The choice keeps the helper's pid and launch, which the grant
                    // rechecks against the live owner, with this proof, until it shares.
                    if candidate.ownerBundleID != nil {
                        // A chosen copy shares only its own windows. A helper is matched by installation, so the
                        // other copy's helper window could otherwise win. A single-copy open keeps helpers as before.
                        if chosen { return false }
                        return candidate.isExactWindow
                            && Self.macDockHelperInstalled(pid: candidate.pid, launched: candidate.launched,
                                                           bundleID: entry.bundleID, verifiedPath: url.path)
                    }
                    // Otherwise only the running copy's own windows; a pid -1 app has none, and a row with no process
                    // proves no installation.
                    guard let launched else { return false }
                    return candidate.pid == running.processIdentifier && candidate.launched == launched
                }
                guard let pick = MacDockLayout.windowSource(own) else {
                    answer(false, "\(entry.name) has no window AppShare can share.")
                    return
                }
                source = pick
            } else {
                source = .init(windowID: 0, pid: 0, launched: .launchServices(Date(timeIntervalSince1970: 0)),
                               app: entry.name, title: "", bundleID: entry.bundleID,
                               kind: .installedApp(bundlePath: url.path))
            }
            guard wanted() else { return }
            let verdict = act.verdict()
            guard verdict == .allowed else {
                Stats.shared.bump("macDock.windows.\(verdict)")
                answer(false, act.note(verdict))
                return
            }
            guard let ticket = self.pickerBroker.grantDock(source, from: id, key: key, now: self.pickerNow) else {
                answer(false, "Another choice is under way. Try again in a moment.")
                return
            }
            // Throughout the grant, running app or closed, the installation must stay the one the catalog showed;
            // immediately before each launch, reopen, activation or window it brings up, the Dock must still list
            // the tile too (`beforeAct`).
            let sameInstallation: @Sendable () -> Bool = { entry.installation.stillAt(entry.bundlePath) }
            // A folded helper's process must stay inside it as well, through the grant's last check. A helper that
            // quit or relaunched meanwhile is the grant's owner checks' to refuse, with their own note.
            let helper = source.ownerBundleID == nil ? nil
                : (pid: source.pid, launched: source.launched, bundleID: entry.bundleID, path: url.path)
            let helperInstalled: @Sendable () -> Bool = {
                helper.map {
                    Self.macDockHelperInstalled(pid: $0.pid, launched: $0.launched, bundleID: $0.bundleID,
                                                verifiedPath: $0.path, ifGone: true)
                } ?? true
            }
            Stats.shared.bump(running == nil ? "macDock.windows.launch" : "macDock.windows.share")
            if self.scopedShare?.connection === connection {
                self.stopScopedShare(reason: "viewer.windowChoice", windowSwitch: false, keepConnection: true)
            }
            self.pickerChanged()
            self.startPick(ticket, liveConnection: connection) { [weak self] in
                guard let self else { return }
                let granted = await self.grantPicked(source, ticket: ticket, to: connection,
                                                     foreground: { foreground() && modes.selected == selection
                                                         && sameInstallation() && helperInstalled() },
                                                     beforeAct: act.allows)
                if granted {
                    answer(true, nil)
                } else {
                    let state = self.pickerBroker.state(for: id, key: key)
                    if state.state == .denied {
                        answer(false, act.note(act.verdict()) ?? state.note ?? "\(entry.name) couldn’t be shared.")
                    }
                }
            }
        }
        macDockWindowLookup = (attempt, task)
    }
}
