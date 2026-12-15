import SwiftUI
import Combine
import ImageIO
import Network
import StreamProtocol

// MARK: - Palette

extension Color {
    /// 0xRRGGBB, the way the design boards write colours.
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

/// The live viewer's chrome roles.
enum Palette {
    static var bar: Color { Color(hex: ViewerTheme.palette.bgSurface) }
    static var control: Color { Color(hex: ViewerTheme.palette.bgControl) }
    /// An open or pressed control: one neutral step up.
    static var controlOpen: Color { Color(hex: ViewerTheme.palette.bgControlOpen) }
    static var text: Color { Color(hex: ViewerTheme.palette.textPrimary) }
    static var accent: Color { Color(hex: ViewerTheme.palette.actionPrimary) }
    static var barLabel: Color { text }
    static var muted: Color { text }
    static var panel: Color { Color(hex: ViewerTheme.palette.bgCanvas) }
    static var trackpad: Color { Color(hex: ViewerTheme.palette.bgSurface) }
    static var thumbBody: Color { Color(hex: ViewerTheme.palette.bgControl) }
    static var thumbTitleBar: Color { Color(hex: ViewerTheme.palette.borderPrimary) }
    static var iconFallback: Color { Color(hex: ViewerTheme.palette.borderPrimary) }

    // v2 roles for the stream, bar, picker and Dock lanes.
    static var textSecondary: Color { Color(hex: ViewerTheme.palette.textSecondary) }
    static var textTertiary: Color { Color(hex: ViewerTheme.palette.textTertiary) }
    static var fgSecondary: Color { Color(hex: ViewerTheme.palette.textSecondary) }
    static var fgBrand: Color { Color(hex: ViewerTheme.palette.fgBrand) }
    static var brandSubtle: Color { Color(hex: ViewerTheme.palette.bgBrandSubtle) }
    static var actionPrimary: Color { Color(hex: ViewerTheme.palette.actionPrimary) }
    static var focusRing: Color { Color(hex: ViewerTheme.palette.borderFocus) }
    static let scrim = Color(hex: AppShareDesign.Bg.scrim, opacity: AppShareDesign.Bg.scrimAlpha)
    /// Thumbnail outline and bar top edge over live video.
    static let edgeOnVideo = Color(hex: AppShareDesign.Border.secondaryOnVideo,
                                   opacity: AppShareDesign.Border.secondaryOnVideoAlpha)
}

/// Windows mode asks ContentView to open the existing mode sheet. The default does nothing
/// in the layout harness, which has no mode bar.
struct OpenViewerModeChooserKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

extension EnvironmentValues {
    var openViewerModeChooser: () -> Void {
        get { self[OpenViewerModeChooserKey.self] }
        set { self[OpenViewerModeChooserKey.self] = newValue }
    }
}

// MARK: - Layout selection

/// Which layout a screen gets, decided from its size in points alone: no device check, no idiom,
/// so an iPad at an odd split size and an iPhone each get the layout their dimensions deserve (only
/// the arrangement `.outerPortrait` draws depends on the device; below). The numbers are written
/// for the iPhone Duo (first guessed at 1000×710 and 500×710; the real sizes, from the iOS 27.1
/// simulator, are these, the stream screen's: docs/iphone-duo-plan.md):
///
/// * inner display sideways, open flat or half-folded (the book pose) — 951×669 → `.innerLandscape`
///   (top bar over the stream)
/// * inner display upright, open flat or half-folded (the laptop pose) — 669×951 → `.innerPortrait`
///   (stream over controls)
/// * the cover on its side — 594×466 (678×466 less the camera's strip) → `.outerLandscape`
/// * the cover upright — 382×678 (466×678 less that strip) → `.outerPortrait`
///
/// The outer display is not a different app: it is the same two layouts at compact sizes, because
/// the posture only changed how much room there is, not what the screen is for. The thresholds sit
/// between those sizes with room to spare — 600 separates the cover's 382 pt width from the inner
/// 669, and 560 the cover's 466 pt height from the inner 669. Where the fold runs across the inner
/// display, and whether it is in the way, is the device's word (iOS 27.1, DuoPosture), not the size's.
///
/// The same sizes catch the phones: every iPhone held upright (375–440 pt wide, 320 with Display
/// Zoom) is `.outerPortrait` and on its side `.outerLandscape`, and so is an iPad window narrower
/// than 600 pt held upright (Slide Over, a narrow Split View). On an iPhone `.outerPortrait` draws
/// the phone's arrangement (Noah, 2026-09-27: the picture in a fixed 16:10 pane on top, then the
/// Keyboard button's row, the thumbnails, six keys and the trackpad; `PhonePortraitLayout`), the
/// Duo's outer display included: it has a phone's shape and the same keyboard over its key row. An
/// iPad keeps the compact halves in such a window, as before: the approval covered iPhones and left
/// the iPad as it was (`phoneArrangement`, the one place the layout reads the idiom). To give the
/// Duo's outer display back the halves, draw `.compact` from 480 pt wide (phones are at most 440;
/// docs/iphone-portrait-plan.md, Detection).
enum DuoLayout {
    case innerLandscape, innerPortrait, outerPortrait, outerLandscape

    /// Narrower than this and taller than wide: the outer display held upright.
    static let outerMaxWidth: CGFloat = 600
    /// Shorter than this and wider than tall: the outer display on its side.
    static let outerMaxHeight: CGFloat = 560

    static func of(_ size: CGSize) -> DuoLayout {
        if size.height > size.width, size.width < outerMaxWidth { return .outerPortrait }
        if size.width > size.height, size.height < outerMaxHeight { return .outerLandscape }
        return size.width > size.height ? .innerLandscape : .innerPortrait
    }

    /// The laptop layout, inner or outer: stream on top, the key row and the trackpad below. Only
    /// there does the device draw its own pointer, for the trackpad (PointerPresence).
    var isPortrait: Bool { self == .innerPortrait || self == .outerPortrait }

    /// Whether `.outerPortrait` draws the phone's arrangement: on an iPhone, yes; on an iPad (a
    /// window narrower than 600 pt held upright), no: the compact halves, as before. DEBUG:
    /// `-SillIdiom pad` (or `phone`) draws the other device's, so the harness can photograph an
    /// iPad window's on an iPhone simulator (ContentView's contract).
    static var phoneArrangement: Bool {
        #if DEBUG
        switch UserDefaults.standard.string(forKey: "SillIdiom") {
        case "pad"?: return false
        case "phone"?: return true
        default: break
        }
        #endif
        return UIDevice.current.userInterfaceIdiom == .phone
    }

    /// Whether a screen of this size draws the phone's arrangement.
    static func drawsPhone(_ size: CGSize) -> Bool { of(size) == .outerPortrait && phoneArrangement }
}

// MARK: - Screen

/// Sill's hold on the device's own auto-lock (UIApplication.isIdleTimerDisabled) across its windows
/// (DeviceIdlePolicy, PR #230). Each window's WindowSessionObserver says which session it shows and
/// in which UIWindow, both weak as MacMenuHub's are, so a window that closed leaves nothing, whether
/// or not its stream screen ran its onDisappear; every look lists them afresh: whether a window's
/// scene is foreground active now, whether its session is connected and streaming, and when the
/// person last used it (DeviceIdlePolicy.lastUse: input the person sent the Mac, one of the stream
/// screen's controls, the start of a session the person started, the moment the window came to the
/// front; nothing the device did by itself). It looks again when a scene comes, goes or changes its
/// activation, when a session connects, disconnects or changes its source, when the person uses a
/// session while nothing holds, and when the hold would end. Main thread.
final class DeviceIdleTimer {
    static let shared = DeviceIdleTimer()

    private struct Entry {
        weak var client: StreamClient?
        weak var window: UIWindow?
        /// When its window's scene last came to the front (systemUptime); nil while it is not there.
        var frontSince: Double?
    }
    private var entries: [Entry] = []
    private var observers: [NSObjectProtocol] = []
    private var recheck: Timer?
    /// Whether auto-lock is held off now.
    private(set) var holding = false

    private init() {
        for name in [UIScene.willConnectNotification, UIScene.didDisconnectNotification, UIScene.didActivateNotification,
                     UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification,
                     UIScene.willEnterForegroundNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // A scene's activation state reads its new value once its notification has gone out.
                DispatchQueue.main.async { self?.update() }
            })
        }
    }

    /// A session's screen moved into `window` (nil: out of every window).
    func session(_ client: StreamClient, window: UIWindow?) {
        let kept = entries.first { $0.client === client }
        entries.removeAll { $0.client == nil || $0.client === client }
        if let window {
            entries.append(Entry(client: client, window: window, frontSince: kept?.window === window ? kept?.frontSince : nil))
        }
        update()
    }

    /// The person used a session (input to the Mac, one of the stream screen's controls). While
    /// auto-lock is held off its timer looks again when the hold would end; while it is not, now.
    func used() { if !holding { update() } }

    /// Lists the windows afresh and applies DeviceIdlePolicy.
    func update() {
        let now = ProcessInfo.processInfo.systemUptime
        entries.removeAll { $0.client == nil || $0.window == nil }
        var windows: [DeviceIdlePolicy.Window] = []
        for i in entries.indices {
            guard let client = entries[i].client, let window = entries[i].window else { continue }
            let streaming = client.connected && client.active != .none
            let front = window.windowScene?.activationState == .foregroundActive
            if !front { entries[i].frontSince = nil } else if entries[i].frontSince == nil { entries[i].frontSince = now }
            let used = DeviceIdlePolicy.lastUse(.init(input: client.lastPersonInputAt, control: client.lastActionAt,
                                                      session: client.personSessionAt, front: entries[i].frontSince,
                                                      recording: client.recordingHoldsAwake(now: now)))
            windows.append(DeviceIdlePolicy.Window(foregroundActive: front, streaming: streaming, lastUsedAt: used))
        }
        let ends = DeviceIdlePolicy.holdEnds(windows, now: now, limit: Self.limit)
        recheck?.invalidate()
        recheck = nil
        if let ends {
            let timer = Timer(timeInterval: max(ends - now, 0.5), repeats: false) { [weak self] _ in self?.update() }
            RunLoop.main.add(timer, forMode: .common)
            recheck = timer
        }
        let hold = ends != nil
        guard hold != holding || UIApplication.shared.isIdleTimerDisabled != hold else { return }
        holding = hold
        UIApplication.shared.isIdleTimerDisabled = hold
        #if DEBUG
        if let ends {
            print("idle: auto-lock held off while a window streams, \(Int((ends - now).rounded())) s more without use")
        } else {
            print("idle: auto-lock is the device's own again")
        }
        #endif
    }

    /// DEBUG `-SillIdleLimit <s>`: the hold's limit for one run, to see it end without waiting ten
    /// minutes; DeviceIdlePolicy.idleLimit otherwise, and always in a Release build.
    #if DEBUG
    private static let limit: Double = {
        let s = UserDefaults.standard.double(forKey: "SillIdleLimit")
        return s > 0 ? s : DeviceIdlePolicy.idleLimit
    }()
    #else
    private static let limit = DeviceIdlePolicy.idleLimit
    #endif
}

struct StreamScreen: View {
    @ObservedObject var client: StreamClient
    @ObservedObject private var fileSender: AppleFileSender
    @ObservedObject private var fileReceiver: AppleFileReceiver
    @State private var drawerOpen = false
    @State private var drawerSearchPending = false
    @State private var keyboardShown = false
    @State private var inlineFieldKeyboard = false
    @State private var scopedFieldKeyboard = false
    @ObservedObject private var inlineKeyboardFrame = KeyboardFrameMonitor.shared
    @State private var composerTarget: ComposerTarget?
    @State private var fieldInsertionMessage: String?
    @State private var scopedTrackpadShown = false
    @State private var windowPickerPresented = false
    /// The windows-mode Dock over the picture (MirrorDock.swift): the shared app's windows, then the picker.
    @State private var windowDock = DockPresence()
    @State private var windowDockNow: TimeInterval = 0
    /// Picture strokes on this screen. The session pill tucks when this changes.
    @State private var streamTouch = 0
    /// Taps on the connected mode bar above this screen (ContentView): each hides a shown windows-mode Dock,
    /// while the bar's own control acts in the same tap.
    private var outsideDockTaps = 0
    @State private var appleUpdatePresented = false
    @State private var windowPickerSheetShowing = false
    @State private var disconnectOwner: NWConnection?
    private var confirmDisconnect: Bool { disconnectOwner != nil }
    /// Modifiers held down by the portrait key row until the next key, character or click uses
    /// them. Lives up here so rotating the iPad does not drop a half-typed shortcut.
    @State private var modifiers = StreamModifiers()
    /// The bar's Keyboard button drives the overlay's first responder through this.
    @State private var overlay = InputOverlayProxy()
    /// The Aa control's text scale, device points per Mac point; nil means the Mac window has never
    /// been asked to fit (the control shows 1× for it). Up here, like the key row, so it survives
    /// rotation and both layouts share it.
    @State private var textScale: Double? = nil
    /// The Aa slider is unfolded (finger down): the bars fade their other buttons meanwhile.
    @State private var scaleOpen = false
    /// The thumbnail whose traffic-light submenu is open (held for ThumbnailHold's length, 0.5 s unless
    /// changed in Settings; issue #113). The bars clip their content, so the submenu is drawn by this
    /// root, anchored to the thumbnail's frame.
    @State private var windowMenu: UInt32? = nil
    /// The Settings panel (the Mac's streaming settings) is open. Up here, next to the drawer, so a
    /// rotation keeps it open and it re-anchors in the other layout.
    @State private var settingsOpen = false
    /// The keyboard was up (the overlay first responder) when the panel opened: closing the panel
    /// puts it back.
    @State private var keyboardBeforeSettings = false
    /// The Menus pull-down closed the Settings panel, which had taken the keyboard down: it comes
    /// back when the pull-down goes (`menusClosed`).
    @State private var keyboardAfterMenus = false
    /// The Menus pull-down is open: it takes the arrows and Return itself, so a hardware keyboard's
    /// hold lets go meanwhile (`keyboardTakers`).
    @State private var menusOpen = false
    /// Pair This iPad… (the panel's Away from home group): the pairing overlay covers the stream.
    /// Up here, like the panel, so a rotation keeps it. An outside sill://pair link shows the same
    /// overlay with its confirmation.
    @State private var pairingOverlay = false
    /// The DEBUG harness's stand-in for the camera (the simulator has none); nil on a device.
    private var scannerOverride: CodeScanner.Mode? = nil
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The stream panel's size in points, reported by whichever layout is showing.
    @State private var panelSize: CGSize = .zero
    /// The area the Mac window is fitted to: the scoped pane above a docked keyboard (StreamFit.fitSize).
    @State private var scopedFitSize: CGSize = .zero
    @State private var scopedFitKeyboardEvent: CFTimeInterval?
    /// A hardware keyboard is attached: its docked shortcut bar takes height from the scoped picture.
    @State private var hardwareKeyboardAttached = false
    /// The picture's pinch zoom (StreamZoom, issue #65): one per stream screen, so a turn keeps it and
    /// the next session starts at 1×. Held, not watched (`@State`, as `overlay` is; a `@StateObject`
    /// would redraw this whole screen at every step of a pinch): only the picture's own view watches it
    /// (ZoomedStreamView).
    @State private var zoom = StreamZoomModel()
    @AppStorage(StreamZoom.followPointerKey) private var followsTrackpadPointer = false
    @State private var resetZoomOnScopedPicture = false
    /// The viewport send waiting out its debounce, if any.
    @State private var pendingViewport: Task<Void, Never>? = nil
    @State private var lastScopedViewport: Viewport?
    @State private var lastScopedViewportSession: Date?
    /// The line over the stream while the link cannot carry the quality (docs/remote-bundle-plan.md
    /// §6.7; AwayCopy's LinkLine), and its next look (the linger's end).
    @State private var linkLine = LinkLine()
    @State private var linkLineCheck: Task<Void, Never>? = nil

    // The first-run tour (TourPolicy, TourOverlay; docs/first-run-walkthrough-plan.md). One stream
    // screen is one session. What the session decided is `client.tourSession`, which outlives the
    // screen: the automatic reconnect's session goes on with it (TourPolicy.nextSession).
    /// The tour on screen, if any. While it shows the layouts take no touch and the keyboard is down.
    @State private var tour: TourRun? = nil
    @State private var tourHandoff: Task<Void, Never>?
    @State private var tourFileConsentID: UUID?
    @State private var tourOwner: ScopedTourPicture?
    /// Where the tour's targets are, as the layout on screen reports them.
    @State private var tourTargets: [TourTarget: CGRect] = [:]
    /// The Keyboard toggle on the Duo's inner display (#215), while it shows: the clipboard's chip keeps clear.
    @State private var scopedKeysHeight = StreamFit.terminalKeyBar
    @State private var keyboardToggleFrame: CGRect? = nil
    /// This session's first picture (the Mac's name, a frame size, a source), systemUptime.
    @State private var tourPictureStart: TourPictureStart?
    /// The layout on screen (nil until the screen has a size), and when it began.
    @State private var tourLayout: TourLayout? = nil
    @State private var layoutAt: Double = ProcessInfo.processInfo.systemUptime
    /// The decision waiting out its beat.
    @State private var tourWait: Task<Void, Never>? = nil
    /// Every touch on the screen, taken by none.
    @State private var touches = TouchWatch()
    @State private var tourStore = TourStore()
    @AppStorage(PhoneKeyRow.arrowKeysKey) private var tourArrowKeys = PhoneKeyRow.arrowKeysDefault
    @AppStorage(PhoneKeyboardLift.switchKey) private var tourHideThumbnails = PhoneKeyboardLift.defaultOn
    /// The keyboard comes back when the tour ends: it was up when the tour came, or when the
    /// Settings panel that started it opened.
    @State private var tourKeyboardAfter = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    /// The Duo's hinge (iOS 27.1, DuoPostureReader): with the fold, the book and laptop poses.
    @Environment(\.duoEnvironment) private var duoEnvironment
    /// This device's Larger Picture switch (the Settings panel's This iPhone; docs/larger-picture-plan.md).
    /// It acts only while a window streams (`largerPictureNow`).
    @AppStorage(StreamClient.largerPictureKey) private var largerPicture = false
    /// Larger Picture as it was in effect when the Settings panel opened (`largerPictureNow`), which
    /// the arrangement keeps until the panel closes; nil while it is closed. The panel hangs under row
    /// 1, which the arrangement moves by the picture's growth (157 pt on an 18 Pro Max), so a change
    /// applied at once would move the panel under the finger: the switch flipped there, or what
    /// streams changing meanwhile (a window closed on the Mac, another device's pick). It applies as
    /// the panel goes, in the same motion.
    @State private var largerPictureHeld: Bool? = nil

    // Full screen (docs/full-screen-plan.md; FullScreenPolicy, FullScreen.swift): Sill's interface hidden, the
    // picture in the screen's room. Up here, as the drawer is, so a rotation and a trip to another app keep it;
    // a new session's screen (a launch, a reconnect) starts with everything shown, and nothing is stored.
    /// How much of the interface shows.
    @State private var chrome: ChromeLevel = .shown
    /// The swipe in from the left bezel while it drags: how far the interface has come in (0…1), drawn over
    /// the hidden picture (`revealPreview`); nil otherwise.
    @State private var reveal: CGFloat? = nil
    /// Whether the controls slide in and out with the left edge as they come and go; off for the moment an
    /// interactive swipe in lands, whose preview has brought them in already.
    @State private var chromeSlides = true
    /// Sill's window covers the screen (FullScreenEdges; FullScreenPolicy.offered): full screen is offered.
    @State private var coversScreen = true
    /// The window's safe area while the controls last showed (its status bar's room included): where the swipe
    /// in's preview lays them out, so they land where the shown layout puts them; nil before any was read.
    @State private var shownInsets: FullScreenPolicy.Insets? = nil
    /// The window's safe area as UIKit has it now (FullScreenEdges): full screen's room is measured by it, since
    /// this screen's reader, which ignores the safe area while hidden, then reports none (`deviceInsets`).
    @State private var windowInsets: FullScreenPolicy.Insets? = nil
    /// The harness's fake screen's safe area (ContentView's LayoutHarness, DEBUG), which stands for the window's
    /// there; nil on a device.
    @Environment(\.harnessSafeArea) private var harnessSafeArea
    /// The person's own software keyboard was up when the interface hid: it comes back with the interface.
    @State private var keyboardBeforeHide = false
    /// The hint over the hidden picture (FullScreenHint), the first few times, and its fade.
    @State private var hintShown = false
    @State private var hintFade: Task<Void, Never>? = nil
    /// How many times the hint has shown on this device (FullScreenPolicy.showsHint).
    @AppStorage(StreamScreen.fullScreenHintsKey) private var hintsShown = 0
    /// Shake to Show Controls (Settings › This iPad): on unless turned off (FullScreenPolicy.shakeShows).
    @AppStorage(FullScreenPolicy.shakeKey) private var shakeShowsControls = true
    /// Pinch (Settings › This iPad, PinchRouting, PR #261): Zoom Picture unless Zoom on ‹Mac› is chosen. Watched to
    /// undo the picture's zoom as fingers' pinch changes hands (`fingersPinch`), and for the tour's pinch row.
    @AppStorage(PinchRouting.zoomOnMacKey) private var pinchZoomsMac = PinchRouting.zoomOnMacDefault
    /// Rotate on ‹Mac› (PinchRouting): off unless turned on; for the tour's pinch row.
    @AppStorage(PinchRouting.rotateKey) private var rotateOnMac = PinchRouting.rotateDefault
    /// Share Clipboard (StreamClient.clipboardKey): the chip's card shows while it is off, and this
    /// reads it so the card goes as the switch does.
    @AppStorage(StreamClient.clipboardKey) private var clipboardOn = false
    /// This screen turned iOS's Shake to Undo off for the app (FullScreenPolicy.shakeToUndoOff), so it is the
    /// one to turn it back on.
    @State private var shakeToUndoTurnedOff = false
    static let fullScreenHintsKey = "Sill.fullScreenHints"
    #if DEBUG
    /// The console says once when a decision starts to wait.
    @State private var tourWaitLogged: Double? = nil
    /// `-SillTourPress skip@S` skips once.
    @State private var tourSkipPressed = false
    #endif

    #if DEBUG
    /// DEBUG only, for the layout harness: start on a given state so a posture can be photographed
    /// with the drawer already open. `StreamScreen(client:)` still means exactly what it did.
    init(client: StreamClient, drawerOpen: Bool = false, keyboardShown: Bool = false,
         scaleOpen: Bool = false, textScale: Double? = nil, settingsOpen: Bool = false,
         pairingOverlay: Bool = false, scannerOverride: CodeScanner.Mode? = nil) {
        self.client = client
        self.fileSender = client.fileSender
        self.fileReceiver = client.fileReceiver
        _drawerOpen = State(initialValue: drawerOpen)
        _keyboardShown = State(initialValue: keyboardShown)
        _scaleOpen = State(initialValue: scaleOpen)
        _textScale = State(initialValue: textScale)
        _settingsOpen = State(initialValue: settingsOpen)
        // The panel open over the keyboard, as in a session: it took the keyboard down, and closing
        // it puts it back (`-SillSettings 1 -SillKeyboard 1`).
        _keyboardBeforeSettings = State(initialValue: settingsOpen && keyboardShown)
        // And it holds the Larger Picture it opened with, as `setSettings` does.
        _largerPictureHeld = State(initialValue: settingsOpen
            ? PhonePortraitLayout.largerPicture(switchOn: UserDefaults.standard.bool(forKey: StreamClient.largerPictureKey),
                                                streaming: .init(client.active))
            : nil)
        _pairingOverlay = State(initialValue: pairingOverlay)
        self.scannerOverride = scannerOverride
        // `-SillFullScreen 1`: the interface hidden from the start (FullScreenDebug), and `-SillFullScreenReveal
        // P` the swipe in caught at P of the way, so each can be photographed.
        let debug = FullScreenDebug.current
        _chrome = State(initialValue: debug.startHidden ? .hidden : .shown)
        _reveal = State(initialValue: debug.startHidden ? debug.reveal : nil)
        _hintShown = State(initialValue: debug.startHidden && debug.hint != .off)
    }
    #else
    init(client: StreamClient) {
        self.client = client
        self.fileSender = client.fileSender
        self.fileReceiver = client.fileReceiver
    }
    #endif

    /// The connected mode bar's taps (`outsideDockTaps`).
    func dismissingDock(on taps: Int) -> StreamScreen {
        var screen = self
        screen.outsideDockTaps = taps
        return screen
    }

