import Darwin
import Foundation
import MacTerminalBridge
import StreamProtocol

/// The Mac's PTY master. All I/O on the main actor is nonblocking and bounded.
@MainActor
final class MacTerminalProcess {
    enum Output {
        case idle
        case bytes(Data)
        case ended
        case failed
    }

    private var master: Int32
    private var pid: pid_t
    private var waitingInput = Data()
    private let maxInputBytes = 8 * MacTerminal.maxChunkBytes

    convenience init?(columns: Int, rows: Int) {
        let home = NSHomeDirectory()
        let user = NSUserName()
        let shell = MacTerminalShell.resolve()
        self.init(columns: columns, rows: rows, executable: shell.executable, arguments: shell.arguments, environment: [
            "HOME=\(home)", "USER=\(user)", "LOGNAME=\(user)", "LANG=en_US.UTF-8",
            "TERM=xterm-256color", "SHELL=\(shell.executable)", "PATH=/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        ], directory: home)
    }

    init?(columns: Int, rows: Int, executable: String, arguments: [String], environment: [String], directory: String) {
        var arguments = arguments.map { value in value.withCString { strdup($0) } }
        var environment = environment.map { value in value.withCString { strdup($0) } }
        defer {
            for pointer in arguments { free(pointer) }
            for pointer in environment { free(pointer) }
        }
        guard arguments.allSatisfy({ $0 != nil }), environment.allSatisfy({ $0 != nil }) else { return nil }
        arguments.append(nil)
        environment.append(nil)

        var fd: Int32 = -1
        let child = appshare_open_pty(&fd, executable, &arguments, &environment, directory, UInt16(columns), UInt16(rows))
        guard child > 0, fd >= 0 else { return nil }
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
            Self.retire(fd, child)
            return nil
        }
        master = fd
        pid = child
    }

    deinit { if master >= 0 { Self.retire(master, pid) } }

    func appendInput(_ bytes: Data) -> Bool {
        guard master >= 0, waitingInput.count + bytes.count <= maxInputBytes else { return false }
        waitingInput.append(bytes)
        return drainInput()
    }

    func drainInput() -> Bool {
        guard !waitingInput.isEmpty else { return true }
        let sent = waitingInput.withUnsafeBytes { Darwin.write(master, $0.baseAddress, $0.count) }
        if sent < 0 { return errno == EAGAIN || errno == EINTR }
        waitingInput.removeFirst(sent)
        return true
    }

    func discardPendingInput() { waitingInput.removeAll(keepingCapacity: false) }

    func resize(columns: Int, rows: Int) -> Bool {
        master >= 0 && appshare_resize_pty(master, UInt16(columns), UInt16(rows)) == 0
    }

    func readOutput() -> Output {
        // A complete VT sequence can begin in the preceding read.
        var bytes = Data(count: MacTerminal.maxChunkBytes - MacTerminal.OutputFilter.maxSequenceBytes)
        let count = bytes.withUnsafeMutableBytes { Darwin.read(master, $0.baseAddress, $0.count) }
        if count < 0 && (errno == EAGAIN || errno == EINTR) { return .idle }
        if count < 0 { return .failed }
        guard count > 0 else { return .ended }
        bytes.removeLast(bytes.count - count)
        return .bytes(bytes)
    }

    func stop() {
        guard master >= 0 else { return }
        let fd = master
        let child = pid
        master = -1
        pid = 0
        waitingInput.removeAll()
        Self.retire(fd, child)
    }

    // Stop jobs still in the terminal's login session before the host can exit. A command
    // that deliberately starts its own session is outside the lifetime of this PTY.
    nonisolated private static func retire(_ fd: Int32, _ child: pid_t) {
        appshare_end_pty(fd, child)
        DispatchQueue.global(qos: .utility).async {
            while waitpid(child, nil, 0) < 0 && errno == EINTR {}
        }
    }
}
