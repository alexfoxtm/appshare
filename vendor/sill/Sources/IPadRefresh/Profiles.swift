import CryptoKit
import Foundation
import Security

public enum ProfileComponent {
    case app, shareExtension
}

/// One provisioning profile's facts, as `security cms -D` decodes it. Read only: nothing here writes
/// or moves a profile.
public struct ProfileFacts: Equatable, Sendable {
    public var path: String
    public var uuid: String
    public var applicationIdentifier: String?
    public var teamIdentifiers: [String]
    public var entitlementTeam: String?
    public var getTaskAllow: Bool
    public var platforms: [String]
    /// Upper-case UDIDs.
    public var devices: [String]
    /// Each DeveloperCertificates entry's SHA-1 (upper-case hex) with its subject's OUs.
    public var certificates: [String: [String]]
    public var creation: Date?
    public var expiration: Date
    public var applicationIdentifierPrefixes: [String]
    public var keychainGroups: [String]
    /// The bytes decoded, kept so the copy embedded is the copy judged.
    public var raw: Data

    public init(path: String, uuid: String, applicationIdentifier: String?, teamIdentifiers: [String],
                entitlementTeam: String?, getTaskAllow: Bool, platforms: [String], devices: [String],
                certificates: [String: [String]], creation: Date?, expiration: Date, raw: Data,
                applicationIdentifierPrefixes: [String] = [], keychainGroups: [String] = []) {
        self.path = path
        self.uuid = uuid
        self.applicationIdentifier = applicationIdentifier
        self.teamIdentifiers = teamIdentifiers
        self.entitlementTeam = entitlementTeam
        self.getTaskAllow = getTaskAllow
        self.platforms = platforms
        self.devices = devices.map { $0.uppercased() }
        self.certificates = certificates
        self.creation = creation
        self.expiration = expiration
        self.raw = raw
        self.applicationIdentifierPrefixes = applicationIdentifierPrefixes
        self.keychainGroups = keychainGroups
    }

    /// From a decoded profile plist; nil when it is not one (no UUID or ExpirationDate).
    public static func parse(plist: Data, path: String, raw: Data) -> ProfileFacts? {
        guard let dict = (try? PropertyListSerialization.propertyList(from: plist, format: nil)) as? [String: Any],
              let uuid = dict["UUID"] as? String, let expiration = dict["ExpirationDate"] as? Date else { return nil }
        let ent = dict["Entitlements"] as? [String: Any] ?? [:]
        var certs: [String: [String]] = [:]
        for case let der as Data in dict["DeveloperCertificates"] as? [Any] ?? [] {
            certs[Certificates.sha1(der)] = Certificates.subjectOUs(der: der)
        }
        return ProfileFacts(path: path, uuid: uuid, applicationIdentifier: ent["application-identifier"] as? String,
                            teamIdentifiers: dict["TeamIdentifier"] as? [String] ?? [],
                            entitlementTeam: ent["com.apple.developer.team-identifier"] as? String,
                            getTaskAllow: ent["get-task-allow"] as? Bool ?? false,
                            platforms: dict["Platform"] as? [String] ?? [],
                            devices: (dict["ProvisionedDevices"] as? [Any] ?? []).compactMap { $0 as? String },
                            certificates: certs, creation: dict["CreationDate"] as? Date,
                            expiration: expiration, raw: raw,
                            applicationIdentifierPrefixes: dict["ApplicationIdentifierPrefix"] as? [String] ?? [],
                            keychainGroups: ent["keychain-access-groups"] as? [String] ?? [])
    }
}

/// The device's profiles for the package. Its usable lifetime ends when either one expires.
public struct InstallProfiles: Equatable, Sendable {
    public let app: ProfileFacts
    public let shareExtension: ProfileFacts?

    public var limiting: ProfileFacts {
        if let shareExtension, shareExtension.expiration < app.expiration { return shareExtension }
        return app
    }

    var all: [ProfileFacts] { [app] + (shareExtension.map { [$0] } ?? []) }

    public func receiptComponents(pins: IPadRefreshPins) -> [String: InstalledProfile]? {
        guard let shareExtension else { return nil }
        return [
            pins.bundleID: InstalledProfile(uuid: app.uuid, expiry: app.expiration),
            pins.bundleID(for: .shareExtension): InstalledProfile(uuid: shareExtension.uuid, expiry: shareExtension.expiration)
        ]
    }
}

