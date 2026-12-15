import Foundation
// The iPad refresh (Sources/IPadRefresh): profile selection, the renewal's guard, "No Accounts", the
// entitlements and the code requirement, the install's one retry, the scheduler, the stored build's
// stamp and inventory, and the pins against scripts/mac-signing.sh. Every external command is the
// fake runner below: nothing here provisions, installs, signs or moves a real profile. Its files live
// in a temporary folder; the certificate is a throwaway self-signed one run.sh makes.
var failures = 0, checks = 0
func check(_ ok: Bool, _ what: @autoclosure () -> String, line: Int = #line) {
    checks += 1
    if !ok { failures += 1; print("FAIL (line \(line)): \(what())") }
}
func manifestParks(_ manifest: String, original: String, parked: String) -> Bool {
    func same(_ field: String, _ expected: String) -> Bool {
        URL(fileURLWithPath: field).resolvingSymlinksInPath().path
            == URL(fileURLWithPath: expected).resolvingSymlinksInPath().path
    }
    let destinations = manifest.split(whereSeparator: \.isNewline).compactMap { line -> String? in
        let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard fields.count >= 2, same(fields[1], parked) else { return nil }
        return fields[0]
    }
    return destinations.count == 1 && same(destinations[0], original)
}

let env = ProcessInfo.processInfo.environment
let fm = FileManager.default
let temporary = env["TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? fm.temporaryDirectory
let worldRoot = temporary.appendingPathComponent("ipad-refresh-check-\(UUID().uuidString)")
let certDir = URL(fileURLWithPath: env["IPAD_CHECK_CERT_DIR"] ?? "")
guard let der = try? Data(contentsOf: certDir.appendingPathComponent("cert.der")),
      let pem = try? String(contentsOf: certDir.appendingPathComponent("cert.pem"), encoding: .utf8),
      let otherDER = try? Data(contentsOf: certDir.appendingPathComponent("other.der")) else {
    print("FAIL: run.sh makes the test certificates (IPAD_CHECK_CERT_DIR)")
    exit(1)
}
let pemText = pem
let pins = IPadRefreshPins(team: "CHECKTEAM1", certID: "CHECKCERT1", identity: Certificates.sha1(der), bundleID: "dev.appshare.ipad")
let udid = "00008142-0000000000000101"
let otherUDID = "00008150-0000000000000102"
let ny = TimeZone(identifier: "America/New_York")!
let iso = ISO8601DateFormatter()
func date(_ s: String) -> Date { iso.date(from: s)! }
var clock = date("2026-11-26T13:00:00Z")
let day: TimeInterval = 86_400

// MARK: The pins equal scripts/mac-signing.sh

check(IPadRefreshPins.appShare.team == env["MAC_TEAM"], "team \(IPadRefreshPins.appShare.team) vs mac_team \(env["MAC_TEAM"] ?? "-")")
check(IPadRefreshPins.appShare.certID == env["MAC_CERT_ID"], "certID vs mac_cert_id \(env["MAC_CERT_ID"] ?? "-")")
check(IPadRefreshPins.appShare.identity == env["MAC_FINGERPRINT"], "identity vs mac_default_fingerprint \(env["MAC_FINGERPRINT"] ?? "-")")
check(IPadRefreshPins.appShare.bundleID == "dev.appshare.ipad", "bundle ID")
check(IPadRefreshPins.appShare.applicationIdentifier == "5H4D7574Z4.dev.appshare.ipad", "application-identifier")

// MARK: Entitlements and the code requirement

check(IPadRefreshPins.appShare.requirement
      == #"anchor apple generic and certificate leaf = H"80F731EE19E02914C4634D57E8F7B1ADDDD63FD2" and certificate leaf[subject.OU] = "5H4D7574Z4""#,
      "requirement: \(IPadRefreshPins.appShare.requirement)")
let ents = IPadRefreshPins.appShare.entitlements
check(Set(ents.keys) == ["application-identifier", "com.apple.developer.team-identifier", "get-task-allow"], "exactly three entitlements: \(ents.keys)")
check(ents["application-identifier"] as? String == "5H4D7574Z4.dev.appshare.ipad", "entitlement application-identifier")
check(ents["com.apple.developer.team-identifier"] as? String == "5H4D7574Z4", "entitlement team")
check(ents["get-task-allow"] as? Bool == true, "entitlement get-task-allow")
let signer = AppSigner(runner: ProcessRunner(), pins: .appShare)
let appURL = URL(fileURLWithPath: "/x/AppShare.app"), entURL = URL(fileURLWithPath: "/x/e.plist")
check(signer.codesignArguments(app: appURL, entitlements: entURL)
      == ["--force", "--sign", "80F731EE19E02914C4634D57E8F7B1ADDDD63FD2", "--timestamp=none", "--generate-entitlement-der",
          "--entitlements", "/x/e.plist", "/x/AppShare.app"], "codesign arguments: \(signer.codesignArguments(app: appURL, entitlements: entURL))")
check(signer.verifyArguments(app: appURL) == ["--verify", "--deep", "--strict", "-R", "=" + IPadRefreshPins.appShare.requirement, "/x/AppShare.app"],
      "verify arguments")
let goodDisplay = "Executable=/x\nIdentifier=dev.appshare.ipad\nCodeDirectory v=20400 size=1 flags=0x0(none)\nAuthority=Apple Development: Someone (86RNYWFF97)\nAuthority=Apple Worldwide Developer Relations Certification Authority\nTeamIdentifier=5H4D7574Z4\n"
check((try? AppSigner.judgeDisplay(goodDisplay, pins: .appShare)) != nil, "a pinned signature passes")
func displayFails(_ text: String, _ expected: AppSigner.Failure) -> Bool {
    do { try AppSigner.judgeDisplay(text, pins: .appShare); return false } catch let f as AppSigner.Failure { return f == expected } catch { return false }
}
check(displayFails("Identifier=dev.appshare.ipad\nCodeDirectory v=20400 size=1 flags=0x2(adhoc)\nSignature=adhoc\nTeamIdentifier=not set\n", .adHoc), "ad hoc refused")
check(displayFails(goodDisplay.replacingOccurrences(of: "TeamIdentifier=5H4D7574Z4", with: "TeamIdentifier=OTHERTEAM1"), .wrongSigner("team")), "other team refused")
check(displayFails(goodDisplay.replacingOccurrences(of: "(86RNYWFF97)", with: "(OTHERCERT1)"), .wrongSigner("authority")), "other certificate refused")
check(displayFails(goodDisplay.replacingOccurrences(of: "Identifier=dev.appshare.ipad", with: "Identifier=dev.appshare.ipad.x"), .wrongSigner("identifier")),
      "other identifier refused")
func plist(_ d: [String: Any]) -> Data { try! PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0) }
check(AppSigner.exactlyPinned(plist(ents), pins: .appShare), "the three entitlements are exact")
var extra = ents; extra["aps-environment"] = "development"
check(!AppSigner.exactlyPinned(plist(extra), pins: .appShare), "a fourth entitlement refused")
var noDebug = ents; noDebug["get-task-allow"] = false
check(!AppSigner.exactlyPinned(plist(noDebug), pins: .appShare), "get-task-allow false refused")
var missingTeam = ents; missingTeam.removeValue(forKey: "com.apple.developer.team-identifier")
check(!AppSigner.exactlyPinned(plist(missingTeam), pins: .appShare), "a missing entitlement refused")

// MARK: Profiles

func facts(uuid: String, app: String? = nil, team: String? = nil, devices: [String] = [udid], certs: [Data]? = nil,
           getTaskAllow: Bool = true, platforms: [String] = ["iOS"], created: Date? = nil, expires: Date) -> ProfileFacts {
    var c: [String: [String]] = [:]
    for d in certs ?? [der] { c[Certificates.sha1(d)] = Certificates.subjectOUs(der: d) }
    let t = team ?? pins.team
    return ProfileFacts(path: "/p/\(uuid).mobileprovision", uuid: uuid, applicationIdentifier: app ?? pins.applicationIdentifier,
                        teamIdentifiers: [t], entitlementTeam: t, getTaskAllow: getTaskAllow, platforms: platforms, devices: devices,
                        certificates: c, creation: created ?? clock.addingTimeInterval(-day), expiration: expires, raw: Data())
}
check(Certificates.subjectOUs(der: der) == ["CHECKTEAM1"], "the test certificate's OU: \(Certificates.subjectOUs(der: der))")
let week = clock.addingTimeInterval(7 * day)
typealias R = ProfileSelection.Rejection
func judged(_ p: ProfileFacts) -> R? { ProfileSelection.judge(p, udid: udid, pins: pins, now: clock) }
check(judged(facts(uuid: "ok", expires: week)) == nil, "a right profile passes")
check(judged(facts(uuid: "w", app: "CHECKTEAM1.*", expires: week)) == .wildcard, "a wildcard is refused")
check(judged(facts(uuid: "w2", app: "CHECKTEAM1.dev.appshare.*", expires: week)) == .wildcard, "a partial wildcard is refused")
check(judged(facts(uuid: "td", app: "CHECKTEAM1.com.twindesk.ios", expires: week)) == .otherApp, "TwinDesk's is another app's")
check(judged(facts(uuid: "sfx", app: "CHECKTEAM1.dev.appshare.ipad.widget", expires: week)) == .otherApp, "a suffixed app ID is another app's")
check(judged(facts(uuid: "ot", app: "OTHERTEAM1.dev.appshare.ipad", team: "OTHERTEAM1", expires: week)) == .otherApp, "another team's app ID")
var mixedTeam = facts(uuid: "mt", expires: week); mixedTeam.entitlementTeam = "OTHERTEAM1"
check(judged(mixedTeam) == .otherTeam, "another entitlement team")
check(judged(facts(uuid: "gt", getTaskAllow: false, expires: week)) == .noGetTaskAllow, "no get-task-allow")
check(judged(facts(uuid: "tv", platforms: ["tvOS"], expires: week)) == .notIOS, "not iOS")
check(judged(facts(uuid: "dv", devices: [otherUDID], expires: week)) == .deviceMissing, "the device missing")
check(judged(facts(uuid: "cm", certs: [otherDER], expires: week)) == .certificateMissing, "the pinned certificate missing")
check(judged(facts(uuid: "ex", expires: clock.addingTimeInterval(-1))) == .expired, "expired")
check(judged(facts(uuid: "lc", devices: [udid.lowercased()], expires: week)) == nil, "UDIDs compare upper-case")
check(ProfileSelection.isAppShares(facts(uuid: "a", expires: week), pins: pins), "exact app ID is AppShare's")
check(!ProfileSelection.isAppShares(facts(uuid: "b", app: "CHECKTEAM1.com.twindesk.ios", expires: week), pins: pins), "TwinDesk's is not AppShare's")
let longest = ProfileSelection.choose([facts(uuid: "short", expires: clock.addingTimeInterval(3 * day)),
                                       facts(uuid: "long", expires: week),
                                       facts(uuid: "longer-but-other-device", devices: [otherUDID], expires: clock.addingTimeInterval(9 * day)),
                                       facts(uuid: "wild", app: "CHECKTEAM1.*", expires: clock.addingTimeInterval(9 * day))],
                                      udid: udid, pins: pins, now: clock)
check(longest?.uuid == "long", "choose: the longest-lasting usable profile, got \(longest?.uuid ?? "none")")
let tie = ProfileSelection.choose([facts(uuid: "old", created: clock.addingTimeInterval(-5 * day), expires: week),
                                   facts(uuid: "new", created: clock.addingTimeInterval(-1 * day), expires: week)], udid: udid, pins: pins, now: clock)
check(tie?.uuid == "new", "choose: a tie goes to the newest")
check(ProfileSelection.choose([facts(uuid: "x", expires: clock.addingTimeInterval(-1))], udid: udid, pins: pins, now: clock) == nil, "choose: none")

// MARK: Identities

let listing = "  1) \(pins.identity) \"Apple Development: Check (CHECKCERT1)\"\n  2) 1111111111111111111111111111111111111111 \"Developer ID Application: X (ZZZZZZZZZZ)\"\n     2 valid identities found\n"
check(Certificates.pinnedListed(listing, pins: pins), "the pinned identity is listed")
check(Certificates.sha1Set(listing) == [pins.identity, "1111111111111111111111111111111111111111"], "the SHA-1 set")
check(!Certificates.pinnedListed("     0 valid identities found\n", pins: pins), "no identity")
check(!Certificates.pinnedListed(listing.replacingOccurrences(of: "(CHECKCERT1)", with: "(OTHERCERT1)"), pins: pins), "a renamed identity")
check(Certificates.pinnedTeam(pem, pins: pins), "the pinned certificate's OU is the team")
check(!Certificates.pinnedTeam(pem, pins: IPadRefreshPins(team: "OTHERTEAM1", certID: "CHECKCERT1", identity: pins.identity, bundleID: pins.bundleID)),
      "another team's OU refused")

// MARK: "No Accounts" means Sign in to Xcode

check(XcodebuildOutput.classify("error: No Accounts: Add a new account in Accounts settings. (in target 'AppShareProvision')", status: 65) == .signedOut,
      "No Accounts → Sign in to Xcode")
check(XcodebuildOutput.classify("error: No Accounts (in target 'AppShareProvision' from project 'AppShareProvision')", status: 65) == .signedOut,
      "a bare No Accounts → Sign in to Xcode")
check(XcodebuildOutput.classify("error: No Account for Team \"CHECKTEAM1\". Add a new account in Accounts settings", status: 65) == .signedOut,
      "No Account for Team → Sign in to Xcode")
check(XcodebuildOutput.classify("xcode-select: error: tool 'xcodebuild' requires Xcode", status: 1) == .noXcode, "requires Xcode")
check(XcodebuildOutput.classify("** BUILD SUCCEEDED **", status: 0) == .succeeded, "success")
check(XcodebuildOutput.classify("warning: check the team in Accounts settings\n** BUILD SUCCEEDED **", status: 0) == .succeeded,
      "status 0 succeeds whatever the output says about accounts")
check(XcodebuildOutput.classify("error: Signing for \"AppShareProvision\" requires a development team.", status: 65) == .failed, "other failure")

// MARK: The fake world

