import Foundation
import os

/// The optional, Mac-wide, temporary default-input route of one scoped share (mic/README.md): while the
/// person at the Mac opted in for this share, AppShare Microphone is the Mac's default input, so an app that
/// records from "the default microphone" (a voice chat button, for example) gets the device's voice. Pure: Core
/// Audio and the recovery file come through `MicrophoneRouteSystem` and `MicrophoneRouteJournal`.
///
/// Rules, in order:
/// - Never silently: only `begin` changes the default, and only the share's explicit opt-in calls it.
/// - Not over a live local call: when the current default input is running for some app (device-level, no
///   process is named), `begin` refuses and changes nothing.
/// - The journal is written before the switch, so a crash or a kill leaves enough to restore at next launch.
/// - The person's own choice wins: if the default input changes away from AppShare Microphone during the
///   share, the route yields and leaves that choice alone at the end.
/// - Restored on every exit (`end`) and at launch (`recover`): to the input in use before, or, when that is gone,
///   to the fallback (the built-in input), and the driver is made non-routable again either way. A restore that
///   fails or finds no target keeps the journal and is retried in this launch: on the next default-input change,
///   on the coordinator's retry, and at the next `begin`.
/// - The session mic button (`arm`/`disarm`) wins over the share route while it is on: the default stays
///   AppShare Microphone even when the older route ends, and the older route's rules apply again once it
///   goes off. `disarm` also covers the session ending, a disconnect and an unpair.
/// All calls on `queue` (the coordinator's `sill.mic`), never the main actor: a wedged Core Audio
/// blocks the microphone, not the picture, the control or the menu.
final class MicrophoneRoute {
    struct Record: Codable, Equatable {
        let previousUID: String
        let routedAt: Double
    }

    enum State: Equatable {
        case idle
        case routed(previousUID: String)
    }

    enum BeginResult: Equatable {
        case routed
        /// Already routed for this share (an authorized handoff keeps it).
        case kept
        /// Core Audio could not confirm the current default. Keep the recovery record.
        case pendingVerification
        /// The person chose another input during the share; it is not taken back.
        case userChose
        /// AppShare Microphone isn't installed or the host isn't its signed writer.
        case unavailable
        /// The current default input is in use by an app: a live call or recording.
        case busy
        case failed
    }

    enum EndResult: Equatable {
        case nothing
        case restored(String)
        /// The person chose another input during the share; it is left alone.
        case keptUserChoice
        /// The previous input is gone and there is no fallback; AppShare Microphone stays default but silent.
        case noTarget
        case failed
    }

    enum ArmResult: Equatable {
        case armed
        /// Already the default input, so nothing was switched.
        case kept
        /// Core Audio could not confirm the switch. The recovery record is kept.
        case pendingVerification
        /// AppShare Microphone isn't installed or the host isn't its signed writer.
        case unavailable
        case failed
    }

    enum DisarmResult: Equatable {
        case nothing
        case restored(String)
        /// The older single-window route still holds the input and restores on its own rules.
        case keptForOlderRoute
        /// The person chose another input meanwhile; it is left alone.
        case keptUserChoice
        /// The previous input is gone and there is no fallback; AppShare Microphone stays default but silent.
        case noTarget
        case failed
    }

    private let system: MicrophoneRouteSystem
    private let journal: MicrophoneRouteJournal
    private let clock: () -> Double
    /// Where every Core Audio call and every change of `state` runs.
    let queue: DispatchQueue
    private(set) var state: State = .idle
    /// The session mic button's hold on the default input (`arm`/`disarm`), separate from the
    /// single-window route above and preferred over it while on.
    private(set) var sessionArmed = false
    /// What `disarm` restores. nil when the session has nothing of its own to restore: AppShare
    /// Microphone was already the default, or the older route's journal covers the switch.
    private var sessionPrevious: String?
    /// Lines for the host log and the share's note.
    var onChange: ((State) -> Void)?

    init(system: MicrophoneRouteSystem, journal: MicrophoneRouteJournal, queue: DispatchQueue,
         clock: @escaping () -> Double = { Date().timeIntervalSince1970 }) {
        self.system = system
        self.journal = journal
        self.queue = queue
        self.clock = clock
        published.withLock { $0.beat = clock() }   // just made: the queue is fresh until it stops answering
    }

