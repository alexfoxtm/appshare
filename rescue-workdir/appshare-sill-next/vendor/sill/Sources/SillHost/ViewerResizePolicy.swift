import Foundation

/// Whether the host may change one shared app's window size so it matches the viewer.
///
/// The default is the sizing AppShare already does: every app may be resized. One bundle
/// identifier can opt out. A different app still takes the viewer's size. A blank identifier
/// is not an opt-out.
///
/// The host's input is the `keepWindowSizeApp` default, read once when the host first asks:
/// `defaults write <host bundle id> keepWindowSizeApp com.apple.TextEdit` before launch, or the launch
/// argument `-keepWindowSizeApp com.apple.TextEdit` (the CLI host too). Absent or blank is today's sizing.
enum ViewerResizePolicy {
    /// The UserDefaults key the host reads for the one app that keeps its window size.
    static let defaultsKey = "keepWindowSizeApp"

    private static let lock = NSLock()
    private static var optedOut: String? = launchOptOut(from: .standard)

    /// The opted-out bundle identifier the host's defaults name, or nil (today's sizing).
    static func launchOptOut(from defaults: UserDefaults) -> String? {
        let id = (defaults.string(forKey: defaultsKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty ? nil : id
    }

    /// The one bundle identifier whose window size the host leaves alone. Nil is today's sizing.
    static var optedOutBundleID: String? {
        lock.lock()
        defer { lock.unlock() }
        return optedOut
    }

    /// Remember one bundle identifier. A later call replaces it. A blank identifier clears it.
    static func optOut(bundleID: String) {
        let id = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.lock()
        optedOut = id.isEmpty ? nil : id
        lock.unlock()
    }

    /// Restore today's sizing for every app.
    static func clear() {
        lock.lock()
        optedOut = nil
        lock.unlock()
    }

    /// True when the host may write this app's window size so the window matches the viewer.
    /// An unknown or blank identifier keeps today's sizing.
    static func allowsViewerResize(bundleID: String?) -> Bool {
        lock.lock()
        let opted = optedOut
        lock.unlock()
        guard let opted else { return true }
        guard let bundleID else { return true }
        let id = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return true }
        return id != opted
    }
}
