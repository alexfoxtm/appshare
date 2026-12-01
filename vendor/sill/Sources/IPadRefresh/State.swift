import Foundation

/// Times as the log and `status` print them: ISO 8601 with the local offset.
public enum IPadRefreshTime {
    public static func iso(_ date: Date, timeZone: TimeZone = .current) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = timeZone
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }

    static func parse(_ s: String) -> Date? { ISO8601DateFormatter().date(from: s) }
}

public struct ManagedDevice: Codable, Equatable, Sendable {
    public var udid: String
    public var name: String
    public var type: String
    /// A fresh membership after Remove + Add cannot inherit work queued for its predecessor.
    public var enrollment: UUID?

    func matches(_ other: Self?) -> Bool { udid == other?.udid && enrollment == other?.enrollment }
}

public struct RefreshSettings: Codable, Equatable, Sendable {
    public var devices: [ManagedDevice] = []
    public var device: String? { devices.first?.udid }
    public var deviceName: String? { devices.first?.name }
    public var deviceType: String? { devices.first?.type }
    public var on: Bool
    public var auto: Bool

    public init(device: String? = nil, deviceName: String? = nil, deviceType: String? = nil, on: Bool = false, auto: Bool = true) {
        self.on = on
        self.auto = auto
        if let device, DeviceList.isUDID(device) {
            devices = [.init(udid: device.uppercased(), name: String((deviceName ?? deviceType ?? "iPad").prefix(80)),
                             type: deviceType ?? "iPad")]
        }
    }

    public func member(_ udid: String) -> ManagedDevice? { devices.first { $0.udid == udid.uppercased() } }

    enum CodingKeys: String, CodingKey { case devices, device, deviceName, deviceType, on, auto }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(device: c.decodeIfPresent(String.self, forKey: .device),
                      deviceName: c.decodeIfPresent(String.self, forKey: .deviceName),
                      deviceType: c.decodeIfPresent(String.self, forKey: .deviceType),
                      on: c.decodeIfPresent(Bool.self, forKey: .on) ?? false,
                      auto: c.decodeIfPresent(Bool.self, forKey: .auto) ?? true)
        if c.contains(.devices) {
            var seen = Set<String>()
            devices = try c.decode([ManagedDevice].self, forKey: .devices).compactMap { device in
                var entry = device
                entry.udid = entry.udid.uppercased()
                entry.name = String(entry.name.prefix(80))
                guard DeviceList.isUDID(entry.udid), seen.insert(entry.udid).inserted else { return nil }
                return entry
            }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(devices, forKey: .devices)
        try c.encodeIfPresent(device, forKey: .device)
        try c.encodeIfPresent(deviceName, forKey: .deviceName)
        try c.encodeIfPresent(deviceType, forKey: .deviceType)
        try c.encode(on, forKey: .on)
        try c.encode(auto, forKey: .auto)
    }
}

/// An install made from this Mac, per device: receipt-<UDID>.json.
public struct InstallReceipt: Codable, Equatable, Sendable {
    public var udid: String
    public var bundleID: String
    public var profileUUID: String
    public var profileExpiry: Date
    public var installed: Date
    public var identity: String
    public var team: String
    public var ipaSHA256: String
    public var installURL: String?
    public var version: String?
    public var build: String?
}

/// One attempt's result, as the page says it.
public struct AttemptResult: Codable, Equatable, Sendable {
    public var udid: String
    public var automatic: Bool
    public var started: Date
    public var finished: Date
    public var ok: Bool
    public var message: String
    /// The renewal's state and message, when one ran.
    public var renewal: String?
    public var renewalMessage: String?
    public var renewedProfileUUID: String?
    public var profileUUID: String?
    public var profileExpiry: Date?
    public var installURL: String?
}

/// The scheduler's memory, per device: schedule.json.
public struct ScheduleState: Codable, Equatable, Sendable {
    public struct Device: Codable, Equatable, Sendable {
        /// When the last attempt (automatic or Refresh now) started.
        public var lastAttemptStart: Date?
        /// No automatic attempt before this: a failed (or still unfinished) attempt's start + 6 h.
        public var retryNotBefore: Date?
        /// Without a receipt: the earliest cached expiry this device was armed with. Kept until a real
        /// install receipt is written, so profiles renewed by a refresh that then failed to install
        /// never move the due time or the retry later.
        public var floor: Date?
        public var last: AttemptResult?
    }

    public var devices: [String: Device] = [:]
    public init() {}
}

/// The ios-developer folder: the stored build, its stamp, settings.json, schedule.json, the receipts
/// and the run lock. AppShare.app, the CLI and scripts/stage-ipad-app.sh share it.
public struct StateStore {
    public let dir: URL

    public init(dir: URL) { self.dir = dir }

    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AppShare/ios-developer", isDirectory: true)
    }

    var settingsURL: URL { dir.appendingPathComponent("settings.json") }
    var scheduleURL: URL { dir.appendingPathComponent("schedule.json") }
    func receiptURL(_ udid: String) -> URL { dir.appendingPathComponent("receipt-\(udid.uppercased()).json") }
    public var runLock: PidLock { PidLock(dir.appendingPathComponent(".refresh.lock")) }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    func read<T: Decodable>(_ type: T.Type, _ url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? Self.decoder.decode(T.self, from: data)
    }

    func write<T: Encodable>(_ value: T, _ url: URL) throws {
        try Files.writeAtomically(try Self.encoder.encode(value), to: url)
    }

    public func settings() -> RefreshSettings { read(RefreshSettings.self, settingsURL) ?? RefreshSettings() }
    public func save(_ s: RefreshSettings) throws { try write(s, settingsURL) }
    public func schedule() -> ScheduleState { read(ScheduleState.self, scheduleURL) ?? ScheduleState() }
    public func save(_ s: ScheduleState) throws { try write(s, scheduleURL) }
    public func receipt(_ udid: String) -> InstallReceipt? {
        guard let r = read(InstallReceipt.self, receiptURL(udid)), r.udid == udid.uppercased() else { return nil }
        return r
    }
    public func save(_ r: InstallReceipt) throws { try write(r, receiptURL(r.udid)) }

    /// Short cross-process transaction for membership, receipts and schedule. Device commands and
    /// profile scans stay outside it so Remove can fence a running attempt.
    func withStateLock<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fd = open(dir.appendingPathComponent(".management.lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            if errno != EINTR { throw POSIXError(.EIO) }
        }
        return try body()
    }

    func removeArtifacts(_ udid: String) throws {
        let receipt = receiptURL(udid)
        if unlink(receipt.path) != 0 && errno != ENOENT { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var schedule = schedule()
        if schedule.devices.removeValue(forKey: udid) != nil { try save(schedule) }
    }

    /// Changes the schedule under the caller's lock.
    public func updateSchedule(_ udid: String, _ change: (inout ScheduleState.Device) -> Void) throws {
        var s = schedule()
        var d = s.devices[udid.uppercased()] ?? ScheduleState.Device()
        change(&d)
        s.devices[udid.uppercased()] = d
        try save(s)
    }
}
