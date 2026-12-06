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

    /// The rate the host should stream at for this device: the panel's ceiling (120 on ProMotion
    /// iPads and iPhones, 60 on the iPad mini and other 60 Hz panels), or 60 while Low Power Mode
    /// is on, which caps the panel at 60 anyway, or while `remote` (away from home through a VPN or
    /// over the internet: `RemoteRoute.capsFrameRate`). `StreamScreen` re-sends the viewport when
    /// the first two change, and the host restarts its capture and encoder at the new rate. A LAN
    /// device at 120 beside a remote one still keeps the shared stream at 120.
    static func wantedFPS(remote: Bool = false) -> Int {
        let ceiling = screenMaximumFPS()
        let rate = ProcessInfo.processInfo.isLowPowerModeEnabled ? min(60, ceiling) : ceiling
        return remote ? min(60, rate) : rate
    }

    /// This session is away from home through a VPN or over the internet, so it asks for 60 fps.
    var awayCapsFrameRate: Bool { remoteRoute?.capsFrameRate ?? false }

    /// The fastest rate this device's screen shows, Low Power Mode aside: 120 on ProMotion, 60 on
    /// the iPad mini and other 60 Hz panels. The Settings panel's frame rate note tells the two
    /// reasons for a 60 fps stream apart with it.
    static func screenMaximumFPS() -> Int {
        #if DEBUG
        // `-SillScreenFPS 120`: the simulator's 60 Hz screen stands in for a ProMotion one, so the
        // 60 fps request away from home and its footnote can be checked there (S8).
        let forced = UserDefaults.standard.integer(forKey: "SillScreenFPS")
        if forced > 0 { return forced }
        #endif
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        // `connectedScenes` is unordered: prefer the scene the user is looking at.
        let screen = (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.screen
        return max(30, screen?.maximumFramesPerSecond ?? 60)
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
