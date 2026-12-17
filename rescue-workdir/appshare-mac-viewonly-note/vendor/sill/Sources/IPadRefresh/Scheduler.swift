import Foundation

/// When the automatic refresh runs (TwinDesk's _arm, _armed and _auto at de59e911, with its two
/// review fixes built in): pure, so the checks drive it with their own clock.
///
/// - Arming: the configured device's install receipt when there is one; otherwise the cached
///   profiles an install would use (every install check passed). Without a receipt the schedule
///   counts from the earliest cached expiry the device was armed with (the floor), so profiles a
///   refresh renewed but did not install never move the due time later. The floor goes on a new
///   receipt, another device, or the switch off.
/// - due = the expiry − 3 days. A failed attempt (automatic or Refresh now) holds the next automatic
///   one until its start + 6 h, persisted, so a relaunch does not retry sooner.
/// - One log line per device, source and schedule, from receipts too, and again after a restart.
public enum RefreshScheduler {
    public enum Source: String, Codable, Equatable, Sendable {
        case receipt = "install receipt"
        case cached = "cached profiles (no install receipt)"
    }

    public struct Arming: Equatable, Sendable {
        public var udid: String
        public var source: Source
        /// The expiry the schedule counts from (the receipt's, or the floor).
        public var expiry: Date
        public var due: Date
        public init(udid: String, source: Source, expiry: Date, due: Date) {
            self.udid = udid; self.source = source; self.expiry = expiry; self.due = due
        }
    }

    /// The arming for the configured device, and the floor to keep for it (nil: none kept).
    public static func arm(settings: RefreshSettings, receipt: InstallReceipt?, cachedExpiry: Date?, floor: Date?) -> (arming: Arming?, floor: Date?) {
        guard let udid = settings.device else { return (nil, nil) }
        return arm(udid: udid, on: settings.on, receipt: receipt, cachedExpiry: cachedExpiry, floor: floor)
    }

    public static func arm(udid: String, on: Bool, receipt: InstallReceipt?, cachedExpiry: Date?, floor: Date?) -> (arming: Arming?, floor: Date?) {
        guard on else { return (nil, nil) }
        if let receipt, receipt.udid == udid {
            return (Arming(udid: udid, source: .receipt, expiry: receipt.profileExpiry,
                           due: receipt.profileExpiry.addingTimeInterval(-IPadRefreshRules.renewBefore)), nil)
        }
        // No usable cached profile (an expired one, say): the floor keeps the device armed, so the
        // automatic run still comes due and renews.
        guard let cachedExpiry else {
            guard let floor else { return (nil, nil) }
            return (Arming(udid: udid, source: .cached, expiry: floor, due: floor.addingTimeInterval(-IPadRefreshRules.renewBefore)), floor)
        }
        let expiry = min(floor ?? cachedExpiry, cachedExpiry)
        return (Arming(udid: udid, source: .cached, expiry: expiry, due: expiry.addingTimeInterval(-IPadRefreshRules.renewBefore)), expiry)
    }

    /// When the scheduler next decides: the due time, or the retry time when that is later. Nil when
    /// nothing is armed or automatic refresh is off.
    public static func next(settings: RefreshSettings, arming: Arming?, retryNotBefore: Date?) -> Date? {
        guard settings.on, settings.auto, let arming else { return nil }
        guard let retry = retryNotBefore, retry > arming.due else { return arming.due }
        return retry
    }

    public static func isDue(settings: RefreshSettings, arming: Arming?, retryNotBefore: Date?, now: Date) -> Bool {
        guard let at = next(settings: settings, arming: arming, retryNotBefore: retryNotBefore) else { return false }
        return at <= now
    }

    /// The retry hold an attempt leaves: none only when it succeeded and its profile is not yet due
    /// again; otherwise its start + 6 h.
    public static func retryAfter(attemptStart: Date, succeeded: Bool, newExpiry: Date?, now: Date) -> Date? {
        if succeeded, let newExpiry, newExpiry.addingTimeInterval(-IPadRefreshRules.renewBefore) > now { return nil }
        return attemptStart.addingTimeInterval(IPadRefreshRules.retryAfter)
    }

    /// An automatic run installs only a profile newer than the one it was armed with; otherwise it
    /// counts as failed.
    public static func newer(_ chosen: Date, than armed: Date?) -> Bool {
        guard let armed else { return true }
        return chosen > armed
    }

    public static func armedLine(_ a: Arming, timeZone: TimeZone = .current) -> String {
        "[ipad-refresh] automatic refresh armed for \(a.udid) from \(a.source.rawValue): profiles until "
            + "\(IPadRefreshTime.iso(a.expiry, timeZone: timeZone)), due \(IPadRefreshTime.iso(a.due, timeZone: timeZone)) "
            + "(\(IPadRefreshRules.renewBeforeDays) days before), retry every \(IPadRefreshRules.retryAfterHours) h"
    }

    /// The armed line once per device, source and schedule in one process (so again after a restart).
    public struct LineLog: Sendable {
        var seen = Set<String>()
        public init() {}
        public mutating func line(for a: Arming, timeZone: TimeZone = .current) -> String? {
            seen.insert(armedKey(a)).inserted ? armedLine(a, timeZone: timeZone) : nil
        }
    }

    /// The key that decides whether the armed line is logged again (per device, source and schedule).
    public static func armedKey(_ a: Arming) -> String {
        "\(a.udid) \(a.source.rawValue) \(Int(a.expiry.timeIntervalSince1970)) \(Int(a.due.timeIntervalSince1970))"
    }
}
