import AppKit
import Carbon
import CoreGraphics
import Darwin
import StreamProtocol

/// A Sill keyboard grant for one iTerm window and its selected pane. The coordinator owns
/// this object for the source's lifetime and must discard it when the share ends.
@MainActor
final class ITermSessionInput {
    private let worker: Worker
    var onFailure: (@MainActor () -> Void)?

    private init(worker: Worker) { self.worker = worker }

    static func resolve(windowID: CGWindowID, process: NSRunningApplication,
                        askPermission: Bool = false,
                        canResolve: (@Sendable () -> Bool)? = nil,
                        canDispatch: @escaping @Sendable () -> Bool = { true })
        async -> ITermBinding<ITermSessionInput> {
        guard process.bundleIdentifier == ITermAutomation.bundleIdentifier,
              !process.isTerminated, let launchDate = process.launchDate else { return .unavailable }
        let pid = process.processIdentifier
        let queue = DispatchQueue(label: "AppShare.iTerm")
        let resolved: ITermBinding<Worker> = await withCheckedContinuation { continuation in
            queue.async {
                let mayResolve = canResolve ?? canDispatch
                guard mayResolve(), Self.ownsWindow(windowID, pid: pid, launchDate: launchDate),
                      !askPermission || !IsSecureEventInputEnabled(),
                      let api = ITermLocalAPI(pid: pid, askPermission: askPermission) else {
                    continuation.resume(returning: .unavailable)
                    return
                }
                let binding = api.binding(windowID: windowID)
                guard mayResolve(), Self.ownsWindow(windowID, pid: pid, launchDate: launchDate) else {
                    continuation.resume(returning: .unavailable)
                    return
                }
                continuation.resume(returning: binding.map { target, tty in
                    let fence = ITermInputFence(canDispatch: canDispatch)
                    return Worker(queue: queue, fence: fence, api: api, target: target, tty: tty,
                                  windowID: windowID, pid: pid, launchDate: launchDate)
                })
            }
        }
        guard !Task.isCancelled else { return .unavailable }
        return resolved.map { ITermSessionInput(worker: $0) }
    }

    deinit { worker.fence.revoke() }

    /// Terminal bytes have no picture coordinates. If a resize hides or replaces the verified
    /// window, dropping text must also prevent a later Return from submitting a partial line.
    nonisolated static func routeDuringRefit(_ event: InputEvent, windowIsLive: @autoclosure () -> Bool,
                                            apply: (InputEvent) -> Void, invalidate: () -> Void) {
        switch event {
        case .key, .text, .terminalShortcut:
            if windowIsLive() { apply(event) }
            else { invalidate() }
        default:
            break
        }
    }

    /// No key-up is emitted: the API submits bytes to the terminal, with no held OS key state.
    func apply(_ event: InputEvent, keyExtras: Bool = false) -> Bool {
        guard let value = Self.terminalInput(event, keyExtras: keyExtras) else {
            if case .text = event { invalidateInput() }
            return false
        }
        let requiresExtras = Self.requiresKeyExtras(event)
        let extrasEpoch = requiresExtras ? worker.fence.extrasEpoch : nil
        if requiresExtras, extrasEpoch == nil { return false }
        guard worker.fence.reserve() else {
            invalidateInput()
            return false
        }
        let enqueuedAt = DispatchTime.now()
        worker.queue.async { [worker, weak self] in
            defer { worker.fence.finish() }
            if let extrasEpoch, !worker.fence.allowsExtras(extrasEpoch) { return }
            guard worker.fence.isActive,
                  DispatchTime.now().uptimeNanoseconds - enqueuedAt.uptimeNanoseconds <= 250_000_000,
                  Self.ownsWindow(worker.windowID, pid: worker.pid, launchDate: worker.launchDate),
                  !IsSecureEventInputEnabled(),
                  worker.api.send(value, to: worker.target, in: worker.windowID, tty: worker.tty,
                                  fence: worker.fence, extrasEpoch: extrasEpoch) else {
                // Once delivery is uncertain, a later Return could submit partial text.
                // Close the grant on this queue before another accepted event can run.
                let changed = worker.fence.revoke()
                worker.api.close()
                if changed { Task { @MainActor [weak self] in self?.onFailure?() } }
                return
            }
        }
        return true
    }

