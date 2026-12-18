enum PermissionStep: String, CaseIterable, Identifiable {
    case screenRecording = "Privacy_ScreenCapture"
    case accessibility = "Privacy_Accessibility"
    case localNetwork = "Privacy_LocalNetwork"
    case clipboard = "Privacy_Pasteboard"
    case automation = "Privacy_Automation"
    case filesAndFolders = "Privacy_FilesAndFolders"
    /// The pane for guarded data outside the home folders' three: `~/Library`, Mail, Messages…
    case fullDiskAccess = "Privacy_AllFiles"

    var id: Self { self }

    var settingsURL: String {
        "x-apple.systempreferences:com.apple.preference.security?\(rawValue)"
    }
}

struct PermissionChecklist: Equatable {
    enum Network: Equatable {
        case checking, discoverable, unavailable, failed, hostUnavailable, firewall

        var guidance: String {
            switch self {
            case .checking:
                "Join the same network on both devices. If discovery doesn’t start, check AppShare in Privacy & Security › Local Network where available."
            case .discoverable:
                "This Mac is advertising locally. Use the same network on both devices. If listed, allow Local Network for AppShare on Mac, iPhone or iPad, or Nearby devices on Android."
            case .unavailable:
                "Waiting for the network. Connect this Mac to Wi-Fi or Ethernet and your device to the same network. Check AppShare in Privacy & Security › Local Network."
            case .failed:
                "Discovery stopped. Check the network and AppShare’s Local Network access, then quit and reopen AppShare."
            case .hostUnavailable:
                "Local pairing is unavailable. Check the AppShare menu and Settings › Devices for details. Quit and reopen AppShare to retry."
            case .firewall:
                "The Mac firewall is blocking connections. Review the firewall notice in AppShare Settings › Connection."
            }
        }
    }
    enum ViewingStep {
        case discovery, capture, pair

        /// The Permissions pane's header for this step.
        var header: String {
            switch self {
            case .discovery: "Step 1 of 3 · Find this Mac"
            case .capture: "Step 2 of 3 · Verify Screen Recording"
            case .pair: "Step 3 of 3 · Connect your device"
            }
        }
    }
    enum Automation: Equatable { case notRunning, checking, notAsked, denied, allowed, unavailable }

    var screenRecording = false
    var accessibility = false
    var network: Network = .checking
    var clipboardEnabled = false
    var clipboardAllowed = false
    var removableVolumes = RemovableVolumesAccess.Access.unknown
    var automation: Automation = .notRunning

    // A preflight grant alone cannot verify capture. Pairing itself is independent of capture.
    func viewingStep(captureVerified: Bool) -> ViewingStep {
        guard network == .discoverable else { return .discovery }
        return screenRecording && captureVerified ? .pair : .capture
    }

    static func shouldOnboard(firstUse: Bool, resume: Bool, synthetic: Bool, settingsVisible: Bool) -> Bool {
        !synthetic && !settingsVisible && (firstUse || resume)
    }

    func offersRelaunch(returnedFromScreenSetup: Bool) -> Bool {
        returnedFromScreenSetup && !screenRecording
    }
}
