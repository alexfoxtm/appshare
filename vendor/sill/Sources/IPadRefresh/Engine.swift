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
        ProfileRenewer(runner: env.runner, pins: pins, paths: env.renewal, now: env.now, cancellation: env.cancellation,
                       store: store, log: env.log)
    }
    func devices() -> DeviceControl { DeviceControl(runner: env.runner, scratch: env.scratch, log: env.log) }

    func scratchDir(_ prefix: String) throws -> URL { try Files.makeTempDirectory(in: env.scratch, prefix: prefix) }

    /// Every readable profile, decoded (read only).
    func profiles() -> [ProfileFacts] {
        guard let dir = try? scratchDir("appshare-ipad-profiles-") else { return [] }
        defer { try? FileManager.default.removeItem(at: dir) }
        return ProfileReader(runner: env.runner, dirs: env.renewal.profileDirs).all(scratch: dir)
    }

    private var stagedIncludesShare: Bool {
        guard case .success(let stored) = IPAInventory.stored(in: store.dir) else { return false }
        return stored.stamp.hasShareExtension == true
    }

    private func cachedProfiles(_ known: [ProfileFacts], udid: String, includesShare: Bool) -> InstallProfiles? {
        ProfileSelection.installSet(known, udid: udid, pins: pins, now: env.now(), includesShare: includesShare)
    }

    // MARK: Arming

    public func arming(settings: RefreshSettings? = nil, profiles known: [ProfileFacts]? = nil)
        -> (arming: RefreshScheduler.Arming?, floor: Date?, cached: ProfileFacts?) {
        let settings = settings ?? store.settings()
        guard let udid = settings.device else { return (nil, nil, nil) }
        let cached = cachedProfiles(known ?? profiles(), udid: udid, includesShare: stagedIncludesShare)?.limiting
        let a = RefreshScheduler.arm(udid: udid, on: settings.on, receipt: store.receipt(udid),
                                     cachedExpiry: cached?.expiration, floor: store.schedule().devices[udid]?.floor)
        return (a.arming, a.floor, cached)
    }

    /// Keep independent cached-expiry floors, also when profiles change outside the app.
    private func persistFloors(settings previously: RefreshSettings, known: [ProfileFacts]) {
        let includesShare = stagedIncludesShare
        try? store.withStateLock {
            let settings = try store.settingsForUpdate()
            guard previously == settings else { return }
            var schedule = try store.scheduleForUpdate()
            let before = schedule
            for member in settings.devices {
                let udid = member.udid
                let cached = cachedProfiles(known, udid: udid, includesShare: includesShare)?.limiting
                var entry = schedule.devices[udid] ?? .init()
                let a = RefreshScheduler.arm(udid: udid, on: settings.on, receipt: store.receipt(udid),
                                             cachedExpiry: cached?.expiration, floor: entry.floor)
                if entry.floor != a.floor { entry.floor = a.floor; schedule.devices[udid] = entry }
            }
            if schedule != before { try store.save(schedule) }
        }
    }

    // MARK: The page

    public func page(devices listed: [PairedDevice]? = nil, refreshing: Bool = false,
                     inventory: [String: Inventory] = [:], scannedAt: Date? = nil, maintainSchedule: Bool = false) -> PageModel {
        let tz = env.timeZone
        let s = store.settings()
        let all = profiles()
        if maintainSchedule { persistFloors(settings: s, known: all) }
        let xcode = XcodeProbe(runner: env.runner, preferences: env.renewal.xcodePreferences).state(team: pins.team)
        let listing = (try? env.runner.run("/usr/bin/security", ["find-identity", "-v", "-p", "codesigning"], timeout: 30))?.out ?? ""
        var model = PageModel(xcode: xcode, identity: .init(sha1: pins.identity, team: pins.team, valid: Certificates.pinnedListed(listing, pins: pins)),
                              devices: listed?.map { .init(udid: $0.udid, name: $0.name, type: $0.type, developerMode: $0.developerMode,
                                                           connection: $0.connection, transport: $0.transport, ddiServicesAvailable: $0.ddiServicesAvailable) },
                              refreshing: refreshing || store.runLock.holder() != nil, backupPending: backupPending())
        model.on = s.on
        model.auto = s.auto
        model.lastScannedAt = scannedAt.map { .init($0, timeZone: tz) }
        var includesShare = false
        switch IPAInventory.stored(in: store.dir) {
        case .success(let app):
            includesShare = app.stamp.hasShareExtension == true
            model.stored = .init(version: app.stamp.version, build: app.stamp.build, sha256: app.stamp.sha256,
                                 stored: app.stamp.stored.map { .init($0, timeZone: tz) },
                                 inputs: app.stamp.inputs, head: app.stamp.head)
        case .failure(let why):
            model.storedProblem = why.description
        }
        model.cachedProfiles = all.filter {
            ProfileSelection.isAppShares($0, pins: pins) || ProfileSelection.isAppShares($0, pins: pins, component: .shareExtension)
        }
            .sorted { $0.expiration > $1.expiration }
            .map { p in
                let component: ProfileComponent = ProfileSelection.isAppShares(p, pins: pins) ? .app : .shareExtension
                var why = ProfileSelection.judge(p, udid: s.device ?? "", pins: pins, now: env.now(),
                                                 component: component, includesShare: includesShare)
                if s.device == nil, why == .deviceMissing {
                    why = ProfileSelection.judge(p, udid: p.devices.first ?? "", pins: pins, now: env.now(),
                                                 component: component, includesShare: includesShare)
                }
                return .init(uuid: p.uuid, expiry: .init(p.expiration, timeZone: tz), devices: p.devices.count,
                             listsConfigured: s.device.map { p.devices.contains($0) }, problem: why?.rawValue)
            }
        let schedule = store.schedule()
        for member in s.devices {
            let udid = member.udid
            let device = model.devices?.first { $0.udid == udid } ??
                .init(udid: udid, name: member.name, type: member.type, developerMode: nil, connection: listed == nil ? .unknown : .unavailable)
            var row = PageModel.ManagedRow(device: device, enrollment: member.enrollment)
            let receipt = store.receipt(udid)
            let cached = cachedProfiles(all, udid: udid, includesShare: includesShare)?.limiting
            if model.stored != nil {
                row.stagedProfileExpiry = cached.map { .init($0.expiration, timeZone: tz) }
            }
            if let r = receipt {
                row.profile = .init(uuid: r.profileUUID, expiry: .init(r.profileExpiry, timeZone: tz), source: "install receipt")
                row.installed = .init(installed: true, version: r.version, build: r.build, checkedAt: .init(r.installed, timeZone: tz), source: "last install")
                if let cached, cached.expiration > r.profileExpiry { row.newerCachedProfileExpiry = .init(cached.expiration, timeZone: tz) }
            } else if let cached {
                row.profile = .init(uuid: cached.uuid, expiry: .init(cached.expiration, timeZone: tz), source: "cached Xcode profile")
            }
            if device.connection == .connected, device.developerMode == true, let probe = inventory[udid],
               probe.member.matches(member), probe.at >= (receipt?.installed ?? .distantPast) {
                row.installed = probe.app
            }
            let state = schedule.devices[udid]
            let a = RefreshScheduler.arm(udid: udid, on: s.on, receipt: receipt, cachedExpiry: cached?.expiration, floor: state?.floor)
            if let armed = a.arming {
                row.armed = .init(source: armed.source.rawValue, profilesUntil: .init(armed.expiry, timeZone: tz), due: .init(armed.due, timeZone: tz))
            }
            if let retry = state?.retryNotBefore, retry > env.now() { row.retryNotBefore = .init(retry, timeZone: tz) }
            if let next = RefreshScheduler.next(settings: s, arming: a.arming, retryNotBefore: state?.retryNotBefore) {
                row.nextAutomatic = .init(next, timeZone: tz)
            }
            if let last = state?.last {
                row.last = .init(ok: last.ok, automatic: last.automatic, started: .init(last.started, timeZone: tz),
                                 finished: .init(last.finished, timeZone: tz), message: last.message, renewal: last.renewal,
                                 renewalMessage: last.renewalMessage, installURL: last.installURL)
            }
            model.managedDevices.append(row)
        }
        model.mirrorFirstDevice()
        return model
    }

    public struct Inventory: Sendable {
        public let member: ManagedDevice
        public let at: Date
        public let app: PageModel.InstalledApp
    }

    public func probe(_ device: PairedDevice, member: ManagedDevice) -> Inventory? {
        guard device.udid == member.udid, device.connection == .connected, device.developerMode == true,
              let apps = try? devices().apps(device, bundleID: pins.bundleID, seconds: 8), apps.exact <= 1 else { return nil }
        let now = env.now()
        return Inventory(member: member, at: now, app: .init(installed: apps.exact == 1, version: apps.version,
                         build: apps.build.map(String.init), checkedAt: .init(now, timeZone: env.timeZone), source: "device"))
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

    @discardableResult
    public func configure(device: String?, name: String? = nil, type: String? = nil, on: Bool?, auto: Bool?) throws -> RefreshSettings {
        let settings = try store.withStateLock {
            var s = try store.settingsForUpdate()
            _ = try store.scheduleForUpdate()
            if let device {
                let udid = device.uppercased()
                guard DeviceList.isUDID(udid) else { throw ConfigureError.notUDID }
                if let pending = s.pendingRemovals.first(where: { $0.udid == udid }) {
                    try store.finishRemoval(pending, bundleID: pins.bundleID, settings: &s)
                }
                if let i = s.devices.firstIndex(where: { $0.udid == udid }) {
                    if let name { s.devices[i].name = String(name.prefix(80)) }
                    if let type { s.devices[i].type = type }
                } else {
                    s.devices.append(.init(udid: udid, name: String((name ?? type ?? "iPad").prefix(80)), type: type ?? "iPad", enrollment: UUID()))
                }
            }
            if let on {
                if on && !s.on && auto == nil { s.auto = true }
                s.on = on
            }
            if let auto { s.auto = auto }
            try store.save(s)
            return s
        }
        persistFloors(settings: settings, known: settings.on ? profiles() : [])
        return settings
    }

    /// Callback runs inside the short membership transaction, before any refresh records are erased.
    public func remove(_ member: ManagedDevice, revoke: () throws -> Void = {}) throws {
        try store.withStateLock {
            var s = try store.settingsForUpdate()
            if member.matches(s.member(member.udid)) {
                _ = try store.scheduleForUpdate()
                try store.validateReceipt(member.udid, bundleID: pins.bundleID)
                try revoke()
                s.devices.removeAll { $0.udid == member.udid }
                s.pendingRemovals.append(member)
                try store.save(s)
            } else if !s.pendingRemovals.contains(where: { member.matches($0) }) || s.member(member.udid) != nil {
                throw Stop(message: "Device membership changed. Review the device again.")
            }
            try store.finishRemoval(member, bundleID: pins.bundleID, settings: &s)
        }
    }

    // MARK: Attempts

    public static let noIPA = StoredAppError.missing.description
    public static let busyMessage = "A refresh is already running"

    /// At launch: puts back profiles an interrupted renewal moved aside (unless one is running).
    public func recoverInterruptedRenewal() {
        _ = renewer().recoverIfIdle()
        for pending in store.settings().pendingRemovals {
            do {
                try store.withStateLock {
                    var settings = try store.settingsForUpdate()
                    try store.finishRemoval(pending, bundleID: pins.bundleID, settings: &settings)
                }
            } catch { env.log("[ipad-refresh] Pending removal could not finish: \(error)") }
        }
    }

    /// Refresh now: always renews first, then signs and installs. Exactly one attempt.
    public func refreshNow(device: String? = nil) -> AttemptResult {
        let s = store.settings()
        let udid = device ?? (s.devices.count == 1 ? s.device : nil)
        guard let udid, let member = s.member(udid) else {
            return refused(device ?? "", s.devices.count > 1 && device == nil ? "Specify --device UDID or --all" : "Choose this device and switch on Install and refresh AppShare from this Mac first")
        }
        return attempt(member: member, automatic: false)
    }

    private func refused(_ udid: String, _ message: String) -> AttemptResult {
        .init(udid: udid, automatic: false, started: env.now(), finished: env.now(), ok: false, message: message)
    }

    public struct BatchResult: Codable, Sendable {
        public var results: [AttemptResult] = []
        public var ok: Bool { !results.isEmpty && results.allSatisfy(\.ok) }
    }

    /// Captures membership generations, so removing and re-adding a queued UDID cannot grant an
    /// old batch permission to install it. Reuse the complete set actually renewed by this batch.
    public func refreshAll(_ targets: [ManagedDevice]? = nil, automatic: Bool = false,
                           progress: (ManagedDevice, [ManagedDevice]) -> Void = { _, _ in }) -> BatchResult {
        let targets = targets ?? store.settings().devices
        var batch = BatchResult()
        var renewedUUIDs: [String]?
        for (i, member) in targets.enumerated() {
            guard env.cancellation?.isCancelled != true else { break }
            guard member.matches(store.settings().member(member.udid)) else { continue }
            progress(member, Array(targets.dropFirst(i + 1)))
            let result = attempt(member: member, automatic: automatic, reusedUUIDs: renewedUUIDs)
            if automatic && result.message == Self.noLongerDue { continue }
            batch.results.append(result)
            if result.message == Self.busyMessage { break }
            if result.renewal == RenewalOutcome.State.renewed.rawValue { renewedUUIDs = result.renewedProfileUUIDs }
        }
        return batch
    }

    private struct ViewerUpdate {
        let build: Int
        let sha256: String
        let canInstall: () -> Bool
    }

    /// The viewer confirmed a particular staged build. Use its existing cached profile and
    /// replace only an older installed AppShare on the locally configured device.
    public func installUpdate(device: String, build: Int, sha256: String, canInstall: @escaping () -> Bool) -> AttemptResult {
        guard let member = store.settings().member(device) else { return refused(device, "This device is no longer managed.") }
        return installUpdate(member: member, build: build, sha256: sha256, canInstall: canInstall)
    }

    public func installUpdate(member: ManagedDevice, build: Int, sha256: String, canInstall: @escaping () -> Bool) -> AttemptResult {
        attempt(member: member, automatic: false, update: ViewerUpdate(build: build, sha256: sha256, canInstall: canInstall))
    }

    private static let noLongerDue = "No automatic refresh due"
    public func automaticIfDue() -> AttemptResult? {
        refreshAll(automatic: true).results.first
    }

    struct Stop: Error, CustomStringConvertible {
        let message: String
        var description: String { message }
    }

    /// The stored build signed for the configured device into `dir` (empty or missing), exactly as an
    /// install signs it, with the cached profile an install would use; nothing renewed or installed.
    /// The CLI's `sign-copy`, the signing path's evidence.
    public func signCopy(device: String? = nil, into dir: URL) throws -> (app: URL, profiles: InstallProfiles) {
        let s = store.settings()
        guard let target = device ?? (s.devices.count == 1 ? s.device : nil), let udid = s.member(target)?.udid else {
            throw Stop(message: "Choose a managed device with --device UDID")
        }
        let stored: StoredApp
        switch IPAInventory.stored(in: store.dir) {
        case .success(let app): stored = app
        case .failure(let why): throw Stop(message: why.description)
        }
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        guard try fm.contentsOfDirectory(atPath: dir.path).isEmpty else {
            throw Stop(message: "Choose an empty directory for the signed copy")
        }
        // Publish a payload only after both signatures are verified.
        let work = try Files.makeTempDirectory(in: dir, prefix: ".sign-copy-")
        defer { try? fm.removeItem(at: work) }
        let unpacked = work.appendingPathComponent("ipa", isDirectory: true)
        try fm.createDirectory(at: unpacked, withIntermediateDirectories: true)
        let found = try IPAInventory.unpack(stored, into: unpacked, runner: env.runner, pins: pins)
        guard let chosen = cachedProfiles(profiles(), udid: udid, includesShare: found.shareExtension != nil) else {
            throw Stop(message: "No valid cached profile for \(udid)")
        }
        try AppSigner(runner: env.runner, pins: pins).sign(found, profiles: chosen, udid: udid, now: env.now(), work: work)
        guard chosen.limiting.expiration > env.now() else { throw AppSigner.Failure.profileNotAllowed }
        let payload = dir.appendingPathComponent("Payload", isDirectory: true)
        try Files.renameExclusive(unpacked.appendingPathComponent("Payload"), payload)
        return (payload.appendingPathComponent(found.app.lastPathComponent), chosen)
    }

    private func attempt(member: ManagedDevice, automatic: Bool, reusedUUIDs: [String]? = nil, update: ViewerUpdate? = nil) -> AttemptResult {
        let udid = member.udid
        let started = env.now()
        func result(_ ok: Bool, _ message: String) -> AttemptResult {
            AttemptResult(udid: udid, automatic: automatic, started: started, finished: env.now(), ok: ok, message: message)
        }
        lock.lock()
        if running { lock.unlock(); return result(false, Self.busyMessage) }
        running = true
        lock.unlock()
        defer { lock.lock(); running = false; lock.unlock() }
        do { try store.runLock.acquire() } catch { return result(false, Self.busyMessage) }
        defer { store.runLock.release() }

        func allowed() -> Bool {
            let s = store.settings()
            return s.on && (!automatic || s.auto) && member.matches(s.member(udid)) && env.cancellation?.isCancelled != true
        }
        guard allowed() else {
            return result(false, automatic ? Self.noLongerDue : "Choose this device and switch on Install and refresh AppShare from this Mac first")
        }
        var armedExpiry: Date?
        if automatic {
            let state = store.schedule().devices[udid]
            let cached = cachedProfiles(profiles(), udid: udid, includesShare: stagedIncludesShare)?.limiting
            let a = RefreshScheduler.arm(udid: udid, on: true, receipt: store.receipt(udid), cachedExpiry: cached?.expiration, floor: state?.floor)
            guard RefreshScheduler.isDue(settings: store.settings(), arming: a.arming, retryNotBefore: state?.retryNotBefore, now: env.now()) else {
                return result(false, Self.noLongerDue)
            }
            armedExpiry = a.arming?.expiry
        }

        // The process runner checks this token while a subprocess is active. A CLI removal can
        // invalidate it as well as a local removal or Quit. Each target has its own token.
        let token = Cancellation()
        let monitor = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        monitor.schedule(deadline: .now(), repeating: .milliseconds(200))
        monitor.setEventHandler { if !allowed() { token.cancel() } }
        monitor.resume()
        defer { monitor.cancel() }
        var context = env
        context.cancellation = token
        if env.runner is ProcessRunner { context.runner = ProcessRunner(cancellation: token) }
        let worker = RefreshEngine(context)
        let kind = update != nil ? "Update from the device" : automatic ? "automatic" : "Refresh now"
        env.log("[ipad-refresh] \(kind) attempt for \(udid) started")
        // The retry hold first, so an attempt that never finishes (a crash, a kill) counts as failed.
        if update == nil {
            do {
                try store.withStateLock {
                    guard allowed() else { throw DeviceControl.Failure.cancelled }
                    try store.updateSchedule(udid) { d in
                        d.lastAttemptStart = started
                        d.retryNotBefore = started.addingTimeInterval(IPadRefreshRules.retryAfter)
                    }
                }
            } catch { return result(false, "\(error)") }
        }
        // run() fills the result as it goes, so a failure still reports the renewal that ran.
        var outcome = result(false, "")
        do {
            try worker.run(member: member, automatic: automatic, armedExpiry: armedExpiry, reusedUUIDs: reusedUUIDs,
                           update: update, allowed: allowed, out: &outcome)
        } catch let stop as Stop {
            outcome.message = stop.message
        } catch {
            outcome.message = "\(error)"
        }
        outcome.finished = env.now()
        let retry = RefreshScheduler.retryAfter(attemptStart: started, succeeded: outcome.ok, newExpiry: outcome.profileExpiry, now: env.now())
        do {
            try store.withStateLock {
                guard member.matches(store.settings().member(udid)) else { throw DeviceControl.Failure.cancelled }
                try store.updateSchedule(udid) { d in
                    if update == nil { d.retryNotBefore = retry }
                    d.last = outcome
                    if outcome.ok { d.floor = nil }
                }
            }
        } catch { return result(false, "\(error)") }
        let renewal = outcome.renewal.map { "; renewal \($0)\(outcome.renewalMessage.map { $0.isEmpty ? "" : " (\($0))" } ?? "")" } ?? ""
        env.log("[ipad-refresh] \(kind) attempt for \(udid) \(outcome.ok ? "succeeded" : "failed"): \(outcome.message)\(renewal)"
                + (retry.map { "; next automatic attempt no sooner than \(IPadRefreshTime.iso($0, timeZone: env.timeZone))" } ?? ""))
        return outcome
    }

    private func run(member: ManagedDevice, automatic: Bool, armedExpiry: Date?, reusedUUIDs: [String]?,
                     update: ViewerUpdate?, allowed: () -> Bool, out: inout AttemptResult) throws {
        let udid = member.udid, type = member.type
        guard allowed() else { throw DeviceControl.Failure.cancelled }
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
        let work = try scratchDir("appshare-ipad-sign-")
        defer { try? FileManager.default.removeItem(at: work) }
        let unpacked = work.appendingPathComponent("ipa", isDirectory: true)
        try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
        let found: IPAInventory.Contents
        do {
            found = try IPAInventory.unpack(stored, into: unpacked, runner: env.runner, pins: pins)
        } catch StoredAppError.invalid(let why) where update != nil && why == "its build is not the stamp’s" {
            throw Stop(message: "The AppShare build inside the IPA does not match the approved update.")
        } catch { throw Stop(message: "\(error)") }
        guard let build = Int(found.build) else { throw Stop(message: "The staged AppShare build number is invalid.") }
        let includesShare = found.shareExtension != nil
        let priorReceipt = store.receipt(udid)
        guard build >= (priorReceipt?.build.flatMap(Int.init) ?? 0),
              priorReceipt?.componentProfiles == nil || includesShare else {
            throw Stop(message: "The staged AppShare package would downgrade this device.")
        }

        func allowsBuild(_ apps: DeviceList.Apps) -> Bool {
            if update != nil {
                return apps.exact == 1 && apps.suffixed.isEmpty && apps.build.map { $0 > 0 && $0 < build } == true
            }
            if apps.exact == 0 { return !automatic }
            return apps.exact == 1 && apps.build.map { $0 > 0 && $0 <= build } == true
        }
        let installed: DeviceList.Apps
        do { installed = try control.apps(listed, bundleID: pins.bundleID) } catch { throw Stop(message: "\(error)") }
        guard allowsBuild(installed) else {
            if update != nil { throw Stop(message: "The configured device does not have an older AppShare build to update.") }
            if automatic && installed.exact == 0 {
                throw Stop(message: "AppShare is not on the \(listed.type); an automatic refresh never adds it. Use Refresh now")
            }
            throw Stop(message: "The installed AppShare build could not be confirmed or is newer than the staged build.")
        }

        // Renew: Refresh now always; an automatic run because less than 3 days remain.
        let known = profiles()
        let reused = reusedUUIDs.flatMap { ids in
            cachedProfiles(known.filter { ids.contains($0.uuid) }, udid: udid, includesShare: includesShare)
        }
        var chosen = reused ?? cachedProfiles(known, udid: udid, includesShare: includesShare)
        let renew = reused == nil && update == nil && (!automatic || (chosen.map {
            $0.limiting.expiration.timeIntervalSince(env.now()) <= IPadRefreshRules.renewBefore
        } ?? true))
        if renew {
            guard allowed() else { throw DeviceControl.Failure.cancelled }
            let r = renewer().renew(udid: udid, includesShare: includesShare) {
                guard allowed() else { throw CommandError.cancelled }
            }
            out.renewedProfileUUID = r.profileUUID
            out.renewedProfileUUIDs = r.profileUUIDs
            out.renewal = r.state.rawValue
            out.renewalMessage = r.message
            try env.cancellation?.check()
            let active = profiles()
            // A failed renewal can leave one newly issued profile in Xcode's cache. Use only
            // the verified pre-transaction profiles for this attempt's fallback.
            let usable = !includesShare || r.state == .renewed ? active : active.filter { candidate in
                known.contains { $0.uuid == candidate.uuid && $0.raw == candidate.raw }
            }
            chosen = cachedProfiles(usable, udid: udid, includesShare: includesShare)
        }
        // A failed renewal never blocks an install with a still-valid cached profile.
        guard let chosen else {
            throw Stop(message: out.renewalMessage.flatMap { $0.isEmpty ? nil : $0 + "; no valid cached profile for this device either" }
                       ?? "No valid profile for this device; Refresh now with Xcode signed in")
        }
        let profile = chosen.limiting
        if automatic {
            let basis = store.receipt(udid)?.profileExpiry ?? armedExpiry
            guard RefreshScheduler.newer(profile.expiration, than: basis) else {
                throw Stop(message: "No profile newer than the one armed (until \(IPadRefreshTime.iso(basis ?? profile.expiration, timeZone: env.timeZone)))")
            }
        }
        guard allowed() else { throw DeviceControl.Failure.cancelled }
        do { try AppSigner(runner: env.runner, pins: pins).sign(found, profiles: chosen, udid: udid, now: env.now(), work: work) }
        catch { throw Stop(message: "\(error)") }
        try env.cancellation?.check()

        // Again right before installing: the renewal and the signing take a while.
        let device: PairedDevice
        do { device = try control.target(udid, type: type) } catch { throw Stop(message: "\(error)") }
        let url: String?
        do {
            url = try control.install(found.app, on: device, bundleID: pins.bundleID) {
                guard allowed() else { return false }
                // Recheck the real installed build before each attempt, including CoreDevice retries.
                guard let apps = try? control.apps(device, bundleID: self.pins.bundleID),
                      allowsBuild(apps), profile.expiration > self.env.now() else { return false }
                return allowed() && (update?.canInstall() ?? true)
            }
        } catch { throw Stop(message: "\(error)") }
        // Preserve the local refresh receipt timing. A viewer update records a receipt only
        // after inventory confirms the actual replacement build.
        let receipt = InstallReceipt(udid: udid, bundleID: pins.bundleID, profileUUID: profile.uuid, profileExpiry: profile.expiration,
                                     installed: env.now(), identity: pins.identity, team: pins.team, ipaSHA256: stored.stamp.sha256,
                                     installURL: url, version: found.version, build: found.build,
                                     componentProfiles: chosen.receiptComponents(pins: pins))
        func saveReceipt() throws {
            try store.withStateLock {
                guard allowed() else { throw DeviceControl.Failure.cancelled }
                try store.save(receipt)
            }
        }
        if update == nil { try saveReceipt() }
        out.profileUUID = profile.uuid
        out.profileExpiry = profile.expiration
        let apps: DeviceList.Apps
        do { apps = try control.apps(device, bundleID: pins.bundleID) } catch { throw Stop(message: "Installed, but \(error)") }
        guard apps.exact == 1, apps.suffixed.isEmpty else {
            throw Stop(message: "Installed, but the \(device.type) lists \(apps.exact) \(pins.bundleID) and \(apps.suffixed.count) suffixed bundle ID(s)")
        }
        if let update, apps.build != update.build {
            throw Stop(message: "The device did not report the expected AppShare build after installation.")
        }
        if update != nil { try saveReceipt() }
        let installURL = apps.url ?? url
        out.ok = true
        out.installURL = installURL
        let renewed = out.renewal == RenewalOutcome.State.renewed.rawValue
        out.message = "Installed AppShare \(found.version) (\(found.build)) with profile \(profile.uuid) until "
            + "\(IPadRefreshTime.iso(profile.expiration, timeZone: env.timeZone))\(renewed || out.renewal == nil ? "" : " (cached profile; not renewed)")"
            + "; install URL \(installURL ?? "unknown")"
    }
}