    var body: some View {
        streamBody
            .confirmationDialog("Which \(client.macDockCopies?.name ?? "app")?",
                                isPresented: windowCopyChooserPresented, titleVisibility: .visible) {
                if let pending = client.macDockCopies, pending.choosesWindow {
                    ForEach(pending.copies, id: \.id) { copy in
                        Button(client.macDockCopyChoiceTitle(copy)) { client.openMacDockCopy(copy.id) }
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
            .onAppear { client.approvalPresenterAppeared() }
            .onDisappear { client.approvalPresenterDisappeared() }
            .overlay {
                if client.approvalPresenterCount > 0, let request = client.phoneApproval {
                    ZStack {
                        Color.black.opacity(0.45).ignoresSafeArea()
                        ApprovalSheet(comparison: request.comparison, onApprove: { client.approvePhone(request) },
                                      onDecline: { client.declinePhone(request) })
                            .padding(AppShareDesign.Space.lg)
                    }
                }
            }
            .onChange(of: outsideDockTaps) { _, _ in windowTappedOutsideDock() }
            .fileImporter(isPresented: $fileSender.picking, allowedContentTypes: [.item]) { [generation = fileSender.generation] result in
                fileSender.picked(result, generation: generation)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.voiceOverStatusDidChangeNotification)) { _ in
                fileSender.restartReceiptClock()
            }
            .tint(Palette.accent)
            .accessibilityHidden(client.hostScopedWindow && scenePhase != .active)
            .overlay {
                // The app-switcher snapshot's privacy cover (C17): whole in its first frame, no fade.
                if client.hostScopedWindow && scenePhase != .active {
                    AppSharePrivacyCover(title: "Hidden",
                                         message: "The Mac window is hidden while AppShare is in the background.",
                                         fades: false)
                        .transaction { $0.animation = nil }
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .top) {
                if scopedFieldKeyboard, canFocusScopedField, client.unlockDialog?.passwordField != true,
                   let hint = client.scopedFieldFocus {
                    ScopedFieldKeyboardInput(secure: hint.state != .text,
                                             grantToken: "\(hint.scope):\(hint.seq)",
                                             canSend: {
                                                 canFocusScopedField && scopedFieldKeyboard
                                                     && client.scopedFieldFocus == hint && client.liveInputGrantToken != nil
                                             },
                                             inputGrantToken: { client.liveInputGrantToken },
                                             send: { client.sendFocusedFieldInput($0, hint: hint, manual: hint.state == .none) },
                                             dismissed: {
                                                 if client.scopedFieldFocus == hint { scopedFieldKeyboard = false }
                                             })
                        .id(hint.scope + ":" + String(hint.seq))
                        .frame(width: 1, height: 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .top) {
                if let target = client.inlineFieldTarget, client.inlineFieldCanEdit, !client.scopedSecureFocused, client.macTerminal == nil {
                    InlineFieldInput(wantsKeyboard: inlineFieldKeyboard, canFocus: canFocusInlineField,
                                     multiline: client.inlineFieldMultiline,
                                     backspaceEnabled: client.inlineFieldBackspaceEnabled,
                                     submitEnabled: client.inlineFieldSubmitEnabled,
                                     literalInput: client.inlineFieldLiteralInput,
                                     commit: { client.commitInlineFieldText($0, into: target, deletingBeforeSegment: $1, submitting: $2) },
                                     dismissed: { if client.inlineFieldTarget == target { inlineFieldKeyboard = false } })
                        .id(target)
                        .frame(width: 120, height: 48)
                        .padding(.top, 64)
                }
            }
            .overlay(alignment: .top) {
                let terminalUnavailable = client.terminalInputUnavailable
                let message = terminalUnavailable
                    ? "iTerm2 keyboard unavailable. Reopen the share. On the Mac, check iTerm2’s Python API and AppShare’s Automation permission."
                    : (fieldInsertionMessage ?? client.sessionInputNotice)
                if let message, scenePhase == .active, !settingsOpen, client.macTerminal == nil {
                    HStack(spacing: 12) {
                        Text(message).font(.callout)
                        if !terminalUnavailable {
                            Button("Dismiss", systemImage: "xmark") {
                                fieldInsertionMessage = nil
                                client.sessionInputNotice = nil
                            }
                                .labelStyle(.iconOnly)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Palette.control, in: RoundedRectangle(cornerRadius: 12))
                    .padding()
                }
            }
            .overlay { incomingFileNotice }
            .overlay { scopedSliderOverlay }
            .overlay { unlockDialogOverlay }
            .sheet(item: $composerTarget) { target in
                composer(for: target)
            }
            .sheet(isPresented: $appleUpdatePresented, onDismiss: client.dismissAppleUpdate) {
                AppleViewerUpdateSheet(client: client)
                    .presentationDetents([.medium])
            }
            .sheet(isPresented: $windowPickerPresented, onDismiss: {
                if windowPickerSheetShowing { client.closeWindowPicker() }
                windowPickerSheetShowing = false
            }) {
                PickerCardGrid(client: client) { windowPickerPresented = false }
                    .modifier(ScopedPickerPresentation())
                    .presentationBackground(Palette.panel)
                    .onAppear { windowPickerSheetShowing = true }
            }
            .onChange(of: client.windowPicker == nil) { _, unavailable in
                if unavailable { windowPickerPresented = false }
            }
            .onChange(of: client.showsInlineAppPicker) { _, showing in
                if showing { windowPickerPresented = false }
            }
            .alert("App Unavailable", isPresented: Binding(
                get: { client.windowPickerProblem != nil },
                set: { if !$0 { client.windowPickerProblem = nil } }
            )) {
                Button("OK") { client.windowPickerProblem = nil }
            } message: {
                Text(client.windowPickerProblem ?? "")
            }
            .alert("Disconnect from the Mac?", isPresented: Binding(
                get: { confirmDisconnect },
                set: { if !$0 { disconnectOwner = nil } }
            ), presenting: disconnectOwner) { owner in
                Button("Disconnect", role: .destructive) {
                    if client.connection === owner { client.disconnect() }
                }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Quit Shared App?", isPresented: Binding(
                get: { client.quitSharedAppConfirmationID != nil },
                // SwiftUI can write false before invoking the selected button. The button or a
                // session invalidation owns dismissal of the captured confirmation.
                set: { _ in }
            ), presenting: client.quitSharedAppConfirmationID) { id in
                Button("Quit App", role: .destructive) { client.confirmQuitSharedApp(id: id) }
                Button("Cancel", role: .cancel) { client.dismissQuitSharedApp() }
            } message: { _ in
                Text("Quitting can close all windows of the shared app. You may need to answer a save prompt on the Mac.")
            }
            .alert("Terminal", isPresented: Binding(
                get: { client.macTerminalNotice != nil },
                set: { if !$0 { client.macTerminalNotice = nil } }
            )) {
                Button("OK") { client.macTerminalNotice = nil }
            } message: {
                Text(client.macTerminalNotice ?? "")
            }
            .onChange(of: client.scopedFieldInsertion) { _, attempt in
                guard let attempt else { return }
                guard let outcome = attempt.outcome else { fieldInsertionMessage = nil; return }
                fieldInsertionMessage = Self.fieldMessage(outcome)
                AccessibilityNotification.Announcement(Self.fieldMessage(outcome)).post()
                if outcome == .inserted, composerTarget == .field(attempt.target) {
                    composerTarget = nil
                }
            }
            .onChange(of: client.inlineFieldIssue) { _, issue in
                fieldInsertionMessage = issue?.rawValue
                if let issue { AccessibilityNotification.Announcement(issue.rawValue).post() }
            }
            .onChange(of: client.inlineFieldTarget) { _, target in
                inlineFieldKeyboard = false
                guard target != nil, pictureReady, canFocusInlineField else { return }
                overlay.setKeyboard(shown: false)
                inlineFieldKeyboard = true
            }
            .onChange(of: canFocusInlineField) { _, canFocus in
                if !canFocus { inlineFieldKeyboard = false }
            }
            .onChange(of: canFocusScopedField, initial: true) { _, _ in
                assignScopedFieldKeyboard(hint: client.scopedFieldFocus)
            }
            .onChange(of: client.scopedFieldFocus) { _, hint in
                if hint?.state == .secure, case .field = composerTarget { composerTarget = nil }
                assignScopedFieldKeyboard(hint: hint)
            }
            .onChange(of: client.scopedFieldTarget) { old, target in
                if case .field(let editing) = composerTarget, editing != target {
                    composerTarget = nil
                    if client.scopedFieldInsertion?.target != editing {
                        AccessibilityNotification.Announcement("The selected Mac field changed.").post()
                    }
                } else if let target, !client.scopedSecureFocused, client.macTerminal == nil, fileReceiver.export == nil {
                    if case .terminal = composerTarget {
                        composerTarget = nil
                    } else if old == nil, composerTarget == nil, !windowPickerPresented,
                              !client.switchingWindow, scenePhase == .active,
                              !overlayShown, !tourOwnsInput, !settingsOpen {
                        fieldInsertionMessage = nil
                        overlay.setKeyboard(shown: false)
                        composerTarget = .field(target)
                    }
                }
            }
            .onChange(of: client.terminalInputAvailable) { _, available in
                modifiers = StreamModifiers()
                if !available {
                    overlay.setKeyboard(shown: false)
                    if case .terminal = composerTarget {
                        AccessibilityNotification.Announcement("Terminal input is no longer available.").post()
                        composerTarget = nil
                    }
                }
            }
    }

    private var streamLayout: some View {
        // Which layout, and at which size — see `DuoLayout` for the thresholds and the Duo posture
        // behind each one.
        GeometryReader { geo in
            let duo = DuoLayout.of(geo.size)
            let layout: TourLayout = duo == .innerLandscape || duo == .outerLandscape ? .landscape
                : (DuoLayout.drawsPhone(geo.size) ? .phone : .portrait)
            // The fold across this screen, in its own space (iOS 27.1 on the Duo; else as before).
            let posture = DuoPosture.read(geo, duoEnvironment)
            // Larger Picture on a phone held upright: the software keyboard its rows are kept above;
            // none with the switch off, while the Desktop or nothing streams (`largerPictureNow`),
            // sideways, on an iPad, on the iPhone Duo (a hinge), and where the picture would be no
            // larger (Display Zoom at 320 pt wide). While the Settings panel is open, Larger Picture
            // as it was in effect when it opened (`largerPictureHeld`). The arrangement, its viewport
            // (PortraitStreamScreen's picture) and the tour's targets and words all follow from this.
            let largerKeyboard = layout == .phone
                ? PhonePortraitLayout.keyboard(for: geo.size, largerPicture: largerPictureHeld ?? largerPictureNow,
                                               foldable: posture.hinge != .unknown) : nil
            // The Settings panel's switch: on an iPhone without a hinge whose picture Larger Picture
            // makes larger, judged on this screen held upright, whichever way it is held now.
            let offersLarger = DuoLayout.phoneArrangement && posture.hinge == .unknown
                && PhonePortraitLayout.offersLargerPicture(screen: geo.size)
            // Full screen (docs/full-screen-plan.md): while hidden this reader takes the whole screen (the
            // safe area ignored), and the picture goes in the room FullScreenPolicy gives (clear of the
            // sensor housing, down to the bottom edge; above the fold in the Duo's laptop pose).
            let hidden = chromeHidden
            let insets = deviceInsets(geo)
            let fold = posture.info(in: geo.size)
            let room = FullScreenPolicy.room(size: geo.size, insets: insets, choice: Self.roomChoice,
                                             topIsStatusBar: !DuoLayout.phoneArrangement,
                                             foldTop: fold.horizontalBand?.minY)
            ZStack {
                Group {
                    if usesScopedViewer {
                        scopedViewer(size: geo.size, origin: geo.frame(in: .global).origin, hidden: hidden,
                                     room: room, posture: posture, bottomInset: insets.bottom)
                    } else {
                        layouts(duo, size: geo.size, posture: posture, largerKeyboard: largerKeyboard, hidden: hidden, room: room)
                    }
                }
                // Under the pairing overlay and the tour nothing takes a touch: not the bar, and
                // not the stream's UIKit input view (nor, so, the Pencil, a hover or a key).
                .ignoresSafeArea(showsInlinePicker ? [] : .keyboard)
                .opacity(client.macTerminal == nil ? 1 : 0)
                .allowsHitTesting(!overlayShown && !tourOwnsInput && !settingsOpen && client.macTerminal == nil)
                .accessibilityHidden(while: settingsOpen || client.macTerminal != nil || tourOwnsInput)
                // The pointer sprite follows the layout: the trackpad's arrow shows only in the
                // laptop layout, and a rotation re-renders it at once; the Mac's arrow stays. Full screen
                // has no trackpad, so none of its arrow either.
                .onChange(of: (usesScopedViewer ? scopedTrackpadShown : DuoLayout.of(geo.size).isPortrait) && !hidden, initial: true) { _, portrait in
                    client.setPointerLayout(portrait: portrait)
                }
                // The clipboard's chip on screen or not: its 20 s run only while it is, and VoiceOver
                // is told when it first shows (ClipboardPolicy.chipCounts).
                .onChange(of: clipboardChipOnScreen, initial: true) { _, onScreen in
                    client.clipboardChipShown(onScreen)
                }
                // The swipe in from the left bezel, while it drags: the interface as it will be, coming in
                // with the finger over the hidden picture, which shows through its picture's pane.
                if hidden, client.macTerminal == nil, let progress = reveal {
                    if usesScopedViewer {
                        scopedHeader(fold: fold, width: geo.size.width)
                            .opacity(min(1, progress))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                            .frame(maxHeight: .infinity, alignment: .top)
                    } else {
                        revealPreview(progress, size: geo.size, posture: posture, insets: insets)
                    }
                }
                // The hint, the first few times the interface hides: how to bring it back, by the left edge.
                if hidden, client.macTerminal == nil, hintShown {
                    FullScreenHint()
                        .padding(.leading, room.minX + 18)
                        .padding(.trailing, 18)
                        .frame(width: geo.size.width, alignment: .leading)
                        .position(x: geo.size.width / 2, y: room.midY)
                        .transition(.opacity)
                }
                // The clipboard's chip (docs/clipboard-plan.md): a sibling after the layouts, so its
                // Paste button and Dismiss take their touches over the stream's UIKit input view, and
                // nothing else does (the frame around it is empty). Near the bar, off the link's line,
                // inside the stream panel's corner; never while something is open over the stream.
                // A recording's note (#284) in the chip's corner; the chip waits while it shows.
                if clipboardChipAllowed, let note = client.recordingNote, let panel = tourTargets[.stream] {
                    let corner = ClipboardPolicy.chipCorner(landscape: layout == .landscape, linkLineShown: streamLine != nil)
                    let widest = corner == .bottomTrailing ? DuoPosture.clipboardChipMaxWidth(panel: panel, toggle: keyboardToggleFrame)
                                                           : max(0, panel.width - 16)
                    RecordingNoteView(note: note)
                        .frame(maxWidth: widest, alignment: .trailing)
                        .padding(8)
                        .frame(width: panel.width, height: panel.height,
                               alignment: corner == .topTrailing ? .topTrailing : .bottomTrailing)
                        .position(x: panel.midX, y: panel.midY)
                        .transition(.opacity)
                } else if clipboardChipAllowed, client.clipboardChip || client.clipboardNote != nil || fileSender.status != nil, let panel = tourTargets[.stream] ?? (fileSender.status != nil ? room : nil) {
                    let corner = ClipboardPolicy.chipCorner(landscape: layout == .landscape, linkLineShown: streamLine != nil)
                    let pages = fold.verticalBand == nil ? nil : fold.pages(in: panel)
                    let trailingPage = pages.map { $0.trailing.width >= CGFloat(AppShareDesign.MinTarget.ios)
                        ? $0.trailing : $0.leading } ?? panel
                    let chipPanel = posture.clearOfOcclusions(trailingPage)
                    // Never over the Keyboard toggle in the pane's other bottom corner (#215).
                    let widest = corner == .bottomTrailing ? DuoPosture.clipboardChipMaxWidth(panel: chipPanel, toggle: keyboardToggleFrame)
                                                           : max(0, chipPanel.width - 16)
                    Group {
                        if fileSender.status != nil {
                            AppleFileSendChip(sender: fileSender)
                        } else { ClipboardChip(client: client) }
                    }
                        .frame(maxWidth: widest, alignment: .trailing)
                        .padding(8)
                        .frame(width: chipPanel.width, height: chipPanel.height,
                               alignment: corner == .topTrailing ? .topTrailing : .bottomTrailing)
                        .position(x: chipPanel.midX, y: chipPanel.midY)
                        .transition(.opacity)
                } else if clipboardChipAllowed, DuoLayout.phoneArrangement,
                          !clipboardOn, ClipboardPolicy.hostTakes(client.hostClipboard),
                          client.clipboardNote == nil, fileSender.status == nil,
                          fileReceiver.state == .idle, let panel = tourTargets[.stream] {
                    // The switch is off: the card says so where the chip would be, and turning it on
                    // hands the corner back to the chip. It reserves no room of the picture's.
                    let corner = ClipboardPolicy.chipCorner(landscape: layout == .landscape, linkLineShown: streamLine != nil)
                    let pages = fold.verticalBand == nil ? nil : fold.pages(in: panel)
                    let trailingPage = pages.map { $0.trailing.width >= CGFloat(AppShareDesign.MinTarget.ios)
                        ? $0.trailing : $0.leading } ?? panel
                    let chipPanel = posture.clearOfOcclusions(trailingPage)
                    let widest = corner == .bottomTrailing ? DuoPosture.clipboardChipMaxWidth(panel: chipPanel, toggle: keyboardToggleFrame)
                                                           : max(0, chipPanel.width - 16)
                    ClipboardCard(client: client)
                        .frame(maxWidth: widest, alignment: .trailing)
                        .padding(8)
                        .frame(width: chipPanel.width, height: chipPanel.height,
                               alignment: corner == .topTrailing ? .topTrailing : .bottomTrailing)
                        .position(x: chipPanel.midX, y: chipPanel.midY)
                        .transition(.opacity)
                }
                if let terminal = client.macTerminal {
                    let bounds = CGRect(origin: .zero, size: geo.size)
                    let page = posture.clearOfOcclusions(fold.preferredPage(in: bounds, minimumLeadingExtent: 200))
                    let simulatedBookFold: CGRect? = {
                        guard case .standIn = duoEnvironment.source else { return nil }
                        let origin = geo.frame(in: .global).origin
                        return fold.verticalBand?.offsetBy(dx: origin.x, dy: origin.y)
                    }()
                    ZStack(alignment: .topLeading) {
                        Color.black.ignoresSafeArea(.container)
                        MacTerminalPanel(session: terminal,
                                         bookFold: fold.verticalBand,
                                         simulatedBookFold: simulatedBookFold,
                                         backLabel: scopedWindow == nil ? "Apps" : "Shared App",
                                         leadingInset: scopedHeaderLeadingInset,
                                         inputBlocked: terminalInputBlocked) {
                            client.closeMacTerminal()
                        }
                        .id(terminal.id)
                        .frame(width: page.width, height: page.height)
                        .padding(.leading, page.minX)
                        .padding(.top, page.minY)
                    }
                    .allowsHitTesting(!terminalInputBlocked)
                    .accessibilityElement(children: .contain)
                    .accessibilityAddTraits(.isModal)
                    .accessibilityHidden(while: terminalInputBlocked)
                }
                if settingsOpen {
                    HostSettingsPanel(client: client, close: { setSettings(false) }, disconnect: requestDisconnect,
                                      pairThisDevice: openPairingOverlay,
                                      takeTour: takeTour, whatsNew: showWhatsNew, tourAvailable: !tourUnavailable,
                                      fullScreen: fullScreenRow, bottomInset: insets.bottom)
                        .transition(settingsTransition)
                        .zIndex(1)
                }
                // The tour: a sibling above the layouts, as the pairing overlay is, and under it: an
                // outside link puts the tour aside until the overlay has closed.
                if let run = tour, tourOnScreen {
                    // With Larger Picture no thumbnails: the bar card is about Apps, and the cards
                    // upright stand in the picture's whole room, the black under a short picture. The
                    // words follow what this Mac and this device have now (TourFeatures).
                    let features = withPinch(tourFeatures)
                    let copy = usesScopedViewer
                        ? TourPolicy.scopedCopy(run.at, chooseApp: client.windowPicker != nil, trackpadShown: scopedTrackpadShown)
                        : tourCopy(run, layout, keysOnItsSide: posture.onInnerDisplay,
                                   thumbnails: largerKeyboard == nil, features: features)
                    TourOverlay(run: run, copy: copy,
                                layout: layout, scoped: usesScopedViewer, targets: tourTargets,
                                thumbnails: largerKeyboard == nil,
                                room: usesScopedViewer ? nil : largerKeyboard.map { PhonePortraitLayout(size: geo.size, keyboard: $0).picture },
                                screen: geo.size, bottomInset: geo.safeAreaInsets.bottom,
                                next: tourNext, skip: tourSkip, openSettings: tourOpenSettings)
                        .transition(.opacity)
                        #if DEBUG
                        // The console's line for the photo gates: each card's rows and what they looked at.
                        .onChange(of: Self.tourRowsLine(run, copy, features), initial: true) { _, line in print(line) }
                        #endif
                }
                // A sibling in the same stack, not an `.overlay`: over the stream's UIKit input
                // view, only a sibling drawn after it received the touches (measured on the
                // simulator: an overlay's buttons were drawn but never tapped).
                if overlayShown {
                    PairingOverlay(client: client, scannerMode: scannerOverride ?? .live,
                                   close: { withAnimation(.easeOut(duration: 0.2)) { pairingOverlay = false } })
                }
            }
            .coordinateSpace(.named(TourSpace.name))
            .onPreferenceChange(TourTargetsKey.self) { tourTargets = $0 }
            .onPreferenceChange(KeyboardToggleFrameKey.self) { keyboardToggleFrame = $0 }
            .onChange(of: layout, initial: true) { _, now in layoutChanged(to: now) }
            // A thumbnail's lights hang from the strip, which Larger Picture's arrangement has none
            // of: when the arrangement changes under them (what streams changed, or a turn), they
            // close rather than wait, unseen, to come back with the strip.
            .onChange(of: largerKeyboard != nil) { _, _ in
                #if DEBUG
                if windowMenu != nil { print("lights: closed, the phone's arrangement changed under them") }
                #endif
                closeWindowMenu()
            }
            .background(TouchWatcher(watch: touches))
            // Full screen's edges on the window: the swipe in from the left edge and the pointer at the edge
            // while the interface is hidden (nothing while it shows), the shake, and whether the window covers
            // the screen.
            .background(fullScreenEdges)
            // The layouts and the overlays share this screen's space, and so its fold; the inner
            // display gives the picture the status bar's strip in every pose.
            .duoFold(posture, size: geo.size, screen: "stream screen")
            .duoStatusBar(posture, size: geo.size)
            .modifier(FullScreenSystem(hidden: hidden))
            .environment(\.largerPictureOffered, offersLarger)
            // Whether the Mac takes a pinch, for every trackpad on this screen (TrackpadView: Pinch's Zoom on ‹Mac›).
            .environment(\.macTakesPinch, PinchRouting.macTakes(client.hostPinch))
            #if DEBUG
            // The console's line for the gates: what Larger Picture's rule made of the switch and of
            // what streams, on a phone held upright, each time one of them or the outcome changes.
            .onChange(of: layout == .phone ? largerPictureLine(largerKeyboard) : "", initial: true) { _, line in
                if !line.isEmpty { print(line) }
            }
            #endif
        }
    }

    private var streamSession: some View {
        streamLayout
        .background(Color.black)
        .accessibilityHidden(client.switchingWindow && client.macTerminal == nil)
        .overlay {
            if client.switchingWindow && client.macTerminal == nil {
                WindowSwitchProgress(cancel: client.reconnectingWindow ? client.cancelWindowSelection : client.disconnect)

            }
        }
        .overlayPreferenceValue(WindowMenuAnchorKey.self) { anchor in
            if let anchor, let id = windowMenu, let window = client.windows.first(where: { $0.id == id }) {
                WindowLightsMenu(anchor: anchor, window: window,
                                 command: { action in client.command(action, window: id); closeWindowMenu() },
                                 dismiss: closeWindowMenu,
                                 alwaysBelow: DuoLayout.drawsPhone)
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.25, bounce: 0.2), value: windowMenu)
        .onChange(of: client.pendingLink) { _, link in
            // An outside link while streaming: the panel and the keyboard go first, as for Pair This iPad….
            if link != nil { openLinkOverlay() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { cancelTourHandoff() }
            // A gesture cut short by a scene change never ends: put the transient UI away.
            if phase != .active {
                modifiers = StreamModifiers()
                scaleOpen = false; windowMenu = nil; windowPickerPresented = false; appleUpdatePresented = false
                overlay.view?.discardPendingReturn()
                overlay.view?.cancelFloatingScrub()
            }
            if phase == .background {
                composerTarget = nil
                client.closeMacTerminal(preserveVisibility: true)
            }
            if phase == .active {
                if usesScopedViewer { sendViewport() }
            }
        }
        // One thing open at a time: the Aa ruler and a thumbnail's traffic lights put the Settings
        // panel away. (Opening the panel closes them, the drawer and the keyboard.)
        .onChange(of: scaleOpen) { _, open in if open { closeSettings(.bar) } }
        .onChange(of: windowMenu) { _, menu in if menu != nil { closeSettings(.bar) } }
        // Let the keyboard shorten the geometry reader while the inline picker is searching.
        .ignoresSafeArea(client.macTerminal == nil ? (showsInlinePicker ? .container : .all) : [],
                         edges: chromeHidden ? .all : .bottom)
        .onAppear {
            // Where the software keyboard is, from now on: the laptop pose's key row follows it (#215).
            _ = KeyboardFrameMonitor.shared
            // A click, a key, a pick, a menu item or a gesture from anywhere on this screen, before it
            // goes out: the input view sends what is still composed, then forgets what was typed, which
            // dictation and an input method may revise (#138).
            let proxy = overlay
            client.onCaretMayMove = { [weak proxy] in proxy?.caretMayHaveMoved() }
            client.displayView.onPresentedGeometryChange = { [weak proxy] in proxy?.view?.pictureGeometryChanged() }
            // A fresh connection starts on the Desktop (the client asks for it as soon as the host
            // reports nothing streaming), so the drawer stays closed until the user opens it.
            sendViewport()
            // A link that came in before this connection did waits here now.
            if client.pendingLink != nil { openLinkOverlay() }
            #if DEBUG
            runLaunchArguments()
            #endif
        }
        .onChange(of: client.scopedWindowSwitch) { _, _ in
            overlay.view?.discardPendingReturn()
            overlay.view?.cancelFloatingScrub()
            modifiers = StreamModifiers()
            keyboardAfterMenus = false
            menusClosed()
        }
        .onChange(of: client.scopedPictureScope) { _, scope in
            if resetZoomOnScopedPicture, let scope, scope == client.scopedWindowSwitch {
                resetZoomOnScopedPicture = false
                zoom.reset()
            }
        }
        .onChange(of: client.active) { previous, source in
            cancelTourHandoff()
            overlay.view?.cancelHold()
            overlay.view?.discardPendingReturn()
            overlay.view?.cancelFloatingScrub()
            modifiers = StreamModifiers()
            if client.scopedWindowSwitch != nil, menusOpen {
                keyboardAfterMenus = false
                menusClosed()
            }
            switch composerTarget {
            case .terminal(let target, _) where target != source:
                composerTarget = nil
            case .field(let target) where target.source != source:
                composerTarget = nil
            default:
                break
            }
            if source == .none {
                scopedTrackpadShown = false
                disconnectOwner = nil
            }
            // Keep the outgoing window's zoom while its replacement is still on the wire.
            resetZoomOnScopedPicture = false
            if case .window = previous, case .window = source, let scope = client.scopedWindowSwitch {
                resetZoomOnScopedPicture = scope != client.scopedPictureScope
            }
            if !resetZoomOnScopedPicture { zoom.reset() }
            if source != .none { withAnimation(.easeOut(duration: 0.18)) { drawerOpen = false } }
            // Another source, whoever picked it: the Mac's caret is in another window (#138). A pick or a
            // launch from this device has let go of what was typed already, before it went out.
            overlay.caretMayHaveMoved()
            // The host sizes a window as it selects it, from the last viewport it has; this repeat
            // is for a host that restarted, or a window that was picked from the Mac's side.
            sendViewport()
        }
        .onChange(of: client.connected) { _, up in
            if up {
                sendViewport()
            } else {
                overlay.view?.discardPendingReturn()
                overlay.view?.cancelFloatingScrub()
                modifiers = StreamModifiers()
                composerTarget = nil
            }
        }
        .onChange(of: client.connectedAt) { _, _ in if usesScopedViewer { sendViewport() } }
        // Who two fingers' pinch on the picture belongs to (PinchRouting): under Zoom on ‹Mac› the picture never
        // zooms, so nothing could undo a zoom made before; it is the whole picture again as the choice changes,
        // or as a Mac that takes the pinch comes or goes (the review of #261: a picture left stuck zoomed).
        .onChange(of: fingersPinch) { _, _ in zoom.reset() }
    }

    private var streamViewportUpdates: some View {
        streamSession
        // A hardware keyboard (docs/hardware-keyboard-plan.md §2): the input view takes the keyboard by
        // itself while one is attached and nothing open takes it, never as the person's own.
        .onReceive(HardwareKeyboardMonitor.shared.$attached) {
            overlay.update(attached: $0)
            hardwareKeyboardAttached = $0
        }
        .onChange(of: keyboardTakers, initial: true) { _, takers in
            if !takers.isEmpty { modifiers = StreamModifiers() }
            overlay.update(takers: takers)
        }
        .onChange(of: chromeHidden) { _, hidden in
            if hidden { modifiers = StreamModifiers() }
        }
        .onChange(of: client.liveInputGrantToken) { _, _ in modifiers = StreamModifiers() }
        .onChange(of: client.macTerminal == nil) { _, closed in
            if closed { sendViewport(after: 0.25) }
            else { pendingViewport?.cancel() }
        }
        .onChange(of: canRestoreMacTerminal, initial: true) { _, allowed in
            if allowed {
                client.openMacTerminal(restoring: true)
                if client.macTerminal != nil { prepareMacTerminalInput() }
            }
        }
        // Rotation animates, and a Mac window resize restarts the stream, so let the size settle.
        .onChange(of: panelSize) { _, _ in if !usesScopedViewer { sendViewport(after: 0.25) } }
        // Same wait for Aa: cycling from Off to 0.8× passes three sizes nobody wants the Mac to try.
        .onChange(of: textScale) { _, _ in sendViewport(after: 0.25) }
        // Full screen: the interface comes back by itself whenever something needs it (FullScreenPolicy.mustShow).
        // Shake to Show Controls turned on or off (Settings): Shake to Undo follows while hidden.
        .onChange(of: shakeShowsControls) { _, _ in applyShakeToUndo() }
        .onChange(of: FullScreenPolicy.mustShow(fullScreenSituation)) { _, reason in
            if let reason, chrome != .shown { showChrome(by: reason.rawValue, person: false) }
        }
        // The stream rate follows the panel (`StreamClient.wantedFPS`): re-send when Low Power Mode
        // toggles or the screen's mode changes. Both notifications can arrive off the main thread.
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: RunLoop.main)) { _ in
            sendViewport(after: 0.25)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.modeDidChangeNotification).receive(on: RunLoop.main)) { _ in
            sendViewport(after: 0.25)
        }
        // Away from home the stream rate follows the route (60 fps through a VPN or the internet): a
        // session that stops being away (the move home) asks for its full rate whatever path it took
        // (docs/remote-bundle-plan.md §7.3).
        .onChange(of: client.remoteRoute) { _, _ in sendViewport() }
    }

    private var streamBody: some View {
        streamViewportUpdates
        // The link's line over the stream (§6.7): a report arriving or clearing, or the panel, the
        // drawer or the pairing overlay opening or closing over it.
        .onChange(of: linkReportLine, initial: true) { _, _ in updateLinkLine() }
        .onChange(of: linkLineAllowed) { _, _ in updateLinkLine() }
        // The off-console view (docs/off-console-plan.md): VoiceOver hears what the picture is, once, as it comes.
        .onChange(of: client.lockView) { _, on in if on { AccessibilityNotification.Announcement(LockedMac.viewLine).post() } }
        // The tour: the first picture starts its beat; an outside link puts it aside and back.
        .onChange(of: pictureReady, initial: true) { _, ready in if ready { pictureCame() } }
        .onChange(of: scopedTourPicture, initial: true) { old, picture in
            if old != picture { cancelTourHandoff() }
            if tour != nil, tourOwner != picture { endTour() }
            guard usesScopedViewer else { return }
            if picture == nil {
                tourPictureStart = nil
                tourWait?.cancel()
                tourWait = nil
            } else {
                pictureCame()
            }
        }
        // The bar's own controls used, by a tap or by VoiceOver, Switch Control, Voice Control or
        // Full Keyboard Access (none of which makes a touch): something happening, for its rule.
        .onChange(of: drawerOpen) { _, open in
            client.noteAction()
            drawerSearchPending = open && AppDrawer.searchesOnOpen(personsKeyboardUp: keyboardShown, client: client)
        }
        .onChange(of: modalInputBlocked, initial: true) { _, blocked in
            client.inputModalBlocked = blocked
            if blocked {
                overlay.view?.discardPendingReturn()
                overlay.view?.cancelFloatingScrub()
            }
        }
        .onChange(of: settingsOpen) { _, _ in client.noteAction() }
        .onChange(of: keyboardShown) { _, _ in client.noteAction() }
        .onChange(of: scaleOpen) { _, _ in client.noteAction() }
        .onChange(of: textScale) { _, _ in client.noteAction() }
        .onChange(of: tourCard, initial: true) { _, card in tourCardChanged(card) }
        .onChange(of: tourPausesInput, initial: true) { _, paused in client.inputPaused = paused }
        .onChange(of: sessionModalOpen) { _, open in if open { cancelTourHandoff() } }
        .onChange(of: client.connection.map(ObjectIdentifier.init)) { _, _ in cancelTourHandoff() }
        .onChange(of: tourUnavailable) { _, unavailable in
            if unavailable {
                cancelTourHandoff()
                if tour != nil { endTour() }
            }
        }
        .onChange(of: offeredFileID) { _, offer in
            if offer != tourFileConsentID { tourFileConsentID = nil }
        }
        .onChange(of: tourVoiceOver) { _, _ in carryTour(reason: "VoiceOver") }
        // The session is over: a decision still waiting out its beat must not land in the next
        // session's `client.tourSession`.
        .onDisappear(perform: streamDisappeared)
    }

    private func streamDisappeared() {
        cancelTourHandoff()
        client.invalidateQuitSharedApp()
        client.closeMacTerminal(preserveVisibility: true)
        client.clearPendingScopedSwitch()
        pendingViewport?.cancel()
        pendingViewport = nil
        tourWait?.cancel()
        tourWait = nil
        // Shake to Undo back for the rest of the app, should this screen go while hidden.
        if shakeToUndoTurnedOff {
            UIApplication.shared.applicationSupportsShakeToEdit = true
            shakeToUndoTurnedOff = false
        }
    }

    // MARK: The link's line

    /// What the Mac's report says for the line now: nil while the link keeps up.
    private var linkReportLine: String? {
        let host = client.settings.host
        return AwayCopy.streamLine(link: host?.link, away: host?.away, mac: client.macName.isEmpty ? "the Mac" : client.macName)
    }

    /// Nothing open over the stream: the Settings panel (which has the callout), the drawer, the
    /// pairing overlay, the first-run tour (its dim and card; VoiceOver is on its card meanwhile).
    private var linkLineAllowed: Bool { !settingsOpen && !drawerOpen && !overlayShown && !tourOwnsInput && client.macTerminal == nil }

    /// The clipboard's chip shows where the link's line may, and not over a thumbnail's lights or the
    /// Aa ruler either (the Settings panel has its own Paste).
    private var clipboardChipAllowed: Bool { linkLineAllowed && windowMenu == nil && !scaleOpen }

    /// The chip itself on screen, not its note in its place: its time runs only then.
    private var clipboardChipOnScreen: Bool {
        clipboardChipAllowed && client.clipboardChip && client.clipboardNote == nil && client.recordingNote == nil && tourTargets[.stream] != nil
    }

    /// Runs LinkLine on the report and what is open, says the line once a spell, and looks again at
    /// the linger's end.
    private func updateLinkLine() {
        if let words = linkLine.update(report: linkReportLine, allowed: linkLineAllowed, now: ProcessInfo.processInfo.systemUptime) {
            AccessibilityNotification.Announcement(words).post()
            #if DEBUG
            print("link: the stream's line “\(words)” (announced)")
            #endif
        }
        linkLineCheck?.cancel()
        linkLineCheck = nil
        guard let at = linkLine.recheckAt else { return }
        linkLineCheck = Task { @MainActor in
            try? await Task.sleep(for: .seconds(max(0.01, at - ProcessInfo.processInfo.systemUptime)))
            if !Task.isCancelled { updateLinkLine() }
        }
    }

    /// The line as it shows over the stream now, or nil.
    private var shownLinkLine: String? { linkLine.visible ? linkLine.text : nil }

    /// The line over the stream: the off-console view's while it lasts and nothing is open over the stream
    /// (LockedMac.viewLine; docs/off-console-plan.md), else the link's.
    private var streamLine: String? {
        if client.lockView { return linkLineAllowed ? LockedMac.viewLine : nil }
        return shownLinkLine
    }
    /// The off-console view's line takes three lines at most, the link's two.
    private var streamLineLines: Int { client.lockView ? 3 : 2 }

    // MARK: Viewport

    /// Tells the host the panel size and text scale, now or after `delay` seconds. A newer call
    /// replaces a pending one, so a burst of changes sends only the last. Nothing goes out until the
    /// panel has been measured, or while disconnected.
    private func sendViewport(after delay: Double = 0, coalescingKeyboard: Bool = false) {
        pendingViewport?.cancel()
        let connection = client.connection
        pendingViewport = Task { @MainActor in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            let size = usesScopedViewer ? scopedFitSize : panelSize
            guard !Task.isCancelled, client.macTerminal == nil, client.connected, client.connection === connection,
                  size.width > 0, size.height > 0 else { return }
            if usesScopedViewer, scenePhase != .active { return }
            let fps = StreamClient.wantedFPS(remote: client.awayCapsFrameRate)
            let request = Viewport(width: Double(size.width), height: Double(size.height),
                                   scale: usesScopedViewer ? nil : textScale, fps: fps,
                                   fitSharedWindow: usesScopedViewer ? true : nil)
            if usesScopedViewer, UIDevice.current.userInterfaceIdiom == .pad {
                let sameSession = lastScopedViewportSession == client.connectedAt
                if coalescingKeyboard, sameSession, lastScopedViewport == request { return }
                lastScopedViewport = request
                lastScopedViewportSession = client.connectedAt
            }
            #if DEBUG
            print("viewport: \(Self.points(size.width))×\(Self.points(size.height)) pt, scale "
                  + (textScale.map { TextScaleControl.label($0) } ?? "off") + ", \(fps) fps")
            #endif
            client.sendViewport(request)
        }
    }

    #if DEBUG
    /// A length for the console: whole points as whole numbers (within a hundredth: a scaled harness
    /// screen measures 693.99…), anything else to a tenth.
    private static func points(_ value: CGFloat) -> String {
        abs(value - value.rounded()) < 0.01 ? "\(Int(value.rounded()))" : String(format: "%.1f", value)
    }

    /// `larger picture: the switch on, the Desktop streams: the standard arrangement`, or `…, a window
    /// streams: Larger Picture above a 301 pt keyboard`, with `(held … while Settings is open)` while
    /// the panel holds it; nothing while the switch is off and nothing is held (the other gates'
    /// consoles stay as they were).
    private func largerPictureLine(_ keyboard: CGFloat?) -> String {
        guard largerPicture || largerPictureHeld != nil || keyboard != nil else { return "" }
        let streaming: String
        switch client.active {
        case .none: streaming = "nothing streams"
        case .desktop: streaming = "the Desktop streams"
        case .window: streaming = "a window streams"
        }
        var line = "larger picture: the switch " + (largerPicture ? "on" : "off") + ", " + streaming + ": "
        line += keyboard.map { "Larger Picture above a \(Self.points($0)) pt keyboard" } ?? "the standard arrangement"
        if let held = largerPictureHeld { line += " (held " + (held ? "on" : "off") + " while Settings is open)" }
        return line
    }

    /// The harness's arguments that act once the stream screen shows (ContentView's contract), once
    /// per launch. `-SillKeyboard 1` brings the software keyboard up for real in a live session (the
    /// mock only lights the button, from its init); `-SillKeyboardToggle <s>[,<s>…]` toggles it at
    /// those seconds as the Keyboard button does, a stand-in for a tap. In a live session (the
    /// normal app with `-SillConnect`, or `-SillLive 1`) `-SillDrawer 1`, `-SillSettings 1` and
    /// `-SillScaleOpen 1` (with `-SillScale`) open theirs 1.5 s in, once the Desktop has started
    /// (`-SillSettingsCloseAt <s>` closes the panel again s seconds in):
    /// its start closes a drawer opened before it, and the normal app has no harness to pass them
    /// in at the start.
    private func runLaunchArguments() {
        guard !Self.launchArgumentsRan else { return }
        Self.launchArgumentsRan = true
        let defaults = UserDefaults.standard
        let live = !client.mockDiscovery
        func after(_ seconds: Double, _ step: @escaping () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: step)
        }
        // `-SillRecordFor S` (#284): Start Recording 3 s in (as Record Sound says), then its count, stopped S s after
        // the light.
        let recordFor = defaults.double(forKey: "SillRecordFor")
        if recordFor > 0, live {
            after(3) { client.startRecording() }
            after(3 + Double(RecordingPolicy.countFrom) + recordFor) { client.stopRecording(.stop) }
        }
        if defaults.bool(forKey: "SillKeyboard"), live {
            after(0.5) {
                print("keyboard: -SillKeyboard 1, the input view takes first responder")
                overlay.setKeyboard(shown: true)
            }
        }
        let times = (defaults.string(forKey: "SillKeyboardToggle") ?? "")
            .split(whereSeparator: { $0 == "," || $0 == " " }).compactMap { Double($0) }.filter { $0 >= 0 }
        for time in times {
            after(time) {
                print("keyboard: toggled at \(Self.points(CGFloat(time))) s, as the Keyboard button does (it was "
                      + (keyboardShown ? "up" : "down") + ")")
                setSettings(false, restoreKeyboard: false)
                overlay.toggleKeyboard()
            }
        }
        // `-SillTurnAt <s>[,<s>…]`: at each second the scene is asked for the other orientation (upright
        // or sideways, from the screen's shape then), a turn mid-session with no hand on the simulator
        // (an iPhone's; iPadOS's windowing refuses it, and says so).
        let turns = (defaults.string(forKey: "SillTurnAt") ?? "")
            .split(whereSeparator: { $0 == "," || $0 == " " }).compactMap { Double($0) }.filter { $0 >= 0 }
        for time in turns {
            after(time) {
                for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                    let bounds = scene.keyWindow?.bounds ?? .zero
                    let mask: UIInterfaceOrientationMask = bounds.width > bounds.height ? .portrait : .landscapeRight
                    print("turn: at \(Self.points(CGFloat(time))) s, asking for " + (mask == .portrait ? "portrait" : "landscape"))
                    scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { error in
                        print("turn: refused: \(error.localizedDescription)")
                    }
                }
            }
        }
        // `-SillAXDump <s>`: s seconds in, the screen's accessibility elements in the order the
        // accessibility tree hands them out (VoiceOver's order, without VoiceOver), labels and frames.
        let dump = defaults.double(forKey: "SillAXDump")
        if dump > 0 { after(dump) { Self.accessibilityDump() } }
        // `-SillAXAction '<label>|<action>'`: half a second after the dump, that element's custom action.
        if dump > 0, let spec = defaults.string(forKey: "SillAXAction") { after(dump + 0.5) { Self.accessibilityPerform(spec) } }
        // `-SillLargerPictureToggle <s>[,<s>…]`: Larger Picture switched at those seconds, as the
        // Settings panel's switch does (saved; without `-Sill.largerPicture`, which would hold it).
        let toggles = (defaults.string(forKey: "SillLargerPictureToggle") ?? "")
            .split(whereSeparator: { $0 == "," || $0 == " " }).compactMap { Double($0) }.filter { $0 >= 0 }
        for time in toggles {
            after(time) {
                largerPicture.toggle()
                print("harness: Larger Picture switched " + (largerPicture ? "on" : "off") + " at " + Self.points(CGFloat(time)) + " s"
                      + (largerPictureHeld != nil ? "; the Settings panel is open, so it applies when the panel closes" : ""))
            }
        }
        // `-SillZoom 'S@X,Y[; T S@X,Y …]'`: the picture's zoom for photos (StreamZoom): at T seconds (1
        // without one), one pinch step of factor S about that fraction of the picture's pane (its middle
        // without one), then the lift's settle, as two fingers would leave it: `2.5@0.3,0.4`, then
        // `3 0.1` for a pinch all the way out. In the mock too.
        for (time, factor, point) in Self.zoomSteps(defaults.string(forKey: "SillZoom") ?? "") {
            after(time) {
                var z = zoom.zoom
                let size = z.pane
                guard size.width > 0, size.height > 0 else { print("harness: -SillZoom: no picture pane yet"); return }
                let at = CGPoint(x: point.x * size.width, y: point.y * size.height)
                z.pinch(factor: factor, from: at, to: at, in: size)
                z.settle()
                zoom.set(z)
                print("harness: -SillZoom \(factor)@\(point.x),\(point.y): " + Self.zoomLine(z))
            }
        }
        // `-SillHitTest 'S x,y[; x,y …]'`: at S seconds, what UIKit's hit test finds at each point of the
        // window (its points), for the zoom's gate: a zoomed picture never under the bar's or the keys'
        // touches (StreamZoom; HEVCDisplayView takes none).
        let probe = (defaults.string(forKey: "SillHitTest") ?? "").split(separator: ";").map { $0.split(separator: " ").map(String.init) }
        if let first = probe.first, first.count == 2, let time = Double(first[0]) {
            let points = ([first[1]] + probe.dropFirst().compactMap { $0.first }).compactMap { item -> CGPoint? in
                let xy = item.split(separator: ",").compactMap { Double($0) }
                return xy.count == 2 ? CGPoint(x: xy[0], y: xy[1]) : nil
            }
            after(time) {
                guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
                for point in points {
                    let hit = window.hitTest(point, with: nil)
                    print("harness: hit test at (\(Self.points(point.x)), \(Self.points(point.y))): "
                          + (hit.map { String(describing: type(of: $0)) } ?? "nothing") + ", the zoom " + Self.zoomLine(zoom.zoom))
                }
            }
        }
        // Full screen (FullScreenDebug; docs/full-screen-plan.md): hidden or shown at these seconds, as Settings ›
        // Full Screen and the swipe in do; a swipe in played; a shake.
        let fullScreen = FullScreenDebug.current
        for time in fullScreen.toggles {
            after(time) {
                print("harness: full screen toggled at " + Self.points(CGFloat(time)) + " s (the controls were " + (chrome == .shown ? "shown" : "hidden") + ")")
                if chrome == .shown { hideChrome(by: "the harness") } else { showChrome(by: "the harness") }
            }
        }
        for time in fullScreen.swipes {
            // Its progress in five steps of 0.1, 30 ms apart, then its lift at a flick's speed.
            for step in 1...5 {
                after(time + Double(step) * 0.03) {
                    let width = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow?.bounds.width }.first ?? 1000
                    revealMoved(step == 1 ? .began : .changed, travel: width * 0.1 * CGFloat(step), speed: 0, width: width)
                }
            }
            after(time + 0.2) {
                let width = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow?.bounds.width }.first ?? 1000
                print("harness: a swipe in from the left edge played at " + Self.points(CGFloat(time)) + " s")
                revealMoved(.ended, travel: width * 0.5, speed: 600, width: width)
            }
        }
        for time in fullScreen.takeBacks {
            // In 60 % of the width in six steps 30 ms apart, then lifted moving back at 1,500 pt/s: it springs back.
            for step in 1...6 {
                after(time + Double(step) * 0.03) {
                    let width = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow?.bounds.width }.first ?? 1000
                    revealMoved(step == 1 ? .began : .changed, travel: width * 0.1 * CGFloat(step), speed: 0, width: width)
                }
            }
            after(time + 0.25) {
                let width = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow?.bounds.width }.first ?? 1000
                print("harness: a swipe in taken back at " + Self.points(CGFloat(time)) + " s")
                revealMoved(.ended, travel: width * 0.6, speed: -1500, width: width)
            }
        }
        for time in fullScreen.shakes {
            after(time) {
                print("harness: a shake at " + Self.points(CGFloat(time)) + " s")
                let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
                NotificationCenter.default.post(name: .sillDeviceShaken, object: window)
            }
        }
        if fullScreen.startHidden, fullScreen.hint == .every { showHint() }
        guard live else { return }
        client.runSoundArguments()
        // `-SillDesktopTapAt <s>[,<s>…]` (live): the Desktop button tapped at those seconds, as a finger does
        // (StreamClient.tapDesktop: with the Desktop streaming on a Mac of two stops or more, the next stop), so
        // a gate can show that full screen keeps the stop the Desktop is on (docs/full-screen-plan.md).
        for time in (defaults.string(forKey: "SillDesktopTapAt") ?? "").split(separator: ",").compactMap({ Double($0) }) {
            after(time) {
                print("harness: the Desktop button tapped at " + Self.points(CGFloat(time)) + " s (it read \"" + client.desktopButton.label + "\")")
                client.tapDesktop()
            }
        }
        if defaults.bool(forKey: "SillDrawer") {
            after(1.5) { print("harness: the drawer opened"); withAnimation(.easeOut(duration: 0.18)) { drawerOpen = true } }
        }
        if defaults.bool(forKey: "SillSettings") {
            after(1.5) { print("harness: the Settings panel opened"); setSettings(true) }
            // `-SillSettingsCloseAt <s>`: closed again s seconds in, as Done does (the clipboard's chip
            // waiting under it, then showing: docs/clipboard-plan.md).
            let closeAt = defaults.double(forKey: "SillSettingsCloseAt")
            if closeAt > 1.5 { after(closeAt) { print("harness: the Settings panel closed"); closeSettings(.harness) } }
        }
        if defaults.bool(forKey: "SillScaleOpen") {
            after(1.5) {
                let scale = defaults.double(forKey: "SillScale")
                if scale > 0 { textScale = TextScale.scale(at: scale) }     // 0.25 is Off's place: no scale
                // Aa sizes a window: over the Desktop, or nothing, its ruler does not open (TextScale.selectable).
                guard client.textScaleSelectable else {
                    print("harness: the Aa ruler stays closed: Aa is for a window, and none streams")
                    return
                }
                print("harness: the Aa ruler opened")
                scaleOpen = true
            }
        }
        // `-SillScaleScript '<s> <scale|off>[; …]'`: Aa's value set s seconds in, as the ruler's release
        // sets it, whatever streams (a synthetic host streams only the Desktop, over which Aa is dimmed):
        // the viewport it sends (the console's `viewport: …` line), and the host's `win.fitOff` for a
        // scale then Off (issue #179). A test hook: the bars never send a scale while Aa is dimmed.
        for step in (defaults.string(forKey: "SillScaleScript") ?? "").split(separator: ";") {
            let parts = step.split(separator: " ")
            let time = parts.count == 2 ? Double(parts[0]) : nil
            let off = parts.count == 2 && parts[1].lowercased() == "off"
            let scale = parts.count == 2 ? Double(parts[1]).map { TextScale.snap($0, offered: false) } : nil
            guard let time, time >= 0, off || scale != nil else {
                print("harness: -SillScaleScript: “\(step.trimmingCharacters(in: .whitespaces))” is not “<s> <scale|off>”; skipped")
                continue
            }
            after(time) {
                print("harness: Aa set to " + (off ? "Off" : TextScale.title(at: scale!)) + " at " + Self.points(CGFloat(time)) + " s")
                textScale = off ? nil : scale
            }
        }
    }
    private static var launchArgumentsRan = false

    /// `-SillZoom`'s steps: (seconds, factor, the fraction of the pane); none for what does not read.
    static func zoomSteps(_ text: String) -> [(Double, CGFloat, CGPoint)] {
        text.split(separator: ";").compactMap { item in
            let words = item.split(separator: " ", omittingEmptySubsequences: true)
            guard words.count == 1 || words.count == 2 else { return nil }
            let time = words.count == 2 ? Double(words[0]) : 1
            let parts = words[words.count - 1].split(separator: "@")
            guard let time, time >= 0, let factor = Double(parts[0]), factor > 0, parts.count <= 2 else { return nil }
            let xy = parts.count == 2 ? parts[1].split(separator: ",").compactMap { Double($0) } : [0.5, 0.5]
            guard xy.count == 2 else { return nil }
            return (time, CGFloat(factor), CGPoint(x: xy[0], y: xy[1]))
        }
    }

    /// "2.50×, offset (125.0, 60.0) in a 1000×650 pt pane", for the console.
    static func zoomLine(_ z: StreamZoom) -> String {
        String(format: "%.2f×, offset (%.1f, %.1f) in a %@×%@ pt pane", z.scale, z.offset.width, z.offset.height,
               points(z.pane.width), points(z.pane.height))
    }

    /// `-SillAXDump`: walks the key window as an assistive technology does (an element, else its
    /// `accessibilityElements`, else its element count, else its subviews) and prints one line per
    /// element: "ax: 1 Apps (14,454 76×50)".
    static func accessibilityDump() {
        guard let elements = accessibilityElementsInOrder() else { print("ax: no key window"); return }
        for (i, element) in elements.enumerated() {
            let f = element.accessibilityFrame
            let label = element.accessibilityLabel ?? element.accessibilityValue ?? "(no label)"
            // What VoiceOver says after the name: the value, the hint, dimmed and adjustable (Aa's
            // Off and its dimmed state over the Desktop, issue #179); and its actions (the version's Copy).
            var said: [String] = []
            if element.accessibilityLabel != nil, let value = element.accessibilityValue, !value.isEmpty { said.append("value “\(value)”") }
            if let hint = element.accessibilityHint, !hint.isEmpty { said.append("hint “\(hint)”") }
            if element.accessibilityTraits.contains(.notEnabled) { said.append("dimmed") }
            if element.accessibilityTraits.contains(.adjustable) { said.append("adjustable") }
            if let actions = element.accessibilityCustomActions, !actions.isEmpty {
                said.append("actions " + actions.map { "“\($0.name)”" }.joined(separator: ", "))
            }
            print("ax: \(i + 1) \(label) (\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))×\(Int(f.height)))"
                  + (said.isEmpty ? "" : ": " + said.joined(separator: ", ")))
        }
    }

    /// The key window's accessibility elements in the order the tree hands them out.
    private static func accessibilityElementsInOrder() -> [NSObject]? {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return nil }
        var elements: [NSObject] = []
        var seen = Set<ObjectIdentifier>()
        func visit(_ object: Any, _ depth: Int) {
            guard depth < 60, seen.count < 5000, let element = object as? NSObject, !element.accessibilityElementsHidden,
                  seen.insert(ObjectIdentifier(element)).inserted else { return }
            if element.isAccessibilityElement { elements.append(element); return }
            if let children = element.accessibilityElements, !children.isEmpty {
                children.forEach { visit($0, depth + 1) }
                return
            }
            let count = element.accessibilityElementCount()
            if count != NSNotFound, count > 0 {
                (0..<count).forEach { if let child = element.accessibilityElement(at: $0) { visit(child, depth + 1) } }
                return
            }
            if let view = element as? UIView {
                view.subviews.filter { !$0.isHidden && $0.alpha > 0 }.forEach { visit($0, depth + 1) }
            }
        }
        visit(window, 0)
        return elements
    }

    /// `-SillAXAction '<label>|<action>'`: performs the custom action of that name on the first element
    /// whose label begins with that label, as VoiceOver's actions rotor does, and says what the
    /// clipboard holds after it (the version's Copy: docs/version-label-plan.md).
    static func accessibilityPerform(_ spec: String) {
        let parts = spec.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { print("ax: -SillAXAction wants '<label>|<action>'"); return }
        guard let element = accessibilityElementsInOrder()?.first(where: { ($0.accessibilityLabel ?? "").hasPrefix(parts[0]) }) else {
            print("ax: no element whose label begins “\(parts[0])”"); return
        }
        guard let action = element.accessibilityCustomActions?.first(where: { $0.name == parts[1] }) else {
            print("ax: “\(element.accessibilityLabel ?? "")” has no action “\(parts[1])”"); return
        }
        let done: Bool
        if let handler = action.actionHandler { done = handler(action) }
        else if let target = action.target as? NSObject { _ = target.perform(action.selector, with: action); done = true }
        else { done = false }
        print("ax: performed “\(action.name)” on “\(element.accessibilityLabel ?? "")”: \(done); the clipboard holds "
              + (UIPasteboard.general.string.map { "“\($0)”" } ?? "no text"))
    }
    #endif

    private func closeWindowMenu() { windowMenu = nil }

    /// Pair This iPad…, or an outside link waiting for its confirmation.
    private var overlayShown: Bool { pairingOverlay || client.pendingLink != nil }

    /// A Mac slider's native adjustment (kind 219), at the foot of the picture on the Duo's page that keeps it off the
    /// fold. Nothing is here, so nothing takes a touch, unless one is open.
    private var scopedSliderOverlay: some View {
        Group {
            if let adjustment = client.scopedSlider, scenePhase == .active {
                GeometryReader { geometry in
                    let bounds = CGRect(origin: .zero, size: geometry.size)
                    let fold = DuoPosture.read(geometry, duoEnvironment).info(in: bounds.size)
                    let page = fold.preferredPage(in: bounds, minimumLeadingExtent: 200)
                    ScopedSliderCard(adjustment: adjustment, set: client.setScopedSlider, close: client.dismissScopedSlider)
                        .id(adjustment.target)
                        .frame(width: page.width, height: page.height, alignment: .bottom)
                        .position(x: page.midX, y: page.midY)
                }
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: client.scopedSlider?.target)
    }

    /// The Mac unlock card that already belongs to the shared app. The picture underneath stays the shared window.
    private var unlockDialogOverlay: some View {
        Group {
            if let dialog = client.unlockDialog, dialog.op == .show, scenePhase == .active, client.hostScopedWindow,
               client.lockWhy == nil {
                GeometryReader { geometry in
                    let bounds = CGRect(origin: .zero, size: geometry.size)
                    let fold = DuoPosture.read(geometry, duoEnvironment).info(in: bounds.size)
                    let page = fold.preferredPage(in: bounds, minimumLeadingExtent: 200)
                    UnlockDialogCard(dialog: dialog, press: client.pressUnlockDialog,
                                     send: client.sendUnlockDialogInput,
                                     canSend: {
                                         client.unlockDialog?.target == dialog.target
                                             && client.unlockDialog?.passwordField == true
                                             && client.liveInputGrantToken != nil
                                     },
                                     inputGrantToken: { client.liveInputGrantToken })
                        .id((dialog.target ?? "") + (dialog.passwordField == true ? ":field" : ""))
                        .frame(width: page.width, height: page.height, alignment: .bottom)
                        .position(x: page.midX, y: page.midY)
                }
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: client.unlockDialog?.target)
    }

    @ViewBuilder private var incomingFileNotice: some View {
        if fileReceiver.state != .idle, !sessionModalOpen, scenePhase == .active, !settingsOpen, client.lockWhy == nil {
            GeometryReader { geometry in
                let bounds = CGRect(origin: .zero, size: geometry.size)
                let fold = DuoPosture.read(geometry, duoEnvironment).info(in: bounds.size)
                let page = fold.preferredPage(in: bounds, minimumLeadingExtent: 200)
                IncomingFileCard(receiver: fileReceiver, sender: client.macName.isEmpty ? "the Mac" : client.macName) {
                    _ = fileReceiver.beginExport {
                        // Resign while the old input grant can still send held-key releases.
                        overlay.update(takers: keyboardTakers.union([.settings]))
                        overlay.setKeyboard(shown: false)
                        client.macTerminal?.suspendInput(true)
                    }
                }
                .padding(AppShareDesign.Layout.gutter)
                .frame(width: page.width, height: page.height, alignment: .bottom)
                .position(x: page.midX, y: page.midY)
            }
        }
    }

    private var sessionModalOpen: Bool {
        fileReceiver.export != nil || overlayShown || drawerOpen || menusOpen
            || windowPickerPresented || windowPickerSheetShowing || appleUpdatePresented || composerTarget != nil || confirmDisconnect
            || client.windowPickerProblem != nil || client.macTerminalNotice != nil || client.switchingWindow
    }

    private var terminalInputBlocked: Bool {
        sessionModalOpen || scenePhase != .active || settingsOpen || tourOwnsInput
            || client.connectionLinkPrompt != nil || client.macSignIn != nil || client.lockShade != nil
    }

    private var canRestoreMacTerminal: Bool {
        client.canOpenViewerTerminal && !terminalInputBlocked && client.lockWhy == nil && client.lockShade == nil && client.macSignIn == nil
            && client.macTerminalPersistenceOffered && client.macTerminalScene != nil && client.macTerminal == nil
    }

    private var modalInputBlocked: Bool {
        terminalInputBlocked || client.macTerminal != nil || !client.sceneInFront
    }

    private var pictureDropSender: AppleFileSender? {
        // The full-screen reveal can cover the picture while its preview ignores hit testing.
        pictureReady && !modalInputBlocked && windowMenu == nil && !scaleOpen && reveal == nil ? fileSender : nil
    }

    private var canFocusInlineField: Bool {
        fileReceiver.export == nil && client.inlineFieldCanEdit && !client.scopedSecureFocused && scenePhase == .active && !settingsOpen && !overlayShown
            && !tourOwnsInput && !drawerOpen && !menusOpen && !windowPickerPresented
            && !confirmDisconnect && composerTarget == nil && client.macTerminal == nil
    }

    private var canFocusScopedField: Bool {
        fileReceiver.export == nil && client.scopedFieldFocusReady && pictureReady && scenePhase == .active && !settingsOpen
            && !overlayShown && !tourOwnsInput && !drawerOpen && !menusOpen && !windowPickerPresented
            && !confirmDisconnect && composerTarget == nil && client.macTerminal == nil
    }

    private static func fieldHint(_ hint: ScopedFieldFocus?) -> TourPolicy.ScopedFieldKeyboard.Hint {
        guard let state = hint?.state else { return .absent }
        switch state {
        case .none: return .none
        case .text, .secure: return .focused
        }
    }

    /// The two focus handlers only collect the gates. `TourPolicy.scopedFieldKeyboard` decides.
    private func assignScopedFieldKeyboard(hint: ScopedFieldFocus?) {
        scopedFieldKeyboard = TourPolicy.scopedFieldKeyboard(.init(
            export: fileReceiver.export != nil,
            focusReady: client.scopedFieldFocusReady,
            pictureReady: pictureReady,
            sceneActive: scenePhase == .active,
            settingsOpen: settingsOpen,
            overlayShown: overlayShown,
            handoff: tourHandoff != nil,
            tourRun: tour != nil,
            fileClaim: tourFileClaim != nil,
            drawerOpen: drawerOpen,
            menusOpen: menusOpen,
            windowPickerPresented: windowPickerPresented,
            confirmDisconnect: confirmDisconnect,
            composer: composerTarget != nil,
            macTerminal: client.macTerminal != nil,
            hint: Self.fieldHint(hint)))
    }

    /// Who two fingers' pinch on the picture belongs to now: the picture's zoom, or the Mac's own pinch under
    /// Zoom on ‹Mac› for a Mac that takes it (PinchRouting).
    private var fingersPinch: PinchRouting.Owner {
        // AppShare: a shared app or window keeps the picture's pinch (InputOverlayView.fingerTarget).
        guard !client.hostScopedWindow else { return .picture }
        return PinchRouting.owner(.fingers, zoomOnMac: pinchZoomsMac, macTakesPinch: PinchRouting.macTakes(client.hostPinch))
    }

    /// The tour's features with Pinch and Rotate on ‹Mac› as fingers have them now (TourFeatures.pinchOnMac): the
    /// picture's card says what a pinch does.
    private func withPinch(_ features: TourFeatures) -> TourFeatures {
        var f = features
        f.pinchOnMac = fingersPinch == .mac
        f.rotateOnMac = PinchRouting.turns(.fingers, zoomOnMac: pinchZoomsMac, rotate: rotateOnMac,
                                           macTakesPinch: PinchRouting.macTakes(client.hostPinch))
        return f
    }

    /// What is open over the stream that takes the keyboard for itself or must keep keys from the Mac
    /// (HardwareKeyboardPolicy.Taker): while any is, a hardware keyboard's hold lets go, and it comes
    /// back when the last closes.
    private var keyboardTakers: Set<HardwareKeyboardPolicy.Taker> {
        var takers: Set<HardwareKeyboardPolicy.Taker> = []
        if settingsOpen || fileReceiver.export != nil { takers.insert(.settings) }
        if overlayShown { takers.insert(.pairing) }
        if tourOwnsInput { takers.insert(.tour) }
        if drawerOpen { takers.insert(.drawer) }
        if menusOpen { takers.insert(.menus) }
        if composerTarget != nil || windowPickerPresented || appleUpdatePresented || client.switchingWindow || client.macTerminal != nil {
            takers.insert(.terminalComposer)
        }
        if client.inlineFieldTarget != nil || (scopedFieldKeyboard && canFocusScopedField) { takers.insert(.inlineField) }
        return takers
    }

    private func composer(for target: ComposerTarget) -> some View {
        Group {
            switch target {
            case .terminal(let source, let startedAt):
                DraftComposer(
                    client: client,
                    sendText: { text in
                        guard scenePhase == .active else { return false }
                        return client.sendTerminalText(text, to: source, sessionStartedAt: startedAt)
                    },
                    sendKey: { usage, modifiers in
                        guard scenePhase == .active else { return }
                        client.sendTerminalKey(usage, modifiers: modifiers, to: source, sessionStartedAt: startedAt)
                    }
                )
            case .field(let field):
                DraftComposer(
                    client: client,
                    sendText: { text in
                        guard scenePhase == .active else { return false }
                        return client.insertScopedFieldText(text, into: field)
                    },
                    fieldTarget: field
                )
            }
        }
        .overlay {
            // The app-switcher snapshot's privacy cover (C17) over the draft: whole in its first frame, no fade.
            if scenePhase != .active {
                AppSharePrivacyCover(title: "Hidden",
                                     message: "Your draft is hidden while AppShare is in the background.",
                                     fades: false)
                    .transaction { $0.animation = nil }
                    .accessibilityHidden(true)
            }
        }
    }

    fileprivate static func fieldMessage(_ outcome: ScopedFieldEditReply.Outcome) -> String {
        switch outcome {
        case .inserted: "Text inserted in the Mac field."
        case .refused: "Text insertion was refused. Select the field again to try."
        case .unknown: "The Mac couldn’t confirm the insertion. Check the field before trying again."
        }
    }

    private func toggleStreamKeyboard() {
        guard client.macTerminal == nil else { return }
        if client.scopedSecureFocused {
            if canFocusScopedField { scopedFieldKeyboard.toggle() }
        } else if client.inlineFieldTarget != nil {
            guard canFocusInlineField else { return }
            inlineFieldKeyboard.toggle()
        } else if let field = client.scopedFieldTarget {
            fieldInsertionMessage = nil
            overlay.setKeyboard(shown: false)
            composerTarget = .field(field)
        } else if client.terminalInputAvailable {
            composerTarget = nil
            overlay.toggleKeyboard()
        } else if canFocusScopedField {
            scopedFieldKeyboard.toggle()
        } else if !client.hostScopedWindow {
            overlay.toggleKeyboard()
        }
    }

    /// Pair This iPad…: the panel and the keyboard are put away first, so no key reaches the Mac
    /// while the code is typed, then the overlay covers the stream. What an earlier pairing left
    /// (a "Paired with…" whose fade never ran, an error) goes first: the overlay would show it,
    /// and a stale "Paired" closed it after a second.
    private func openPairingOverlay() {
        putAwayForOverlay()
        client.cancelPairing()
        withAnimation(.easeOut(duration: 0.2)) { pairingOverlay = true }
    }

    /// An outside link to confirm over the stream. The overlay is held open, not shown only while
    /// the link waits: Pair clears the link, and the overlay went with it, before "Pairing with…",
    /// any error or "Paired with…" could show. A pairing still running is left alone; one that
    /// ended earlier leaves nothing behind.
    private func openLinkOverlay() {
        putAwayForOverlay()
        if !pairingOverlay {
            switch client.pairing {
            case .working, .idle: break
            case .failed, .paired: client.pairing = .idle
            }
        }
        withAnimation(.easeOut(duration: 0.2)) { pairingOverlay = true }
    }

    private func putAwayForOverlay() {
        client.macTerminal?.suspendInput(true)
        closeSettings(.overlay)
        withAnimation(.easeOut(duration: 0.18)) { drawerOpen = false }
        windowMenu = nil
        scaleOpen = false
        overlay.setKeyboard(shown: false)
    }

    /// Larger Picture in effect now (PhonePortraitLayout's rule): the switch, while a window streams.
    /// The Desktop, which Aa never resizes, and nothing streaming keep the standard arrangement.
    private var largerPictureNow: Bool {
        PhonePortraitLayout.largerPicture(switchOn: largerPicture, streaming: .init(client.active))
    }

    private func setSettings(_ open: Bool, restoreKeyboard: Bool = true) {
        guard open else {
            closeSettings(restoreKeyboard ? .done : .bar)
            return
        }
        guard !settingsOpen else { return }
        client.macTerminal?.suspendInput(true)
        withAnimation(.easeOut(duration: 0.18)) { drawerOpen = false }
        windowMenu = nil
        scaleOpen = false
        keyboardBeforeSettings = keyboardShown
        overlay.view?.cancelHold()
        overlay.setKeyboard(shown: false)
        let motion: Animation = reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: SettingsPane.openSeconds, bounce: 0)
        withAnimation(motion) {
            settingsOpen = true
            largerPictureHeld = largerPictureNow
        }
    }

    private func closeSettings(_ reason: SettingsPane.Close) {
        guard settingsOpen else { return }
        let motion: Animation = reduceMotion ? .easeOut(duration: 0.2) : .easeInOut(duration: SettingsPane.closeSeconds)
        withAnimation(motion) {
            settingsOpen = false
            largerPictureHeld = nil
        } completion: {
            if reason.backToStream && !settingsOpen && !overlayShown {
                AccessibilityNotification.ScreenChanged().post()
            }
        }
        if reason.backToStream && keyboardBeforeSettings && fileReceiver.state == .idle { overlay.setKeyboard(shown: true) }
        keyboardBeforeSettings = false
    }

    private func afterSettings(_ reason: SettingsPane.Close, perform: @escaping @MainActor () -> Void) {
        closeSettings(reason)
        let session = client.connectedAt
        Task { @MainActor in
            if reason.waitsForClose {
                try? await Task.sleep(for: .seconds(reduceMotion ? 0.2 : SettingsPane.closeSeconds))
            }
            guard !Task.isCancelled, sameSession(session), !settingsOpen, !overlayShown else { return }
            perform()
        }
    }

    /// The Menus pull-down opened: the drawer, a thumbnail's lights and the Settings panel go, one
    /// thing open at a time; the keyboard stays as it is (the plan's §7.5). The panel had taken it
    /// down, so it comes back, but only when the pull-down goes: raised now, the software keyboard
    /// would come up, and key focus move, under the open menu.
    private func menusOpened() {
        keyboardAfterMenus = settingsOpen && keyboardBeforeSettings
        #if DEBUG
        if settingsOpen { print("menus: the pull-down opened over the Settings panel, which closes; the keyboard " + (keyboardAfterMenus ? "comes back when the pull-down goes" : "was down before it")) }
        #endif
        setSettings(false, restoreKeyboard: false)
        windowMenu = nil
        withAnimation(.easeOut(duration: 0.18)) { drawerOpen = false }
        menusOpen = true
    }

    private func menusClosed() {
        #if DEBUG
        if keyboardAfterMenus { print("menus: the pull-down went; the keyboard back up, as before the Settings panel") }
        #endif
        if keyboardAfterMenus { overlay.setKeyboard(shown: true) }
        keyboardAfterMenus = false
        menusOpen = false
    }

    // MARK: Full screen

    /// The interface is hidden (docs/full-screen-plan.md): the picture alone, in the screen's room.
    private var chromeHidden: Bool { chrome == .hidden }

    /// Full screen's edges on the window: the swipe in from the left edge and the pointer at the edge while the
    /// interface is hidden (while it shows nothing of full screen's listens), the shake, whether the window
    /// covers the screen, and its safe area.
    private var fullScreenEdges: FullScreenEdges {
        FullScreenEdges(
            hidden: chrome != .shown,
            onReveal: { state, travel, speed, width in revealMoved(state, travel: travel, speed: speed, width: width) },
            onDwell: { showChrome(by: "the pointer at the left edge") },
            onShake: {
                if FullScreenPolicy.shakeShows(chrome, switchOn: shakeShowsControls) {
                    showChrome(by: "a shake")
                } else if chrome != .shown {
                    #if DEBUG
                    print("full screen: a shake, and Shake to Show Controls is off: the controls stay hidden")
                    #endif
                }
            },
            onCoverage: { coversScreen = $0 },
            onInsets: { e in
                let now = FullScreenPolicy.Insets(top: e.top, left: e.left, bottom: e.bottom, right: e.right)
                windowInsets = now
                if chrome == .shown { shownInsets = now }
            })
    }

    /// What FullScreenPolicy weighs: whether a hide may start, and the interface must come back by itself (the
    /// tour, a pairing, the link's line, the Mac's cover or off-console view, nothing streaming, the window no
    /// longer filling the screen).
    private var fullScreenSituation: FullScreenPolicy.Situation {
        FullScreenPolicy.Situation(coversScreen: coversScreen,
                                   streaming: client.active != .none,
                                   somethingOpen: settingsOpen || drawerOpen || menusOpen || windowMenu != nil || scaleOpen
                                       || client.macTerminal != nil,
                                   tour: tourOwnsInput,
                                   pairing: overlayShown,
                                   linkLine: linkReportLine != nil,
                                   lockCover: client.lockShade != nil,
                                   offConsoleView: client.lockView)
    }

    /// Settings › Full Screen's row: dimmed while a hide could not start (nothing streams, the window does
    /// not fill the screen, something that would bring the controls straight back); the panel itself is
    /// not counted, as the row closes it first.
    private var fullScreenRow: HostSettingsPanel.FullScreenRow {
        var s = fullScreenSituation
        s.somethingOpen = false
        return HostSettingsPanel.FullScreenRow(offered: FullScreenPolicy.hideAllowed(s), coversScreen: coversScreen,
                                               hide: hideFromSettings)
    }

    /// The safe area as FullScreenPolicy takes it.
    private static func insets(_ e: EdgeInsets) -> FullScreenPolicy.Insets {
        FullScreenPolicy.Insets(top: e.top, left: e.leading, bottom: e.bottom, right: e.trailing)
    }

    /// The screen's safe area as full screen measures its room and the swipe in's preview by (the sensor
    /// housing's side, the status bar's room, the home indicator's): the window's, as UIKit gives it, or in the
    /// harness its fake screen's. Not this screen's reader's: a GeometryReader that ignores the safe area, as
    /// this one does while hidden, reports none (the live gate measured the hidden room at 393×852 on a
    /// 393×852 screen with a 59 pt Dynamic Island), so the picture would have gone under the island. The
    /// reader's own only before the window has said.
    private func deviceInsets(_ geo: GeometryProxy) -> FullScreenPolicy.Insets {
        if let harnessSafeArea { return Self.insets(harnessSafeArea) }
        return windowInsets ?? Self.insets(geo.safeAreaInsets)
    }

    /// Where the hidden picture goes: clear of the sensor housing, down to the bottom edge (open question 5;
    /// DEBUG `-SillFullScreenRoom` photographs the others).
    private static var roomChoice: FullScreenPolicy.Room {
        #if DEBUG
        return FullScreenDebug.current.room ?? .clearOfHousing
        #else
        return .clearOfHousing
        #endif
    }

    /// The motion of the controls going and coming: they slide with the left edge, the picture's pane grows
    /// and shrinks; a fade under Reduce Motion.
    private var chromeMotion: Animation {
        reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.34, bounce: 0.06)
    }

    /// The controls' own transition as they go and come: out by the left edge and back from it, but not while
    /// an interactive swipe in lands (its preview brought them in already).
    private var chromeTransition: AnyTransition {
        guard chromeSlides else { return .identity }
        return reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity)
    }

    /// Hides the interface: Settings › Full Screen, or the harness. Only while a hide
    /// may start (FullScreenPolicy.hideAllowed). The person's own software keyboard goes with it (a hardware
    /// keyboard's hold stays, and keeps typing to the Mac: HardwareKeyboardPolicy.toggled), and comes back with
    /// the interface. The hint the first few times; VoiceOver hears where the controls went every time.
    private func hideChrome(by how: String, keyboardWasUp: Bool? = nil) {
        guard chrome == .shown else { return }
        guard FullScreenPolicy.hideAllowed(fullScreenSituation) else {
            #if DEBUG
            print("full screen: \(how): not now (" + (FullScreenPolicy.mustShow(fullScreenSituation)?.rawValue ?? "something is open") + ")")
            #endif
            return
        }
        keyboardBeforeHide = keyboardWasUp ?? keyboardShown
        if keyboardShown { overlay.toggleKeyboard() }
        chromeSlides = true
        reveal = nil
        withAnimation(chromeMotion) { chrome = chrome.afterHide }
        applyShakeToUndo()
        client.noteAction()
        if FullScreenPolicy.showsHint(shownBefore: hintsShown, forced: hintForced) {
            hintsShown += 1
            showHint()
        }
        // The screen is new to VoiceOver (the picture alone): it reads it afresh, and says where the controls went.
        UIAccessibility.post(notification: .screenChanged, argument: FullScreenPolicy.Copy.announcement)
        #if DEBUG
        print("full screen: hidden by \(how)" + (keyboardBeforeHide ? "; the keyboard comes back with the controls" : ""))
        #endif
    }

    /// Brings the interface back: the swipe in, a shake, an assistive technology, the pointer at the edge, the
    /// harness, or by itself (`person` false: FullScreenPolicy.mustShow).
    private func showChrome(by why: String, person: Bool = true) {
        guard chrome != .shown else { return }
        hintFade?.cancel()
        hintFade = nil
        withAnimation(chromeMotion) {
            chrome = chrome.afterReveal
            reveal = nil
            hintShown = false
        }
        applyShakeToUndo()
        if keyboardBeforeHide { overlay.setKeyboard(shown: true) }
        keyboardBeforeHide = false
        if person { client.noteAction() }
        if voiceOverEnabled { UIAccessibility.post(notification: .screenChanged, argument: FullScreenPolicy.Copy.shownAnnouncement) }
        #if DEBUG
        print("full screen: shown by \(why)")
        #endif
    }

    /// iOS's Shake to Undo for the app: off only while the interface is hidden and a shake is Sill's
    /// (FullScreenPolicy.shakeToUndoOff), so a shake never brings an Undo alert then; otherwise as it was.
    private func applyShakeToUndo() {
        let off = FullScreenPolicy.shakeToUndoOff(chrome, switchOn: shakeShowsControls)
        guard off != shakeToUndoTurnedOff else { return }
        UIApplication.shared.applicationSupportsShakeToEdit = !off
        shakeToUndoTurnedOff = off
    }

    /// Settings › Full Screen: the panel closes (the keyboard it took down stays down, and comes back with the
    /// controls if it was up before the panel), then the interface hides.
    private func hideFromSettings() {
        let keyboard = keyboardBeforeSettings
        afterSettings(.fullScreen) { hideChrome(by: "Settings › Full Screen", keyboardWasUp: keyboard) }
    }

    /// The hint: on, then faded after `hintSeconds` (DEBUG `-SillFullScreenHint hold` keeps it).
    private func showHint() {
        hintFade?.cancel()
        withAnimation(.easeOut(duration: 0.2)) { hintShown = true }
        #if DEBUG
        if FullScreenDebug.current.hint == .hold { return }
        #endif
        hintFade = Task { @MainActor in
            try? await Task.sleep(for: .seconds(FullScreenPolicy.hintSeconds))
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.35)) { hintShown = false } }
        }
    }

    /// DEBUG `-SillFullScreenHint 1`: the hint every time.
    private var hintForced: Bool {
        #if DEBUG
        return FullScreenDebug.current.hint != .off
        #else
        return false
        #endif
    }

    /// The swipe in from the left bezel (RevealEdgePan): the preview follows the finger, and at the lift it
    /// finishes or springs back (EdgeReveal).
    private func revealMoved(_ state: UIGestureRecognizer.State, travel: CGFloat, speed: CGFloat, width: CGFloat) {
        guard chrome != .shown else { return }
        switch state {
        case .began, .changed:
            reveal = CGFloat(EdgeReveal.progress(translation: Double(travel), width: Double(width)))
        case .ended:
            let finishes = EdgeReveal.finishes(translation: Double(travel), velocity: Double(speed), width: Double(width))
            #if DEBUG
            print(String(format: "reveal: lifted after %.0f pt at %.0f pt/s on a screen %.0f pt wide: %@ (it finishes past %.0f pt)",
                         Double(travel), Double(speed), Double(width), finishes ? "comes in" : "springs back",
                         EdgeReveal.distance(width: Double(width))))
            #endif
            if finishes { landReveal() } else { springBack() }
        default:
            #if DEBUG
            print(String(format: "reveal: cancelled after %.0f pt", Double(travel)))
            #endif
            springBack()
        }
    }

    /// The swipe in finished: the preview the rest of the way in, then the controls in its place with no slide
    /// of their own, and the picture into its pane.
    private func landReveal() {
        withAnimation(.easeOut(duration: 0.14 * revealSlow)) { reveal = 1 }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.14 * revealSlow))
            guard chrome != .shown, reveal != nil else { return }
            chromeSlides = false
            showChrome(by: "the swipe in from the left edge")
            try? await Task.sleep(for: .seconds(0.4))
            chromeSlides = true
        }
    }

    /// The swipe in's own animations at their speed (1), or slower for photos mid-way (DEBUG `-SillRevealSlow`).
    private var revealSlow: Double {
        #if DEBUG
        return FullScreenDebug.current.slow
        #else
        return 1
        #endif
    }

    /// The swipe in sprang back: the preview out by the left edge, then gone.
    private func springBack() {
        withAnimation(.easeOut(duration: 0.2 * revealSlow)) { reveal = 0 }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.22 * revealSlow))
            if chrome != .shown, reveal == 0 { reveal = nil }
        }
    }

    /// The layout for a screen of `size`: the real one, or (`preview`) the swipe in's picture of it.
    @ViewBuilder
    private func layouts(_ duo: DuoLayout, size: CGSize, posture: DuoPosture, largerKeyboard: CGFloat?, hidden: Bool,
                         room: CGRect, preview: Bool = false) -> some View {
        switch duo {
        case .innerLandscape:
            landscape(bar: .regular, width: size.width, fold: posture.info(in: size), screen: size, hidden: hidden,
                      room: room, preview: preview)
        case .outerLandscape:
            landscape(bar: .compact, width: size.width, fold: posture.info(in: size), screen: size, hidden: hidden,
                      room: room, preview: preview)
        case .innerPortrait:
            portrait(metrics: .regular, hidden: hidden, room: room, preview: preview)
        case .outerPortrait:
            portrait(metrics: DuoLayout.phoneArrangement ? .phone : .compact, largerKeyboard: largerKeyboard,
                     hidden: hidden, room: room, preview: preview)
        }
    }

    /// The swipe in's preview: the interface as it will show, laid out where it will be (the safe area, down to
    /// the bottom edge, as the stream screen is while shown), `progress` of the way in from the left edge, over
    /// the hidden picture. Each layout's preview draws its controls with the background they sit on and nothing
    /// of the picture's place (RevealCut): no pane, panel, rim, margin or black there, by construction, and no
    /// mask or measurement that could arrive a frame late, so the hidden picture is all there is around the
    /// controls until they land. It takes no touch, says nothing to VoiceOver and reports no tour target.
    private func revealPreview(_ progress: CGFloat, size: CGSize, posture: DuoPosture, insets now: FullScreenPolicy.Insets) -> some View {
        // Where the shown layout will be: the safe area now, down to the bottom edge; on an iPad with the status
        // bar's room it had while shown (hidden now, the status bar comes back as the controls land). An iPhone's
        // top inset is its sensor housing's, the same either way, and a turn while hidden changes it.
        let pad = !DuoLayout.phoneArrangement      // an iPad's idiom (DEBUG `-SillIdiom` changes it, as for the layouts)
        let insets = FullScreenPolicy.Insets(top: pad ? (shownInsets?.top ?? now.top) : now.top, left: now.left,
                                             bottom: now.bottom, right: now.right)
        let shown = CGRect(x: insets.left, y: insets.top, width: max(0, size.width - insets.left - insets.right),
                           height: max(0, size.height - insets.top))
        let duo = DuoLayout.of(shown.size)
        let keyboard = DuoLayout.drawsPhone(shown.size)
            ? PhonePortraitLayout.keyboard(for: shown.size, largerPicture: largerPictureNow, foldable: posture.hinge != .unknown) : nil
        return layouts(duo, size: shown.size, posture: posture, largerKeyboard: keyboard, hidden: false, room: .zero, preview: true)
            .frame(width: shown.width, height: shown.height)
            .transformPreference(TourTargetsKey.self) { $0 = [:] }
            .transformPreference(KeyboardToggleFrameKey.self) { $0 = nil }
            .offset(x: shown.minX - (1 - progress) * size.width, y: shown.minY)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(.identity)
    }

    // MARK: The tour

    /// The picture, as the tour counts it: the Mac's first window list, a frame size and a source
    /// that streams. A Mac that refuses this device, or cannot capture, never gets here.
    private var pictureReady: Bool {
        // Not in the off-console view: nothing the tour teaches reaches the Mac then (docs/off-console-plan.md).
        !client.macName.isEmpty && client.videoSize != .zero && client.active != .none && !client.lockView
    }

    private var scopedTourPicture: ScopedTourPicture? {
        guard pictureReady, scenePhase == .active else { return nil }
        return client.scopedTourPicture
    }

    private var pictureAt: Double? {
        tourPictureStart?.availableAt(scoped: usesScopedViewer, current: scopedTourPicture)
    }

    private var tourUnavailable: Bool {
        if fileReceiver.state != .idle || fileReceiver.export != nil { return true }
        if usesScopedViewer {
            return scopedTourPicture == nil || sessionModalOpen || client.macTerminal != nil
                || client.scopedSecureFocused || client.quitSharedAppConfirmationID != nil
                || chrome != .shown
        }
        return client.macLocked || client.lockShade != nil || client.lockView
    }

    private var offeredFileID: UUID? {
        guard case .offered(_, let id) = fileReceiver.state else { return nil }
        return id
    }

    private var tourFileClaim: UUID? {
        TourPolicy.fileConsentClaim(offer: offeredFileID, retained: tourFileConsentID,
                                    interruptingTour: tourHandoff != nil || tour != nil)
    }

    private var tourOwnsInput: Bool { tourHandoff != nil || tour != nil || tourFileClaim != nil }
    private var tourPausesInput: Bool { tourHandoff != nil || tourOnScreen || tourFileClaim != nil }

    /// The tour gives way to pairing and lock UI.
    private var tourOnScreen: Bool {
        tour != nil && tourOwner == scopedTourPicture && !overlayShown && !tourUnavailable
    }

    /// Whether the session a piece of the tour's delayed work began in (`client.connectedAt` then) is
    /// still the one on screen. A stream screen that has gone keeps its last state, and work it left
    /// waiting would act on it (a DEBUG stand-in pressed a card's Next after its session ended), and
    /// now write the next session's `client.tourSession`.
    private func sameSession(_ mark: Date?) -> Bool { client.connected && client.connectedAt == mark }
    /// The card on screen, if any.
    private var tourCard: TourTopic? { tourOnScreen ? tour?.at : nil }

    private var tourVoiceOver: Bool {
        #if DEBUG
        if TourDebug.current.voiceOver { return true }
        #endif
        return voiceOverEnabled
    }

    /// What is open at the decision, if anything (the rule's `busy`), in the console's words.
    private var tourBusy: String? {
        if drawerOpen { return "the Apps list was open" }
        if settingsOpen { return "Settings was open" }
        if menusOpen { return "Menus was open" }
        if windowMenu != nil { return "a window's lights were open" }
        if scaleOpen { return "the Aa ruler was open" }
        // The person's own keyboard: a hardware keyboard's hold is not theirs, so a person with a
        // keyboard attached still gets the tour (HardwareKeyboardPolicy).
        if keyboardShown || inlineFieldKeyboard || scopedFieldKeyboard { return "the keyboard was up" }
        if overlayShown || tourUnavailable { return "another session control or onboarding took priority" }
        if usesScopedViewer, tourTargets[.sessionControls] == nil || tourTargets[.stream] == nil {
            return "the scoped viewer was still opening"
        }
        if usesScopedViewer, client.terminalInputUnavailable || fieldInsertionMessage != nil || client.sessionInputNotice != nil {
            return "a scoped input notice was on screen"
        }
        if client.macTerminal != nil || sessionModalOpen {
            return "another session control was open"
        }
        // Full screen: the tour points at the controls, which the person has just put away.
        if chrome != .shown { return "the controls were hidden" }
        // UIKit's word, not the scene phase: in a headless simulator the environment's scenePhase
        // stays inactive for an app that is active and on screen.
        if UIApplication.shared.applicationState != .active { return "the app was not active" }
        return nil
    }

    /// `keysOnItsSide`: the iPhone Duo open, whose keys and trackpad come with the device on its side.
    /// `thumbnails`: false for a phone with Larger Picture. `features`: `tourFeatures`.
    private func tourCopy(_ run: TourRun, _ layout: TourLayout, keysOnItsSide: Bool = false, thumbnails: Bool = true,
                          features: TourFeatures) -> TourCopy {
        TourPolicy.copy(run.at, layout, mac: client.macName, device: StreamClient.deviceWord,
                        voiceOver: tourVoiceOver, firstOfRun: run.firstOfRun, keysOnItsSide: keysOnItsSide,
                        thumbnails: thumbnails, features: features)
    }

    /// The advertised displays and the controls available in the whole-Mac viewer and Settings.
    private var tourFeatures: TourFeatures {
        let phone = DuoLayout.phoneArrangement
        return TourFeatures(menus: tourTargets[.menus] != nil,
                            holdThenDrag: TouchHold.enabled,
                            desktopStops: max(1, client.hostDesktopDisplays ?? 1),
                            fullScreen: coversScreen,
                            arrowKeys: PhoneKeyRow.offered(phoneArrangement: phone) ? tourArrowKeys : nil,
                            hideThumbnails: PhoneKeyboardLift.offered(phoneArrangement: phone) ? tourHideThumbnails : nil)
    }

    #if DEBUG
    static func tourRowsLine(_ run: TourRun, _ copy: TourCopy, _ f: TourFeatures) -> String {
        func has(_ on: Bool, _ name: String) -> String { on ? name : "no " + name }
        func offered(_ on: Bool?, _ name: String) -> String { on.map { has($0, name) } ?? name + " not offered" }
        let what = [has(f.menus, "Menus button"), has(f.holdThenDrag, "hold then drag"),
                    "\(f.desktopStops) Desktop stops", has(f.fullScreen, "Full Screen"),
                    offered(f.arrowKeys, "Arrow Keys"), offered(f.hideThumbnails, "Hide Thumbnails")]
        return "tour: card \(run.at.rawValue) (\(copy.title)): \(copy.rows.count) rows; " + what.joined(separator: ", ")
    }
    #endif

    private func tourLog(_ line: @autoclosure () -> String) {
        #if DEBUG
        print("tour: " + line())
        #endif
    }

    /// The first picture: once per session. Its decision comes a beat later.
    private func pictureCame() {
        let owner = scopedTourPicture
        guard pictureAt == nil, !usesScopedViewer || owner != nil else { return }
        tourPictureStart = TourPictureStart(time: ProcessInfo.processInfo.systemUptime, owner: owner)
        #if DEBUG
        let debug = TourDebug.current
        let mark = client.connectedAt
        if let step = debug.start {
            // A turn later, once the screen has said which layout it is.
            Task { @MainActor in
                guard sameSession(mark), owner == scopedTourPicture else { return }
                startTour(TourPolicy.replay(tourLayout ?? .landscape, voiceOver: tourVoiceOver, from: step, scoped: usesScopedViewer))
            }
        }
        if let s = debug.activityAt, !TourDebug.touchedOnce {
            TourDebug.touchedOnce = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(s))
                guard sameSession(mark), owner == scopedTourPicture else { return }
                touches.lastTouchAt = ProcessInfo.processInfo.systemUptime
                tourLog("a stand-in touch \(s) s after the picture")
                considerTour()
            }
        }
        if let s = debug.takeTourAt {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(s))
                guard sameSession(mark), owner == scopedTourPicture else { return }
                tourLog("a stand-in for Settings, then Take the Tour")
                setSettings(true)
                try? await Task.sleep(for: .seconds(1))
                guard sameSession(mark), owner == scopedTourPicture else { return }
                takeTour()
            }
        }
        #endif
        considerTour()
    }

    /// Portrait or landscape changed (a rotation, a resize, the Duo folding), or the screen came.
    /// A turn after the picture's decision gets one of its own; a run on screen follows the layout.
    private func layoutChanged(to layout: TourLayout) {
        let changed = tourLayout != nil && layout != tourLayout
        tourLayout = layout
        if changed {
            modifiers.unlock()
            layoutAt = ProcessInfo.processInfo.systemUptime
            carryTour(reason: "a turn")
        }
        considerTour()
    }

    /// The run on screen as the layout (or VoiceOver) now has it; it ends, nothing more saved,
    /// when nothing of it is left here.
    private func carryTour(reason: String) {
        guard let run = tour, tourOwner == scopedTourPicture, let layout = tourLayout else { return }
        guard let carried = TourPolicy.carry(run, to: layout, voiceOver: tourVoiceOver,
                                            memory: tourStore.memory, scoped: usesScopedViewer) else {
            tourLog("ended by \(reason): nothing of it here (\(layout.rawValue))")
            endTour()
            return
        }
        // Shown in this layout now: a later turn back into it offers nothing again this session.
        client.tourSession.offered.insert(layout)
        guard carried != run else { return }
        tourLog("carried to \(carried.at.rawValue) (\(carried.index + 1) of \(carried.count), \(layout.rawValue))")
        tour = carried
    }

    /// The automatic tour's rule (TourPolicy.automatic), asked at the picture, at a layout change
    /// and when a wait runs out. One decision per session and layout.
    private func considerTour() {
        tourWait?.cancel()
        tourWait = nil
        guard !tourOwnsInput, let layout = tourLayout else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // A touch anywhere, input sent to the Mac, or a control used by any means. VoiceOver's
        // swipes that only move its focus are reading, as a look around the screen is, and are not
        // counted; VoiceOver also moves its focus by itself as a screen or a layout comes.
        let activity = [touches.lastTouchAt, client.lastInputAt, client.lastActionAt].compactMap { $0 }.max()
        let session = client.tourSession
        let moment = TourMoment(now: now, pictureAt: pictureAt, layoutAt: layoutAt, decided: session.decided,
                                lastActivityAt: activity, touchesDown: touches.down, busy: tourBusy != nil,
                                offered: session.offered.contains(layout), voiceOver: tourVoiceOver,
                                enabled: tourStore.automatic)
        switch TourPolicy.automatic(moment, layout, tourStore.memory, scoped: usesScopedViewer) {
        case .wait(let until):
            guard let until else { return }
            #if DEBUG
            if tourWaitLogged != until {
                tourWaitLogged = until
                let owed = TourPolicy.owed(layout, voiceOver: tourVoiceOver, tourStore.memory, scoped: usesScopedViewer)
                tourLog("owed here: \(Self.names(owed.map(\.rawValue))) (\(layout.rawValue); seen: \(Self.names(tourStore.memory.names)))")
                tourLog("waiting until 1.0 s after the \(session.decided && layoutAt > (pictureAt ?? 0) ? "turn" : "picture")")
            }
            #endif
            let mark = client.connectedAt
            let owner = scopedTourPicture
            tourWait = Task { @MainActor in
                try? await Task.sleep(for: .seconds(max(0.01, until - ProcessInfo.processInfo.systemUptime)))
                if !Task.isCancelled, sameSession(mark), owner == scopedTourPicture { considerTour() }
            }
        case .pass(let reason):
            // A pass before the picture (the tour off) or once decided changes nothing.
            guard pictureAt != nil, moment.enabled, !moment.offered else { return }
            let since = session.decided && layoutAt > (pictureAt ?? 0) ? "the turn" : "the picture"
            client.tourSession.offered.insert(layout)
            client.tourSession.decided = true
            switch reason {
            case .nothingOwed:
                tourLog("nothing owed here (\(layout.rawValue); seen: \(Self.names(tourStore.memory.names))\(tourStore.memory.skipped ? "; skipped" : ""))")
            case .used:
                tourLog("not this session: used within a second of \(since)")
            case .busy:
                tourLog("not this session: \(touches.down > 0 ? "a touch was down" : tourBusy ?? "something was open")")
            }
        case .show(let steps):
            startTour(TourPolicy.run(owed: steps))
        }
    }

    private static func names(_ list: [String]) -> String {
        list.isEmpty ? "none" : list.joined(separator: ", ")
    }

    /// Starts a run: what could be open goes away (as for the pairing overlay), the keyboard goes
    /// down, and so hardware keys stop reaching the Mac. `keyboardAfter` is whether it comes back at
    /// the end (Take the Tour: whether it was up before Settings opened).
    private func startTour(_ run: TourRun?, keyboardAfter: Bool? = nil) {
        guard let run, !tourUnavailable, !overlayShown else { return }
        tourWait?.cancel()
        tourWait = nil
        if let layout = tourLayout { client.tourSession.offered.insert(layout) }
        client.tourSession.decided = true
        client.tourSession.running = true
        let keyboard = keyboardAfter ?? keyboardShown
        putAwayForOverlay()
        tourOwner = scopedTourPicture
        if tourOwner != nil {
            // A scoped replay must not carry a field responder or held modifier into another share.
            inlineFieldKeyboard = false
            scopedFieldKeyboard = false
            modifiers = StreamModifiers()
        }
        tourKeyboardAfter = !usesScopedViewer && keyboard
        withAnimation(.easeOut(duration: 0.25)) { tour = run }
    }

    /// Next, or Done on the last card: the step is saved as passed.
    private func tourNext() {
        guard let run = tour, tourOnScreen else { return }
        tourStore.save(TourPolicy.passed(run.at, tourStore.memory))
        tourLog("passed \(run.at.rawValue)")
        if let next = TourPolicy.next(run) {
            let motion: Animation = reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.35, bounce: 0.1)
            withAnimation(motion) { tour = next }
        } else {
            tourLog("done (saved: \(Self.names(tourStore.memory.names))\(tourStore.writes ? "" : "; this run only"))")
            endTour()
        }
    }

    /// Skip saves the automatic run's dismissal. In a manual replay it only closes the card.
    private func tourSkip() {
        guard let run = tour, tourOnScreen else { return }
        let memory = TourPolicy.skip(run, tourStore.memory)
        if memory != tourStore.memory { tourStore.save(memory) }
        tourLog(run.replay ? "closed replay" : "skipped (saved\(tourStore.writes ? "" : "; this run only"))")
        endTour()
    }

    /// The run ends: Done, Skip, or a turn with nothing of it left. Put aside under the pairing
    /// overlay (an outside link), it ends there too, and the keyboard stays down under that
    /// overlay, as the overlay leaves it at its own close.
    private func endTour() {
        tourFileConsentID = tourFileClaim
        let onScreen = tourOnScreen
        let canRestoreKeyboard = !usesScopedViewer && tourOwner == nil && !tourUnavailable && !overlayShown
        withAnimation(.easeOut(duration: 0.2)) { tour = nil }
        client.tourSession.running = false
        if tourKeyboardAfter && canRestoreKeyboard { overlay.setKeyboard(shown: true) }
        tourOwner = nil
        tourKeyboardAfter = false
        // VoiceOver reads the stream screen afresh (not from under the pairing overlay).
        if onScreen { AccessibilityNotification.ScreenChanged().post() }
    }

    /// Settings › Take the Tour: the panel closes without putting the keyboard back (the tour does,
    /// at its end, if it was up before the panel opened), then every step of the layout on screen.
    private func takeTour() {
        replayTour()
    }

    /// Settings › What's New: as Take the Tour, its one card.
    private func showWhatsNew() {
        replayTour(from: .whatsNew)
    }

    private func replayTour(from step: TourTopic? = nil) {
        guard settingsOpen, !tourOwnsInput, !tourUnavailable, !sessionModalOpen else { return }
        let connection = client.connection
        let session = client.connectedAt
        let source = client.active
        let owner = scopedTourPicture
        let keyboard = keyboardBeforeSettings
        if owner != nil {
            // Keep the field keyboard down during the Settings closing transition too.
            inlineFieldKeyboard = false
            scopedFieldKeyboard = false
        }
        tourLog(step == .whatsNew ? "What’s New" : "Take the Tour")
        tourHandoff = Task { @MainActor in
            try? await Task.sleep(for: .seconds(reduceMotion ? 0.2 : SettingsPane.closeSeconds))
            guard !Task.isCancelled else { return }
            defer {
                tourFileConsentID = tourFileClaim
                tourHandoff = nil
            }
            guard client.connection === connection, sameSession(session), client.active == source,
                  scopedTourPicture == owner, !settingsOpen, !tourUnavailable, !sessionModalOpen else { return }
            startTour(TourPolicy.replay(tourLayout ?? .landscape, voiceOver: tourVoiceOver,
                                        from: step, scoped: usesScopedViewer), keyboardAfter: keyboard)
        }
        // Hand the keyboard to the tour before releasing Settings. Resign first so any
        // held-key releases can still go to the current input owner.
        overlay.update(takers: keyboardTakers)
        overlay.setKeyboard(shown: false)
        client.inputPaused = true
        closeSettings(.tour)
    }

    private func cancelTourHandoff() {
        tourFileConsentID = tourFileClaim
        tourHandoff?.cancel()
        tourHandoff = nil
    }

    /// What's New's Open Settings: its card is passed, as by Done, and Settings opens, the keyboard put back
    /// at its Done when it was up before the tour.
    private func tourOpenSettings() {
        guard tour?.at == .whatsNew, tourOnScreen else { return }
        tourStore.save(TourPolicy.passed(.whatsNew, tourStore.memory))
        tourLog("passed whatsNew; Open Settings")
        let keyboard = tourKeyboardAfter
        tourKeyboardAfter = false
        setSettings(true)
        endTour()
        keyboardBeforeSettings = keyboard
    }

    /// A card came on screen (the tour's first, the next, or the same one back from under the
    /// pairing overlay), or the tour went or was put aside under that overlay.
    private func tourCardChanged(_ card: TourTopic?) {
        guard let run = tour else { return }
        if card != nil {
            let since = pictureAt.map { String(format: ", %.2f s after the picture", ProcessInfo.processInfo.systemUptime - $0) } ?? ""
            tourLog("showing \(run.at.rawValue) (\(run.index + 1) of \(run.count))\(since)")
            tourPressLater(run)
        } else {
            tourLog("put aside for the pairing overlay, at \(run.at.rawValue)")
        }
    }

    /// DEBUG `-SillTourPress`: presses a card's Next (or Skip, once) a while after it appears.
    private func tourPressLater(_ run: TourRun) {
        #if DEBUG
        guard let press = TourDebug.current.press else { return }
        let seconds: Double
        let skip: Bool
        switch press {
        case .next(let s): seconds = s; skip = false
        case .skip(let s): seconds = s; skip = !tourSkipPressed
        }
        if skip { tourSkipPressed = true }
        let mark = client.connectedAt
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard sameSession(mark), tour?.at == run.at, tourOnScreen else { return }
            tourLog("a stand-in presses \(skip ? "Skip" : run.isLast ? "Done" : "Next")")
            if skip { tourSkip() } else { tourNext() }
        }
        #endif
    }

    private var settingsTransition: AnyTransition {
        reduceMotion ? .opacity : .move(edge: .bottom)
    }

    /// `hidden`: full screen (docs/full-screen-plan.md): no bar, and the stream panel at `room` with no
    /// margin, corner or rim, its letterbox black; the panel is the same view either way (its input view stays
    /// first responder, a composition and a coast go on), so its frame animates. `screen`: this layout's size.
    /// `preview`: the swipe in's picture of the shown layout: the bar alone, which carries its own background;
    /// nothing under it, the picture's place (RevealCut.landscape), is drawn.
    private func landscape(bar plain: BarMetrics, width: CGFloat, fold: FoldInfo, screen: CGSize, hidden: Bool = false,
                           room: CGRect = .zero, preview: Bool = false) -> some View {
        // The book pose (docs/iphone-duo-plan.md, (a)): nothing on the fold's band; elsewhere as before.
        let (bar, stripWidth) = plain.clearing(fold, width: width)
        return VStack(spacing: 0) {
            if !hidden {
                TopBar(client: client, metrics: bar, stripWidth: stripWidth, drawerOpen: $drawerOpen,
                       keyboardShown: $keyboardShown,
                       textScale: $textScale, scaleOpen: $scaleOpen, windowMenu: $windowMenu,
                       settingsOpen: settingsOpen,
                       // Apps, Menus, Aa, Keyboard, Desktop, Settings, and the strip. The Mac's sound has no
                       // button: Send Audio and Mute are the Settings panel's switches (Noah, 2026-10-27).
                       menusFit: MacMenuButton.fits(width: width - 2 * bar.padding, buttons: 6, buttonWidth: bar.buttonWidth,
                                                    gap: bar.gap, thumbWidth: bar.thumbWidth),
                       toggleKeyboard: toggleStreamKeyboard,
                       setSettings: { setSettings($0, restoreKeyboard: $1) },
                       menusOpened: menusOpened, menusClosed: menusClosed)
                    .transition(chromeTransition)
            }
            contentArea(bar: bar, screen: screen, hidden: hidden, room: room, preview: preview)
        }
    }

    /// `largerKeyboard`: Larger Picture's keyboard on a phone (see `body`), nil otherwise. `hidden`, `room`,
    /// `preview`: full screen's, as `landscape`'s.
    private func portrait(metrics: PortraitMetrics, largerKeyboard: CGFloat? = nil, hidden: Bool = false,
                          room: CGRect = .zero, preview: Bool = false) -> some View {
        PortraitStreamScreen(client: client, metrics: metrics, drawerOpen: $drawerOpen,
                             drawerSearchPending: $drawerSearchPending,
                             keyboardShown: $keyboardShown,
                             inlineFieldKeyboard: inlineFieldKeyboard || scopedFieldKeyboard,
                             textScale: $textScale, scaleOpen: $scaleOpen, windowMenu: $windowMenu,
                             modifiers: $modifiers, overlay: overlay,
                             toggleStreamKeyboard: toggleStreamKeyboard,
                             settingsOpen: settingsOpen,
                             setSettings: { setSettings($0, restoreKeyboard: $1) },
                             menusOpened: menusOpened, menusClosed: menusClosed,
                             onPanelSize: { size in
                                 if !preview { panelSize = size }
                             },
                             linkLine: streamLine,
                             linkLineLines: streamLineLines,
                             largerKeyboard: largerKeyboard,
                             zoom: zoom,
                             hidden: hidden, room: room, preview: preview,
                             chromeTransition: chromeTransition,
                             pictureDropSender: pictureDropSender,
                             trackpadPointerMoved: followTrackpadPointer,
                             showChrome: { showChrome(by: "an assistive technology") },
                             dock: AnyView(windowDockLayer), noteTouch: noteWindowTouch)
    }

    /// The stream panel's shape: rounded inside its margin, square while full screen.
    private func streamShape(_ hidden: Bool) -> RoundedRectangle { RoundedRectangle(cornerRadius: hidden ? 0 : 12, style: .continuous) }

    /// Under the bar: the stream panel, the drawer and the Settings panel. In the swipe in's preview, nothing at
    /// all: it is the picture's place (RevealCut.landscape), so no pane, rim, margin or black can come in with
    /// the bar, by construction (Noah, 2026-11-12: "no bezel gets rendered above or below the controls until
    /// they are fully summoned").
    @ViewBuilder
    private func contentArea(bar: BarMetrics, screen: CGSize, hidden: Bool, room: CGRect, preview: Bool) -> some View {
        if preview {
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            liveContentArea(bar: bar, screen: screen, hidden: hidden, room: room)
        }
    }

    private func streamSurface(scopedPane: StreamFit.Pane? = nil) -> some View {
        let focus = client.scopedFieldFocus?.frame.map {
            CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
        }
        return ZStack {
            // Scaled and moved by the picture's zoom, inside the clip below.
            ZoomedStreamView(client: client, zoom: zoom, scopedPane: scopedPane, focus: focus,
                             keyboardMotion: inlineKeyboardFrame.motion,
                             window: scopedPane == nil ? .zero : client.videoSize)
            // Match the video's origin and the zoom's visible pane so touch mapping can undo the zoom.
            if !client.hostScopedWindow || (client.active != .none && !client.switchingWindow && client.lockShade == nil && scenePhase == .active) {
                InputOverlay(videoSize: client.videoSize,
                             send: { client.sendInput($0) },
                             setOwnPointer: {
                                 noteWindowTouch()
                                 client.setOwnPointer($0, from: $1)
                             },
                             proxy: overlay,
                             isKeyboardShown: $keyboardShown,
                             latchedModifiers: modifiers.active, lockedModifiers: modifiers.locked,
                             onModifiersConsumed: { modifiers.consume() },
                             sendGesture: { client.sendGesture($0, fingers: $1) },
                             scopedWindow: client.hostScopedWindow,
                             makeScopedScrollInput: { client.makeScopedScrollInput() },
                             scopedDivider: client.scopedDivider,
                             makeScopedDividerInput: { client.makeScopedDividerInput($0) },
                             hostKeyRepeat: { client.hostKeyRepeat },
                             pen: client.penLink,
                             macTakesPinch: { PinchRouting.macTakes(client.hostPinch) },
                             usesTerminalKeys: { client.terminalInputAvailable },
                             sendScopedHardwareText: { client.sendScopedHardwareText($0, isoFallback: $1) },
                             readZoom: { [zoom] in zoom.zoom },
                             writeZoom: { [zoom] in zoom.set($0) },
                             readPresentedVideoRect: scopedPane.map { _ in
                                 { client.displayView.displayedVideoRect(in: $0) }
                             },
                             acceptsNewPointer: { scopedPane == nil || client.displayView.acceptsNewPointer },
                             inputGrantToken: { client.liveInputGrantToken },
                             pictureDropSender: pictureDropSender,
                             onPictureTouch: { noteStreamTouch() },
                             edgeHoldContext: {
                                 guard client.canSwitchScopedWindow else {
                                     return EdgeHoldSwitch.Context(windowMode: false, ids: [], selected: nil)
                                 }
                                 let tabs = client.scopedWindowTabs.tabs
                                 return EdgeHoldSwitch.Context(windowMode: true, ids: tabs.map(\.id),
                                                               selected: tabs.first(where: \.selected)?.id)
                             },
                             onEdgeHoldSwitch: { client.selectScopedWindow($0) })
                    .padding(.bottom, scopedPane?.inset ?? 0)
                    .id(client.hostScopedWindow ? client.active : .none)
            }
            // The windows-mode Dock floats over the picture's bottom edge, above a docked keyboard.
            windowDockLayer
                .padding(.bottom, scopedPane?.inset ?? 0)
            // The picture popped out into Picture in Picture: its place says so, with Return (S11).
            PictureInPicturePlaceholder(pictureInPicture: client.pictureInPicture)
        }
    }

    private var usesScopedViewer: Bool {
        client.hostScopedWindow
    }

    private var showsInlinePicker: Bool {
        usesScopedViewer && client.showsInlineAppPicker
    }

    /// The stream's own input holds the keyboard (a field's, the person's, a hardware keyboard's hold)
    /// and nothing open over the stream has it: only then does the keyboard take height from the picture.
    private var streamHoldsKeyboard: Bool {
        (inlineFieldKeyboard || scopedFieldKeyboard || keyboardShown || hardwareKeyboardAttached)
            && !settingsOpen && !overlayShown && !tourOwnsInput && composerTarget == nil && !windowPickerPresented
            && client.macTerminal == nil
    }

    /// The terminal's key bar sits on the keyboard (the person's keyboard while iTerm2 takes keys).
    private var terminalKeyBarShown: Bool {
        keyboardShown && client.terminalInputAvailable && !inlineFieldKeyboard
    }

    /// How much of the scoped pane (`picture`, in the window's space) a docked keyboard covers
    /// (StreamFit.keyboardInset, TB-21): every keyboard of the stream's, not only iTerm2's.
    private func scopedKeyboardInset(in picture: CGRect) -> CGFloat {
        guard let screenKeyboard = inlineKeyboardFrame.frame,
              let window = MacMenuHub.shared.window(for: client), let scene = window.windowScene else { return 0 }
        let keyboard = window.convert(screenKeyboard, from: scene.screen.coordinateSpace)
        let inset = StreamFit.keyboardInset(pane: picture, keyboard: keyboard, streamKeyboard: streamHoldsKeyboard,
                                            terminalBar: terminalKeyBarShown)
        guard terminalKeyBarShown && inset > 0 else { return inset }
        return min(picture.height - 1, inset + scopedKeysHeight - StreamFit.terminalKeyBar)
    }

    /// True while the window has rotated to a new screen size and UIKit has not yet delivered
    /// the updated keyboard frame for the previously docked keyboard.
    private var hasStaleRotatedDockedKeyboard: Bool {
        guard let scene = MacMenuHub.shared.window(for: client)?.windowScene else { return false }
        return StreamFit.isStaleRotatedDockedKeyboard(
            inlineKeyboardFrame.frame,
            keyboardScreen: inlineKeyboardFrame.frameScreenSize,
            currentScreen: scene.screen.coordinateSpace.bounds.size,
            streamKeyboard: streamHoldsKeyboard
        )
    }

    private func revealScopedEditor(in size: CGSize, inset: CGFloat, scopedPane: StreamFit.Pane?) {
        guard scopedFieldKeyboard, inset > 0, let frame = client.scopedFieldFocus?.frame,
              zoom.zoom.isZoomed else { return }
        let visible = StreamFit.visible(pane: size, inset: inset)
        let picture = scopedPane.map { client.displayView.targetVideoRect(in: $0) }
            ?? HEVCDisplayView.videoRect(in: CGRect(origin: .zero, size: visible), videoSize: client.videoSize)
        guard !picture.isEmpty else { return }
        var adjusted = zoom.zoom
        adjusted.resized(to: visible)
        let top = adjusted.zoomedPoint(CGPoint(x: picture.minX + frame.x * picture.width,
                                              y: picture.minY + frame.y * picture.height), in: visible)
        let bottom = adjusted.zoomedPoint(CGPoint(x: picture.minX + (frame.x + frame.width) * picture.width,
                                                 y: picture.minY + (frame.y + frame.height) * picture.height), in: visible)
        func shift(_ start: CGFloat, _ end: CGFloat, limit: CGFloat) -> CGFloat {
            if end - start > limit { return (limit - start - end) / 2 }
            if start < 0 { return -start }
            return min(0, limit - end)
        }
        let offset = CGPoint(x: shift(top.x, bottom.x, limit: visible.width), y: shift(top.y, bottom.y, limit: visible.height))
        if offset != .zero {
            adjusted.pinch(factor: 1, from: .zero, to: offset, in: visible)
            zoom.set(adjusted)
        }
    }

    private func measureScopedFit(_ size: CGSize, keyboardEndpoint: Bool = false, flushWithheld: Bool = false) {
        let next = CGSize(width: size.width.rounded(.down), height: size.height.rounded(.down))
        if flushWithheld {
            let lastSent = lastScopedViewportSession == client.connectedAt
                ? lastScopedViewport.map { CGSize(width: $0.width, height: $0.height) } : nil
            guard next != lastSent else { return }
        } else {
            guard next != scopedFitSize else { return }
        }
        let initial = scopedFitSize == .zero
        scopedFitSize = next
        if keyboardEndpoint {
            // UIKit already reported the destination. Coalesce same-turn updates on the next
            // MainActor tick and let the host start its refit immediately during the animation.
            sendViewport(after: 0, coalescingKeyboard: true)
        } else {
            sendViewport(after: initial ? 0 : 0.25)
        }
    }

    /// Fit: all of the shared window on this device, aspect-fitted and centred (StreamZoom.fitWindow). Only
    /// the picture's zoom changes: nothing goes to the Mac, which keeps its window's size.
    private func fitScopedWindow() {
        zoom.fitWindow()
        client.noteAction()
    }

    private var scopedWindow: WindowInfo? {
        guard case .window(let id) = client.active else { return nil }
        return client.windows.first { $0.id == id }
    }

    /// With a Mac that serves its Dock: the Mac's apps, then the tile that opens the picker, and the shared app's
    /// windows on the second page behind Windows. With an older Mac: one tile per window of the shared app, the
    /// shown one marked, then the picker tile.
    private var windowDockItems: DockItems {
        guard windowDockLive else { return .none }
        let canPick = client.windowPicker != nil && !client.showsInlineAppPicker
        return DockModel.page(apps: DockModel.apps(client.macDock, enabled: client.viewerModePending == nil),
                              navigation: windowDockNavigation, picker: DockModel.otherApps(canPick: canPick),
                              served: client.macDockAdvertised, secondary: windowDock.secondary, windows: true)
    }

    private var windowDockLive: Bool {
        client.lockWhy == nil && client.lockShade == nil && client.macTerminal == nil && !client.switchingWindow
            && scenePhase == .active
    }

    /// The shared app's windows (the older Mac's Dock, the newer one's second page).
    private var windowDockNavigation: DockItems {
        guard windowDockLive else { return .none }
        return DockModel.windows(client.windows, active: client.active, shared: client.hostScopedWindow,
                                 canSwitch: client.canSwitchScopedWindow,
                                 canPick: client.windowPicker != nil && !client.showsInlineAppPicker)
    }

    /// With the Mac's apps on the first page, Windows turns to the shared app's windows (two or more), and Apps back.
    private var windowDockShortcuts: [DockShortcut] {
        guard client.macDockAdvertised, DockModel.hasSecondPage(windowDockNavigation, windows: true) else { return [] }
        let secondary = windowDock.secondary
        return [DockShortcut(id: "page", symbol: secondary ? "square.grid.3x3.fill" : "macwindow.on.rectangle",
                             label: secondary ? "Apps" : "Windows",
                             accessibilityLabel: secondary ? "Show the Mac’s Dock apps" : "Show this app’s windows",
                             on: secondary) {
            let now = DockClock.now
            windowDock.flipPage(at: now)
            windowDockNow = now
        }]
    }

    /// App Windows' copy list. Cancel, and the dialog closing, clear it on the next turn so a row picked in this
    /// turn still reads the list. Cancel sends nothing. The current share stays.
    private var windowCopyChooserPresented: Binding<Bool> {
        Binding(get: { client.macDockCopies?.choosesWindow == true }, set: { shown in
            guard !shown else { return }
            DispatchQueue.main.async { client.cancelMacDockCopies() }
        })
    }

    /// A window tile does what its header tab does; an app tile shares that Mac app's window; the picker tile opens
    /// the window picker.
    private func pickWindowDock(_ tile: DockTile) {
        switch tile.action {
        case .window(let id): client.selectScopedWindow(id)
        case .otherApps: showWindowPicker()
        case .app(let id): client.openMacDockApp(id)
        case .display, .desktop: break
        }
    }

    /// The first finger, pointer, or Pencil of a stroke on the picture. The session pill tucks.
    /// The Dock keeps its own clock in `noteWindowTouch`.
    private func noteStreamTouch() {
        guard usesScopedViewer, !client.showsInlineAppPicker else { return }
        streamTouch &+= 1
    }

    /// Any touch on the picture brings the Dock's handle back (at most one update a second).
    private func noteWindowTouch() {
        let now = DockClock.now
        guard windowDock.wantsScreenTouch(at: now) else { return }
        windowDock.touchedScreen(at: now)
        windowDockNow = now
    }

    /// A tap outside the windows-mode Dock (the header, its title, a button, the trackpad, a blank part of the
    /// screen) hides a shown Dock.
    private func windowTappedOutsideDock() {
        guard windowDock.shown else { return }
        let now = DockClock.now
        windowDock.tappedOutside(at: now)
        windowDockNow = now
    }

    /// App Windows with chrome shown keeps the glass dock. Full screen and full-window (chrome hidden) do not.
    private var glassDockRenders: Bool {
        GlassDock.renders(fullScreenMirror: false, chromeHidden: chromeHidden, appWindow: usesScopedViewer)
    }

    @ViewBuilder private var windowDockLayer: some View {
        if glassDockRenders, usesScopedViewer, scenePhase == .active, !windowPickerPresented, !settingsOpen {
            DockLayer(items: windowDockItems, shortcuts: windowDockShortcuts, icon: { client.icons[$0] },
                      appIcon: { client.macDockIcons[$0] }, note: client.macDockAdvertised && !windowDock.secondary ? client.macDock?.note : nil,
                      presence: $windowDock, now: $windowDockNow, pick: pickWindowDock)
                .onChange(of: windowDock.shown) { _, shown in if shown { client.requestMacDock() } }
        }
    }

    private func showWindowPicker() {
        guard client.windowPicker != nil, !client.showsInlineAppPicker,
              !client.switchingWindow, scenePhase == .active else { return }
        client.macTerminal?.suspendInput(true)
        setSettings(false, restoreKeyboard: false)
        overlay.setKeyboard(shown: false)
        windowPickerPresented = true
    }

    /// The windows-mode header. While the Dock is shown, any tap on it (a blank part, the title, a button) also
    /// hides the Dock, and the header's control still acts in the same tap; otherwise the header is untouched.
    private func scopedHeader(fold: FoldInfo, width: CGFloat, compactMenu: Bool = false, oneRow: Bool = false) -> some View {
        let pages = fold.bookHeaderWidths(in: width)
        return ScopedWindowHeader(
            client: client, window: scopedWindow, leadingInset: scopedHeaderLeadingInset, barWidth: width,
            leadingPageWidth: pages?.leading,
            trailingPageWidth: pages?.trailing,
            compactMenu: compactMenu,
            oneRow: oneRow,
            inlineFieldKeyboard: inlineFieldKeyboard,
            scopedFieldKeyboard: scopedFieldKeyboard,
            showTrackpad: scopedTrackpadShown, actionScenePhase: scenePhase, actionReduceMotion: reduceMotion,
            trackpad: toggleScopedTrackpad, fit: fitScopedWindow, zoomBy: changeScopedZoom,
            chooseWindow: showWindowPicker,
            updateFromMac: {
                setSettings(false, restoreKeyboard: false)
                overlay.setKeyboard(shown: false)
                appleUpdatePresented = true
            },
            compose: toggleStreamKeyboard,
            terminal: toggleMacTerminal,
            menusOpened: menusOpened, menusClosed: menusClosed,
            settings: { setSettings(true) }, disconnect: requestDisconnect,
            streamTouch: streamTouch,
            tuckHeld: tourOwnsInput || settingsOpen || overlayShown || client.macTerminal != nil
        )
        .simultaneousGesture(TapGesture().onEnded(windowTappedOutsideDock), including: windowDock.shown ? .all : .subviews)
    }

    private func requestDisconnect() {
        guard let owner = client.connection else { return }
        setSettings(false, restoreKeyboard: false)
        disconnectOwner = owner
    }

    private var scopedHeaderLeadingInset: CGFloat {
        // iPadOS draws its window buttons over custom chrome when the app is windowed.
        if #available(iOS 26.0, *), UIDevice.current.userInterfaceIdiom == .pad, !coversScreen { return 64 }
        return 12
    }

    private func toggleMacTerminal() {
        if client.macTerminal != nil {
            client.closeMacTerminal()
        } else {
            guard !terminalInputBlocked else { return }
            client.openMacTerminal()
            if client.macTerminal != nil { prepareMacTerminalInput() }
        }
    }

    private func prepareMacTerminalInput() {
        overlay.setKeyboard(shown: false)
        overlay.update(takers: keyboardTakers.union([.terminalComposer]))
        inlineFieldKeyboard = false
        scopedFieldKeyboard = false
        composerTarget = nil
        modifiers = StreamModifiers()
    }

    private func scopedViewer(size: CGSize, origin: CGPoint, hidden: Bool, room: CGRect,
                              posture: DuoPosture, bottomInset: CGFloat) -> some View {
        let fold = posture.info(in: size)
        let controlsTop = fold.horizontalBand?.maxY ?? 0
        let wantsRead = fold.horizontalBand != nil && streamHoldsKeyboard && (keyboardShown || inlineFieldKeyboard || scopedFieldKeyboard)
        let menuViewport = CGRect(x: 0, y: 0, width: size.width, height: max(0, size.height - bottomInset))
        let compactMenu = DuoLayout.phoneArrangement
            && posture.scopedSessionMenuIsCompact(in: menuViewport, controls: nil)
        let bookPages = fold.verticalBand.flatMap { _ in fold.pages(in: CGRect(origin: .zero, size: size)) }
        let bookSide = posture.bookPictureSide(in: size)
        let padOnLeading = bookSide == .trailing
        let padPage = padOnLeading ? bookPages?.leading : bookPages?.trailing
        let showHeader = !hidden || client.showsInlineAppPicker
        let showPad = !client.showsInlineAppPicker && !hidden && scopedTrackpadShown && scopedWindow != nil
        return ZStack(alignment: .top) {
            if client.showsInlineAppPicker {
                Group {
                    if !windowPickerPresented && !windowPickerSheetShowing {
                        PickerCardGrid(client: client, inline: true, headerHeight: 0) {}
                    } else {
                        Color.clear
                    }
                }
                .background(Palette.panel)
            } else {
                // The cover keeps an 84 pt camera strip in the safe area. The picture fills the
                // screen under that strip; the pill overlay stays in the clear area above.
                scopedPicture(size: size, hidden: hidden, room: room)
                    .ignoresSafeArea()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // The blank parts around the picture: a tap there hides a shown Dock too.
        .background { if glassDockRenders && windowDock.shown { DockOutsideCatcher(tappedOutside: windowTappedOutsideDock) } }
        .background(Color.black)
        .overlay(alignment: padOnLeading ? .bottomLeading : .bottomTrailing) {
            if showPad {
                scopedPad(width: padPage?.width ?? size.width, height: size.height)
                    .padding(.bottom, terminalKeyBarShown ? scopedKeysHeight + 8 : 8)
            }
        }
        .overlay(alignment: .top) {
            if showHeader {
                scopedHeader(fold: fold, width: size.width, compactMenu: compactMenu)
            }
        }
        .onChange(of: wantsRead ? origin.y + controlsTop : nil, initial: true) { previous, top in
            guard previous != nil || top != nil else { return }
            inlineKeyboardFrame.setWantsReadings(top != nil, controlsTop: top ?? 0)
        }
        .onChange(of: fold) { _, _ in if wantsRead { inlineKeyboardFrame.poseChanged() } }
        .onDisappear { if wantsRead { inlineKeyboardFrame.setWantsReadings(false, controlsTop: 0) } }
    }

    private static func scopedPadHeight(in height: CGFloat) -> CGFloat { min(150, max(84, height * 0.2)) }

    /// How far the trackpad panel, while shown, reaches up from the bottom of a picture this tall.
    private func scopedPadLift(in height: CGFloat) -> CGFloat {
        guard scopedTrackpadShown, scopedWindow != nil, !client.showsInlineAppPicker else { return 0 }
        return Self.scopedPadHeight(in: height) + (terminalKeyBarShown ? scopedKeysHeight + 8 : 8)
    }

    private func scopedPad(width: CGFloat, height: CGFloat) -> some View {
        ScopedPointerPanel(client: client, modifiers: $modifiers, width: width,
                           height: Self.scopedPadHeight(in: height),
                           compose: toggleStreamKeyboard, close: toggleScopedTrackpad,
                           trackpadPointerMoved: followTrackpadPointer,
                           readZoom: { [zoom] in zoom.zoom },
                           // While the Dock is shown a tap on the trackpad's surface only hides it, as on the
                           // picture; Hide Trackpad and the keys hide it and act in the same tap.
                           dockShown: windowDock.shown, tappedOutsideDock: windowTappedOutsideDock)
            .frame(width: width)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .opacity(inlineFieldKeyboard ? 0 : 1)
            .allowsHitTesting(!settingsOpen && !inlineFieldKeyboard)
            .accessibilityHidden(settingsOpen || inlineFieldKeyboard)
            .transition(.opacity)
    }

    private var scopedKeys: some View {
        ScopedTerminalKeyBar(sendKey: { usage, mods in
            guard let startedAt = client.connectedAt else { return }
            client.sendTerminalKey(usage, modifiers: mods, to: client.active, sessionStartedAt: startedAt)
        }, hideKeyboard: { overlay.setKeyboard(shown: false) })
        // A tap on the keyboard's key bar hides a shown Dock too; the key still acts in the same tap.
        .simultaneousGesture(TapGesture().onEnded(windowTappedOutsideDock), including: windowDock.shown ? .all : .subviews)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { scopedKeysHeight = $0 }
    }

    private func scopedPicture(size: CGSize, hidden: Bool, room: CGRect) -> some View {
        GeometryReader { geometry in
            // The shared window fills this view edge to edge. Aspect fit stays centred in
            // HEVCDisplayView / StreamFit. A book fold no longer parks it on one page.
            scopedPictureContent(hidden: hidden, laptop: nil)
                .frame(width: geometry.size.width, height: geometry.size.height)
                #if DEBUG
                .onChange(of: "\(Int(geometry.size.width))x\(Int(geometry.size.height))", initial: true) { _, line in
                    print("scoped picture: \(line)")
                }
                #endif
        }
        .padding(hidden ? EdgeInsets(top: room.minY, leading: room.minX, bottom: max(0, size.height - room.maxY),
                                     trailing: max(0, size.width - room.maxX)) : EdgeInsets())
        .accessibilityAction(named: Text("Fit window")) { fitScopedWindow() }
        .accessibilityAction(named: Text("Zoom in")) { changeScopedZoom(1.25) }
        .accessibilityAction(named: Text("Zoom out")) { changeScopedZoom(0.8) }
    }

    private func scopedPictureContent(hidden: Bool, laptop: DuoPosture.ScopedLaptop?) -> some View {
        GeometryReader { picture in
            let pictureFrame = picture.frame(in: .global)
            let keysOnPicture = terminalKeyBarShown && laptop?.keysBelow != true
            let kbInset = laptop == nil ? scopedKeyboardInset(in: pictureFrame) : (keysOnPicture ? scopedKeysHeight : 0)
            // The Mac window takes the shape of the pane left above a docked keyboard, so its
            // picture fills that pane whole (TB-21); the whole pane again when the keyboard goes.
            let pane = StreamFit.Pane(size: picture.size, inset: kbInset)
            // Every idiom, a shared app window and a full window: the pane's visible band is the
            // picture. An extra bottom pad would subtract the keyboard again.
            let scopedPane = pane
            streamSurface(scopedPane: scopedPane)
                .clipped()
                .background(Color.black)
                .overlay {
                    Color.clear
                        .overlay { LockedMacShade(client: client) }
                        // A recording's count and light (#284), over the cover too: it records what the Mac sends.
                        .overlay { RecordingLight(client: client, linkLineShown: streamLine != nil) }
                        .overlay { ScopedWindowWaiting(client: client, choose: showWindowPicker) }
                        .overlay(alignment: .top) { LinkLineView(text: streamLine, lines: streamLineLines) }
                        .overlay {
                            if hidden {
                                HiddenPictureElement(hidden: true, mac: scopedWindow?.appName ?? client.macName,
                                                     show: { showChrome(by: "an assistive technology") })
                            }
                        }
                        .onGeometryChange(for: CGSize.self, of: { $0.size }) { panelSize = $0 }
                        .tourTarget(.stream)
                        .padding(.bottom, kbInset)
                }
                // Fit, on the picture while the shared window is cropped or zoomed: one tap shows all of it.
                .overlay(alignment: .bottomLeading) {
                    if !hidden, laptop == nil {
                        ScopedWindowFitButton(zoom: zoom, fit: fitScopedWindow)
                            .padding(.leading, 12)
                            .padding(.bottom, max(kbInset, scopedPadLift(in: picture.size.height)) + 12)
                    }
                }
                .clipped()
                .onChange(of: kbInset) { _, inset in
                    revealScopedEditor(in: picture.size, inset: inset, scopedPane: scopedPane)
                }
                .onChange(of: client.scopedFieldFocus) { _, _ in
                    revealScopedEditor(in: picture.size, inset: kbInset, scopedPane: scopedPane)
                }
                .onChange(of: client.videoSize) { _, _ in
                    revealScopedEditor(in: picture.size, inset: kbInset, scopedPane: scopedPane)
                }
                .onChange(of: pane, initial: true) { previous, current in
                    let next = current.requestedFit
                    guard next.width > 0, next.height > 0 else { return }
                    if hasStaleRotatedDockedKeyboard {
                        // Rotation changed the pane before UIKit posted the rotated keyboard frame;
                        // hold off rather than sending a spurious inset-0 viewport.
                        pendingViewport?.cancel()
                        pendingViewport = nil
                        return
                    }
                    let motion = inlineKeyboardFrame.motion
                    let freshKeyboardEvent = motion.startedAt.map {
                        $0 != scopedFitKeyboardEvent && CACurrentMediaTime() - $0 < max(0.05, motion.duration)
                    } ?? false
                    scopedFitKeyboardEvent = motion.startedAt
                    let keyboardEndpoint = freshKeyboardEvent
                        && previous.size == current.size && previous.inset != current.inset
                    measureScopedFit(next, keyboardEndpoint: keyboardEndpoint)
                }
                .onChange(of: hasStaleRotatedDockedKeyboard) { wasStale, isStale in
                    guard wasStale, !isStale else { return }
                    let next = pane.requestedFit
                    guard next.width > 0, next.height > 0 else { return }
                    measureScopedFit(next, keyboardEndpoint: true, flushWithheld: true)
                }
                .overlay(alignment: .bottom) {
                    if keysOnPicture {
                        let kbHeight = max(0, kbInset - scopedKeysHeight)
                        let posture = DuoPosture.read(picture, duoEnvironment)
                        let fold = posture.info(in: picture.size)
                        let row = CGRect(x: 0, y: picture.size.height - kbHeight - scopedKeysHeight,
                                         width: picture.size.width, height: scopedKeysHeight)
                        let page = posture.clearOfOcclusions(fold.pages(in: row)?.trailing ?? row)
                        scopedKeys
                        .frame(width: page.width)
                        .padding(.leading, page.minX)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, kbHeight)
                    }
                }
        }
    }

    private func followTrackpadPointer(_ point: CGPoint) {
        guard followsTrackpadPointer, scenePhase == .active, keyboardTakers.isEmpty,
              !chromeHidden, client.displayView.acceptsNewPointer else { return }
        var state = zoom.zoom
        state.followPointer(point, in: client.displayView.fittedVideoRect)
        zoom.set(state)
    }

    private func toggleScopedTrackpad() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { scopedTrackpadShown.toggle() }
        if !scopedTrackpadShown { modifiers = StreamModifiers() }
        client.noteAction()
    }

    private func changeScopedZoom(_ factor: CGFloat) {
        guard panelSize.width > 0, panelSize.height > 0 else { return }
        let center = CGPoint(x: panelSize.width / 2, y: panelSize.height / 2)
        var state = zoom.zoom
        state.pinch(factor: factor, from: center, to: center, in: panelSize)
        zoom.set(state)
    }

    private func liveContentArea(bar: BarMetrics, screen: CGSize, hidden: Bool, room: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            // The video letterbox is bg.canvas (design-tokens S3).
            Palette.panel

            GeometryReader { geometry in
                let page = DuoPosture.read(geometry, duoEnvironment).bookPicturePage(in: geometry.size)
                streamSurface()
                    .background(Palette.panel)
                    .overlay { LockedMacShade(client: client) }
                    .overlay { RecordingLight(client: client, linkLineShown: streamLine != nil) }
                    .overlay(alignment: .top) { LinkLineView(text: streamLine, lines: streamLineLines) }
                    .overlay { HiddenPictureElement(hidden: hidden, mac: client.macName.isEmpty ? "The Mac" : client.macName,
                                                    show: { showChrome(by: "an assistive technology") }) }
                    .clipShape(streamShape(hidden))
                    .overlay(streamShape(hidden).strokeBorder(Palette.edgeOnVideo.opacity(hidden ? 0 : 1),
                                                               lineWidth: CGFloat(AppShareDesign.Layout.hairline)))
                    // The panel itself: the size the host fits the Mac window to.
                    .frame(width: page.width, height: page.height)
                    .onGeometryChange(for: CGSize.self, of: { $0.size }, action: { panelSize = $0 })
                    .tourTarget(.stream)
                    .position(x: page.midX, y: page.midY)
            }
            // 8 pt all round; full screen, the room (the panel's frame is the room, in this area's space).
            .padding(hidden ? EdgeInsets(top: room.minY, leading: room.minX, bottom: max(0, screen.height - room.maxY),
                                         trailing: max(0, screen.width - room.maxX))
                            : EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))

            // The dim comes after the overlay on purpose: with the drawer open a tap on the dim
            // closes the drawer instead of clicking the Mac.
            if drawerOpen {
                Palette.scrim
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(.easeOut(duration: 0.18)) { drawerOpen = false } }
                    .accessibilityHidden(true)
                    .transition(.opacity)

                GeometryReader { geometry in
                    let page = DuoPosture.read(geometry, duoEnvironment).bookPicturePage(in: geometry.size)
                    AppDrawer(client: client, drawerOpen: $drawerOpen, searchPending: $drawerSearchPending)
                        .frame(width: min(380, max(0, page.width - 44)))
                        .frame(maxHeight: .infinity)
                        .padding(.leading, 22)
                        .padding(.top, 8)
                        .padding(.bottom, 14)
                        .frame(width: page.width, height: page.height, alignment: .leading)
                        .position(x: page.midX, y: page.midY)
                }
                    .transition(.opacity)
            }

        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - The link's line

