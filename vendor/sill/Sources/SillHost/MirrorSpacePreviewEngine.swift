import ApplicationServices
import CoreGraphics
import Foundation
import ImageIO
import ScreenCaptureKit
import StreamProtocol

/// Composes one picture per Space the live Mirror stream is not showing, and hands the JPEG to the caller.
///
/// The caller sends it. This type does not publish the window list and does not ask for a keyframe.
/// One capture pass runs at a time. Cancelling a pass keeps its slot until that pass has returned.
/// A screenshot uses the thumbnail path's timeout. The first one that does not return ends the pass,
/// and a picture that arrives after that pass ended is not stored. A pass that is no longer for the
/// live grant sends nothing.
@MainActor
final class MirrorSpacePreviewEngine {
    struct Desk {
        var displayUUID: String
        var bounds: CGRect
        var current: String
        var ids: [String]
        /// This display is the one Full Screen Mirror is streaming.
        var streamed: Bool
    }

    private var store = MirrorSpacePreviews.Store()
    private var task: Task<Void, Never>?
    private var audience: ObjectIdentifier?
    private var pass = MirrorSpacePreviews.Pass()
    private var returnSeen = 0
    private var returnApplied = 0

    func reset() {
        pass.cancel()
        task?.cancel()
        if task == nil { pass.finish() }
        store.reset()
        audience = nil
        returnApplied = returnSeen
    }

    /// The viewer cleared its pictures and asked once. The next due pass sends each one again.
    func viewerReturned() {
        returnSeen += 1
    }

