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

    /// TCC's answer as an access: 0 allowed, 1 refused, anything else not yet asked; no answer,
    /// `unknown`. The rule `read` applies, checkable with no TCC.
    static func access(preflight: Int32?) -> Access {
        guard let preflight else { return .unknown }
        switch preflight {
        case 0: return .allowed
        case 1: return .denied
        default: return .notAsked
        }
    }

    /// Whether a received-files folder may be on another disk: a path under /Volumes/. The path
    /// alone: a look at the folder itself could make macOS ask.
    static func onAnotherDisk(_ path: String?) -> Bool {
        guard let path, path.hasPrefix("/Volumes/") else { return false }
        return !path.dropFirst("/Volumes/".count).isEmpty
    }

    /// Under Received Files while its folder may be on another disk and macOS has refused
    /// AppShare Removable Volumes, else nil.
    static func filesWarning(folderPath: String?, access: Access) -> String? {
        guard access == .denied, onAnotherDisk(folderPath) else { return nil }
        return filesRefused
    }
    static let filesRefused = "If this folder is on an external drive, AppShare can’t save files there. Allow Removable Volumes in Settings › Permissions."

    /// What Received Files warns under its folder: that the folder is no longer usable (a look
    /// the caller took, so this stays pure and never touches a drive itself), else the Removable
    /// Volumes rule above. No folder chosen has its own row, so it warns nothing here.
    static func folderWarning(folderPath: String?, access: Access, usable: Bool) -> String? {
        guard let folderPath, !folderPath.isEmpty else { return nil }
        guard usable else { return folderUnavailable }
        return filesWarning(folderPath: folderPath, access: access)
    }
    static let folderUnavailable = "This folder isn’t available now. Choose another folder for received files."

    // Settings › Permissions, the row in the form of Screen Recording's and Accessibility's.
    // Upstream Sill's wording, with the product name (house rule 5).
    static let title = "Removable Volumes"
    static let explanation = "Lets AppShare show the apps on your external drives on your iPhone or iPad, and save files from devices to a folder on one. macOS asks the first time AppShare needs it."
    static let openSettings = "Open System Settings…"
    static let notAsked = "Not asked yet"
}
