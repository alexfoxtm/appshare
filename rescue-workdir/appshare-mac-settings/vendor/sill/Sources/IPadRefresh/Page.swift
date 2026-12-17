import Foundation

/// Settings › iOS Installation's whole state, and `status`'s JSON: one model, so the page, the log's
/// "page:" line and the CLI say the same thing.
public struct PageModel: Codable, Equatable, Sendable {
    public struct Moment: Codable, Equatable, Sendable {
        /// ISO 8601 with the local offset.
        public var iso: String
        /// "2026-12-03 06:08:54 EST", for people.
        public var local: String

        public init(_ date: Date, timeZone: TimeZone) {
            iso = IPadRefreshTime.iso(date, timeZone: timeZone)
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = timeZone
            f.dateFormat = "yyyy-MM-dd HH:mm:ss zzz"
            local = f.string(from: date)
        }
    }

    public struct Device: Codable, Equatable, Sendable {
        public var udid: String
        public var name: String
        public var type: String
        public var developerMode: Bool?
        public var connection: PairedDevice.Connection = .unknown
        public var transport: PairedDevice.Transport = .unknown
        public var ddiServicesAvailable: Bool?
        public init(udid: String, name: String, type: String, developerMode: Bool?,
                    connection: PairedDevice.Connection = .unknown, transport: PairedDevice.Transport = .unknown,
                    ddiServicesAvailable: Bool? = nil) {
            self.udid = udid; self.name = name; self.type = type; self.developerMode = developerMode
            self.connection = connection; self.transport = transport; self.ddiServicesAvailable = ddiServicesAvailable
        }
    }

    public struct Configured: Codable, Equatable, Sendable {
        public var udid: String
        public var name: String
        public var type: String
        public var on: Bool
        public var auto: Bool
        public init(udid: String, name: String, type: String, on: Bool, auto: Bool) {
            self.udid = udid; self.name = name; self.type = type; self.on = on; self.auto = auto
        }
    }

    public struct Stored: Codable, Equatable, Sendable {
        public var version: String
        public var build: String
        public var sha256: String
        public var shortSHA: String
        public var stored: Moment?
        public var inputs: String
        public var head: String
        public init(version: String, build: String, sha256: String, stored: Moment?, inputs: String = "", head: String = "") {
            self.version = version; self.build = build; self.sha256 = sha256; shortSHA = String(sha256.prefix(8))
            self.stored = stored; self.inputs = inputs; self.head = head
        }
    }

    public struct Profile: Codable, Equatable, Sendable {
        public var uuid: String
        public var expiry: Moment
        /// "install receipt" or "cached Xcode profile".
        public var source: String
        public init(uuid: String, expiry: Moment, source: String) {
            self.uuid = uuid; self.expiry = expiry; self.source = source
        }
    }

    /// One of AppShare's cached profiles (exact app ID), judged for the configured device, or for
    /// every check but the device's when none is chosen.
    public struct CachedProfile: Codable, Equatable, Sendable {
        public var uuid: String
        public var expiry: Moment
        public var devices: Int
        public var listsConfigured: Bool?
        /// Why an install would not use it (ProfileSelection.Rejection); nil when it would.
        public var problem: String?
    }

    public struct Armed: Codable, Equatable, Sendable {
        public var source: String
        public var profilesUntil: Moment
        public var due: Moment
        public init(source: String, profilesUntil: Moment, due: Moment) {
            self.source = source; self.profilesUntil = profilesUntil; self.due = due
        }
    }

    public struct Identity: Codable, Equatable, Sendable {
        public var sha1: String
        public var team: String
        public var valid: Bool
        public init(sha1: String, team: String, valid: Bool) { self.sha1 = sha1; self.team = team; self.valid = valid }
    }

    public struct Rules: Codable, Equatable, Sendable {
        public var renewWhenLessThanDays = IPadRefreshRules.renewBeforeDays
        public var retryAfterFailureHours = IPadRefreshRules.retryAfterHours
        public init() {}
    }

    public struct Last: Codable, Equatable, Sendable {
        public var ok: Bool
        public var automatic: Bool
        public var started: Moment
        public var finished: Moment
        public var message: String
        public var renewal: String?
        public var renewalMessage: String?
        public var installURL: String?
        public init(ok: Bool, automatic: Bool, started: Moment, finished: Moment, message: String,
                    renewal: String? = nil, renewalMessage: String? = nil, installURL: String? = nil) {
            self.ok = ok; self.automatic = automatic; self.started = started; self.finished = finished; self.message = message
            self.renewal = renewal; self.renewalMessage = renewalMessage; self.installURL = installURL
        }
    }

