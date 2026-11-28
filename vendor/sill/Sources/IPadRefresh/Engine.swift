import Foundation

/// The iPad refresh: the page's model, its controls, Refresh now and the automatic run. AppShare.app
/// (Settings › iPhone & iPad and its timer) and the repo-built CLI use this one engine, the same
/// state files and the same locks.
public final class RefreshEngine: @unchecked Sendable {
    public struct Environment {
        public var runner: CommandRunner
        public var pins: IPadRefreshPins
        public var store: StateStore
        public var renewal: ProfileRenewer.Paths
        public var scratch: URL
        public var now: () -> Date
        public var timeZone: TimeZone
        public var cancellation: Cancellation?
        public var log: (String) -> Void

        public init(runner: CommandRunner, pins: IPadRefreshPins = .appShare, store: StateStore, renewal: ProfileRenewer.Paths,
                    scratch: URL, now: @escaping () -> Date = Date.init, timeZone: TimeZone = .current,
                    cancellation: Cancellation? = nil, log: @escaping (String) -> Void) {
            self.runner = runner
            self.pins = pins
            self.store = store
            self.renewal = renewal
            self.scratch = scratch
            self.now = now
            self.timeZone = timeZone
            self.cancellation = cancellation
            self.log = log
        }

        /// The live paths: the real ios-developer folder (or `stateDir`), the real profile folders and
        /// Xcode's preferences, scratch under the temporary folder.
        public static func live(stateDir: URL? = nil, cancellation: Cancellation? = nil, log: @escaping (String) -> Void) -> Environment {
            let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("appshare-ipad-refresh", isDirectory: true)
            return Environment(runner: ProcessRunner(cancellation: cancellation), store: StateStore(dir: stateDir ?? StateStore.defaultDirectory),
                               renewal: .live(scratch: scratch), scratch: scratch, cancellation: cancellation, log: log)
        }
    }

    public let env: Environment
    private let lock = NSLock()
    private var running = false

    public init(_ env: Environment) { self.env = env }

    var pins: IPadRefreshPins { env.pins }
    var store: StateStore { env.store }
    func renewer() -> ProfileRenewer {
        ProfileRenewer(runner: env.runner, pins: pins, paths: env.renewal, now: env.now, cancellation: env.cancellation, log: env.log)
    }
    func devices() -> DeviceControl { DeviceControl(runner: env.runner, scratch: env.scratch, log: env.log) }

    func scratchDir(_ prefix: String) throws -> URL { try Files.makeTempDirectory(in: env.scratch, prefix: prefix) }

    /// Every readable profile, decoded (read only).
    func profiles() -> [ProfileFacts] {
        guard let dir = try? scratchDir("appshare-ipad-profiles-") else { return [] }
        defer { try? FileManager.default.removeItem(at: dir) }
        return ProfileReader(runner: env.runner, dirs: env.renewal.profileDirs).all(scratch: dir)
    }

    // MARK: Arming

    /// The arming for the configured device now, the floor it keeps, and the cached profile chosen.
    public func arming(settings: RefreshSettings? = nil, profiles known: [ProfileFacts]? = nil)
        -> (arming: RefreshScheduler.Arming?, floor: Date?, cached: ProfileFacts?) {
        let s = settings ?? store.settings()
        guard s.on, let udid = s.device else { return (nil, nil, nil) }
        let receipt = store.receipt(udid)
        let cached = ProfileSelection.choose(known ?? profiles(), udid: udid, pins: pins, now: env.now())
        let floor = store.schedule().devices[udid]?.floor
        let r = RefreshScheduler.arm(settings: s, receipt: receipt, cachedExpiry: cached?.expiration, floor: floor)
        return (r.arming, r.floor, cached)
    }

    /// Keeps the floor (best effort, under the run lock): set for the configured device without a
    /// receipt, cleared for every other device, on a receipt, and with the switch off.
    public func persistFloor(settings: RefreshSettings, floor: Date?) {
        var schedule = store.schedule()
        var changed = false
        for (udid, var d) in schedule.devices {
            let keep = settings.on && udid == settings.device ? floor : nil
            if d.floor != keep { d.floor = keep; schedule.devices[udid] = d; changed = true }
        }
        if let udid = settings.device, settings.on, let floor, schedule.devices[udid] == nil {
            schedule.devices[udid] = ScheduleState.Device(floor: floor)
            changed = true
        }
        guard changed, (try? store.runLock.acquire()) != nil else { return }
        defer { store.runLock.release() }
        // Read again under the lock: a run may have written since.
        var fresh = store.schedule()
        for (udid, var d) in fresh.devices {
            d.floor = settings.on && udid == settings.device ? floor : nil
            fresh.devices[udid] = d
        }
        if let udid = settings.device, settings.on, let floor, fresh.devices[udid] == nil {
            fresh.devices[udid] = ScheduleState.Device(floor: floor)
        }
        try? store.save(fresh)
    }

