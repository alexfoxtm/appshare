import Foundation

/// A paired physical iPhone or iPad, as `xcrun devicectl list devices` lists it.
public struct PairedDevice: Codable, Equatable, Sendable {
    public var udid: String
    /// CoreDevice's identifier.
    public var identifier: String
    public var name: String
    /// "iPhone" or "iPad".
    public var type: String
    public var developerMode: Bool
}

/// What devicectl says, read from its JSON (the `properties` dictionary, or the older fields).
public enum DeviceList {
    static let udidPattern = try! NSRegularExpression(pattern: "^(?:[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}|[0-9A-Fa-f]{40})$")

    public static func isUDID(_ s: String) -> Bool {
        udidPattern.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// Paired, physical iPhones and iPads with a hardware UDID; simulators and anything ambiguous
    /// (one UDID under two identifiers) are left out.
    public static func parse(_ json: Data) -> [PairedDevice] {
        guard let root = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              let result = root["result"] as? [String: Any], let devices = result["devices"] as? [[String: Any]] else { return [] }
        var found: [String: PairedDevice] = [:]
        var ambiguous = Set<String>()
        for d in devices {
            let props = d["properties"] as? [String: Any] ?? [:]
            let hw = props["hardware"] as? [String: Any] ?? d["hardwareProperties"] as? [String: Any] ?? [:]
            let conn = props["connection"] as? [String: Any] ?? d["connectionProperties"] as? [String: Any] ?? [:]
            let state = props["state"] as? [String: Any] ?? [:]
            let legacy = d["deviceProperties"] as? [String: Any] ?? [:]
            guard let udid = (hw["udid"] as? String)?.uppercased(), isUDID(udid),
                  let identifier = d["identifier"] as? String,
                  (hw["reality"] as? String ?? "physical") == "physical",
                  conn["pairingState"] as? String == "paired",
                  let type = hw["deviceType"] as? String, ["iPhone", "iPad"].contains(type) else { continue }
            let name = String((state["name"] as? String ?? legacy["name"] as? String ?? type).prefix(80))
            let mode = (state["developerModeStatus"] as? String ?? legacy["developerModeStatus"] as? String) == "enabled"
            let device = PairedDevice(udid: udid, identifier: identifier.uppercased(), name: name, type: type, developerMode: mode)
            if let prior = found[udid], prior.identifier != device.identifier { ambiguous.insert(udid) }
            found[udid] = device
        }
        return found.values.filter { !ambiguous.contains($0.udid) }.sorted { ($0.name, $0.udid) < ($1.name, $1.udid) }
    }

    /// `devicectl device install app`'s answer: whether it names the bundle ID, and its install URL.
    public static func installed(_ json: Data, bundleID: String) -> (ok: Bool, url: String?) {
        guard let root = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              let result = root["result"] as? [String: Any],
              let apps = result["installedApplications"] as? [[String: Any]] else { return (false, nil) }
        let mine = apps.first { ($0["bundleID"] as? String ?? $0["bundleIdentifier"] as? String) == bundleID }
        return (mine != nil, mine?["installationURL"] as? String)
    }

    /// `devicectl device info apps`: how many apps have exactly the bundle ID, whether any has it with
    /// a suffix (another App ID that a free team would count), and the exact one's URL.
    public static func apps(_ json: Data, bundleID: String) -> (exact: Int, suffixed: [String], url: String?, build: Int?)? {
        guard let root = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              let result = root["result"] as? [String: Any], let apps = result["apps"] as? [[String: Any]] else { return nil }
        let ids = apps.compactMap { $0["bundleIdentifier"] as? String }
        let exact = apps.filter { ($0["bundleIdentifier"] as? String) == bundleID }
        let suffixed = ids.filter { $0 != bundleID && $0.hasPrefix(bundleID) }
        let build = (exact.first?["bundleVersion"] as? String).flatMap(Int.init)
        return (exact.count, suffixed, exact.first?["url"] as? String, build)
    }

    /// The error's domain in devicectl's JSON, or "CoreDeviceError" in its text.
    public static func isCoreDeviceError(_ r: CommandResult) -> Bool {
        if let root = (try? JSONSerialization.jsonObject(with: r.stdout)) as? [String: Any],
           let error = root["error"] as? [String: Any], let domain = error["domain"] as? String {
            return domain.contains("CoreDeviceError")
        }
        return r.text.contains("CoreDeviceError")
    }

    /// `devicectl device info lockState`: passcodeRequired, when it says.
    public static func passcodeRequired(_ json: Data) -> Bool? {
        guard let root = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              let result = root["result"] as? [String: Any] else { return nil }
        return result["passcodeRequired"] as? Bool
    }
}

/// The device side: listing, the install and its checks. Each devicectl call writes its JSON to a
/// private file, read back here.
public struct DeviceControl {
    public let runner: CommandRunner
    public let scratch: URL
    public let log: (String) -> Void

