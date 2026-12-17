/// The menu panel's Virtual Desktop row. A start claims the display and places its window
/// before the verified capture is armed, so only a live grant may read as sharing.
enum VirtualDesktopPanelText {
    /// Whether the start has granted nothing yet: it is still arming its capture.
    static func isStarting(recipient: String?) -> Bool { recipient == nil }

    /// The row's detail: the live grant's recipient, or a start that has granted nothing yet.
    static func detail(recipient: String?) -> String {
        guard let recipient else { return "Starting a virtual desktop…" }
        return "Sharing a verified display with \(recipient)"
    }
}
