import Darwin
import Foundation

/// Removable Volumes for AppShare as macOS says it: whether this app may read external
/// drives, for the Apps list's look at them and a received-files folder on one. macOS has
/// no public call to read it, so this reads TCC.framework's preflight where it is found
/// (as upstream Sill's RemovableVolumesAccess does), and says `unknown` where it is not.
/// A read never prompts, never requests anything, and never looks at a drive. Read with
/// the other permissions (PermissionsModel.refresh).
enum RemovableVolumesAccess {
    /// What macOS says of AppShare: allowed, refused, not asked yet, or `unknown` where
    /// TCC's preflight is not found (no answer to show).
    enum Access: Equatable, Sendable { case allowed, denied, notAsked, unknown }

    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int32
    private static let service = "kTCCServiceSystemPolicyRemovableVolumes" as CFString
    private static let preflight: Preflight? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW) else { return nil }
        return dlsym(handle, "TCCAccessPreflight").map { unsafeBitCast($0, to: Preflight.self) }
    }()

    /// TCC's preflight answer (0 allowed, 1 refused, anything else not yet asked), `unknown`
    /// where the preflight is not found.
    static func read() -> Access {
        access(preflight: preflight.map { $0(service, nil) })
    }

    /// The pure mapping `read` uses, so the check can judge every answer without calling macOS.
    static func access(preflight: Int32?) -> Access {
        guard let preflight else { return .unknown }
        switch preflight {
        case 0: return .allowed
        case 1: return .denied
        default: return .notAsked
        }
    }

    /// What the Permissions row shows for `access`: the check, the button, or the words, and
    /// where the button goes (nil opens nothing). The pane draws exactly this, so the check's
    /// verdicts are the pane's: denied and unknown open Files & Folders, not-asked shows its
    /// words with no button.
    struct Row: Equatable {
        var allowed: Bool
        var status: String?
        var button: String?
        var step: PermissionStep?
    }

    static func row(_ access: Access) -> Row {
        switch access {
        case .allowed:
            return Row(allowed: true, status: nil, button: nil, step: nil)
        case .denied, .unknown:
            return Row(allowed: false, status: nil, button: openSettings, step: .filesAndFolders)
        case .notAsked:
            return Row(allowed: false, status: notAsked, button: nil, step: nil)
        }
    }

    // Settings › Permissions, the row in the form of Screen Recording's and Accessibility's.
    // Upstream Sill's wording, with the product name (house rule 5).
    static let title = "Removable Volumes"
    static let explanation = "Lets AppShare show the apps on your external drives on your iPhone or iPad, and save files from devices to a folder on one. macOS asks the first time AppShare needs it."
    static let openSettings = "Open System Settings…"
    static let notAsked = "Not asked yet"
}
