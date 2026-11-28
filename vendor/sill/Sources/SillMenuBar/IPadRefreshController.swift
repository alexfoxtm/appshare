import AppKit
import Foundation
import IPadRefresh
import Observation

/// Settings › iPhone & iPad's live side and the automatic refresh's timer (Sources/IPadRefresh does
/// the work). One one-shot timer for the next decision; re-evaluated at launch, on wake, and when the
/// ios-developer folder changes (the page's controls, the CLI's `configure`, a receipt, a new stored
/// build). It scans for devices only when the page opens or on request, never on a timer.
///
/// Only in AppShare.app itself (AppModel.bundled and isAppShare, not --synthetic): a bare or test
/// binary never touches a device, a profile or the real ios-developer folder.
@MainActor @Observable
final class IPadRefreshController {
    let enabled: Bool
    private(set) var page: PageModel?
    private(set) var devices: [PairedDevice]?
    private(set) var scanning = false
    private(set) var scanProblem: String?
    /// A Refresh now or automatic attempt of this process is running.
    private(set) var running = false
    /// What the page says beside the schedule's last result: a setting that could not be saved, or a
    /// Refresh now that another run (the CLI's) turned away, which never reaches the schedule.
    private(set) var notice: String?

    @ObservationIgnored private let engine: RefreshEngine
    /// Quit stops the running command and unwinds the attempt through the renewal's restore.
    @ObservationIgnored private let cancellation = Cancellation()
    /// Attempts and scans; reads (the page model, the schedule) go on their own queue so the page
    /// follows while an attempt runs.
    @ObservationIgnored private let work = DispatchQueue(label: "dev.appshare.ipad-refresh.work", qos: .utility)
    @ObservationIgnored private let reads = DispatchQueue(label: "dev.appshare.ipad-refresh.reads", qos: .utility)
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var armedLog = RefreshScheduler.LineLog()
    @ObservationIgnored private var lastPageLine: String?
    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var evaluating = false
    @ObservationIgnored private var evaluateAgain = false
    @ObservationIgnored private var debounce: DispatchWorkItem?
    /// This process's last automatic start: never two within 6 h, even if the schedule could not be
    /// written.
    @ObservationIgnored private var lastAutomaticStart: Date?
    /// Another process (the CLI) held the run lock: look again no sooner than this.
    @ObservationIgnored private var busyUntil: Date?

    init(enabled: Bool) {
        self.enabled = enabled
        engine = RefreshEngine(.live(cancellation: cancellation, log: { line in DispatchQueue.main.async { print(line) } }))
    }

    /// Quit: the running command (xcodebuild, codesign, devicectl) is terminated and the attempt
    /// unwinds; profiles a renewal moved aside go back then, or at the next launch.
    func stop() {
        guard enabled else { return }
        cancellation.cancel()
    }

