import Foundation

/// What AppShare's iPad install from this Mac is pinned to (Settings › iOS Installation): one team, one
/// Apple Development certificate, one bundle ID. Developer-certificate mode only: no Apple ID, no
/// password, no new App ID, bundle ID, certificate or device registration, ever.
///
/// `appShare` mirrors `mac_team`, `mac_cert_id` and `mac_default_fingerprint` in
/// scripts/mac-signing.sh (Tests/checks/ipad-refresh fails when they differ). The checks pass their
/// own pins (a certificate they make), so nothing here is ever a test's.
public struct IPadRefreshPins: Equatable, Sendable {
    /// The Apple team (the certificate's subject OU, the profile's TeamIdentifier).
    public var team: String
    /// The suffix of the certificate's common name, "Apple Development: … (<certID>)".
    public var certID: String
    /// The certificate's SHA-1, upper-case hex: the one identity that signs.
    public var identity: String
    /// The iPad app's bundle ID. Never a wildcard, never another app's.
    public var bundleID: String

    public init(team: String, certID: String, identity: String, bundleID: String) {
        self.team = team
        self.certID = certID
        self.identity = identity.uppercased()
        self.bundleID = bundleID
    }

    public static let appShare = IPadRefreshPins(team: "5H4D7574Z4", certID: "86RNYWFF97",
                                                 identity: "80F731EE19E02914C4634D57E8F7B1ADDDD63FD2",
                                                 bundleID: "dev.appshare.ipad")

    /// The profile's and the signature's application-identifier: exactly "<team>.<bundle ID>".
    public var applicationIdentifier: String { "\(team).\(bundleID)" }
    public var handoffGroup: String { applicationIdentifier + ".handoff" }

    public func bundleID(for component: ProfileComponent) -> String {
        component == .app ? bundleID : bundleID + ".share"
    }

    public func applicationIdentifier(for component: ProfileComponent) -> String {
        "\(team).\(bundleID(for: component))"
    }

    func keychainGroups(for component: ProfileComponent) -> [String] {
        component == .app ? [applicationIdentifier, handoffGroup] : [handoffGroup]
    }

    func keychainInfo(for component: ProfileComponent) -> [String: String] {
        var values = ["AppShareHandoffKeychainGroup": handoffGroup]
        if component == .app { values["AppShareDefaultKeychainGroup"] = applicationIdentifier }
        return values
    }

    func entitlements(for component: ProfileComponent, includesShare: Bool) -> [String: Any] {
        var result = entitlements
        result["application-identifier"] = applicationIdentifier(for: component)
        if includesShare { result["keychain-access-groups"] = keychainGroups(for: component) }
        return result
    }

    /// The pinned code requirement every signed copy must meet before it is installed.
    public var requirement: String {
        "anchor apple generic and certificate leaf = H\"\(identity)\" and certificate leaf[subject.OU] = \"\(team)\""
    }

    /// The only entitlements a signed copy carries, as the Xcode-signed install has them.
    public var entitlements: [String: Any] {
        ["application-identifier": applicationIdentifier,
         "com.apple.developer.team-identifier": team,
         "get-task-allow": true]
    }
}

/// The page's fixed rules (Settings › iOS Installation says them in words).
public enum IPadRefreshRules {
    /// An automatic refresh renews when less than this remains on the profile.
    public static let renewBefore: TimeInterval = 3 * 86_400
    /// A failed attempt is not tried again automatically sooner than this after it started.
    public static let retryAfter: TimeInterval = 6 * 3_600
    public static let renewBeforeDays = 3
    public static let retryAfterHours = 6
    /// The stored unsigned build, outside AppShare.app (scripts/stage-ipad-app.sh).
    public static let ipaName = "AppShare.ipa"
    public static let stampName = "AppShare.ipa.stamp"
    public static let appName = "AppShare.app"
    public static let shareExtension = "PlugIns/AppShareShareExtension.appex"
    public static let shareExecutable = "AppShareShareExtension"
    /// The one nested resource bundle the iPad app has: resources only, sealed by the app's signature.
    public static let networkBundle = "AppShare_AppShareNetwork.bundle"
    public static let networkBundleFiles: Set<String> = ["Info.plist", "NetworkNotices.txt"]
}
