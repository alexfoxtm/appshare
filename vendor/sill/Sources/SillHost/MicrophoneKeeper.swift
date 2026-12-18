import Darwin
import Foundation

#if !MIC_KEEPER_CHECK
import AppKit
#endif

/// The microphone keeper (mic/README.md): a detached copy of AppShare's own signed executable that
/// outlives the host which spawned it. Once that exact host process is gone, it finishes a
/// default-input restore the host left in the journal (`MicrophoneRoute.recover`), once, and exits.
/// It acts only when a recovery record is present and no other AppShare host runs: a graceful Quit,
/// Stop or disarm has already cleared the journal, and a host relaunched first keeps the restore.
///
/// `Run.step` is the whole decision, so the check drives it with fake processes, a fake journal and
/// a fake Core Audio; the process, spawn and Core Audio wiring follows below it.
package enum MicrophoneKeeper {
    /// The process that asked for the keeper. A pid alone can be reused, so the kernel's start time
    /// goes with it.
    struct Host: Equatable {
        let pid: Int32
        let start: UInt64
    }

    enum Step: Equatable {
        /// The host, or whatever now owns its pid, still runs.
        case wait
        /// Nothing to do: no journal, another AppShare host, or already finished.
        case leave
        /// The journalled input was restored, once.
        case restore
    }

    /// One keeper's life: it looks until it leaves or restores, once.
    final class Run {
        private(set) var finished = false
        /// The host's pid was seen under another process (a different kernel start time). The host
        /// is gone, but that process's later exit is not the host's, so it never restores for it.
        private var hostPIDReused = false

        /// One look. `startTime` is the kernel's start time of a pid (nil when it is gone),
        /// `otherHostRunning` whether another AppShare host runs, `journalPresent` whether a
        /// recovery record is left, and `restore` finishes it (the route's `recover`).
        func step(host: Host,
                  startTime: (Int32) -> UInt64?,
                  otherHostRunning: () -> Bool,
                  journalPresent: () -> Bool,
                  restore: () -> Void) -> Step {
            guard !finished else { return .leave }
            let now = startTime(host.pid)
            guard now == nil else {
                // Still the host, or the pid was reused by another process: wait for either. A
                // reused pid is not the host, and its later exit must not stand in for the host's.
                if now != host.start { hostPIDReused = true }
                return .wait
            }
            // The pid is gone. A pid reused in between means this exit is the other process's:
            // the journal is left to the next launch's recover, never restored for it.
            guard !hostPIDReused else { finished = true; return .leave }
            guard journalPresent() else { finished = true; return .leave }
            guard !otherHostRunning() else { finished = true; return .leave }
            finished = true
            restore()
            return .restore
        }
    }
}

#if !MIC_KEEPER_CHECK
extension MicrophoneKeeper {
    /// The kernel's start time of `pid` in microseconds, or nil when it is gone. A zombie has
    /// exited and only waits to be reaped, so it counts as gone.
    static func startTime(of pid: Int32) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        guard info.pbi_status != 5 else { return nil }   // SZOMB
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }

    /// Whether another AppShare host runs beside the keeper and the host that asked for it.
    static func anotherHostRunning(excluding host: Host) -> Bool {
        guard let identifier = Bundle.main.bundleIdentifier else { return false }
        let mine = getpid()
        return NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .contains { $0.processIdentifier != mine && $0.processIdentifier != host.pid }
    }

    /// Starts the keeper once, in a session of its own, its output thrown away (the pattern of the
    /// terminal keeper's spawn). False when it could not be started.
    @discardableResult
    static func spawn(executable: String, host: Host) -> Bool {
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { return false }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0 else {
            return false
        }
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return false }
        defer { posix_spawn_file_actions_destroy(&actions) }
        for fd: Int32 in [0, 1, 2] {
            guard posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", fd == 0 ? O_RDONLY : O_WRONLY, 0) == 0 else {
                return false
            }
        }
        let args = [executable, "--appshare-microphone-keeper", String(host.pid), String(host.start)]
        var cargs = args.map { strdup($0) } + [nil]
        defer { for argument in cargs { free(argument) } }
        let environment: [UnsafeMutablePointer<CChar>?] = [strdup("PATH=/usr/bin:/bin"), nil]
        defer { free(environment[0]) }
        var env = environment
        var pid: pid_t = 0
        guard posix_spawn(&pid, executable, &actions, &attributes, &cargs, &env) == 0, pid > 0 else { return false }
        let child = pid
        DispatchQueue.global(qos: .utility).async {
            while waitpid(child, nil, 0) < 0 && errno == EINTR {}
        }
        return true
    }

    /// The keeper process: waits for the host's exit, then acts once (and exits either way).
    package static func run() -> Never {
        let rest = Array(CommandLine.arguments.dropFirst())
        guard rest.first == "--appshare-microphone-keeper", rest.count >= 3,
              let pid = Int32(rest[1]), pid > 0,
              let start = UInt64(rest[2]) else { exit(EXIT_FAILURE) }
        let host = Host(pid: pid, start: start)
        let run = Run()
        let lookQueue = DispatchQueue(label: "appshare.microphone-keeper")
        let routeQueue = DispatchQueue(label: "appshare.microphone-keeper.route")
        let journal = FileMicrophoneRouteJournal.standard()
        let route = MicrophoneRoute(system: CoreAudioMicrophoneRouteSystem(), journal: journal, queue: routeQueue)
        let source = DispatchSource.makeProcessSource(identifier: host.pid, eventMask: .exit, queue: lookQueue)

        func look() {
            let step = run.step(host: host,
                                startTime: startTime,
                                otherHostRunning: { anotherHostRunning(excluding: host) },
                                journalPresent: { journal.load() != nil },
                                restore: {
                                    route.perform { _ = route.recover() }
                                    route.drain(within: 3)
                                })
            if step == .wait { return }
            exit(EXIT_SUCCESS)
        }

        source.setEventHandler { look() }
        source.resume()
        look()
        dispatchMain()
    }
}
#endif
