import AppKit
import ApplicationServices
import StreamProtocol

/// Watches the Mac's focused UI element through Accessibility and tells the clients when focus
/// enters or leaves a text input on the shared display or window: kind 225 `textInputFocus` with
/// the field's (or caret's) frame in the shared source's own space, so a phone opens its keyboard
/// by itself (issue #398). The frontmost app's focus is the console's; it is observed only while a
/// source streams and the Mac is not locked, like `CursorShapeWatcher`, and each change is
/// debounced by `TextInputFocusDebouncer`.
@MainActor
final class TextInputFocusWatcher {
    /// What is shared: its rectangle in global points (top-left origin, as the injector maps input)
    /// and, for a window, its id.
    struct Source: Equatable {
        let rect: CGRect
        let window: CGWindowID?
    }

    /// The shared source now, or nil when nothing streams.
    var source: (() -> Source?)?
    /// Each debounced change, ready for the wire. Main thread.
    var onChange: ((TextInputFocus) -> Void)?

    var running = false {
        didSet {
            guard running != oldValue else { return }
            if running { start() } else { stop() }
        }
    }

    private var observer: AXObserver?
    private var observed: pid_t?
    private var activation: [NSObjectProtocol] = []
    private var debouncer = TextInputFocusDebouncer(sent: TextInputFocus(editable: false))
    private var flushTask: Task<Void, Never>?

    private func start() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didDeactivateApplicationNotification] {
            activation.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            })
        }
        // A stream may follow one whose closing false never crossed a gate: its first read is
        // sent even when it is the same state, so a client is never left "editable".
        debouncer.resend()
        refresh()
    }

    private func stop() {
        flushTask?.cancel()
        flushTask = nil
        for token in activation { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        activation.removeAll()
        detach()
        // A client told "editable" gets the false that closes its keyboard, even though a locked
        // Mac's gate may hold it back (the client has the locked list); the next state after an
        // unlock is forced out by `resync`.
        if let last = debouncer.stop() { onChange?(last) }
        debouncer = TextInputFocusDebouncer(sent: TextInputFocus(editable: false))
    }

    /// After an unlock: what the clients have is forgotten, so the next read goes even if it is
    /// the state from before the lock (whose `false` may not have crossed the locked gate).
    func resync() {
        guard running else { return }
        debouncer.resend()
        refresh()
    }

    isolated deinit {
        flushTask?.cancel()
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
        for token in activation { NSWorkspace.shared.notificationCenter.removeObserver(token) }
    }

    /// Re-reads the focus now: at a start, an app activation, a source switch or a lock change.
    func refresh() {
        guard running, AXIsProcessTrusted(), let source = source?() else { return }
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != WindowCatalog.ownPID else {
            detach()
            offer(TextInputFocus(editable: false))
            return
        }
        attach(to: app)
        let reading = Self.read(app: app)
        offer(TextInputFocusPolicy.message(reading, in: source.rect, window: source.window))
    }

    private func offer(_ message: TextInputFocus) {
        switch debouncer.offer(message, at: ProcessInfo.processInfo.systemUptime) {
        case .send(let message):
            onChange?(message)
        case .wait(let delay):
            // One wait at a time: every later offer waits for the same deadline
            // (`sent.at + interval`), so the running one is never too late, and it sends
            // whatever is newest when it fires.
            guard flushTask == nil else { return }
            flushTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                self?.flushTask = nil
                self?.flush()
            }
        case .none:
            break
        }
    }

    private func flush() {
        if let message = debouncer.flush(at: ProcessInfo.processInfo.systemUptime) { onChange?(message) }
    }

    // MARK: Accessibility

    /// Observes `app`'s focus changes, one app at a time: the frontmost app owns the keyboard focus.
    private func attach(to app: NSRunningApplication) {
        let pid = app.processIdentifier
        if observed == pid, observer != nil { return }
        detach()
        var reference: AXObserver?
        guard AXObserverCreate(pid, { _, _, _, context in
            guard let context else { return }
            let watch = Unmanaged<TextInputFocusWatcher>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor [weak watch] in watch?.refresh() }
        }, &reference) == .success, let observer = reference else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 0.05)
        guard AXObserverAddNotification(observer, element, kAXFocusedUIElementChangedNotification as CFString,
                                        context) == .success else { return }
        AXObserverAddNotification(observer, element, kAXFocusedWindowChangedNotification as CFString, context)
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        self.observer = observer
        observed = pid
    }

    private func detach() {
        guard let observer else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        self.observer = nil
        observed = nil
    }

    /// One bounded read of the frontmost app's focused element. Every call is cheap and none may
    /// hold the main thread: each element gets a 50 ms messaging timeout, and a failed read is
    /// simply no value (never "not editable").
    private static func read(app: NSRunningApplication) -> TextInputFocusReading {
        let application = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(application, 0.05)
        var reading = TextInputFocusReading(bundleID: app.bundleIdentifier)
        guard let focused = element(application, kAXFocusedUIElementAttribute) else { return reading }
        AXUIElementSetMessagingTimeout(focused, 0.05)
        reading.role = attribute(focused, kAXRoleAttribute) as? String
        reading.isEditable = boolean(focused, "AXEditable")
        // The caret's place when the app tells it, so a client can keep the caret, not the whole
        // field, above its keyboard; the field's frame otherwise.
        reading.frame = caretFrame(focused) ?? frame(of: focused)
        if let window = element(focused, kAXWindowAttribute) { reading.windowFrame = frame(of: window) }
        return reading
    }

    private static func caretFrame(_ element: AXUIElement) -> CGRect? {
        guard let raw = attribute(element, kAXSelectedTextRangeAttribute), CFGetTypeID(raw) == AXValueGetTypeID() else {
            return nil
        }
        var range = CFRange()
        guard AXValueGetValue(unsafeBitCast(raw, to: AXValue.self), .cfRange, &range), range.location >= 0,
              let parameter = AXValueCreate(.cfRange, &range) else { return nil }
        var found: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                         parameter, &found) == .success,
              let value = found, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(unsafeBitCast(value, to: AXValue.self), .cgRect, &rect) else { return nil }
        return rect
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        guard let position = attribute(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = attribute(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(unsafeBitCast(position, to: AXValue.self), .cgPoint, &point),
              AXValueGetValue(unsafeBitCast(size, to: AXValue.self), .cgSize, &extent),
              point.x.isFinite, point.y.isFinite, extent.width.isFinite, extent.height.isFinite,
              extent.width > 0, extent.height > 0 else { return nil }
        return CGRect(origin: point, size: extent)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    private static func boolean(_ element: AXUIElement, _ name: String) -> Bool? {
        guard let value = attribute(element, name), CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return CFBooleanGetValue(unsafeBitCast(value, to: CFBoolean.self))
    }
}