/// The line over the stream while the link cannot carry the quality (docs/remote-bundle-plan.md §6.7):
/// a capsule at the top centre of the stream panel, 8 pt inside its top edge and at most the panel's
/// width less 32 pt, footnote text on the bar's colour; two lines at most, the text no larger than
/// xxLarge. It never takes a touch meant for the Mac, and comes and goes with a fade (with Reduce
/// Motion too). VoiceOver hears it once a spell (StreamScreen.updateLinkLine) and can read it here.
/// In the iPhone Duo's book pose it is centred on the leading page instead, off the fold
/// (docs/iphone-duo-plan.md).
struct LinkLineView: View {
    let text: String?
    /// Two lines for the link's words; the off-console view's take three (docs/off-console-plan.md).
    var lines = 2
    /// The Duo's hinge (iOS 27.1): with the fold, where the line goes.
    @Environment(\.duoEnvironment) private var duoEnvironment
    var body: some View {
        GeometryReader { geo in
            let page = DuoPosture.leadingPage(DuoPosture.read(geo, duoEnvironment).info(in: geo.size))
            line
                .frame(width: page ?? geo.size.width)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .allowsHitTesting(false)
    }

    private var line: some View {
        ZStack {
            if let text {
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(Palette.text)
                    .multilineTextAlignment(.center)
                    .lineLimit(lines)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Capsule(style: .continuous).fill(Palette.bar.opacity(0.92)))
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .transition(.opacity)
                    .accessibilityAddTraits(.isStaticText)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .frame(maxWidth: .infinity, alignment: .top)
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.2), value: text)
    }
}

