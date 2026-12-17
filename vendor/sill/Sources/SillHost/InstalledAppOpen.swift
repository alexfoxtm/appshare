import AppKit

/// Opens an installed app from the window chooser without activating it, starting a second copy,
/// or sharing anything: a press on the installed row opens a process and stops there. Nothing here
/// captures a window, mints input or asks about a Space or a desktop.
enum InstalledAppOpen {
    /// What a press did, for the Mac's one-line reply.
    enum Outcome: Equatable {
        case opened
        case alreadyOpen
        case failed(String)
    }

    /// The open's two looks, injected so a check needs no running app and no Launch Services.
    struct Opener {
        /// A process of this exact bundle is running, with any window or none.
        var isRunning: (String) -> Bool
        /// Opens `url` with `configuration` and reports the launch error, if any.
        var launch: (URL, NSWorkspace.OpenConfiguration) async -> Error?

        /// The real one: the running applications NSWorkspace lists and a Launch Services open.
        static let workspace = Opener(
            isRunning: { bundleID in
                NSWorkspace.shared.runningApplications.contains {
                    !$0.isTerminated && $0.bundleIdentifier == bundleID
                }
            },
            launch: { url, configuration in
                await withCheckedContinuation { continuation in
                    NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
                        continuation.resume(returning: error)
                    }
                }
            })
    }

    /// Opens the app at `url` without activating it. An app of `bundleID` already running is left
    /// alone: no second copy, no activation, just `alreadyOpen`.
    static func open(url: URL, bundleID: String, using opener: Opener = .workspace) async -> Outcome {
        guard !bundleID.isEmpty else { return .failed("No app.") }
        if opener.isRunning(bundleID) { return .alreadyOpen }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.createsNewApplicationInstance = false
        configuration.allowsRunningApplicationSubstitution = false
        if let error = await opener.launch(url, configuration) {
            return .failed(error.localizedDescription)
        }
        return .opened
    }
}