    func consider(recipient: ObjectIdentifier, flagged: Bool, holdsGrant: Bool, locked: Bool, switching: Bool,
                  now: TimeInterval, desks: [Desk], live: @escaping @MainActor () -> Bool,
                  send: @escaping @MainActor (Data) -> Void) {
        if audience != recipient {
            store.reset()
            audience = recipient
        }
        if returnSeen != returnApplied {
            store.forgetSent()
            returnApplied = returnSeen
        }
        let grantDisplay = desks.first(where: \.streamed)?.displayUUID
        let pictured = desks.filter { MirrorSpacePreviews.admits(pictureDisplay: $0.displayUUID, grantDisplay: grantDisplay) }
        let catalog = Set(pictured.flatMap { desk in desk.ids.map { MirrorSpacePreviews.Store.key(display: desk.displayUUID, space: $0) } })
        store.retain(catalog)
        let open = MirrorSpacePreviews.Decision(flagged: flagged, holdsGrant: holdsGrant, locked: locked,
                                                switching: switching, secondsSinceRefresh: nil, bytesChanged: true)
        var listed: [MirrorSpacePreviews.Desk] = []
        for desk in pictured {
            for space in desk.ids {
                listed.append(.init(display: desk.displayUUID, space: space, streamed: desk.streamed && space == desk.current))
            }
        }
        let due = Set(MirrorSpacePreviews.due(desks: listed, store: store, now: now, decision: open))
        guard !due.isEmpty, live() else { return }
        guard let token = pass.start() else { return }
        let snapshot = pictured
        let job = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.capture(desks: snapshot, due: due, passStarted: now, token: token, live: live, send: send)
            // A later pass cannot start until finish, so this task is still the current one.
            self.task = nil
            self.pass.finish()
        }
        task = job
    }

    private func capture(desks: [Desk], due: Set<String>, passStarted: TimeInterval, token: MirrorSpacePreviews.Pass.Token,
                         live: @MainActor () -> Bool, send: @MainActor (Data) -> Void) async {
        guard pass.current(token), live() else { return }
        let content = await WindowCatalog.shareableContent(excludingDesktopWindows: false, onScreenWindowsOnly: false, timeout: 2)
        guard pass.current(token), live() else { return }
        let windows = content?.windows ?? []
        let minimized = MinimizedMarks.marks(pids: Set(windows.compactMap { $0.owningApplication?.processID }))
        var placed: [(window: SCWindow, order: Int, spaces: [String])] = []
        for (order, window) in windows.enumerated() {
            let pid = window.owningApplication?.processID ?? 0
            guard window.windowLayer == 0, !WindowCatalog.isOwn(window),
                  window.frame.width > 0, window.frame.height > 0,
                  !MirrorSpacePreviews.hides(pid: pid, windowID: window.windowID, marks: minimized) else { continue }
            placed.append((window, order, MirrorSpaces.spaces(for: window.windowID)))
        }
        var shots: [CGWindowID: CGImage?] = [:]
        for desk in desks {
            for space in desk.ids {
                let key = MirrorSpacePreviews.Store.key(display: desk.displayUUID, space: space)
                guard due.contains(key), pass.current(token), live() else { continue }
                let streamed = desk.streamed && space == desk.current
                guard !streamed else { continue }
                let chosen = placed.filter { $0.spaces.contains(space) }.prefix(MirrorSpacePreviews.windowCap)
                var images: [CGImage?] = []
                var frames: [MirrorSpacePreviews.Window] = []
                for item in chosen {
                    guard pass.current(token), live() else { return }
                    let image: CGImage?
                    if let cached = shots[item.window.windowID] {
                        image = cached
                    } else {
                        let fetched = await captureShot(item.window)
                        switch MirrorSpacePreviews.ShotBudget.decide(returned: !fetched.hung,
                                                                      passCurrent: pass.current(token) && live(),
                                                                      hasImage: fetched.image != nil) {
                        case .endPass:
                            pass.cancel()
                            return
                        case .discard:
                            return
                        case .blank, .keep:
                            let taken = fetched.image
                            shots[item.window.windowID] = taken
                            image = taken
                        }
                    }
                    guard pass.current(token), live() else { return }
                    images.append(image)
                    frames.append(.init(frame: item.window.frame, minimized: false, order: item.order))
                }
                guard let composed = MirrorSpacePreviews.compose(images: images, windows: frames, display: desk.bounds,
                                                                 card: MirrorSpacePreviews.card, background: nil),
                      let jpeg = MirrorSpacePreviews.jpegData(composed, maxBytes: MirrorWorkspacePreview.maxBytes - MirrorWorkspacePreview.prefixBytes),
                      let display = UUID(uuidString: desk.displayUUID), let spaceID = UInt64(space), spaceID > 0,
                      let payload = MirrorWorkspacePreview.encode(display: display, space: spaceID, jpeg: jpeg) else {
                    if pass.current(token) { store.touch(key, at: MirrorSpacePreviews.refreshStamp(produced: ProcessInfo.processInfo.systemUptime, passStarted: passStarted)) }
                    continue
                }
                guard pass.current(token), live() else { return }
                let produced = MirrorSpacePreviews.refreshStamp(produced: ProcessInfo.processInfo.systemUptime, passStarted: passStarted)
                if store.changed(key, bytes: jpeg) {
                    store.store(key, bytes: jpeg, at: produced)
                    send(payload)
                } else {
                    store.touch(key, at: produced)
                }
            }
        }
    }

    private enum Fetch {
        case ready(CGImage)
        case empty
        case hung

        var hung: Bool {
            if case .hung = self { return true }
            return false
        }

        var image: CGImage? {
            if case .ready(let image) = self { return image }
            return nil
        }
    }

    /// `boundedPreviewJPEG` is the thumbnail path's timed capture. A late framework callback is
    /// dropped there, before this returns, so it cannot reach a newer pass or the store.
    private func captureShot(_ window: SCWindow) async -> Fetch {
        let shot = await WindowCatalog.boundedPreviewJPEG(for: window, fitting: MirrorSpacePreviews.card,
                                                          rejectBlank: true, timeout: MirrorSpacePreviews.ShotBudget.timeout)
        if shot.timedOut { return .hung }
        guard let jpeg = shot.jpeg, let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return .empty }
        return .ready(image)
    }
}

@_silgen_name("_AXUIElementGetWindow")
private func axElementWindowID(_ element: AXUIElement, _ identifier: UnsafeMutablePointer<CGWindowID>) -> AXError

/// Minimized windows on an inactive Space are not marked by ScreenCaptureKit. Accessibility is asked
/// once per pass. A minimized window is skipped by its pid and window id. No id, or no Accessibility
/// permission, leaves the window to the blank-capture rejection. The frame is not compared.
private enum MinimizedMarks {
    static func marks(pids: Set<pid_t>) -> [MirrorSpacePreviews.WindowMark] {
        guard AXIsProcessTrusted() else { return [] }
        var marks: [MirrorSpacePreviews.WindowMark] = []
        for pid in pids where pid > 0 {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.15)
            var raw: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &raw) == .success,
                  let windows = raw as? [AXUIElement] else { continue }
            for window in windows.prefix(64) {
                AXUIElementSetMessagingTimeout(window, 0.15)
                var minimized: CFTypeRef?
                guard AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimized) == .success,
                      (minimized as? Bool) == true else { continue }
                var id: CGWindowID = 0
                guard axElementWindowID(window, &id) == .success, id != 0 else { continue }
                marks.append(.init(pid: pid, windowID: id))
            }
        }
        return marks
    }
}