/// An unsigned AppShare.app as the stage script stores it, at <root>/Payload/AppShare.app.
@discardableResult
func makeApp(in root: URL, includesShare: Bool = false) -> URL {
    let a = root.appendingPathComponent("Payload/AppShare.app")
    try! fm.createDirectory(at: a.appendingPathComponent("AppShare_AppShareNetwork.bundle"), withIntermediateDirectories: true)
    var info = ["CFBundleIdentifier": "dev.appshare.ipad", "CFBundleShortVersionString": "0.0.1",
                "CFBundleVersion": "18", "CFBundleExecutable": "AppShare"]
    if includesShare {
        // Xcode's unsigned device build drops AppIdentifierPrefix in the processed Info.plist.
        info["AppShareDefaultKeychainGroup"] = pins.bundleID
        info["AppShareHandoffKeychainGroup"] = pins.bundleID + ".handoff"
        let ext = a.appendingPathComponent(IPadRefreshRules.shareExtension)
        try! fm.createDirectory(at: ext, withIntermediateDirectories: true)
        fm.createFile(atPath: ext.appendingPathComponent(IPadRefreshRules.shareExecutable).path,
                      contents: Data("x".utf8), attributes: [.posixPermissions: 0o755])
        try! Data().write(to: ext.appendingPathComponent("PrivacyInfo.xcprivacy"))
        try! plist(["CFBundleIdentifier": pins.bundleID(for: .shareExtension), "CFBundleShortVersionString": "0.0.1",
                    "CFBundleVersion": "18", "CFBundleExecutable": IPadRefreshRules.shareExecutable,
                    "CFBundleDisplayName": "AppShare", "CFBundlePackageType": "XPC!", "AppShareHandoffKeychainGroup": pins.bundleID + ".handoff",
                    "NSExtension": ["NSExtensionPointIdentifier": "com.apple.share-services"]])
            .write(to: ext.appendingPathComponent("Info.plist"))
    }
    try! plist(info).write(to: a.appendingPathComponent("Info.plist"))
    fm.createFile(atPath: a.appendingPathComponent("AppShare").path, contents: Data("x".utf8), attributes: [.posixPermissions: 0o755])
    for f in ["Info.plist", "NetworkNotices.txt"] { try! Data().write(to: a.appendingPathComponent("AppShare_AppShareNetwork.bundle/\(f)")) }
    return a
}
/// `codesign --display --verbose=4` of a copy signed with the check's pins.
let checkDisplay = "Executable=/x/AppShare.app/AppShare\nIdentifier=dev.appshare.ipad\nCodeDirectory v=20500 size=1 flags=0x0(none)\n"
    + "Authority=Apple Development: Check (CHECKCERT1)\nAuthority=Apple Worldwide Developer Relations Certification Authority\nTeamIdentifier=CHECKTEAM1\n"
/// `codesign --display --entitlements - --xml` of that copy: exactly the three.
let checkEntitlements = plist(["application-identifier": "CHECKTEAM1.dev.appshare.ipad", "com.apple.developer.team-identifier": "CHECKTEAM1",
                               "get-task-allow": true])

final class Fake: CommandRunner, @unchecked Sendable {
    var calls: [[String]] = []
    var cmsRead: (() -> Void)?
    var xcodeInstalled = true
    var identities: String
    var certificatePEM: String
    var xcodebuild: (([String]) -> CommandResult)?
    var devicectl: (([String]) -> (Int32, String))?
    /// codesign's answers: the signing, --verify, --display --verbose=4 (stderr, as codesign writes
    /// it) and --display --entitlements (stdout).
    var signStatus: Int32 = 0
    var verifyStatus: Int32 = 0
    var display = checkDisplay
    var entitlements = checkEntitlements
    var includesShare = false
    var signBundle: ((URL, Data) -> Void)?
    var returnedEntitlements: [String: Data] = [:]
    var codesignCalls: [[String]] { calls.filter { $0.first == "/usr/bin/codesign" }.map { Array($0.dropFirst()) } }
    init(identities: String, certificatePEM: String) { self.identities = identities; self.certificatePEM = certificatePEM }
    func count(_ word: String) -> Int { calls.filter { $0.contains(word) }.count }
    func ok(_ s: String = "") -> CommandResult { CommandResult(status: 0, stdout: Data(s.utf8), stderr: Data()) }
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) throws -> CommandResult {
        calls.append([executable] + arguments)
        switch (executable, arguments.first) {
        case ("/usr/bin/xcode-select", _): return xcodeInstalled ? ok("/Applications/Xcode.app/Contents/Developer\n") : CommandResult(status: 2, stdout: Data(), stderr: Data())
        case ("/usr/bin/security", "find-identity"): return ok(identities)
        case ("/usr/bin/security", "find-certificate"): return ok(certificatePEM)
        case ("/usr/bin/security", "cms"):
            cmsRead?()
            return ok(String(decoding: (try? Data(contentsOf: URL(fileURLWithPath: arguments[3]))) ?? Data(), as: UTF8.self))
        case ("/usr/bin/xcrun", "xcodebuild"): return xcodebuild?(arguments) ?? ok("** BUILD SUCCEEDED **")
        case ("/usr/bin/ditto", "-x"):   // ditto -x -k IPA DIR: the stored build's app
            makeApp(in: URL(fileURLWithPath: arguments[3]), includesShare: includesShare)
            return ok()
        case ("/usr/bin/codesign", "--force"):
            if let app = arguments.last, let index = arguments.firstIndex(of: "--entitlements"),
               let ent = try? Data(contentsOf: URL(fileURLWithPath: arguments[index + 1])) {
                returnedEntitlements[app] = ent
                signBundle?(URL(fileURLWithPath: app), ent)
            }
            return CommandResult(status: signStatus, stdout: Data(), stderr: Data((signStatus == 0 ? "" : "error: signing failed").utf8))
        case ("/usr/bin/codesign", "--verify"):
            return CommandResult(status: verifyStatus, stdout: Data(), stderr: Data((verifyStatus == 0 ? "" : "test-requirement: code failed to satisfy specified code requirement(s)").utf8))
        case ("/usr/bin/codesign", "--display") where arguments.contains("--entitlements"):
            let signed = includesShare ? returnedEntitlements[arguments.last ?? ""] ?? entitlements : entitlements
            return CommandResult(status: 0, stdout: signed, stderr: Data())
        case ("/usr/bin/codesign", "--display"):
            let shown = arguments.last?.hasSuffix(".appex") == true
                ? display.replacingOccurrences(of: "Identifier=dev.appshare.ipad", with: "Identifier=dev.appshare.ipad.share")
                : display
            return CommandResult(status: 0, stdout: Data(), stderr: Data(shown.utf8))
        case ("/usr/bin/xcrun", "devicectl"):
            let (status, json) = devicectl?(arguments) ?? (1, "{}")
            if let i = arguments.firstIndex(of: "--json-output") { try? Data(json.utf8).write(to: URL(fileURLWithPath: arguments[i + 1])) }
            return CommandResult(status: status, stdout: Data(), stderr: Data((status == 0 ? "" : "ERROR: \(json)").utf8))
        default: return CommandResult(status: 127, stdout: Data(), stderr: Data("not faked: \(executable)".utf8))
        }
    }
}

struct World {
    let root: URL
    let xcodeProfiles: URL, deviceProfiles: URL, userData: URL, prefs: URL, scratch: URL, state: URL
    let fake: Fake

    init(_ name: String, account: Bool = true) {
        root = worldRoot.appendingPathComponent(name + "-" + UUID().uuidString)
        userData = root.appendingPathComponent("UserData")
        xcodeProfiles = userData.appendingPathComponent("Provisioning Profiles")
        deviceProfiles = root.appendingPathComponent("MobileDevice/Provisioning Profiles")
        prefs = root.appendingPathComponent("com.apple.dt.Xcode.plist")
        scratch = root.appendingPathComponent("scratch")
        state = root.appendingPathComponent("ios-developer")
        for d in [xcodeProfiles, deviceProfiles, scratch, state] { try! fm.createDirectory(at: d, withIntermediateDirectories: true) }
        let teams: [[String: Any]] = [["teamID": account ? pins.team : "OTHERTEAM1", "teamName": "Check", "teamType": "Personal Team"]]
        try! plist(["IDEProvisioningTeamByIdentifier": ["00000000-0000-0000-0000-000000000000": teams]]).write(to: prefs)
        fake = Fake(identities: listing, certificatePEM: pemText)
    }

    var paths: ProfileRenewer.Paths { .init(profileDirs: [xcodeProfiles, deviceProfiles], backupRoot: userData, xcodePreferences: prefs, scratch: scratch) }
    func renewer() -> ProfileRenewer { engine().renewer() }
    func engine(log: @escaping (String) -> Void = { _ in }) -> RefreshEngine {
        RefreshEngine(.init(runner: fake, pins: pins, store: StateStore(dir: state), renewal: paths, scratch: scratch,
                            now: { clock }, timeZone: ny, log: log))
    }
    func backups() -> [String] { ((try? fm.contentsOfDirectory(atPath: userData.path)) ?? []).filter { $0.hasPrefix(ProfileRenewer.backupPrefix) } }
    func files(_ dir: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() }
}

func profileData(uuid: String, app: String? = nil, team: String? = nil, devices: [String] = [udid], certs: [Data]? = nil,
                 created: Date? = nil, expires: Date, groups: [String] = []) -> Data {
    let t = team ?? pins.team
    return plist(["UUID": uuid, "TeamIdentifier": [t], "ApplicationIdentifierPrefix": [t],
                  "Platform": ["iOS"], "ProvisionedDevices": devices,
                  "DeveloperCertificates": certs ?? [der], "CreationDate": created ?? clock.addingTimeInterval(-day),
                  "ExpirationDate": expires,
                  "Entitlements": ["application-identifier": app ?? pins.applicationIdentifier,
                                   "com.apple.developer.team-identifier": t, "get-task-allow": true, "keychain-access-groups": groups]])
}
@discardableResult
func put(_ data: Data, _ dir: URL, _ name: String) -> URL {
    let url = dir.appendingPathComponent(name + ".mobileprovision")
    try! data.write(to: url)
    return url
}
/// AppShare's old profile in each folder, and others a renewal must never move.
func populate(_ w: World) -> (ours: [URL: Data], others: [URL: Data]) {
    let a = profileData(uuid: "old-xcode", expires: clock.addingTimeInterval(2 * day))
    let b = profileData(uuid: "old-device", expires: clock.addingTimeInterval(1 * day))
    let td = profileData(uuid: "twindesk", app: "CHECKTEAM1.com.twindesk.ios", expires: week)
    let wc = profileData(uuid: "wildcard", app: "CHECKTEAM1.*", expires: week)
    let ot = profileData(uuid: "otherteam", app: "OTHERTEAM1.dev.appshare.ipad", team: "OTHERTEAM1", expires: week)
    let ours = [put(a, w.xcodeProfiles, "old-xcode"): a, put(b, w.deviceProfiles, "old-device"): b]
    let others = [put(td, w.xcodeProfiles, "twindesk"): td, put(wc, w.deviceProfiles, "wildcard"): wc, put(ot, w.xcodeProfiles, "otherteam"): ot]
    return (ours, others)
}
func intact(_ files: [URL: Data]) -> Bool { files.allSatisfy { (try? Data(contentsOf: $0.key)) == $0.value } }
func gone(_ files: [URL: Data]) -> Bool { files.keys.allSatisfy { !fm.fileExists(atPath: $0.path) } }
/// xcodebuild as Xcode would answer: writes a new profile into Xcode's folder.
func issues(_ w: World, _ data: Data, output: String = "** BUILD SUCCEEDED **", status: Int32 = 0) -> ([String]) -> CommandResult {
    { _ in put(data, w.xcodeProfiles, "new"); return CommandResult(status: status, stdout: Data(output.utf8), stderr: Data()) }
}
let fresh = profileData(uuid: "fresh", created: clock, expires: clock.addingTimeInterval(7 * day))

// MARK: The renewal's guard

