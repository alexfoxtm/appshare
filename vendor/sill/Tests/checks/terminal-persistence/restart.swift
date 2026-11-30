import Darwin
import Foundation
import MacTerminalBridge
import StreamProtocol

private typealias IPC = MacTerminalKeeperIPC

@main struct RestartCheck {
    @MainActor static func main() throws {
        let arguments = CommandLine.arguments
        precondition(IPC.requirement != nil, "Invalid production signing requirement")
        if arguments[1] == "keeper" { exit(serve()) }
        if arguments[1] == "broker" {
            initialBroker(session: UUID(uuidString: arguments[2])!, abrupt: arguments[3] == "abrupt")
            return
        }
        let root = URL(fileURLWithPath: arguments[1], isDirectory: true).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        precondition(FileManager.default.changeCurrentDirectoryPath(root.path))
        let keeper = try child(["keeper"], in: root)
        defer {
            if keeper.isRunning { keeper.terminate() }
            keeper.waitUntilExit()
        }

        for abrupt in [false, true] {
            let token = UUID()
            let broker = try child(["broker", token.uuidString, abrupt ? "abrupt" : "normal"], in: root)
            broker.waitUntilExit()
            precondition(broker.terminationStatus == (abrupt ? SIGKILL : 0))
            let fd = connect()
            let key = shell(token)
            let wrongOwner = shell(token, peer: 3)
            let wrongEpoch = shell(token, pairedAt: 2)
            let wrongHost = shell(token, host: 4)
            for other in [wrongOwner, wrongEpoch, wrongHost] {
                precondition(rpc(.init(operation: .reattach, shell: other, grid: [80, 24]), fd).result == .missing)
            }
            let attachment = rpc(.init(operation: .reattach, shell: key, grid: [100, 30]), fd)
            precondition(attachment.result == .ok)
            let previous = text(attachment)
            let prefix = "fixture-original:"
            guard let anchor = previous.range(of: prefix),
                  let pid = Int32(previous[anchor.upperBound...].prefix(while: \.isNumber)) else {
                preconditionFailure("Replay lost the original synthetic output")
            }
            precondition(!previous.contains("fixture-osc"))
            let lease = attachment.lease!
            precondition(rpc(.init(operation: .input, shell: key, lease: UUID(), bytes: Data([3])), fd).result == .failed)
            let newText = "fixture-current"
            precondition(rpc(.init(operation: .input, shell: key, lease: lease, bytes: Data((newText + "\n").utf8)), fd).result == .ok)
            waitForOutput("\(newText):\(pid)", shell: key, lease: lease, fd: fd)
            if abrupt {
                precondition(rpc(.init(operation: .revoke, host: key.host, peer: key.peer), fd).count == 0)
            } else {
                precondition(rpc(.init(operation: .end, shell: key, lease: lease), fd).count == 0)
            }
            precondition(rpc(.init(operation: .reattach, shell: key, grid: [80, 24]), fd).result == .missing)
            wait { kill(pid, 0) == -1 && errno == ESRCH }
            close(fd)
        }

        let fd = connect()
        let expiring = shell(UUID())
        let opened = rpc(.init(operation: .start, shell: expiring, grid: [80, 24]), fd)
        precondition(opened.count == 1)
        close(fd)
        let observe = connect()
        precondition(rpc(.init(operation: .status), observe).count == 1)
        close(observe)
        try Data("1799".utf8).write(to: root.appendingPathComponent("clock"), options: .atomic)
        let check = connect()
        let pairings = [Base64URL.encode(expiring.peer): expiring.pairedAt]
        precondition(rpc(.init(operation: .reconcile, host: expiring.host, pairings: pairings), check).count == 1)
        close(check)
        try Data("1801".utf8).write(to: root.appendingPathComponent("clock"), options: .atomic)
        let afterExpiry = connect()
        precondition(rpc(.init(operation: .reattach, shell: expiring, grid: [80, 24]), afterExpiry).result == .missing)
        let invalidated = shell(UUID())
        precondition(rpc(.init(operation: .start, shell: invalidated, grid: [80, 24]), afterExpiry).count == 1)
        let staleEpoch = [Base64URL.encode(invalidated.peer): invalidated.pairedAt + 1]
        precondition(rpc(.init(operation: .reconcile, host: invalidated.host, pairings: staleEpoch), afterExpiry).count == 0)
        precondition(rpc(.init(operation: .reattach, shell: invalidated, grid: [80, 24]), afterExpiry).result == .missing)
        close(afterExpiry)
        print("PASS actual PTY across graceful and SIGKILL broker restart, replay, exact owner and lease, End, revoke and original idle deadline")
    }