/// Which profile an install for one device uses, and which profiles a renewal moves aside.
public enum ProfileSelection {
    public enum Rejection: String, Equatable, Sendable {
        case otherApp, wildcard, otherTeam, noGetTaskAllow, notIOS, deviceMissing, certificateMissing,
             certificateTeam, expired, keychainGroups, notYetValid
    }

    /// AppShare's profile, by the one rule a renewal moves profiles aside by: its
    /// Entitlements.application-identifier is exactly "<team>.<bundle ID>". A wildcard, another app's
    /// (TwinDesk's com.twindesk.ios… among them) or another team's never is.
    public static func isAppShares(_ p: ProfileFacts, pins: IPadRefreshPins, component: ProfileComponent = .app) -> Bool {
        p.applicationIdentifier == pins.applicationIdentifier(for: component)
    }

    static func allowsKeychainGroups(_ p: ProfileFacts, pins: IPadRefreshPins, component: ProfileComponent) -> Bool {
        p.applicationIdentifierPrefixes.contains(pins.team) &&
            pins.keychainGroups(for: component).allSatisfy { p.keychainGroups.contains($0) || p.keychainGroups.contains(pins.team + ".*") }
    }

    /// Why an install for `udid` must not use this profile; nil when it may.
    public static func judge(_ p: ProfileFacts, udid: String, pins: IPadRefreshPins, now: Date,
                             component: ProfileComponent = .app, includesShare: Bool = false) -> Rejection? {
        if p.applicationIdentifier?.contains("*") == true { return .wildcard }
        guard isAppShares(p, pins: pins, component: component) else { return .otherApp }
        guard p.teamIdentifiers.contains(pins.team), p.entitlementTeam == pins.team else { return .otherTeam }
        guard p.getTaskAllow else { return .noGetTaskAllow }
        guard p.platforms.contains("iOS") else { return .notIOS }
        guard p.devices.contains(udid.uppercased()) else { return .deviceMissing }
        guard let ous = p.certificates[pins.identity] else { return .certificateMissing }
        guard ous.contains(pins.team) else { return .certificateTeam }
        guard p.expiration > now else { return .expired }
        if includesShare || component == .shareExtension {
            guard p.teamIdentifiers == [pins.team] else { return .otherTeam }
            guard allowsKeychainGroups(p, pins: pins, component: component) else { return .keychainGroups }
            guard let created = p.creation, created <= now else { return .notYetValid }
        }
        return nil
    }

    /// The profile an install for `udid` uses: of those that pass every check, the one that lasts
    /// longest (then the newest, then by UUID, so the choice never depends on file order).
    public static func choose(_ profiles: [ProfileFacts], udid: String, pins: IPadRefreshPins, now: Date,
                              component: ProfileComponent = .app, includesShare: Bool = false) -> ProfileFacts? {
        profiles.filter { judge($0, udid: udid, pins: pins, now: now, component: component, includesShare: includesShare) == nil }.max { a, b in
            if a.expiration != b.expiration { return a.expiration < b.expiration }
            let ca = a.creation ?? .distantPast, cb = b.creation ?? .distantPast
            if ca != cb { return ca < cb }
            return a.uuid < b.uuid
        }
    }

    public static func installSet(_ profiles: [ProfileFacts], udid: String, pins: IPadRefreshPins, now: Date,
                                  includesShare: Bool) -> InstallProfiles? {
        guard let app = choose(profiles, udid: udid, pins: pins, now: now, includesShare: includesShare) else { return nil }
        let share = includesShare ? choose(profiles, udid: udid, pins: pins, now: now, component: .shareExtension) : nil
        guard !includesShare || share != nil else { return nil }
        return InstallProfiles(app: app, shareExtension: share)
    }

    /// The newest of AppShare's profiles (by CreationDate, then expiry): what a renewal just made.
    public static func newest(_ profiles: [ProfileFacts], pins: IPadRefreshPins, component: ProfileComponent = .app) -> ProfileFacts? {
        profiles.filter { isAppShares($0, pins: pins, component: component) }.max { a, b in
            let ca = a.creation ?? .distantPast, cb = b.creation ?? .distantPast
            if ca != cb { return ca < cb }
            if a.expiration != b.expiration { return a.expiration < b.expiration }
            return a.uuid < b.uuid
        }
    }
}

/// Reads every profile in the two folders Xcode and MobileDevice keep them in.
public struct ProfileReader {
    public let runner: CommandRunner
    public let dirs: [URL]

    public init(runner: CommandRunner, dirs: [URL]) {
        self.runner = runner
        self.dirs = dirs
    }

