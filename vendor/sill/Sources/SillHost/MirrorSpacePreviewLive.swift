import ApplicationServices
import CoreGraphics
import Foundation
import ImageIO
import ScreenCaptureKit

extension MirrorSpacePreviewEngine {
    convenience init() {
        self.init(environment: .live)
    }
}

extension MirrorSpacePreviewEngine.Environment {
    @MainActor
    static var live: Self {
        Self(
            windows: {
                let content = await WindowCatalog.shareableContent(excludingDesktopWindows: false,
                                                                   onScreenWindowsOnly: false, timeout: 2)
                return (content?.windows ?? []).map { window in
                    MirrorSpacePreviewEngine.SourceWindow(
                        id: window.windowID,
                        pid: window.owningApplication?.processID,
                        own: WindowCatalog.isOwn(window),
                        windowLayer: window.windowLayer,
                        frame: window.frame,
                        capture: { await Self.captureShot(window) }
                    )
                }
            },
            minimized: { MinimizedMarks.marks(pids: $0) },
            spaces: { MirrorSpaces.spaces(for: $0) },
            now: { ProcessInfo.processInfo.systemUptime }
        )
    }

    /// `boundedPreviewJPEG` is the thumbnail path's timed capture. A late framework callback is
    /// dropped there, before this returns, so it cannot reach a newer pass or the store.
    @MainActor
    private static func captureShot(_ window: SCWindow) async -> MirrorSpacePreviewEngine.Fetch {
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