    @discardableResult
    func setFieldInputActive(_ active: Bool) -> Bool { worker.fence.setFieldInputActive(active) }

    func revoke() {
        if worker.fence.revoke() {
            worker.queue.async { [worker] in worker.api.close() }
        }
    }

    func invalidateInput() {
        if worker.fence.revoke() {
            worker.queue.async { [worker] in worker.api.close() }
            onFailure?()
        }
    }

    private nonisolated static func ownsWindow(_ id: CGWindowID, pid: pid_t, launchDate: Date) -> Bool {
        guard let process = NSRunningApplication(processIdentifier: pid),
              !process.isTerminated, process.launchDate == launchDate,
              let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]] else {
            return false
        }
        let matches = windows.filter { $0[kCGWindowNumber as String] as? CGWindowID == id }
        return matches.count == 1 && matches.first?[kCGWindowOwnerPID as String] as? pid_t == pid
    }

    // B/F/G/H/K/N/P/T/Y. Leave Return equivalents and flow control out.
    private nonisolated static let extraControlUsages: Set<UInt16> = [0x05, 0x09, 0x0a, 0x0b, 0x0e, 0x11, 0x13, 0x17, 0x1c]

    private nonisolated static func terminalModifiers(_ modifiers: UInt64) -> UInt64 {
        modifiers & ~(CGEventFlags.maskAlphaShift.rawValue | CGEventFlags.maskNumericPad.rawValue)
    }

    nonisolated static func requiresKeyExtras(_ event: InputEvent) -> Bool {
        switch event {
        case .terminalShortcut: return true
        case .key(let usage, _, let modifiers):
            return terminalModifiers(modifiers) == CGEventFlags.maskControl.rawValue && extraControlUsages.contains(usage)
        default: return false
        }
    }

    nonisolated static func terminalInput(_ event: InputEvent, keyExtras: Bool = false) -> String? {
        switch event {
        case .terminalShortcut(let shortcut) where keyExtras:
            switch shortcut {
            case .tmuxSplitHorizontal: return "\u{02}%"
            case .tmuxSplitVertical: return "\u{02}\""
            case .tmuxNextPane: return "\u{02}o"
            }
        case .text(let text):
            // Committed text cannot submit or impersonate a terminal key.
            guard !text.isEmpty, text.utf8.count <= 8 * 1024,
                  text.unicodeScalars.allSatisfy({ scalar in
                      let value = scalar.value
                      return value >= 0x20 && !(0x7f...0x9f).contains(value)
                          && !(0x2028...0x202e).contains(value)
                  }) else {
                return nil
            }
            return text
        case .key(let usage, true, let modifiers):
            let flags = terminalModifiers(modifiers)
            if flags == CGEventFlags.maskControl.rawValue {
                switch usage {
                case 0x04, 0x06, 0x07, 0x08, 0x0f, 0x15, 0x18, 0x1a, 0x1d:
                    // HID A/C/D/E/L/R/U/W/Z correspond to terminal bytes 1/3/4/5/12/18/21/23/26.
                    return UnicodeScalar(usage - 0x03).map(String.init)
                case let extra where keyExtras && extraControlUsages.contains(extra):
                    return UnicodeScalar(usage - 0x03).map(String.init)
                default: return nil
                }
            }
            if usage == 0x2b, flags == CGEventFlags.maskShift.rawValue { return "\u{1b}[Z" }
            guard flags == 0 else { return nil }
            switch usage {
            case 0x28, 0x58: return "\r"           // Return, keypad Enter
            case 0x29: return "\u{1b}"            // Escape
            case 0x2a: return "\u{7f}"            // Backspace
            case 0x2b: return "\t"
            case 0x2c: return " "              // Space
            case 0x4a: return "\u{1b}[H"          // Home
            case 0x4b: return "\u{1b}[5~"         // Page Up
            case 0x4c: return "\u{1b}[3~"         // Forward Delete
            case 0x4d: return "\u{1b}[F"          // End
            case 0x4e: return "\u{1b}[6~"         // Page Down
            case 0x4f: return "\u{1b}[C"          // Right
            case 0x50: return "\u{1b}[D"          // Left
            case 0x51: return "\u{1b}[B"          // Down
            case 0x52: return "\u{1b}[A"          // Up
            default: return nil
            }
        default: return nil
        }
    }

    private final class Worker: @unchecked Sendable {
        let queue: DispatchQueue
        let fence: ITermInputFence
        let api: ITermLocalAPI
        let target: ITermLocalAPI.Target
        let tty: ITermTTY
        let windowID: CGWindowID
        let pid: pid_t
        let launchDate: Date

        // Mutable API state is accessed only from this worker's queue.
        init(queue: DispatchQueue, fence: ITermInputFence, api: ITermLocalAPI, target: ITermLocalAPI.Target,
             tty: ITermTTY, windowID: CGWindowID, pid: pid_t, launchDate: Date) {
            self.queue = queue
            self.fence = fence
            self.api = api
            self.target = target
            self.tty = tty
            self.windowID = windowID
            self.pid = pid
            self.launchDate = launchDate
        }
    }
}

