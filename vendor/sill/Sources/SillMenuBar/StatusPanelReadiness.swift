#if canImport(SillHostCore)
import SillHostCore
#endif

/// What the idle menu bar panel says about Screen Recording access (AppShareStatusPanel.Readiness).
/// Pure so the check can drive the gate and assert the panel's own mapping without SwiftUI.
enum StatusPanelReadiness: Equatable {
    case unchecked
    case checking
    case denied
    case unverified(CaptureUnavailable)
    case noWindows
    case ready

    init(capture: CaptureReadiness) {
        switch capture {
        case .unchecked: self = .unchecked
        case .checking: self = .checking
        case .denied: self = .denied
        case .unavailable(let reason): self = .unverified(reason)
        case .ready(.some(0)): self = .noWindows
        case .ready: self = .ready
        }
    }

    var title: String {
        switch self {
        case .unchecked: "Check Screen Access"
        case .checking: "Checking Screen Access…"
        case .denied: "Screen Recording Required"
        case .unverified(.emptyCatalog): "No Windows Reported"
        case .unverified(.locked): "Mac Locked"
        case .unverified: "Screen Access Unverified"
        case .noWindows: "No Shareable Window"
        case .ready: "Ready to Share"
        }
    }

    var detail: String? {
        switch self {
        case .unchecked: "Confirm Screen Recording before sharing a window."
        case .checking: "AppShare is checking whether this Mac can capture windows."
        case .denied: "Allow Screen Recording in Permissions to share a window."
        case .unverified(.locked): "Unlock this Mac, then check screen access."
        case .unverified(.emptyCatalog): "Bring a Mac window forward and check access again."
        case .unverified(.timedOut): "macOS didn’t answer in time. Check screen access again."
        case .unverified(.failed): "macOS couldn’t confirm window capture. Check again or review Permissions."
        case .noWindows: "Screen Recording is available. Open or show a window to share."
        case .ready: nil
        }
    }

    var symbol: String {
        switch self {
        case .checking, .unchecked, .noWindows: "macwindow"
        case .unverified(.locked): "lock"
        case .denied, .unverified: "exclamationmark.triangle"
        case .ready: "checkmark.circle"
        }
    }
}