    public static let defaultDirs: [URL] = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [home.appendingPathComponent("Library/Developer/Xcode/UserData/Provisioning Profiles", isDirectory: true),
                home.appendingPathComponent("Library/MobileDevice/Provisioning Profiles", isDirectory: true)]
    }()

    /// Every readable profile. The bytes are read once and decoded from a private snapshot, so the
    /// facts are those of the bytes kept.
    public func all(scratch: URL) -> [ProfileFacts] {
        var found: [ProfileFacts] = []
        for dir in dirs {
            for file in Files.regularFiles(in: dir, suffix: ".mobileprovision") {
                if let facts = read(file, scratch: scratch) { found.append(facts) }
            }
        }
        return found
    }

    public func read(_ file: URL, scratch: URL) -> ProfileFacts? {
        guard let raw = try? Data(contentsOf: file) else { return nil }
        let snapshot = scratch.appendingPathComponent("profile-\(UUID().uuidString).mobileprovision")
        defer { try? FileManager.default.removeItem(at: snapshot) }
        guard (try? raw.write(to: snapshot)) != nil,
              let r = try? runner.run("/usr/bin/security", ["cms", "-D", "-i", snapshot.path], timeout: 20),
              r.status == 0 else { return nil }
        return ProfileFacts.parse(plist: r.stdout, path: file.path, raw: raw)
    }
}

/// Certificates: SHA-1s, subjects' OUs, and the codesigning identities `security` lists.
public enum Certificates {
    public static func sha1(_ der: Data) -> String {
        Insecure.SHA1.hash(data: der).map { String(format: "%02X", $0) }.joined()
    }

    public static func subjectOUs(der: Data) -> [String] {
        guard let cert = SecCertificateCreateWithData(nil, der as CFData),
              let values = SecCertificateCopyValues(cert, [kSecOIDX509V1SubjectName] as CFArray, nil) as? [String: Any],
              let subject = values[kSecOIDX509V1SubjectName as String] as? [String: Any],
              let items = subject[kSecPropertyKeyValue as String] as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            (item[kSecPropertyKeyLabel as String] as? String) == (kSecOIDOrganizationalUnitName as String)
                ? item[kSecPropertyKeyValue as String] as? String : nil
        }
    }

    /// The DER bytes of each PEM certificate in `text` (`security find-certificate -p`).
    public static func pems(_ text: String) -> [Data] {
        var out: [Data] = []
        var current: String?
        for line in text.split(whereSeparator: \.isNewline).map(String.init) {
            if line.hasPrefix("-----BEGIN CERTIFICATE-----") { current = "" }
            else if line.hasPrefix("-----END CERTIFICATE-----") {
                if let body = current, let der = Data(base64Encoded: body) { out.append(der) }
                current = nil
            } else if current != nil { current! += line.trimmingCharacters(in: .whitespaces) }
        }
        return out
    }

    /// One valid codesigning identity from `security find-identity -v -p codesigning`.
    public struct Identity: Equatable, Sendable {
        public var sha1: String
        public var name: String
    }

    public static func identities(_ listing: String) -> [Identity] {
        listing.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.trimmingCharacters(in: .whitespaces)
            guard let close = parts.firstIndex(of: ")"), Int(parts[..<close]) != nil else { return nil }
            let rest = parts[parts.index(after: close)...].trimmingCharacters(in: .whitespaces)
            guard rest.count > 42 else { return nil }
            let sha = String(rest.prefix(40))
            guard sha.allSatisfy(\.isHexDigit) else { return nil }
            var name = rest.dropFirst(40).trimmingCharacters(in: .whitespaces)
            guard name.hasPrefix("\""), name.hasSuffix("\""), name.count >= 2 else { return nil }
            name = String(name.dropFirst().dropLast())
            return Identity(sha1: sha.uppercased(), name: name)
        }
    }

    /// The full SHA-1 set a renewal compares before and after.
    public static func sha1Set(_ listing: String) -> Set<String> { Set(identities(listing).map(\.sha1)) }

    /// The pinned identity is listed as valid, under its Apple Development name.
    public static func pinnedListed(_ listing: String, pins: IPadRefreshPins) -> Bool {
        identities(listing).contains { $0.sha1 == pins.identity && $0.name.hasPrefix("Apple Development: ") && $0.name.hasSuffix(" (\(pins.certID))") }
    }

    /// The pinned certificate, among `security find-certificate -a -p` output, has the team as its OU.
    public static func pinnedTeam(_ pemText: String, pins: IPadRefreshPins) -> Bool {
        pems(pemText).contains { sha1($0) == pins.identity && subjectOUs(der: $0).contains(pins.team) }
    }
}