    func start() {
        guard enabled else { return }
        work.async { [engine] in engine.recoverInterruptedRenewal() }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                                         queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.evaluate() }
        }
        watch()
        evaluate()
    }

    // MARK: The page's controls

    func scan() {
        guard enabled, !scanning else { return }
        scanning = true
        work.async { [engine] in
            let result = Result { try DeviceControl(runner: engine.env.runner, scratch: engine.env.scratch, log: engine.env.log).list() }
            DispatchQueue.main.async {
                self.scanning = false
                switch result {
                case .success(let list): self.devices = list; self.scanProblem = nil
                case .failure(let error): self.scanProblem = "\(error)"
                }
                self.evaluate()
            }
        }
    }

    func choose(_ device: PageModel.Device) { configure(device: device.udid, name: device.name, type: device.type, on: nil, auto: nil) }
    func setOn(_ on: Bool) { configure(device: page?.configured?.udid, name: nil, type: nil, on: on, auto: nil) }
    func setAuto(_ auto: Bool) { configure(device: page?.configured?.udid, name: nil, type: nil, on: nil, auto: auto) }

    private func configure(device: String?, name: String?, type: String?, on: Bool?, auto: Bool?) {
        guard enabled else { return }
        reads.async { [engine] in
            var problem: String?
            do { try engine.configure(device: device, name: name, type: type, on: on, auto: auto) } catch {
                problem = "Could not save the setting: \(error)"
            }
            DispatchQueue.main.async {
                self.notice = problem
                self.evaluate()
            }
        }
    }

    /// Refresh now: the CLI's `refresh-now` path, exactly one attempt.
    func refreshNow() {
        guard enabled, !running else { return }
        running = true
        evaluate()
        work.async { [engine] in
            let result = engine.refreshNow()
            DispatchQueue.main.async {
                self.running = false
                self.notice = result.message == RefreshEngine.busyMessage ? "\(result.message); try again when it finishes." : nil
                self.evaluate()
            }
        }
    }

    /// A viewer chose a particular staged build for this configured device.
    func installUpdate(udid: String, build: Int, sha256: String,
                       canInstall: @escaping @MainActor () -> Bool,
                       completion: @escaping @MainActor (Bool) -> Void) -> Bool {
        guard enabled, !running, canInstall(), page?.configured?.udid == udid,
              page?.configured?.on == true, page?.stored?.sha256 == sha256 else { return false }
        running = true
        evaluate()
        work.async { [engine] in
            let result = engine.installUpdate(device: udid, build: build, sha256: sha256) {
                DispatchQueue.main.sync { MainActor.assumeIsolated { canInstall() } }
            }
            DispatchQueue.main.async {
                self.running = false
                self.notice = result.ok ? nil : result.message
                self.evaluate()
                completion(result.ok)
            }
        }
        return true
    }

    // MARK: The scheduler

    /// Reads the page model and the arming off the main thread, logs what changed, sets the timer,
    /// and starts the automatic attempt when it is due.
    func evaluate() {
        guard enabled else { return }
        if evaluating { evaluateAgain = true; return }
        evaluating = true
        let listed = devices, running = running
        reads.async { [engine] in
            let page = engine.page(devices: listed, refreshing: running)
            let arming = engine.arming().arming
            DispatchQueue.main.async { self.apply(page, arming) }
        }
    }

    private func apply(_ page: PageModel, _ arming: RefreshScheduler.Arming?) {
        evaluating = false
        self.page = page
        if let arming, page.configured?.auto == true, let line = armedLog.line(for: arming) { print(line) }
        let line = page.logLine
        if line != lastPageLine { lastPageLine = line; print(line) }
        if evaluateAgain { evaluateAgain = false; evaluate(); return }
        schedule(page)
    }

    private func schedule(_ page: PageModel) {
        timer?.invalidate()
        timer = nil
        guard let iso = page.nextAutomatic?.iso, var at = ISO8601DateFormatter().date(from: iso) else { return }
        if let last = lastAutomaticStart { at = max(at, last.addingTimeInterval(IPadRefreshRules.retryAfter)) }
        if let busyUntil { at = max(at, busyUntil) }
        if at <= Date() {
            runAutomatic()
            return
        }
        let t = Timer(fire: at, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.evaluate() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func runAutomatic() {
        guard !running else { return }
        running = true
        lastAutomaticStart = Date()
        work.async { [engine] in
            let result = engine.automaticIfDue()
            DispatchQueue.main.async {
                self.running = false
                if let result {
                    if result.message == RefreshEngine.busyMessage {
                        // The CLI's run: its writes wake the watcher; until then, wait.
                        self.lastAutomaticStart = nil
                        self.busyUntil = Date().addingTimeInterval(300)
                    }
                } else {
                    self.lastAutomaticStart = nil
                }
                self.evaluate()
            }
        }
    }

    /// The ios-developer folder: settings.json, schedule.json, receipts and the stored build, written
    /// by the page, the CLI and the stage script, each by a rename into the folder.
    private func watch() {
        let dir = engine.env.store.dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.folderChanged() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    private func folderChanged() {
        debounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.busyUntil = nil
                self?.evaluate()
            }
        }
        debounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: item)
    }
}
