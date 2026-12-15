import AppKit
import Foundation
import IPadRefresh
import Observation
import class SillHostCore.RemoteAccess

/// The pane and CLI share the refresh engine. Listing devices runs independently of a long install.
@MainActor @Observable
final class IPadRefreshController {
    let enabled: Bool
    private(set) var page: PageModel?
    private(set) var scanning = false
    private(set) var scanProblem: String?
    private(set) var running = false
    private(set) var activeUDID: String?
    private(set) var queuedUDIDs: [String] = []
    private(set) var notice: String?

    @ObservationIgnored private let engine: RefreshEngine
    @ObservationIgnored private let cancellation = Cancellation()
    @ObservationIgnored private let work = DispatchQueue(label: "dev.appshare.ipad-refresh.work", qos: .utility)
    @ObservationIgnored private let reads = DispatchQueue(label: "dev.appshare.ipad-refresh.reads", qos: .utility)
    @ObservationIgnored private let scans = DispatchQueue(label: "dev.appshare.ipad-refresh.scans", qos: .utility)
    @ObservationIgnored private var devices: [PairedDevice]?
    @ObservationIgnored private var scannedAt: Date?
    @ObservationIgnored private var probeAttempts: [String: (enrollment: UUID?, at: Date)] = [:]
    @ObservationIgnored private var inventory: [String: RefreshEngine.Inventory] = [:]
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var scanEpoch = 0
    @ObservationIgnored private var rescan = false
    @ObservationIgnored private var forceProbe = false
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var poll: Timer?
    @ObservationIgnored private var armedLog = RefreshScheduler.LineLog()
    @ObservationIgnored private var lastPageLine: String?
    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var accountWatcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var accountModified: Date?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var evaluating = false
    @ObservationIgnored private var evaluateAgain = false
    @ObservationIgnored private var debounce: DispatchWorkItem?
    @ObservationIgnored private var lastAutomaticStart: [String: (enrollment: UUID?, at: Date)] = [:]
    @ObservationIgnored private var busyUntil: Date?

    init(enabled: Bool, environment: RefreshEngine.Environment? = nil) {
        self.enabled = enabled
        engine = RefreshEngine(environment ?? .live(cancellation: cancellation, log: { line in DispatchQueue.main.async { print(line) } }))
    }

    func stop() {
        guard enabled else { return }
        cancellation.cancel()
        setVisible(false)
        timer?.invalidate()
        watcher?.cancel()
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    }

