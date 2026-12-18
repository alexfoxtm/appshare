import Foundation
import AppKit
import ApplicationServices
import ScreenCaptureKit
import StreamProtocol

/// `--virtual-display`: the one owner of the virtual display and of the window moved onto it.
///
/// Why: ScreenCaptureKit only delivers frames when a window repaints, and macOS stops repainting
/// a window that is fully covered, so a streamed window buried on the Mac froze on the device. A
/// window alone on its own display is never covered. The stage creates that display (private
/// `CGVirtualDisplay`, see VirtualDisplay.swift), moves the picked window onto it with
/// Accessibility (no activation: AX position/size writes do not raise or focus anything), and
/// hands the coordinator a display filter plus the crop rectangle of the window on it. On
/// deselect, switch, last client leaving, loss of the display or exit it puts the window back
/// exactly where it was and removes the display.
///
/// Geometry: the display is not sized to the client's panel but to an *envelope* — a square whose
/// side is the panel's longer edge ÷ 0.5 (the smallest Aa scale), 800 points at least (an iPhone's
/// 754 came up at 1x: VirtualDisplaySize), plus the menu bar — and reused as long as the wanted
/// window fits, so a rotation or an Aa step only re-places the window and
/// restarts the pipeline; no display is recreated and nothing flashes on the Mac. The encoded
/// frame is always exactly the window's rectangle (`sourceRect`), so the envelope is invisible on
/// the device. To get the task's literal "display sized to the panel", make `envelope` return
/// `windowSize`. Aa "Off" is treated as 1.0 here: the window is off the user's screen and goes
/// back on deselect, and 1.0 is the only scale that maps device points 1:1 to Mac points.
///
/// Threading: main actor throughout, like the coordinator. The teardown calls are synchronous with
/// no awaits, so the signal handler can run them at any main-actor suspension point.
@MainActor
final class VirtualStage {
    /// What the coordinator needs to start the pipeline on the staged window.
    struct Prepared {
        let filter: SCContentFilter
        /// The window's rectangle in the display's own points (origin at its top-left).
        let sourceRect: CGRect
        let describe: String
        /// Encode at this size (points × capture scale) instead of the crop's: full screen's band
        /// is the whole display wide, twice what the panel can show.
        var outputSize: CGSize? = nil
        var exactWindowList = false
    }

    /// Every way staging can fail. Each is a reason to stream the real window as before.
    enum Failure: Error, CustomStringConvertible {
        case disabled(String)
        case accessibilityOff
        case screenRecordingOff
        case axWindowNotFound
        case displayCreate(Error)
        case neverOnline
        case notListedBySCK
        case moveRefused(AXError)
        case notOnDisplay(CGRect)
        case windowMissing
        case captureContentUnavailable
        case captureTargetLost
        /// Stop or a revoked grant arrived while the display was coming up. Not a creation failure.
        case superseded
        /// This Mac read locked as the display was about to be made (LockPolicy: no virtual display while
        /// locked). Never counted as a creation failure; the coordinator streams nothing of the window.
        case locked
        /// View Only, or fit turned off, and the window does not fit the stage intact. It is not resized.
        case unableToFit

        var description: String {
            switch self {
            case .locked: return "locked (this Mac is locked: no virtual display is made)"
            case .disabled(let why): return "virtual display disabled: \(why)"
            case .accessibilityOff: return "accessibilityOff (Accessibility permission is needed to move the window)"
            case .screenRecordingOff: return "screenRecordingOff (Screen Recording is needed to capture the display; without it ScreenCaptureKit also hangs while a virtual display exists)"
            case .axWindowNotFound: return "axWindowNotFound (no Accessibility window matches the picked one)"
            case .displayCreate(let e): return "displayCreate: \(e)"
            case .neverOnline: return "neverOnline (the virtual display never came up)"
            case .notListedBySCK: return "notListedBySCK (ScreenCaptureKit never listed the virtual display)"
            case .moveRefused(let e): return "moveRefused (\(WindowSizer.axErrorName(e)))"
            case .notOnDisplay(let r): return String(format: "notOnDisplay (the window stayed at %.0f,%.0f %.0f×%.0f; fullscreen Space or clamped origin?)", r.minX, r.minY, r.width, r.height)
            case .windowMissing: return "windowMissing (the window vanished while being staged)"
            case .captureContentUnavailable: return "captureContentUnavailable (could not read the staged app's capture windows)"
            case .captureTargetLost: return "captureTargetLost (the original staged window could not be confirmed)"
            case .superseded: return "superseded (the share ended while the display was coming up)"
            case .unableToFit: return "unableToFit (the window was not resized to fit the stage)"
            }
        }

        /// A few words for the app's menu, after "real window (virtual display: …)".
        var summary: String {
            switch self {
            case .disabled(let why): return why
            case .accessibilityOff: return "needs Accessibility"
            case .screenRecordingOff: return "needs Screen Recording"
            case .axWindowNotFound: return "the window wasn’t found through Accessibility"
            case .displayCreate: return "the display couldn’t be created"
            case .neverOnline: return "the display never came up"
            case .notListedBySCK: return "ScreenCaptureKit didn’t list the display"
            case .moveRefused: return "the app refused the move"
            case .notOnDisplay: return "the window didn’t move"
            case .windowMissing: return "the window went away"
            case .captureContentUnavailable: return "the capture windows could not be read"
            case .captureTargetLost: return "the original staged window is unavailable"
            case .superseded: return "sharing stopped"
            case .locked: return "this Mac is locked"
            case .unableToFit: return "The shared window doesn’t fit the stage, and it was left at its own size."
            }
        }
    }

    // MARK: State

    private(set) var display: VirtualDisplay?
    private(set) var scDisplay: SCDisplay?
    private(set) var placement: WindowSizer.Placement?
    /// The size the window actually took on the display, and the size that was asked for.
    private(set) var placedSize: CGSize?
    private var askedSize: CGSize?
    /// The rectangle that size was asked as (global points): fitted into the display's usable
    /// area, which the Dock changes while the request stays the same. See `prepare` step (6).
    private var askedDest: CGRect?
    /// The staged window is in a full-screen Space on the display (a video made full screen): it
    /// fills the display and refuses moves and sizes, so the display is captured as it is.
    private(set) var fullScreen = false
    /// Whether the staged window covers the whole display, menu-bar strip included (a normal window
    /// filling the area below the menu bar covers 98 % of a display and must not count).
    var windowCoversDisplay: Bool {
        guard let d = display, let p = placement, let live = WindowSizer.liveBounds(of: p.windowID) else { return false }
        return Self.coversDisplay(live, bounds: CGDisplayBounds(d.displayID))
    }

    private static func coversDisplay(_ live: CGRect, bounds: CGRect) -> Bool {
        live.minY <= bounds.minY + 1 && Self.fraction(of: bounds, inside: live) >= 0.98
    }

    /// Whether the staged window is still in its full-screen Space: AppKit's word first (the frame
    /// it reports mid-transition sits a little short of the display), else 90 % coverage.
    var windowStillFullScreen: Bool {
        guard let p = placement else { return false }
        if WindowSizer.isFullScreen(p.element) { return true }
        guard let d = display, let live = WindowSizer.liveBounds(of: p.windowID) else { return false }
        return Self.fraction(of: CGDisplayBounds(d.displayID), inside: live) >= 0.9
    }

    /// The window's rectangle in display-local points, trimmed to even output pixels.
    private(set) var captureRect: CGRect = .zero
    /// Height of the menu bar macOS draws on the virtual display. A guess until measured from
    /// NSScreen after the first display comes up, then cached for the process.
    private var menuInset: CGFloat = 24
    private var insetMeasured = false
    /// Set when staging must not be attempted again this run (API missing, repeated failures).
    var disabledReason: String?
    private var creationFailures = 0

    struct StageOwner: Equatable {
        let pid: pid_t
        let bundleID: String
        let launch: WindowOwnerLaunch

        func matches(_ window: SCWindow) -> Bool {
            guard let app = window.owningApplication else { return false }
            return app.processID == pid && app.bundleIdentifier == bundleID && isRunning
        }

        var isRunning: Bool {
            guard let app = NSRunningApplication(processIdentifier: pid),
                  app.bundleIdentifier.map({ $0 == bundleID }) ?? true else { return false }
            return launch.matches(app)
        }

        func ownsLiveWindow(_ window: SCWindow) -> Bool {
            Self.livePID(of: window.windowID) == pid && matches(window)
        }

