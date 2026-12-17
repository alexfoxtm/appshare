import Foundation

/// What Xcode can do for the renewal: whether it is installed, and whether it has an account for
/// the pinned team. Only team IDs are read from Xcode's preferences; no account name, email or
/// credential is read, logged or kept.
public enum XcodeState: String, Codable, Equatable, Sendable {
    /// Xcode is there, with an account for the team.
    case signedIn
    /// Xcode is there, without an account for the team: "Sign in to Xcode". Installs still use a
    /// valid cached profile.
    case signedOut
    /// No Xcode (none, or only the Command Line Tools): "Install Xcode".
    case missing
}

public struct XcodeProbe {
    public let runner: CommandRunner
    public let preferences: URL

    public static let defaultPreferences = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Preferences/com.apple.dt.Xcode.plist")

    public init(runner: CommandRunner, preferences: URL = XcodeProbe.defaultPreferences) {
        self.runner = runner
        self.preferences = preferences
    }

    public func state(team: String) -> XcodeState {
        guard installed() else { return .missing }
        return hasAccount(team: team) ? .signedIn : .signedOut
    }

    /// xcode-select points into an Xcode app (the Command Line Tools have no xcodebuild or devicectl
    /// that can provision or install).
    public func installed() -> Bool {
        guard let r = try? runner.run("/usr/bin/xcode-select", ["-p"], timeout: 10), r.status == 0 else { return false }
        let path = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.hasSuffix(".app/Contents/Developer")
    }

    public func hasAccount(team: String) -> Bool {
        guard let data = try? Data(contentsOf: preferences) else { return false }
        return Self.lists(team: team, preferences: data)
    }

    /// IDEProvisioningTeamByIdentifier: { <account key>: [{ teamID, … }] }. Only `teamID` is looked at.
    public static func lists(team: String, preferences data: Data) -> Bool {
        guard let dict = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let byAccount = dict["IDEProvisioningTeamByIdentifier"] as? [String: Any] else { return false }
        return byAccount.values.contains { teams in
            (teams as? [[String: Any]] ?? []).contains { ($0["teamID"] as? String) == team }
        }
    }
}