    func start() {
        guard enabled else { return }
        work.async { [engine] in engine.recoverInterruptedRenewal() }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                                         queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.becameActive() }
        }
        let dir = engine.env.store.dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        watcher = watch(dir) { [weak self] in self?.folderChanged() }
        evaluate()
    }

    func setVisible(_ value: Bool) {
        guard enabled, visible != value else { return }
        visible = value
        scanEpoch += 1
        poll?.invalidate()
        accountWatcher?.cancel()
        accountWatcher = nil
        rescan = false
        forceProbe = false
        devices = nil
        scannedAt = nil
        inventory = [:]
        probeAttempts = [:]
        scanProblem = nil
        guard visible else { return }
        let prefs = engine.env.renewal.xcodePreferences
        accountModified = (try? prefs.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        accountWatcher = watch(prefs.deletingLastPathComponent()) { [weak self] in
            guard let self else { return }
            let modified = (try? prefs.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if modified != self.accountModified {
                self.accountModified = modified
                self.becameActive()
            }
        }
        becameActive()
        let t = Timer(timeInterval: 8, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.evaluate(); self?.scan(probeNow: false) }
        }
        RunLoop.main.add(t, forMode: .common)
        poll = t
    }

    func becameActive() {
        if visible { scan(probeNow: true) }
        else { evaluate() }
    }

    func scan(probeNow: Bool = true) {
        guard enabled, visible else { return }
        if probeNow {
            // A manual rescan supersedes an in-flight list, probe and page read.
            scanEpoch += 1
            devices = nil
            scannedAt = nil
            inventory = [:]
            probeAttempts = [:]
            evaluate()
        }
        if scanning { rescan = true; forceProbe = forceProbe || probeNow; return }
        scanning = true
        let epoch = scanEpoch, previous = inventory, attempted = probeAttempts
        scans.async { [engine] in
            let control = DeviceControl(runner: engine.env.runner, scratch: engine.env.scratch, log: engine.env.log)
            let result = Result { try control.list() }
            let now = Date()
            let members = engine.env.store.settings()
            DispatchQueue.main.async {
                guard self.visible, epoch == self.scanEpoch else { return }
                switch result {
                case .success(let list):
                    self.devices = list
                    self.scannedAt = now
                    self.inventory = previous.filter { key, cached in
                        list.contains { $0.udid == key && $0.canProbeApps }
                            && members.member(key)?.enrollment == cached.member.enrollment && members.member(key) != nil
                    }
                    self.scanProblem = nil
                case .failure(let error):
                    self.devices = nil
                    self.scannedAt = nil
                    self.inventory = [:]
                    self.scanProblem = "\(error)"
                }
                self.evaluate()
            }
            var attempts: [String: (enrollment: UUID?, at: Date)] = [:]
            var probes: [String: RefreshEngine.Inventory] = [:]
            if case .success(let list) = result {
                for device in list where device.canProbeApps {
                    guard let member = members.member(device.udid) else { continue }
                    if !probeNow, let last = attempted[device.udid], last.enrollment == member.enrollment,
                       now.timeIntervalSince(last.at) < 30 {
                        attempts[device.udid] = last
                        if let cached = previous[device.udid], cached.member.enrollment == member.enrollment {
                            probes[device.udid] = cached
                        }
                    } else {
                        attempts[device.udid] = (member.enrollment, now)
                        probes[device.udid] = engine.probe(device, member: member)
                    }
                }
            }
            let complete = probes, checked = attempts
            DispatchQueue.main.async {
                self.scanning = false
                if self.visible && epoch == self.scanEpoch {
                    self.probeAttempts = checked
                    self.inventory = complete
                    self.evaluate()
                }
                if self.rescan {
                    let force = self.forceProbe
                    self.rescan = false
                    self.forceProbe = false
                    self.scan(probeNow: force)
                }
            }
        }
    }

    func add(_ device: PageModel.Device) { configure(device: device, on: nil, auto: nil) }
    func setOn(_ on: Bool) { configure(device: nil, on: on, auto: nil) }
    func setAuto(_ auto: Bool) { configure(device: nil, on: nil, auto: auto) }

    private func configure(device: PageModel.Device?, on: Bool?, auto: Bool?) {
        guard enabled else { return }
        reads.async { [engine] in
            let result = Result { try engine.configure(device: device?.udid, name: device?.name, type: device?.type, on: on, auto: auto) }
            DispatchQueue.main.async {
                if case .failure(let error) = result { self.notice = "Could not save the setting: \(error)" } else { self.notice = nil }
                self.becameActive()
            }
        }
    }

    func remove(_ row: PageModel.ManagedRow, confirmed: RemoteAccess.LinkedPairings, remote: RemoteAccess?,
                removeDevice: (String) -> String?) {
        guard enabled else { return }
        let udid = row.device.udid
        do {
            guard let member = engine.env.store.settings().member(udid), member.enrollment == row.enrollment else {
                throw ManagementError("Device membership changed. Review the device again.")
            }
            try engine.remove(member) {
                guard let lookup = remote?.linkedPairings(matchingAppleUDID: udid) else {
                    throw ManagementError("AppShare could not read its linked pairings. Try again when the keychain is available.")
                }
                guard lookup == confirmed else { throw ManagementError("The linked pairing changed. Review the device again.") }
                for id in confirmed.grants.keys.sorted() {
                    if let problem = removeDevice(id) { throw ManagementError(problem) }
                }
            }
            inventory[udid] = nil
            lastAutomaticStart[udid] = nil
            queuedUDIDs.removeAll { $0 == udid }
            notice = nil
        } catch { notice = "Could not remove \(row.device.name): \(error)" }
        becameActive()
    }

    struct ManagementError: LocalizedError, CustomStringConvertible {
        var description: String
        var errorDescription: String? { description }
        init(_ description: String) { self.description = description }
    }

    func refresh(_ rows: [PageModel.ManagedRow], automatic: Bool = false) {
        guard enabled, !running else { return }
        let settings = engine.env.store.settings()
        let targets = rows.compactMap { row -> ManagedDevice? in
            guard let member = settings.member(row.device.udid), member.enrollment == row.enrollment else { return nil }
            return member
        }
        guard !targets.isEmpty else { evaluate(); return }
        running = true
        queuedUDIDs = targets.map(\.udid)
        notice = nil
        work.async { [engine] in
            let batch = engine.refreshAll(targets, automatic: automatic) { member, remaining in
                DispatchQueue.main.async {
                    self.activeUDID = member.udid
                    self.queuedUDIDs = remaining.map(\.udid)
                }
            }
            DispatchQueue.main.async {
                let busy = batch.results.last?.message == RefreshEngine.busyMessage
                if busy { self.busyUntil = Date().addingTimeInterval(300); self.notice = RefreshEngine.busyMessage }
                if automatic {
                    for result in batch.results where result.message != RefreshEngine.busyMessage && !result.ok {
                        if let member = targets.first(where: { $0.udid == result.udid }) {
                            self.lastAutomaticStart[result.udid] = (member.enrollment, result.started)
                        }
                    }
                }
                self.finished()
            }
        }
    }

    func installUpdate(udid: String, enrollment: UUID?, build: Int, sha256: String,
                       canInstall: @escaping @MainActor () -> Bool, completion: @escaping @MainActor (Bool) -> Void) -> Bool {
        guard enabled, !running, canInstall(), page?.on == true, page?.stored?.sha256 == sha256,
              let member = engine.env.store.settings().member(udid), member.enrollment == enrollment else { return false }
        running = true
        activeUDID = udid
        work.async { [engine] in
            let result = engine.installUpdate(member: member, build: build, sha256: sha256) {
                DispatchQueue.main.sync { MainActor.assumeIsolated { canInstall() } }
            }
            DispatchQueue.main.async {
                self.notice = result.ok ? nil : result.message
                self.finished()
                completion(result.ok)
            }
        }
        return true
    }

    private func finished() {
        running = false
        activeUDID = nil
        queuedUDIDs = []
        becameActive()
    }

    func evaluate() {
        guard enabled, !cancellation.isCancelled else { return }
        if evaluating { evaluateAgain = true; return }
        evaluating = true
        let epoch = scanEpoch, listed = devices, running = running, checked = inventory, time = scannedAt
        reads.async { [engine] in
            let page = engine.page(devices: listed, refreshing: running, inventory: checked, scannedAt: time, maintainSchedule: true)
            DispatchQueue.main.async {
                self.evaluating = false
                let again = self.evaluateAgain
                self.evaluateAgain = false
                guard !self.cancellation.isCancelled else { return }
                guard epoch == self.scanEpoch else { self.evaluate(); return }
                self.page = page
                let line = page.logLine
                if line != self.lastPageLine { self.lastPageLine = line; print(line) }
                self.schedule(page)
                // A coalesced poll starts after the current page and schedule are applied.
                if again { self.evaluate() }
            }
        }
    }

    private func schedule(_ page: PageModel) {
        timer?.invalidate()
        timer = nil
        guard !running, !cancellation.isCancelled else { return }
        let parse = ISO8601DateFormatter()
        let times = page.managedDevices.compactMap { row -> (PageModel.ManagedRow, Date)? in
            if page.auto, let armed = row.armed, let source = RefreshScheduler.Source(rawValue: armed.source),
               let expiry = parse.date(from: armed.profilesUntil.iso), let due = parse.date(from: armed.due.iso),
               let line = armedLog.line(for: .init(udid: row.device.udid, source: source, expiry: expiry, due: due)) { print(line) }
            guard let next = row.nextAutomatic, var at = parse.date(from: next.iso) else { return nil }
            if let last = lastAutomaticStart[row.device.udid], last.enrollment == row.enrollment {
                at = max(at, last.at.addingTimeInterval(IPadRefreshRules.retryAfter))
            }
            return (row, max(at, busyUntil ?? .distantPast))
        }
        guard let next = times.map(\.1).min() else { return }
        let now = Date()
        if next <= now {
            refresh(times.filter { $0.1 <= now }.map(\.0), automatic: true)
        } else {
            let t = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.evaluate() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    private func watch(_ dir: URL, changed: @escaping @MainActor () -> Void) -> DispatchSourceFileSystemObject? {
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { changed() } }
        source.setCancelHandler { close(fd) }
        source.resume()
        return source
    }

    private func folderChanged() {
        debounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.evaluate() }
        }
        debounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: item)
    }
}
