import Foundation
import Network
import ObjectiveC
import UIKit
import StreamProtocol

// Viewport reporting: the stream panel's size in points and the text scale the user picked with
// the Aa button. The host resizes the Mac window to match (milestone 3's fallback path; see
// `Viewport` for what the scale means). `StreamScreen` decides when to call this.
//
// The same message carries the local-cursor flag: whether this client draws its own pointer, so
// the host leaves the Mac cursor out of the video. The display view reports hidden ↔ shown
// through `setLocalCursor`. Everything here is main thread.
extension StreamClient {
    /// Tell the host how big the stream panel is and how the Mac window should be sized to it.
    /// A viewport that leaves `localCursor` nil (StreamScreen measures panels and knows nothing
    /// about pointers) gets the current flag filled in, so a rotation or an Aa change never puts
    /// the Mac cursor back under a client-drawn one. Remembers what went out in `lastViewport`.
    /// Held to what a Mac takes (ViewportBounds.held: each side 1 to 16384 points, a scale 0.25 to 4),
    /// so no Mac refuses it; a panel not measured yet sends nothing. A no-op on the wire without a
    /// connection. Main thread.
    func sendViewport(_ requested: Viewport) {
        guard var measured = ViewportBounds.held(requested) else { return }
        // Cadence choices are explicit one-shot requests and are never retained with geometry.
        measured.scopedFrameRate = nil
        if measured.localCursor == nil { measured.localCursor = localCursorState.wanted }
        if virtualDesktopConnection === connection {
            var panel = measured
            panel.virtualDesktopTurn = virtualDesktopTurn
            panel.virtualDesktopCustom = false
            panel.fitSharedWindow = nil
            measuredPanel = panel
            var outgoing = panel
            if let size = virtualDesktopCustomSize {
                outgoing.width = size.width
                outgoing.height = size.height
                outgoing.scale = 1
                outgoing.virtualDesktopCustom = true
            }
            lastViewport = panel
            if !sceneInFront {
                viewportHeld = panel
                return
            }
            guard let owner = connection, connected, sceneInFront else { return }
            let message = StreamMessage(kind: .viewport, timestamp: Date().timeIntervalSince1970,
                                        isKeyframe: false, payload: Wire.encode(outgoing))
            _ = sessionLink.sendOnCurrent(message.serialized(), connection: owner)
            return
        }
        var v = measured
        v.virtualDesktopTurn = nil
        v.virtualDesktopCustom = nil
        // Geometry from an offscreen layout waits until AppShare's window is back in front
        // (`pictureBackInSill`).
        if !sceneInFront {
            viewportHeld = v
            return
        }
        lastViewport = v
        if v.fitSharedWindow == true, let owner = scopedViewportConnection, connection === owner {
            guard connected, sceneInFront else { return }
            let message = StreamMessage(kind: .viewport, timestamp: Date().timeIntervalSince1970,
                                        isKeyframe: false, payload: Wire.encode(v))
            // A queued general send can follow a network handoff. A fit must stay on the
            // connection that advertised it; a fence retry always uses the latest geometry.
            scopedViewportNeedsRetry = !sessionLink.sendOnCurrent(message.serialized(), connection: owner)
            return
        }
        scopedViewportNeedsRetry = false
        v.fitSharedWindow = nil
        send(.viewport, payload: Wire.encode(v))
    }

    func updateScopedViewport(_ list: WindowList, from owner: NWConnection, unlocked: Bool) {
        let pairedHome: Bool
        if case .saved? = session?.home { pairedHome = true } else { pairedHome = false }
        guard session?.route.isRemote == true || pairedHome,
              unlocked, list.scopedWindow == true, list.scopedViewport == 1, list.active != .desktop else {
            scopedViewportConnection = nil
            scopedViewportNeedsRetry = false
            return
        }
        guard scopedViewportConnection !== owner else { return }
        scopedViewportConnection = owner
        if let latest = lastViewport, latest.fitSharedWindow == true { sendViewport(latest) }
    }

    func retryScopedViewport() {
        guard scopedViewportNeedsRetry, let latest = lastViewport else { return }
        sendViewport(latest)
    }

