import Foundation

/// Signs an unpacked copy of the stored build for one device: the chosen profile embedded, exactly
/// the three entitlements the Xcode-signed install carries, the pinned identity, then the pinned
/// requirement checked. Never ad hoc. AppShare_AppShareNetwork.bundle holds only resources and stays
/// unsigned, sealed by the app's signature, as in the Xcode-signed build.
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
            case .profileNotAllowed: "The profile does not allow AppShare’s three entitlements"
            case .codesign(let why): "codesign failed: \(why)"
            case .verify(let why): "The signed copy does not meet the pinned requirement: \(why)"
            case .adHoc: "The signed copy is ad hoc"
            case .wrongSigner(let why): "The signed copy has the wrong signer: \(why)"
            case .entitlements: "The signed copy’s entitlements are not exactly AppShare’s three"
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

    /// The entitlements plist, each allowed by `profile`.
    public func entitlementsPlist(for profile: ProfileFacts) throws -> Data {
        guard profile.applicationIdentifier == pins.applicationIdentifier, profile.entitlementTeam == pins.team,
              profile.getTaskAllow else { throw Failure.profileNotAllowed }
        return try PropertyListSerialization.data(fromPropertyList: pins.entitlements, format: .xml, options: 0)
    }

    public func sign(app: URL, profile: ProfileFacts, work: URL) throws {
        let fm = FileManager.default
        let embedded = app.appendingPathComponent("embedded.mobileprovision")
        guard !fm.fileExists(atPath: embedded.path) else { throw Failure.codesign("the copy already has a profile") }
        try profile.raw.write(to: embedded, options: .withoutOverwriting)
        let ent = work.appendingPathComponent("entitlements.plist")
        try entitlementsPlist(for: profile).write(to: ent)
        let signed = try runner.run("/usr/bin/codesign", codesignArguments(app: app, entitlements: ent), timeout: 180)
        guard signed.status == 0 else { throw Failure.codesign(Self.firstLine(signed.err)) }
        let verified = try runner.run("/usr/bin/codesign", verifyArguments(app: app), timeout: 180)
        guard verified.status == 0 else { throw Failure.verify(Self.firstLine(verified.err)) }
        let shown = try runner.run("/usr/bin/codesign", ["--display", "--verbose=4", app.path], timeout: 60)
        try Self.judgeDisplay(shown.text, pins: pins)
        let ents = try runner.run("/usr/bin/codesign", ["--display", "--entitlements", "-", "--xml", app.path], timeout: 60)
        guard ents.status == 0, Self.exactlyPinned(ents.stdout, pins: pins) else { throw Failure.entitlements }
    }

    /// `codesign --display --verbose=4`: not ad hoc, the pinned team, an Apple Development leaf of the
    /// pinned certificate's name, the bundle ID as the identifier.
    public static func judgeDisplay(_ text: String, pins: IPadRefreshPins) throws {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        if lines.contains("Signature=adhoc") || lines.contains(where: { $0.hasPrefix("CodeDirectory") && $0.contains("adhoc") }) {
            throw Failure.adHoc
        }
        guard lines.contains("TeamIdentifier=\(pins.team)") else { throw Failure.wrongSigner("team") }
        guard let leaf = lines.first(where: { $0.hasPrefix("Authority=") }),
              leaf.hasPrefix("Authority=Apple Development: "), leaf.hasSuffix(" (\(pins.certID))") else {
            throw Failure.wrongSigner("authority")
        }
        guard lines.contains("Identifier=\(pins.bundleID)") else { throw Failure.wrongSigner("identifier") }
    }

    /// The signed entitlements are exactly the three.
    public static func exactlyPinned(_ xml: Data, pins: IPadRefreshPins) -> Bool {
        guard let dict = (try? PropertyListSerialization.propertyList(from: xml, format: nil)) as? [String: Any],
              Set(dict.keys) == Set(pins.entitlements.keys) else { return false }
        return dict["application-identifier"] as? String == pins.applicationIdentifier
            && dict["com.apple.developer.team-identifier"] as? String == pins.team
            && dict["get-task-allow"] as? Bool == true
    }

    static func firstLine(_ s: String) -> String {
        String(s.split(whereSeparator: \.isNewline).first.map(String.init)?.prefix(240) ?? "")
    }
}
