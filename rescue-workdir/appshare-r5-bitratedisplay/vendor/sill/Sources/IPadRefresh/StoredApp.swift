import CryptoKit
import Foundation

/// The stored unsigned iPad build (scripts/stage-ipad-app.sh writes it, outside AppShare.app):
/// <ios-developer>/AppShare.ipa and AppShare.ipa.stamp, whose lines are `key=value`:
///   inputs   sha256 over the iOS input trees at HEAD (the script's `inputs` list)
///   head     the commit it was built from
///   sha256   the IPA's
///   version  CFBundleShortVersionString, build CFBundleVersion
///   stored   when it was stored (ISO 8601, UTC)
public struct Stamp: Equatable, Sendable {
    public var inputs: String
    public var head: String
    public var sha256: String
    public var version: String
    public var build: String
    public var stored: Date?
    /// Absent on releases that only staged single-app builds.
    public var hasShareExtension: Bool? = nil

    public static func parse(_ text: String) -> Stamp? {
        var f: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eq])
            if f[key] == nil { f[key] = String(line[line.index(after: eq)...]) }
        }
        guard let sha = f["sha256"], sha.count == 64, sha.allSatisfy(\.isHexDigit),
              let version = f["version"], !version.isEmpty else { return nil }
        let share = f["shareExtension"].flatMap(Bool.init)
        guard f["shareExtension"] == nil || share != nil else { return nil }
        return Stamp(inputs: f["inputs"] ?? "", head: f["head"] ?? "", sha256: sha.lowercased(), version: version,
                     build: f["build"] ?? "", stored: f["stored"].flatMap { ISO8601DateFormatter().date(from: $0) },
                     hasShareExtension: share)
    }
}

/// What the page and `status` show of the stored build, and the install's own check of it.
public struct StoredApp: Equatable, Sendable {
    public var ipa: URL
    public var stamp: Stamp
}

public enum StoredAppError: Error, Equatable, CustomStringConvertible {
    case missing
    case stampInvalid
    case shaMismatch
    case invalid(String)

    public var description: String {
        switch self {
        case .missing: "No stored iPad build yet; deploy AppShare to store one"
        case .stampInvalid: "The stored iPad build’s stamp is invalid; deploy AppShare again"
        case .shaMismatch: "The stored iPad build does not match its stamp; deploy AppShare again"
        case .invalid(let why): "The stored iPad build is invalid: \(why)"
        }
    }
}

public enum IPAInventory {
    public struct Contents {
        public let app: URL
        public let shareExtension: URL?
        public let version: String
        public let build: String
    }

    public static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// With signing disabled, Xcode can omit AppIdentifierPrefix when it processes Info.plist.
    /// Accept only the exact group names in either unsigned form.
    static func checkKeychainInfo(_ info: [String: Any], pins: IPadRefreshPins, component: ProfileComponent) -> Bool {
        pins.keychainInfo(for: component).allSatisfy { key, group in
            let value = info[key] as? String
            return value == group || value == String(group.dropFirst(pins.team.count + 1))
        }
    }

    /// The stamp beside the IPA, read without unpacking anything (the page and `status`).
    public static func stored(in dir: URL) -> Result<StoredApp, StoredAppError> {
        let ipa = dir.appendingPathComponent(IPadRefreshRules.ipaName)
        let stampURL = dir.appendingPathComponent(IPadRefreshRules.stampName)
        guard FileManager.default.fileExists(atPath: ipa.path) else { return .failure(.missing) }
        guard let text = try? String(contentsOf: stampURL, encoding: .utf8), let stamp = Stamp.parse(text) else {
            return .failure(.stampInvalid)
        }
        return .success(StoredApp(ipa: ipa, stamp: stamp))
    }