    // MARK: The page

    public func page(devices listed: [PairedDevice]? = nil, refreshing: Bool = false) -> PageModel {
        let tz = env.timeZone
        let s = store.settings()
        let all = profiles()
        let xcode = XcodeProbe(runner: env.runner, preferences: env.renewal.xcodePreferences).state(team: pins.team)
        let listing = (try? env.runner.run("/usr/bin/security", ["find-identity", "-v", "-p", "codesigning"], timeout: 30))?.out ?? ""
        var model = PageModel(xcode: xcode, identity: .init(sha1: pins.identity, team: pins.team, valid: Certificates.pinnedListed(listing, pins: pins)),
                              devices: listed?.map { .init(udid: $0.udid, name: $0.name, type: $0.type, developerMode: $0.developerMode) },
                              refreshing: refreshing || store.runLock.holder() != nil, backupPending: backupPending())
        if let udid = s.device {
            let named = listed?.first { $0.udid == udid }
            model.configured = .init(udid: udid, name: named?.name ?? s.deviceName ?? "iPad", type: named?.type ?? s.deviceType ?? "iPad",
                                     on: s.on, auto: s.auto)
        }
        switch IPAInventory.stored(in: store.dir) {
        case .success(let app):
            model.stored = .init(version: app.stamp.version, build: app.stamp.build, sha256: app.stamp.sha256,
                                 stored: app.stamp.stored.map { .init($0, timeZone: tz) },
                                 inputs: app.stamp.inputs, head: app.stamp.head)
        case .failure(let why):
            model.storedProblem = why.description
        }
        model.cachedProfiles = all.filter { ProfileSelection.isAppShares($0, pins: pins) }
            .sorted { $0.expiration > $1.expiration }
            .map { p in
                var why = ProfileSelection.judge(p, udid: s.device ?? "", pins: pins, now: env.now())
                if s.device == nil, why == .deviceMissing {
                    why = ProfileSelection.judge(p, udid: p.devices.first ?? "", pins: pins, now: env.now())
                }
                return .init(uuid: p.uuid, expiry: .init(p.expiration, timeZone: tz), devices: p.devices.count,
                             listsConfigured: s.device.map { p.devices.contains($0) }, problem: why?.rawValue)
            }
        if let udid = s.device {
            if let r = store.receipt(udid) {
                model.profile = .init(uuid: r.profileUUID, expiry: .init(r.profileExpiry, timeZone: tz), source: "install receipt")
            } else if let c = ProfileSelection.choose(all, udid: udid, pins: pins, now: env.now()) {
                model.profile = .init(uuid: c.uuid, expiry: .init(c.expiration, timeZone: tz), source: "cached Xcode profile")
            }
            let a = arming(settings: s, profiles: all)
            let device = store.schedule().devices[udid]
            if let armed = a.arming {
                model.armed = .init(source: armed.source.rawValue, profilesUntil: .init(armed.expiry, timeZone: tz), due: .init(armed.due, timeZone: tz))
            }
            if let retry = device?.retryNotBefore, retry > env.now() { model.retryNotBefore = .init(retry, timeZone: tz) }
            if let next = RefreshScheduler.next(settings: s, arming: a.arming, retryNotBefore: device?.retryNotBefore) {
                model.nextAutomatic = .init(next, timeZone: tz)
            }
            if let last = device?.last {
                model.last = .init(ok: last.ok, automatic: last.automatic, started: .init(last.started, timeZone: tz),
                                   finished: .init(last.finished, timeZone: tz), message: last.message, renewal: last.renewal,
                                   renewalMessage: last.renewalMessage, installURL: last.installURL)
            }
        }
        return model
    }

