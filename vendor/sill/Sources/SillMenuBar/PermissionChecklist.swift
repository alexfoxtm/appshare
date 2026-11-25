enum PermissionStep: String, CaseIterable, Identifiable {
    case screenRecording = "Privacy_ScreenCapture"
    case accessibility = "Privacy_Accessibility"
    case localNetwork = "Privacy_LocalNetwork"
    case clipboard = "Privacy_Pasteboard"
    case automation = "Privacy_Automation"

    var id: Self { self }

    var settingsURL: String {
        "x-apple.systempreferences:com.apple.preference.security?\(rawValue)"
    }
}

struct PermissionChecklist: Equatable {
    enum Network: Equatable { case checking, discoverable, unavailable }
    enum Automation: Equatable { case notRunning, checking, notAsked, denied, allowed, unavailable }

    var screenRecording = false
    var accessibility = false
    var network: Network = .checking
    var clipboardEnabled = false
    var clipboardAllowed = false
    var automation: Automation = .notRunning

    var steps: [PermissionStep] {
        PermissionStep.allCases.filter { $0 != .clipboard || clipboardEnabled }
    }

    func isAllowed(_ step: PermissionStep) -> Bool {
        switch step {
        case .screenRecording: screenRecording
        case .accessibility: accessibility
        case .localNetwork: network == .discoverable
        case .clipboard: clipboardAllowed
        case .automation: automation == .allowed
        }
    }

    // Discovery failures also occur offline. Clipboard and Automation are feature-specific.
    // Only missing system grants for window sharing can bring Settings to the front.
    var missingCoreGrants: Set<PermissionStep> {
        Set([.screenRecording, .accessibility].filter { !isAllowed($0) })
    }

    var ready: Bool {
        missingCoreGrants.isEmpty && network == .discoverable && (!clipboardEnabled || clipboardAllowed)
    }

    func shouldOnboard(previous: Set<PermissionStep> = [], dismissed: Set<PermissionStep>,
                       synthetic: Bool, settingsVisible: Bool) -> Bool {
        !synthetic && !settingsVisible && !missingCoreGrants.subtracting(previous).isSubset(of: dismissed)
    }

    func offersRelaunch(returnedFromScreenSetup: Bool) -> Bool {
        returnedFromScreenSetup && !screenRecording
    }
}