    /// The stored IPA, its bytes checked against the stamp, unpacked into `work` and inventoried.
    public static func unpack(_ stored: StoredApp, into work: URL, runner: CommandRunner, pins: IPadRefreshPins) throws -> Contents {
        // The public IPA can be replaced by the stager. Check and unpack the same private bytes.
        let snapshot = work.appendingPathComponent(".appshare-\(UUID().uuidString).ipa")
        defer { try? FileManager.default.removeItem(at: snapshot) }
        try FileManager.default.copyItem(at: stored.ipa, to: snapshot)
        let values = try snapshot.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw StoredAppError.invalid("it is not a regular IPA file")
        }
        guard try sha256(of: snapshot) == stored.stamp.sha256 else { throw StoredAppError.shaMismatch }
        let r = try runner.run("/usr/bin/ditto", ["-x", "-k", snapshot.path, work.path], timeout: 120)
        guard r.status == 0 else { throw StoredAppError.invalid("it could not be unpacked") }
        try FileManager.default.removeItem(at: snapshot)
        let found = try check(work, pins: pins)
        guard found.version == stored.stamp.version else { throw StoredAppError.invalid("its version is not the stamp’s") }
        guard stored.stamp.build.isEmpty || found.build == stored.stamp.build else {
            throw StoredAppError.invalid("its build is not the stamp’s")
        }
        if let hasShare = stored.stamp.hasShareExtension, hasShare != (found.shareExtension != nil) {
            throw StoredAppError.invalid("the stamp does not match its Share extension inventory")
        }
        return found
    }

    /// The inventory: Payload/AppShare.app only; CFBundleIdentifier exactly the pinned bundle ID; a
    /// version and a build; unsigned (no _CodeSignature, no embedded.mobileprovision anywhere); only
    /// the exact AppShare Share extension and the network resource bundle may be nested.
    public static func check(_ root: URL, pins: IPadRefreshPins) throws -> Contents {
        let fm = FileManager.default
        func entries(_ url: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).filter { $0 != ".DS_Store" }.sorted() }
        func isNonemptyExecutable(_ url: URL) -> Bool {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, let size = values.fileSize, size > 0 else { return false }
            return fm.isExecutableFile(atPath: url.path)
        }
        guard entries(root) == ["Payload"] else { throw StoredAppError.invalid("it holds more than Payload") }
        let payload = root.appendingPathComponent("Payload")
        guard (try? fm.destinationOfSymbolicLink(atPath: payload.path)) == nil, entries(payload) == [IPadRefreshRules.appName] else { throw StoredAppError.invalid("Payload holds more than \(IPadRefreshRules.appName)") }
        let app = payload.appendingPathComponent(IPadRefreshRules.appName)
        var isDir: ObjCBool = false
        guard (try? fm.destinationOfSymbolicLink(atPath: app.path)) == nil, fm.fileExists(atPath: app.path, isDirectory: &isDir), isDir.boolValue else { throw StoredAppError.invalid("no app folder") }
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Info.plist")) as? [String: Any] else {
            throw StoredAppError.invalid("no Info.plist")
        }
        guard info["CFBundleIdentifier"] as? String == pins.bundleID else { throw StoredAppError.invalid("its bundle ID is not \(pins.bundleID)") }
        guard let version = info["CFBundleShortVersionString"] as? String, !version.isEmpty,
              version.allSatisfy({ $0.isNumber || $0 == "." }) else { throw StoredAppError.invalid("no version") }
        let build = info["CFBundleVersion"] as? String ?? ""
        guard let buildNumber = Int(build), (1...999_999_999).contains(buildNumber), String(buildNumber) == build else {
            throw StoredAppError.invalid("no valid build number")
        }
        guard let exe = info["CFBundleExecutable"] as? String, exe == "AppShare", isNonemptyExecutable(app.appendingPathComponent(exe)) else {
            throw StoredAppError.invalid("no executable")
        }
        let extensionPath = IPadRefreshRules.shareExtension
        let plugins = app.appendingPathComponent("PlugIns")
        let ext = app.appendingPathComponent(extensionPath)
        let hasShare = fm.fileExists(atPath: plugins.path)
        if hasShare {
            let expectedFiles: Set<String> = ["Info.plist", IPadRefreshRules.shareExecutable, "PrivacyInfo.xcprivacy"]
            guard entries(plugins) == [ext.lastPathComponent], Set(entries(ext)) == expectedFiles,
                  checkKeychainInfo(info, pins: pins, component: .app),
                  let e = NSDictionary(contentsOf: ext.appendingPathComponent("Info.plist")) as? [String: Any],
                  e["CFBundleIdentifier"] as? String == pins.bundleID + ".share",
                  checkKeychainInfo(e, pins: pins, component: .shareExtension),
                  e["CFBundlePackageType"] as? String == "XPC!", e["CFBundleDisplayName"] as? String == "AppShare",
                  e["CFBundleExecutable"] as? String == IPadRefreshRules.shareExecutable,
                  isNonemptyExecutable(ext.appendingPathComponent(IPadRefreshRules.shareExecutable)),
                  e["CFBundleShortVersionString"] as? String == version, e["CFBundleVersion"] as? String == build,
                  let point = e["NSExtension"] as? [String: Any],
                  point["NSExtensionPointIdentifier"] as? String == "com.apple.share-services" else {
                throw StoredAppError.invalid("unexpected Share extension contents or identity")
            }
        }
        for nested in ["Extensions", "Frameworks", "Watch", "AppClips", "SystemExtensions"]
        where fm.fileExists(atPath: app.appendingPathComponent(nested).path) {
            throw StoredAppError.invalid("it has \(nested)")
        }
        if let all = fm.enumerator(atPath: app.path) {
            for case let path as String in all {
                if (try? fm.destinationOfSymbolicLink(atPath: app.appendingPathComponent(path).path)) != nil {
                    throw StoredAppError.invalid("it contains a symbolic link")
                }
                let name = (path as NSString).lastPathComponent
                if name == "_CodeSignature" || name == "embedded.mobileprovision" || name == "CodeResources" {
                    throw StoredAppError.invalid("it is signed (\(path))")
                }
                if path.hasSuffix(".app") || (path.hasSuffix(".appex") && path != extensionPath) || path.hasSuffix(".framework") || path.hasSuffix(".dylib") {
                    throw StoredAppError.invalid("it has nested code (\(path))")
                }
                if path.hasSuffix(".bundle"), path != IPadRefreshRules.networkBundle {
                    throw StoredAppError.invalid("it has an unexpected bundle (\(path))")
                }
            }
        }
        let bundle = app.appendingPathComponent(IPadRefreshRules.networkBundle)
        if fm.fileExists(atPath: bundle.path), Set(entries(bundle)) != IPadRefreshRules.networkBundleFiles {
            throw StoredAppError.invalid("\(IPadRefreshRules.networkBundle) holds more than its resources")
        }
        return Contents(app: app, shareExtension: hasShare ? ext : nil, version: version, build: build)
    }
}