do {  // No account for the team: Sign in to Xcode, and no xcodebuild.
    let w = World("noaccount", account: false)
    let p = populate(w)
    let r = w.renewer().renew(udid: udid)
    check(r.state == .signedOut && r.message == "Sign in to Xcode: Xcode › Settings › Accounts, team CHECKTEAM1",
          "no account → Sign in to Xcode with the pinned team, got \(r.state) \(r.message)")
    check(w.fake.count("xcodebuild") == 0, "no account → no xcodebuild")
    check(intact(p.ours) && intact(p.others) && w.backups().isEmpty, "no account → nothing moved")
}
do {  // No Xcode.
    let w = World("noxcode")
    w.fake.xcodeInstalled = false
    let p = populate(w)
    let r = w.renewer().renew(udid: udid)
    check(r.state == .noXcode && w.fake.count("xcodebuild") == 0 && intact(p.ours), "no Xcode → nothing runs")
    check(XcodeProbe(runner: w.fake, preferences: w.prefs).state(team: pins.team) == .missing, "the page says Install Xcode")
}
do {  // No pinned identity: nothing runs.
    let w = World("noidentity")
    w.fake.identities = "  1) 1111111111111111111111111111111111111111 \"Apple Development: Other (OTHERCERT1)\"\n     1 valid identities found\n"
    let p = populate(w)
    let r = w.renewer().renew(udid: udid)
    check(r.state == .noIdentity, "no identity → noIdentity, got \(r.state)")
    check(w.fake.count("xcodebuild") == 0 && intact(p.ours) && intact(p.others) && w.backups().isEmpty, "no identity → nothing runs or moves")
    let w2 = World("wrongteam")
    w2.fake.certificatePEM = ""
    check(w2.renewer().renew(udid: udid).state == .noIdentity && w2.fake.count("xcodebuild") == 0, "the pinned certificate not found → nothing runs")
}
do {  // Success: the exact command, the stub, only AppShare's profiles moved and then deleted.
    let w = World("success")
    let p = populate(w)
    var args: [String] = []
    var stub = ""
    w.fake.xcodebuild = { a in
        args = a
        if let i = a.firstIndex(of: "-project") {
            stub = (try? String(contentsOf: URL(fileURLWithPath: a[i + 1]).appendingPathComponent("project.pbxproj"), encoding: .utf8)) ?? ""
        }
        check(gone(p.ours) && intact(p.others), "while xcodebuild runs, only AppShare's profiles are aside")
        return issues(w, fresh)(a)
    }
    let r = w.renewer().renew(udid: udid)
    check(r.state == .renewed && r.profileUUID == "fresh", "success → renewed fresh, got \(r.state) \(r.message)")
    check(gone(p.ours), "success → the old AppShare profiles go with the backup")
    check(intact(p.others), "success → TwinDesk's, wildcard and other team's untouched")
    check(w.backups().isEmpty, "success → the backup is gone")
    check(args.contains("-allowProvisioningUpdates") && !args.contains("-allowProvisioningDeviceRegistration"), "updates, never device registration")
    check(Array(args.prefix(1)) == ["xcodebuild"] && args.contains("DEVELOPMENT_TEAM=CHECKTEAM1") && args.contains("CODE_SIGN_STYLE=Automatic")
          && args.contains("generic/platform=iOS") && args.last == "build", "the xcodebuild command: \(args)")
    check(stub.contains("PRODUCT_BUNDLE_IDENTIFIER = dev.appshare.ipad;") && stub.contains("DEVELOPMENT_TEAM = CHECKTEAM1;"), "the stub's bundle ID and team")
    check(!stub.contains("CODE_SIGN_ENTITLEMENTS") && !stub.contains("SystemCapabilities"), "the stub has no entitlements or capabilities")
    check(!fm.fileExists(atPath: w.userData.appendingPathComponent(ProfileRenewer.lockName).path), "the renewal lock is released")
}
do {  // A new identity during the run fails it and restores.
    let w = World("newidentity")
    let p = populate(w)
    w.fake.xcodebuild = { a in
        w.fake.identities = listing + "  3) 2222222222222222222222222222222222222222 \"Apple Development: Check (CHECKCERT2)\"\n"
        return issues(w, fresh)(a)
    }
    let r = w.renewer().renew(udid: udid)
    check(r.state == .newIdentity && r.addedIdentities == ["2222222222222222222222222222222222222222"], "a new identity fails the run: \(r.state)")
    check(r.message.contains("did not use or revoke"), "its message says AppShare did not use or revoke it")
    check(intact(p.ours) && intact(p.others) && w.backups().isEmpty, "a new identity → the profiles are back, the backup gone")
}
do {  // A signing identity removed during the run fails it too, with its own message.
    let w = World("removedidentity")
    let p = populate(w)
    w.fake.xcodebuild = { a in
        w.fake.identities = "  1) \(pins.identity) \"Apple Development: Check (CHECKCERT1)\"\n     1 valid identities found\n"
        return issues(w, fresh)(a)
    }
    let r = w.renewer().renew(udid: udid)
    check(r.state == .newIdentity && r.addedIdentities.isEmpty && r.message == RenewalOutcome.identityRemovedMessage,
          "a removed identity → its own message, not \"Xcode created\": \(r.message)")
    check(intact(p.ours) && intact(p.others) && w.backups().isEmpty, "a removed identity → the profiles are back")
}
for (name, bad) in [("missingudid", profileData(uuid: "fresh", devices: [otherUDID], created: clock, expires: week)),
                    ("missingcert", profileData(uuid: "fresh", certs: [otherDER], created: clock, expires: week))] {
    let w = World(name)
    let p = populate(w)
    w.fake.xcodebuild = issues(w, bad)
    let r = w.renewer().renew(udid: udid)
    check(r.state == .failed && r.message.contains("does not list this device and certificate"),
          "\(name) → rejected before commit with the profile mismatch reason: \(r.message)")
    check(intact(p.ours) && intact(p.others) && w.backups().isEmpty, "\(name) → restored, backup gone")
}
do {  // No Accounts from xcodebuild itself: Sign in to Xcode, restored.
    let w = World("xcbnoaccounts")
    let p = populate(w)
    w.fake.xcodebuild = { _ in CommandResult(status: 65, stdout: Data("error: No Accounts: Add a new account in Accounts settings.".utf8), stderr: Data()) }
    let r = w.renewer().renew(udid: udid)
    check(r.state == .signedOut && intact(p.ours) && w.backups().isEmpty, "xcodebuild's No Accounts → Sign in to Xcode, restored")
}
do {  // Xcode answers with a profile that was moved aside (not new): failed, restored.
    let w = World("notnew")
    let p = populate(w)
    w.fake.xcodebuild = issues(w, profileData(uuid: "old-xcode", created: clock, expires: week))
    check(w.renewer().renew(udid: udid).state == .failed && intact(p.ours), "a profile that was moved aside is not new")
}
do {  // An interrupted run's backup is restored first; nothing is ever overwritten.
    let w = World("recover")
    let orig = w.xcodeProfiles.appendingPathComponent("parked.mobileprovision")
    let data = profileData(uuid: "parked", expires: week)
    let backup = w.userData.appendingPathComponent(ProfileRenewer.backupPrefix + "AAAAAA")
    try! fm.createDirectory(at: backup, withIntermediateDirectories: true)
    let parked = backup.appendingPathComponent("000-parked.mobileprovision")
    try! data.write(to: parked)
    try! Data("\(orig.path)\t\(parked.path)\n\(w.xcodeProfiles.path)/never-moved.mobileprovision\t\(backup.path)/001-never-moved.mobileprovision\n".utf8)
        .write(to: backup.appendingPathComponent(ProfileRenewer.manifestName))
    check(w.renewer().recoverIfIdle(), "recovery succeeds")
    check((try? Data(contentsOf: orig)) == data && w.backups().isEmpty, "the parked profile is back and the backup gone")

    let clash = World("clash")
    let o2 = clash.xcodeProfiles.appendingPathComponent("taken.mobileprovision")
    try! Data("newer bytes".utf8).write(to: o2)
    let b2 = clash.userData.appendingPathComponent(ProfileRenewer.backupPrefix + "BBBBBB")
    try! fm.createDirectory(at: b2, withIntermediateDirectories: true)
    let p2 = b2.appendingPathComponent("000-taken.mobileprovision")
    try! Data("older bytes".utf8).write(to: p2)
    try! Data("\(o2.path)\t\(p2.path)\n".utf8).write(to: b2.appendingPathComponent(ProfileRenewer.manifestName))
    check(!clash.renewer().recoverIfIdle(), "a name taken by other bytes is not overwritten (recovery reports it)")
    check((try? String(contentsOf: o2, encoding: .utf8)) == "newer bytes" && fm.fileExists(atPath: p2.path), "both copies kept")
    clash.fake.xcodebuild = issues(clash, fresh)
    check(clash.renewer().renew(udid: udid).state == .failed && clash.fake.count("xcodebuild") == 0,
          "a backup that cannot be restored stops the next renewal before xcodebuild")
    try! Data("older bytes".utf8).write(to: o2, options: .atomic)
    check(clash.renewer().recoverIfIdle() && !fm.fileExists(atPath: p2.path) && clash.backups().isEmpty, "identical bytes: the parked copy is dropped")

    let w3 = World("recoverfirst")
    let o3 = w3.deviceProfiles.appendingPathComponent("aside.mobileprovision")
    let d3 = profileData(uuid: "aside", expires: clock.addingTimeInterval(2 * day))
    let b3 = w3.userData.appendingPathComponent(ProfileRenewer.backupPrefix + "CCCCCC")
    try! fm.createDirectory(at: b3, withIntermediateDirectories: true)
    try! d3.write(to: b3.appendingPathComponent("000-aside.mobileprovision"))
    try! Data("\(o3.path)\t\(b3.path)/000-aside.mobileprovision\n".utf8).write(to: b3.appendingPathComponent(ProfileRenewer.manifestName))
    var sawParked = false
    w3.fake.xcodebuild = { a in
        let interrupted = ProfileRenewer.backupPrefix + "CCCCCC"
        for name in w3.backups() where name != interrupted {
            let dir = w3.userData.appendingPathComponent(name)
            guard let manifest = try? String(contentsOf: dir.appendingPathComponent(ProfileRenewer.manifestName), encoding: .utf8) else { continue }
            let parked = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent != ProfileRenewer.manifestName }
            if parked.contains(where: { file in
                (try? Data(contentsOf: file)) == d3
                    && manifestParks(manifest, original: o3.path, parked: file.path)
            }) {
                sawParked = !fm.fileExists(atPath: o3.path)
            }
        }
        return issues(w3, fresh)(a)
    }
    let r3 = w3.renewer().renew(udid: udid)
    check(r3.state == .renewed && sawParked && w3.backups().isEmpty, "a renewal restores an interrupted backup first, then moves it aside itself")
}
do {  // A renewal that stops early (signed out) still restores an interrupted run's backup first.
    let w = World("recoversignedout", account: false)
    let orig = w.xcodeProfiles.appendingPathComponent("parked.mobileprovision")
    let data = profileData(uuid: "parked", expires: week)
    let backup = w.userData.appendingPathComponent(ProfileRenewer.backupPrefix + "DDDDDD")
    try! fm.createDirectory(at: backup, withIntermediateDirectories: true)
    try! data.write(to: backup.appendingPathComponent("000-parked.mobileprovision"))
    try! Data("\(orig.path)\t\(backup.path)/000-parked.mobileprovision\n".utf8).write(to: backup.appendingPathComponent(ProfileRenewer.manifestName))
    let r = w.renewer().renew(udid: udid)
    check(r.state == .signedOut && (try? Data(contentsOf: orig)) == data && w.backups().isEmpty,
          "signed out → the interrupted backup is restored anyway: \(r.state)")
}
do {  // A lock directory without its pid: young, its owner may be between mkdir and the write; old, taken over.
    let w = World("pidlock")
    let url = w.userData.appendingPathComponent("young.lock")
    try! fm.createDirectory(at: url, withIntermediateDirectories: true)
    check((try? PidLock(url).acquire()) == nil, "a lock made under 5 s ago without its pid is not taken over")
    try! fm.setAttributes([.modificationDate: Date().addingTimeInterval(-10)], ofItemAtPath: url.path)
    check((try? PidLock(url).acquire()) != nil, "an older lock without a pid is taken over")
    PidLock(url).release()
}
do {  // One renewal at a time: a live owner blocks; a dead one is taken over.
    let w = World("lock")
    let lockURL = w.userData.appendingPathComponent(ProfileRenewer.lockName)
    _ = try! PidLock(lockURL).acquire(pid: getppid())
    check(w.renewer().renew(udid: udid).state == .busy && w.fake.count("xcodebuild") == 0, "a live owner's lock → busy, no xcodebuild")
    PidLock(lockURL).release()
    _ = try! PidLock(lockURL).acquire(pid: 999_999)
    w.fake.xcodebuild = issues(w, fresh)
    check(w.renewer().renew(udid: udid).state == .renewed, "a dead owner's lock is taken over")
}

// MARK: The install: one retry, no loop

let deviceJSON = """
{"result":{"devices":[
 {"identifier":"11111111-AAAA-BBBB-CCCC-000000000001","properties":{"hardware":{"udid":"\(udid)","deviceType":"iPad","reality":"physical"},
  "connection":{"pairingState":"paired","transportType":"localNetwork"},"state":{"name":"Test iPad","developerModeStatus":"enabled"}}},
 {"identifier":"11111111-AAAA-BBBB-CCCC-000000000002","properties":{"hardware":{"udid":"\(otherUDID)","deviceType":"iPhone","reality":"physical"},
  "connection":{"pairingState":"paired"},"state":{"name":"Test iPhone","developerModeStatus":"disabled"}}},
 {"identifier":"11111111-AAAA-BBBB-CCCC-000000000003","properties":{"hardware":{"udid":"00008150-00000000000000AA","deviceType":"iPad","reality":"physical"},
  "connection":{"pairingState":"unpaired"},"state":{"name":"Unpaired"}}},
 {"identifier":"11111111-AAAA-BBBB-CCCC-000000000004","properties":{"hardware":{"udid":"ABCDEF01-0000000000000004","deviceType":"iPad","reality":"simulated"},
  "connection":{"pairingState":"paired"},"state":{"name":"Simulator"}}}
]}}
"""
let listed = DeviceList.parse(Data(deviceJSON.utf8))
check(listed.map(\.udid) == [udid, otherUDID], "paired physical devices only: \(listed.map(\.udid))")
check(listed.first?.name == "Test iPad" && listed.first?.developerMode == true && listed.last?.developerMode == false, "names and Developer Mode")
let legacy = #"{"result":{"devices":[{"identifier":"X1","hardwareProperties":{"udid":"\#(udid)","deviceType":"iPad","reality":"physical"},"connectionProperties":{"pairingState":"paired"},"deviceProperties":{"name":"Legacy","developerModeStatus":"enabled"}}]}}"#
check(DeviceList.parse(Data(legacy.utf8)).first?.name == "Legacy", "the older field names")
let appsJSON = #"{"result":{"apps":[{"bundleIdentifier":"dev.appshare.ipad","url":"file:///private/var/containers/Bundle/Application/A/AppShare.app/"},{"bundleIdentifier":"dev.appshare.ipad.QXYZ"},{"bundleIdentifier":"com.other"}]}}"#
let apps = DeviceList.apps(Data(appsJSON.utf8), bundleID: "dev.appshare.ipad")
check(apps?.exact == 1 && apps?.suffixed == ["dev.appshare.ipad.QXYZ"] && apps?.url?.hasSuffix("AppShare.app/") == true, "info apps: exact, suffixed, URL")