    /// Runs `work` on `queue` (never the caller's thread), after every call already handed to it. The
    /// coordinator hands each route operation over this way, so the main actor never waits on Core Audio.
    func perform(_ work: @escaping () -> Void) { queue.async(execute: work) }

    /// What the main actor reads of the route: the last completed call's word. Written on `queue`,
    /// read from any thread; a Core Audio call is never made to answer it.
    private struct Published { var routed = false; var holdsInput = false; var beat: Double = 0 }
    private let published = OSAllocatedUnfairLock(initialState: Published())
    var lastKnownRouted: Bool { published.withLock { $0.routed } }
    var lastKnownHoldsInput: Bool { published.withLock { $0.holdsInput } }

    /// On `queue`, after each operation: hand its outcome to the main actor's copies.
    func publish() {
        dispatchPrecondition(condition: .onQueue(queue))
        let routed = isRouted || sessionArmed
        let holds = routed ? system.defaultInputUID() == system.appShareUID : false
        let now = clock()
        published.withLock { $0 = Published(routed: routed, holdsInput: holds, beat: now) }
    }

    /// On `queue`: a sign of life while nothing else runs (the receiver's second timer carries it,
    /// every second). A queue stuck in Core Audio stops beating.
    func beat() {
        dispatchPrecondition(condition: .onQueue(queue))
        let now = clock()
        published.withLock { $0.beat = now }
    }

    /// Whether the queue gave a sign of life within `limit` seconds: the main actor treats a route that
    /// has not as unavailable. Reads the clock and a lock, never Core Audio, and clears by itself when
    /// the queue answers again.
    func answering(within limit: Double = 3) -> Bool {
        let now = clock()
        return published.withLock { now - $0.beat < limit }
    }

    /// Waits up to `seconds` for the work already handed to the queue (the quit path): a wedged sound
    /// system costs that much, never the quit. Call it off the queue.
    func drain(within seconds: Double) {
        let done = DispatchSemaphore(value: 0)
        queue.async { done.signal() }
        _ = done.wait(timeout: .now() + seconds)
    }

    var isRouted: Bool {
        dispatchPrecondition(condition: .onQueue(queue))
        if case .routed = state { return true } else { return false }
    }
    /// The Core Audio listener may not have processed a local input change yet.
    var hasDefaultInput: Bool {
        dispatchPrecondition(condition: .onQueue(queue))
        return isRouted && system.defaultInputUID() == system.appShareUID
    }

    func begin() -> BeginResult {
        dispatchPrecondition(condition: .onQueue(queue))
        if sessionArmed {
            // The session button already holds the default: join it without a second switch.
            guard let current = system.defaultInputUID() else { return .pendingVerification }
            if current != system.appShareUID {
                _ = system.setRoutable(true)
                _ = system.setDefaultInput(system.appShareUID)
            }
            if isRouted { return .kept }
            guard let previous = journal.load()?.previousUID ?? system.fallbackInputUID(),
                  previous != system.appShareUID else { return .failed }
            state = .routed(previousUID: previous)
            onChange?(state)
            return .kept
        }
        if isRouted {
            guard let current = system.defaultInputUID() else { return .pendingVerification }
            if current == system.appShareUID { return .kept }
            // The person moved off it since: their choice stands, even across a handoff.
            yield()
            return .userChose
        }
        guard system.deviceExists(system.appShareUID), system.setRoutable(true) else {
            _ = system.setRoutable(false)
            return .unavailable
        }
        if system.defaultInputUID() == system.appShareUID, let record = journal.load(),
           record.previousUID != system.appShareUID {
            // An earlier restore failed and left its journal: adopt it, as arm does. The switch is already made.
            state = .routed(previousUID: record.previousUID)
            onChange?(state)
            return .routed
        }
        guard let previous = system.defaultInputUID(), previous != system.appShareUID else {
            // AppShare Microphone already default with no journal is a state this code never makes; leave it.
            _ = system.setRoutable(false)
            return .failed
        }
        if system.isRunningSomewhere(previous) {
            _ = system.setRoutable(false)
            return .busy
        }
        guard journal.save(Record(previousUID: previous, routedAt: clock())) else {
            _ = system.setRoutable(false)
            return .failed
        }
        _ = system.setDefaultInput(system.appShareUID)
        let current = system.defaultInputUID()
        guard current == nil || current == system.appShareUID else {
            _ = system.setRoutable(false)
            journal.clear()
            return .failed
        }
        state = .routed(previousUID: previous)
        onChange?(state)
        return current == nil ? .pendingVerification : .routed
    }