        fileprivate static func livePID(of id: CGWindowID) -> pid_t? {
            let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]]
            return windows?.first { ($0[kCGWindowNumber as String] as? CGWindowID) == id }?[kCGWindowOwnerPID as String] as? pid_t
        }
    }

    private var ordinaryPlacementOwner: StageOwner?
    private var ordinaryCapture: (filter: StageCaptureWindows, startedAt: ContinuousClock.Instant,
                                  acquisition: HeldDisplay, placement: WindowSizer.Placement,
                                  owner: StageOwner, displayBounds: CGRect)?

    /// Host-local Try Again after interrupted creates or the system removing the display.
    /// A missing private API stays missing. This does not record a viewer grant.
    func allowCreateAgain() {
        creationFailures = 0
        guard let why = disabledReason else { return }
        if why.hasPrefix("creating the display failed") || why.hasPrefix("the system removed") {
            disabledReason = nil
        }
    }
    /// Bumped per display created, so a late termination callback for an old display is ignored.
    private var generation = 0
    /// Where the Mac cursor was before the host first drove it onto the virtual display.
    private var cursorBefore: CGPoint?
    /// The window `releaseWindow` last sent home. The window list shows an AX move only once the
    /// app has committed it, a few to tens of ms after the AX writes return, while the AX frame
    /// reads home at once. The eviction scan right after a switch saw the window still listed on
    /// the display, found no AX window at that frame and warned about a window already on its way
    /// home (System Settings, twice, 2026-09-23), so `evictForeignWindows` asks this element instead.
    private var lastReleased: (windowID: CGWindowID, element: AXUIElement)?
    /// The window `releaseWindow` last sent home, and the display it left: `releaseHome` removes that display only once the
    /// window server shows the window off it (StageRelease), so macOS never moves it to the main display as the display goes.
    private var homeward: (placement: WindowSizer.Placement, from: CGDirectDisplayID?)?
    /// The window server tore the display down on its own (sleep, display arbitration). Main actor.
    /// Called with the display still in hand, before any Accessibility restore.
    var onLosing: ((VirtualDisplay, Int) -> Void)?
    var onLost: (@MainActor (Bool) -> Void)?
    /// Called just before the stage warps the cursor home (`releaseWindow`): that motion is Sill's,
    /// not the Mac's user taking over the pointer (PointerWatch.sillMoved). Before the warp, never
    /// after, for the reason InputInjector's `watch` gives. Main actor.
    var onWarp: (() -> Void)?
    /// The coordinator's lock (LockPolicy, docs/locked-mac-plan.md): no display is made while it says
    /// locked (`Failure.locked`), and the cursor is never warped while `mayWarp` says no (off console the
    /// cursor is the console's, another user's). Unset: as ever.
    var mayMakeDisplay: (() -> Bool)?
    var mayWarp: (() -> Bool)?

    let sizer: WindowSizer
    let catalog: WindowCatalog

    /// Fixed identity, so System Settings › Displays keeps one remembered "Sill" entry across runs
    /// (the probe used serial 0xF00D and does not collide).
    static let vendorID: UInt32 = 0x5111, productID: UInt32 = 0x0001, serialNum: UInt32 = 1

    init(sizer: WindowSizer, catalog: WindowCatalog) {
        self.sizer = sizer
        self.catalog = catalog
    }

    var isStaged: Bool { display != nil && placement != nil }
    /// A display exists even when no window has been recorded on it yet.
    var hasDisplay: Bool { display != nil }
    /// The generation of the display created last. Cleanup matches it, including while placement is nil.
    var displayGeneration: Int { generation }
    /// The prepare that currently owns the display. A reused object keeps its generation and changes this.
    var acquisitionToken: UUID { stageToken }

    /// Stop, and a withdrawal, take the right to release before they wait. The prepare's token no longer
    /// matches, so its wake from settling cannot destroy the display. One holder at a time: Stop taking it
    /// after a withdrawal ends that withdrawal's wait without a removal.
    func takeReleaseOwnership() -> UUID {
        stageToken = UUID()
        return stageToken
    }
    /// The display and generation one `ensureDisplay` call acquired, with the prepare token current when it did.
    private struct HeldDisplay {
        var display: VirtualDisplay
        var generation: Int
        var token: UUID
    }
    /// Rotated at the start of each prepare so a caller that resumes after a successor does not clean the successor's display.
    private var stageToken = UUID()
    /// The display object bound immediately before `onHeadlessDisplay`. Not `display`, which a successor may replace.
    var headlessBound: VirtualDisplay?
    /// Set for a headless prepare. Called when a display object is bound, before the online wait.
    var onHeadlessDisplay: ((Int) -> Void)?
    /// Actual `CGVirtualDisplay` creation only. Accessibility refusals do not call it.
    var onActualCreate: ((HeadlessWindowPolicy.CreateEvent) -> Void)?

    /// True when `windowID` is the staged window and `size` is what was last asked for it (±2 pt),
    /// so a repeated viewport needs no restart. Compared against the asked size, not the size the
    /// app took: an app that enforces a minimum would otherwise restart on every re-sent viewport.
    func matches(windowID: CGWindowID, size: CGSize) -> Bool {
        guard let p = placement, p.windowID == windowID, let d = display, d.isAlive, let asked = askedSize else { return false }
        return abs(asked.width - size.width) <= 2 && abs(asked.height - size.height) <= 2
    }

    /// The captured rectangle in global screen coordinates: what the device's touch fractions map
    /// onto. Nil when nothing is staged.
    var captureRectOnScreen: CGRect? {
        guard isStaged, let d = display, captureRect != .zero else { return nil }
        let b = CGDisplayBounds(d.displayID)
        return captureRect.offsetBy(dx: b.minX, dy: b.minY)
    }

    /// The staged window's current rectangle on the display, in display-local points. Nil when
    /// nothing is staged or the window is gone.
    func liveCaptureRect() -> CGRect? {
        guard let p = placement, let d = display, d.isAlive, let live = WindowSizer.liveBounds(of: p.windowID) else { return nil }
        let db = CGDisplayBounds(d.displayID)
        let i = live.intersection(db)
        guard !i.isNull, i.width > 0, i.height > 0 else { return nil }
        return i.offsetBy(dx: -db.minX, dy: -db.minY)
    }

    /// The user dragged the staged window off the virtual display (Mission Control, a Space
    /// change): less than 90 % of it is on the display. False when the window is gone.
    var windowLeftDisplay: Bool {
        guard let p = placement, let d = display, d.isAlive, let live = WindowSizer.liveBounds(of: p.windowID) else { return false }
        return Self.fraction(of: live, inside: CGDisplayBounds(d.displayID)) < 0.9
    }

    // MARK: Geometry (pure; the numbers in CLAUDE.md come from these)

    /// The size the window should have on the virtual display, in Mac points: the client's panel
    /// divided by its text scale (Aa Off or a bad scale count as 1.0), each side held to 1…65536, the
    /// most a host takes, so a full-screen window's crop keeps the panel's shape (VirtualDisplaySize,
    /// pure, where the rule and its reasons are), or the window's own size when no viewport has
    /// arrived yet. The placement fits it to the display (`dest` in `prepare`).
    static func windowSize(for v: Viewport?, own: CGSize) -> CGSize {
        VirtualDisplaySize.windowSize(panel: v.map { CGSize(width: $0.width, height: $0.height) },
                                      scale: v?.scale.map { CGFloat($0) }, own: own)
    }

    /// The display size (without the menu bar) that fits this panel at every Aa scale and in both
    /// orientations: a square of the longer edge ÷ 0.5 (the slider's smallest step), every side 800
    /// to 4096 points (VirtualDisplaySize, pure, where the rule and its reasons are). No viewport →
    /// the window's own size, held the same way.
    static func envelope(for v: Viewport?, windowSize: CGSize) -> CGSize {
        VirtualDisplaySize.envelope(panel: v.map { CGSize(width: $0.width, height: $0.height) }, windowSize: windowSize)
    }

    /// The NSScreen for a display ID, as the area below its menu bar in CG (top-left) coordinates.
    /// Nil until AppKit has noticed the display (it learns about it through the run loop).
    static func usableArea(of id: CGDirectDisplayID) -> CGRect? {
        guard let screen = screen(for: id), let primaryHeight = NSScreen.screens.first?.frame.height else { return nil }
        let v = screen.visibleFrame
        return CGRect(x: v.minX, y: primaryHeight - v.maxY, width: v.width, height: v.height)
    }

    static func screen(for id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == id }
    }

    /// The largest rectangle of the panel's aspect centred in a full-screen display: where an app
    /// letterboxes a video, and what the device shows edge to edge.
    static func fullScreenCrop(in size: CGSize, panel: CGSize) -> CGRect {
        guard panel.width > 0, panel.height > 0, size.width > 0, size.height > 0 else { return CGRect(origin: .zero, size: size) }
        let aspect = panel.width / panel.height
        if size.width / aspect <= size.height {
            let h = size.width / aspect
            return CGRect(x: 0, y: ((size.height - h) / 2).rounded(.down), width: size.width, height: h)
        } else {
            let w = size.height * aspect
            return CGRect(x: ((size.width - w) / 2).rounded(.down), y: 0, width: w, height: size.height)
        }
    }

    /// How much of `rect` lies inside `area`, 0…1.
    static func fraction(of rect: CGRect, inside area: CGRect) -> CGFloat {
        let i = rect.intersection(area)
        guard !i.isNull, rect.width > 0, rect.height > 0 else { return 0 }
        return (i.width * i.height) / (rect.width * rect.height)
    }

    private static func close(_ a: CGRect, _ b: CGRect, within t: CGFloat = 2) -> Bool {
        abs(a.minX - b.minX) <= t && abs(a.minY - b.minY) <= t && abs(a.width - b.width) <= t && abs(a.height - b.height) <= t
    }

    private static func sameSize(_ a: CGSize, _ b: CGSize, within t: CGFloat = 2) -> Bool {
        abs(a.width - b.width) <= t && abs(a.height - b.height) <= t
    }

    private static func fmt(_ r: CGRect) -> String {
        String(format: "(%.0f,%.0f,%.0f×%.0f)", r.minX, r.minY, r.width, r.height)
    }

    private static func ms(since t: Date) -> Int { Int(Date().timeIntervalSince(t) * 1000) }

    // MARK: Staging

    func ordinaryOwner(of window: SCWindow) throws -> StageOwner {
        guard let listed = window.owningApplication else { throw Failure.captureContentUnavailable }
        let pid = listed.processID
        guard pid > 0, pid != WindowCatalog.ownPID,
              StageOwner.livePID(of: window.windowID).map({ $0 == pid }) ?? true else { throw Failure.captureTargetLost }
        if placement?.windowID == window.windowID, let owner = ordinaryPlacementOwner {
            guard owner.matches(window) else { throw Failure.captureTargetLost }
            return owner
        }
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
              app.bundleIdentifier.map({ $0 == listed.bundleIdentifier }) ?? true else { throw Failure.captureTargetLost }
        guard let launch = WindowOwnerLaunch(app: app) else {
            throw app.isTerminated ? Failure.captureTargetLost : Failure.captureContentUnavailable
        }
        return StageOwner(pid: pid, bundleID: listed.bundleIdentifier, launch: launch)
    }

    private static func captureApplication(_ application: SCRunningApplication) -> StageCaptureWindows.Application {
        .init(pid: application.processID, bundleID: application.bundleIdentifier)
    }

    private func captureApplications(for owner: StageCaptureWindows.Application,
                                     in content: SCShareableContent?) -> [StageCaptureWindows.Application] {
        // LaunchServices also sees a duplicate whose windows are all off screen.
        let running = owner.bundleID.isEmpty ? [] : NSRunningApplication.runningApplications(withBundleIdentifier: owner.bundleID)
        return (content?.applications ?? []).map(Self.captureApplication) + running.lazy.filter { !$0.isTerminated }.map {
            StageCaptureWindows.Application(pid: $0.processIdentifier, bundleID: owner.bundleID)
        }
    }

    func requiresExactOrdinaryTab() -> Bool {
        ordinaryPlacementOwner.map(requiresExactOrdinaryPlacement) ?? false
    }

    func requiresExactOrdinaryPlacement(_ owner: StageOwner) -> Bool {
        requiresExactOrdinaryPlacement(.init(pid: owner.pid, bundleID: owner.bundleID))
    }

    func requiresExactOrdinaryPlacement(_ window: SCWindow) -> Bool {
        window.owningApplication.map { requiresExactOrdinaryPlacement(Self.captureApplication($0)) } ?? false
    }

    private func requiresExactOrdinaryPlacement(_ app: StageCaptureWindows.Application) -> Bool {
        let content = catalog.stageCaptureLook?.content
        let listedOwners = (content?.windows ?? []).compactMap { $0.owningApplication.map(Self.captureApplication) }
        return StageCaptureWindows.hasDuplicate(owner: app, applications: captureApplications(for: app, in: content) + listedOwners)
    }

    private func captureWindows(for placement: WindowSizer.Placement,
                                application: SCRunningApplication, in content: SCShareableContent?,
                                stageBounds: CGRect) -> (filter: StageCaptureWindows, independent: [CGWindowID: AXUIElement]) {
        let owner = Self.captureApplication(application)
        let applications = captureApplications(for: owner, in: content)
        let windows: [StageCaptureWindows.Window] = (content?.windows ?? []).compactMap { window in
            window.owningApplication.map {
                .init(id: window.windowID, owner: Self.captureApplication($0),
                      onStage: window.isOnScreen && window.frame.intersects(stageBounds))
            }
        }
        var independent: [CGWindowID: AXUIElement] = [:]
        let filter = StageCaptureWindows(selectedID: placement.windowID, owner: owner, applications: applications,
                                         windows: windows, returningHome: lastReleased?.windowID) { candidates in
            let relationships = WindowSizer.stageWindowRelationships(to: placement, candidates: candidates, stageBounds: stageBounds)
            independent = relationships.independent
            return relationships.attached
        }
        return (filter, independent)
    }

    /// A successful look newer than preparation may change the running allowlist.
    func ordinaryCaptureRefresh(windowID: CGWindowID) -> StreamSource? {
        guard let current = ordinaryCapture, let owner = ordinaryPlacementOwner,
              let placement, placement.windowID == windowID, let d = display, d.isAlive else { return nil }
        guard owner.isRunning else { return StreamSource.none }
        guard let look = catalog.stageCaptureLook, look.startedAt > current.startedAt,
              let selected = look.content.windows.first(where: { $0.windowID == windowID }),
              let app = selected.owningApplication else { return nil }
        guard owner.matches(selected) else { return StreamSource.none }
        if case .windows = current.filter, !selected.isOnScreen { return nil }
        let bounds = CGDisplayBounds(d.displayID)
        let plan = captureWindows(for: placement, application: app, in: look.content, stageBounds: bounds)
        guard plan.filter == current.filter else { return .window(windowID) }
        if case .windows = plan.filter {
            evictForeignWindows(retention: plan.filter, independent: plan.independent,
                                sameOwnerOnly: true)
        }
        return nil
    }

    private func ordinaryFilter(windowID: CGWindowID, owner: StageOwner, on d: VirtualDisplay,
                                stillWanted: () -> Bool) async throws -> (filter: SCContentFilter, exactWindowList: Bool) {
        let token = stageToken
        var deadline = ContinuousClock.now + .seconds(3)
        func checkStage() throws -> SCDisplay {
            guard stillWanted(), !Task.isCancelled, stageToken == token else { throw Failure.superseded }
            if display == nil { throw Failure.notListedBySCK }
            guard display === d, placement?.windowID == windowID else { throw Failure.superseded }
            guard d.isAlive, let scDisplay, scDisplay.displayID == d.displayID else { throw Failure.notListedBySCK }
            guard owner.isRunning else { throw Failure.captureTargetLost }
            return scDisplay
        }
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(500)) }
            _ = try checkStage()
            let startedAt = ContinuousClock.now
            let remaining = CatalogLook.seconds(startedAt.duration(to: deadline))
            guard remaining > 0 else { throw Failure.captureContentUnavailable }
            let content = await WindowCatalog.shareableContent(excludingDesktopWindows: false, onScreenWindowsOnly: false,
                                                               timeout: remaining)
            let scDisplay = try checkStage()
            guard let content else { throw Failure.captureContentUnavailable }
            let livePID = StageOwner.livePID(of: windowID)
            if let livePID, livePID != owner.pid { throw Failure.captureTargetLost }
            if var placement, let selected = content.windows.first(where: { $0.windowID == windowID }),
               let app = selected.owningApplication {
                guard owner.matches(selected) else { throw Failure.captureTargetLost }
                let bounds = CGDisplayBounds(d.displayID)
                let plan = captureWindows(for: placement, application: app, in: content, stageBounds: bounds).filter
                if case .windows = plan, !placement.exactIdentity {
                    // A second instance can have arrived since this window was first staged.
                    guard let frame = WindowSizer.liveBounds(of: windowID),
                          let element = WindowSizer.scopedElement(windowID: windowID, pid: owner.pid, title: nil, bounds: frame),
                          CFEqual(element, placement.element) else { throw Failure.axWindowNotFound }
                    placement.exactIdentity = true
                    self.placement = placement
                }
                ordinaryCapture = (plan, startedAt, HeldDisplay(display: d, generation: generation, token: token),
                                   placement, owner, bounds)
                switch plan {
                case .application:
                    return (SCContentFilter(display: scDisplay, including: [app], exceptingWindows: []), false)
                case .windows(let ids):
                    let windows = content.windows.filter { ids.contains($0.windowID) && $0.owningApplication?.processID == owner.pid }
                    return (SCContentFilter(display: scDisplay, including: windows), true)
                }
            }
            // A completed lookup can miss the window while macOS switches Spaces or native tabs.
            // Give retries their own short budget even if the first look took most of its timeout.
            if attempt == 0 { deadline = ContinuousClock.now + .milliseconds(1500) }
            if attempt == 2, livePID == nil { throw Failure.captureTargetLost }
        }
        throw Failure.captureContentUnavailable
    }

    /// Puts `window` on the virtual display at `wanted` points (creating or growing the display to
    /// `envelope` if needed) and returns the filter and crop to capture it with. Fails fast before
    /// touching anything if Accessibility is off or the window cannot be matched; every later
    /// failure undoes what it did (window restored, a display that never worked destroyed) so the
    /// coordinator can fall back to plain window capture.
    /// `refreshHz` is the stream's rate: the display is made at it (a 120 Hz display for a
    /// ProMotion device), and recreated when it changes. `home`: the way home for a window the
    /// coordinator had sized in regular mode (the virtual display turned on while it streamed), the
    /// frame it would have gone back to (WindowRestore), not the size the device gave it; nil takes
    /// the window's frame as it is found. Only a window not already staged takes it.
    func prepare(window: SCWindow, wanted: CGSize, envelope: CGSize, captureScale: CGFloat, refreshHz: Int = 60,
                 home: CGRect? = nil, ordinaryOwner: StageOwner? = nil,
                 ordinaryFitPlacement: WindowSizer.Placement? = nil, refreshingStageCapture: Bool = false,
                 exactWindow: Bool = false, fit: Bool = true,
                 liveApprovedBounds: (() -> CGRect?)? = nil,
                 stillWanted: () -> Bool = { true },
                 screenRecordingAllowed: Bool = CGPreflightScreenCaptureAccess()) async throws -> Prepared {
        self.refreshHz = refreshHz
        // (1) A run-level decision already made.
        if let why = disabledReason { throw Failure.disabled(why) }

        // (2) Nothing created yet: check the parts that need no display first. Screen Recording is
        // checked here on purpose: measured 2026-09-22, SCShareableContent never returns in an
        // unauthorized process once a virtual display exists, so never create one without it.
        // A caller that already asked CaptureAccessGate passes its admission: a false preflight is
        // not a refusal when a live ScreenCaptureKit query has just served AppShare.
        guard AXIsProcessTrusted() else { throw Failure.accessibilityOff }
        guard screenRecordingAllowed else { throw Failure.screenRecordingOff }
        let ordinaryOwner = try exactWindow ? nil : (ordinaryOwner ?? self.ordinaryOwner(of: window))
        var p: WindowSizer.Placement
        if let current = placement, current.windowID == window.windowID {
            p = current                                       // same window: keep its original frame
        } else if let fresh = ordinaryFitPlacement ?? sizer.placement(for: window, uniqueFrame: exactWindow || ordinaryOwner.map(requiresExactOrdinaryPlacement) == true) {
            p = home.map { fresh.homed(at: $0) } ?? fresh
        } else {
            throw Failure.axWindowNotFound
        }

        // (3) A→B: A goes home first; the display stays for B. A scoped sibling's outgoing window keeps its
        // record until it is out of full screen: a restore sent into its Space does nothing, and a record
        // forgotten there leaves the window on the display the sibling takes or replaces.
        if let other = placement, other.windowID != window.windowID {
            if exactWindow {
                let held = stageToken
                await leaveFullScreenIfNeeded(ownedWindow: other.windowID)
                // Stop or a withdrawal took the release during that exit: the outgoing window is theirs to send home.
                guard stageToken == held else { throw Failure.superseded }
            }
            if placement?.windowID == other.windowID { releaseWindow() }
        }

        // (4) The display. The token changes only once this call is about to acquire, so a prepare that
        // fails earlier does not orphan an in-flight display. Cleanup uses the returned display.
        stageToken = UUID()
        // Reuse the display only once the outgoing scoped window has left it. If the wait times out,
        // remove the display and keep the outgoing record for the post-removal restoration check.
        if exactWindow, let d = display, let w = homeward,
           HeadlessWindowPolicy.siblingWaitsForOutgoing(sentHomeFromThisDisplay: w.from == d.displayID,
                                                        sameWindow: w.placement.windowID == window.windowID) {
            let mine = stageToken
            let began = Date()
            func ownsOutgoingDisplay() -> Bool { stageToken == mine && display === d && d.isAlive }
            guard let went = await awaitHomeward(w, on: d, requireListedDeparture: true, while: ownsOutgoingDisplay),
                  ownsOutgoingDisplay() else { throw Failure.superseded }
            if !went.left {
                finishHomewardRemoval(w.placement, went: went, began: began, waitForListing: true)
            }
            guard stillWanted() else { throw Failure.superseded }
            guard liveApprovedBounds?() != nil else { throw Failure.windowMissing }
        }
        let acquired = try await ensureDisplay(atLeast: envelope, exactWindow: exactWindow, stillWanted: stillWanted)
        var ownedDisplay: VirtualDisplay? = acquired.display
        var ownedGeneration = acquired.generation
        var ownedToken = acquired.token
        func ownsReturned() -> Bool {
            HeadlessWindowPolicy.mayCleanOwned(acquiredToken: ownedToken, stageToken: stageToken,
                                               acquiredGeneration: ownedGeneration, stageGeneration: generation)
                && display === ownedDisplay
        }
        guard ownsReturned() else { throw Failure.superseded }
        guard stillWanted() else {
            if exactWindow { await abandonAttempt(display: ownedDisplay, generation: ownedGeneration, token: ownedToken, owner: nil) }
            throw Failure.superseded
        }
        guard let acquiredDisplay = ownedDisplay else { throw Failure.neverOnline }
        if let ordinaryOwner, ordinaryOwner.pid != p.pid || !ordinaryOwner.isRunning { throw Failure.captureTargetLost }

        // (4b) A home on the virtual display is no home (a window left there by an earlier run
        // would be "restored" right back): give it one on the main display instead.
        if p.originalFrame.intersects(CGDisplayBounds(acquiredDisplay.displayID)) {
            let home = WindowSizer.homeFrame(size: p.originalFrame.size)
            print("\(p.appName) — \(p.title) was found on the virtual display; its home is now \(Self.fmt(home))")
            p = WindowSizer.Placement(windowID: p.windowID, pid: p.pid, element: p.element, originalFrame: home,
                                      appName: p.appName, title: p.title, exactIdentity: p.exactIdentity,
                                      positionOnly: p.positionOnly)
        }

        // Fit is decided before the host records the window. An oversized refusal has not moved it,
        // and a position-only placement never writes the size it found. One opted-out app keeps
        // its size; every other app still follows `fit`.
        let mayFit = fit && ViewerResizePolicy.allowsViewerResize(
            bundleID: window.owningApplication?.bundleIdentifier ?? ordinaryOwner?.bundleID)
        if !mayFit {
            let liveSize = HeadlessWindowPolicy.freshPositionSize(live: WindowSizer.liveBounds(of: p.windowID)?.size)
            let bounds = CGDisplayBounds(acquiredDisplay.displayID)
            let usable = Self.usableArea(of: acquiredDisplay.displayID) ?? bounds.divided(atDistance: menuInset, from: .minYEdge).remainder
            if liveSize == nil || HeadlessWindowPolicy.fitMove(mayFit: false, window: liveSize ?? .zero, usable: usable.size) == .unableToFit {
                if exactWindow, ownsReturned() { await abandonAttempt(display: ownedDisplay, generation: ownedGeneration, token: ownedToken, owner: nil) }
                throw Failure.unableToFit
            }
            p.positionOnly = true
        } else {
            p.positionOnly = false
        }

        // (4c) A stranger on the display covers the staged window and takes its clicks. Refreshes
        // of the same placement keep the windows the ordinary capture plan would include.
        var retention: StageCaptureWindows?
        var independent: [CGWindowID: AXUIElement] = [:]
        if !exactWindow, let ordinaryOwner, let app = window.owningApplication {
            if let livePID = StageOwner.livePID(of: p.windowID), livePID != ordinaryOwner.pid {
                throw Failure.captureTargetLost
            }
            let plan = captureWindows(for: p, application: app, in: catalog.stageCaptureLook?.content,
                                      stageBounds: CGDisplayBounds(acquiredDisplay.displayID))
            if case .windows = plan.filter {
                retention = plan.filter
                independent = plan.independent
            } else if placement?.windowID == p.windowID {
                if usesOrdinaryWindowAllowlist { retention = .windows([p.windowID]) }
                else if refreshingStageCapture { retention = plan.filter }
            }
        }
        if !exactWindow { evictForeignWindows(keeping: p.windowID, retention: retention, independent: independent,
                                             selected: retention == nil ? nil : p, liveOwner: ordinaryOwner) }

        func recordPlacement() {
            placement = p
            ordinaryPlacementOwner = ordinaryOwner
            EmergencySnapshot.set((p.element, p.originalFrame, p.positionOnly))
            catalog.stagedWindowID = p.windowID
        }
        // A new scoped candidate is not a window to restore until it is proved on this display
        // or this prepare issues a move. An earlier, already-staged placement keeps its home.
        if !exactWindow || placement?.windowID == p.windowID { recordPlacement() }

        // (5b) Full screen. A window the user put in a full-screen Space (a video made full screen,
        // 2026-09-23) fills the display and refuses moves and sizes; treating that as a misplaced
        // window fell back and even tore the display down under the Space. Capture the display as
        // it is, cropped to the panel's aspect around its middle, where the app letterboxes its
        // content. Normal placement resumes when it leaves full screen (the catalog's next poll).
        // Only for a window that is already on this display: one that is full screen on a real
        // display cannot be moved here and must stream as the real window (the coordinator's
        // fallback), not as an empty virtual display.
        let wasFullScreen = fullScreen        // set by the last prepare; step (6) must not read its sizes as a placement's
        let bounds = CGDisplayBounds(acquiredDisplay.displayID)
        let fullScreenBounds = exactWindow ? liveApprovedBounds?() : WindowSizer.liveBounds(of: p.windowID)
        let intersectsStage = fullScreenBounds?.intersects(bounds) == true
        let coversStage = intersectsStage && fullScreenBounds.map { Self.coversDisplay($0, bounds: bounds) } == true
        let freshScoped = exactWindow && placement?.windowID != p.windowID
        let fullScreenPlacement = HeadlessWindowPolicy.fullScreenPlacement(
            freshScoped: freshScoped, coversStage: coversStage, intersectsStage: intersectsStage,
            axFullScreen: !coversStage && (freshScoped || intersectsStage) && WindowSizer.isFullScreen(p.element))
        if fullScreenPlacement == .refuse {
            // A fresh window on the neighboring display is not ours to take out of full screen or restore.
            await abandonAttempt(display: ownedDisplay, generation: ownedGeneration, token: ownedToken, owner: nil)
            guard let fullScreenBounds else { throw Failure.windowMissing }
            throw Failure.notOnDisplay(fullScreenBounds)
        }
        if fullScreenPlacement == .staged {
            recordPlacement()
            var crop = Self.fullScreenCrop(in: bounds.size, panel: wanted)
            let outW = evenPixels(crop.width * captureScale), outH = evenPixels(crop.height * captureScale)
            crop.size = CGSize(width: CGFloat(outW) / captureScale, height: CGFloat(outH) / captureScale)
            captureRect = crop
            placedSize = bounds.size
            askedSize = wanted
            fullScreen = true
            Stats.shared.bump("vd.fullScreen")
            let capture: (filter: SCContentFilter, exactWindowList: Bool)
            if let ordinaryOwner {
                capture = try await ordinaryFilter(windowID: p.windowID, owner: ordinaryOwner, on: acquiredDisplay, stillWanted: stillWanted)
            } else {
                let fresh = await catalog.resolveWindow(id: p.windowID) ?? window
                // A withdrawal during the lookup owns the way home.
                guard ownsReturned() else { throw Failure.superseded }
                guard let scDisplay, acquiredDisplay.isAlive else { throw Failure.notListedBySCK }
                capture = (fresh.owningApplication.map { SCContentFilter(display: scDisplay, including: [$0], exceptingWindows: []) }
                    ?? SCContentFilter(display: scDisplay, including: [fresh]), false)
            }
            print("\(p.appName) — \(p.title) is full screen on virtual display \(acquiredDisplay.displayID); capturing \(Self.fmt(crop)) of it")
            // The band is the display's width, twice the panel's: encode at the panel's size.
            let output = CGSize(width: min(crop.width, wanted.width), height: min(crop.height, wanted.height))
            return Prepared(filter: capture.filter, sourceRect: crop,
                            describe: "\(p.appName) — \(p.title) full screen on virtual display \(acquiredDisplay.displayID)",
                            outputSize: output, exactWindowList: capture.exactWindowList)
        }
        fullScreen = false

        // (5c) A window between Spaces (leaving full screen) is off every list for up to a second:
        // wait for it rather than call it gone and tear the stage down.
        if WindowSizer.liveBounds(of: p.windowID) == nil {
            let deadline = Date().addingTimeInterval(1.5)
            while Date() < deadline, WindowSizer.liveBounds(of: p.windowID) == nil {
                try? await Task.sleep(for: .milliseconds(100))
                if exactWindow, !ownsReturned() { throw Failure.superseded }
                guard stillWanted() else {
                    if exactWindow { await abandonAttempt(display: ownedDisplay, generation: ownedGeneration, token: ownedToken, owner: p) }
                    else { releaseWindow() }
                    throw Failure.superseded
                }
            }
            guard WindowSizer.liveBounds(of: p.windowID) != nil else {
                if exactWindow { await abandonAttempt(display: ownedDisplay, generation: ownedGeneration, token: ownedToken, owner: p) }
                else { releaseWindow() }
                throw Failure.windowMissing
            }
        }

        // (6) Place the window; grow the display once if the app enforces a larger minimum.
        var live = CGRect.zero
        var displayBounds = CGRect.zero
        var dest = CGRect.zero
        for attempt in 0..<2 {
            if exactWindow, !ownsReturned() { throw Failure.superseded }
            if let ordinaryOwner, !ordinaryOwner.isRunning { throw Failure.captureTargetLost }
            guard let d = display else { releaseWindow(); throw Failure.neverOnline }
            displayBounds = CGDisplayBounds(d.displayID)
            let usable = Self.usableArea(of: d.displayID) ?? displayBounds.divided(atDistance: menuInset, from: .minYEdge).remainder
            let positionOnly: Bool
            switch HeadlessWindowPolicy.fitMove(mayFit: mayFit, window: wanted, usable: usable.size) {
            case .unableToFit:
                if exactWindow { await abandonAttempt(display: ownedDisplay, generation: ownedGeneration, token: ownedToken, owner: p) }
                else { releaseWindow() }
                throw Failure.unableToFit
            case .positionOnly:
                dest = CGRect(origin: usable.origin, size: wanted)
                positionOnly = true
            case .resize(let size):
                dest = CGRect(origin: usable.origin, size: size)
                positionOnly = false
            }
            let before = exactWindow ? liveApprovedBounds?() : WindowSizer.liveBounds(of: p.windowID)
            // Where the last placement left the window, if it asked for this same rectangle. An app
            // that clamps (System Settings' fixed width, a minimum) never reaches `dest`, so a restart
            // finds it there with nothing left to move or wait for. Keyed on the rectangle, not the
            // request: `dest` also follows the usable area, which a Dock moving onto or off the
            // display changes, and the window must then be fitted again. Only on the first try, and
            // not after a full-screen capture (its sizes are the display's): on the grow path's
            // second try the first try's move is the last placement, and a display `ensureDisplay`
            // reused still holds the previous prepare's sizes.
            var leftAt: CGRect?
            if attempt == 0, !wasFullScreen, let placedSize, let askedDest, Self.close(askedDest, dest) {
                leftAt = CGRect(origin: dest.origin, size: placedSize)
            }
            if let before, Self.close(before, dest) || leftAt.map({ Self.close(before, $0) }) == true,
               Self.fraction(of: before, inside: displayBounds) >= 0.9 {
                recordPlacement()
                live = before                                 // already there (encoder hang, keyframe restart, a clamped size): no flicker
            } else {
                guard stillWanted() else {
                    if exactWindow { await abandonAttempt(display: ownedDisplay, generation: ownedGeneration, token: ownedToken, owner: p) }
                    else { releaseWindow() }
                    throw Failure.superseded
                }
                if exactWindow, liveApprovedBounds?() == nil {
                    await abandonAttempt(display: ownedDisplay, generation: ownedGeneration, token: ownedToken, owner: p)
                    throw Failure.windowMissing
                }
                if cursorBefore == nil { cursorBefore = CGEvent(source: nil)?.location }
                let t0 = Date()
                // Keep the home even if a partial AX move fails. Teardown may only restore once
                // a placement is recorded, so the proof above must succeed before this write.
                recordPlacement()
                func placementFailure() -> Failure? {
                    guard stillWanted(), ownsReturned(), d.isAlive,
                          let current = placement, current.windowID == p.windowID,
                          current.element === p.element else { return .superseded }
                    if exactWindow, liveApprovedBounds?() == nil { return .windowMissing }
                    if let ordinaryOwner, !ordinaryOwner.ownsLiveWindow(window) { return .captureTargetLost }
                    return nil
                }
                let err = sizer.move(p, to: dest, positionOnly: positionOnly) { placementFailure() == nil }
                if let failure = placementFailure() { throw failure }
                guard err == .success else {
                    if exactWindow { await abandonAttempt(display: ownedDisplay, generation: ownedGeneration, token: ownedToken, owner: p) }
                    else { releaseWindow() }
                    throw Failure.moveRefused(err)
                }

                // A changed viewport can leave both AX and WindowServer at the previous size.
                // Allow off-target frames to settle before retrying that refit once.
                let refitting = attempt == 0 && !positionOnly && !wasFullScreen
                    && askedDest.map { !Self.sameSize($0.size, dest.size) } == true
                var last = before
                var settled = false
                for pass in 0...(refitting ? 1 : 0) {
                    if pass == 1 {
                        guard let last, !Self.close(last, dest) else { break }
                        if let failure = placementFailure() { throw failure }
                        print("\(p.appName): retrying virtual display placement; read \(Self.fmt(last)), asked \(Self.fmt(dest))")
                        sizer.retrySize(p, to: dest.size)
                        try? await Task.sleep(for: .milliseconds(80))
                        if let failure = placementFailure() { throw failure }
                        _ = WindowSizer.setPosition(p.element, dest.origin)
                    }
                    let previous = last
                    // AX can report a new frame before WindowServer lists it. On an ordinary move,
                    // keep waiting while the listed size is old if AX already took a new size.
                    let taken = WindowSizer.frame(of: p.element).flatMap { frame in
                        previous.map { !Self.sameSize(frame.size, $0.size) } == true ? frame : nil
                    }
                    var stillnessCounts = taken == nil || refitting
                    var stableSince = ContinuousClock.now
                    var same = 0
                    settled = false
                    let deadline = ContinuousClock.now + .milliseconds(taken == nil ? 500 : 1000)
                    while ContinuousClock.now < deadline {
                        let now = WindowSizer.liveBounds(of: p.windowID)
                        if let now, Self.close(now, dest) || (!refitting && taken.map { Self.close(now, $0) } == true) {
                            last = now
                            settled = true
                            break
                        }
                        if let previous, now.map({ Self.sameSize($0.size, previous.size) }) != true { stillnessCounts = true }
                        if now == last {
                            same += 1
                        } else {
                            same = 0
                            stableSince = .now
                        }
                        last = now
                        if stillnessCounts, same >= 3,
                           !refitting || now == nil || ContinuousClock.now - stableSince >= .milliseconds(160) {
                            settled = true
                            break
                        }
                        try? await Task.sleep(for: .milliseconds(20))
                        if let failure = placementFailure() { throw failure }
                    }
                }
                guard let moved = last ?? WindowSizer.liveBounds(of: p.windowID) else {
                    if exactWindow { await abandonAttempt(display: ownedDisplay, generation: ownedGeneration, token: ownedToken, owner: p) }
                    else { releaseWindow() }
                    throw Failure.windowMissing
                }
                live = moved
                // "from" is where this move started: a re-place of the staged window starts on the
                // virtual display, not at the home frame `placement` keeps for the way back.
                print("Moved \(p.appName) — \(p.title) from \(before.map(Self.fmt) ?? "(unlisted)") to \(Self.fmt(live)) in \(Self.ms(since: t0)) ms (asked \(Self.fmt(dest)))"
                      + (settled ? "" : "; not settled by the deadline"))
            }
            let oversized = live.width > usable.width + 2 || live.height > usable.height + 2
            if oversized, attempt == 0 {
                // The app took a bigger size than asked (its minimum). Grow the display to it once;
                // the window lands on a real display for a moment while the display is recreated.
                // A withdrawal or Stop took the release during the settle wait. Growing would read their
                // token as this call's own and replace the display under their way home.
                if exactWindow, !ownsReturned() { throw Failure.superseded }
                print("\(p.appName) insists on \(ViewportBounds.whole(live.size)) pt (asked \(ViewportBounds.whole(wanted))); growing the virtual display.")
                let growDisplay = ownedDisplay
                let growGeneration = ownedGeneration
                let growToken = ownedToken
                do {
                    let grown = try await ensureDisplay(atLeast: live.size, exactWindow: exactWindow, stillWanted: stillWanted)
                    guard HeadlessWindowPolicy.mayCleanOwned(acquiredToken: grown.token, stageToken: stageToken,
                                                             acquiredGeneration: grown.generation, stageGeneration: generation),
                          display === grown.display else { throw Failure.superseded }
                    ownedDisplay = grown.display
                    ownedGeneration = grown.generation
                    ownedToken = grown.token
                } catch {
                    if HeadlessWindowPolicy.mayCleanOwned(acquiredToken: growToken, stageToken: stageToken,
                                                          acquiredGeneration: growGeneration, stageGeneration: generation) {
                        if exactWindow { await abandonAttempt(display: growDisplay, generation: growGeneration, token: growToken, owner: p) }
                        else { releaseWindow() }      // the old display is already gone; the window server dumped the window
                    }
                    throw error
                }
                // A scoped retry records the original home only when it owns a placement again.
                if !exactWindow { recordPlacement() }
                continue
            }
            let inside = Self.fraction(of: live, inside: displayBounds)
            guard inside >= (oversized ? 0.5 : 0.9) else {
                if exactWindow { await abandonAttempt(display: ownedDisplay, generation: ownedGeneration, token: ownedToken, owner: p) }
                else { releaseWindow() }
                throw Failure.notOnDisplay(live)
            }
            break
        }

        // (7) Record the sizes and the rectangle asked, and hand over.
        placedSize = live.size
        askedSize = wanted
        askedDest = dest
        var crop = live.intersection(displayBounds).offsetBy(dx: -displayBounds.minX, dy: -displayBounds.minY)
        // Trim to whole, even output pixels so ScreenCaptureKit never resamples a fractional crop.
        let outW = evenPixels(crop.width * captureScale), outH = evenPixels(crop.height * captureScale)
        crop.size = CGSize(width: CGFloat(outW) / captureScale, height: CGFloat(outH) / captureScale)
        captureRect = crop
        Stats.shared.bump("vd.placed")

        let handedDisplay = ownedDisplay
        let handedGeneration = ownedGeneration
        let handedToken = ownedToken
        let fresh = if ordinaryOwner == nil { await catalog.resolveWindow(id: p.windowID) ?? window } else { window }
        // The grow path returns the display it acquired. A replacement's display is not this one, and is not cleaned.
        let handedStillOurs = HeadlessWindowPolicy.mayCleanOwned(
            acquiredToken: handedToken, stageToken: stageToken,
            acquiredGeneration: handedGeneration, stageGeneration: generation)
        guard let scDisplay, let handedDisplay, let d = display, d === handedDisplay, generation == handedGeneration,
              d.isAlive, handedStillOurs else {
            if handedStillOurs {
                if exactWindow { await abandonAttempt(display: handedDisplay, generation: handedGeneration, token: handedToken, owner: p) }
                else { releaseWindow() }
            }
            // Stop or a withdrawal took the release during that lookup: the share is ending or going
            // home, which is not a display ScreenCaptureKit failed to list.
            if exactWindow, !handedStillOurs { throw Failure.superseded }
            throw Failure.notListedBySCK
        }
        print("Capturing \(Self.fmt(crop)) of virtual display \(d.displayID) for \(p.appName) — \(p.title)")
        let describe = "\(p.appName) — \(p.title) on virtual display \(d.displayID) (\(d.widthPt)×\(d.heightPt) pt @\(d.scale)×)"
        let capture: (filter: SCContentFilter, exactWindowList: Bool)
        if let ordinaryOwner {
            capture = try await ordinaryFilter(windowID: p.windowID, owner: ordinaryOwner, on: d, stillWanted: stillWanted)
        } else {
            capture = (fresh.owningApplication.map { SCContentFilter(display: scDisplay, including: [$0], exceptingWindows: []) }
                ?? SCContentFilter(display: scDisplay, including: [fresh]), false)
        }
        return Prepared(filter: capture.filter, sourceRect: crop, describe: describe, exactWindowList: capture.exactWindowList)
    }

    /// The refresh rate the next display is made at; see `prepare`.
    private var refreshHz = 60

    /// Reuses the current display if `env` fits below its menu bar and its refresh rate matches,
    /// else (re)creates it, waits for it to come online at 2×, measures the menu bar once, and
    /// waits for ScreenCaptureKit to list it. A recreate never shrinks below the current display,
    /// so one grown to an app's minimum is not grown a second time after a rate change. Throws
    /// with the display destroyed if it never came up or SCK never saw it.
    private func ensureDisplay(atLeast env: CGSize, exactWindow: Bool = false, stillWanted: () -> Bool = { true }) async throws -> HeldDisplay {
        let token = stageToken
        func interrupted() -> Failure {
            if !exactWindow, stageToken == token, display == nil, stillWanted() { return .notListedBySCK }
            return .superseded
        }
        var env = VirtualDisplaySize.clamp(env)
        env.height = min(env.height, VirtualDisplaySize.maxSide - menuInset)   // the menu bar counts toward the 8192 px ceiling
        func stillOurs(_ made: VirtualDisplay, _ gen: Int) -> Bool {
            HeadlessWindowPolicy.mayCleanOwned(acquiredToken: token, stageToken: stageToken,
                                               acquiredGeneration: gen, stageGeneration: generation)
                && display === made
        }
        if let d = display, d.isAlive, scDisplay != nil, Int(d.refreshHz) == refreshHz,
           CGFloat(d.widthPt) >= env.width, CGFloat(d.heightPt) - menuInset >= env.height {
            Stats.shared.bump("vd.reused")
            headlessBound = d
            onHeadlessDisplay?(generation)
            return HeldDisplay(display: d, generation: generation, token: token)
        }
        if let d = display {
            env = VirtualDisplaySize.clamp(CGSize(width: max(env.width, CGFloat(d.widthPt)), height: max(env.height, CGFloat(d.heightPt) - menuInset)))
        }
        // Recreating under a staged window (rate change, envelope grew) would let the window server
        // dump it anywhere on a real display until the new one is up: send it home first. prepare
        // re-records the placement and re-places the window once the new display is listed.
        if placement != nil { releaseWindow() }
        if exactWindow, let old = display {
            // A scoped window sent home from this display (this prepare's own as it grows, a sibling's
            // outgoing one) is off it, or the deadline has passed, before the display goes: `releaseOwnedHome`
            // under this prepare's token. Stop or a withdrawal that takes the token has the display.
            await releaseOwnedHome(display: old, generation: generation, token: token)
            guard stageToken == token else { throw Failure.superseded }
            if display === old { destroyDisplay() }     // a dead object: nothing to wait on
            guard display == nil, stillWanted() else { throw Failure.superseded }
        } else {
            destroyDisplay()
        }

        // A locked Mac makes no display: off console one joined the console's display set (2026-10-31).
        if let may = mayMakeDisplay, !may() { throw Failure.locked }
        let t0 = Date()
        let d: VirtualDisplay
        if exactWindow { onActualCreate?(.armed) }
        do {
            d = try VirtualDisplay(name: "AppShare", widthPt: Int(env.width), heightPt: Int(env.height + menuInset), scale: 2,
                                   refreshHz: Double(refreshHz), vendorID: Self.vendorID, productID: Self.productID, serialNum: Self.serialNum)
        } catch {
            if exactWindow { onActualCreate?(.failed) }
            creationFailures += 1
            if creationFailures >= 2 { disabledReason = "creating the display failed \(creationFailures) times (\(error))" }
            throw Failure.displayCreate(error)
        }
        // The marker covers initialization only. Listing and coming online are separate failures.
        creationFailures = 0
        if exactWindow { onActualCreate?(.created) }
        generation += 1
        let gen = generation
        display = d
        catalog.stageDisplayIDs.insert(d.displayID)    // never one of the Desktop's stops (DesktopDisplays.role), even once gone
        headlessBound = d
        onHeadlessDisplay?(gen)
        guard stillWanted() else {
            if stillOurs(d, gen) { destroyDisplay() }
            if exactWindow { onActualCreate?(.disarmed) }
            throw Failure.superseded
        }
        let created = Self.ms(since: t0)
        // Fires on the display's private queue; the stage lives on the main actor.
        d.onTerminated = { [weak self] in Task { @MainActor [weak self] in self?.lost(generation: gen) } }

        let online = await d.waitUntilOnline(timeout: 3)
        let onlineMs = Self.ms(since: t0)
        guard stillOurs(d, gen) else {
            if exactWindow { onActualCreate?(.disarmed) }
            throw interrupted()
        }
        guard stillWanted() else {
            if stillOurs(d, gen) { destroyDisplay() }
            if exactWindow { onActualCreate?(.disarmed) }
            throw Failure.superseded
        }
        if !online {
            if d.bounds.width == 0 {
                if stillOurs(d, gen) { destroyDisplay() }
                throw Failure.neverOnline
            }
            // Up, but not at the requested mode: occlusion-free beats crisp. "Capture started …
            // scale 1.0" in the log gives it away.
            print("Virtual display is online but not at \(d.widthPt)×\(d.heightPt) @2×: backing \(d.pixelSize.width)×\(d.pixelSize.height) px. Modes: \(d.availableModes().joined(separator: "; "))")
        }

        // The menu bar: AppKit learns the new screen through the run loop, usually within a frame.
        if !insetMeasured {
            let deadline = Date().addingTimeInterval(1)
            while Self.screen(for: d.displayID) == nil, Date() < deadline, stillWanted(), stillOurs(d, gen) {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard stillWanted(), stillOurs(d, gen) else {
                if stillOurs(d, gen) { destroyDisplay() }
                if exactWindow { onActualCreate?(.disarmed) }
                throw interrupted()
            }
            if let s = Self.screen(for: d.displayID) {
                let measured = s.frame.maxY - s.visibleFrame.maxY
                let guessed = menuInset
                insetMeasured = true
                menuInset = measured
                if CGFloat(d.heightPt) - measured < env.height {
                    // Guessed too small: once more with the measured bar, so the window fits.
                    print("Virtual display menu bar is \(Int(measured)) pt, not \(Int(guessed)); recreating the display to fit.")
                    return try await ensureDisplay(atLeast: env, exactWindow: exactWindow, stillWanted: stillWanted)
                }
            }
        }

        // ScreenCaptureKit lists new displays a little after CoreGraphics does. Bounded: without
        // Screen Recording this call has been seen to never return while a virtual display exists.
        let t1 = Date()
        var listed: SCDisplay?
        while Date().timeIntervalSince(t1) < 3, stillWanted(), stillOurs(d, gen) {
            let remaining = max(0.2, 3 - Date().timeIntervalSince(t1))
            if let c = await WindowCatalog.shareableContent(excludingDesktopWindows: true, onScreenWindowsOnly: true, timeout: remaining),
               let found = c.displays.first(where: { $0.displayID == d.displayID }) { listed = found; break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard stillWanted(), stillOurs(d, gen) else {
            if stillOurs(d, gen) { destroyDisplay() }
            if exactWindow { onActualCreate?(.disarmed) }
            throw interrupted()
        }
        guard let listed else {
            if stillOurs(d, gen) { destroyDisplay() }
            throw Failure.notListedBySCK
        }
        scDisplay = listed
        Stats.shared.bump("vd.created")
        // The mode it came up at, not the one asked for: a display macOS kept at 1x read "@2×" here
        // until 2026-10-27 (the line before this one said so, "online but not at …").
        let b = d.bounds
        print("Virtual display \(Int(b.width))×\(Int(b.height)) pt @\(d.currentScale)× id \(d.displayID): created \(created) ms, online \(onlineMs) ms, "
              + "listed by ScreenCaptureKit after \(Self.ms(since: t1)) ms, menu bar \(Int(menuInset)) pt\(insetMeasured ? "" : " (assumed)")")
        return HeldDisplay(display: d, generation: gen, token: token)
    }

    var usesOrdinaryWindowAllowlist: Bool {
        if case .windows = ordinaryCapture?.filter, placement != nil { return true }
        return false
    }

    func mayPublishExactOrdinaryCapture(token: UUID, windowID: CGWindowID, crop: CGRect,
                                        installedStream: () -> Bool) -> Bool {
        guard let bound = ordinaryCapture, let d = display, let p = placement,
              case .windows(let ids) = bound.filter, ids.contains(windowID) else { return false }
        let sameAcquisition = token == bound.acquisition.token && bound.acquisition.display === d
            && HeadlessWindowPolicy.mayCleanOwned(acquiredToken: token, stageToken: stageToken,
                                                  acquiredGeneration: bound.acquisition.generation, stageGeneration: generation)
        let samePlacement = p.windowID == windowID && bound.placement.windowID == windowID
            && p.pid == bound.owner.pid && CFEqual(p.element, bound.placement.element)
        let bounds = CGDisplayBounds(d.displayID)
        let liveDisplay = d.isAlive && CGDisplayIsActive(d.displayID) != 0 && scDisplay?.displayID == d.displayID
            && bounds == bound.displayBounds
        let liveOwner = ordinaryPlacementOwner == bound.owner && bound.owner.isRunning
        let listing = (CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]])?.first {
            ($0[kCGWindowNumber as String] as? CGWindowID) == windowID
        }
        let liveSelectedOwner = liveOwner && (listing?[kCGWindowOwnerPID as String] as? pid_t) == p.pid
            && (listing?[kCGWindowIsOnscreen as String] as? Bool) == true
        let frame = (listing?[kCGWindowBounds as String] as? NSDictionary).flatMap {
            CGRect(dictionaryRepresentation: $0 as CFDictionary)
        }
        // Crop rounding may add one pixel at the far edge.
        let globalCrop = crop.offsetBy(dx: bounds.minX, dy: bounds.minY)
        let boundCrop = crop == captureRect && !crop.isEmpty
            && frame?.insetBy(dx: -1, dy: -1).contains(globalCrop) == true
        return StageCaptureWindows.mayPublish(sameAcquisition: sameAcquisition, samePlacement: samePlacement,
                                              liveDisplay: liveDisplay, liveSelectedOwner: liveSelectedOwner,
                                              boundCrop: boundCrop, installedStream: installedStream())
    }

    func allowsOrdinaryWindow(id: CGWindowID, pid: pid_t) -> Bool {
        guard let p = placement else { return false }
        if !usesOrdinaryWindowAllowlist { return pid == p.pid }   // ordinary app capture or the native tab swap
        return pid == p.pid && (id == p.windowID
            || ordinaryCapture?.filter.allows(id: id, pid: pid, ownerPID: p.pid,
                                              returningHome: lastReleased?.windowID) == true)
    }

    /// Sends foreign windows off the virtual display to the main display.
    /// Full-screen strangers cannot be moved and are only reported; the system's probe windows
    /// and anything too small to be a real window are ignored.
    func evictForeignWindows(keeping: CGWindowID? = nil, retention: StageCaptureWindows? = nil,
                             independent: [CGWindowID: AXUIElement] = [:], sameOwnerOnly: Bool = false,
                             selected: WindowSizer.Placement? = nil, liveOwner: StageOwner? = nil) {
        guard let d = display else { return }
        let bounds = CGDisplayBounds(d.displayID)
        let keep = keeping ?? placement?.windowID
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return }
        let duplicate = usesOrdinaryWindowAllowlist
        let retained = retention ?? (keeping == nil && duplicate ? ordinaryCapture?.filter : nil)
        let exactOwnerWindows: Bool
        if case .windows = retained { exactOwnerWindows = true } else { exactOwnerWindows = duplicate }
        let selectedPlacement = selected ?? placement
        let stagedOnScreen = selectedPlacement.map { p in
            list.contains { info in
                guard (info[kCGWindowNumber as String] as? CGWindowID) == p.windowID else { return false }
                if !exactOwnerWindows { return true }
                guard (info[kCGWindowOwnerPID as String] as? pid_t) == p.pid,
                      let box = info[kCGWindowBounds as String] as? NSDictionary,
                      let rect = CGRect(dictionaryRepresentation: box as CFDictionary) else { return false }
                return rect.intersects(bounds)
            }
        } ?? false
        let selectedOnStage = !independent.isEmpty && stagedOnScreen && (liveOwner ?? ordinaryPlacementOwner)?.isRunning == true
        let independentlyMatched = Set(independent.keys)
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let id = info[kCGWindowNumber as String] as? CGWindowID, id != keep,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let b = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: b as CFDictionary),
                  rect.width >= 100, rect.height >= 100, rect.intersects(bounds) else { continue }
            if let p = selectedPlacement, retained?.allows(id: id, pid: pid, ownerPID: p.pid,
                                                   returningHome: lastReleased?.windowID) == true { continue }
            // When the staged window went off screen because the user clicked another native tab of the
            // same app (#366), that tab is the staged window now, not a stranger to evict.
            if keeping == nil, !duplicate, !stagedOnScreen, let p = placement, pid == p.pid { continue }
            let sameOwner = exactOwnerWindows && pid == selectedPlacement?.pid
            if sameOwnerOnly, !sameOwner { continue }
            // Until a poll classifies a same-owner cover, it could be a new attachment or native tab.
            if sameOwner, !StageCaptureWindows.mayEvictSameOwner(id: id, selectedOnStage: selectedOnStage,
                                                               independent: independentlyMatched) { continue }
            let name = (info[kCGWindowName as String] as? String) ?? ""
            if name.lowercased().contains("layerprobe") { continue }
            let owner = (info[kCGWindowOwnerName as String] as? String) ?? "?"
            // The window just sent home may still be listed at its staged frame (see `lastReleased`):
            // judge it by its own element's live frame, not by matching the listed one.
            var known: (element: AXUIElement, frame: CGRect)?
            if let r = lastReleased, r.windowID == id, let f = WindowSizer.frame(of: r.element) {
                if !f.intersects(bounds) { continue }   // on its way home; the window list has not caught up
                known = (r.element, f)                  // still overlaps (the app kept a larger size): evict it
            }
            let ax = sameOwner ? independent[id] : (known?.element ?? WindowSizer.axWindow(pid: pid, frame: rect))
            guard let ax else {
                // Which window, so a real stranger can be identified from the log.
                print("A \(owner) window sits on the virtual display and could not be matched to move it (window \(id) at \(Self.fmt(rect)))")
                continue
            }
            if sameOwner, WindowSizer.frame(of: ax) != rect { continue }
            if WindowSizer.isFullScreen(ax) {
                print("A \(owner) window is full screen on the virtual display; it cannot be moved from here")
                continue
            }
            // Centre it by its live size: a stale listed rect would carry the staged size.
            let home = WindowSizer.homeFrame(size: (known?.frame ?? rect).size)
            let err = WindowSizer.setPosition(ax, home.origin)
            print("Moved a \(owner) window off the virtual display to \(Self.fmt(home)) (\(WindowSizer.axErrorName(err)))")
            Stats.shared.bump("vd.evicted")
        }
    }

    /// A full-screen window cannot be put back where it was: take it out of full screen first and
    /// wait (bounded) for it to be a normal window again. For the switch and deselect paths; the
    /// synchronous teardowns (Ctrl-C) cannot wait and let the window server place the window.
    func leaveFullScreenIfNeeded(ownedWindow: UInt32? = nil) async {
        guard let p = placement, ownedWindow == nil || p.windowID == ownedWindow,
              ordinaryPlacementOwner?.isRunning ?? true, WindowSizer.isFullScreen(p.element) else { return }
        _ = WindowSizer.perform(.fullScreen, element: p.element)
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            if !WindowSizer.isFullScreen(p.element), WindowSizer.liveBounds(of: p.windowID) != nil { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        fullScreen = false
    }

    func matchesOrdinaryOwner(_ window: SCWindow) -> Bool {
        ordinaryPlacementOwner?.matches(window) ?? true
    }

    /// The staged window switched to another native tab (`window`, issue #366): same app, already on
    /// this virtual display at the staged frame. Adopts the new tab's window ID and element while
    /// keeping the tab group's original home frame on the real display, so the group is neither sent
    /// home nor re-moved.
    func adoptTab(_ window: SCWindow, exact: Bool = false) -> Bool {
        guard let current = placement, let d = display, d.isAlive,
              let fresh = sizer.placement(for: window, uniqueFrame: exact) else { return false }
        let continuity = exact && current.exactIdentity
            && WindowSizer.sharesNativeTabGroup(current.element, fresh.element, pid: current.pid)
            && ordinaryPlacementOwner?.ownsLiveWindow(window) == true && CGDisplayIsActive(d.displayID) != 0
            && WindowSizer.liveBounds(of: window.windowID) == fresh.originalFrame
            && fresh.originalFrame.intersects(CGDisplayBounds(d.displayID))
        guard StageCaptureWindows.mayAdoptTab(exact: exact, sharedTabGroup: continuity) else { return false }
        let adopted = fresh.homed(at: current.originalFrame)
        placement = adopted
        EmergencySnapshot.set((adopted.element, adopted.originalFrame, adopted.positionOnly))
        catalog.stagedWindowID = adopted.windowID
        return true
    }

    // MARK: Teardown (synchronous, idempotent; the signal handler calls these)

    /// Puts the staged window back where it was and forgets it. The display stays.
    func releaseWindow() {
        ordinaryCapture = nil
        let owner = ordinaryPlacementOwner
        ordinaryPlacementOwner = nil
        if let p = placement, owner?.isRunning ?? true {
            let ok = sizer.restore(p)
            print(ok ? "Restored \(p.appName) — \(p.title) to \(Self.fmt(p.originalFrame))"
                     : "Could not restore \(p.appName) — \(p.title) to \(Self.fmt(p.originalFrame)); it is on a real display but not where it was")
            Stats.shared.bump("vd.restored")
            lastReleased = (p.windowID, p.element)   // for the eviction scan that may follow at once
            homeward = (p, display?.displayID)        // for `releaseHome`: the display waits for it to leave
        }
        // The Mac cursor followed the device onto the virtual display: bring it back where it was
        // (or to the middle of the main display) so it is not stranded on a screen about to vanish.
        if mayWarp?() ?? true, let d = display, d.isAlive, let here = CGEvent(source: nil)?.location, CGDisplayBounds(d.displayID).contains(here) {
            let main = CGDisplayBounds(CGMainDisplayID())
            onWarp?()
            CGWarpMouseCursorPosition(cursorBefore ?? CGPoint(x: main.midX, y: main.midY))
        }
        cursorBefore = nil
        fullScreen = false
        placement = nil
        placedSize = nil
        askedSize = nil
        askedDest = nil
        captureRect = .zero
        catalog.stagedWindowID = nil
        EmergencySnapshot.set(nil)
    }

    /// A scoped sibling replaces the staged window on the same display. A window a restore can reach goes
    /// home now. One in a full-screen Space cannot be put back from there, and forgetting it would leave it on
    /// the display the sibling takes or replaces: its record stays until the sibling's `prepare` has taken it
    /// out of full screen and waited for it (steps 3 and 4), or Stop or a withdrawal sends it home.
    func releaseWindowForSibling() {
        let inItsSpace = placement.map { fullScreen || WindowSizer.isFullScreen($0.element) } ?? false
        if HeadlessWindowPolicy.siblingOutgoing(fullScreen: inItsSpace) == .keepRecord { return }
        releaseWindow()
    }

    /// Removes the display. Call `releaseWindow()` first while both displays exist, so the window
    /// goes exactly where it was instead of wherever the window server dumps it; `releaseHome` also
    /// waits for the window to have left. `note` ends the line ("Google Chrome home after 38 ms").
    func destroyDisplay(note: String? = nil) {
        ordinaryCapture = nil
        if let d = display {
            let id = d.displayID
            display = nil
            scDisplay = nil
            d.destroy()
            print("Removed virtual display \(id)" + (note.map { " (\($0))" } ?? ""))
        }
        display = nil
        scDisplay = nil
    }

    /// Window home, then display gone, in one go: the teardowns (Quit, the signals, a shutdown mid-switch), which cannot
    /// wait. The ways out that go on running take `releaseHome`.
    func release() {
        releaseWindow()
        destroyDisplay()
    }

    /// Window home, then the display gone once the window server shows the window off it (StageRelease): the ways out
    /// that go on running (the Desktop or nothing picked, Virtual Display turned off, a staging or a capture that failed,
    /// the off-console view, a lock mid-switch). A window sent home from this display just before (a staging that failed
    /// sends it home itself) is waited for too. The display waits at most `StageRelease.commitDeadline`; once it has gone
    /// the window is watched for `StageRelease.afterLook` and put back once if macOS moved it. A teardown during the wait
    /// (Quit, a signal) removes the display itself, and this way out ends there. A pick of another window keeps the
    /// display (`releaseWindow` alone), as before.
    func releaseHome() async {
        await releaseOwnedHome(display: nil, generation: nil)
    }

    /// The screen-return watcher passes the display it decided to release. A newer placement is left alone.
    func releaseOwnedHome(display ownedDisplay: VirtualDisplay?, generation ownedGeneration: Int?,
                          window ownedWindow: UInt32? = nil, requireWindow: Bool = false,
                          token ownedToken: UUID? = nil) async {
        if let ownedToken,
           !HeadlessWindowPolicy.mayReleaseAcquired(
            attemptToken: ownedToken, stageToken: stageToken,
            sameObject: ownedDisplay == nil || display === ownedDisplay,
            sameGeneration: ownedGeneration == nil || generation == ownedGeneration,
            sameWindow: ownedWindow == nil || placement == nil || placement?.windowID == ownedWindow) {
            return
        }
        if let ownedGeneration, generation != ownedGeneration { return }
        if let ownedDisplay, display !== ownedDisplay { return }
        if requireWindow {
            guard placement?.windowID == ownedWindow else { return }
        } else if ownedDisplay != nil, placement != nil {
            return
        }
        releaseWindow()
        func releaseStillOwned(_ displayObject: VirtualDisplay?) -> Bool {
            guard let ownedToken, let displayObject else {
                return displayObject.map { display === $0 && $0.isAlive && placement == nil } ?? false
            }
            return HeadlessWindowPolicy.mayDestroyWhileWaiting(
                stopToken: ownedToken, stageToken: stageToken,
                sameObject: display === displayObject && displayObject.isAlive,
                placementClear: placement == nil)
        }
        guard let d = display, d.isAlive, let w = homeward, w.from == d.displayID else {
            if ownedToken == nil || releaseStillOwned(display) { destroyDisplay() }
            return
        }
        let t0 = Date()
        // A teardown removed the display meanwhile, or a successor took the token before it recorded a window.
        guard let went = await awaitHomeward(w, on: d, while: { releaseStillOwned(d) }), releaseStillOwned(d) else { return }
        finishHomewardRemoval(w.placement, went: went, began: t0)
    }

    private func finishHomewardRemoval(_ placement: WindowSizer.Placement, went: (left: Bool, settled: CGRect?),
                                       began: Date, waitForListing: Bool = false) {
        let name = placement.appName
        let elapsed = Self.ms(since: began)
        destroyDisplay(note: went.left ? "\(name) home after \(elapsed) ms"
                                       : "\(name) was still on it after \(elapsed) ms")
        homeward = nil
        Task { @MainActor [weak self] in
            await self?.lookAfterRemoval(placement, settled: went.settled, waitForListing: waitForListing)
        }
    }

    /// The one wait of every way out: until the window server shows the window sent home off `d`, or
    /// `StageRelease.commitDeadline` has passed. `left`: it is off the display, and `settled` is where it was listed.
    /// Nil once `held` says the waiter no longer has the display: a teardown removed it, or Stop, a withdrawal or a
    /// successor took the token. The caller then removes nothing.
    private func awaitHomeward(_ w: (placement: WindowSizer.Placement, from: CGDirectDisplayID?), on d: VirtualDisplay,
                               requireListedDeparture: Bool = false,
                               while held: () -> Bool) async -> (left: Bool, settled: CGRect?)? {
        let stageBounds = CGDisplayBounds(d.displayID)
        let t0 = Date()
        while true {
            let listed = WindowSizer.liveBounds(of: w.placement.windowID)
            let decision = StageRelease.decide(elapsed: Date().timeIntervalSince(t0), listed: listed,
                                               home: w.placement.originalFrame, stage: stageBounds,
                                               requireListedDeparture: requireListedDeparture)
            if case .remove(let off) = decision { return (off, off ? listed : nil) }
            try? await Task.sleep(for: .milliseconds(Int(StageRelease.pollInterval * 1000)))
            guard held() else { return nil }
        }
    }

    /// After its display was removed, the window that left it is watched for `StageRelease.afterLook` and put back once if
    /// macOS moved it (or it never left in time). Not once it streams again (staged, or picked in regular mode, which may
    /// size it for a device) or is closed; another window staged meanwhile does not stop it.
    private func lookAfterRemoval(_ p: WindowSizer.Placement, settled: CGRect?, waitForListing: Bool) async {
        let t0 = Date()
        while Date().timeIntervalSince(t0) < StageRelease.afterLook {
            try? await Task.sleep(for: .milliseconds(Int(StageRelease.afterPoll * 1000)))
            if placement?.windowID == p.windowID || catalog.stagedWindowID == p.windowID || catalog.activeWindowID == p.windowID { return }
            let listed = WindowSizer.liveBounds(of: p.windowID)
            switch StageRelease.afterRemoval(listed: listed, settled: settled, home: p.originalFrame,
                                             waitForListing: waitForListing) {
            case .stay: continue
            case .gone: return
            case .putBack:
                let ok = sizer.restore(p)
                print((ok ? "Put \(p.appName) — \(p.title) back at \(Self.fmt(p.originalFrame))"
                          : "Could not put \(p.appName) — \(p.title) back at \(Self.fmt(p.originalFrame))")
                      + ": macOS had moved it to \(listed.map(Self.fmt) ?? "?") as AppShare's display went.")
                Stats.shared.bump("vd.putBack")
                return
            }
        }
    }

    /// The window server tore the display down (sleep, another display arriving). The object is
    /// dead; the window is already on some real display, so put it where it belongs.
    private func lost(generation gen: Int) {
        guard gen == generation, let lostDisplay = display else { return }   // destroy() may fire this too; ignore our own
        let exactOrdinaryCapture = usesOrdinaryWindowAllowlist
        onLosing?(lostDisplay, gen)
        display = nil
        scDisplay = nil
        releaseWindow()
        Stats.shared.bump("vd.lost")
        onLost?(exactOrdinaryCapture)
    }

    /// Restores and removes a display only while it is still the one this attempt created.
    /// A nil placement still removes that display. A replacement's display and window are left alone.
    /// The display never goes in the same step as the restore: a scoped window this attempt moved, or one
    /// sent home from this display just before, is off it or the deadline has passed first (`releaseOwnedHome`,
    /// under this attempt's token). A pause or a lock reading that cancels the prepare takes no token, so the
    /// attempt waits itself; Stop or a withdrawal that takes the token ends this wait and finishes with its own.
    private func abandonAttempt(display owned: VirtualDisplay?, generation ownedGen: Int, token ownedToken: UUID,
                                owner: WindowSizer.Placement?) async {
        let sameWindow: Bool
        if let current = placement {
            guard let owner else { return }
            sameWindow = current.windowID == owner.windowID && current.element === owner.element
        } else {
            sameWindow = true
        }
        guard HeadlessWindowPolicy.prepareMayDestroy(prepareToken: ownedToken, stageToken: stageToken) else { return }
        guard let owned, HeadlessWindowPolicy.mayReleaseAcquired(
            attemptToken: ownedToken, stageToken: stageToken,
            sameObject: display === owned, sameGeneration: generation == ownedGen, sameWindow: sameWindow) else { return }
        await releaseOwnedHome(display: owned, generation: ownedGen, window: owner?.windowID,
                               requireWindow: placement != nil, token: ownedToken)
        // A dead object has no window to wait for and is still this attempt's to drop.
        if display === owned, generation == ownedGen, stageToken == ownedToken, !owned.isAlive { destroyDisplay() }
    }

    /// Last resort from `atexit`, on any thread, with no main-actor state: the window's element and
    /// original frame were snapshotted when it was placed. The display dies with the process.
    nonisolated static func emergencyRestore() {
        guard let snapshot = EmergencySnapshot.take() else { return }
        let (element, frame, positionOnly) = snapshot
        var origin = frame.origin, size = frame.size
        guard let pos = AXValueCreate(.cgPoint, &origin) else { return }
        AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, pos)
        if HeadlessWindowPolicy.restoreWritesSize(positionOnly: positionOnly), let sz = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, sz)
        }
        AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, pos)
    }
}

/// The staged window's way home, readable from any thread at exit. Not on the main actor on
/// purpose: `atexit` handlers run wherever `exit` was called.
private enum EmergencySnapshot {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var value: (AXUIElement, CGRect, Bool)?

    static func set(_ v: (AXUIElement, CGRect, Bool)?) { lock.lock(); value = v; lock.unlock() }
    static func take() -> (AXUIElement, CGRect, Bool)? { lock.lock(); defer { value = nil; lock.unlock() }; return value }
}