// MARK: - A locked Mac's cover

private struct StreamOverlayPage<Content: View>: View {
    @Environment(\.duoEnvironment) private var duoEnvironment
    @ViewBuilder var content: Content

    var body: some View {
        GeometryReader { proxy in
            let page = DuoPosture.read(proxy, duoEnvironment).overlayPage(in: proxy.size)
            if !page.isEmpty {
                ViewThatFits(in: .vertical) {
                    content.fixedSize(horizontal: false, vertical: true)
                    ScrollView {
                        content.frame(maxWidth: .infinity)
                    }
                }
                .frame(width: page.width, height: page.height)
                .clipped()
                .position(x: page.midX, y: page.midY)
            }
        }
    }
}

/// What covers the stream while the Mac shows nothing of itself (`StreamClient.lockShade`, LockedMac,
/// docs/locked-mac-plan.md): the locked shade (C17), `bg.scrim` over the picture with a card (C8) that
/// holds the lock as a featured icon and why, then after the unlock "Unlocking…" until its picture's first
/// keyframe. The picture under it was removed at the lock (HEVCDisplayView.blank), and the Mac streams a
/// black placeholder meanwhile. The scoped shade offers sign-in only with a current paired offer for the
/// Mac's own lock. Legacy covers keep their input behavior.
struct LockedMacShade: View {
    @ObservedObject var client: StreamClient