    public struct InstalledApp: Codable, Equatable, Sendable {
        public var installed: Bool
        public var version: String?
        public var build: String?
        public var checkedAt: Moment
        public var source: String
        public init(installed: Bool, version: String?, build: String?, checkedAt: Moment, source: String) {
            self.installed = installed; self.version = version; self.build = build; self.checkedAt = checkedAt; self.source = source
        }
    }

    public struct ManagedRow: Codable, Equatable, Sendable {
        public var device: Device
        public var enrollment: UUID?
        public var installed: InstalledApp?
        public var deviceApp: InstalledApp? { installed?.source == "device" ? installed : nil }
        public var lastMacInstallTime: Moment? { installed?.source == "last install" ? installed?.checkedAt : nil }
        public var profile: Profile?
        /// Expiry of the complete cached signing set for the staged build.
        public var stagedProfileExpiry: Moment?
        public var newerCachedProfileExpiry: Moment?
        public var armed: Armed?
        public var retryNotBefore: Moment?
        public var nextAutomatic: Moment?
        public var last: Last?
        public init(device: Device, enrollment: UUID? = nil) { self.device = device; self.enrollment = enrollment }

        /// A Settings snapshot may outlive its cached signing profiles.
        public func canOfferStagedUpdate(at now: Date) -> Bool {
            guard let stagedProfileExpiry, let expiry = IPadRefreshTime.parse(stagedProfileExpiry.iso) else { return false }
            return expiry > now
        }
    }
    public var managedDevices: [ManagedRow] = []
    public var on = false
    public var auto = true
    public var lastScannedAt: Moment?

    /// Keep legacy status fields on the first device even when a different target is due earlier.
    public mutating func mirrorFirstDevice() {
        let first = managedDevices.first
        configured = first.map { .init(udid: $0.device.udid, name: $0.device.name, type: $0.device.type, on: on, auto: auto) }
        profile = first?.profile; armed = first?.armed; retryNotBefore = first?.retryNotBefore
        nextAutomatic = first?.nextAutomatic; last = first?.last
    }

    public var xcode: XcodeState
    public var identity: Identity
    /// Nil when no scan was made (the page scans when it opens or on request; `status --scan`).
    public var devices: [Device]?
    public var configured: Configured?
    public var stored: Stored?
    /// Why there is no usable stored build ("No stored iPad build yet; deploy AppShare to store one").
    public var storedProblem: String?
    public var profile: Profile?
    public var cachedProfiles: [CachedProfile] = []
    public var armed: Armed?
    public var retryNotBefore: Moment?
    public var nextAutomatic: Moment?
    public var last: Last?
    public var refreshing: Bool
    public var rules = Rules()
    /// Profiles an interrupted renewal moved aside, not yet restored.
    public var backupPending: Bool

    public init(xcode: XcodeState, identity: Identity, devices: [Device]? = nil, configured: Configured? = nil,
                stored: Stored? = nil, storedProblem: String? = nil, profile: Profile? = nil, armed: Armed? = nil,
                retryNotBefore: Moment? = nil, nextAutomatic: Moment? = nil, last: Last? = nil, refreshing: Bool = false,
                backupPending: Bool = false) {
        self.xcode = xcode; self.identity = identity; self.devices = devices; self.configured = configured
        self.stored = stored; self.storedProblem = storedProblem; self.profile = profile; self.armed = armed
        self.retryNotBefore = retryNotBefore; self.nextAutomatic = nextAutomatic; self.last = last
        self.refreshing = refreshing; self.backupPending = backupPending
    }

    /// The log's line, logged whenever it changes.
    public var logLine: String {
        let device = configured.map { "\($0.name) \($0.udid)\($0.on ? "" : " (off)")" } ?? "no device chosen"
        let app = stored.map { "\($0.version) (\($0.build)) \($0.shortSHA)" } ?? "none"
        let prof = profile.map { "\($0.expiry.iso) (\($0.source))" } ?? "none"
        let due = nextAutomatic?.iso ?? "none"
        return "[ipad-refresh] page: \(device), stored \(app), profile until \(prof), next due \(due), xcode \(xcode.rawValue)"
            + (refreshing ? ", refreshing" : "")
    }

    public func json() -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: (try? e.encode(self)) ?? Data("{}".utf8), as: UTF8.self)
    }
}