    /// On `queue`: the session mic button came on (`microphone.arm`). AppShare Microphone becomes the
    /// Mac's default input, over the older single-window route. Apps that follow the default pick the
    /// change up live: only the default is set, the driver device is not restarted, renamed or removed.
    func arm() -> ArmResult {
        dispatchPrecondition(condition: .onQueue(queue))
        if sessionArmed {
            guard let current = system.defaultInputUID() else { return .pendingVerification }
            if current == system.appShareUID { return .kept }
            // The button wins while it is on: put the default back if something moved it.
            _ = system.setRoutable(true)
            _ = system.setDefaultInput(system.appShareUID)
            let after = system.defaultInputUID()
            return after == nil ? .pendingVerification : (after == system.appShareUID ? .armed : .failed)
        }
        if case .routed = state {
            // The older route already switched and its journal restores; keep that record.
            sessionArmed = true
            sessionPrevious = nil
            guard let current = system.defaultInputUID() else { return .pendingVerification }
            if current != system.appShareUID { _ = system.setDefaultInput(system.appShareUID) }
            return .kept
        }
        guard system.deviceExists(system.appShareUID), system.setRoutable(true) else {
            _ = system.setRoutable(false)
            return .unavailable
        }
        guard let previous = system.defaultInputUID() else {
            _ = system.setRoutable(false)
            return .failed
        }
        if previous == system.appShareUID {
            // The person chose it already, or an earlier restore failed and left its journal: adopt
            // that record so this session's disarm finishes the job, and keep it until it does.
            sessionArmed = true
            sessionPrevious = journal.load()?.previousUID
            return .kept
        }
        guard journal.save(.init(previousUID: previous, routedAt: clock())) else {
            _ = system.setRoutable(false)
            return .failed
        }
        _ = system.setDefaultInput(system.appShareUID)
        let current = system.defaultInputUID()
        guard current == nil || current == system.appShareUID else {
            journal.clear()
            _ = system.setRoutable(false)
            return .failed
        }
        sessionArmed = true
        sessionPrevious = previous
        return current == nil ? .pendingVerification : .armed
    }

    /// On `queue`: the session ended, the button went off, the phone disconnected or was unpaired
    /// (`microphone.disarm`). Restores the default from before the switch, unless the older route holds it.
    func disarm() -> DisarmResult {
        dispatchPrecondition(condition: .onQueue(queue))
        guard sessionArmed else { return retryJournalledRestore() }
        sessionArmed = false
        if case .routed = state {
            // The older single-window route still wants it and restores on its own rules.
            sessionPrevious = nil
            return .keptForOlderRoute
        }
        guard let previous = sessionPrevious else { return .nothing }
        sessionPrevious = nil
        switch restore(previous: previous) {
        case .nothing: return .nothing
        case .restored(let uid): return .restored(uid)
        case .keptUserChoice: return .keptUserChoice
        case .noTarget: return .noTarget
        case .failed: return .failed
        }
    }

    /// Nothing of its own left to end: finish a restore an earlier call could not, when no owner holds
    /// the input and its journal remains. A failure keeps the journal for the next attempt.
    private func retryJournalledRestore() -> DisarmResult {
        dispatchPrecondition(condition: .onQueue(queue))
        guard case .idle = state, let record = journal.load() else { return .nothing }
        switch restore(previous: record.previousUID) {
        case .nothing: return .nothing
        case .restored(let uid): return .restored(uid)
        case .keptUserChoice: return .keptUserChoice
        case .noTarget: return .noTarget
        case .failed: return .failed
        }
    }