let iPad = PairedDevice(udid: udid, identifier: "I", name: "Test iPad", type: "iPad", developerMode: true)
let installedJSON = #"{"result":{"installedApplications":[{"bundleID":"dev.appshare.ipad","installationURL":"file:///private/var/containers/Bundle/Application/B/AppShare.app/"}]}}"#
let coreError = #"{"error":{"domain":"com.apple.dt.CoreDeviceError","code":3002}}"#
func installRun(_ answers: [(Int32, String)], locked: Bool?) -> (Result<String?, Error>, Fake) {
    let w = World("install")
    var queue = answers
    w.fake.devicectl = { a in
        if a.contains("install") { return queue.isEmpty ? (1, coreError) : queue.removeFirst() }
        if a.contains("lockState") { return locked.map { (0, #"{"result":{"passcodeRequired":\#($0)}}"#) } ?? (1, "{}") }
        return (1, "{}")
    }
    let control = DeviceControl(runner: w.fake, scratch: w.scratch, log: { _ in })
    return (Result { try control.install(URL(fileURLWithPath: "/x/AppShare.app"), on: iPad, bundleID: "dev.appshare.ipad") }, w.fake)
}
do {
    let (r, f) = installRun([(1, coreError), (0, installedJSON)], locked: nil)
    check((try? r.get()) == "file:///private/var/containers/Bundle/Application/B/AppShare.app/", "a CoreDeviceError is retried once, then installs")
    check(f.count("install") == 2, "two install calls, got \(f.count("install"))")
    check(!f.calls.contains { $0.contains("uninstall") }, "never uninstall")
}
do {
    let (r, f) = installRun([(1, coreError), (1, coreError), (1, coreError)], locked: true)
    if case .failure(let e as DeviceControl.Failure) = r { check(e == .unlock("iPad") && e.description == "Unlock the iPad, then Refresh now", "locked → Unlock the iPad") }
    else { check(false, "two CoreDeviceErrors on a locked iPad must fail with Unlock") }
    check(f.count("install") == 2 && f.count("lockState") == 1 && f.calls.count == 3, "exactly one retry and one lock check, no loop: \(f.calls.count) calls")
}
do {
    let (r, f) = installRun([(1, #"{"error":{"domain":"NSPOSIXErrorDomain","code":2}}"#)], locked: false)
    if case .failure(let e as DeviceControl.Failure) = r, case .install = e { check(true, "") } else { check(false, "another error → install failure") }
    check(f.count("install") == 1, "no retry on another error, got \(f.count("install"))")
}
do {
    let (r, _) = installRun([(0, #"{"result":{"installedApplications":[{"bundleID":"com.other"}]}}"#)], locked: nil)
    if case .failure(let e as DeviceControl.Failure) = r, case .unconfirmed = e { check(true, "") } else { check(false, "an answer without the bundle ID is unconfirmed") }
}

// MARK: The scheduler

let expiry = date("2026-12-03T11:08:54Z")
let on = RefreshSettings(device: udid, deviceName: "Test iPad", deviceType: "iPad", on: true, auto: true)
let cachedArm = RefreshScheduler.arm(settings: on, receipt: nil, cachedExpiry: expiry, floor: nil)
check(cachedArm.arming?.source == .cached && cachedArm.arming?.due == expiry.addingTimeInterval(-3 * day) && cachedArm.floor == expiry,
      "cached: due = expiry − 3 d, floor kept")
check(RefreshScheduler.armedLine(cachedArm.arming!, timeZone: ny)
      == "[ipad-refresh] automatic refresh armed for \(udid) from cached profiles (no install receipt): profiles until 2026-12-03T06:08:54-05:00, due 2026-11-30T06:08:54-05:00 (3 days before), retry every 6 h",
      "the armed line: \(RefreshScheduler.armedLine(cachedArm.arming!, timeZone: ny))")
let receipt = InstallReceipt(udid: udid, bundleID: "dev.appshare.ipad", profileUUID: "r", profileExpiry: expiry.addingTimeInterval(2 * day),
                             installed: clock, identity: pins.identity, team: pins.team, ipaSHA256: String(repeating: "a", count: 64),
                             installURL: nil, version: "0.0.1", build: "18")
let receiptArm = RefreshScheduler.arm(settings: on, receipt: receipt, cachedExpiry: expiry, floor: expiry)
check(receiptArm.arming?.source == .receipt && receiptArm.arming?.expiry == receipt.profileExpiry && receiptArm.floor == nil,
      "a receipt wins and drops the floor")
check(RefreshScheduler.armedLine(receiptArm.arming!, timeZone: ny).contains("from install receipt: profiles until 2026-12-05T06:08:54-05:00"), "receipt line")
check(receiptArm.arming?.due == receipt.profileExpiry.addingTimeInterval(-3 * day), "a receipt's due = its expiry − 3 d")
let later = RefreshScheduler.arm(settings: on, receipt: nil, cachedExpiry: expiry.addingTimeInterval(7 * day), floor: expiry)
check(later.arming?.expiry == expiry && later.floor == expiry, "a renewed but not installed profile never moves the due time later")
let earlier = RefreshScheduler.arm(settings: on, receipt: nil, cachedExpiry: expiry.addingTimeInterval(-day), floor: expiry)
check(earlier.arming?.expiry == expiry.addingTimeInterval(-day), "an earlier cached expiry lowers the floor")
let floorOnly = RefreshScheduler.arm(settings: on, receipt: nil, cachedExpiry: nil, floor: expiry)
check(floorOnly.arming?.source == .cached && floorOnly.arming?.expiry == expiry && floorOnly.arming?.due == expiry.addingTimeInterval(-3 * day)
      && floorOnly.floor == expiry, "no usable cached profile (expired): the floor keeps the device armed")
check(RefreshScheduler.arm(settings: on, receipt: nil, cachedExpiry: nil, floor: nil) == (nil, nil), "nothing cached and no floor: not armed")
var off = on; off.on = false
check(RefreshScheduler.arm(settings: off, receipt: nil, cachedExpiry: expiry, floor: expiry).arming == nil
      && RefreshScheduler.arm(settings: off, receipt: nil, cachedExpiry: expiry, floor: expiry).floor == nil, "switched off: nothing armed, floor dropped")
let due = cachedArm.arming!.due
var noAuto = on; noAuto.auto = false
check(RefreshScheduler.next(settings: noAuto, arming: cachedArm.arming, retryNotBefore: nil) == nil, "auto off: no next time")
check(RefreshScheduler.next(settings: on, arming: cachedArm.arming, retryNotBefore: due.addingTimeInterval(3600)) == due.addingTimeInterval(3600), "a later retry wins")
check(RefreshScheduler.next(settings: on, arming: cachedArm.arming, retryNotBefore: due.addingTimeInterval(-3600)) == due, "an earlier retry does not")
check(RefreshScheduler.retryAfter(attemptStart: clock, succeeded: false, newExpiry: nil, now: clock) == clock.addingTimeInterval(6 * 3600), "failure → +6 h")
check(RefreshScheduler.retryAfter(attemptStart: clock, succeeded: true, newExpiry: clock.addingTimeInterval(7 * day), now: clock) == nil, "success → no hold")
check(RefreshScheduler.retryAfter(attemptStart: clock, succeeded: true, newExpiry: clock.addingTimeInterval(2 * day), now: clock) == clock.addingTimeInterval(6 * 3600),
      "success with a profile still due → +6 h (no loop)")
var log = RefreshScheduler.LineLog()
check(log.line(for: cachedArm.arming!, timeZone: ny) != nil && log.line(for: cachedArm.arming!, timeZone: ny) == nil, "one armed line per schedule")
check(log.line(for: receiptArm.arming!, timeZone: ny) != nil, "a new line for a new source")
var restarted = RefreshScheduler.LineLog()
check(restarted.line(for: cachedArm.arming!, timeZone: ny) != nil, "again after a restart")
check(RefreshScheduler.newer(expiry.addingTimeInterval(1), than: expiry) && !RefreshScheduler.newer(expiry, than: expiry), "newer than armed")

// MARK: The engine: configure, the floor, the retry persisted, no automatic run without the app

/// The stored build and its stamp; the stamp's sha256 is the fake IPA's unless `matching` is false.
func storeIPA(_ w: World, matching: Bool = true, includesShare: Bool? = nil) {
    let ipa = w.state.appendingPathComponent("AppShare.ipa")
    try! Data("not really an ipa".utf8).write(to: ipa)
    let sha = matching ? try! IPAInventory.sha256(of: ipa) : String(repeating: "c", count: 64)
    w.fake.includesShare = includesShare == true
    let share = includesShare.map { "shareExtension=\($0)\n" } ?? ""
    try! Data("inputs=x\nhead=y\nsha256=\(sha)\nversion=0.0.1\nbuild=18\n\(share)stored=2026-11-26T12:00:00Z\n".utf8)
        .write(to: w.state.appendingPathComponent("AppShare.ipa.stamp"))
}
do {
    let w = World("engine")
    put(profileData(uuid: "cached", expires: clock.addingTimeInterval(2 * day)), w.xcodeProfiles, "cached")
    var lines: [String] = []
    let e = w.engine { lines.append($0) }
    let s = try! e.configure(device: udid.lowercased(), name: "Test iPad", type: "iPad", on: nil, auto: nil)
    check(s.device == udid && !s.on && s.auto, "a new device: off, automatic on by default")
    try! e.configure(device: nil, on: true, auto: nil)
    let page = e.page()
    check(page.configured?.on == true && page.armed?.source == RefreshScheduler.Source.cached.rawValue, "switched on: armed from cached profiles")
    check(page.profile?.source == "cached Xcode profile" && page.profile?.uuid == "cached", "the page's profile and source")
    check(StateStore(dir: w.state).schedule().devices[udid]?.floor == clock.addingTimeInterval(2 * day), "the floor is persisted")
    check(page.storedProblem == "No stored iPad build yet; deploy AppShare to store one", "no stored app yet")
    check(page.logLine.contains("[ipad-refresh] page: Test iPad \(udid), stored none"), "the page line: \(page.logLine)")

    // Due now (2 days left) but no stored app: counts as failed; +6 h persisted.
    let first = e.automaticIfDue()
    check(first?.ok == false && first?.message == RefreshEngine.noIPA, "no stored app → failed: \(first?.message ?? "nil")")
    check(StateStore(dir: w.state).schedule().devices[udid]?.retryNotBefore == clock.addingTimeInterval(6 * 3600), "the retry is persisted")
    let relaunched = w.engine()
    check(relaunched.page().retryNotBefore?.iso == IPadRefreshTime.iso(clock.addingTimeInterval(6 * 3600), timeZone: ny), "a relaunch keeps the retry")
    check(relaunched.automaticIfDue() == nil, "no automatic run before the retry time")

    // The app is not on the iPad: an automatic run never installs it, and counts as failed.
    storeIPA(w)
    clock = clock.addingTimeInterval(6 * 3600 + 1)
    w.fake.devicectl = { a in
        if a.contains("list") { return (0, deviceJSON) }
        if a.contains("apps") { return (0, #"{"result":{"apps":[{"bundleIdentifier":"com.other"}]}}"#) }
        return (1, coreError)
    }
    let second = relaunched.automaticIfDue()
    check(second?.ok == false && second?.message.contains("never adds") == true, "no app on the device → no automatic run: \(second?.message ?? "nil")")
    check(w.fake.count("install") == 0 && w.fake.count("xcodebuild") == 0, "nothing renewed or installed")
    check(StateStore(dir: w.state).schedule().devices[udid]?.retryNotBefore == clock.addingTimeInterval(6 * 3600), "+6 h again")
    check(lines.contains { $0.contains("automatic attempt for \(udid) started") }, "the attempt's start is logged")

    // Renewed but not installed: a newer cached profile never moves the due time later.
    put(profileData(uuid: "renewed", created: clock, expires: clock.addingTimeInterval(7 * day)), w.xcodeProfiles, "renewed")
    check(relaunched.arming().arming?.expiry == date("2026-11-26T13:00:00Z").addingTimeInterval(2 * day), "the floor holds after a renewal without install")

    // A receipt re-arms from it and drops the floor; another device or switching off drops it too.
    try! StateStore(dir: w.state).save(receipt)
    try! relaunched.configure(device: nil, on: nil, auto: true)
    check(relaunched.arming().arming?.source == .receipt && StateStore(dir: w.state).schedule().devices[udid]?.floor == nil, "a receipt drops the floor")
    try! relaunched.configure(device: otherUDID, on: nil, auto: nil)
    check(relaunched.store.settings().on && relaunched.store.settings().devices.map(\.udid) == [udid, otherUDID],
          "adding a device retains the first device and its switches")
    try! relaunched.configure(device: nil, on: false, auto: nil)

    // Refresh now for a device that is not the configured one, or switched off, does nothing.
    let refused = relaunched.refreshNow(device: udid)
    check(!refused.ok && refused.message.hasPrefix("Choose this device"), "Refresh now needs the device chosen and switched on")
    check(w.fake.count("install") == 0, "still nothing installed")
}
do {  // A run already holding the lock (the CLI's): busy, nothing persisted as an attempt.
    let w = World("busy")
    let e = w.engine()
    try! e.configure(device: udid, on: true, auto: true)
    _ = try! StateStore(dir: w.state).runLock.acquire(pid: getppid())
    let r = e.refreshNow()
    check(r.message == RefreshEngine.busyMessage && StateStore(dir: w.state).schedule().devices[udid]?.lastAttemptStart == nil, "one run at a time")
}

// MARK: The attempt path: renew, unpack, sign, verify, install, inventory, receipt (all faked)

let appsExactJSON = #"{"result":{"apps":[{"bundleIdentifier":"dev.appshare.ipad","bundleVersion":"18","url":"file:///private/var/containers/Bundle/Application/C/AppShare.app/"}]}}"#
let lockedJSON = #"{"result":{"passcodeRequired":true}}"#
/// A switched-on world for the iPad with a stored build: devicectl lists it with Developer Mode on,
/// lists AppShare on it once, and installs (each answer replaceable per check).
final class Device: @unchecked Sendable {
    var listing = deviceJSON
    var apps = appsExactJSON
    var install: (Int32, String) = (0, installedJSON)
    var lock: (Int32, String) = (0, #"{"result":{"passcodeRequired":false}}"#)
    func answer(_ a: [String]) -> (Int32, String) {
        if a.contains("list") { return (0, listing) }
        if a.contains("lockState") { return lock }
        if a.contains("apps") { return (0, apps) }
        if a.contains("install") { return install }
        return (1, "{}")
    }
}
func attemptWorld(_ name: String, account: Bool = true) -> (World, RefreshEngine, Device) {
    let w = World(name, account: account)
    storeIPA(w)
    let d = Device()
    w.fake.devicectl = d.answer
    let e = w.engine()
    try! e.configure(device: udid, name: "Test iPad", type: "iPad", on: true, auto: true)
    return (w, e, d)
}
func profile(_ uuid: String, days: Double) -> Data {
    profileData(uuid: uuid, created: clock, expires: clock.addingTimeInterval(days * day))
}

do {  // A confirmed viewer update installs the staged build with the cached profile.
    let (w, e, d) = attemptWorld("viewer-update")
    guard case .success(let stored) = IPAInventory.stored(in: w.state), let build = Int(stored.stamp.build) else {
        fatalError("missing staged viewer update fixture")
    }
    put(profile("cached-update", days: 7), w.xcodeProfiles, "cached-update")
    func listedBuild(_ value: Int) -> String {
        #"{"result":{"apps":[{"bundleIdentifier":"dev.appshare.ipad","bundleVersion":"\#(value)"}]}}"#
    }
    d.apps = listedBuild(build - 1)
    w.fake.devicectl = { args in
        if args.contains("install") { d.apps = listedBuild(build) }
        return d.answer(args)
    }
    let r = e.installUpdate(device: udid, build: build, sha256: stored.stamp.sha256) { true }
    check(r.ok && w.fake.count("install") == 1 && w.fake.count("xcodebuild") == 0,
          "viewer update uses the cached profile and confirms the new build")
}

do {  // An update request invalidated during preparation never calls the installer.
    let (w, e, d) = attemptWorld("viewer-update-ended")
    guard case .success(let stored) = IPAInventory.stored(in: w.state), let build = Int(stored.stamp.build) else {
        fatalError("missing staged viewer update fixture")
    }
    put(profile("cached-update", days: 7), w.xcodeProfiles, "cached-update")
    d.apps = #"{"result":{"apps":[{"bundleIdentifier":"dev.appshare.ipad","bundleVersion":"\#(build - 1)"}]}}"#
    var reads = 0
    let r = e.installUpdate(device: udid, build: build, sha256: stored.stamp.sha256) {
        reads += 1
        return reads == 1
    }
    check(!r.ok && reads == 2 && w.fake.count("install") == 0,
          "viewer update stops if its authorization ends before installation")
    let stampURL = w.state.appendingPathComponent(IPadRefreshRules.stampName)
    let stamp = try! String(contentsOf: stampURL, encoding: .utf8)
    try! stamp.replacingOccurrences(of: "build=\(build)", with: "build=\(build + 1)")
        .write(to: stampURL, atomically: true, encoding: .utf8)
    let bad = e.installUpdate(device: udid, build: build + 1, sha256: stored.stamp.sha256) { true }
    check(!bad.ok && bad.message.contains("does not match the approved update") && w.fake.count("install") == 0,
          "viewer update rejects an IPA whose actual build differs from its stamp")
}

do {  // (a) Refresh now with a 7-day cached profile: renews once, signs, verifies, installs, writes the receipt.
    let (w, e, _) = attemptWorld("refreshnow")
    put(profile("cached7", days: 7), w.xcodeProfiles, "cached7")
    let start = clock
    let renewed = profile("fresh-a", days: 7.5)
    var heldDuringRun: Date?
    w.fake.xcodebuild = { a in
        // (f) The retry hold is written before the run, so a run that never ends counts as failed.
        heldDuringRun = StateStore(dir: w.state).schedule().devices[udid]?.retryNotBefore
        return issues(w, renewed)(a)
    }
    let r = e.refreshNow()
    check(r.ok, "(a) Refresh now installs: \(r.message)")
    check(w.fake.count("xcodebuild") == 1, "(a) exactly one xcodebuild, got \(w.fake.count("xcodebuild"))")
    check(heldDuringRun == start.addingTimeInterval(6 * 3600), "(f) the retry hold is start + 6 h while the run runs: \(String(describing: heldDuringRun))")
    let cs = w.fake.codesignCalls
    check(cs.count == 4 && cs[0].first == "--force" && cs[0].contains("--sign")
          && cs[1].first == "--verify" && cs[1].contains("-R")
          && cs[2].prefix(2) == ["--display", "--verbose=4"] && cs[3].prefix(2) == ["--display", "--entitlements"],
          "(a) codesign: sign, verify -R, display, entitlements: \(cs.map { $0.prefix(2).joined(separator: " ") })")
    check(w.fake.count("install") == 1, "(a) one install call")
    let rc = StateStore(dir: w.state).receipt(udid)
    check(rc?.profileUUID == "fresh-a" && rc?.profileExpiry == start.addingTimeInterval(7.5 * day), "(a) the receipt names the fresh profile and its expiry")
    check(r.profileUUID == "fresh-a" && r.renewal == "renewed", "(a) the result names the fresh profile, renewed")
    let sched = StateStore(dir: w.state).schedule().devices[udid]
    check(sched?.retryNotBefore == nil && sched?.floor == nil, "(a) no retry hold and no floor after a success")
    let page = e.page()
    check(page.armed?.source == "install receipt"
          && page.armed?.due.iso == IPadRefreshTime.iso(start.addingTimeInterval(7.5 * day - 3 * day), timeZone: ny),
          "(a) armed from the receipt, due expiry − 3 d: \(page.armed?.due.iso ?? "none")")
    check(!fm.fileExists(atPath: w.xcodeProfiles.appendingPathComponent("cached7.mobileprovision").path), "(a) the old profile went with the renewal")
}
do {  // (b) A stale receipt, automatic due, renewal succeeds, the install fails locked; then the retry.
    let (w, e, d) = attemptWorld("lockedretry")
    let start = clock
    put(profile("armed", days: 2), w.xcodeProfiles, "armed")
    let old = InstallReceipt(udid: udid, bundleID: "dev.appshare.ipad", profileUUID: "armed", profileExpiry: start.addingTimeInterval(2 * day),
                             installed: start.addingTimeInterval(-5 * day), identity: pins.identity, team: pins.team,
                             ipaSHA256: String(repeating: "a", count: 64), installURL: nil, version: "0.0.1", build: "18")
    try! StateStore(dir: w.state).save(old)
    w.fake.xcodebuild = issues(w, profile("fresh-b", days: 7))
    d.install = (1, coreError)
    d.lock = (0, lockedJSON)
    let r = e.automaticIfDue()
    check(r?.ok == false && r?.message == "Unlock the iPad, then Refresh now", "(b) locked → Unlock the iPad: \(r?.message ?? "nil")")
    check(r?.renewal == "renewed" && w.fake.count("xcodebuild") == 1, "(b) the renewal ran once: \(r?.renewal ?? "nil") \(w.fake.count("xcodebuild"))")
    check(w.fake.count("install") == 2, "(b) one retry of the install")
    check(StateStore(dir: w.state).schedule().devices[udid]?.retryNotBefore == start.addingTimeInterval(6 * 3600), "(b) retry at start + 6 h")
    check(StateStore(dir: w.state).receipt(udid) == old, "(b) the receipt is unchanged")
    clock = start.addingTimeInterval(6 * 3600 - 1)
    check(e.automaticIfDue() == nil, "(b) no automatic run before start + 6 h")
    clock = start.addingTimeInterval(6 * 3600 + 1)
    d.install = (0, installedJSON)
    let again = e.automaticIfDue()
    check(again?.ok == true && again?.profileUUID == "fresh-b", "(b) after 6 h it installs the fresh profile: \(again?.message ?? "nil")")
    check(w.fake.count("xcodebuild") == 1 && again?.renewal == nil, "(b) no second renewal (the fresh profile is not due)")
    check(StateStore(dir: w.state).receipt(udid)?.profileUUID == "fresh-b", "(b) the receipt names the fresh profile")
    clock = start
}
do {  // (c) Automatic, Xcode signed out, only the armed profile cached: never reinstalls it.
    let (w, e, _) = attemptWorld("notnewer", account: false)
    put(profile("armed", days: 2), w.xcodeProfiles, "armed")
    try! e.configure(device: nil, on: nil, auto: nil)   // arms (and keeps the floor) from the cached profile
    let r = e.automaticIfDue()
    check(r?.ok == false && r?.message.hasPrefix("No profile newer than the one armed") == true, "(c) no newer profile: \(r?.message ?? "nil")")
    check(r?.renewal == "signedOut" && w.fake.count("xcodebuild") == 0, "(c) signed out: no xcodebuild: \(r?.renewal ?? "nil") \(w.fake.count("xcodebuild"))")
    check(w.fake.count("install") == 0 && w.fake.codesignCalls.isEmpty, "(c) nothing signed or installed")
}
for (name, change) in [("verify", { (f: Fake) in f.verifyStatus = 1 }),
                       ("adhoc", { (f: Fake) in f.display = checkDisplay + "Signature=adhoc\n" }),
                       ("wrongsigner", { (f: Fake) in f.display = checkDisplay.replacingOccurrences(of: "(CHECKCERT1)", with: "(OTHERCERT1)") }),
                       ("fourthent", { (f: Fake) in
                           f.entitlements = plist(["application-identifier": "CHECKTEAM1.dev.appshare.ipad", "com.apple.developer.team-identifier": "CHECKTEAM1",
                                                   "get-task-allow": true, "aps-environment": "development"]) })] {
    // (d) A copy that fails verification, is ad hoc, has another signer or a fourth entitlement is never installed.
    let (w, e, _) = attemptWorld("sign-\(name)")
    w.fake.xcodebuild = issues(w, profile("fresh-d", days: 7))
    change(w.fake)
    let r = e.refreshNow()
    check(!r.ok && w.fake.count("install") == 0, "(d) \(name) → not installed: \(r.message)")
    check(StateStore(dir: w.state).receipt(udid) == nil, "(d) \(name) → no receipt")
}
do {  // (e) The post-install inventory lists a suffixed bundle ID: failed.
    let (w, e, d) = attemptWorld("suffixed")
    w.fake.xcodebuild = issues(w, profile("fresh-e", days: 7))
    w.fake.devicectl = { args in
        if args.contains("install") { d.apps = appsJSON }
        return d.answer(args)
    }
    let r = e.refreshNow()
    check(!r.ok && r.message.hasPrefix("Installed, but") && r.message.contains("1 suffixed"), "(e) a suffixed ID fails the attempt: \(r.message)")
    check(w.fake.count("install") == 1, "(e) installed once")
    check(StateStore(dir: w.state).receipt(udid)?.profileUUID == "fresh-e", "(e) the receipt is written once the device confirms the install")
}
do {  // The inventory after a confirmed install cannot be read: the receipt still re-arms, no reinstall every 6 h.
    let (w, e, d) = attemptWorld("inventoryfails")
    let start = clock
    w.fake.xcodebuild = issues(w, profile("fresh-l4", days: 7))
    w.fake.devicectl = { args in
        if args.contains("install") { d.apps = "{}" }
        return d.answer(args)
    }
    let r = e.refreshNow()
    check(!r.ok && r.message.hasPrefix("Installed, but"), "the unread inventory fails the attempt: \(r.message)")
    check(StateStore(dir: w.state).receipt(udid)?.profileUUID == "fresh-l4", "the receipt names the installed profile")
    clock = start.addingTimeInterval(6 * 3600 + 1)
    check(e.automaticIfDue() == nil && w.fake.count("install") == 1, "no automatic reinstall 6 h later: the receipt is not due")
    clock = start
}
for (name, listing) in [("absent", #"{"result":{"devices":[]}}"#),
                        ("devmodeoff", deviceJSON.replacingOccurrences(of: #""developerModeStatus":"enabled""#, with: #""developerModeStatus":"disabled""#))] {
    // Refresh now with the iPad not listed, or Developer Mode off: the device is checked before anything renews.
    let (w, e, d) = attemptWorld("nodevice-\(name)")
    let cached = put(profile("cached7", days: 7), w.xcodeProfiles, "cached7")
    w.fake.xcodebuild = issues(w, profile("fresh-l1", days: 7))
    d.listing = listing
    let r = e.refreshNow()
    check(!r.ok && r.renewal == nil && w.fake.count("xcodebuild") == 0, "\(name) → no renewal: \(r.message)")
    check(r.message == (name == "absent" ? "Connect the iPad: it is not listed as paired" : "Turn on Developer Mode on the iPad"), "\(name) → \(r.message)")
    check(fm.fileExists(atPath: cached.path), "\(name) → the cached profile stays")
}

// MARK: The stored build: stamp and inventory

check(Stamp.parse("inputs=a\nsha256=\(String(repeating: "A", count: 64))\nversion=0.0.1\nbuild=18\n")?.sha256 == String(repeating: "a", count: 64), "a stamp")
check(Stamp.parse("sha256=short\nversion=0.0.1\n") == nil && Stamp.parse("sha256=\(String(repeating: "a", count: 64))\n") == nil, "a bad stamp")
do {
    let w = World("inventory")
    if case .failure(let e) = IPAInventory.stored(in: w.state) { check(e == .missing, "no IPA → missing") } else { check(false, "no IPA") }
    storeIPA(w, matching: false)
    if case .success(let s) = IPAInventory.stored(in: w.state) {
        do { _ = try IPAInventory.unpack(s, into: w.scratch, runner: w.fake, pins: pins); check(false, "a sha mismatch must fail") }
        catch let e as StoredAppError { check(e == .shaMismatch, "the IPA's bytes are checked against the stamp") } catch { check(false, "\(error)") }
    } else { check(false, "a stored IPA") }

    func app(_ name: String, _ change: (URL) -> Void = { _ in }) -> URL {
        let root = w.root.appendingPathComponent("inv-\(name)")
        change(makeApp(in: root))
        return root
    }
    let good = try? IPAInventory.check(app("good"), pins: pins)
    check(good?.version == "0.0.1" && good?.build == "18", "a valid unsigned app")
    let nested = w.root.appendingPathComponent("inv-nested")
    let nestedApp = makeApp(in: nested, includesShare: true)
    check((try? IPAInventory.check(nested, pins: pins))?.shareExtension != nil, "a valid unsigned app and Share extension")
    for path in ["AppShare", IPadRefreshRules.shareExtension + "/" + IPadRefreshRules.shareExecutable] {
        let executable = nestedApp.appendingPathComponent(path)
        let data = try! Data(contentsOf: executable)
        defer { fm.createFile(atPath: executable.path, contents: data, attributes: [.posixPermissions: 0o755]) }
        fm.createFile(atPath: executable.path, contents: Data(), attributes: [.posixPermissions: 0o755])
        check((try? IPAInventory.check(nested, pins: pins)) == nil, "zero-byte executable refused: \(path)")
        try! fm.removeItem(at: executable)
        try! fm.createDirectory(at: executable, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        check((try? IPAInventory.check(nested, pins: pins)) == nil, "directory as an executable refused: \(path)")
        try! fm.removeItem(at: executable)
        fm.createFile(atPath: executable.path, contents: data, attributes: [.posixPermissions: 0o644])
        check((try? IPAInventory.check(nested, pins: pins)) == nil, "non-executable file refused: \(path)")
    }
    func refused(_ name: String, _ change: (URL) -> Void) -> Bool { (try? IPAInventory.check(app(name, change), pins: pins)) == nil }
    check(refused("signed") { try! fm.createDirectory(at: $0.appendingPathComponent("_CodeSignature"), withIntermediateDirectories: true) }, "signed refused")
    check(refused("profile") { try! Data().write(to: $0.appendingPathComponent("embedded.mobileprovision")) }, "an embedded profile refused")
    check(refused("payload") { try! Data().write(to: $0.deletingLastPathComponent().appendingPathComponent("Other.app")) }, "more than AppShare.app")
    check(refused("root") { try! Data().write(to: $0.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("x")) }, "more than Payload")
    check(refused("bundleid") { a in
        try! plist(["CFBundleIdentifier": "dev.appshare.ipad.x", "CFBundleShortVersionString": "0.0.1", "CFBundleExecutable": "AppShare"])
            .write(to: a.appendingPathComponent("Info.plist"))
    }, "another bundle ID")
    check(refused("frameworks") { try! fm.createDirectory(at: $0.appendingPathComponent("Frameworks"), withIntermediateDirectories: true) }, "Frameworks refused")
    check(refused("plugins") { try! fm.createDirectory(at: $0.appendingPathComponent("PlugIns/X.appex"), withIntermediateDirectories: true) }, "extensions refused")
    check(refused("bundle") { try! Data().write(to: $0.appendingPathComponent("AppShare_AppShareNetwork.bundle/code.dylib")) }, "code in the resource bundle refused")
    check(refused("otherbundle") { try! fm.createDirectory(at: $0.appendingPathComponent("Other.bundle"), withIntermediateDirectories: true) }, "another bundle refused")
    check(refused("noversion") { a in
        try! plist(["CFBundleIdentifier": "dev.appshare.ipad", "CFBundleExecutable": "AppShare"]).write(to: a.appendingPathComponent("Info.plist"))
    }, "no version refused")
}

// MARK: Two managed devices, legacy migration and current CoreDevice inventory

let duo = "00008160-0000000000000103"
func managementListing(padState: String = "connected", duoMode: Any? = ["enabled": ["mode": 1]]) -> String {
    func item(_ id: String, _ type: String, _ state: String, _ transport: String, _ mode: Any?) -> [String: Any] {
        var facts: [String: Any] = ["name": "Fixture \(type)"]
        facts["developerModeStatus"] = mode
        return ["identifier": "core-\(id)", "properties": [
            "hardware": ["udid": id, "deviceType": type], "state": facts,
            "connection": ["pairingState": "paired", "state": state, "transportType": transport]
        ]]
    }
    let phone = item(duo, "iPhone", "connected", "wired", duoMode)
    var simulator = item("00008160-0000000000000004", "iPhone", "connected", "wired", "enabled")
    simulator["visibilityClass"] = "simulators"
    let sameMac = item("00008160-0000000000000005", "iPad", "connected", "sameMachine", "enabled")
    let simUUID = item("04B3D062-F2FE-476E-87BE-8DE4A08F237E", "iPhone", "connected", "wired", "enabled")
    let pad = item(udid, "iPad", padState, "localNetwork", ["enabled": [:] as [String: Any]])
    return String(decoding: try! JSONSerialization.data(withJSONObject: ["info": ["jsonVersion": 5],
                                 "result": ["devices": [pad, phone, simulator, sameMac, simUUID]]]), as: UTF8.self)
}

func nestedProfile(_ uuid: String, component: ProfileComponent = .app, days: Double,
                   devices: [String]? = nil, certs: [Data]? = nil, groups: [String]? = nil) -> Data {
    profileData(uuid: uuid, app: pins.applicationIdentifier(for: component), devices: devices ?? [udid, duo],
                certs: certs, created: clock, expires: clock.addingTimeInterval(days * day),
                groups: groups ?? [pins.team + ".*"])
}

do { // A paired, available device can report a newer external install without rewriting Mac history.
    let (w, e, d) = attemptWorld("read-only-inventory")
    let member = e.store.settings().member(udid)!
    var prior = receipt
    prior.version = "0.6.2"; prior.build = "314"
    try! e.store.save(prior)
    d.apps = #"{"result":{"apps":[{"bundleIdentifier":"dev.appshare.ipad","version":"0.7.0","bundleVersion":"322"}]}}"#
    var pad = DeviceList.parse(Data(managementListing(padState: "available").utf8)).first { $0.udid == udid }!
    for state in [PairedDevice.Connection.available, .connected] {
        pad.connection = state
        let probe = e.probe(pad, member: member)!
        let row = e.page(devices: [pad], inventory: [udid: probe]).managedDevices[0]
        check(row.deviceApp?.version == "0.7.0" && row.deviceApp?.build == "322" &&
              row.lastMacInstallTime == nil,
              "device build and last Mac install stay distinct when \(state)")
    }
    let live = e.probe(pad, member: member)!
    let calls = w.fake.count("apps")
    func historyOnly(_ device: PairedDevice, _ probe: RefreshEngine.Inventory) -> Bool {
        let row = e.page(devices: [device], inventory: [udid: probe]).managedDevices[0]
        return row.deviceApp == nil && row.lastMacInstallTime?.iso == IPadRefreshTime.iso(prior.installed, timeZone: ny)
            && row.installed?.build == "314"
    }
    for (state, mode): (PairedDevice.Connection, Bool?) in [(.unavailable, true), (.unknown, true), (.available, false), (.connected, nil)] {
        var blocked = pad
        blocked.connection = state; blocked.developerMode = mode
        check(e.probe(blocked, member: member) == nil && historyOnly(blocked, live), "ineligible device cannot reuse inventory")
    }
    var old = member
    old.enrollment = UUID()
    check(e.probe(pad, member: old) == nil && historyOnly(pad, .init(member: old, at: live.at, app: live.app)) &&
          historyOnly(pad, .init(member: member, at: prior.installed.addingTimeInterval(-1), app: live.app)),
          "a previous enrollment or a scan predating the receipt cannot replace history")
    check(w.fake.count("apps") == calls && e.store.receipt(udid) == prior && w.fake.count("install") == 0 &&
          w.fake.count("xcodebuild") == 0 && w.fake.codesignCalls.isEmpty, "inventory is read only")
}

do { // Complete package: readiness, renewal, signing order, receipt, and independent sibling coverage.
    let (w, e, d) = attemptWorld("nested-refresh")
    storeIPA(w, includesShare: true)
    d.listing = managementListing()
    let app = nestedProfile("old-app", days: 6)
    let ext = nestedProfile("old-ext", component: .shareExtension, days: 2)
    put(app, w.xcodeProfiles, "old-app")
    try! e.configure(device: duo, on: true, auto: false)
    check(e.page().managedDevices.allSatisfy { $0.stagedProfileExpiry == nil && $0.profile == nil },
          "an app profile alone qualifies neither device for the extension package")
    let sibling = put(ext, w.deviceProfiles, "old-ext")
    let snapshot = e.page()
    let expiry = clock.addingTimeInterval(2 * day)
    check(snapshot.on && !snapshot.auto && snapshot.managedDevices.count == 2 && snapshot.managedDevices.allSatisfy {
        $0.canOfferStagedUpdate(at: expiry.addingTimeInterval(-1))
    }, "a cached Settings snapshot with auto refresh off can offer before the first profile expires")
    check(snapshot.managedDevices.allSatisfy {
        !$0.canOfferStagedUpdate(at: expiry) && !$0.canOfferStagedUpdate(at: expiry.addingTimeInterval(1))
    }, "the same Settings snapshot cannot offer at or after the first profile expiry")
    try! e.configure(device: nil, on: true, auto: true)
    check(e.page().managedDevices.allSatisfy {
        $0.profile?.uuid == "old-ext" && $0.stagedProfileExpiry?.iso == IPadRefreshTime.iso(clock.addingTimeInterval(2 * day), timeZone: ny)
            && $0.armed?.due.iso == IPadRefreshTime.iso(clock.addingTimeInterval(-day), timeZone: ny)
    }, "both devices arm and qualify from the profile that expires first")
    let renewedApp = nestedProfile("fresh-app", days: 7)
    let renewedExt = nestedProfile("fresh-ext", component: .shareExtension, days: 7.5, devices: [udid])
    w.fake.xcodebuild = { args in
        let project = URL(fileURLWithPath: args[args.firstIndex(of: "-project")! + 1])
        let spec = try! String(contentsOf: project.appendingPathComponent("project.pbxproj"), encoding: .utf8)
        check(spec.contains("PRODUCT_BUNDLE_IDENTIFIER = dev.appshare.ipad;") &&
              spec.contains("PRODUCT_BUNDLE_IDENTIFIER = dev.appshare.ipad.share;") &&
              spec.contains("com.apple.product-type.app-extension") && spec.contains("dstSubfolderSpec = 13"),
              "the renewal's app scheme depends on and embeds the Share extension target")
        check(!fm.fileExists(atPath: sibling.path), "both exact profiles are parked before provisioning")
        put(renewedApp, w.xcodeProfiles, "fresh-app")
        put(renewedExt, w.xcodeProfiles, "fresh-ext")
        return w.fake.ok()
    }
    var signed: [String] = []
    w.fake.signBundle = { bundle, entitlements in
        let share = bundle.pathExtension == "appex"
        signed.append(bundle.lastPathComponent)
        let actual = try! Data(contentsOf: bundle.appendingPathComponent("embedded.mobileprovision"))
        let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Info.plist"))
        let decoded = try! PropertyListSerialization.propertyList(from: entitlements, format: nil) as! [String: Any]
        check(actual == (share ? renewedExt : renewedApp) &&
              info?["AppShareHandoffKeychainGroup"] as? String == pins.handoffGroup &&
              info?["AppShareDefaultKeychainGroup"] as? String == (share ? nil : pins.applicationIdentifier) &&
              decoded["keychain-access-groups"] as? [String] == (share ? [pins.handoffGroup] : [pins.applicationIdentifier, pins.handoffGroup]),
              "each component embeds its own profile and receives only its intended groups")
    }
    let r = e.refreshNow(device: udid)
    let installed = e.store.receipt(udid)
    check(r.ok && r.renewal == "renewed" && signed == ["AppShareShareExtension.appex", "AppShare.app"] &&
          w.fake.codesignCalls.filter { $0.first == "--verify" && $0.contains("--deep") && $0.contains("--strict") && $0.contains("-R") }.count == 2,
          "signs inside out and verifies both components with the pinned restriction: \(r.message)")
    check(installed?.profileUUID == "fresh-app" && installed?.profileExpiry == clock.addingTimeInterval(7 * day) &&
          installed?.componentProfiles?[pins.bundleID(for: .shareExtension)]?.expiry == clock.addingTimeInterval(7.5 * day) &&
          installed?.componentProfiles?[pins.bundleID]?.uuid == "fresh-app" &&
          (try? Data(contentsOf: sibling)) == ext && w.backups().isEmpty,
          "receipt records independent expiries; renewing one device preserves the other device's extension coverage")
    check(e.page().managedDevices.first { $0.device.udid == duo }?.profile?.uuid == "old-ext",
          "Duo still has a complete signing pair with its earlier expiry")
}

do { // Incomplete, untrusted, or expired pairs cannot publish a sign-copy or qualify a renewal.
    let (w, e, d) = attemptWorld("nested-incomplete")
    storeIPA(w, includesShare: true)
    let app = nestedProfile("original-app", days: 6)
    let original = put(app, w.xcodeProfiles, "app")
    for ext in [nestedProfile("expired", component: .shareExtension, days: -1),
                nestedProfile("wrong-device", component: .shareExtension, days: 7, devices: [duo]),
                nestedProfile("wrong-cert", component: .shareExtension, days: 7, certs: [otherDER]),
                nestedProfile("wrong-groups", component: .shareExtension, days: 7, groups: [pins.applicationIdentifier]),
                nestedProfile("wrong-id", days: 7)] {
        put(ext, w.deviceProfiles, "unusable")
        let copy = w.scratch.appendingPathComponent("signed-copy")
        check((try? e.signCopy(device: udid, into: copy)) == nil && w.files(copy).isEmpty && w.fake.codesignCalls.isEmpty,
              "an invalid second profile cannot sign or publish either component")
    }
    try! fm.removeItem(at: w.deviceProfiles.appendingPathComponent("unusable.mobileprovision"))
    w.fake.xcodebuild = { _ in
        put(nestedProfile("partial-renewal", days: 8), w.xcodeProfiles, "app")
        return w.fake.ok()
    }
    let r = e.refreshNow(device: udid)
    check(!r.ok && r.renewal == "failed" && w.fake.count("install") == 0 && w.fake.codesignCalls.isEmpty &&
          e.store.receipt(udid) == nil && w.backups().isEmpty &&
          w.files(w.xcodeProfiles).contains { $0.hasPrefix("AppShare-preserved-") } &&
          (try? Data(contentsOf: original)) != app, "one new profile cannot commit the renewal or discard an original on collision")
    d.apps = #"{"result":{"apps":[{"bundleIdentifier":"dev.appshare.ipad","bundleVersion":"118"}]}}"#
    let downgrade = e.refreshNow(device: udid)
    check(!downgrade.ok && downgrade.renewal == nil && w.fake.count("xcodebuild") == 1 && w.fake.count("install") == 0,
          "refresh will not replace build 118 with an older staged package")
}

do {
    let (w, e, d) = attemptWorld("managed")
    let store = e.env.store
    try! Data(#"{"device":"\#(udid.lowercased())","deviceName":"MJ iPad","deviceType":"iPad","on":true,"auto":false}"#.utf8)
        .write(to: store.settingsURL)
    try! store.save(receipt)
    try! store.updateSchedule(udid) { $0.lastAttemptStart = clock }
    let initial = store.settings()
    check(initial.devices.count == 1 && initial.device == udid && initial.deviceName == "MJ iPad" && initial.on && !initial.auto,
          "legacy settings migrate with the original name, identity and switches")
    let sharedData = profileData(uuid: "shared", devices: [udid, duo], expires: clock.addingTimeInterval(2 * day))
    let shared = put(sharedData, w.xcodeProfiles, "new")
    let hash = try! IPAInventory.sha256(of: shared)
    let occupied = put(profileData(uuid: "unrelated", app: "CHECKTEAM1.com.other", expires: week), w.xcodeProfiles, "AppShare-preserved-" + hash)
    let occupiedBytes = try! Data(contentsOf: occupied)
    try! e.configure(device: duo, name: "Fixture Duo", type: "iPhone", on: nil, auto: nil)
    try! e.configure(device: duo.lowercased(), name: nil, type: nil, on: nil, auto: nil)
    let settings = store.settings(), phone = settings.member(duo)!
    check(settings.devices.count == 2 && settings.device == udid && settings.on && !settings.auto, "Duo enrollment is additive and idempotent")
    check(store.receipt(udid) == receipt && store.schedule().devices[udid]?.lastAttemptStart == clock, "legacy iPad state survives enrollment")

    d.listing = managementListing(padState: "disconnected")
    let control = DeviceControl(runner: w.fake, scratch: w.scratch, log: { _ in })
    let list = try! control.list(), livePhone = list.first { $0.udid == duo }!
    check(list.count == 2 && livePhone.connection == .connected && livePhone.transport == .wired && livePhone.developerMode == true,
          "version 5 parses wired enabled Duo and excludes simulator UUID, simulator visibility and same-machine transport")
    check(list.first { $0.udid == udid }?.connection == .available, "disconnected Wi-Fi tunnel remains available")
    for (raw, expected): (Any?, Bool?) in [(nil, nil), ("unrecognized", nil), (["somethingElse": 2], nil), (["disabled": false], nil),
                                          (["disabled": [:] as [String: Any]], false), ("disabled", false)] {
        d.listing = managementListing(duoMode: raw)
        check((try! control.list()).first { $0.udid == duo }?.developerMode == expected, "unknown and explicit disabled remain distinct")
        do { _ = try control.target(duo, type: "iPhone"); check(false, "unverified target refused") }
        catch { check(error as? DeviceControl.Failure == (expected == false ? .developerModeOff("iPhone") : .developerModeUnknown("iPhone")),
                      "unknown and off return their exact errors before provisioning") }
    }
    d.listing = managementListing(padState: "unavailable")
    d.apps = #"{"result":{"apps":[{"bundleIdentifier":"dev.appshare.ipad","bundleVersion":"17","version":"0.6"}]}}"#
    let live = e.probe(livePhone, member: phone)!
    let page = e.page(devices: try! control.list(), inventory: [duo: live])
    check(page.managedDevices.map(\.device.udid) == [udid, duo] && page.configured?.udid == udid, "status keeps legacy first device and ordered managed rows")
    check(page.managedDevices[1].installed?.build == "17" && page.managedDevices[1].installed?.source == "device" &&
          page.managedDevices[0].installed?.source == "last install", "live build and offline receipt are attributed to their owners")
    check(page.managedDevices[0].profile?.source == "install receipt" && page.managedDevices[1].profile?.uuid == "shared", "profile expiry uses each target's receipt or matching cache")
    w.fake.xcodebuild = issues(w, profileData(uuid: "phone-only", devices: [duo], created: clock, expires: clock.addingTimeInterval(7 * day)))
    var started: [String] = []
    let batch = e.refreshAll { member, _ in started.append(member.udid) }
    check(started == [udid, duo] && batch.results.map(\.ok) == [false, true] && !batch.ok, "batch continues after offline iPad and installs on Duo")
    check(w.fake.count("xcodebuild") == 1 && w.fake.count("install") == 1, "offline target was never provisioned or installed")
    let active = e.profiles()
    let restored = ProfileSelection.choose(active, udid: udid, pins: pins, now: clock)
    check(restored?.raw == sharedData && restored?.path != shared.path && (try? Data(contentsOf: occupied)) == occupiedBytes,
          "old verified iPad bytes remain active under a collision-safe name; occupied destination is intact")
    check(ProfileSelection.choose(active, udid: duo, pins: pins, now: clock)?.path == shared.path &&
          active.first { $0.path == shared.path }?.uuid == "phone-only" && w.backups().isEmpty,
          "Xcode replacement stays at its original path and the renewal backup is drained")
    let restoredPath = URL(fileURLWithPath: restored?.path ?? shared.path)
    let failedReplacement = profileData(uuid: "failed-foreign", app: "CHECKTEAM1.com.other", devices: [duo], created: clock, expires: clock.addingTimeInterval(8 * day))
    w.fake.xcodebuild = { _ in
        try! failedReplacement.write(to: restoredPath)
        return .init(status: 1, stdout: Data("error: fixture build stopped".utf8))
    }
    let fallback = e.refreshNow(device: duo)
    let afterFailure = ProfileSelection.choose(e.profiles(), udid: udid, pins: pins, now: clock)
    check(fallback.renewal == "failed" && afterFailure?.raw == sharedData && (try? Data(contentsOf: restoredPath)) == failedReplacement &&
          (try? Data(contentsOf: occupied)) == occupiedBytes && w.backups().isEmpty,
          "failed renewal restores sibling coverage without overwriting the new or occupied files")
    e.recoverInterruptedRenewal()
    let activeAfterRetry = e.profiles()
    check(activeAfterRetry.filter { $0.raw == sharedData }.count == 1 && w.backups().isEmpty,
          "recovery retry neither duplicates nor removes restored sibling bytes")
    let survivor = store.schedule().devices[udid], phoneReceipt = store.receipt(duo)
    check(survivor?.retryNotBefore == clock.addingTimeInterval(6 * 3600) && store.schedule().devices[duo]?.retryNotBefore == nil &&
          phoneReceipt?.udid == duo && phoneReceipt?.profileUUID == "phone-only", "retry, outcome and signed profile receipt are target specific")
    struct SimulatedKeychainFailure: Error {}
    do { try e.remove(phone) { throw SimulatedKeychainFailure() }; check(false, "revocation failure must keep membership") } catch {}
    check(store.settings().member(duo) == phone && store.receipt(duo) == phoneReceipt, "failed exact-peer revocation preserves refresh state")
    let ipa = w.state.appendingPathComponent("AppShare.ipa"), stamp = w.state.appendingPathComponent("AppShare.ipa.stamp")
    var before = [ipa: try! Data(contentsOf: ipa), stamp: try! Data(contentsOf: stamp), occupied: occupiedBytes]
    if let afterFailure { before[URL(fileURLWithPath: afterFailure.path)] = sharedData }
    try! e.remove(phone)
    check(store.settings().devices.map(\.udid) == [udid] && store.schedule().devices[duo] == nil && store.receipt(duo) == nil, "remove only Duo membership, receipt and schedule")
    check(store.schedule().devices[udid] == survivor && store.receipt(udid) == receipt && intact(before) && w.fake.count("unpair") == 0,
          "surviving records, staged IPA and shared profiles remain intact")
    try! e.remove(store.settings().member(udid)!)
    let empty = try! StateStore.decoder.decode(RefreshSettings.self, from: Data(#"{"devices":[],"device":"\#(udid)"}"#.utf8))
    check(store.settings().devices.isEmpty && empty.devices.isEmpty, "explicit empty membership never falls back to the legacy mirror")
}

do {
    let (w, e, _) = attemptWorld("target-needed-collision")
    let cached = profile("target-fallback", days: 2)
    let original = put(cached, w.xcodeProfiles, "new")
    let foreign = profileData(uuid: "foreign", app: "CHECKTEAM1.com.other", expires: week)
    w.fake.xcodebuild = issues(w, foreign, output: "error: fixture build stopped", status: 1)
    let result = e.refreshNow(device: udid)
    let active = e.profiles()
    check(result.ok && result.renewal == "failed" && e.env.store.receipt(udid)?.profileUUID == "target-fallback",
          "the sole target can install from its verified cached profile after a failed renewal")
    check(active.filter { $0.raw == cached }.count == 1 && (try? Data(contentsOf: original)) == foreign && w.backups().isEmpty,
          "the target's parked bytes return alongside the foreign occupant without overwriting it")
}

do {
    let (w, e, _) = attemptWorld("interrupted-collision")
    try! e.configure(device: duo, type: "iPhone", on: nil, auto: nil)
    let backup = try! Files.makeTempDirectory(in: w.userData, prefix: ProfileRenewer.backupPrefix)
    let shared = profileData(uuid: "current", devices: [udid, duo], expires: week)
    let original = put(shared, w.xcodeProfiles, "new")
    let parked = backup.appendingPathComponent(udid + "--000-" + original.lastPathComponent)
    try! Data("\(original.path)\t\(parked.path)\n".utf8).write(to: backup.appendingPathComponent(ProfileRenewer.manifestName))

    let foreign = profileData(uuid: "foreign", app: "CHECKTEAM1.com.other", expires: week)
    try! foreign.write(to: parked)
    e.recoverInterruptedRenewal()
    check((try? Data(contentsOf: parked)) == foreign && (try? Data(contentsOf: original)) == shared && e.page().backupPending,
          "an enrollment-prefixed filename cannot authorize deleting a parked foreign profile")

    let old = profileData(uuid: "previous", devices: [udid, duo], expires: clock.addingTimeInterval(2 * day))
    try! old.write(to: parked)
    let alternative = put(shared, w.deviceProfiles, "alternative")
    try! foreign.write(to: original)
    check(!e.renewer().recoverIfIdle() && (try? Data(contentsOf: original)) == foreign && (try? Data(contentsOf: parked)) == old,
          "coverage elsewhere cannot retire a parked profile against a foreign occupant")
    try! shared.write(to: original)
    try! fm.removeItem(at: alternative)
    e.recoverInterruptedRenewal()
    check((try? Data(contentsOf: original)) == shared && e.profiles().map(\.raw) == [shared] && !e.page().backupPending,
          "interrupted recovery retires a superseded shared profile and preserves the same-name replacement")
    let leftover = try! Files.makeTempDirectory(in: w.userData, prefix: ProfileRenewer.backupPrefix)
    let unlisted = leftover.appendingPathComponent("unlisted-data")
    try! foreign.write(to: unlisted)
    try! Data().write(to: leftover.appendingPathComponent(ProfileRenewer.manifestName))
    check(!e.renewer().recoverIfIdle() && (try? Data(contentsOf: unlisted)) == foreign,
          "cleanup reports an undrained backup and preserves unlisted bytes")
    try? fm.removeItem(at: unlisted)
    w.fake.xcodebuild = issues(w, profileData(uuid: "after-crash", devices: [udid, duo], created: clock,
                                              expires: clock.addingTimeInterval(8 * day)))
    let next = e.refreshNow(device: udid)
    check(next.ok && next.renewal == "renewed" && w.fake.count("xcodebuild") == 1 && w.backups().isEmpty,
          "the next renewal after interrupted same-filename replacement reaches Xcode and installs")
}

// Release and multi-device manifests share the same destination and parked-byte boundaries.
func interrupted(_ w: World, old: Data, active: Data, prefix: String = "") -> (backup: URL, parked: URL, original: URL) {
    let backup = try! Files.makeTempDirectory(in: w.userData, prefix: ProfileRenewer.backupPrefix)
    let original = put(active, w.xcodeProfiles, "P")
    let parked = backup.appendingPathComponent(prefix + "000-P.mobileprovision")
    try! old.write(to: parked)
    try! Data("\(original.path)\t\(parked.path)\n".utf8).write(to: backup.appendingPathComponent(ProfileRenewer.manifestName))
    return (backup, parked, original)
}

do {
    let (w, e, _) = attemptWorld("release-upgrade")
    let old = profile("release", days: 2), shared = profileData(uuid: "replacement", devices: [udid, duo], expires: week)
    let b = interrupted(w, old: old, active: shared)
    check(e.renewer().recoverIfIdle() && w.backups().isEmpty && (try? Data(contentsOf: b.original)) == shared,
          "release-format collision retires only the superseded profile")
    w.fake.xcodebuild = issues(w, profileData(uuid: "upgrade-renewal", devices: [udid, duo], created: clock, expires: week))
    check(e.refreshNow(device: udid).renewal == "renewed" && w.fake.count("xcodebuild") == 1 && w.backups().isEmpty,
          "the next renewal reaches Xcode after release-format recovery")
}

do {
    let (w, e, _) = attemptWorld("interrupted-staging")
    let old = profile("parked-before-interruption", days: 2)
    let b = interrupted(w, old: old, active: old)
    try! fm.removeItem(at: b.original)
    let first = try! Files.makeTempDirectory(in: w.userData, prefix: ProfileRenewer.backupPrefix)
    let tempBytes = Data("partial manifest before rename".utf8)
    for dir in [b.backup, first] { try! tempBytes.write(to: dir.appendingPathComponent(".manifest.tsv.123.ABCD0123")) }
    check(e.renewer().recoverIfIdle() && w.backups().isEmpty && (try? Data(contentsOf: b.original)) == old,
          "crashes before the first and subsequent manifest renames leave recoverable backups")
    let evidence = w.files(w.userData).filter { (try? Data(contentsOf: w.userData.appendingPathComponent($0))) == tempBytes }
    check(evidence.count == 2, "both legacy staging files survive outside the active backup with exact bytes")
    w.fake.xcodebuild = issues(w, profileData(uuid: "after-interrupted-write", created: clock, expires: week))
    check(e.refreshNow(device: udid).renewal == "renewed" && w.fake.count("xcodebuild") == 1,
          "renewal proceeds after moving old manifest staging evidence")
}

do {
    let (w, e, _) = attemptWorld("strict-membership")
    let old = profile("ipad-only", days: 2), phone = profileData(uuid: "duo-only", devices: [duo], expires: week)
    let b = interrupted(w, old: old, active: phone, prefix: duo + "--")
    let saved = try! Data(contentsOf: e.env.store.settingsURL)
    try! Data("{broken".utf8).write(to: e.env.store.settingsURL)
    check(!e.renewer().recoverIfIdle() && (try? Data(contentsOf: b.parked)) == old && (try? Data(contentsOf: b.original)) == phone,
          "unreadable membership preserves the only iPad profile and the active Duo bytes")
    try! saved.write(to: e.env.store.settingsURL)
    check(e.renewer().recoverIfIdle() && e.profiles().contains { $0.raw == old } && w.backups().isEmpty,
          "repairing membership lets recovery restore the required sibling")
}

do {
    let w = World("recovery-enrollment-lock"), e = w.engine(), store = e.env.store
    let old = profile("ipad-only", days: 2), phone = profileData(uuid: "duo-only", devices: [duo], expires: week)
    let b = interrupted(w, old: old, active: phone, prefix: duo + "--")
    let decoded = DispatchSemaphore(value: 0), finished = DispatchGroup()
    w.fake.cmsRead = { decoded.signal() }
    try! store.withStateLock {
        try store.save(RefreshSettings(device: duo))
        finished.enter()
        DispatchQueue.global().async { _ = e.renewer().recoverIfIdle(); finished.leave() }
        check(decoded.wait(timeout: .now() + 3) == .success, "recovery can decode outside the membership lock")
        check(finished.wait(timeout: .now() + 0.12) == .timedOut && (try? Data(contentsOf: b.parked)) == old,
              "recovery cannot retire parked bytes while an enrollment writer holds the lock")
        try store.save(RefreshSettings(device: udid))
    }
    check(finished.wait(timeout: .now() + 3) == .success && e.profiles().contains { $0.raw == old } && w.backups().isEmpty,
          "the serialized retirement decision sees the enrollment committed during recovery")
}

for prefix in ["", duo + "--"] {
    for wrongDirectory in [true, false] {
        let w = World("invalid-entry")
        let b = interrupted(w, old: profile("parked", days: 2), active: profile("active", days: 7), prefix: prefix)
        let bytes = try! Data(contentsOf: b.parked), manifest = b.backup.appendingPathComponent(ProfileRenewer.manifestName)
        let invalid = wrongDirectory ? w.root.appendingPathComponent("P.mobileprovision") : w.xcodeProfiles.appendingPathComponent("Q.mobileprovision")
        try! Data("\(invalid.path)\t\(b.parked.path)\n".utf8).write(to: manifest)
        check(!w.renewer().recoverIfIdle() && (try? Data(contentsOf: b.parked)) == bytes && !fm.fileExists(atPath: invalid.path),
              "recovery refuses a wrong directory or basename in either manifest format")
    }
}

for sibling in [false, true] {
    let (w, e, _) = attemptWorld("success-with-unlisted")
    if sibling { try! e.configure(device: duo, on: nil, auto: nil) }
    let old = profileData(uuid: "old", devices: [udid, duo], expires: week)
    let original = put(old, w.xcodeProfiles, "new")
    let sentinel = Data("unlisted and unrelated".utf8)
    let replacement = profileData(uuid: "renewed-target", created: clock, expires: week)
    var unlisted: URL?
    w.fake.xcodebuild = { args in
        let backup = w.userData.appendingPathComponent(w.backups()[0])
        let file = backup.appendingPathComponent("unlisted")
        try! sentinel.write(to: file)
        unlisted = file
        return issues(w, replacement)(args)
    }
    let result = e.refreshNow(device: udid)
    check(result.renewal == "failed" && unlisted.flatMap { try? Data(contentsOf: $0) } == sentinel && (try? Data(contentsOf: original)) == replacement,
          "successful Xcode output preserves an unlisted sentinel and reports the undrained backup")
    check(!sibling || e.profiles().contains { $0.raw == old }, "sibling restoration survives an unlisted sentinel")
    if let unlisted { try? fm.removeItem(at: unlisted) }
    check(e.renewer().recoverIfIdle() && w.backups().isEmpty, "cleanup retries after the sentinel owner moves it away")
}

for changed in [Data("changed after parking".utf8), profile("different-valid-profile", days: 3)] {
    let (w, e, _) = attemptWorld("changed-parked")
    let old = profile("original", days: 2)
    let original = put(old, w.xcodeProfiles, "new")
    let hash = try! IPAInventory.sha256(of: original)
    let replacement = profileData(uuid: "new", created: clock, expires: week)
    var parked: URL?
    w.fake.xcodebuild = { args in
        let backup = w.userData.appendingPathComponent(w.backups()[0])
        if let name = w.files(backup).first(where: { $0.hasSuffix(".mobileprovision") }) {
            let file = backup.appendingPathComponent(name)
            let manifest = try? String(contentsOf: backup.appendingPathComponent(ProfileRenewer.manifestName), encoding: .utf8)
            check(manifest == "\(original.path)\t\(file.path)\t\(hash)\n", "new manifest records the original profile digest before Xcode runs")
            try! changed.write(to: file)
            parked = file
        }
        return issues(w, replacement)(args)
    }
    check(e.refreshNow(device: udid).renewal == "failed" && parked.flatMap { try? Data(contentsOf: $0) } == changed,
          "successful Xcode output cannot retire changed manifest-listed bytes")
    let restarted = w.engine()
    check(!restarted.renewer().recoverIfIdle() && parked.flatMap { try? Data(contentsOf: $0) } == changed &&
          (try? Data(contentsOf: original)) == replacement, "retry preserves the changed foreign bytes even when valid and superseded")
    try? fm.removeItem(at: original)
    check(!restarted.renewer().recoverIfIdle() && parked.flatMap { try? Data(contentsOf: $0) } == changed &&
          !fm.fileExists(atPath: original.path), "restart cannot move changed parked bytes into a vacant profile path")
    if let parked, fm.fileExists(atPath: parked.path) { try! old.write(to: parked) }
    check(restarted.renewer().recoverIfIdle() && w.backups().isEmpty && (try? Data(contentsOf: original)) == old,
          "recovery resumes when the original recorded bytes return")
}

do {
    let (w, app, device) = attemptWorld("shared-profile-root")
    var alternateEnv = app.env
    alternateEnv.store = StateStore(dir: w.root.appendingPathComponent("alternate-state"))
    let cli = RefreshEngine(alternateEnv)
    try! cli.configure(device: duo, name: "Fixture Duo", type: "iPhone", on: true, auto: false)
    for name in [IPadRefreshRules.ipaName, IPadRefreshRules.stampName] {
        try! fm.copyItem(at: w.state.appendingPathComponent(name), to: cli.store.dir.appendingPathComponent(name))
    }
    device.listing = managementListing()
    let old = profile("ipad-only", days: 4)
    let original = put(old, w.xcodeProfiles, "new")
    let phone = profileData(uuid: "renewed-duo", devices: [duo], created: clock, expires: week)
    w.fake.xcodebuild = { args in
        put(profile("shorter-ipad", days: 2), w.deviceProfiles, "shorter")
        put(profileData(uuid: "unusable-ipad", certs: [otherDER], expires: week), w.deviceProfiles, "wrong-cert")
        return issues(w, phone)(args)
    }
    let renewed = cli.refreshNow(device: duo)
    check(renewed.ok && renewed.renewal == "renewed" && cli.store.receipt(duo)?.profileUUID == "renewed-duo" &&
          app.store.settings().devices.map(\.udid) == [udid] && cli.store.settings().devices.map(\.udid) == [duo],
          "separate state directories renew the Duo while the app manages only the iPad")
    check((try? Data(contentsOf: original)) == phone && w.backups().isEmpty &&
          ProfileSelection.choose(app.profiles(), udid: udid, pins: pins, now: clock)?.raw == old,
          "shared-root success preserves the other store's longer usable iPad profile")
    let interruptedOld = profile("interrupted-ipad", days: 5)
    let b = interrupted(w, old: interruptedOld, active: phone, prefix: udid + "--")
    let relaunchedCLI = RefreshEngine(alternateEnv)
    relaunchedCLI.recoverInterruptedRenewal()
    check((try? Data(contentsOf: b.original)) == phone && w.backups().isEmpty &&
          ProfileSelection.choose(app.profiles(), udid: udid, pins: pins, now: clock)?.raw == interruptedOld,
          "shared-root recovery under the Duo store restores the other store's longer usable iPad profile")
}

do {
    let (w, e, d) = attemptWorld("membership-races")
    let store = e.env.store
    try! e.configure(device: duo, type: "iPhone", on: nil, auto: nil)
    let pad = store.settings().member(udid)!, phone = store.settings().member(duo)!
    let shared = profileData(uuid: "original", devices: [udid, duo], expires: clock.addingTimeInterval(2 * day))
    let old = put(shared, w.xcodeProfiles, "original")
    let superseded = profileData(uuid: "previous-shared", devices: [udid, duo], expires: clock.addingTimeInterval(2 * day))
    let reused = put(superseded, w.xcodeProfiles, "new")
    let replacement = profileData(uuid: "fresh-1", devices: [udid, duo], created: clock, expires: clock.addingTimeInterval(7 * day))
    d.listing = managementListing()
    // Xcode reused one filename before removal. The other parked profile can return to its original path.
    var commands = 0, restored = false
    w.fake.xcodebuild = { args in
        commands += 1
        if commands == 1 {
            let result = issues(w, replacement)(args)
            try! e.remove(pad)
            try! e.configure(device: udid, type: "iPad", on: nil, auto: nil)
            return result
        }
        return issues(w, profileData(uuid: "fresh-\(commands)", devices: [duo, udid], created: clock,
                                     expires: clock.addingTimeInterval(7 * day)))(args)
    }
    let batch = e.refreshAll { member, _ in
        if member.udid == duo {
            restored = (try? Data(contentsOf: old)) == shared
            check((try? Data(contentsOf: reused)) == replacement && !e.profiles().contains { $0.raw == superseded } && w.backups().isEmpty,
                  "active remove and re-add drain the superseded backup before the sibling starts")
        }
    }
    check(restored && batch.results.map(\.ok) == [false, true] && w.fake.count("install") == 1, "active removal restores parked profile; next target installs")
    check(store.settings().member(udid)?.enrollment != pad.enrollment && store.receipt(udid) == nil && store.schedule().devices[udid]?.last == nil,
          "an old generation cannot finalize into a re-added device")
    w.fake.xcodebuild = issues(w, profileData(uuid: "latest", devices: [duo, udid], created: clock, expires: clock.addingTimeInterval(8 * day)))
    let before = w.fake.count("xcodebuild")
    let both = e.refreshAll()
    check(both.ok && both.results.map(\.udid) == [duo, udid] && w.fake.count("xcodebuild") == before + 1, "both serial installs reuse the verified same-batch profile")
    // Corruption is distinguishable from a genuinely missing file. No other UDID's records
    // can be overwritten with empty defaults by Configure, Remove or the attempt journal.
    func fails(_ body: () throws -> Void) -> Bool { do { try body(); return false } catch { return true } }
    let goodSettings = try! Data(contentsOf: store.settingsURL), goodSchedule = try! Data(contentsOf: store.scheduleURL)
    let malformed = Data("{".utf8)
    for url in [store.settingsURL, store.scheduleURL] {
        try! malformed.write(to: url, options: .atomic)
        check(fails { _ = try e.configure(device: otherUDID, on: nil, auto: nil) }, "invalid \(url.lastPathComponent) refuses configure")
        var revoked = false
        check(fails { try e.remove(phone) { revoked = true } } && !revoked, "invalid state refuses removal before peer revocation")
        check((try! Data(contentsOf: store.settingsURL)) == (url == store.settingsURL ? malformed : goodSettings) &&
              (try! Data(contentsOf: store.scheduleURL)) == (url == store.scheduleURL ? malformed : goodSchedule),
              "corrupt file and surviving settings/schedule stay byte-for-byte intact")
        try! (url == store.settingsURL ? goodSettings : goodSchedule).write(to: url, options: .atomic)
    }
    // Simulate a process stopping after the durable membership fence but before artifact cleanup.
    let retired = store.settings().member(udid)!
    let siblingReceipt = store.receipt(duo), siblingSchedule = store.schedule().devices[duo]
    var pending = store.settings()
    pending.devices.removeAll { $0.udid == udid }; pending.pendingRemovals = [retired]
    try! store.save(pending)
    try! e.configure(device: udid, type: "iPad", on: nil, auto: nil)
    check(store.settings().pendingRemovals.isEmpty && store.receipt(udid) == nil && store.schedule().devices[udid]?.last == nil,
          "re-enrollment completes interrupted cleanup first")
    var replacementReceipt = receipt; replacementReceipt.udid = udid; replacementReceipt.build = "123"
    try! store.save(replacementReceipt)
    check(fails { try e.remove(retired) } && store.receipt(udid) == replacementReceipt &&
          store.receipt(duo) == siblingReceipt && store.schedule().devices[duo] == siblingSchedule,
          "retry for old membership spares newly enrolled device and sibling")
    let prior = store.settings().member(udid)!
    w.fake.xcodebuild = { args in
        try! e.remove(prior)
        try! e.configure(device: udid, type: "iPad", on: nil, auto: nil)
        return issues(w, profileData(uuid: "next", devices: [duo], created: clock, expires: clock.addingTimeInterval(9 * day)))(args)
    }
    let queue = e.refreshAll([phone, prior])
    check(queue.results.map(\.udid) == [duo] && store.receipt(udid) == nil, "queued removal and re-enrollment never run the old request")
    let iPad = store.settings().member(udid)!
    var duePad = receipt; duePad.udid = udid; duePad.profileExpiry = clock.addingTimeInterval(day)
    var duePhone = duePad; duePhone.udid = duo
    try! store.save(duePad); try! store.save(duePhone)
    d.listing = managementListing(padState: "unavailable")
    let automatic = e.refreshAll([iPad, phone], automatic: true)
    check(automatic.results.map(\.ok) == [false, true] && store.receipt(duo)!.profileExpiry > duePhone.profileExpiry &&
          store.schedule().devices[udid]?.retryNotBefore != nil, "offline automatic retry leaves the other due device eligible")
}

// MARK: The stub project

do {
    let w = World("stub")
    let project = try! StubProject.write(to: w.scratch.appendingPathComponent("p"), pins: .appShare)
    let text = (try? String(contentsOf: project.appendingPathComponent("project.pbxproj"), encoding: .utf8)) ?? ""
    check(text.components(separatedBy: "PRODUCT_BUNDLE_IDENTIFIER = dev.appshare.ipad;").count == 3, "the stub's two configurations name dev.appshare.ipad")
    check(text.contains("DEVELOPMENT_TEAM = 5H4D7574Z4;") && text.contains("CODE_SIGN_STYLE = Automatic;"), "the stub's team and automatic signing")
    check(!text.contains("ENTITLEMENTS") && !text.contains("Capabilit") && !text.contains(".framework"), "no entitlements, capabilities or frameworks")
    let words = text.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count == 24 && $0.contains(where: \.isNumber) }
    check(!words.isEmpty && words.allSatisfy { $0.allSatisfy { $0.isHexDigit && !$0.isLowercase } }, "object IDs are 24 upper-case hex digits")
}

try? fm.removeItem(at: worldRoot)
print("ipad-refresh: \(checks - failures) of \(checks) checks passed")
exit(failures == 0 ? 0 : 1)
