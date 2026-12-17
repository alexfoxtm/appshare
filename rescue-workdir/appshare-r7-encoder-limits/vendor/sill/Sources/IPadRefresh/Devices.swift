import Foundation

/// A paired physical iPhone or iPad, as `xcrun devicectl list devices` lists it.
public struct PairedDevice: Codable, Equatable, Sendable {
    public var udid: String
    /// CoreDevice's identifier.
    public var identifier: String
    public var name: String
    /// "iPhone" or "iPad".
    public var type: String
    /// nil means CoreDevice did not report a recognized mode.
    public var developerMode: Bool?
    public var connection: Connection = .unknown
    public var transport: Transport = .unknown
    public var ddiServicesAvailable: Bool?

    /// Only for read-only app inventory. CoreDevice can open an available device's tunnel.
    public var canProbeApps: Bool {
        developerMode == true && (connection == .connected || connection == .available)
    }

    public enum Connection: String, Codable, Sendable { case connected, available, unavailable, unknown }
    public enum Transport: String, Codable, Sendable { case wired, localNetwork, unknown }
}

/// What devicectl says, read from its JSON (the `properties` dictionary, or the older fields).
public enum DeviceList {
    static let udidPattern = try! NSRegularExpression(pattern: "^(?:[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}|[0-9A-Fa-f]{40})\\z")

    public static func isUDID(_ s: String) -> Bool {
        udidPattern.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    static func developerMode(_ raw: Any?) -> Bool? {
        if let value = raw as? String {
            return value == "enabled" ? true : value == "disabled" ? false : nil
        }
        if let value = raw as? [String: Any], value.count == 1 {
            if value["enabled"] is [String: Any] { return true }
            if value["disabled"] is [String: Any] { return false }
        }
        return nil
    }

    /// Paired, physical iPhones and iPads with a hardware UDID; simulators and anything ambiguous
    /// (one UDID under two identifiers) are left out.
    public static func parse(_ json: Data) -> [PairedDevice] { parseList(json) ?? [] }

    static func parseList(_ json: Data) -> [PairedDevice]? {
        guard let root = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              let result = root["result"] as? [String: Any], let devices = result["devices"] as? [[String: Any]] else { return nil }
        var found: [String: PairedDevice] = [:]
        var ambiguous = Set<String>()
        for d in devices {
            let props = d["properties"] as? [String: Any] ?? [:]
            let hw = props["hardware"] as? [String: Any] ?? d["hardwareProperties"] as? [String: Any] ?? [:]
            let oldConnection = d["connectionProperties"] as? [String: Any] ?? [:]
            let conn = oldConnection.merging(props["connection"] as? [String: Any] ?? [:]) { _, current in current }
            let state = props["state"] as? [String: Any] ?? [:]
            let legacy = d["deviceProperties"] as? [String: Any] ?? [:]
            guard let udid = (hw["udid"] as? String)?.uppercased(), isUDID(udid),
                  let identifier = d["identifier"] as? String,
                  (hw["reality"] as? String ?? "physical") == "physical",
                  d["visibilityClass"] as? String != "simulators", state["visibilityClass"] as? String != "simulators",
                  conn["transportType"] as? String != "sameMachine",
                  conn["pairingState"] as? String == "paired",
                  let type = hw["deviceType"] as? String, ["iPhone", "iPad"].contains(type) else { continue }
            let name = String((state["name"] as? String ?? legacy["name"] as? String ?? type).prefix(80))
            let mode = developerMode(state["developerModeStatus"] ?? legacy["developerModeStatus"])
            let transport = PairedDevice.Transport(rawValue: conn["transportType"] as? String ?? "") ?? .unknown
            let connection: PairedDevice.Connection
            switch conn["state"] as? String ?? conn["tunnelState"] as? String {
            case "connected": connection = .connected
            case "available": connection = .available
            case "unavailable": connection = .unavailable
            case "disconnected": connection = transport == .unknown ? .unavailable : .available
            case nil: connection = transport == .unknown ? .unknown : .available
            default: connection = .unknown
            }
            let device = PairedDevice(udid: udid, identifier: identifier.uppercased(), name: name, type: type, developerMode: mode,
                                      connection: connection, transport: transport,
                                      ddiServicesAvailable: state["ddiServicesAvailable"] as? Bool ?? legacy["ddiServicesAvailable"] as? Bool)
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

    public struct Apps: Sendable {
        public var exact: Int
        public var suffixed: [String]
        public var url: String?
        public var build: Int?
        public var version: String?
    }

    /// `devicectl device info apps`: how many apps have exactly the bundle ID, whether any has it with
    /// a suffix (another App ID that a free team would count), and the exact one's URL.
    public static func apps(_ json: Data, bundleID: String) -> Apps? {
        guard let root = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              let result = root["result"] as? [String: Any], let apps = result["apps"] as? [[String: Any]] else { return nil }
        let ids = apps.compactMap { $0["bundleIdentifier"] as? String }
        let exact = apps.filter { ($0["bundleIdentifier"] as? String) == bundleID }
        let suffixed = ids.filter { $0 != bundleID && $0.hasPrefix(bundleID) }
        let build = (exact.first?["bundleVersion"] as? String).flatMap(Int.init)
        return Apps(exact: exact.count, suffixed: suffixed, url: exact.first?["url"] as? String, build: build, version: exact.first?["version"] as? String)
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
        case developerModeUnknown(String)
        case unreachable(String)
        case unlock(String)
        case install(String)
        case unconfirmed(String)
        case inventory(String)
        case cancelled

        public var description: String {
            switch self {
            case .notListed(let type): "Connect the \(type): it is not listed as paired"
            case .unreachable(let type): "Connect the \(type): it is currently unavailable"
            case .developerModeUnknown(let type): "Developer Mode could not be verified on the \(type). Connect or unlock it and try again."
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
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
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
        guard let list = DeviceList.parseList(json) else { throw Failure.inventory("CoreDevice returned an unreadable device list") }
        return list
    }

    /// The configured device, exactly: listed once with this UDID, paired, Developer Mode on.
    /// A locked device is not refused here (devicectl installs on a locked iPad after its first unlock).
    public func target(_ udid: String, type: String) throws -> PairedDevice {
        let listed = try list().filter { $0.udid == udid.uppercased() }
        guard listed.count == 1, let device = listed.first else { throw Failure.notListed(type) }
        guard device.connection != .unavailable else { throw Failure.unreachable(device.type) }
        guard let enabled = device.developerMode else { throw Failure.developerModeUnknown(device.type) }
        guard enabled else { throw Failure.developerModeOff(device.type) }
        return device
    }

    /// The app's facts on the device (exact count, suffixed IDs, install URL).
    public func apps(_ device: PairedDevice, bundleID: String, seconds: Int = 20) throws -> DeviceList.Apps {
        let (r, json) = try core(["device", "info", "apps", "--device", device.udid], seconds: seconds)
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
