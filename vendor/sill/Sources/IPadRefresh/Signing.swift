import Foundation

/// Signs a private unpacked copy for one device. The containing app seals the signed extension
/// and the resource bundle. Each executable is independently verified against the pinned identity.
public struct AppSigner {
    public let runner: CommandRunner
    public let pins: IPadRefreshPins

    public init(runner: CommandRunner, pins: IPadRefreshPins) {
        self.runner = runner
        self.pins = pins
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case profileNotAllowed
        case codesign(String)
        case verify(String)
        case adHoc
        case wrongSigner(String)
        case entitlements

        public var description: String {
            switch self {
            case .profileNotAllowed: "The development profiles do not authorize the complete AppShare package for this device"
            case .codesign(let why): "codesign failed: \(why)"
            case .verify(let why): "The signed copy does not meet the pinned requirement: \(why)"
            case .adHoc: "The signed copy is ad hoc"
            case .wrongSigner(let why): "The signed copy has the wrong signer: \(why)"
            case .entitlements: "The signed copy’s entitlements do not match AppShare’s expected set"
            }
        }
    }

    public func codesignArguments(app: URL, entitlements: URL) -> [String] {
        ["--force", "--sign", pins.identity, "--timestamp=none", "--generate-entitlement-der",
         "--entitlements", entitlements.path, app.path]
    }

    public func verifyArguments(app: URL) -> [String] {
        ["--verify", "--deep", "--strict", "-R", "=" + pins.requirement, app.path]
    }

    public func sign(_ contents: IPAInventory.Contents, profiles: InstallProfiles, udid: String, now: Date, work: URL) throws {
        let includesShare = contents.shareExtension != nil
        guard includesShare == (profiles.shareExtension != nil),
              ProfileSelection.judge(profiles.app, udid: udid, pins: pins, now: now, includesShare: includesShare) == nil else {
            throw Failure.profileNotAllowed
        }
        if let bundle = contents.shareExtension, let profile = profiles.shareExtension {
            guard ProfileSelection.judge(profile, udid: udid, pins: pins, now: now, component: .shareExtension) == nil else {
                throw Failure.profileNotAllowed
            }
            try sign(bundle, profile: profile, component: .shareExtension, includesShare: true, work: work)
        }
        try sign(contents.app, profile: profiles.app, component: .app, includesShare: includesShare, work: work)
    }

    private func sign(_ app: URL, profile: ProfileFacts, component: ProfileComponent, includesShare: Bool, work: URL) throws {
        let fm = FileManager.default
        let embedded = app.appendingPathComponent("embedded.mobileprovision")
        guard !fm.fileExists(atPath: embedded.path) else { throw Failure.codesign("the copy already has a profile") }
        if includesShare {
            let infoURL = app.appendingPathComponent("Info.plist")
            var format = PropertyListSerialization.PropertyListFormat.xml
            guard var info = try PropertyListSerialization.propertyList(from: Data(contentsOf: infoURL), format: &format) as? [String: Any],
                  IPAInventory.checkKeychainInfo(info, pins: pins, component: component) else { throw Failure.entitlements }
            let groups = pins.keychainInfo(for: component)
            if groups.contains(where: { info[$0.key] as? String != $0.value }) {
                for (key, group) in groups { info[key] = group }
                try PropertyListSerialization.data(fromPropertyList: info, format: format, options: 0).write(to: infoURL, options: .atomic)
            }
        }
        try profile.raw.write(to: embedded, options: .withoutOverwriting)
        let ent = work.appendingPathComponent(pins.bundleID(for: component) + ".entitlements.plist")
        let expected = pins.entitlements(for: component, includesShare: includesShare)
        try PropertyListSerialization.data(fromPropertyList: expected, format: .xml, options: 0).write(to: ent)
        let signed = try runner.run("/usr/bin/codesign", codesignArguments(app: app, entitlements: ent), timeout: 180)
        guard signed.status == 0 else { throw Failure.codesign(Self.firstLine(signed.err)) }
        let verified = try runner.run("/usr/bin/codesign", verifyArguments(app: app), timeout: 180)
        guard verified.status == 0 else { throw Failure.verify(Self.firstLine(verified.err)) }
        let shown = try runner.run("/usr/bin/codesign", ["--display", "--verbose=4", app.path], timeout: 60)
        guard shown.status == 0 else { throw Failure.verify(Self.firstLine(shown.err)) }
        try Self.judgeDisplay(shown.text, pins: pins, component: component)
        let ents = try runner.run("/usr/bin/codesign", ["--display", "--entitlements", "-", "--xml", app.path], timeout: 60)
        guard ents.status == 0, Self.exactlyPinned(ents.stdout, pins: pins, component: component, includesShare: includesShare) else {
            throw Failure.entitlements
        }
        guard try Data(contentsOf: embedded) == profile.raw else { throw Failure.profileNotAllowed }
    }

    /// `codesign --display --verbose=4`: not ad hoc, the pinned team, an Apple Development leaf of the
    /// pinned certificate's name, the bundle ID as the identifier.
    public static func judgeDisplay(_ text: String, pins: IPadRefreshPins, component: ProfileComponent = .app) throws {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        if lines.contains("Signature=adhoc") || lines.contains(where: { $0.hasPrefix("CodeDirectory") && $0.contains("adhoc") }) {
            throw Failure.adHoc
        }
        guard lines.contains("TeamIdentifier=\(pins.team)") else { throw Failure.wrongSigner("team") }
        guard let leaf = lines.first(where: { $0.hasPrefix("Authority=") }),
              leaf.hasPrefix("Authority=Apple Development: "), leaf.hasSuffix(" (\(pins.certID))") else {
            throw Failure.wrongSigner("authority")
        }
        guard lines.contains("Identifier=\(pins.bundleID(for: component))") else { throw Failure.wrongSigner("identifier") }
    }

    public static func exactlyPinned(_ xml: Data, pins: IPadRefreshPins, component: ProfileComponent = .app,
                                     includesShare: Bool = false) -> Bool {
        guard let dict = (try? PropertyListSerialization.propertyList(from: xml, format: nil)) as? [String: Any],
              Set(dict.keys) == Set(pins.entitlements(for: component, includesShare: includesShare).keys) else { return false }
        return dict["application-identifier"] as? String == pins.applicationIdentifier(for: component)
            && dict["com.apple.developer.team-identifier"] as? String == pins.team
            && dict["get-task-allow"] as? Bool == true
            && (!includesShare || dict["keychain-access-groups"] as? [String] == pins.keychainGroups(for: component))
    }

    static func firstLine(_ s: String) -> String {
        String(s.split(whereSeparator: \.isNewline).first.map(String.init)?.prefix(240) ?? "")
    }
}