    @MainActor private static func serve() -> Int32 {
        let clock = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("clock")
        let keeper = MacTerminalKeeper(now: {
            let seconds = (try? String(contentsOf: clock, encoding: .utf8)).flatMap(Int64.init) ?? 0
            return .now + .seconds(seconds)
        }, makeProcess: { columns, rows in
            let script = #"stty -echo; while IFS= read -r line; do printf '\033]52;fixture-osc\007%s:%s\n' "$line" "$$"; done"#
            return MacTerminalProcess(columns: columns, rows: rows, executable: "/bin/sh",
                                      arguments: ["sh", "-c", script], environment: ["PATH=/bin:/usr/bin", "TERM=xterm-256color"],
                                      directory: FileManager.default.currentDirectoryPath)
        })
        var gate: Int32 = -1
        let listener = appshare_terminal_listen(".", "./pty", &gate)
        precondition(listener >= 0)
        defer { unlink("./pty"); close(listener); close(gate) }
        // The fixture is unsigned. Production requires this kernel proof plus its Apple signing requirement.
        return keeper.serve(listener: listener, trust: peerToken)
    }

    private static func initialBroker(session: UUID, abrupt: Bool) {
        let fd = connect()
        let key = shell(session)
        let started = rpc(.init(operation: .start, shell: key, grid: [80, 24]), fd)
        let lease = started.lease!
        precondition(rpc(.init(operation: .input, shell: key, lease: lease, bytes: Data("fixture-original\n".utf8)), fd).result == .ok)
        waitForOutput("fixture-original:", shell: key, lease: lease, fd: fd)
        if abrupt { kill(getpid(), SIGKILL) }
        else { precondition(rpc(.init(operation: .detach, shell: key, lease: lease), fd).result == .ok) }
        close(fd)
    }

    private static func child(_ args: [String], in directory: URL) throws -> Process {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = args
        child.currentDirectoryURL = directory
        try child.run()
        return child
    }

    private static func connect() -> Int32 {
        var fd: Int32 = -1
        wait { fd = appshare_terminal_connect("./pty"); return fd >= 0 }
        precondition(peerToken(fd))
        precondition(!IPC.trusted(fd), "An unsigned broker passed production's signing gate")
        return fd
    }

    private static func peerToken(_ fd: Int32) -> Bool {
        var token = audit_token_t()
        return appshare_terminal_peer(fd, &token, UInt32(MemoryLayout.size(ofValue: token))) != 0
    }

    private static func shell(_ id: UUID, host: UInt8 = 1, peer: UInt8 = 2, pairedAt: Double = 1) -> IPC.Shell {
        .init(host: Data(repeating: host, count: 32), peer: Data(repeating: peer, count: 32), pairedAt: pairedAt, session: id)
    }

    private static func rpc(_ request: IPC.Request, _ fd: Int32) -> IPC.Reply {
        precondition(IPC.send(request, to: fd))
        guard let reply = IPC.receive(IPC.Reply.self, from: fd) else { preconditionFailure("Keeper IPC failed") }
        return reply
    }

    private static func text(_ reply: IPC.Reply) -> String {
        String(decoding: reply.output.reduce(into: Data()) { $0.append($1) }, as: UTF8.self)
    }

    private static func waitForOutput(_ marker: String, shell: IPC.Shell, lease: UUID, fd: Int32) {
        var output = ""
        wait {
            output += text(rpc(.init(operation: .pull, shell: shell, lease: lease), fd))
            return output.contains(marker)
        }
    }

    private static func wait(_ condition: () -> Bool, line: UInt = #line) {
        let deadline = ContinuousClock.now + .seconds(4)
        while !condition() && ContinuousClock.now < deadline { usleep(20_000) }
        precondition(.now < deadline, "Keeper fixture timed out", line: line)
    }
}