    public init(runner: CommandRunner, scratch: URL, log: @escaping (String) -> Void) {
        self.runner = runner
        self.scratch = scratch
        self.log = log
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case notListed(String)
        case developerModeOff(String)
        case unlock(String)
        case install(String)
        case unconfirmed(String)
        case inventory(String)
        case cancelled

        public var description: String {
            switch self {
            case .notListed(let type): "Connect the \(type): it is not listed as paired"
            case .developerModeOff(let type): "Turn on Developer Mode on the \(type)"
            case .unlock(let type): "Unlock the \(type), then Refresh now"
            case .install(let why): "The device did not install AppShare: \(why)"
            case .unconfirmed(let why): "The device did not confirm the install: \(why)"
            case .inventory(let why): why
            case .cancelled: "The update request ended before installation."
            }
        }
    }

    /// devicectl with `--json-output` to a private file; the result and the JSON.
    func core(_ args: [String], seconds: Int) throws -> (CommandResult, Data) {
        let out = scratch.appendingPathComponent("devicectl-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: out) }
        let r = try runner.run("/usr/bin/xcrun", ["devicectl"] + args + ["-q", "--timeout", String(seconds), "--json-output", out.path],
                               timeout: TimeInterval(seconds + 15))
        let json = (try? Data(contentsOf: out)) ?? r.stdout
        return (CommandResult(status: r.status, stdout: json, stderr: r.stderr), json)
    }

    public func list() throws -> [PairedDevice] {
        let (r, json) = try core(["list", "devices"], seconds: 10)
        guard r.status == 0 else { throw Failure.notListed("device") }
        return DeviceList.parse(json)
    }

    /// The configured device, exactly: listed once with this UDID, paired, Developer Mode on.
    /// A locked device is not refused here (devicectl installs on a locked iPad after its first unlock).
    public func target(_ udid: String, type: String) throws -> PairedDevice {
        let listed = try list().filter { $0.udid == udid.uppercased() }
        guard listed.count == 1, let device = listed.first else { throw Failure.notListed(type) }
        guard device.developerMode else { throw Failure.developerModeOff(device.type) }
        return device
    }

    /// The app's facts on the device (exact count, suffixed IDs, install URL).
    public func apps(_ device: PairedDevice, bundleID: String) throws -> (exact: Int, suffixed: [String], url: String?, build: Int?) {
        let (r, json) = try core(["device", "info", "apps", "--device", device.udid], seconds: 20)
        guard r.status == 0, let found = DeviceList.apps(json, bundleID: bundleID) else {
            throw Failure.inventory("Could not read the apps on the \(device.type)")
        }
        return found
    }

    /// Installs over the existing app (same bundle ID, so its data stays; never an uninstall). One
    /// retry on a CoreDeviceError, none on anything else; when both fail and the device says a
    /// passcode is required, "Unlock the iPad, then Refresh now". Never polls or loops.
    public func install(_ app: URL, on device: PairedDevice, bundleID: String,
                        canInstall: () -> Bool = { true }) throws -> String? {
        var last: CommandResult?
        for attempt in 1...2 {
            guard canInstall() else { throw Failure.cancelled }
            let (r, json) = try core(["device", "install", "app", "--device", device.udid, app.path], seconds: 180)
            if r.status == 0 {
                let answer = DeviceList.installed(json, bundleID: bundleID)
                guard answer.ok else { throw Failure.unconfirmed("\(bundleID) is not in devicectl’s answer") }
                return answer.url
            }
            last = r
            let coreError = DeviceList.isCoreDeviceError(r)
            log("[ipad-refresh] install attempt \(attempt) failed\(coreError ? " (CoreDeviceError)" : "")")
            if !coreError { break }
        }
        if let lock = try? core(["device", "info", "lockState", "--device", device.udid], seconds: 10), lock.0.status == 0,
           DeviceList.passcodeRequired(lock.1) == true {
            throw Failure.unlock(device.type)
        }
        throw Failure.install(Self.reason(last))
    }

    static func reason(_ r: CommandResult?) -> String {
        guard let r else { return "no answer" }
        if let root = (try? JSONSerialization.jsonObject(with: r.stdout)) as? [String: Any],
           let error = root["error"] as? [String: Any] {
            let domain = error["domain"] as? String ?? "error"
            let code = error["code"].map { "\($0)" } ?? "?"
            return "\(domain) \(code)"
        }
        return AppSigner.firstLine(r.err.isEmpty ? r.out : r.err)
    }
}