    var body: some View {
        ZStack {
            if let shade = client.lockShade {
                let signIn = client.macSignInAction
                Palette.scrim.allowsHitTesting(false)
                StreamOverlayPage {
                    explanation(shade, signIn: signIn)
                }
                // A passive shade, including its overflow scroll view, passes touches to the picture.
                .allowsHitTesting(signIn != nil)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: AppShareDesign.Motion.base), value: client.lockShade)
    }

    private func explanation(_ shade: LockedMac.Shade, signIn: MacSignInOffer?) -> some View {
        VStack(spacing: AppShareDesign.Space.md) {
            VStack(spacing: AppShareDesign.Space.sm) {
                if shade == .unlocking {
                    ProgressView()
                        .tint(Palette.fgSecondary)
                        .frame(width: AppShareDesign.Component.FeaturedIcon.md,
                               height: AppShareDesign.Component.FeaturedIcon.md)
                } else {
                    AppShareFeaturedIcon(shade == .locked(.otherUser) ? "person.2" : "lock", size: .md)
                }
                Text(LockedMac.title(mac: client.macName, shade: shade))
                    .font(.appShare(.headline))
                    .foregroundStyle(Palette.text)
                if let issue = client.macSignInIssue, shade == .locked(.screenLocked) {
                    Text(issue)
                        .font(.appShare(.callout))
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if signIn == nil,
                          let detail = LockedMac.detail(shade: shade, paired: !client.hostScopedWindow && client.settings.host?.sessionPaired == true) {
                    Text(detail)
                        .font(.appShare(.callout))
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .multilineTextAlignment(.center)
            .accessibilityElement(children: .combine)
            .allowsHitTesting(false)

            if let signIn {
                if signIn.scope.interactive {
                    Text(signIn.scope.handoff
                         ? "View and control the Lock Screen until unlock. Apple Screen Sharing stays connected while you choose or use one app in AppShare."
                         : "Temporarily view and control the Mac screen. The desktop may appear briefly after unlock.")
                        .font(.appShare(.callout))
                        .foregroundStyle(Palette.textSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // The shade's one primary.
                Button(signIn.scope.interactive ? "Open Mac Lock Screen…" : "Unlock Mac…") {
                    client.beginMacSignIn(signIn)
                }
                .buttonStyle(AppShareButtonStyle(.primary))
            }
        }
        .appShareCard()
        .padding(AppShareDesign.Space.lg)
        .frame(maxWidth: 440)
    }
}

// MARK: - Top bar

/// The landscape top bar's numbers. The inner display gets the Main board's roomy bar; the outer
/// display gets the Laptop board's compact one, which is 8 pt shorter and tighter all round — on a
/// 500 pt tall screen the bar is a sixth of everything there is, so every point it gives back is a
/// point of Mac. Every bar carries the Aa control (Noah, 2026-09-22: both orientations); it takes
/// one button's width and unfolds over its neighbours only while touched.
struct BarMetrics {
    let height: CGFloat
    let padding: CGFloat
    let gap: CGFloat
    let buttonWidth: CGFloat
    let buttonHeight: CGFloat
    let buttonSpacing: CGFloat      // between a button's icon and its label
    let thumbWidth: CGFloat
    let thumbHeight: CGFloat
    let thumbRadius: CGFloat
    let thumbSpacing: CGFloat
    let thumbPad: CGFloat
    let thumbFade: Double
    let showsTextSize: Bool

    static let regular = BarMetrics(height: 86, padding: 22, gap: 12,
                                    buttonWidth: 66, buttonHeight: 66, buttonSpacing: 4,
                                    thumbWidth: 104, thumbHeight: 66, thumbRadius: 10,
                                    thumbSpacing: 16, thumbPad: 10, thumbFade: 0.86,
                                    showsTextSize: true)

    static let compact = BarMetrics(height: 78, padding: 14, gap: 12,
                                    buttonWidth: 64, buttonHeight: 58, buttonSpacing: 3,
                                    thumbWidth: 92, thumbHeight: 58, thumbRadius: 9,
                                    thumbSpacing: 14, thumbPad: 10, thumbFade: 0.88,
                                    showsTextSize: true)

    /// The bar's fill is `bg.surface` at this opacity (design-tokens §2.5 Elevation).
    static let surfaceAlpha = 0.92
}

private struct AppleViewerUpdateSheet: View {
    @ObservedObject var client: StreamClient
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                switch client.appleUpdateState {
                case .checking:
                    ProgressView("Checking for updates…")
                case .offered(let update):
                    LabeledContent("Available build", value: "AppShare \(update.version) (\(update.build))")
                    Text("Your Mac will install the update using its trusted developer-device connection.")
                        .foregroundStyle(.secondary)
                    Button("Install Update") { client.installAppleUpdate(update) }
                case .installing:
                    ProgressView("The Mac is preparing the update…")
                    Text("AppShare may close during installation. Open it again to reconnect.")
                        .foregroundStyle(.secondary)
                case .note(let message):
                    Text(message)
                }
            }
            .navigationTitle("Update from your Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
            .onAppear(perform: client.checkAppleUpdate)
        }
    }
}

/// The floating bar's glass over live video (design-tokens §2.5 Elevation, S3): `bg.surface` at 92 % over
/// the existing material, a hairline `border.secondary` (on video) edge, and no drop shadow on OLED.
/// The floating bar and its panel take `radius.xl`; only the small Show Controls handle stays a capsule.
/// The shared window's Fit button, on the picture's bottom corner while the window is cropped or zoomed
/// (StreamZoom.cropsWindow): a tap is its aspect fit, all of it, centred. Gone once all of it shows. Watches
/// the zoom itself, so a pinch redraws this and not the stream screen.
struct ScopedWindowFitButton: View {
    @ObservedObject var zoom: StreamZoomModel
    let fit: () -> Void

    var body: some View {
        if zoom.zoom.cropsWindow {
            Button(action: fit) {
                Label("Fit", systemImage: "arrow.down.right.and.arrow.up.left")
                    .font(.appShare(.callout))
                    .foregroundStyle(Palette.text)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .modifier(PillGlass(capsule: true))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Fit window")
            .accessibilityHint("Shows the whole window")
            .transition(.opacity)
        }
    }
}

private struct PillGlass: ViewModifier {
    var capsule: Bool
    var radius: CGFloat = CGFloat(AppShareDesign.Radius.xl)
    /// `bg.surface` at 92 %.
    static let surfaceAlpha = 0.92

    func body(content: Content) -> some View {
        let fill = Palette.bar.opacity(Self.surfaceAlpha)
        let edge = Palette.edgeOnVideo
        let hairline = CGFloat(AppShareDesign.Layout.hairline)
        if capsule {
            content
                .background(fill, in: Capsule())
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(edge, lineWidth: hairline))
        } else {
            content
                .background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(edge, lineWidth: hairline))
        }
    }
}

struct ScopedWindowHeader: View {
    @ObservedObject var client: StreamClient
    let window: WindowInfo?
    let leadingInset: CGFloat
    let barWidth: CGFloat
    let leadingPageWidth: CGFloat?
    let trailingPageWidth: CGFloat?
    let compactMenu: Bool
    let oneRow: Bool
    let inlineFieldKeyboard: Bool
    let scopedFieldKeyboard: Bool
    let showTrackpad: Bool
    // These environment values are read by the action closures supplied by StreamScreen.
    let actionScenePhase: ScenePhase
    let actionReduceMotion: Bool
    let trackpad: () -> Void
    let fit: () -> Void
    let zoomBy: (CGFloat) -> Void
    let chooseWindow: () -> Void
    let updateFromMac: () -> Void
    let compose: () -> Void
    let terminal: () -> Void
    let menusOpened: () -> Void
    let menusClosed: () -> Void
    let settings: () -> Void
    let disconnect: () -> Void
    /// Picture strokes. A new value tucks the open pill.
    let streamTouch: Int
    /// Tour, settings, pairing, or the terminal is up: leave the pill as it is.
    let tuckHeld: Bool

    /// The pill starts open so the session is readable, then rests tucked.
    @State private var collapsed = false
    @State private var switcherOpen = false
    /// The Apple session menu is up, so the timer must not tuck it away.
    @State private var sessionMenuOpen = false
    /// The open pill's wait before it tucks on its own.
    @State private var tuckTask: Task<Void, Never>?
    /// Same pause as the Dock. A few seconds, then the handle.
    private static let tuckAfter = DockPresence.hideAfter
    @Environment(\.openViewerModeChooser) private var openViewerModeChooser
    private static let minimumTabWidth: CGFloat = 124
    /// The bar's token roles (design-tokens S3, C2): glyphs and names in `fg.primary`, secondary text in
    /// `text.secondary`, and an active toggle in `fg.brand` on `bg.brandSubtle`. Inactive icons stay neutral.
    private static var pillInk: Color { Palette.text }
    private static var pillMuted: Color { Palette.textSecondary }

    private var hostName: String { client.macName.isEmpty ? "Mac" : client.macName }

    private var switcherWidth: CGFloat {
        let pages = (leadingPageWidth ?? 0) + (trailingPageWidth ?? 0)
        let budget = pages > 0 ? pages : barWidth
        return min(440, max(160, budget - 48))
    }

    private var nameLimit: CGFloat {
        if barWidth < 520 { return 96 }
        if barWidth < 760 { return 150 }
        return 260
    }

    var body: some View {
        VStack(spacing: 10) {
            if collapsed {
                collapsedHandle
            } else if client.showsInlineAppPicker {
                pickerPill
            } else {
                streamPill
                if switcherOpen { switcherPanel }
            }
        }
        // Tucked, the handle rests in the top trailing corner, off the picture's middle where the window's own
        // title and first target are; open, the bar is centred as it was.
        .frame(maxWidth: .infinity, alignment: collapsed ? .trailing : .center)
        .padding(.top, 10)
        .padding(.horizontal, max(12, leadingInset))
        .animation(actionReduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.38, dampingFraction: 0.86), value: collapsed)
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: switcherOpen)
        .onAppear { armTuck() }
        .onDisappear {
            tuckTask?.cancel()
            tuckTask = nil
        }
        .onChange(of: client.scopedWindowTabs.tabs.first(where: \.selected)?.id) { _, _ in
            switcherOpen = false
        }
        .onChange(of: streamTouch) { _, _ in tuckNow(fromStream: true) }
        .onChange(of: collapsed) { _, tucked in
            if tucked {
                tuckTask?.cancel()
                tuckTask = nil
            } else {
                armTuck()
            }
        }
        .onChange(of: tuckBlocked) { _, blocked in
            if blocked {
                tuckTask?.cancel()
                tuckTask = nil
            } else {
                armTuck()
            }
        }
        .onChange(of: client.showsInlineAppPicker) { _, picking in
            guard picking else { return }
            tuckTask?.cancel()
            tuckTask = nil
            collapsed = false
        }
    }

