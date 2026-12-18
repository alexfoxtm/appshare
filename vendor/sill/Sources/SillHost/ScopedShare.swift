import AppKit
import Network
import ScreenCaptureKit
import StreamProtocol

@MainActor
final class ScopedWindowShare {
    let publication: ScopedPublication.Grant
    let connection: NWConnection
    let source: StreamSource
    let window: SCWindow
    private(set) var info: WindowInfo
    let process: NSRunningApplication
    let launched: WindowOwnerLaunch
    /// Generation 2's exact choice: the device picked this window from the Mac's frozen list, and
    /// scoped input is bound to it. Nil for every ordinary share and for generation 1.
    let singleWindowVersion: Int?
    /// The bounds the share is bound to (picture, input, liveness). Changes only when AppShare itself refits the
    /// window to the recipient's viewport (`fitSharedWindow`), to the bounds read back from the window server.
    var frame: CGRect {
        didSet {
            info.width = Int(frame.width.rounded())
            info.height = Int(frame.height.rounded())
        }
    }
    /// The exact Accessibility element of the window (`WindowSizer.scopedElement`), for refits; nil without one.
    var fitElement: AXUIElement?
    /// An AX resize can still take effect after its call returned or its settle was interrupted.
    var pendingFitUntil: ContinuousClock.Instant?
    /// AppShare selected Normal from Maximized. Restore the style only from the last frame AppShare can account for.
    var iTermFitFrame: CGRect?
    enum ITermRestorePress { case awaitingMark, timedOut }
    /// AXPress may take effect after a timeout. Keep ownership until the Maximized mark is confirmed.
    var iTermRestorePress: ITermRestorePress?
    /// A refit is under way: input waits and the liveness watch does not judge the bounds until it lands.
    var refitting = false
    /// Another viewport came while a refit ran: one more refit follows it, to the newest.
    var refitAgain = false
    /// Viewer switched to another mobile app: capture, mic, audio and input are paused for up to 5 min.
    var backgroundPaused = false
    var pausedDefaultInputFromPicker: Bool?
    var wasPublished = false
    var awayVideoTarget: AwayVideoQuality.Target?
    var awayVideoProbing = false
    var fullFrameRate = false
    var appliedAwayVideoTarget: AwayVideoQuality.Target?
    var captureEpoch: UUID?
    /// A capture the exact window outlived: the epoch that was lost, if one was installed. Set when a
    /// loss (or a background return) finds the window off screen or unknown, and taken by the
    /// liveness watch once the window is back, which restarts capture then, never against stale bounds.
    struct CaptureResume: Equatable { var lostEpoch: UUID? }
    var captureResumePending: CaptureResume?
    /// What the device was last told about its window's wait (#390): a named reason, or that the
    /// look could not name one. Nil when the window is live or nothing was told yet. The liveness
    /// watch and the capture loss share it, so one wait is one message.
    enum WindowWaitReport: Equatable {
        case reason(SharedWindowWait.Reason)
        case unreadable
    }
    var reportedWindowWait: WindowWaitReport?

    let audioDisplay: SCDisplay?
    var usesPanelPointer = false
    var panelScrollStroke: ScopedScroll.Stroke?
    var actions: ScopedAXActions?
    /// Kind 219's native slider adjustment in the adapter's exact window (`ScopedSliderSession`), replaced with it.
    var slider: ScopedSliderSession<AXUIElement>?
    /// A retry of the exact window match for a missing adapter is under way (`recoverScopedAdapter`).
    var recoveringAdapter = false
    var focusedKeyboard: ScopedFocusedKeyboard?
    /// The live drag of Claude's sidebar divider (`WindowList.scopedDivider`, kind 205); nil for any other app.
    var divider: ScopedDividerDriver?
    var taskUI: ScopedTaskUI?
    var pointerRequested = false
    var terminalRequested = false
    var terminalBinding: ITermBinding<ITermSessionInput>?
    var terminal: ITermSessionInput? { terminalBinding?.input }
    /// A terminal-grid session whose exact iTerm session resolved. The scoped fit leaves that window
    /// at the device's area (`ScopedWindowFit`). A glyph grid has no responsive breakpoint, and a
    /// shorter viewport from the on-screen keyboard must stay 1:1. The request alone is not enough:
    /// a share whose session failed to resolve is pointer control and takes the desktop layout.
    /// `terminalRequested` stays for the setup note and `terminalInput` 0. Losing the session
    /// mid-share does not refit by itself: the next fit, a viewport change or the next share, reads
    /// this again and the window keeps its size until then.
    var terminalSession: Bool { terminal != nil }
    var routesInputToField: Bool {
        actions?.fieldEditor?.hasFieldSelection == true || actions?.inlineEditor?.grant != nil
    }
    var lastScroll: TimeInterval = 0
    var siblings: [WindowInfo] = []
    var follow = CatalogWindows.ScopedFollow()
    var switchingSibling = false
    var switchFailurePending = false
    /// A hang report that waited out a switch still holding the share: the switch's settle runs it
    /// again, and it rechecks the encoder, the grant, consent and the link before it acts.
    var hangPending: HEVCEncoder?
    var siblingClick: (windowOrder: [UInt32], focus: WindowSizer.Focus?)?
    var lastClick: TimeInterval = 0
    var nextInputNotice: TimeInterval = 0
    var nextSoundCheck: TimeInterval = 0
    var lastKeyframe: TimeInterval = 0
    var siblingPreviewsEnabled = false
    var previewTask: Task<Void, Never>?
    var previewStartedAt: TimeInterval?