/// Read only local terminal attributes. The canonical/no-echo test is the one iTerm
/// uses for tty password input, and still permits TUIs such as Claude Code in raw mode.
struct ITermTTY {
    private let path: String

    init?(path: String) {
        let prefix = "/dev/ttys"
        let suffix = path.utf8.dropFirst(prefix.utf8.count)
        guard path.hasPrefix(prefix), (1...5).contains(suffix.count),
              suffix.allSatisfy({ (48...57).contains($0) }) else { return nil }
        self.path = path
    }

    var acceptsInput: Bool {
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_NOCTTY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        var info = stat()
        var attributes = termios()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(),
              (info.st_mode & S_IFMT) == S_IFCHR,
              tcgetattr(fd, &attributes) == 0 else { return false }
        return attributes.c_lflag & tcflag_t(ECHO) != 0 || attributes.c_lflag & tcflag_t(ICANON) == 0
    }
}

/// The main actor revokes the fence while the serial worker performs read-only checks.
/// Only the final nonblocking send can hold the lock, so Stop never waits on a response.
final class ITermInputFence: @unchecked Sendable {
    private let lock = NSLock()
    private let canDispatch: @Sendable () -> Bool
    private var active = true
    private var pending = 0
    private var fieldInputActive = false
    private var fieldEpoch: UInt64 = 0

    init(canDispatch: @escaping @Sendable () -> Bool = { true }) {
        self.canDispatch = canDispatch
    }

    var isActive: Bool { lock.withLock { active && canDispatch() } }

    var extrasEpoch: UInt64? { lock.withLock { fieldInputActive ? nil : fieldEpoch } }

    func allowsExtras(_ epoch: UInt64) -> Bool { lock.withLock { !fieldInputActive && epoch == fieldEpoch } }

    func setFieldInputActive(_ active: Bool) -> Bool {
        lock.withLock {
            guard active != fieldInputActive else { return false }
            fieldInputActive = active
            fieldEpoch &+= 1
            return true
        }
    }

    func reserve() -> Bool {
        lock.withLock {
            guard active, canDispatch(), pending < 16 else { return false }
            pending += 1
            return true
        }
    }

    func finish() { lock.withLock { pending -= 1 } }
    @discardableResult
    func revoke() -> Bool {
        lock.withLock {
            guard active else { return false }
            active = false
            return true
        }
    }

    func send(extrasEpoch: UInt64? = nil, onSkip: (() -> Void)? = nil, _ nonblockingWrite: () -> Bool) -> Bool {
        lock.withLock {
            guard active && canDispatch() else { return false }
            if let extrasEpoch, fieldInputActive || extrasEpoch != fieldEpoch {
                onSkip?()
                return false
            }
            return nonblockingWrite()
        }
    }
}