    /// The app list, an open pill panel, or a screen that is holding the person: the pill stays put.
    private var tuckBlocked: Bool {
        BarTuck.holds(pickerUp: client.showsInlineAppPicker, panelOpen: switcherOpen, menuOpen: sessionMenuOpen,
                      screenHolds: tuckHeld)
    }

    /// Starts the few-second wait, again from a touch on the pill. An open panel, the app list, or a held
    /// screen does not.
    private func armTuck() {
        tuckTask?.cancel()
        guard !collapsed, !tuckBlocked else {
            tuckTask = nil
            return
        }
        tuckTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.tuckAfter))
            guard !Task.isCancelled else { return }
            tuckNow(fromStream: false)
        }
    }

    /// Collapses the pill to the Show Controls handle. A stream touch also closes the pill's panels.
    /// The timer does not, so an open switcher or menu is not taken away at the end of the wait.
    private func tuckNow(fromStream: Bool) {
        guard BarTuck.tucks(tucked: collapsed, pickerUp: client.showsInlineAppPicker, panelOpen: switcherOpen,
                            menuOpen: sessionMenuOpen, screenHolds: tuckHeld, fromPicture: fromStream) else { return }
        switcherOpen = false
        sessionMenuOpen = false
        collapsed = true
        #if DEBUG
        print("pill: tucked " + (fromStream ? "by a touch on the stream" : "after a few seconds"))
        #endif
    }

    /// A touch on the bar's own controls is use, so the wait starts over (at the landing and at the lift).
    private var chromeTouch: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in armTuck() }
            .onEnded { _ in armTuck() }
    }

    private var streamPill: some View {
        HStack(spacing: 4) {
            pillIdentity
            pillDivider
            controlCluster
            pillDivider
            pillButton("xmark.circle", label: "Disconnect", action: disconnect)
            collapseButton
        }
        .padding(6)
        .modifier(PillGlass(capsule: false))
        .simultaneousGesture(chromeTouch)
    }

    private var pickerPill: some View {
        HStack(spacing: 4) {
            pillButton("chevron.left", label: "Back to Macs", action: disconnect)
            Text(hostName)
                .font(.appShare(.headline))
                .lineLimit(1)
                .foregroundStyle(Self.pillInk)
                .frame(maxWidth: nameLimit)
            overflowButton
            pillDivider
            pillButton("xmark.circle", label: "Disconnect", action: disconnect)
            collapseButton
        }
        .padding(6)
        .modifier(PillGlass(capsule: false))
        .simultaneousGesture(chromeTouch)
    }

    private var collapsedHandle: some View {
        Button {
            collapsed = false
        } label: {
            HStack(spacing: 7) {
                appIcon(18)
                Capsule().fill(Palette.fgSecondary).frame(width: 26, height: 4)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .modifier(PillGlass(capsule: true))
            .padding(8)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Show Controls")
    }

    private var switcherPanel: some View {
        let tabs = client.scopedWindowTabs.tabs
        return Group {
            if tabs.isEmpty {
                Text("No other windows")
                    .font(.appShare(.footnote))
                    .foregroundStyle(Self.pillMuted)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            } else {
                windowTabs(tabs)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 4)
            }
        }
        .frame(maxWidth: switcherWidth)
        .modifier(PillGlass(capsule: false))
    }

    private var pillIdentity: some View {
        HStack(spacing: 10) {
            appIcon(28)
            if barWidth >= 340 {
                VStack(alignment: .leading, spacing: 2) {
                    Text(appTitle)
                        .font(.appShare(.headline))
                        .foregroundStyle(Self.pillInk)
                        .lineLimit(1)
                    if let windowSubtitle {
                        Text(windowSubtitle)
                            .font(.appShare(.caption))
                            .foregroundStyle(Self.pillMuted)
                            .lineLimit(1)
                    }
                    // The window is streaming: the brand dot badge with its word (C7 "Live"), under the title.
                    if window != nil && client.active != .none {
                        AppShareBadge("Live", tone: .brand, kind: .dot)
                            .fixedSize()
                    }
                }
                .frame(minWidth: 0, maxWidth: nameLimit, alignment: .leading)
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityLabel(windowSubtitle.map { "\(appTitle), \($0)" } ?? appTitle)
    }

    private var appTitle: String {
        window.flatMap { $0.appName.isEmpty ? nil : $0.appName } ?? hostName
    }

    private var windowSubtitle: String? {
        let title = window?.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.flatMap { $0.isEmpty || $0 == appTitle ? nil : $0 }
    }

    @ViewBuilder private func appIcon(_ side: CGFloat) -> some View {
        Group {
            if let window, let image = client.icons[window.bundleID] {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "macwindow")
                    .font(.system(size: side * 0.62, weight: .medium))
                    .foregroundStyle(Self.pillInk)
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }

    /// Keyboard, switcher and session sit in one control track, apart from disconnect.
    private var controlCluster: some View {
        HStack(spacing: 2) {
            keyboardControl
            switcherButton
            overflowButton
        }
        .padding(2)
        .background(Palette.control, in: RoundedRectangle(cornerRadius: AppShareDesign.Radius.md, style: .continuous))
    }

    private var pillDivider: some View {
        Rectangle()
            .fill(Palette.edgeOnVideo)
            .frame(width: CGFloat(AppShareDesign.Layout.hairline), height: 26)
            .padding(.horizontal, 4)
    }

    private func pillButton(_ symbol: String, label: String, on: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .frame(width: 42, height: 42)
                .foregroundStyle(on ? Palette.fgBrand : Self.pillInk)
                .background(on ? Palette.brandSubtle : Color.clear, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    @ViewBuilder private var keyboardControl: some View {
        if client.inlineFieldCanEdit && !client.scopedSecureFocused {
            pillButton("keyboard", label: inlineFieldKeyboard ? "Hide the keyboard" : "Show the keyboard",
                       on: inlineFieldKeyboard, action: compose)
        } else if !client.scopedSecureFocused, let label = client.scopedComposerLabel {
            pillButton("keyboard", label: label, action: compose)
        } else if client.scopedFieldFocusOffered {
            pillButton("keyboard", label: scopedFieldKeyboard ? "Hide the keyboard" : "Show the keyboard",
                       on: scopedFieldKeyboard, action: compose)
            .disabled(!client.scopedFieldFocusReady)
        } else {
            pillButton("keyboard", label: "Show the keyboard", action: {})
                .disabled(true)
        }
    }

    private var switcherButton: some View {
        pillButton("macwindow.on.rectangle", label: "Switch window", on: switcherOpen) {
            switcherOpen.toggle()
        }
    }

    private var overflowButton: some View {
        PillSessionMenuButton(
            client: client,
            window: window,
            showTrackpad: showTrackpad,
            openViewerModeChooser: openViewerModeChooser,
            trackpad: trackpad,
            fit: fit,
            zoomBy: zoomBy,
            chooseWindow: chooseWindow,
            updateFromMac: updateFromMac,
            terminal: terminal,
            menusOpened: menusOpened,
            menusClosed: menusClosed,
            settings: settings,
            onShow: { switcherOpen = false },
            onOpenChange: { sessionMenuOpen = $0 }
        )
        .tourTarget(.sessionControls)
    }

    private var collapseButton: some View {
        Button {
            collapsed = true
            switcherOpen = false
            sessionMenuOpen = false
        } label: {
            Image(systemName: "chevron.up")
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 36, height: 36)
                .foregroundStyle(Self.pillInk)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Hide controls")
    }


    private func windowTabs(_ tabs: [ScopedWindowTabs.Tab]) -> some View {
        ScrollViewReader { reader in
            let revealActiveTab = {
                if let selected = tabs.first(where: \.selected) { reader.scrollTo(selected.id) }
            }
            ScrollView(.horizontal) {
                HStack(spacing: CGFloat(AppShareDesign.Space.xs)) {
                    ForEach(tabs) { tab in
                        let label = window.map { "\($0.appName), \(tab.title)" } ?? tab.title
                        Group {
                            if tabs.count > 1 {
                                Button {
                                    client.selectScopedWindow(tab.id)
                                } label: {
                                    windowTabLabel(tab)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(label)
                            } else {
                                windowTabLabel(tab)
                                    .accessibilityElement(children: .ignore)
                                    .accessibilityLabel(label)
                            }
                        }
                        .accessibilityAddTraits(tab.selected ? .isSelected : [])
                        .id(tab.id)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .onChange(of: tabs, initial: true) { _, _ in revealActiveTab() }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { _ in
                revealActiveTab()
            }
        }
        .frame(minWidth: Self.minimumTabWidth, idealWidth: Self.minimumTabWidth, maxWidth: .infinity)
        .disabled(tabs.count > 1 && !client.canSwitchScopedWindow)
    }

    private func windowTabLabel(_ tab: ScopedWindowTabs.Tab) -> some View {
        let shape = RoundedRectangle(cornerRadius: CGFloat(AppShareDesign.Layout.controlRadius))
        let picture = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return HStack(spacing: 6) {
            Group {
                // The same live picture the picker's window card shows for this window, cropped to the
                // card's aspect the same way.
                if let image = client.scopedThumbnails[tab.id] ?? client.thumbnails[tab.id] {
                    Color.clear.overlay { Image(uiImage: image).resizable().scaledToFill() }
                } else {
                    Image(systemName: "macwindow").foregroundStyle(Palette.text.opacity(0.7))
                }
            }
            .frame(width: 48, height: 48 / PickerCardMetrics.thumbnailAspect)
            .background(Palette.bar, in: picture)
            .clipShape(picture)
            .overlay(alignment: .bottomTrailing) {
                if tab.selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(Palette.panel, Palette.text)
                }
            }
            .accessibilityHidden(true)
            Text(tab.title)
                .font(.caption.weight(tab.selected ? .semibold : .regular))
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .frame(minWidth: Self.minimumTabWidth, maxWidth: Self.minimumTabWidth, minHeight: CGFloat(AppShareDesign.MinTarget.ios))
        .foregroundStyle(Palette.text)
        .background(tab.selected ? Palette.controlOpen : Palette.control, in: shape)
        .overlay { if tab.selected { shape.strokeBorder(Palette.accent, lineWidth: 1) } }
    }

}


private struct ScopedPickerPresentation: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.presentationSizing(.page)
        } else {
            content
        }
    }
}

/// The upstream Sill thumbnail presentation, shared by the window strip and scoped Mirror.
struct WindowThumbnailPreview: View {
    let image: UIImage?
    let icon: UIImage?
    let appName: String
    let title: String
    let isActive: Bool
    let width: CGFloat
    let height: CGFloat
    let radius: CGFloat
    let badge: CGFloat
    var placeholderSymbol: String? = nil
    /// The 1-pt outline: `border.secondary` over live video by default (the strip); the picker,
    /// which draws on a surface, passes the surface step.
    var outline: Color = Palette.edgeOnVideo

    var body: some View {
        // Selected: the 2-pt focus ring, drawn outside the thumbnail.
        let gap = CGFloat(AppShareDesign.Component.Focus.offset + AppShareDesign.Component.Focus.ring)
        let halo = RoundedRectangle(cornerRadius: radius + gap, style: .continuous)
            .strokeBorder(Palette.focusRing, lineWidth: CGFloat(AppShareDesign.Component.Focus.ring))
            .padding(-gap)
        preview
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(outline, lineWidth: CGFloat(AppShareDesign.Layout.hairline)))
            .overlay { if isActive { halo } }
            .overlay(alignment: .bottomLeading) {
                if badge > 0 { appBadge.offset(x: -6, y: 6) }
            }
    }

    @ViewBuilder private var preview: some View {
        if let image {
            Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
        } else if let placeholderSymbol {
            Palette.thumbBody.overlay {
                Image(systemName: placeholderSymbol).font(.title2).foregroundStyle(Palette.fgSecondary)
            }
        } else {
            VStack(spacing: 0) {
                Palette.thumbTitleBar.frame(height: 9)
                Palette.thumbBody.overlay(alignment: .topLeading) {
                    Text(title).font(.caption2).lineLimit(2)
                        .foregroundStyle(Palette.text)
                        .padding(AppShareDesign.Space.xs)
                }
            }
        }
    }

    private var appBadge: some View {
        let corner = (badge * 0.29).rounded()
        return AppIcon(image: icon, name: appName, size: badge, radius: corner,
                       fontSize: (badge * 0.42).rounded())
            .background {
                RoundedRectangle(cornerRadius: corner + 2, style: .continuous)
                    .fill(Palette.bar)
                    .frame(width: badge + 4, height: badge + 4)
            }
    }
}

/// Decodes a picker icon for Sill's shared thumbnail presentation without changing picker identity.
struct PickerWindowThumbnail: View {
    let image: UIImage?
    let iconPNG: String?
    let appName: String
    let title: String
    let width: CGFloat
    let height: CGFloat
    let radius: CGFloat
    let badge: CGFloat
    /// Selected (the picker card has keyboard focus): the focus ring.
    var isActive = false
    @State private var icon: UIImage?

    var body: some View {
        // Unselected outline: border.secondary on a surface (the picker is not over video).
        WindowThumbnailPreview(image: image, icon: icon, appName: appName, title: title, isActive: isActive,
                               width: width, height: height, radius: radius, badge: badge,
                               outline: Color(hex: AppShareDesign.Border.secondary))
            .accessibilityHidden(true)
            .task(id: iconPNG) {
                icon = iconPNG.flatMap(WindowPickerIcon.png).flatMap { UIImage(data: $0) }
            }
    }
}

struct ScopedWindowPicker: View {
    @ObservedObject var client: StreamClient
    var inline = false
    var headerHeight: CGFloat = 0
    var mirrorGallery = false
    let close: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.duoEnvironment) private var duoEnvironment
    @State private var path: [String] = []
    @State private var visibleApp: String?
    @State private var visibleWindow: String?
    @State private var visiblePreview: String?
    @State private var visibleWindowPreview: String?
    @State private var requestID = UUID()
    @State private var loading = true
    @State private var requestProblem: String?
    @State private var showsInstalledApps = false
    @State private var query = ""
    @State private var submittedQuery = ""
    @State private var searchRequestID = UUID()
    @State private var searchInFlight = false
    @FocusState private var searchFocused: Bool
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ScaledMetric(relativeTo: .body) private var minimumColumn: CGFloat = 282
    @ScaledMetric(relativeTo: .body) private var minimumHeight: CGFloat = 344
    @ScaledMetric(relativeTo: .body) private var minimumPane: CGFloat = 280

    private struct AppGroup: Identifiable {
        let id: String
        let name: String
        let windows: [WindowPickerState.Choice]
        let iconPNG: String?
        let bundleID: String?
    }

    private var apps: [AppGroup] {
        let picker = client.windowPicker
        let allowReopen = client.canSuggestWindowPickerReopen
        let choices = (picker?.choices ?? []).filter {
            mirrorGallery ? $0.kind == WindowPickerState.Choice.windowKind : allowReopen || $0.kind != WindowPickerState.Choice.reopenKind
        }
        return Dictionary(grouping: choices, by: appKey).compactMap { id, windows in
            guard let first = windows.first else { return nil }
            let label = SafeText.label(first.app, limit: WindowPickerState.maxApp)
            let icon = picker?.icons == WindowPickerIcon.version ? windows.lazy.compactMap(\.iconPNG).first : nil
            let bundleID = windows.lazy.compactMap(\.bundleID).first
            return AppGroup(id: id, name: label.isEmpty ? "Mac App" : label, windows: windows, iconPNG: icon,
                            bundleID: bundleID)
        }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            if order == .orderedSame { return $0.id < $1.id }
            return order == .orderedAscending
        }
    }

    private func appKey(_ choice: WindowPickerState.Choice) -> String {
        if choice.kind == WindowPickerState.Choice.reopenKind { return "reopen:\(choice.id)" }
        if let id = choice.appID, WindowPickerMessage.isLowercaseUUID(id) { return "id:\(id)" }
        return "name:\(choice.app)"
    }

    var body: some View {
        GeometryReader { geometry in
            let levels = DuoPosture.read(geometry, duoEnvironment)
                .pickerLevels(in: geometry.size, regularWidth: horizontalSizeClass == .regular,
                              headerHeight: headerHeight, minimumHeight: inline ? 200 : 240,
                              minimumWidth: 2 * AppShareDesign.Layout.gutter + AppShareDesign.MinTarget.ios,
                              minimumPane: minimumPane, gutter: AppShareDesign.Layout.gutter)
            switch levels {
            case .stack(let page):
                navigation
                    .frame(width: page.width, height: page.height)
                    .clipped()
                    .position(x: page.midX, y: page.midY)
            case .beside(let list, let detail):
                beside(list: list, detail: detail)
            }
        }
        .background(Palette.bar.ignoresSafeArea())
        .task(id: requestID) { await loadApps() }
        .task(id: searchRequestID) {
            guard searchInFlight else { return }
            let expected = submittedQuery
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, searchInFlight, expected == submittedQuery else { return }
            client.cancelWindowSearch()
            searchInFlight = false
            loading = false
            requestProblem = "The Mac didn’t return search results. Try again."
        }
        .onDisappear { if inline { client.closeWindowPicker() } }
        .onChange(of: scenePhase) { _, phase in
            guard inline else { return }
            if phase == .active {
                loading = true
                requestID = UUID()
            } else {
                client.closeWindowPicker()
            }
        }
        .onChange(of: showsInstalledApps) { _, _ in
            path = []
            visibleApp = nil
            visibleWindow = nil
            visiblePreview = nil
            visibleWindowPreview = nil
            query = ""
            submittedQuery = ""
            searchInFlight = false
            searchFocused = false
            loading = true
            requestProblem = nil
            requestID = UUID()
        }
        .onChange(of: client.windowPicker) { previous, current in
            if previous?.offer != current?.offer || previous?.query != current?.query {
                path = []
                visibleApp = nil
                visibleWindow = nil
                visiblePreview = nil
                visibleWindowPreview = nil
            }
            guard let current else {
                query = ""; submittedQuery = ""; searchInFlight = false; searchFocused = false
                return
            }
            if current.state != .ready, current.state != .pending, current.query == nil {
                query = ""; submittedQuery = ""; searchFocused = false
                if searchInFlight { searchInFlight = false; loading = false }
            }
            if (current.state == .ready && (current.catalog == WindowPickerState.installedCatalog) == showsInstalledApps)
                || (current.state == .denied && previous?.state != .denied) {
                loading = false
                searchInFlight = false
                requestProblem = nil
            }
        }
    }

    private func beside(list: CGRect, detail: CGRect) -> some View {
        ZStack {
            VStack(spacing: 0) {
                HStack {
                    Text(mirrorGallery ? "Window Previews" : "Choose App")
                        .font(.headline)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if !inline {
                        Button("Cancel", systemImage: "xmark") { close() }
                            .labelStyle(.iconOnly)
                            .frame(minWidth: AppShareDesign.MinTarget.ios, minHeight: AppShareDesign.MinTarget.ios)
                    }
                }
                .padding(.horizontal, AppShareDesign.Layout.gutter)
                .frame(minHeight: AppShareDesign.MinTarget.ios)
                pickerColumn(selectsInPlace: true)
            }
            .frame(width: list.width, height: list.height)
            .clipped()
            .position(x: list.midX, y: list.midY)

            VStack(alignment: .leading, spacing: 0) {
                if scenePhase == .active, !loading, let offer = client.windowPicker?.offer,
                   let id = path.last, let app = apps.first(where: { $0.id == id }) {
                    Text(app.name)
                        .font(.headline)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, AppShareDesign.Layout.gutter)
                        .frame(minHeight: AppShareDesign.MinTarget.ios)
                    pickerRail { columns in
                        windowList(app, offer: offer, columns: columns)
                            .padding(.top, AppShareDesign.Space.sm)
                    }
                } else {
                    Text(mirrorGallery ? "Choose a window" : "Choose an app")
                        .font(.appShare(.headline))
                        .foregroundStyle(Palette.textSecondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(width: detail.width, height: detail.height)
            .clipped()
            .position(x: detail.midX, y: detail.midY)
        }
    }

    private func pickerColumn(selectsInPlace: Bool) -> some View {
        pickerRail { columns in
            VStack(spacing: AppShareDesign.Space.sm) {
                if scenePhase == .active, let picker = client.windowPicker {
                    if !mirrorGallery, picker.allApps == WindowPickerState.allAppsVersion {
                        catalogTabs
                    }
                    if picker.search == 1 {
                        searchField
                    }
                    pickerContents(picker, columns: columns, selectsInPlace: selectsInPlace)
                }
            }
            .padding(.top, AppShareDesign.Space.sm)
        }
    }

    private var navigation: some View {
        NavigationStack(path: $path) {
            pickerColumn(selectsInPlace: false)
            .background(Palette.bar.ignoresSafeArea())
            .foregroundStyle(Palette.text)
            .navigationTitle(mirrorGallery ? "Window Previews" : "Choose App")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: String.self) { appID in
                if scenePhase == .active, !loading, let offer = client.windowPicker?.offer,
                   let app = apps.first(where: { $0.id == appID }) {
                    pickerRail { columns in
                        windowList(app, offer: offer, columns: columns)
                            .padding(.top, AppShareDesign.Space.sm)
                    }
                    .navigationTitle(app.name)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar(.visible, for: .navigationBar)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !inline {
                        Button("Cancel", systemImage: "xmark") {
                            close()
                        }
                    }
                }
            }
            .toolbarBackground(Palette.bar, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar(inline ? .hidden : .visible, for: .navigationBar)
        }
        .tint(Palette.accent)
    }

    /// Running and All Apps: a neutral segmented control (C6). Track `bg.control`, selected segment
    /// `bg.controlOpen` with `text.primary` semibold, the other `text.secondary`. No brand on tabs.
    private var catalogTabs: some View {
        let inset = CGFloat(AppShareDesign.Component.Segment.inset)
        let track = CGFloat(AppShareDesign.Radius.sm)
        return HStack(spacing: inset) {
            ForEach(AppShareSurfaces.sessionAppCatalog.prefix(2), id: \.id) { slot in
                let allApps = slot.id == "allApps"
                let selected = showsInstalledApps == allApps
                Button {
                    showsInstalledApps = allApps
                } label: {
                    Text(slot.label)
                        .font(.appShare(.callout).weight(selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Palette.text : Palette.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(AppShareDesign.Space.xs)
                        .frame(maxWidth: .infinity, minHeight: AppShareDesign.MinTarget.ios)
                        .background(selected ? Palette.controlOpen : Color.clear,
                                    in: RoundedRectangle(cornerRadius: track - inset, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(inset)
        .background(Palette.control, in: RoundedRectangle(cornerRadius: track, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mac apps")
        .disabled(loading)
    }

    private func pickerRail<Content: View>(@ViewBuilder content: @escaping (Int) -> Content) -> some View {
        GeometryReader { geometry in
            let layout = ConnectedPickerLayout(size: geometry.size, gutter: AppShareDesign.Layout.gutter,
                                               gap: AppShareDesign.Space.md, minimumColumn: minimumColumn,
                                               minimumHeight: minimumHeight)
            content(layout.columns)
                .frame(width: layout.width)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    /// The C3 search variant: `bg.control`, `border.primary` 1 (`border.focus` 2 while typing),
    /// leading magnifier `fg.secondary`, placeholder `text.tertiary`.
    private var searchField: some View {
        HStack(spacing: AppShareDesign.Space.sm) {
            Image(systemName: "magnifyingglass").foregroundStyle(Palette.fgSecondary).accessibilityHidden(true)
            TextField(text: $query, prompt: Text("Search apps and windows")
                .foregroundStyle(Palette.textTertiary)) {
                Text("Search apps and windows")
            }
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .focused($searchFocused)
                .onSubmit(submitSearch)
                .frame(minHeight: AppShareDesign.MinTarget.ios)
            if !query.isEmpty {
                Button {
                    query = ""
                    submitSearch()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Palette.fgSecondary)
                        .frame(minWidth: AppShareDesign.MinTarget.ios, minHeight: AppShareDesign.MinTarget.ios)
                }
                .accessibilityLabel("Clear search")
            }
            Button(action: submitSearch) {
                Text("Search")
                    .frame(minWidth: AppShareDesign.MinTarget.ios, minHeight: AppShareDesign.MinTarget.ios)
                    .contentShape(Rectangle())
            }
        }
        .padding(.leading, AppShareDesign.Space.md)
        .padding(.trailing, AppShareDesign.Space.sm)
        .frame(minHeight: AppShareDesign.MinTarget.ios)
        .background(RoundedRectangle(cornerRadius: AppShareDesign.Layout.controlRadius).fill(Palette.control))
        .overlay(PickerSearchOutline(focused: searchFocused))
        .contentShape(Rectangle())
        .onTapGesture { searchFocused = true }
        .disabled(loading)
    }

    private func submitSearch() {
        guard !loading else { return }
        if query == (client.windowPicker?.query ?? "") {
            requestProblem = nil
            searchFocused = false
            return
        }
        guard WindowPickerMessage.isValidQuery(query) else {
            requestProblem = "Shorten the search and remove any line breaks."
            return
        }
        guard client.searchWindowChoices(query) else {
            requestProblem = "The app list changed. Reload it to search again."
            return
        }
        path = []
        requestProblem = nil
        submittedQuery = query
        loading = true
        searchInFlight = true
        searchRequestID = UUID()
        searchFocused = false
    }

    @ViewBuilder
    private func pickerContents(_ picker: WindowPickerState, columns: Int, selectsInPlace: Bool = false) -> some View {
        if loading {
            let message = searchInFlight ? "Searching…" : (mirrorGallery ? "Loading windows…" : "Loading apps…")
            status(message, busy: true)
        } else if let requestProblem {
            status("Couldn’t Load Apps", detail: requestProblem, symbol: "exclamationmark.triangle")
        } else if picker.state == .denied {
            let note = picker.note.map { SafeText.label($0, limit: WindowPickerState.maxNote) } ?? ""
            status("App List Unavailable", detail: note.isEmpty ? "The Mac didn’t provide its app list." : note,
                   symbol: "square.grid.2x2")
        } else if picker.state == .ready, (picker.catalog == WindowPickerState.installedCatalog) == showsInstalledApps {
            if let offer = picker.offer, case let apps = apps, !apps.isEmpty {
                appList(apps, offer: offer, columns: columns, selectsInPlace: selectsInPlace)
            } else if picker.query?.isEmpty == false {
                status("No Matching Apps", detail: "Try another app or window name.", symbol: "magnifyingglass")
            } else if showsInstalledApps {
                status("No Apps to Share", detail: "AppShare couldn’t find any apps it can open on this Mac.",
                       symbol: "square.grid.2x2")
            } else if mirrorGallery {
                status("No Open Windows", detail: "Open an app window on the Mac, then try again.", symbol: "macwindow")
            } else {
                status("No Shareable Windows", detail: "Open an app window on the Mac, then try again.",
                       symbol: "macwindow")
            }
        } else {
            status("App List Unavailable", detail: "Reload the list to see which apps are available.",
                   symbol: "square.grid.2x2")
        }
    }

    /// The small empty state (C11): a gray featured icon beside its visible title, the detail in
    /// `text.secondary`, and no primary: the reload stays a secondary button.
    private func status(_ title: String, detail: String? = nil, busy: Bool = false,
                        symbol: String? = nil) -> some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: AppShareDesign.Space.md) {
                    if busy {
                        ProgressView().tint(Palette.fgSecondary)
                    } else if let symbol {
                        AppShareFeaturedIcon(symbol, size: .sm)
                    }
                    Text(title).font(.appShare(.headline)).accessibilityAddTraits(.isHeader)
                    if let detail {
                        Text(detail).font(.appShare(.callout))
                            .foregroundStyle(Palette.textSecondary)
                    }
                    if !busy {
                        Button("Try Again") { requestID = UUID() }
                            .buttonStyle(AppShareButtonStyle(.secondary))
                            .frame(minHeight: AppShareDesign.MinTarget.ios)
                    }
                }
                .frame(maxWidth: CGFloat(AppShareDesign.Component.EmptyState.maxWidth))
                .multilineTextAlignment(.center)
                .padding(AppShareDesign.Space.xl)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
    }

    private func appList(_ apps: [AppGroup], offer: String, columns: Int, selectsInPlace: Bool = false) -> some View {
        let names = Dictionary(grouping: apps, by: \.name)
        let reopenSuggested = client.canSuggestWindowPickerReopen
            ? apps.first(where: { $0.windows.count == 1 && $0.windows[0].kind == WindowPickerState.Choice.reopenKind })
            : nil
        let suggested = showsInstalledApps || mirrorGallery ? nil : reopenSuggested ?? client.suggestedWindowPickerBundleID.flatMap { bundleID in
            let instances = apps.filter { $0.bundleID == bundleID }
            return instances.count == 1 ? instances[0] : nil
        }
        let remaining = apps.filter { $0.id != suggested?.id }
        let selected = mirrorGallery ? [] : client.favoriteSharedApps
        let favorites = remaining.filter { app in app.bundleID.map(selected.contains) == true }
        let rest = remaining.filter { app in app.bundleID.map(selected.contains) != true }
        let hasPinned = suggested != nil || !favorites.isEmpty
        let pinnedIDs = ([suggested?.id].compactMap { $0 }) + favorites.map(\.id)
        let offersPreviews = mirrorGallery && !showsInstalledApps && client.windowPicker?.previews == WindowPickerState.previewsVersion
        return PickerRows(items: rest, id: \.id, columns: columns,
                          heading: hasPinned || offersPreviews ? (showsInstalledApps ? "All Apps" : "Running Apps") : nil,
                          pinnedIDs: pinnedIDs,
                          visibleItem: $visibleApp) { app in
            appButton(app, offer: offer, names: names, favorites: selected, selectsInPlace: selectsInPlace)
        } pinned: {
            if offersPreviews {
                appPreviewStrip(apps, visiblePreview: $visiblePreview)
            }
            if let suggested {
                VStack(alignment: .leading, spacing: AppShareDesign.Space.xs) {
                    PickerRowsHeading("Last Shared")
                    VStack(spacing: 0) {
                        appButton(suggested, offer: offer, names: names, favorites: selected, selectsInPlace: selectsInPlace)
                            .id(suggested.id)
                    }
                    .scrollTargetLayout()
                    .pickerCard()
                }
            }
            if !favorites.isEmpty {
                VStack(alignment: .leading, spacing: AppShareDesign.Space.xs) {
                    PickerRowsHeading("Favorites")
                    VStack(spacing: 0) {
                        ForEach(favorites) { app in
                            appButton(app, offer: offer, names: names, favorites: selected, selectsInPlace: selectsInPlace)
                                .id(app.id)
                        }
                    }
                    .scrollTargetLayout()
                    .pickerCard()
                }
            }
        }
    }

    private struct AppPreview: Identifiable {
        let window: WindowPickerState.Choice
        let name: String
        let image: UIImage?
        let iconPNG: String?
        var id: String { window.id }
    }

    @ViewBuilder
    private func appPreviewStrip(_ apps: [AppGroup], visiblePreview: Binding<String?>) -> some View {
        let offscreen = client.windowPicker?.offscreenPreviews == WindowPickerState.offscreenPreviewsVersion
            && client.windowPicker?.windowPreviews == WindowPickerState.windowPreviewsVersion
        let previews = apps.flatMap { app in
            app.windows.compactMap { choice -> AppPreview? in
                guard choice.permitsPreview(offscreen: offscreen) else { return nil }
                let image = client.pickerPreviews[choice.id]
                guard image != nil || offscreen else { return nil }
                return AppPreview(window: choice, name: app.name, image: image, iconPNG: app.iconPNG)
            }
        }
        let previewIDs = previews.map(\.id)
        let previewAnchor = Binding<String?>(
            get: { DuoPosture.restoredPickerAnchor(visiblePreview.wrappedValue, in: previewIDs) },
            set: { proposed in if let proposed { visiblePreview.wrappedValue = proposed } }
        )
        if !path.isEmpty { PickerRowsHeading("Window Previews") }
        if previews.isEmpty {
            Text("No window images are available. Window names appear below.")
                .font(.appShare(.callout))
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: AppShareDesign.Space.sm) {
                    ForEach(previews) { preview in
                        let card = PickerPreviewCard(image: preview.image, iconPNG: preview.iconPNG,
                                                     appName: preview.name, title: windowTitle(preview.window),
                                                     detail: [preview.name, preview.window.detail].compactMap { $0 }
                                                        .joined(separator: " · "))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text([windowTitle(preview.window), preview.name, preview.window.detail]
                            .compactMap { $0 }.joined(separator: ", ")))
                        .accessibilityValue(preview.image == nil ? "Preview unavailable" : "")
                        if client.canFocusMirrorWindow(preview.window) {
                            Button {
                                if client.focusMirrorWindow(preview.window) { close() }
                            } label: { card.contentShape(Rectangle()) }
                            .buttonStyle(.plain)
                            // The card draws its own selected look: focus ring and brand caption plate.
                            .focusEffectDisabled()
                            .accessibilityHint("Brings this Mac window forward")
                            .id(preview.id)
                        } else {
                            card
                                .id(preview.id)
                        }
                    }
                }
                .scrollTargetLayout()
            }
            .scrollPosition(id: previewAnchor, anchor: .leading)
        }
    }

    private func appButton(_ app: AppGroup, offer: String, names: [String: [AppGroup]],
                           favorites: Set<String>, selectsInPlace: Bool = false) -> some View {
        let detail = appDetail(app, showWindowTitle: (names[app.name]?.count ?? 0) > 1)
        let hasWindowsToBrowse = app.windows.count > 1
        let showsWindows = DuoPosture.appPickerChoice(windowCount: app.windows.count, beside: selectsInPlace) == .showWindows
        let selectedHere = selectsInPlace && path.last == app.id
        return HStack(spacing: AppShareDesign.Space.xs) {
            if mirrorGallery, !hasWindowsToBrowse, let window = app.windows.first {
                mirrorWindowRow(window, title: app.name, detail: detail, icon: app.iconPNG)
            } else {
                Button {
                    switch DuoPosture.appPickerChoice(windowCount: app.windows.count, beside: selectsInPlace) {
                    case .share:
                        if let window = app.windows.first { choose(window, offer: offer) }
                    case .showWindows:
                        if selectsInPlace { path = [app.id] } else { path.append(app.id) }
                    }
                } label: {
                    pickerRow(app.name, detail: detail, icon: app.iconPNG, accessory: showsWindows,
                              windowCount: app.windows.count)
                }
                .buttonStyle(.plain)
            }
            if !mirrorGallery, client.canFavoriteSharedApps, let id = app.bundleID,
               favorites.contains(id) || favorites.count < SavedMacs.favoriteAppLimit {
                let selected = favorites.contains(id)
                Button {
                    client.toggleFavoriteSharedApp(id, offer: offer)
                } label: {
                    Image(systemName: selected ? "star.fill" : "star")
                        .foregroundStyle(selected ? Palette.text : Palette.fgSecondary)
                        .frame(width: AppShareDesign.MinTarget.ios, height: AppShareDesign.MinTarget.ios)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(selected ? "Remove \(app.name) from favorites" : "Add \(app.name) to favorites")
            }
        }
        .background(selectedHere ? Palette.brandSubtle : Color.clear,
                    in: RoundedRectangle(cornerRadius: AppShareDesign.Layout.cardRadius))
        .accessibilityAddTraits(selectedHere ? .isSelected : [])
    }

    private func windowList(_ app: AppGroup, offer: String, columns: Int) -> some View {
        PickerRows(items: app.windows, id: \.id, columns: columns, heading: nil, visibleItem: $visibleWindow) { window in
            if mirrorGallery {
                mirrorWindowRow(window, title: windowTitle(window), detail: choiceDetail(window), icon: app.iconPNG)
            } else {
                Button { choose(window, offer: offer) } label: {
                    pickerRow(windowTitle(window), detail: choiceDetail(window), icon: app.iconPNG, accessory: false)
                }
                .buttonStyle(.plain)
            }
        } pinned: {
            if mirrorGallery, !showsInstalledApps {
                appPreviewStrip([app], visiblePreview: $visibleWindowPreview)
            }
        }
    }

    @ViewBuilder
    private func mirrorWindowRow(_ window: WindowPickerState.Choice, title: String, detail: String?, icon: String?) -> some View {
        let row = pickerRow(title, detail: detail, icon: icon, accessory: false)
        if client.canFocusMirrorWindow(window) {
            Button {
                if client.focusMirrorWindow(window) { close() }
            } label: { row.contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .accessibilityHint("Brings this Mac window forward")
        } else {
            row
        }
    }

    /// A window preview card (C15): the thumbnail, then its caption. Selected (keyboard focus on the
    /// card's button) draws the 2-pt focus ring and a `bg.brandSubtle` caption plate.
    private struct PickerPreviewCard: View {
        let image: UIImage?
        let iconPNG: String?
        let appName: String
        let title: String
        let detail: String
        @Environment(\.isFocused) private var selected

        var body: some View {
            VStack(alignment: .leading, spacing: AppShareDesign.Space.xs) {
                PickerWindowThumbnail(image: image, iconPNG: iconPNG, appName: appName, title: title,
                                      width: 154, height: 88, radius: CGFloat(AppShareDesign.Radius.md), badge: 24,
                                      isActive: selected)
                    .padding(.vertical, 6)
                VStack(alignment: .leading, spacing: AppShareDesign.Layout.lineGap) {
                    Text(title)
                        .font(.appShare(.callout).weight(.semibold))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    Text(detail)
                        .font(.appShare(.caption))
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                }
                .padding(AppShareDesign.Space.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(selected ? Palette.brandSubtle : Color.clear,
                            in: RoundedRectangle(cornerRadius: CGFloat(AppShareDesign.Radius.sm), style: .continuous))
            }
            .frame(width: 154, alignment: .leading)
            .padding(AppShareDesign.Space.sm)
            .fixedSize(horizontal: false, vertical: true)
            .pickerCard()
        }
    }

    private struct PickerRows<Item, ID: Hashable, Row: View, Pinned: View>: View {
        let items: [Item]
        let id: KeyPath<Item, ID>
        let columns: Int
        let heading: String?
        var pinnedIDs: [ID] = []
        var visibleItem: Binding<ID?>
        @ViewBuilder let row: (Item) -> Row
        @ViewBuilder let pinned: () -> Pinned

        /// Ignores a nil write from the subtree the stack/beside switch tears down.
        private var scrollAnchor: Binding<ID?> {
            let source = visibleItem
            let pinned = pinnedIDs
            let ids = items.map { $0[keyPath: id] }
            return Binding(
                get: {
                    guard let current = source.wrappedValue else { return nil }
                    guard let currentString = current as? String,
                          let pinnedStrings = pinned as? [String],
                          let strings = ids as? [String] else { return current }
                    return DuoPosture.restoredPickerAnchor(currentString, pinned: pinnedStrings, items: strings) as? ID
                },
                set: { proposed in if let proposed { source.wrappedValue = proposed } }
            )
        }

        var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: AppShareDesign.Space.sm) {
                    pinned()
                    if !items.isEmpty {
                        if let heading { PickerRowsHeading(heading) }
                        grid
                    }
                }
                .padding(.bottom, AppShareDesign.Space.sm)
            }
            .scrollPosition(id: scrollAnchor, anchor: .top)
        }

        private var grid: some View {
            let tracks = Array(repeating: GridItem(.flexible(), spacing: AppShareDesign.Space.md, alignment: .top),
                               count: min(columns, items.count))
            let firstRow = Set(items.prefix(tracks.count).map { $0[keyPath: id] })
            return LazyVGrid(columns: tracks, spacing: 0) {
                ForEach(items, id: id) { item in
                    row(item)
                        .overlay(alignment: .topLeading) {
                            if !firstRow.contains(item[keyPath: id]) {
                                Rectangle().fill(Color(hex: AppShareDesign.Border.primary))
                                    .frame(height: AppShareDesign.Layout.hairline)
                                    .padding(.leading, AppShareDesign.Layout.textRail)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                }
            }
            .scrollTargetLayout()
            .pickerCard()
        }
    }

    private struct PickerRowsHeading: View {
        let title: String

        init(_ title: String) { self.title = title }

        var body: some View {
            Text(title)
                .font(.appShare(.footnote))
                .foregroundStyle(Palette.textSecondary)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private func windowTitle(_ choice: WindowPickerState.Choice) -> String {
        let title = SafeText.label(choice.title, limit: WindowPickerState.maxTitle)
        if title.isEmpty, choice.kind == WindowPickerState.Choice.appKind || choice.kind == WindowPickerState.Choice.reopenKind {
            return "Open App"
        }
        return title.isEmpty ? "Untitled Window" : title
    }

    private func choiceDetail(_ choice: WindowPickerState.Choice) -> String? {
        let base: String?
        if let detail = choice.detail {
            let label = SafeText.label(detail, limit: WindowPickerState.maxDetail)
            base = label.isEmpty ? nil : label
        } else {
            base = nil
        }
        guard choice.virtualDesktop == 1 else { return base }
        guard let base else { return "Virtual Desktop" }
        return base == "Virtual Desktop" ? base : "\(base) · Virtual Desktop"
    }

    private func appDetail(_ app: AppGroup, showWindowTitle: Bool) -> String? {
        guard let first = app.windows.first else { return nil }
        if app.windows.count > 1 {
            // The count is the row's gray badge; the detail keeps what tells same-named apps apart.
            let parts = [showWindowTitle ? windowTitle(first) : nil,
                         app.windows.contains(where: { $0.virtualDesktop == 1 }) ? "Virtual Desktop" : nil]
            let text = parts.compactMap { $0 }.joined(separator: " · ")
            return text.isEmpty ? nil : text
        }
        if first.kind == WindowPickerState.Choice.reopenKind {
            return choiceDetail(first) ?? WindowPickerState.Choice.reopenDetail
        }
        if first.kind == WindowPickerState.Choice.installedKind {
            return choiceDetail(first) ?? WindowPickerState.Choice.installedDetail
        }
        if let detail = choiceDetail(first) { return detail }
        let title = windowTitle(first)
        return title == app.name || first.kind == WindowPickerState.Choice.appKind ? nil : title
    }

    /// An app or window row (C8): 28-pt icon slot, `headline` title, `text.secondary` detail, a gray
    /// window-count badge with its word when an app has more than one window, and a chevron only when
    /// the row opens a list.
    private func pickerRow(_ title: String, detail: String? = nil, icon: String?, accessory: Bool,
                           windowCount: Int = 0) -> some View {
        HStack(spacing: AppShareDesign.Layout.iconGap) {
            PickerAppIcon(encoded: icon)
            VStack(alignment: .leading, spacing: AppShareDesign.Layout.lineGap) {
                Text(title).font(.appShare(.headline))
                if let detail {
                    Text(detail)
                        .font(.appShare(.callout))
                        .foregroundStyle(Palette.textSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if windowCount > 1 {
                AppShareBadge("\(windowCount) windows")
                    .fixedSize()
            }
            if accessory {
                Image(systemName: "chevron.forward")
                    .font(.appShare(.footnote))
                    .foregroundStyle(Palette.fgSecondary)
                    .frame(width: AppShareDesign.Layout.accessorySlot)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, AppShareDesign.Layout.gutter)
        .padding(.vertical, AppShareDesign.Space.xs)
        .frame(minHeight: detail == nil ? AppShareDesign.MinTarget.ios : AppShareDesign.Layout.rowMinHeight)
        .contentShape(Rectangle())
    }

    private struct PickerAppIcon: View {
        let encoded: String?
        @State private var image: UIImage?

        var body: some View {
            Group {
                if let image {
                    Image(uiImage: image).renderingMode(.original).resizable().scaledToFit()
                } else {
                    RoundedRectangle(cornerRadius: AppShareDesign.Space.xs)
                        .strokeBorder(Palette.fgSecondary, lineWidth: AppShareDesign.Layout.hairline)
                        .frame(width: AppShareDesign.Space.lg, height: AppShareDesign.Space.lg)
                }
            }
            .frame(width: AppShareDesign.Layout.iconSlot, height: AppShareDesign.Layout.iconSlot)
            .accessibilityHidden(true)
            .task(id: encoded) {
                image = Self.decode(encoded)
            }
        }

        private static func decode(_ encoded: String?) -> UIImage? {
            guard let encoded, let png = WindowPickerIcon.png(encoded),
                  let source = CGImageSourceCreateWithData(png as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            return UIImage(cgImage: image)
        }
    }

    private func choose(_ window: WindowPickerState.Choice, offer: String) {
        if client.chooseWindow(offer: offer, id: window.id) {
            close()
        } else {
            path = []
            requestProblem = "The app list changed or the connection is busy. Try again."
        }
    }

    private func loadApps() async {
        loading = true
        searchInFlight = false
        query = ""
        submittedQuery = ""
        requestProblem = nil
        let requested = mirrorGallery ? await client.requestMirrorWindowPreviews()
            : await client.requestWindowChoices(allApps: showsInstalledApps, showPreviews: false)
        guard !Task.isCancelled else { return }
        if mirrorGallery, requested, client.windowPicker?.state == .ready {
            loading = false
            return
        }
        guard requested else {
            loading = false
            requestProblem = "The connection is busy. Try again."
            return
        }
        try? await Task.sleep(for: .seconds(8))
        guard !Task.isCancelled, loading, !searchInFlight else { return }
        loading = false
        requestProblem = "The Mac hasn’t returned its app list yet. Try again."
    }
}

/// Lives inside the picture pane so the session header is still reachable while waiting.
struct ScopedWindowWaiting: View {
    @ObservedObject var client: StreamClient
    var choose: () -> Void
    @Environment(\.duoEnvironment) private var duoEnvironment

    var body: some View {
        if client.hostScopedWindow && client.active == .none && client.lockWhy == nil && !client.switchingWindow {
            GeometryReader { geometry in
                let fold = DuoPosture.read(geometry, duoEnvironment).info(in: geometry.size)
                content
                    .frame(width: DuoPosture.leadingPage(fold) ?? geometry.size.width, height: geometry.size.height)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if client.windowPicker != nil {
            ContentUnavailableView {
                Label("No App Shared", systemImage: "macwindow")
            } description: {
                Text("Choose an app here or share a window from the Mac.")
            } actions: {
                Button("Choose App", action: choose)
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(Palette.panel)
                    .controlSize(.large)
            }
        } else {
            // Waiting (design-tokens S3, C13): a spinner in `fg.secondary` and a `callout` in `text.secondary`.
            VStack(spacing: AppShareDesign.Space.md) {
                ProgressView()
                    .tint(Palette.fgSecondary)
                Text("Waiting for the Mac")
                    .font(.appShare(.headline))
                    .foregroundStyle(Palette.text)
                    .accessibilityAddTraits(.isHeader)
                Text("Choose a window on the Mac to begin sharing.")
                    .font(.appShare(.callout))
                    .foregroundStyle(Palette.textSecondary)
            }
            .multilineTextAlignment(.center)
            .padding(AppShareDesign.Space.xl)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
        }
    }
}

struct WindowSwitchProgress: View {
    let cancel: () -> Void

    var body: some View {
        StreamOverlayPage {
            VStack(spacing: AppShareDesign.Space.md) {
                ProgressView()
                    .tint(Palette.fgSecondary)
                Text("Switching window…")
                    .font(.appShare(.callout))
                    .foregroundStyle(Palette.textSecondary)
                    .multilineTextAlignment(.center)
                Button(action: cancel) {
                    Text("Cancel")
                        .frame(minWidth: AppShareDesign.MinTarget.ios, minHeight: AppShareDesign.MinTarget.ios)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
            .padding(AppShareDesign.Space.xl)
        }
        .foregroundStyle(Palette.text)
        .background(Palette.panel.ignoresSafeArea())
        .tint(Palette.accent)
    }
}

private struct TopBar: View {
    @ObservedObject var client: StreamClient
    let metrics: BarMetrics
    /// The book pose: the strip's width, so that it ends short of the fold (BarMetrics.clearing);
    /// nil: it takes the room there is, as before.
    var stripWidth: CGFloat? = nil
    @Binding var drawerOpen: Bool
    @Binding var keyboardShown: Bool
    @Binding var textScale: Double?
    @Binding var scaleOpen: Bool
    @Binding var windowMenu: UInt32?
    let settingsOpen: Bool
    /// Whether the bar holds the Menus button and still a whole thumbnail (`MacMenuButton.fits`).
    let menusFit: Bool
    let toggleKeyboard: () -> Void
    /// Opens or closes the Settings panel; the second argument says whether closing puts the
    /// keyboard back (see `StreamScreen.setSettings`).
    let setSettings: (_ open: Bool, _ restoreKeyboard: Bool) -> Void
    /// The Menus pull-down opened and went (see `StreamScreen.menusOpened`).
    let menusOpened: () -> Void
    let menusClosed: () -> Void

    var body: some View {
        HStack(spacing: metrics.gap) {
            if !client.hostScopedWindow {
                button(open: drawerOpen, symbol: "magnifyingglass", label: "Apps",
                       accessibilityLabel: drawerOpen ? "Close the app list" : "Open the app list",
                       action: {
                           setSettings(false, false)
                           withAnimation(.easeOut(duration: 0.18)) { drawerOpen.toggle() }
                       })
            }

            WindowStrip(client: client, width: metrics.thumbWidth, height: metrics.thumbHeight,
                        radius: metrics.thumbRadius, spacing: metrics.thumbSpacing,
                        pad: metrics.thumbPad, fade: metrics.thumbFade, menuFor: $windowMenu)
                .opacity(scaleOpen ? 0.2 : 1)      // the ruler is centred on Aa and reaches over the strip's end
                .allowsHitTesting(!scaleOpen && !client.hostScopedWindow)
                .frame(width: stripWidth)
                .tourTarget(.strip, inset: WindowStrip.tourBand(pad: metrics.thumbPad))
            // The book pose: the fold's band, and nothing on it, between the strip and the buttons.
            if stripWidth != nil { Spacer(minLength: 0) }

            // The Mac's menus of the streamed app, next to the thumbnails because they are the picked
            // window's app's. Only while the Mac sent some, and where the bar holds it: with none the
            // strip takes its room back.
            if client.menus.hasMenus, menusFit {
                MacMenuButton(client: client, width: metrics.buttonWidth, height: metrics.buttonHeight,
                              spacing: metrics.buttonSpacing, onOpen: menusOpened, onClose: menusClosed)
                    .opacity(scaleOpen ? 0 : 1)    // under the Aa ruler, as the buttons after Aa
                    .allowsHitTesting(!scaleOpen)
                    .transition(.opacity)
            }

            // Text size: the host sizes the Mac window to the panel divided by this scale, so a
            // bigger number means a smaller Mac window and bigger text here. The slider unfolds to
            // the right, over the two buttons after it, which fade while it is open.
            TextScaleControl(scale: $textScale, open: $scaleOpen,
                             width: metrics.buttonWidth, height: metrics.buttonHeight,
                             pointsPerStep: metrics.buttonHeight >= 60 ? 44 : 40,
                             offered: client.textScaleOffersOff, available: client.textScaleSelectable,
                             unavailableHint: client.textScaleUnavailableHint)

            if !client.hostScopedWindow || client.scopedComposerLabel != nil {
                button(open: keyboardShown, symbol: "keyboard", label: client.hostScopedWindow ? "Compose" : "Keyboard",
                       accessibilityLabel: client.scopedComposerLabel ?? (keyboardShown ? "Hide the keyboard" : "Show the keyboard"),
                       action: { setSettings(false, false); toggleKeyboard() })
                    .opacity(scaleOpen ? 0 : 1)
                    .allowsHitTesting(!scaleOpen)
            }

            // The Desktop on the Mac's stop it shows, and with two stops or more the next at a tap
            // (DesktopDisplays): "Desktop 2", a dot per stop while the Desktop streams.
            if !client.hostScopedWindow {
                let desktop = client.desktopButton
                button(open: client.active == .desktop, symbol: "desktopcomputer", label: desktop.label,
                       accessibilityLabel: desktop.accessibilityLabel,
                       action: { client.tapDesktop() })
                    .desktopStops(desktop, inset: metrics.buttonHeight >= 60 ? 5 : 3.5)
                    .opacity(scaleOpen ? 0 : 1)
                    .allowsHitTesting(!scaleOpen)
                    .tourTarget(.desktop)
            }

            // Leave's old slot: Disconnect is the Settings panel's pinned last row now.
            button(open: settingsOpen, symbol: "gearshape", label: "Settings",
                   accessibilityLabel: settingsOpen ? "Close settings" : "Settings for \(client.macName.isEmpty ? "the Mac" : client.macName)",
                   action: { setSettings(!settingsOpen, true) })
                .opacity(scaleOpen ? 0 : 1)
                .allowsHitTesting(!scaleOpen)
                .tourTarget(.settings)
        }
        .animation(.easeOut(duration: 0.16), value: scaleOpen)
        .animation(.easeOut(duration: 0.18), value: client.menus.hasMenus)
        .frame(height: metrics.height)
        .padding(.horizontal, metrics.padding)
        // The bar's colour runs to the screen edge; its contents stay inside the safe area. `bg.surface` at
        // 92 % (design-tokens S3), with the `border.secondary` hairline on the edge it shares with the picture.
        .background(Palette.bar.opacity(BarMetrics.surfaceAlpha).ignoresSafeArea(edges: .top))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color(hex: AppShareDesign.Border.secondary))
                .frame(height: CGFloat(AppShareDesign.Layout.hairline))
                .accessibilityHidden(true)
        }
    }

    private func button(open: Bool, symbol: String, label: String, accessibilityLabel: String,
                        action: @escaping () -> Void) -> some View {
        BarButton(open: open, width: metrics.buttonWidth, height: metrics.buttonHeight,
                  accessibilityLabel: accessibilityLabel, action: action) {
            VStack(spacing: metrics.buttonSpacing) {
                Image(systemName: symbol)
                    .font(.system(size: 22))
                    .foregroundStyle(open ? Palette.fgBrand : Palette.text)
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(open ? Palette.fgBrand : Palette.barLabel)
            }
        }
    }
}

// MARK: - Spotlight

/// Spotlight on the Mac: exactly ⌘Space, down then up. Whatever modifiers are latched never join
/// it — the button means Spotlight, not "space with whatever happens to be held".
enum Spotlight {
    /// The sparkle magnifier where the system has it. The Apps button already uses the plain
    /// magnifier, so the fallback must still look different from it.
    static let symbol: String = UIImage(systemName: "sparkle.magnifyingglass") != nil
        ? "sparkle.magnifyingglass" : "magnifyingglass.circle"

    static func press(send: (InputEvent) -> Void) {
        KeyChord.spotlight.forEach(send)
    }
}

/// A bar button: 66×66 in the roomy top bar, 64×58 in the compact one and the portrait window bar,
/// 56×50 with a 14 pt radius in the outer display's portrait bar, and 50 pt tall with its share of
/// the row's width in a phone's row 1. At rest it is neutral (`bg.control`); an active toggle (`open`:
/// keyboard shown, settings or the app list open) is `bg.brandSubtle` (C2), with its glyph in `fg.brand`.
struct BarButton<Content: View>: View {
    let open: Bool
    let width: CGFloat
    let height: CGFloat
    let radius: CGFloat
    let accessibilityLabel: String
    let action: () -> Void
    let content: () -> Content

    init(open: Bool, width: CGFloat = 66, height: CGFloat = 66, radius: CGFloat = CGFloat(AppShareDesign.Radius.lg),
         accessibilityLabel: String,
         action: @escaping () -> Void, @ViewBuilder content: @escaping () -> Content) {
        self.open = open
        self.width = width
        self.height = height
        self.radius = radius
        self.accessibilityLabel = accessibilityLabel
        self.action = action
        self.content = content
    }

    var body: some View {
        Button(action: action) {
            content()
                .frame(width: width, height: height)
                .background(RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(open ? Palette.brandSubtle : Palette.control))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }
}

extension View {
    /// Hidden from VoiceOver and the other assistive technologies while `hidden`, and otherwise as if the
    /// modifier were not there: an `accessibilityHidden(false)` over the window bar shows what its views
    /// hide themselves (MacMenuButton's drawn look, an unlabeled element beside "‹App› menus"). The same
    /// view stays mounted, retaining the viewer's scroll and trackpad state.
    @ViewBuilder func accessibilityHidden(while hidden: Bool) -> some View {
        if #available(iOS 18.0, *) {
            accessibilityHidden(true, isEnabled: hidden)
        } else {
            self
        }
    }

    /// The Desktop button beyond its label and symbol (DesktopDisplays.button), on a Mac with two stops or
    /// more: VoiceOver's value ("Display 2 of 3, DELL U2723QE") and hint ("Shows the next display." while
    /// a tap steps), and the stops' dots, the shown one filled ("3/7" from seven), over the button's bottom
    /// margin `inset` from its edge while the Desktop streams, so no bar's layout moves for them. Nothing
    /// with one stop or a Mac from before this, as before.
    func desktopStops(_ face: DesktopDisplays.Button, inset: CGFloat, dot: CGFloat = 4) -> some View {
        accessibilityValue(face.accessibilityValue ?? "")
            .accessibilityHint(face.accessibilityHint ?? "")
            .overlay(alignment: .bottom) { DesktopStopDots(face: face, dot: dot).padding(.bottom, inset) }
    }
}

/// The Desktop button's place among the Mac's stops while the Desktop streams (DesktopDisplays): one dot per
/// stop, the shown one filled, as a page control shows a page; "3/7" in place of seven dots or more. The
/// button reads it whole; VoiceOver hears its value instead. The Dock's desktop selector (design-tokens S5):
/// the shown stop in `fg.primary`, the others in `fg.secondary`.
struct DesktopStopDots: View {
    let face: DesktopDisplays.Button
    var dot: CGFloat = 4

    private static let selected = Color(hex: AppShareDesign.Fg.primary)
    private static var other: Color { Palette.fgSecondary }

    var body: some View {
        Group {
            if let counter = face.counter {
                // As tall as the dots it stands for, so its digits sit where they would and never reach the
                // label above (an 8 pt line of its own overlapped "Desktop 3" in a 58 pt window bar).
                Text(counter)
                    .font(.system(size: dot + 3, weight: .bold).monospacedDigit())
                    .foregroundStyle(Self.selected)
                    .frame(height: dot)
            } else if face.dots > 0 {
                HStack(spacing: dot * 0.75) {
                    ForEach(1...face.dots, id: \.self) { i in
                        Circle()
                            .fill(i == face.lit ? Self.selected : Self.other)
                            .frame(width: dot, height: dot)
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Text size control

/// The Aa control: a bar button that opens into a ruler while the finger is down, the way the
/// camera's zoom button opens into its dial and the Dynamic Island timer scrubs. The thumb stays
/// put at the button's centre and the ruler slides under it: six detents, Off and then 0.5× to 1.5×
/// in 0.25 steps, a tick of haptic at each. The bar fades the buttons next to it while `open` and
/// brings them back on release, when the chosen value is applied once (every change restarts the
/// stream, so nothing is sent mid-drag). A nil scale means the Mac window is not fitted: the leftmost
/// detent, Off, one step below 0.5× (`TextScale`; issue #179). Off is not offered while the virtual
/// display is on, where a nil scale is 1× (`offered`). Only a window is sized by it: while anything
/// else streams it is dimmed, its ruler never opens and VoiceOver hears why (`available`,
/// `TextScale.selectable`; Noah, 2026-10-29).
struct TextScaleControl: View {
    @Binding var scale: Double?
    @Binding var open: Bool
    var width: CGFloat = 66
    var height: CGFloat = 66
    var radius: CGFloat = 16
    /// Finger travel (and ruler spacing) per detent; smaller in the tighter bars so the ruler,
    /// centred on the button, stays inside the screen.
    var pointsPerStep: CGFloat = 44
    /// A fixed height for "Aa", and the space under it, so its value lines up with the labels of
    /// bar buttons whose symbols sit in a box of that height (a phone's row 1); nil: as tall as the
    /// text, 2 pt over the value (every bar that has always had it).
    var iconBox: CGFloat? = nil
    var iconSpacing: CGFloat = 2
    /// Whether the ruler has an Off detent (`TextScale.detents`, `TextScale.offersOff`).
    var offered = true
    /// Whether Aa can be used now (`TextScale.selectable`: only while a window streams). Otherwise
    /// dimmed, no ruler, a VoiceOver swipe changes nothing, and VoiceOver hears
    /// `TextScale.unavailableHint`; its value stays, for the next window.
    var available = true
    /// What VoiceOver hears while Aa cannot be used (the off-console view's own, else `TextScale.unavailableHint`).
    var unavailableHint = TextScale.unavailableHint

    var steps: [Double] { TextScale.detents(offered: offered) }
    /// Padding either side of the visible ruler; two detents show each side of the thumb.
    static let sliderInset: CGFloat = 30
    /// The ruler's frame shows two detents either side of the thumb, whatever the detents: Off's
    /// sixth slides in as the finger nears it. So every bar's ruler keeps the width it had with five,
    /// and a phone's row 1 the room it was laid out for (PhonePortraitLayout's `rulerSpans`).
    static let detentsEachSide = 2
    var sliderWidth: CGFloat { pointsPerStep * CGFloat(2 * Self.detentsEachSide) + Self.sliderInset * 2 }
    /// How much of itself a dimmed Aa shows.
    static let unavailableOpacity = 0.35

    @State private var live: Double = 1.0
    @State private var startValue: Double = 1.0
    /// Where the ruler has the scale now.
    private var position: Double { TextScale.position(of: scale, offered: offered) }
    @State private var startX: CGFloat = 0

    var body: some View {
        VStack(spacing: iconBox == nil ? 2 : iconSpacing) {
            if let iconBox {
                Text("Aa")
                    .font(.system(size: height >= 60 ? 19 : 17, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .frame(height: iconBox)
            } else {
                Text("Aa")
                    .font(.system(size: height >= 60 ? 19 : 17, weight: .semibold))
                    .foregroundStyle(Palette.text)
            }
            Text(TextScale.title(at: position))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.barLabel)
        }
        .opacity(available ? 1 : Self.unavailableOpacity)     // dimmed: Aa sizes a window, and none streams
        .frame(width: width, height: height)
        .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Palette.control))
        .opacity(open ? 0 : 1)
        .overlay {
            // Centred on the button: the thumb is where the finger came down.
            slider
                .opacity(open ? 1 : 0)
                .scaleEffect(open ? 1 : 0.6)
                .allowsHitTesting(false)
        }
        .zIndex(open ? 1 : 0)
        // A ruler asked open while Aa cannot be used (the harness's `-SillScaleOpen` over the Desktop)
        // folds at once; one open when the window stops streaming (closed on the Mac, the Desktop
        // picked from another device) folds without applying (`onChange(of: available)`, and `onEnded`
        // applies nothing while Aa cannot be used).
        .onChange(of: open, initial: true) { _, isOpen in
            guard isOpen else { return }
            if available { live = position } else { open = false }
        }
        .onChange(of: available) { _, now in if !now, open { withAnimation(.easeOut(duration: 0.2)) { open = false } } }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { g in
                    if !open {
                        startValue = position
                        live = startValue
                        startX = g.location.x
                        withAnimation(.spring(duration: 0.22, bounce: 0.15)) { open = true }
                    }
                    // The ruler follows the finger: dragging right raises the value, and the ticks
                    // slide left under the fixed thumb.
                    let dx = g.location.x - startX
                    let snapped = TextScale.snap(startValue + Double(dx / pointsPerStep) * 0.25, offered: offered)
                    if snapped != live {
                        UISelectionFeedbackGenerator().selectionChanged()
                        withAnimation(.easeOut(duration: 0.1)) { live = snapped }
                    }
                }
                .onEnded { _ in
                    // A plain tap on an untouched control changes nothing, and nor does a drag the
                    // stream left a window during.
                    if available, position != live { scale = TextScale.scale(at: live) }
                    withAnimation(.easeOut(duration: 0.2)) { open = false }
                },
            including: available ? .all : .none      // dimmed: a touch opens nothing
        )
        .onDisappear { open = false }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Text size")
        .accessibilityValue(TextScale.spoken(at: position))
        .accessibilityHint(available ? "" : unavailableHint)
        // Always adjustable, so Aa stays one view and one accessibility element when a window starts or
        // stops streaming: VoiceOver keeps its place on it, and the ruler's fold above runs. Dimmed, it
        // is what a disabled slider is ("dimmed, adjustable"): a swipe changes nothing. (Adding the
        // action only while Aa can be used made a new view and element at every change: the review of
        // #181.)
        .accessibilityAdjustableAction { direction in
            guard available else { return }
            switch direction {
            case .increment: scale = TextScale.scale(at: TextScale.step(from: position, up: true, offered: offered))
            case .decrement: scale = TextScale.scale(at: TextScale.step(from: position, up: false, offered: offered))
            @unknown default: break
            }
        }
        .disabled(!available)     // VoiceOver: "dimmed"
    }

    /// The ruler: a track with a tick and a label at each detent that slides so the live value sits
    /// under the fixed thumb; the ends fade out where they run past the frame (two detents each side).
    private var slider: some View {
        let w = sliderWidth
        let step = pointsPerStep
        let midX = w / 2
        let midY = height / 2 + 4
        func x(_ value: Double) -> CGFloat { midX + CGFloat((value - live) / 0.25) * step }
        let steps = self.steps
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Palette.controlOpen)
            ZStack(alignment: .topLeading) {
                Capsule().fill(Palette.control)
                    .frame(width: step * CGFloat(steps.count - 1), height: 3)
                    .offset(x: x(steps[0]), y: midY - 1.5)
                ForEach(steps, id: \.self) { value in
                    Rectangle().fill(Palette.fgSecondary)
                        .frame(width: 2, height: 9)
                        .offset(x: x(value) - 1, y: midY - 4.5)
                    Text(value == TextScale.off ? "Off" : TextScale.number(value))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(value == live ? Palette.text : Palette.textSecondary)
                        .frame(width: step, alignment: .center)
                        .offset(x: x(value) - step / 2, y: midY + 9)
                }
            }
            .frame(width: w, height: height, alignment: .topLeading)   // the mask below is sized to this
            .mask(
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                       .init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            )
            Circle().fill(Palette.fgBrand)
                .frame(width: 22, height: 22)
                .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                .offset(x: midX - 11, y: midY - 11)
            // The live value over the thumb, where the finger does not cover it. In a 50 pt ruler
            // (a phone's row 1, the compact window bar) `midY - 34` put the top of its digits 2 pt
            // outside the clip; it sits where the 58 pt bars put it (1 pt above the frame's top,
            // the digits 2 pt inside), and in the taller bars as it always has.
            Text(TextScale.title(at: live))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.text)
                .frame(width: 60, alignment: .center)
                .offset(x: midX - 30, y: max(midY - 34, -1))
        }
        .frame(width: w, height: height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    /// 0.5, 0.75, 1, 1.25, 1.5: trailing zeros dropped, and "1" rather than "1.0".
    static func label(_ scale: Double) -> String { TextScale.number(scale) }
}

// MARK: - Window thumbnails

/// The live window thumbnails. Defaults are the roomy top bar's numbers; the compact bars are
/// tighter (92×58 gap 14 fade 88%, and 80×50 radius 8 gap 12 with a 22 pt badge on the outer
/// display), so every size travels as a parameter and the thumbnail, its badge and its active halo
/// stay one view in every posture.
struct WindowStrip: View {
    @ObservedObject var client: StreamClient
    var width: CGFloat = 104
    var height: CGFloat = 66
    var radius: CGFloat = 10
    var spacing: CGFloat = 16
    /// Room above and below for the badge (6 pt out) and the active halo (5 pt out), which the
    /// ScrollView would otherwise clip. It is also what makes the strip as tall as its bar.
    var pad: CGFloat = 10
    var fade: Double = 0.86
    var badge: CGFloat = 24
    /// Which thumbnail has its traffic-light submenu open. Owned by the screen root, which draws
    /// the submenu outside this clipped strip.
    @Binding var menuFor: UInt32?

    /// Press and hold a thumbnail for the hold (ThumbnailHold: 0.5 s unless changed in Settings ›
    /// This iPad or iPhone, 0.2 to 3 s; issue #113, it was a fixed 1.5 s): it starts to wiggle and its traffic
    /// lights (close, minimize, full screen) appear in a submenu beside it, the way a held Home Screen
    /// icon offers its menu. Keep holding and move: the submenu goes, the thumbnail lifts and drags
    /// into a new slot. The arrangement is the device's own, persisted per Mac. A tap selects.
    ///
    /// `Sill.thumbnailHold`, read for its changes (the panel's stepper writes it, and this redraws the
    /// strip, whose thumbnails take the new length at once); the length itself through
    /// `ThumbnailHold.seconds(stored:)`, since `-Sill.thumbnailHold 0.3` is a string in UserDefaults.
    @AppStorage(ThumbnailHold.key) private var storedHold = ThumbnailHold.standard
    private var hold: TimeInterval {
        _ = storedHold
        return ThumbnailHold.seconds(stored: UserDefaults.standard.object(forKey: ThumbnailHold.key))
    }
    #if DEBUG
    /// The last length the console was told ("thumbnails: hold 0.5 s"), so a strip that comes and goes
    /// (a rotation, another bar) says it only when it changes.
    @MainActor private static var loggedHold: TimeInterval?
    @MainActor private static func logHold(_ hold: TimeInterval) {
        guard loggedHold != hold else { return }
        loggedHold = hold
        print(ThumbnailHold.consoleLine(hold))
    }
    #endif
    /// What the tour lights of the strip: its thumbnails' band (the strip is as tall as its bar),
    /// with the active halo's 5 pt above and the app badge's 6 pt below.
    static func tourBand(pad: CGFloat) -> EdgeInsets {
        EdgeInsets(top: max(0, pad - 5), leading: 0, bottom: max(0, pad - 6), trailing: 0)
    }
    @State private var lifted: UInt32? = nil
    @State private var liftOffset: CGFloat = 0
    @State private var liftStartIndex = 0

    var body: some View {
        let windows = client.orderedWindows
        let slot = width + spacing
        let hold = self.hold    // read here, in the body, so a change of the setting redraws the strip
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: spacing) {
                ForEach(Array(windows.enumerated()), id: \.element.id) { index, window in
                    WindowThumbnail(window: window,
                                    image: client.thumbnails[window.id],
                                    icon: client.icons[window.bundleID],
                                    isActive: client.active == .window(window.id),
                                    width: width, height: height, radius: radius, badge: badge,
                                    menuOpen: menuFor == window.id,
                                    lifted: lifted == window.id,
                                    onSelect: { client.select(.window(window.id)) },
                                    onCommand: { client.command($0, window: window.id) },
                                    onMove: { step in
                                        client.moveWindow(window.id, to: index + step)
                                        client.persistWindowOrder()
                                    })
                        .overlay {
                            HoldDragOverlay(minimumHold: hold,
                                            onTap: { if menuFor != nil { closeMenu() } else { client.select(.window(window.id)) } },
                                            onHold: { openMenu(for: window.id) },
                                            onMove: { t in holdMoved(window: window, index: index, count: windows.count, slot: slot, translation: t) },
                                            onEnd: { holdEnded(window: window) })
                        }
                        .offset(x: lifted == window.id ? liftOffset : 0)
                        .zIndex(lifted == window.id ? 1 : 0)
                        // The lifted thumbnail follows the finger: its slot change must not animate,
                        // or the layout springs one way while the compensating offset jumps the other.
                        .transaction { if lifted == window.id { $0.animation = nil } }
                }
            }
            .padding(.vertical, pad)
            .padding(.horizontal, 8)
        }
        .coordinateSpace(name: "strip")
        .scrollDisabled(lifted != nil)
        .frame(maxWidth: .infinity)
        .mask(LinearGradient(stops: [.init(color: .black, location: 0),
                                     .init(color: .black, location: fade),
                                     .init(color: .clear, location: 1)],
                             startPoint: .leading, endPoint: .trailing))
        .onChange(of: client.windows) { _, now in
            // A window that closed or minimized takes its menu, and any drag, with it.
            if let id = menuFor, !now.contains(where: { $0.id == id }) { closeMenu() }
            if let id = lifted, !now.contains(where: { $0.id == id }) {
                lifted = nil; liftOffset = 0
                client.persistWindowOrder()
            }
        }
        .onDisappear { lifted = nil; liftOffset = 0 }
        #if DEBUG
        // Harness: `-SillWindowMenu 1` opens the first window's submenu at launch.
        .onAppear {
            Self.logHold(hold)
            if UserDefaults.standard.bool(forKey: "SillWindowMenu"), let first = client.orderedWindows.first { menuFor = first.id }
        }
        .onChange(of: hold) { _, now in Self.logHold(now) }
        #endif
    }

    /// The finger moved while the hold is still down. More than 8 pt lifts the thumbnail and
    /// drags it; the drag reorders live: crossing the middle of a neighbour swaps slots, and the
    /// lifted thumbnail's offset is corrected by the slots it has moved so it stays under the finger.
    private func holdMoved(window: WindowInfo, index: Int, count: Int, slot: CGFloat, translation t: CGSize) {
        if lifted == nil {
            guard abs(t.width) > 8 || abs(t.height) > 8 else { return }
            closeMenu()
            lifted = window.id
            liftStartIndex = index
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
        guard lifted == window.id else { return }
        let shift = Int((t.width / slot).rounded())
        let target = max(0, min(count - 1, liftStartIndex + shift))
        if let current = client.orderedWindows.firstIndex(where: { $0.id == window.id }), current != target {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.spring(duration: 0.3, bounce: 0.15)) { client.moveWindow(window.id, to: target) }
        }
        liftOffset = t.width - CGFloat(target - liftStartIndex) * slot
    }

    /// The finger lifted after a hold: drop the thumbnail (the submenu, if open, stays).
    private func holdEnded(window: WindowInfo) {
        guard lifted == window.id else { return }
        withAnimation(.spring(duration: 0.3, bounce: 0.2)) { lifted = nil; liftOffset = 0 }
        client.persistWindowOrder()
    }

    private func openMenu(for id: UInt32) {
        guard menuFor != id else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        menuFor = id
    }

    private func closeMenu() { menuFor = nil }
}

/// A thumbnail's touch handling, in UIKit: a tap selects; a hold of `minimumHold` opens the
/// submenu and keeps tracking the finger, so moving it afterwards drags. UIKit rather than SwiftUI
/// gestures because a SwiftUI long press sequenced with a drag swallowed plain taps inside the
/// ScrollView (2026-09-23), and UIKit's long press is exactly the Home Screen mechanic: by the time
/// it recognizes, the scroll view's pan has already given up, so the drag is ours.
struct HoldDragOverlay: UIViewRepresentable {
    /// The hold's length (ThumbnailHold): a change reaches the long press already made, so the
    /// thumbnails on screen wait the new length from their next press.
    var minimumHold: TimeInterval
    var onTap: () -> Void
    var onHold: () -> Void
    /// Translation since the hold began, in window coordinates (stable while the view moves).
    var onMove: (CGSize) -> Void
    var onEnd: () -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped))
        let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.held(_:)))
        hold.minimumPressDuration = minimumHold
        hold.allowableMovement = 12        // more than this before the hold fires is a scroll, not a hold
        view.addGestureRecognizer(tap)
        view.addGestureRecognizer(hold)
        context.coordinator.hold = hold
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.parent = self
        // Settings › This iPad (or iPhone) changed the hold: this thumbnail's next press waits the new length.
        if let hold = context.coordinator.hold, hold.minimumPressDuration != minimumHold { hold.minimumPressDuration = minimumHold }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject {
        var parent: HoldDragOverlay
        /// The thumbnail's long press, for `updateUIView` to give it a new length.
        weak var hold: UILongPressGestureRecognizer?
        private var start = CGPoint.zero
        init(_ parent: HoldDragOverlay) { self.parent = parent }

        @objc func tapped() { parent.onTap() }

        @objc func held(_ g: UILongPressGestureRecognizer) {
            let p = g.location(in: g.view?.window)
            switch g.state {
            case .began: start = p; parent.onHold()
            case .changed: parent.onMove(CGSize(width: p.x - start.x, height: p.y - start.y))
            case .ended, .cancelled, .failed: parent.onEnd()
            default: break
            }
        }
    }
}

/// The frame of the thumbnail whose submenu is open, reported up to the screen root.
struct WindowMenuAnchorKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        if let next = nextValue() { value = next }
    }
}

/// macOS's three lights in a floating submenu beside the held thumbnail: below it when the bar
/// is at the top of the screen, above it when the bar is at the bottom (portrait's halves), and
/// always below it on a phone upright, where the strip sits under row 1 and the key row below has
/// room on every phone (above, it would cover row 1 on the shortest). A tap anywhere else
/// dismisses it. Drawn by the screen root, over everything.
struct WindowLightsMenu: View {
    let anchor: Anchor<CGRect>
    let window: WindowInfo
    let command: (WindowCommand.Action) -> Void
    let dismiss: () -> Void
    /// Whether a screen of this size always puts the lights below the thumbnail (the phone's
    /// arrangement); otherwise they go on the side of the screen's middle away from it.
    var alwaysBelow: (CGSize) -> Bool = { _ in false }

    private static let size = CGSize(width: 214, height: 62)
    /// The Duo's hinge (iOS 27.1): the lights keep off its fold.
    @Environment(\.duoEnvironment) private var duoEnvironment

    var body: some View {
        GeometryReader { proxy in
            let frame = proxy[anchor]
            let w = Self.size.width, h = Self.size.height
            // Off the Duo's fold (iOS 27.1): onto a page beside it, below the thumbnail when above it
            // would sit on it; elsewhere as before.
            let at = DuoPosture.lightsMenu(x: min(max(frame.midX, w / 2 + 8), proxy.size.width - w / 2 - 8),
                                           below: alwaysBelow(proxy.size) || frame.midY < proxy.size.height / 2,
                                           thumbnail: frame, size: Self.size, gap: 8, screenWidth: proxy.size.width,
                                           fold: DuoPosture.read(proxy, duoEnvironment).info(in: proxy.size))
            let below = at.below, x = at.x, y = at.y
            ZStack {
                Color.clear.contentShape(Rectangle()).onTapGesture(perform: dismiss)
                HStack(spacing: 6) {
                    light(.close, "xmark", "Close")
                    light(.minimize, "minus", "Minimize")
                    light(.fullScreen, "arrow.up.left.and.arrow.down.right", "Full Screen")
                }
                .padding(.horizontal, 10)
                .frame(width: w, height: h)
                .background(
                    RoundedRectangle(cornerRadius: CGFloat(AppShareDesign.Radius.lg), style: .continuous)
                        .fill(Palette.control)
                        .overlay(RoundedRectangle(cornerRadius: CGFloat(AppShareDesign.Radius.lg), style: .continuous)
                            .strokeBorder(Palette.edgeOnVideo, lineWidth: CGFloat(AppShareDesign.Layout.hairline)))
                        .shadow(color: .black.opacity(0.5), radius: 16, y: 6)
                )
                .position(x: x, y: y)
                .transition(.scale(scale: 0.8, anchor: below ? .top : .bottom).combined(with: .opacity))
            }
            .accessibilityLabel("\(window.appName) window actions")
        }
    }

    private func light(_ action: WindowCommand.Action, _ symbol: String, _ label: String) -> some View {
        Button { command(action) } label: {
            VStack(spacing: 5) {
                ZStack {
                    Circle().fill(Palette.controlOpen).frame(width: 24, height: 24)
                    Image(systemName: symbol)
                        .font(.system(size: 10, weight: .heavy))
                        .foregroundStyle(Palette.text)
                }
                Text(label)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Palette.barLabel)
                    .lineLimit(1)
            }
            .frame(minHeight: AppShareDesign.MinTarget.ios)
            .frame(width: 60)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label) window")
    }
}

private struct WindowThumbnail: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let window: WindowInfo
    let image: UIImage?
    let icon: UIImage?
    let isActive: Bool
    let width: CGFloat
    let height: CGFloat
    let radius: CGFloat
    let badge: CGFloat
    let menuOpen: Bool
    let lifted: Bool
    /// VoiceOver's routes to what the finger does with a tap, the hold submenu and the drag.
    let onSelect: () -> Void
    let onCommand: (WindowCommand.Action) -> Void
    let onMove: (Int) -> Void

    var body: some View {
        // Two stages: one long chain of modifiers here is more than the type checker will take.
        card
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(window.appName) window: \(window.title)" + (isActive ? ", showing now" : ""))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default) { onSelect() }
            .accessibilityAction(named: "Close window") { onCommand(.close) }
            .accessibilityAction(named: "Minimize window") { onCommand(.minimize) }
            .accessibilityAction(named: "Full screen") { onCommand(.fullScreen) }
            .accessibilityAction(named: "Move left") { onMove(-1) }
            .accessibilityAction(named: "Move right") { onMove(1) }
    }

    /// The upstream presentation is also used by the scoped Mirror catalog.
    private var card: some View {
        WindowThumbnailPreview(image: image, icon: icon, appName: window.appName, title: window.title,
                               isActive: isActive, width: width, height: height, radius: radius, badge: badge)
            .rotationEffect(.degrees(menuOpen && !reduceMotion ? 1.8 : 0))
            .offset(y: menuOpen && !reduceMotion ? -1 : 0)
            .animation(reduceMotion ? nil : menuOpen ? .easeInOut(duration: 0.13).repeatForever(autoreverses: true) : .easeOut(duration: 0.15),
                       value: menuOpen)
            .scaleEffect(reduceMotion ? 1 : lifted ? 1.08 : (menuOpen ? 1.04 : 1))
            .shadow(color: .black.opacity(lifted ? 0.45 : 0), radius: 10, y: 4)
            .anchorPreference(key: WindowMenuAnchorKey.self, value: .bounds) { menuOpen ? $0 : nil }
    }

}

/// An app icon, or its first two letters while the host has not sent one.
struct AppIcon: View {
    let image: UIImage?
    let name: String
    let size: CGFloat
    let radius: CGFloat
    let fontSize: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Palette.iconFallback.overlay(
                    Text(String(name.prefix(2)))
                        .font(.system(size: fontSize, weight: .semibold))
                        .foregroundStyle(.white))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

// MARK: - App drawer

private struct OpenApp: Identifiable {
    let bundleID: String
    let name: String
    let windows: [WindowInfo]
    var id: String { bundleID }
}

struct AppDrawer: View {
    @ObservedObject var client: StreamClient
    @Binding var drawerOpen: Bool
    @Binding var searchPending: Bool
    @State private var search = ""
    @FocusState private var searchFocused: Bool

    static func searchesOnOpen(personsKeyboardUp: Bool, client: StreamClient) -> Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "SillDrawer") { return false }
        #endif
        return !personsKeyboardUp && (client.lockWhy == nil || client.lockView)
    }

    var body: some View {
        VStack(spacing: 6) {
            if let why = client.lockWhy, !client.lockView {
                // A locked Mac sends no windows, apps or icons (its LockPolicy, docs/locked-mac-plan.md),
                // and launches nothing: one line where they would be.
                lockedLine(why)
                Spacer(minLength: 0)
            } else {
                // The off-console view (docs/off-console-plan.md): what the picture is, above the open apps; nothing
                // is launched then, so no All apps.
                if client.lockView { viewLine }
                searchField
                ScrollView {
                    VStack(spacing: 6) {
                        if !openApps.isEmpty {
                            header("Open now")
                            ForEach(openApps) { app in
                                DrawerRow(height: 50,
                                          highlighted: app.bundleID == activeBundleID,
                                          title: app.name,
                                          trailing: app.windows.count == 1 ? "1 window" : "\(app.windows.count) windows",
                                          action: { show(app) }) {
                                    AppIcon(image: client.icons[app.bundleID], name: app.name,
                                            size: AppShareDesign.Layout.iconSlot,
                                            radius: AppShareDesign.Layout.controlRadius, fontSize: 11)
                                }
                            }
                        }
                        if openApps.isEmpty, closedApps.isEmpty || client.lockView,
                           !search.trimmingCharacters(in: .whitespaces).isEmpty {
                            noResults
                        }
                        if !closedApps.isEmpty, !client.lockView {
                            header("All apps").padding(.top, 2)
                            ForEach(closedApps) { app in
                                DrawerRow(height: 46, highlighted: false, title: app.name, trailing: nil,
                                          action: { client.launch(bundleID: app.bundleID) }) {
                                    AppIcon(image: client.icons[app.bundleID], name: app.name,
                                            size: AppShareDesign.Layout.iconSlot,
                                            radius: AppShareDesign.Layout.controlRadius, fontSize: 11)
                                }
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .padding(14)
        // An inline panel over the picture: `bg.surface`, `radius.lg`, the on-video outline.
        .background(RoundedRectangle(cornerRadius: CGFloat(AppShareDesign.Radius.lg), style: .continuous)
            .fill(Palette.bar))
        .overlay(RoundedRectangle(cornerRadius: CGFloat(AppShareDesign.Radius.lg), style: .continuous)
            .strokeBorder(Palette.edgeOnVideo, lineWidth: CGFloat(AppShareDesign.Layout.hairline)))
        .shadow(color: .black.opacity(0.65), radius: 30, x: 0, y: 24)
    }

    /// A locked Mac (`StreamClient.lockWhy`): one line in place of the search field and both lists, read
    /// by VoiceOver as it is (the lock symbol is not).
    private func lockedLine(_ why: LockedMac.Why) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: why == .otherUser ? "person.2.fill" : "lock.fill")
                .font(.system(size: 15))
                .foregroundStyle(Palette.fgSecondary)
                .accessibilityHidden(true)
            Text(LockedMac.line(mac: client.macName, why: why))
                .font(.system(size: 15))
                .foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.control))
    }

    /// The off-console view's line, in the locked line's look (person.2.fill), read by VoiceOver as it is.
    private var viewLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "person.2.fill")
                .font(.system(size: 15))
                .foregroundStyle(Palette.fgSecondary)
                .accessibilityHidden(true)
            Text(LockedMac.viewPanelLine)
                .font(.system(size: 15))
                .foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.control))
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 18))
                .foregroundStyle(Palette.fgSecondary)
            TextField("", text: $search,
                      prompt: Text("Search apps on \(client.macName)").foregroundColor(Palette.textTertiary))
                .font(.appShare(.body))
                .foregroundStyle(Palette.text)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .accessibilityLabel("Search apps on this Mac")
                .focused($searchFocused)
        }
        .frame(height: 48)
        .padding(.horizontal, 14)
        .background(RoundedRectangle(cornerRadius: AppShareDesign.Layout.controlRadius, style: .continuous)
            .fill(Palette.control))
        .overlay(PickerSearchOutline(focused: searchFocused))
        .contentShape(RoundedRectangle(cornerRadius: AppShareDesign.Layout.controlRadius, style: .continuous))
        .onTapGesture { searchFocused = true }
        .onAppear {
            consumeSearchPending()
            #if DEBUG
            searchFromLaunchArguments()
            #endif
        }
        .onChange(of: searchPending) { _, pending in if pending { consumeSearchPending() } }
    }

    private func consumeSearchPending() {
        guard searchPending else { return }
        searchPending = false
        DispatchQueue.main.async {
            if drawerOpen, client.sceneInFront, client.lockWhy == nil || client.lockView {
                searchFocused = true
            }
        }
    }

    #if DEBUG
    /// `-SillDrawerSearch <text>` (ContentView's contract): the drawer, once open, searches for that
    /// text with the keyboard up for its field, as a tap and typing would, so a photo shows what the
    /// keyboard leaves in view of the results.
    private func searchFromLaunchArguments() {
        guard let query = UserDefaults.standard.string(forKey: "SillDrawerSearch") else { return }
        search = query
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            searchFocused = true
            print("harness: the drawer's search field has the keyboard, searching for \"\(query)\"")
        }
    }
    #endif

    /// No search results: the small empty state, a gray featured icon beside its visible title and
    /// no button.
    private var noResults: some View {
        VStack(spacing: AppShareDesign.Space.sm) {
            AppShareFeaturedIcon("magnifyingglass", size: .sm)
            Text("No Matching Apps")
                .font(.appShare(.headline))
                .foregroundStyle(Palette.text)
                .accessibilityAddTraits(.isHeader)
            Text("Try another app name.")
                .font(.appShare(.callout))
                .foregroundStyle(Palette.textSecondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, AppShareDesign.Space.xl)
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .font(.appShare(.footnote).weight(.medium))
            .foregroundStyle(Palette.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 10)
            .padding(.horizontal, 10)
            .padding(.bottom, 2)
    }

    // MARK: Contents

    /// Running apps, grouped from the window list and kept in its front-to-back order.
    private var openApps: [OpenApp] {
        var order: [String] = []
        var names: [String: String] = [:]
        var grouped: [String: [WindowInfo]] = [:]
        for window in client.windows {
            if grouped[window.bundleID] == nil {
                order.append(window.bundleID)
                names[window.bundleID] = window.appName
            }
            grouped[window.bundleID, default: []].append(window)
        }
        return order.map { OpenApp(bundleID: $0, name: names[$0] ?? $0, windows: grouped[$0] ?? []) }
            .filter { matches($0.name) }
    }

    private var closedApps: [AppInfo] {
        let running = Set(client.windows.map(\.bundleID))
        return client.apps
            .filter { !running.contains($0.bundleID) && matches($0.name) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var activeBundleID: String? {
        guard case .window(let id) = client.active else { return nil }
        return client.windows.first { $0.id == id }?.bundleID
    }

    private func matches(_ name: String) -> Bool {
        let query = search.trimmingCharacters(in: .whitespaces)
        return query.isEmpty || name.range(of: query, options: .caseInsensitive) != nil
    }

    /// First window of the app, or the next one if this app is already showing.
    private func show(_ app: OpenApp) {
        guard !app.windows.isEmpty else { return }
        var target = app.windows[0]
        if case .window(let id) = client.active,
           let index = app.windows.firstIndex(where: { $0.id == id }) {
            target = app.windows[(index + 1) % app.windows.count]
        }
        client.select(.window(target.id))
        withAnimation(.easeOut(duration: 0.18)) { drawerOpen = false }
    }
}

/// The picker's search field outline (C3): `border.primary` 1 at rest, `border.focus` 2 while typing.
struct PickerSearchOutline: View {
    let focused: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: AppShareDesign.Layout.controlRadius, style: .continuous)
            .strokeBorder(focused ? Palette.focusRing : Color(hex: AppShareDesign.Border.primary),
                          lineWidth: focused ? CGFloat(AppShareDesign.Component.Focus.ring)
                                             : CGFloat(AppShareDesign.Layout.hairline))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension View {
    /// A picker card on the `bg.surface` panel: the surface fill with its `border.primary` outline (C8).
    fileprivate func pickerCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: AppShareDesign.Layout.cardRadius, style: .continuous)
        return background(Palette.bar, in: shape)
            .overlay(shape.strokeBorder(Color(hex: AppShareDesign.Border.primary),
                                        lineWidth: CGFloat(AppShareDesign.Layout.hairline)).allowsHitTesting(false))
    }
}

/// One app row: icon, name, optional trailing count.
struct DrawerRow<Leading: View>: View {
    let height: CGFloat
    let highlighted: Bool
    let title: String
    let trailing: String?
    let action: () -> Void
    let leading: () -> Leading

    init(height: CGFloat, highlighted: Bool, title: String, trailing: String?,
         action: @escaping () -> Void, @ViewBuilder leading: @escaping () -> Leading) {
        self.height = height
        self.highlighted = highlighted
        self.title = title
        self.trailing = trailing
        self.action = action
        self.leading = leading
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: AppShareDesign.Layout.iconGap) {
                leading()
                    .frame(width: AppShareDesign.Layout.iconSlot, height: AppShareDesign.Layout.iconSlot)
                Text(title)
                    .font(.appShare(.headline))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let trailing, !trailing.isEmpty {
                    // A gray badge, whole, on one line, whatever the title's length: the title
                    // truncates instead ("3 windows" holds a space).
                    AppShareBadge(trailing)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 10)
            .frame(height: height)
            .frame(maxWidth: .infinity)
            // The app showing now: the selected row, `bg.brandSubtle`.
            .background(RoundedRectangle(cornerRadius: AppShareDesign.Layout.controlRadius, style: .continuous)
                .fill(highlighted ? Palette.brandSubtle : Color.clear))
            .contentShape(RoundedRectangle(cornerRadius: AppShareDesign.Layout.controlRadius, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Larger Picture's view of what streams

extension PhonePortraitLayout.Streaming {
    /// What the Mac's window list says streams (`StreamClient.active`), as Larger Picture's rule
    /// (`PhonePortraitLayout.largerPicture(switchOn:streaming:)`) reads it.
    init(_ source: StreamSource) {
        switch source {
        case .none: self = .nothing
        case .desktop: self = .desktop
        case .window: self = .window
        }
    }
}

private enum ComposerTarget: Hashable, Identifiable {
    case terminal(StreamSource, Date)
    case field(StreamClient.ScopedFieldTarget)

    var id: Self { self }
}

private struct DraftComposer: View {
    @ObservedObject var client: StreamClient
    let sendText: (String) -> Bool
    var sendKey: ((UInt16, KeyModifiers) -> Void)? = nil
    var fieldTarget: StreamClient.ScopedFieldTarget? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @FocusState private var editing: Bool

    private var terminal: Bool { sendKey != nil }
    private var fieldInsertion: StreamClient.ScopedFieldInsertion? {
        guard let fieldTarget, let attempt = client.scopedFieldInsertion, attempt.target == fieldTarget else { return nil }
        return attempt
    }
    private var fieldInsertionPending: Bool { fieldInsertion.map { $0.outcome == nil } == true }
    private var validDraft: Bool {
        terminal ? TerminalDraft.canSend(draft) : ScopedFieldEdit.isValidText(draft)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(terminal
                         ? "Type or dictate one line. Send Text adds it to the terminal. Return submits it."
                         : "Type or dictate one line. Insert Text adds it to the selected Mac field. To submit, use the shared app’s Send button.")
                        .font(.subheadline)
                        .foregroundStyle(Palette.text)
                    TextEditor(text: $draft)
                        .font(.body)
                        .textInputAutocapitalization(terminal ? .never : .sentences)
                        .autocorrectionDisabled(terminal)
                        .focused($editing)
                        .foregroundStyle(Palette.text)
                        .scrollContentBackground(.hidden)
                        .disabled(fieldInsertionPending)
                        .frame(minHeight: 120)
                        .padding(6)
                        .background(Palette.control, in: RoundedRectangle(cornerRadius: 12))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12)
                                .strokeBorder(editing ? Palette.text : Palette.controlOpen, lineWidth: editing ? 2 : 1)
                                .allowsHitTesting(false)
                        }
                        .accessibilityLabel(terminal ? "Terminal text" : "Text for the Mac field")
                        .privacySensitive()
                    if !draft.isEmpty && !validDraft {
                        Text("Use one line of text, up to 8 KB.")
                            .font(.footnote)
                            .foregroundStyle(Palette.text)
                    }
                    if let sendKey {
                        ViewThatFits {
                            HStack { textButton; returnButton }
                            VStack(alignment: .leading) { textButton; returnButton }
                        }
                        ScrollView(.horizontal) {
                            HStack(spacing: 12) {
                                keyButton("Escape", symbol: "escape", usage: HIDKey.escape)
                                keyButton("Left arrow", symbol: "arrow.left", usage: HIDKey.leftArrow)
                                keyButton("Down arrow", symbol: "arrow.down", usage: HIDKey.downArrow)
                                keyButton("Up arrow", symbol: "arrow.up", usage: HIDKey.upArrow)
                                keyButton("Right arrow", symbol: "arrow.right", usage: HIDKey.rightArrow)
                            }
                        }
                        Button("Send Control-C") {
                            if let c = HIDKey.usage(for: "c") { sendKey(c, .control) }
                        }
                    } else {
                        textButton
                        if let outcome = fieldInsertion?.outcome {
                            Text(StreamScreen.fieldMessage(outcome))
                                .font(.callout)
                                .foregroundStyle(Palette.text)
                        }
                    }
                }
                .padding(24)
            }
            .background(Color.black)
            .navigationTitle(terminal ? "Terminal input" : "Mac text field")
            .toolbarBackground(Palette.bar, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .tint(Palette.accent)
        .presentationBackground(Color.black)
        .accessibilityAction(.escape) { dismiss() }
        .onAppear { editing = true }
    }

    private var textButton: some View {
        Button(terminal ? "Send Text" : fieldInsertionPending ? "Inserting…" : "Insert Text") {
            guard sendText(draft) else { return }
            if terminal { draft = "" } else { editing = false }
        }
        .buttonStyle(.borderedProminent)
        .tint(Palette.controlOpen)
        .foregroundStyle(Palette.text)
        .disabled(!validDraft || fieldInsertion != nil)
    }

    private var returnButton: some View {
        Button("Send Return") { sendKey?(HIDKey.returnOrEnter, []) }
            .buttonStyle(.bordered)
            .disabled(!draft.isEmpty)
    }

    private func keyButton(_ name: String, symbol: String, usage: UInt16) -> some View {
        Button { sendKey?(usage, []) } label: {
            Label(name, systemImage: symbol)
                .labelStyle(.iconOnly)
                .frame(minWidth: AppShareDesign.MinTarget.ios, minHeight: AppShareDesign.MinTarget.ios)
                .contentShape(Rectangle())
        }
        .buttonStyle(.bordered)
        .accessibilityLabel(name)
    }
}

/// Compact terminal key bar docked directly above the iPad keyboard for iTerm2 sessions,
/// so the live terminal remains fully visible while typing.
private struct ScopedTerminalKeyBar: View {
    let sendKey: (UInt16, KeyModifiers) -> Void
    let hideKeyboard: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: CGFloat(AppShareDesign.Space.xs)) {
                keys
                Spacer(minLength: 0)
                hide
            }
                .padding(.horizontal, CGFloat(AppShareDesign.Space.md))
            HStack(spacing: 0) {
                keys
                Spacer(minLength: 0)
                hide
            }
            HStack(spacing: 0) {
                ScrollView(.horizontal) { keys }
                    .scrollIndicators(.hidden)
                hide
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: StreamFit.terminalKeyBar)
        .background(Color.black)
        .overlay(alignment: .top) { WorkspacePalette.rowSeparator }
    }

    private var hide: some View {
        iconKey("Hide keyboard", symbol: "keyboard.chevron.compact.down", action: hideKeyboard)
    }

    private var keys: some View {
        HStack(spacing: CGFloat(AppShareDesign.Space.xs)) {
            textKey("Esc") { sendKey(HIDKey.escape, []) }
            textKey("Tab") { sendKey(HIDKey.tab, []) }
            textKey("Ctrl-C") {
                if let c = HIDKey.usage(for: "c") { sendKey(c, .control) }
            }
            iconKey("Left arrow", symbol: "arrow.left") { sendKey(HIDKey.leftArrow, []) }
            iconKey("Down arrow", symbol: "arrow.down") { sendKey(HIDKey.downArrow, []) }
            iconKey("Up arrow", symbol: "arrow.up") { sendKey(HIDKey.upArrow, []) }
            iconKey("Right arrow", symbol: "arrow.right") { sendKey(HIDKey.rightArrow, []) }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func textKey(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(WorkspacePalette.text)
                .padding(.horizontal, CGFloat(AppShareDesign.Space.xs))
                .frame(minWidth: CGFloat(AppShareDesign.MinTarget.ios), minHeight: CGFloat(AppShareDesign.MinTarget.ios))
                .background(WorkspacePalette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func iconKey(_ name: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WorkspacePalette.text)
                .frame(width: CGFloat(AppShareDesign.MinTarget.ios), height: CGFloat(AppShareDesign.MinTarget.ios))
                .background(WorkspacePalette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }
}

// MARK: - Popped out into Picture in Picture

/// What the picture's place shows while the picture is in iOS's Picture in Picture window (S11): a small
/// empty state (C11) on `bg.canvas`, the pip glyph as a gray featured icon, "Playing in picture", and a
/// secondary Return that brings the picture back here. Nothing while the picture is in its place.
struct PictureInPicturePlaceholder: View {
    @ObservedObject var pictureInPicture: PictureInPicture

    var body: some View {
        if pictureInPicture.inWindow {
            VStack(spacing: 0) {
                AppShareFeaturedIcon("pip", size: .md)
                    .padding(.bottom, AppShareDesign.Space.lg)
                Text("Playing in picture")
                    .font(.appShare(.headline))
                    .foregroundStyle(Color(hex: AppShareDesign.Text.primary))
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, AppShareDesign.Space.xl)
                Button("Return") {
                    pictureInPicture.end(.backInFront, why: "the placeholder's Return")
                }
                .buttonStyle(AppShareButtonStyle(.secondary))
            }
            .frame(maxWidth: AppShareDesign.Component.EmptyState.maxWidth)
            .padding(AppShareDesign.Space.lg)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(hex: AppShareDesign.Bg.canvas))
        }
    }
}
