import Foundation
import Network
import os
import StreamProtocol

/// An optional terminal is separate from the active window. The connection and terminal ID own it.
@MainActor
final class HostMacTerminal {
    private final class Session {
        let connection: NWConnection
        let id: UUID
        let process: MacTerminalProcess
        let authorized: @Sendable () -> Bool
        let live = OSAllocatedUnfairLock(initialState: true)
        var pump: Task<Void, Never>?

        init(connection: NWConnection, id: UUID, process: MacTerminalProcess, authorized: @escaping @Sendable () -> Bool) {
            self.connection = connection
            self.id = id
            self.process = process
            self.authorized = authorized
        }
    }

    private let server: StreamServer
    private let countChanged: (Int) -> Void
    private var sessions: [ObjectIdentifier: Session] = [:]

    init(server: StreamServer, countChanged: @escaping (Int) -> Void) {
        self.server = server
        self.countChanged = countChanged
    }

    func receive(_ frame: MacTerminal.Frame, from connection: NWConnection,
                 live: @escaping @Sendable () -> Bool, allowed: @escaping () -> Bool) {
        let owner = ObjectIdentifier(connection)
        guard live(), allowed() else { return }
        switch frame.command {
        case let .open(columns, rows):
            if let previous = sessions[owner], !previous.authorized() {
                stop(owner, reason: .unavailable)
            }
            if sessions[owner]?.id == frame.id { return }
            guard sessions[owner] == nil, sessions.count < 4 else {
                server.sendMacTerminalEnded(.busy, id: frame.id, to: connection)
                return
            }
            guard let process = MacTerminalProcess(columns: columns, rows: rows) else {
                server.sendMacTerminalEnded(.failed, id: frame.id, to: connection)
                return
            }
            let session = Session(connection: connection, id: frame.id, process: process, authorized: live)
            sessions[owner] = session
            countChanged(sessions.count)
            session.pump = Task { [weak self, weak session] in
                guard let self, let session else { return }
                await self.pump(session, owner: owner, allowed: allowed)
            }
        case let .input(bytes):
            guard let session = sessions[owner], session.id == frame.id, session.authorized() else { return }
            if !session.process.appendInput(bytes) { stop(owner, reason: .failed) }
        case let .resize(columns, rows):
            guard let session = sessions[owner], session.id == frame.id, session.authorized() else { return }
            if !session.process.resize(columns: columns, rows: rows) { stop(owner, reason: .failed) }
        case .close:
            if sessions[owner]?.id == frame.id { stop(owner, reason: .exited) }
        case .opened, .output, .ended:
            return
        }
    }

    func stop(_ owner: ObjectIdentifier, reason: MacTerminal.EndReason) {
        guard let session = sessions.removeValue(forKey: owner) else { return }
        session.live.withLock { $0 = false }
        session.pump?.cancel()
        session.process.stop()
        countChanged(sessions.count)
        server.sendMacTerminalEnded(reason, id: session.id, to: session.connection)
    }

    func stopAll(reason: MacTerminal.EndReason) {
        for owner in Array(sessions.keys) { stop(owner, reason: reason) }
    }

    private func pump(_ session: Session, owner: ObjectIdentifier, allowed: () -> Bool) async {
        let live = session.live
        let authorized = session.authorized
        let stillLive: @Sendable () -> Bool = { live.withLock { $0 } && authorized() }
        guard !Task.isCancelled, stillLive(), allowed() else {
            if sessions[owner] === session { stop(owner, reason: .unavailable) }
            return
        }
        let opened = MacTerminal.Frame(id: session.id, command: .opened)
        guard await server.sendMacTerminal(opened, to: session.connection, live: stillLive) == .sent else {
            if sessions[owner] === session { stop(owner, reason: .unavailable) }
            return
        }
        var pendingOutput: Data?
        var filter = MacTerminal.OutputFilter()
        while sessions[owner] === session, !Task.isCancelled, stillLive(), allowed() {
            guard session.process.drainInput() else { stop(owner, reason: .failed); return }
            if pendingOutput == nil {
                switch session.process.readOutput() {
                case .idle: break
                case let .bytes(data):
                    let output = filter.filter(data)
                    if !output.isEmpty { pendingOutput = Data(output) }
                case .ended: stop(owner, reason: .exited); return
                }
            }
            if let data = pendingOutput {
                let output = MacTerminal.Frame(id: session.id, command: .output(data))
                switch await server.sendMacTerminal(output, to: session.connection, live: stillLive) {
                case .sent:
                    pendingOutput = nil
                case .deferred:
                    break
                case .closed:
                    if sessions[owner] === session { stop(owner, reason: .disconnected) }
                    return
                }
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        if sessions[owner] === session { stop(owner, reason: .unavailable) }
    }
}