    func backupPending() -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: env.renewal.backupRoot.path)) ?? []
        return names.contains { $0.hasPrefix(ProfileRenewer.backupPrefix) }
    }

    // MARK: The controls

    public enum ConfigureError: Error, CustomStringConvertible {
        case notUDID
        public var description: String { "--device needs a hardware UDID (00008142-… or 40 hex digits)" }
    }

    /// What the page's controls write: the device (with its name and type when known), the switch,
    /// and Refresh automatically (on by default once the device is switched on). A different device
    /// or the switch off drops the floor.
    @discardableResult
    public func configure(device: String?, name: String? = nil, type: String? = nil, on: Bool?, auto: Bool?) throws -> RefreshSettings {
        var s = store.settings()
        if let device {
            let udid = device.uppercased()
            guard DeviceList.isUDID(udid) else { throw ConfigureError.notUDID }
            if udid != s.device {
                s.device = udid
                s.deviceName = name
                s.deviceType = type
                s.auto = true
                s.on = false
            } else {
                if let name { s.deviceName = name }
                if let type { s.deviceType = type }
            }
        }
        if let on {
            if on && !s.on && auto == nil { s.auto = true }
            s.on = on
        }
        if let auto { s.auto = auto }
        try store.save(s)
        env.log("[ipad-refresh] settings: device \(s.device ?? "none"), install and refresh \(s.on ? "on" : "off"), refresh automatically \(s.auto ? "on" : "off")")
        let a = arming(settings: s)
        persistFloor(settings: s, floor: a.floor)
        return s
    }

    // MARK: Attempts

    public static let noIPA = StoredAppError.missing.description
    public static let busyMessage = "A refresh is already running"

    /// At launch: puts back profiles an interrupted renewal moved aside (unless one is running).
    public func recoverInterruptedRenewal() { _ = renewer().recoverIfIdle() }

    /// Refresh now: always renews first, then signs and installs. Exactly one attempt.
    public func refreshNow(device: String? = nil) -> AttemptResult {
        attempt(device: device, automatic: false)
    }

    private struct ViewerUpdate {
        let build: Int
        let sha256: String
        let canInstall: () -> Bool
    }

    /// The viewer confirmed a particular staged build. Use its existing cached profile and
    /// replace only an older installed AppShare on the locally configured device.
    public func installUpdate(device: String, build: Int, sha256: String, canInstall: @escaping () -> Bool) -> AttemptResult {
        attempt(device: device, automatic: false, update: ViewerUpdate(build: build, sha256: sha256, canInstall: canInstall))
    }

    /// The scheduler's run, when it is due now; nil when it is not (or another run holds the lock).
    public func automaticIfDue() -> AttemptResult? {
        let s = store.settings()
        guard s.on, s.auto, let udid = s.device else { return nil }
        let a = arming(settings: s)
        persistFloor(settings: s, floor: a.floor)
        let retry = store.schedule().devices[udid]?.retryNotBefore
        guard RefreshScheduler.isDue(settings: s, arming: a.arming, retryNotBefore: retry, now: env.now()) else { return nil }
        return attempt(device: udid, automatic: true, armedExpiry: a.arming?.expiry)
    }

    struct Stop: Error, CustomStringConvertible {
        let message: String
        var description: String { message }
    }

    /// The stored build signed for the configured device into `dir` (empty or missing), exactly as an
    /// install signs it, with the cached profile an install would use; nothing renewed or installed.
    /// The CLI's `sign-copy`, the signing path's evidence.
    public func signCopy(into dir: URL) throws -> (app: URL, profileUUID: String, profileExpiry: Date) {
        let s = store.settings()
        guard let udid = s.device else { throw Stop(message: "No device chosen (configure --device UDID)") }
        let stored: StoredApp
        switch IPAInventory.stored(in: store.dir) {
        case .success(let app): stored = app
        case .failure(let why): throw Stop(message: why.description)
        }
        guard let profile = ProfileSelection.choose(profiles(), udid: udid, pins: pins, now: env.now()) else {
            throw Stop(message: "No valid cached profile for \(udid)")
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let found = try IPAInventory.unpack(stored, into: dir, runner: env.runner, pins: pins)
        try AppSigner(runner: env.runner, pins: pins).sign(app: found.app, profile: profile, work: dir)
        return (found.app, profile.uuid, profile.expiration)
    }

    private func attempt(device requested: String?, automatic: Bool, armedExpiry: Date? = nil,
                         update: ViewerUpdate? = nil) -> AttemptResult {
        let s = store.settings()
        let started = env.now()
        let udid = (requested ?? s.device ?? "").uppercased()
        func result(_ ok: Bool, _ message: String) -> AttemptResult {
            AttemptResult(udid: udid, automatic: automatic, started: started, finished: env.now(), ok: ok, message: message)
        }
        guard !udid.isEmpty, s.device == udid, s.on else {
            return result(false, "Choose this device and switch on Install and refresh AppShare from this Mac first")
        }
        lock.lock()
        if running { lock.unlock(); return result(false, Self.busyMessage) }
        running = true
        lock.unlock()
        defer { lock.lock(); running = false; lock.unlock() }
        do { try store.runLock.acquire() } catch { return result(false, Self.busyMessage) }
        defer { store.runLock.release() }

        let kind = update != nil ? "Update from the device" : automatic ? "automatic" : "Refresh now"
        env.log("[ipad-refresh] \(kind) attempt for \(udid) started")
        // The retry hold first, so an attempt that never finishes (a crash, a kill) counts as failed.
        if update == nil {
            try? store.updateSchedule(udid) { d in
                d.lastAttemptStart = started
                d.retryNotBefore = started.addingTimeInterval(IPadRefreshRules.retryAfter)
            }
        }
        // run() fills the result as it goes, so a failure still reports the renewal that ran.
        var outcome = result(false, "")
        do {
            try run(udid: udid, automatic: automatic, armedExpiry: armedExpiry, settings: s, update: update, out: &outcome)
        } catch let stop as Stop {
            outcome.message = stop.message
        } catch {
            outcome.message = "\(error)"
        }
        outcome.finished = env.now()
        let retry = RefreshScheduler.retryAfter(attemptStart: started, succeeded: outcome.ok, newExpiry: outcome.profileExpiry, now: env.now())
        try? store.updateSchedule(udid) { d in
            if update == nil { d.retryNotBefore = retry }
            d.last = outcome
            if outcome.ok { d.floor = nil }
        }
        let renewal = outcome.renewal.map { "; renewal \($0)\(outcome.renewalMessage.map { $0.isEmpty ? "" : " (\($0))" } ?? "")" } ?? ""
        env.log("[ipad-refresh] \(kind) attempt for \(udid) \(outcome.ok ? "succeeded" : "failed"): \(outcome.message)\(renewal)"
                + (retry.map { "; next automatic attempt no sooner than \(IPadRefreshTime.iso($0, timeZone: env.timeZone))" } ?? ""))
        return outcome
    }

    private func run(udid: String, automatic: Bool, armedExpiry: Date?, settings s: RefreshSettings,
                     update: ViewerUpdate?, out: inout AttemptResult) throws {
        let type = s.deviceType ?? "iPad"
        guard case .success(let stored) = IPAInventory.stored(in: store.dir) else {
            if case .failure(let why) = IPAInventory.stored(in: store.dir) { throw Stop(message: why.description) }
            throw Stop(message: Self.noIPA)
        }
        if let update {
            guard update.canInstall() else { throw DeviceControl.Failure.cancelled }
            guard stored.stamp.sha256 == update.sha256, Int(stored.stamp.build) == update.build else {
                throw Stop(message: "The staged AppShare build changed. Check for an update again.")
            }
        }
        let control = devices()
        // The configured device listed, exactly, with Developer Mode on, before anything renews: an
        // absent iPad never costs a renewal (which makes a new profile and deletes the old ones).
        let listed: PairedDevice
        do { listed = try control.target(udid, type: type) } catch { throw Stop(message: "\(error)") }
        // An automatic run also needs AppShare already on it: it never adds the app where the user
        // removed it.
        if automatic || update != nil {
            let apps: (exact: Int, suffixed: [String], url: String?, build: Int?)
            do { apps = try control.apps(listed, bundleID: pins.bundleID) } catch { throw Stop(message: "\(error)") }
            if let update {
                guard apps.exact == 1, apps.suffixed.isEmpty, let installed = apps.build,
                      installed > 0, installed < update.build else {
                    throw Stop(message: "The configured device does not have an older AppShare build to update.")
                }
            }
            guard apps.exact >= 1 else {
                throw Stop(message: "AppShare is not on the \(listed.type); an automatic refresh never adds it. Use Refresh now")
            }
        }
        let work = try scratchDir("appshare-ipad-sign-")
        defer { try? FileManager.default.removeItem(at: work) }

        // Renew: Refresh now always; an automatic run because less than 3 days remain.
        var chosen = ProfileSelection.choose(profiles(), udid: udid, pins: pins, now: env.now())
        let renew = update == nil && (!automatic || (chosen.map {
            $0.expiration.timeIntervalSince(env.now()) < IPadRefreshRules.renewBefore
        } ?? true))
        if renew {
            let r = renewer().renew(udid: udid)
            out.renewal = r.state.rawValue
            out.renewalMessage = r.message
            try env.cancellation?.check()
            chosen = ProfileSelection.choose(profiles(), udid: udid, pins: pins, now: env.now())
        }
        // A failed renewal never blocks an install with a still-valid cached profile.
        guard let profile = chosen else {
            throw Stop(message: out.renewalMessage.flatMap { $0.isEmpty ? nil : $0 + "; no valid cached profile for this device either" }
                       ?? "No valid profile for this device; Refresh now with Xcode signed in")
        }
        if automatic {
            let basis = store.receipt(udid)?.profileExpiry ?? armedExpiry
            guard RefreshScheduler.newer(profile.expiration, than: basis) else {
                throw Stop(message: "No profile newer than the one armed (until \(IPadRefreshTime.iso(basis ?? profile.expiration, timeZone: env.timeZone)))")
            }
        }
        let unpacked = work.appendingPathComponent("ipa", isDirectory: true)
        try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
        var source = stored
        if update != nil {
            // The stager can replace the public path at any moment. Hash and unpack the same
            // private copy once it is inside this attempt’s working directory.
            let snapshot = work.appendingPathComponent("update.ipa")
            try FileManager.default.copyItem(at: stored.ipa, to: snapshot)
            let values = try snapshot.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw Stop(message: "The staged AppShare update is not a regular IPA file.")
            }
            source.ipa = snapshot
        }
        let found: (app: URL, version: String, build: String)
        do { found = try IPAInventory.unpack(source, into: unpacked, runner: env.runner, pins: pins) } catch { throw Stop(message: "\(error)") }
        if let update, Int(found.build) != update.build {
            throw Stop(message: "The AppShare build inside the IPA does not match the approved update.")
        }
        do { try AppSigner(runner: env.runner, pins: pins).sign(app: found.app, profile: profile, work: work) } catch { throw Stop(message: "\(error)") }
        try env.cancellation?.check()

        // Again right before installing: the renewal and the signing take a while.
        let device: PairedDevice
        do { device = try control.target(udid, type: type) } catch { throw Stop(message: "\(error)") }
        let url: String?
        do {
            url = try control.install(found.app, on: device, bundleID: pins.bundleID) {
                guard let update else { return true }
                // Recheck the real installed build before each attempt, including CoreDevice retries.
                guard let apps = try? control.apps(device, bundleID: self.pins.bundleID),
                      apps.exact == 1, apps.suffixed.isEmpty, let installed = apps.build,
                      installed > 0, installed < update.build else { return false }
                let configured = self.store.settings()
                return configured.on && configured.device == udid && update.canInstall()
            }
        } catch { throw Stop(message: "\(error)") }
        // Preserve the local refresh receipt timing. A viewer update records a receipt only
        // after inventory confirms the actual replacement build.
        let receipt = InstallReceipt(udid: udid, bundleID: pins.bundleID, profileUUID: profile.uuid, profileExpiry: profile.expiration,
                                     installed: env.now(), identity: pins.identity, team: pins.team, ipaSHA256: stored.stamp.sha256,
                                     installURL: url, version: found.version, build: found.build)
        if update == nil { try store.save(receipt) }
        out.profileUUID = profile.uuid
        out.profileExpiry = profile.expiration
        let apps: (exact: Int, suffixed: [String], url: String?, build: Int?)
        do { apps = try control.apps(device, bundleID: pins.bundleID) } catch { throw Stop(message: "Installed, but \(error)") }
        guard apps.exact == 1, apps.suffixed.isEmpty else {
            throw Stop(message: "Installed, but the \(device.type) lists \(apps.exact) \(pins.bundleID) and \(apps.suffixed.count) suffixed bundle ID(s)")
        }
        if let update, apps.build != update.build {
            throw Stop(message: "The device did not report the expected AppShare build after installation.")
        }
        if update != nil { try store.save(receipt) }
        let installURL = apps.url ?? url
        out.ok = true
        out.installURL = installURL
        let renewed = out.renewal == RenewalOutcome.State.renewed.rawValue
        out.message = "Installed AppShare \(found.version) (\(found.build)) with profile \(profile.uuid) until "
            + "\(IPadRefreshTime.iso(profile.expiration, timeZone: env.timeZone))\(renewed || out.renewal == nil ? "" : " (cached profile; not renewed)")"
            + "; install URL \(installURL ?? "unknown")"
    }
}