    init?(window: SCWindow, choice: ScopedWindowChoice, connection: NWConnection, clipboard: Bool, microphone: Bool, control: Bool,
          appAudio: Bool = false, audioDisplay: SCDisplay? = nil, singleWindowScope: UUID? = nil,
          singleWindowVersion: Int? = nil) {
        guard let pid = window.owningApplication?.processID,
              pid == choice.owner.processIdentifier, !choice.owner.isTerminated,
              let app = NSRunningApplication(processIdentifier: pid), choice.launched.matches(app) else { return nil }
        self.window = window
        self.info = choice.info
        self.connection = connection
        self.source = .window(window.windowID)
        self.process = app
        self.launched = choice.launched
        self.singleWindowVersion = singleWindowScope == nil ? nil : singleWindowVersion
        self.frame = window.frame
        self.audioDisplay = audioDisplay
        self.publication = .init(generation: singleWindowScope ?? UUID(), recipient: ObjectIdentifier(connection),
                                 clipboard: clipboard, microphone: microphone, control: control,
                                 appAudio: appAudio, singleWindowID: singleWindowScope == nil ? nil : window.windowID)
    }

    func liveBounds() -> CGRect? {
        guard !process.isTerminated, !process.isHidden else { return nil }
        return Self.liveBounds(windowID: window.windowID, pid: process.processIdentifier, launch: launched)
    }

    /// Whether the window server still has this exact window at the frame the grant was made from:
    /// on screen at its live bounds, or off it (minimized, another Space, a hidden app) at the
    /// bounds it still reports, when it reports any. A closed window or a failed read does not match.
    func boundsMatchForGrant() -> Bool {
        switch windowPresence() {
        case .live(let bounds): return bounds == frame
        case .offscreen(let bounds): return bounds == nil || bounds == frame
        case .closed, .unknown: return false
        }
    }

    nonisolated static func liveBounds(windowID: UInt32, pid: pid_t, launch: WindowOwnerLaunch) -> CGRect? {
        presence(windowID: windowID, pid: pid, launch: launch).liveBounds
    }

    /// This share's window now, for the paths that keep, rebind or end it.
    func windowPresence() -> CatalogWindows.ScopedPresence {
        guard !process.isTerminated else { return .closed }
        return Self.presence(windowID: window.windowID, pid: process.processIdentifier, launch: launched)
    }

    /// Why the picture waits for one off-screen look (#390): the app hidden, Accessibility's
    /// minimized answer for this window, else another Space. Nil while it is live, closed or not
    /// yet judged.
    func windowWaitReason(_ presence: CatalogWindows.ScopedPresence) -> CatalogWindows.WaitReason? {
        guard !process.isTerminated else { return nil }
        return CatalogWindows.waitReason(presence, appHidden: process.isHidden,
                                         minimized: process.isHidden ? nil : WindowSizer.isMinimized(window))
    }

    /// The selected window's row, by its exact id and owner process: on screen, off it (minimized,
    /// another Space, a hidden app), closed, or unknown when the window server cannot be read. A
    /// launcher's window is never another window of the app: the id, the owner and the process
    /// launch all have to match. This is the one judge every caller uses, the send queue too.
    nonisolated static func presence(windowID: UInt32, pid: pid_t,
                                     launch: WindowOwnerLaunch) -> CatalogWindows.ScopedPresence {
        guard let running = NSRunningApplication(processIdentifier: pid) else { return .unknown }
        guard launch.matches(running) else { return .closed }
        guard let values = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]] else {
            return .unknown
        }
        guard let info = values.first(where: { ($0[kCGWindowNumber as String] as? UInt32) == windowID }) else {
            return .closed
        }
        guard let owner = info[kCGWindowOwnerPID as String] as? pid_t else { return .unknown }
        guard owner == pid else { return .closed }
        let bounds = (info[kCGWindowBounds as String] as? [String: Any])
            .flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }
        let presence = CatalogWindows.scopedPresence(listed: true,
                                                     onScreen: (info[kCGWindowIsOnscreen as String] as? Bool) == true,
                                                     bounds: bounds)
        // A hidden app's window is off screen even if the window server still claims it is on screen.
        guard running.isHidden, case .live(let live) = presence else { return presence }
        return .offscreen(live)
    }
}

package struct ScopedWindowChoice: Identifiable {
    package let info: WindowInfo
    let owner: NSRunningApplication
    let launched: WindowOwnerLaunch
    package var id: UInt32 { info.id }
    package var applicationURL: URL? { owner.bundleURL }
}

package struct ScopedRecipientChoice: Identifiable {
    let connection: NWConnection
    let fingerprint: Data
    package let label: String
    package var id: ObjectIdentifier { ObjectIdentifier(connection) }
}
