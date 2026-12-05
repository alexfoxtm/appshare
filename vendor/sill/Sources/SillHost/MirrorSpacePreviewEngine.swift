import ApplicationServices
import CoreGraphics
import Foundation
import ImageIO
import ScreenCaptureKit
import StreamProtocol

/// Composes one picture per Space the live Mirror stream is not showing, and hands the JPEG to the caller.
///
/// The caller sends it. This type does not publish the window list and does not ask for a keyframe.
/// One capture pass runs at a time. A pass that is no longer for the live grant sends nothing and
/// leaves the stored bytes for the next grant to replace.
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
    private var generation = 0

    func reset() {
        generation += 1
        task?.cancel()
        task = nil
        store.reset()
        audience = nil
    }

    func consider(recipient: ObjectIdentifier, flagged: Bool, holdsGrant: Bool, locked: Bool, switching: Bool,
                  now: TimeInterval, desks: [Desk], live: @escaping @MainActor () -> Bool,
                  send: @escaping @MainActor (Data) -> Void) {
        if audience != recipient {
            store.reset()
            audience = recipient
        }
        let catalog = Set(desks.flatMap { desk in desk.ids.map { MirrorSpacePreviews.Store.key(display: desk.displayUUID, space: $0) } })
        store.retain(catalog)
        let open = MirrorSpacePreviews.Decision(flagged: flagged, holdsGrant: holdsGrant, locked: locked,
                                                switching: switching, secondsSinceRefresh: nil, bytesChanged: true)
        var listed: [MirrorSpacePreviews.Desk] = []
        for desk in desks {
            for space in desk.ids {
                listed.append(.init(display: desk.displayUUID, space: space, streamed: desk.streamed && space == desk.current))
            }
        }
        let due = Set(MirrorSpacePreviews.due(desks: listed, store: store, now: now, decision: open))
        guard !due.isEmpty, task == nil, live() else { return }
        let token = generation
        let snapshot = desks
        let job = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.capture(desks: snapshot, due: due, now: now, token: token, live: live, send: send)
            if self.generation == token, self.task != nil { self.task = nil }
        }
        task = job
    }

    private func capture(desks: [Desk], due: Set<String>, now: TimeInterval, token: Int,
                         live: @MainActor () -> Bool, send: @MainActor (Data) -> Void) async {
        guard generation == token, live() else { return }
        let content = await WindowCatalog.shareableContent(excludingDesktopWindows: false, onScreenWindowsOnly: false, timeout: 2)
        guard generation == token, live() else { return }
        let windows = content?.windows ?? []
        let minimized = MinimizedMarks.frames(pids: Set(windows.compactMap { $0.owningApplication?.processID }))
        var placed: [(window: SCWindow, order: Int, spaces: [String])] = []
        for (order, window) in windows.enumerated() {
            guard window.windowLayer == 0, !WindowCatalog.isOwn(window),
                  window.frame.width > 0, window.frame.height > 0,
                  !MinimizedMarks.matches(window.frame, minimized) else { continue }
            placed.append((window, order, MirrorSpaces.spaces(for: window.windowID)))
        }
        var shots: [CGWindowID: CGImage?] = [:]
        for desk in desks {
            for space in desk.ids {
                let key = MirrorSpacePreviews.Store.key(display: desk.displayUUID, space: space)
                guard due.contains(key), generation == token, live() else { continue }
                let streamed = desk.streamed && space == desk.current
                guard !streamed else { continue }
                let chosen = placed.filter { $0.spaces.contains(space) }.prefix(MirrorSpacePreviews.windowCap)
                var images: [CGImage?] = []
                var frames: [MirrorSpacePreviews.Window] = []
                for item in chosen {
                    guard generation == token, live() else { return }
                    let image: CGImage?
                    if let cached = shots[item.window.windowID] {
                        image = cached
                    } else {
                        let taken = await captureShot(item.window)
                        shots[item.window.windowID] = taken
                        image = taken
                    }
                    guard generation == token, live() else { return }
                    images.append(image)
                    frames.append(.init(frame: item.window.frame, minimized: false, order: item.order))
                }
                guard let composed = MirrorSpacePreviews.compose(images: images, windows: frames, display: desk.bounds,
                                                                 card: MirrorSpacePreviews.card, background: nil),
                      let jpeg = MirrorSpacePreviews.jpegData(composed, maxBytes: MirrorWorkspacePreview.maxBytes - MirrorWorkspacePreview.prefixBytes),
                      let display = UUID(uuidString: desk.displayUUID), let spaceID = UInt64(space), spaceID > 0,
                      let payload = MirrorWorkspacePreview.encode(display: display, space: spaceID, jpeg: jpeg) else {
                    if generation == token { store.touch(key, at: now) }
                    continue
                }
                guard generation == token, live() else { return }
                if store.changed(key, bytes: jpeg) {
                    store.store(key, bytes: jpeg, at: now)
                    send(payload)
                } else {
                    store.touch(key, at: now)
                }
            }
        }
    }

    private func captureShot(_ window: SCWindow) async -> CGImage? {
        guard let jpeg = await WindowCatalog.thumbnailJPEG(for: window, fitting: MirrorSpacePreviews.card, rejectBlank: true),
              let source = CGImageSourceCreateWithData(jpeg as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}

/// Minimized windows on an inactive Space are not marked by ScreenCaptureKit. Accessibility is asked
/// once per pass. A frame match within 2 points is skipped. No match, or no Accessibility permission,
/// leaves the window to the blank-capture rejection.
private enum MinimizedMarks {
    static func frames(pids: Set<pid_t>) -> [CGRect] {
        guard AXIsProcessTrusted() else { return [] }
        let main = CGDisplayBounds(CGMainDisplayID())
        var frames: [CGRect] = []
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
                      (minimized as? Bool) == true, let frame = converted(window, main: main) else { continue }
                frames.append(frame)
            }
        }
        return frames
    }

    static func matches(_ frame: CGRect, _ minimized: [CGRect]) -> Bool {
        minimized.contains { other in
            abs(other.minX - frame.minX) <= 2 && abs(other.minY - frame.minY) <= 2
                && abs(other.width - frame.width) <= 2 && abs(other.height - frame.height) <= 2
        }
    }

    private static func converted(_ window: AXUIElement, main: CGRect) -> CGRect? {
        func value(_ name: String) -> CFTypeRef? {
            var raw: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, name as CFString, &raw) == .success else { return nil }
            return raw
        }
        guard let position = value(kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let sizeValue = value(kAXSizeAttribute), CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(unsafeBitCast(position, to: AXValue.self), .cgPoint, &origin),
              AXValueGetValue(unsafeBitCast(sizeValue, to: AXValue.self), .cgSize, &size),
              size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return nil }
        return CGRect(x: main.minX + origin.x, y: main.maxY - origin.y - size.height, width: size.width, height: size.height)
    }
}