    /// The default input changed (a Core Audio listener) or a periodic look: a move away during the share is
    /// the person's choice, unless the session button is holding the input.
    func observe() {
        dispatchPrecondition(condition: .onQueue(queue))
        if sessionArmed {
            guard let current = system.defaultInputUID(), current != system.appShareUID else { return }
            _ = system.setRoutable(true)
            _ = system.setDefaultInput(system.appShareUID)
            return
        }
        if !isRouted, let record = journal.load() {
            // A restore that failed or found no target: the default changed or a device came back.
            _ = restore(previous: record.previousUID)
            return
        }
        guard isRouted, let current = system.defaultInputUID(), current != system.appShareUID else { return }
        yield()
    }

    private func yield() {
        state = .idle
        journal.clear()
        _ = system.setRoutable(false)
        onChange?(state)
    }

    @discardableResult
    func end() -> EndResult {
        dispatchPrecondition(condition: .onQueue(queue))
        guard case .routed(let previous) = state else {
            // Nothing of this route's own to end: finish a restore an earlier call could not, when no
            // owner holds the input and its journal remains.
            guard !sessionArmed, let record = journal.load() else { return .nothing }
            return restore(previous: record.previousUID)
        }
        state = .idle
        defer { onChange?(state) }
        if sessionArmed {
            // The button still holds the input; hand it the restore the older route would have done.
            if sessionPrevious == nil { sessionPrevious = previous }
            return .nothing
        }
        return restore(previous: previous)
    }

    /// At launch: a journal left by a crash, a kill or a power loss during a share.
    @discardableResult
    func recover() -> EndResult {
        dispatchPrecondition(condition: .onQueue(queue))
        guard state == .idle else { return .nothing }
        guard let record = journal.load() else {
            // Never leave the driver routable without a share (a crash between the switch and the journal's
            // clear cannot happen, but a crash after setRoutable(true) and before the journal can).
            if system.deviceExists(system.appShareUID), system.defaultInputUID() != system.appShareUID {
                _ = system.setRoutable(false)
            }
            return .nothing
        }
        return restore(previous: record.previousUID)
    }

    private func restore(previous: String) -> EndResult {
        guard let current = system.defaultInputUID() else { return .failed }
        guard current == system.appShareUID else {
            journal.clear()
            _ = system.setRoutable(false)
            return .keptUserChoice
        }
        let target = system.deviceExists(previous) ? previous : system.fallbackInputUID()
        guard let target, target != system.appShareUID else {
            // Keep the journal so the next launch (or the device's return) can finish the job.
            return .noTarget
        }
        guard system.setDefaultInput(target), system.defaultInputUID() == target else { return .failed }
        journal.clear()
        _ = system.setRoutable(false)
        return .restored(target)
    }
}

/// Core Audio, as the route needs it. `appShareUID` is the driver's device UID.
protocol MicrophoneRouteSystem: AnyObject {
    var appShareUID: String { get }
    func defaultInputUID() -> String?
    func setDefaultInput(_ uid: String) -> Bool
    func deviceExists(_ uid: String) -> Bool
    /// The device runs IO for some client (kAudioDevicePropertyDeviceIsRunningSomewhere): no process is named.
    func isRunningSomewhere(_ uid: String) -> Bool
    /// The driver's host-only 'slmd': whether it may be a default input at all.
    func setRoutable(_ on: Bool) -> Bool
    /// The built-in input, or the first other input device; never AppShare Microphone.
    func fallbackInputUID() -> String?
}

protocol MicrophoneRouteJournal: AnyObject {
    func load() -> MicrophoneRoute.Record?
    func save(_ record: MicrophoneRoute.Record) -> Bool
    func clear()
}

/// The journal as a small file (`~/Library/Application Support/AppShare/microphone-route.json`), written
/// atomically before the switch and removed after the restore.
final class FileMicrophoneRouteJournal: MicrophoneRouteJournal {
    let url: URL
    init(url: URL) { self.url = url }

    static func standard() -> FileMicrophoneRouteJournal {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return FileMicrophoneRouteJournal(url: base.appendingPathComponent("AppShare/microphone-route.json"))
    }

    func load() -> MicrophoneRoute.Record? {
        guard let data = try? Data(contentsOf: url), data.count < 4096 else { return nil }
        return try? JSONDecoder().decode(MicrophoneRoute.Record.self, from: data)
    }

    func save(_ record: MicrophoneRoute.Record) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(record).write(to: url, options: [.atomic])
            return true
        } catch {
            return false
        }
    }

    func clear() { try? FileManager.default.removeItem(at: url) }
}
