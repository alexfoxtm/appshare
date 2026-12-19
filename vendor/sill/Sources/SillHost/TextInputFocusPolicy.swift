import CoreGraphics
import Foundation
import StreamProtocol

/// What the Mac's focused Accessibility element is, as one read of it finds it: its role, whether
/// it says it takes text, where it and its window are, and whose app it is. Pure, from
/// `TextInputFocusWatcher`'s reads, so the judgement is checked on its own.
struct TextInputFocusReading: Equatable {
    var role: String?
    /// `AXEditable`: true for a web editor or an app's own field, whatever its role.
    var isEditable: Bool?
    var bundleID: String?
    /// The focused element's frame, or its caret's, in global points (top-left origin).
    var frame: CGRect?
    /// Its Accessibility window's frame, the same space.
    var windowFrame: CGRect?

    init(role: String? = nil, isEditable: Bool? = nil, bundleID: String? = nil,
         frame: CGRect? = nil, windowFrame: CGRect? = nil) {
        self.role = role
        self.isEditable = isEditable
        self.bundleID = bundleID
        self.frame = frame
        self.windowFrame = windowFrame
    }
}

/// The judgement behind kind 225 (issue #398): is the Mac's focused element a text input, and
/// where is it on the shared source. Pure, checked in `Tests/checks/text-input-focus`.
enum TextInputFocusPolicy {
    /// The roles that take text as they are: the ones issue #398 names.
    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    /// Terminals whose focused view can be a plain group or scroll area around the text, not the
    /// text area itself. The text roles above cover the rest.
    static let terminalApps: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
        "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper",
        "com.microsoft.VSCode", "dev.zed.Zed",
    ]

    static func isTerminal(_ bundleID: String?) -> Bool {
        bundleID.map(terminalApps.contains) ?? false
    }

    /// The focused element takes text: one of the text roles, an element macOS marks editable,
    /// or a terminal's focused view.
    static func takesText(_ reading: TextInputFocusReading) -> Bool {
        if let role = reading.role, textRoles.contains(role) { return true }
        if reading.isEditable == true { return true }
        guard isTerminal(reading.bundleID), let role = reading.role else { return false }
        return ["AXScrollArea", "AXGroup", "AXUnknown"].contains(role)
    }

    /// A frame on the shared source, in its own space (top-left 0,0) and points, rounded to 0.1:
    /// the element's frame clipped to the source. Nil when it is not on the source at all.
    static func frame(_ frame: CGRect?, in source: CGRect) -> TextInputFocus.Frame? {
        guard let frame, source.width > 0, source.height > 0,
              [frame.origin.x, frame.origin.y, frame.width, frame.height].allSatisfy(\.isFinite),
              frame.width > 0, frame.height > 0 else { return nil }
        let on = frame.intersection(source)
        guard !on.isNull, on.width > 0, on.height > 0 else { return nil }
        return TextInputFocus.Frame(x: rounded(on.minX - source.minX), y: rounded(on.minY - source.minY),
                                    width: rounded(on.width), height: rounded(on.height))
    }

    /// The message for one reading: editable only for text focus on the shared source. `window` is
    /// the one shared window, nil when the whole display is shared. Everything else is the same
    /// `editable: false` with no frame, so a client's keyboard closes wherever focus goes.
    static func message(_ reading: TextInputFocusReading, in source: CGRect, window: CGWindowID?) -> TextInputFocus {
        // A window share takes only focus inside that window (or a sheet over it, which sits on
        // it): an unknown window frame is not a reason to refuse, a known one off the source is.
        let inWindow = window == nil || reading.windowFrame.map { $0.intersects(source) } ?? true
        guard takesText(reading), inWindow, let frame = frame(reading.frame, in: source) else {
            return TextInputFocus(editable: false)
        }
        return TextInputFocus(editable: true, frame: frame)
    }

    private static func rounded(_ value: Double) -> Double { (value * 10).rounded() / 10 }
}

/// Coalesces a burst of focus changes into at most one kind 225 per `interval`, the newest state
/// winning, and never sends the state already sent. Pure, with the caller's clock.
struct TextInputFocusDebouncer {
    /// The shortest gap between two messages. Well inside the 300 ms the issue asks the keyboard
    /// to open in.
    static let interval: TimeInterval = 0.1

    enum Decision: Equatable {
        case send(TextInputFocus)
        /// Nothing to send yet: the waiting state goes out in this long, if it is still new.
        case wait(TimeInterval)
        case none
    }

    private var sent: (message: TextInputFocus, at: TimeInterval)?
    private var pending: TextInputFocus?

    /// `sent`: the state the client already has, as if sent at `now` (the Mac starts at "not
    /// editable", so the first real state goes at once and a first `false` says nothing).
    init(sent: TextInputFocus? = nil, at now: TimeInterval = -.infinity) {
        self.sent = sent.map { ($0, now) }
    }

    mutating func offer(_ message: TextInputFocus, at now: TimeInterval) -> Decision {
        if let sent, message == sent.message {
            pending = nil       // a bounce back to what the client has: the waiting change is moot
            return .none
        }
        if message == pending { return .none }
        if let sent, now < sent.at + Self.interval {
            pending = message
            return .wait(sent.at + Self.interval - now)
        }
        pending = nil
        sent = (message, now)
        return .send(message)
    }

    /// The wait is over at `now`: the newest waiting state, if it is still new.
    mutating func flush(at now: TimeInterval) -> TextInputFocus? {
        guard let pending, let sent, now >= sent.at + Self.interval else { return nil }
        self.pending = nil
        guard pending != sent.message else { return nil }
        self.sent = (pending, now)
        return pending
    }

    /// The state ends now (a source switch, a lock): the `editable: false` that closes a client's
    /// keyboard, at once and never debounced, or nil when the clients were not told "editable".
    mutating func stop() -> TextInputFocus? {
        pending = nil
        guard let sent, sent.message.editable else { return nil }
        let off = TextInputFocus(editable: false)
        self.sent = (off, sent.at)
        return off
    }

    /// Forget what the clients have, so the next offer goes even if it is the same state: after an
    /// unlock, whose `false` may not have crossed the locked gate, or for a new client.
    mutating func resend() {
        sent = nil
        pending = nil
    }
}