    /// Say whether this client draws its own pointer: true takes the Mac cursor out of the video,
    /// false puts it back. Re-sends `lastViewport` with the flag, 200 ms after the last call, since
    /// Pencil hover and touch can flip the pointer several times a second and each viewport makes
    /// the host re-check the window. Nothing goes out when the host already has this value, or
    /// before any viewport has been sent (the first `sendViewport` then carries it). Main thread.
    func setLocalCursor(_ wanted: Bool) {
        let state = localCursorState
        state.wanted = wanted
        state.pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.localCursorState.pending = nil
            // The newest viewport: one held while the picture showed only in Picture in Picture, else the last sent.
            guard var v = self.viewportHeld ?? self.lastViewport, (v.localCursor ?? false) != wanted else { return }
            v.localCursor = wanted
            self.sendViewport(v)
        }
        state.pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.localCursorDebounce, execute: work)
    }

    /// Fit uses the panel. A custom size is one of the host's bounded choices, sent only on this connection.
    func setVirtualDesktopCustom(width: Double?, height: Double?) {
        guard virtualDesktopConnection === connection else { return }
        if let width, let height,
           Self.virtualDesktopCustomChoices.contains(where: { $0.width == width && $0.height == height }) {
            virtualDesktopCustomSize = (width, height)
        } else {
            virtualDesktopCustomSize = nil
        }
        if let latest = measuredPanel ?? lastViewport { sendViewport(latest) }
    }

    /// Quarter turns of this client's own window, sent only on a Virtual Desktop catalog.
    /// Reads this stream client's attached window scene (not another window's scene in
    /// multi-window sessions) and maps UIKit's interface orientation to Galaxy's wire turns.
    var virtualDesktopTurn: Int {
        if let scene = owningViewerScene {
            return DuoPosture.virtualDesktopTurn(
                owningSceneOrientation: Self.interfaceOrientation(scene.effectiveGeometry.interfaceOrientation),
                connectedSceneOrientations: []
            )
        }
        let connected = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .map { Self.interfaceOrientation($0.effectiveGeometry.interfaceOrientation) }
        return DuoPosture.virtualDesktopTurn(owningSceneOrientation: nil, connectedSceneOrientations: connected)
    }

    private static func interfaceOrientation(_ orientation: UIInterfaceOrientation) -> DuoPosture.InterfaceOrientation {
        switch orientation {
        case .portrait: return .portrait
        case .portraitUpsideDown: return .portraitUpsideDown
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        case .unknown: return .unknown
        @unknown default: return .unknown
        }
    }

    private static let localCursorDebounce: TimeInterval = 0.2

    /// Whether Aa's ruler has Off (`TextScale.offersOff`): not while the window streams on the Mac's
    /// virtual display, by the running stream the Mac reports while a window streams (Virtual Display
    /// can be on while the window streams in place), else by the Mac's Virtual Display setting as this
    /// device knows it. Every bar's Aa asks here.
    var textScaleOffersOff: Bool {
        TextScale.offersOff(virtualDisplay: settings.displayed?.virtualDisplay, streaming: active,
                            onVirtualDisplay: settings.host?.stream?.onVirtualDisplay)
    }

    /// Whether Aa can be used now: only while a window streams (`TextScale.selectable`; Noah,
    /// 2026-10-29). Every bar's Aa asks here, and the harness's `-SillScaleOpen`.
    var textScaleSelectable: Bool { TextScale.selectable(streaming: active) && !lockView }

    /// What VoiceOver hears after a dimmed Aa: in the off-console view no window is sized (docs/off-console-plan.md).
    var textScaleUnavailableHint: String { lockView ? LockedMac.viewTextScaleHint : TextScale.unavailableHint }

    /// The session ended (`tearDown`): its last viewport and a pointer re-send still waiting go with
    /// it, so neither reaches the next connection, whose stream screen sends a viewport of its own
    /// once connected. The pointer flag stays, for that viewport to carry. Main thread.
    func forgetViewport() {
        localCursorState.pending?.cancel()
        localCursorState.pending = nil
        lastViewport = nil
        measuredPanel = nil
        viewportHeld = nil
        scopedViewportConnection = nil
        scopedViewportNeedsRetry = false
        clearScopedFrameRate()
    }

    /// The rate the host should stream at for this session's screen: its ceiling (`screenMaximumFPS`:
    /// 120 on ProMotion iPads and iPhones, 60 on the iPad mini and other 60 Hz panels), or 60 while
    /// Low Power Mode is on, which caps the panel at 60 anyway, or while `remote` (away from home
    /// through a VPN or over the internet: `RemoteRoute.capsFrameRate`). `StreamScreen` re-sends the
    /// viewport when the ceiling changes (this window moved to another screen, or the screen's mode
    /// changed) and the host restarts its capture and encoder at the new rate. A LAN device at 120
    /// beside a remote one still keeps the shared stream at 120.
    func wantedFPS(remote: Bool = false) -> Int {
        ScreenRatePolicy.wanted(ceiling: screenMaximumFPS,
                                lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                                remote: remote)
    }

    /// This session is away from home through a VPN or over the internet, so it asks for 60 fps.
    var awayCapsFrameRate: Bool { remoteRoute?.capsFrameRate ?? false }

    /// The screen rate before this session's window attaches (and the fallback when no owning scene
    /// is known): the app's foreground-active connected scene's screen, else its first scene's, else
    /// 60. This is the single-window rule `screenMaximumFPS` used before issue #209.
    static func initialScreenMaximumFPS() -> Int {
        resolveScreenMaximumFPS(owning: nil)
    }

    /// Re-reads `screenMaximumFPS` from this session's own window's screen (`owningViewerScene`,
    /// through `MacMenuHub`) and the connected scenes. Publishes a change so the viewport and the
    /// Settings footnote follow it, and updates the sound's playout refresh. Main thread.
    func refreshScreenMaximumFPS() {
        let next = Self.resolveScreenMaximumFPS(owning: owningViewerScene?.screen.maximumFramesPerSecond)
        guard next != screenMaximumFPS else { return }
        screenMaximumFPS = next
        sound.setRefresh(1 / Double(next))
    }

    /// This session's screen ceiling: its own window's screen first, then a foreground-active
    /// connected scene, then the first connected scene, at least 30, 60 with no scene. DEBUG
    /// `-SillScreenFPS 120` stands in for a ProMotion screen on a 60 Hz simulator (S8).
    private static func resolveScreenMaximumFPS(owning: Int?) -> Int {
        #if DEBUG
        let forced = UserDefaults.standard.integer(forKey: "SillScreenFPS")
        if forced > 0 { return forced }
        #endif
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let active = scenes.first { $0.activationState == .foregroundActive }
        return ScreenRatePolicy.maximum(owning: owning,
                                        foregroundActive: active?.screen.maximumFramesPerSecond,
                                        firstConnected: scenes.first?.screen.maximumFramesPerSecond)
    }

    /// The session's screen can change when its window moves between screens (Stage Manager's
    /// external display), a screen's mode changes, or scenes connect, leave or activate (issue
    /// #209). A scene's screen move has no public notification, so a one-second check catches it
    /// too; `refreshScreenMaximumFPS` only publishes an actual change. From init, main thread.
    func observeScreenRate() {
        let center = NotificationCenter.default
        for name in [UIScreen.modeDidChangeNotification, UIScene.willConnectNotification,
                     UIScene.didDisconnectNotification, UIScene.didActivateNotification,
                     UIScene.willDeactivateNotification, UIApplication.didBecomeActiveNotification,
                     UIWindow.didBecomeKeyNotification, UIWindow.didBecomeVisibleNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.refreshScreenMaximumFPS()
            }
        }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.refreshScreenMaximumFPS()
        }
        RunLoop.main.add(timer, forMode: .common)
        screenRateTimer = timer
    }
}

/// `setLocalCursor`'s bookkeeping. An extension cannot add stored properties, so it hangs off the
/// client as an associated object. Main thread only.
private final class LocalCursorState {
    /// The latest request, sent or not; what `sendViewport` fills in. nil until the pointer first shows.
    var wanted: Bool?
    /// The debounced re-send, if one is waiting.
    var pending: DispatchWorkItem?
}

private var localCursorStateKey: UInt8 = 0

private extension StreamClient {
    var localCursorState: LocalCursorState {
        if let state = objc_getAssociatedObject(self, &localCursorStateKey) as? LocalCursorState { return state }
        let state = LocalCursorState()
        objc_setAssociatedObject(self, &localCursorStateKey, state, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return state
    }
}
