import Foundation

/// Settings › iPhone & iPad's whole state, and `status`'s JSON: one model, so the page, the log's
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
    }

    public struct Configured: Codable, Equatable, Sendable {
        public var udid: String
        public var name: String
        public var type: String
        public var on: Bool
        public var auto: Bool
    }

    public struct Stored: Codable, Equatable, Sendable {
        public var version: String
        public var build: String
        public var sha256: String
        public var shortSHA: String
        public var stored: Moment?
        public var inputs: String
        public var head: String
    }

    public struct Profile: Codable, Equatable, Sendable {
        public var uuid: String
        public var expiry: Moment
        /// "install receipt" or "cached Xcode profile".
        public var source: String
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
    }

    public struct Identity: Codable, Equatable, Sendable {
        public var sha1: String
        public var team: String
        public var valid: Bool
    }

    public struct Rules: Codable, Equatable, Sendable {
        public var renewWhenLessThanDays = IPadRefreshRules.renewBeforeDays
        public var retryAfterFailureHours = IPadRefreshRules.retryAfterHours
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
