import ApplicationServices

/// Watches the AX notifications that mean a shared window's group may have changed (issue #340):
/// a menu opening or closing, a window or sheet being made, focus moving, an element going away.
/// The geometry tick stays as a backstop. It only says "look again"; `WindowGroupSession` decides.
final class WindowGroupObserver {
    static let notifications: [String] = [
        kAXMenuOpenedNotification,
        kAXMenuClosedNotification,
        kAXWindowCreatedNotification,
        kAXFocusedWindowChangedNotification,
        kAXSheetCreatedNotification,
        kAXUIElementDestroyedNotification,
    ]

    private var observer: AXObserver?
    private let onChange: () -> Void

    init?(pid: pid_t, onChange: @escaping () -> Void) {
        self.onChange = onChange
        var reference: AXObserver?
        let result = AXObserverCreate(pid, { _, _, _, context in
            guard let context else { return }
            Unmanaged<WindowGroupObserver>.fromOpaque(context).takeUnretainedValue().changed()
        }, &reference)
        guard result == .success, let observer = reference else { return nil }
        self.observer = observer
        let app = AXUIElementCreateApplication(pid)
        let context = Unmanaged.passUnretained(self).toOpaque()
        for name in Self.notifications {
            // A notification an element does not post simply fails to register; the tick covers it.
            AXObserverAddNotification(observer, app, name as CFString, context)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    private func changed() { onChange() }

    func stop() {
        guard let observer else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        self.observer = nil
    }

    deinit { stop() }
}
