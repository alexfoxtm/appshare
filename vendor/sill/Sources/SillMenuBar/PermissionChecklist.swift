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

    var missing: Set<PermissionStep> {
        Set(steps.filter { step in
            switch step {
            case .localNetwork: network == .unavailable
            case .automation: false // Permission is needed only when the user chooses iTerm2 input.
            default: !isAllowed(step)
            }
        })
    }

    var ready: Bool { missing.isEmpty && network == .discoverable }

    func shouldOnboard(dismissed: Set<PermissionStep>, synthetic: Bool, settingsVisible: Bool) -> Bool {
        !synthetic && !settingsVisible && !missing.isSubset(of: dismissed)
    }

    func retainedDismissals(_ dismissed: Set<PermissionStep>) -> Set<PermissionStep> {
        var unresolved = missing
        if network == .checking { unresolved.insert(.localNetwork) }
        return dismissed.intersection(unresolved)
    }

    func offersRelaunch(returnedFromScreenSetup: Bool) -> Bool {
        returnedFromScreenSetup && !screenRecording
    }
}
