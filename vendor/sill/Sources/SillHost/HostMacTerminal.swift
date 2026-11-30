import Foundation
import Network
import os
import StreamProtocol

/// The Mac owns the PTY. A negotiated paired owner can detach its current viewer and return later.
@MainActor
final class HostMacTerminal {
    struct ResumeOwner: Hashable {
        let fingerprint: Data
        let pairedAt: Double
    }

    private enum SessionKey: Hashable {
        case legacy(UUID)
        case persistent(ResumeOwner, UUID)
    }

    private final class Attachment {
        let connection: NWConnection
        let id: UUID
        let authorized: @Sendable () -> Bool
        let allowed: () -> Bool
        let live = OSAllocatedUnfairLock(initialState: true)
        var replay: [Data]
        var opened = false
        var pendingOutput: Data?

        init(connection: NWConnection, id: UUID, replay: [Data],
             authorized: @escaping @Sendable () -> Bool, allowed: @escaping () -> Bool) {
            self.connection = connection
            self.id = id
            self.replay = replay
            self.authorized = authorized
            self.allowed = allowed
        }

        var stillLive: @Sendable () -> Bool {
            let live = live, authorized = authorized
            return { live.withLock { $0 } && authorized() }
        }
    }

    private final class Session {
        let key: SessionKey
        let resumeOwner: ResumeOwner?
        let process: MacTerminalProcess
        var attachment: Attachment?
        var detachedUntil: ContinuousClock.Instant?
        var filter = MacTerminal.OutputFilter()
        var history: [Data] = []
        var historyBytes = 0
        var pump: Task<Void, Never>?

        init(key: SessionKey, resumeOwner: ResumeOwner?, process: MacTerminalProcess) {
            self.key = key
            self.resumeOwner = resumeOwner
            self.process = process
        }

        func remember(_ bytes: Data) {
            guard resumeOwner != nil else { return }
            // Filtered reads end on complete UTF-8 and VT boundaries. Keep each record
            // whole so trimming the oldest frame cannot expose a partial leading sequence.
            if let last = history.last, last.count + bytes.count <= MacTerminal.maxChunkBytes {
                history[history.count - 1].append(bytes)
            } else {
                history.append(bytes)
            }
            historyBytes += bytes.count
            while historyBytes > 256 * 1024 || history.count > 64 {
                historyBytes -= history.removeFirst().count
            }
        }
    }

    private let server: StreamServer
    private let countChanged: (Int) -> Void
    private let detachedLifetime: Duration
    private let now: () -> ContinuousClock.Instant
    private var sessions: [SessionKey: Session] = [:]
    private var attachments: [ObjectIdentifier: Session] = [:]

    init(server: StreamServer, detachedLifetime: Duration = .seconds(30 * 60),
         now: @escaping () -> ContinuousClock.Instant = { .now },
         countChanged: @escaping (Int) -> Void) {
        self.server = server
        self.detachedLifetime = detachedLifetime
        self.now = now
        self.countChanged = countChanged
    }

    func receive(_ frame: MacTerminal.Frame, from connection: NWConnection,
                 resumableOwner: ResumeOwner? = nil,
                 live: @escaping @Sendable () -> Bool, allowed: @escaping () -> Bool) {
        let owner = ObjectIdentifier(connection)
        guard live(), allowed() else { return }
        switch frame.command {
        case let .open(columns, rows):
            reapExpired()
            let legacy = resumableOwner.flatMap { pairing in
                sessions.values.first {
                    if case .legacy = $0.key { return $0.resumeOwner == pairing }
                    return false
                }
            }
            attach(legacy, key: .legacy(UUID()), pairing: resumableOwner, id: frame.id,
                   to: connection, columns: columns, rows: rows, live: live, allowed: allowed)
        case let .start(token, columns, rows), let .reattach(token, columns, rows):
            guard let resumableOwner else { return }
            reapExpired()
            let key = SessionKey.persistent(resumableOwner, token)
            let existing = sessions[key]
            if case .reattach = frame.command, existing == nil {
                server.sendMacTerminalEnded(.missing, id: frame.id, to: connection)
                return
            }
            if case .start = frame.command, let existing {
                if existing.attachment?.connection !== connection || existing.attachment?.id != frame.id {
                    server.sendMacTerminalEnded(.busy, id: frame.id, to: connection)
                }
                return
            }
            attach(existing, key: key, pairing: resumableOwner, id: frame.id,
                   to: connection, columns: columns, rows: rows, live: live, allowed: allowed)
        case let .input(bytes):
            guard let session = current(owner, id: frame.id), session.attachment?.opened == true else { return }
            if !session.process.appendInput(bytes) { finish(session, reason: .failed) }
        case let .resize(columns, rows):
            guard let session = current(owner, id: frame.id) else { return }
            if !session.process.resize(columns: columns, rows: rows) { finish(session, reason: .failed) }
        case .detach:
            if let session = current(owner, id: frame.id) {
                if session.resumeOwner != nil { detach(session, reason: .paused) }
                else { finish(session, reason: .exited) }
            }
        case .close:
            if let session = current(owner, id: frame.id) { finish(session, reason: .exited) }
        case .opened, .output, .ended:
            return
        }
    }

    private func attach(_ existing: Session?, key: SessionKey, pairing: ResumeOwner?, id: UUID,
                        to connection: NWConnection, columns: Int, rows: Int,
                        live: @escaping @Sendable () -> Bool, allowed: @escaping () -> Bool) {
        let route = ObjectIdentifier(connection)
        if let previous = attachments[route] {
            if previous.attachment?.stillLive() != true || previous.attachment?.allowed() != true {
                disconnect(route)
            } else if previous.attachment?.id == id {
                return
            } else if previous !== existing {
                server.sendMacTerminalEnded(.busy, id: id, to: connection)
                return
            }
        }

        let session: Session
        if let existing {
            detach(existing, reason: .disconnected)
            guard existing.process.resize(columns: columns, rows: rows) else {
                finish(existing, reason: .failed)
                server.sendMacTerminalEnded(.failed, id: id, to: connection)
                return
            }
            session = existing
        } else {
            guard sessions.count < 4 else {
                server.sendMacTerminalEnded(.busy, id: id, to: connection)
                return
            }
            guard let process = MacTerminalProcess(columns: columns, rows: rows) else {
                server.sendMacTerminalEnded(.failed, id: id, to: connection)
                return
            }
            session = Session(key: key, resumeOwner: pairing, process: process)
            sessions[key] = session
            countChanged(sessions.count)
        }
        session.detachedUntil = nil
        session.attachment = Attachment(connection: connection, id: id, replay: session.history,
                                         authorized: live, allowed: allowed)
        attachments[route] = session
        if session.pump == nil {
            session.pump = Task { [weak self, weak session] in
                guard let self, let session else { return }
                await self.pump(session)
            }
        }
    }

    private func reapExpired() {
        let instant = now()
        for session in Array(sessions.values) {
            if let deadline = session.detachedUntil, instant >= deadline {
                finish(session, reason: .exited)
            }
        }
    }

    private func current(_ owner: ObjectIdentifier, id: UUID) -> Session? {
        guard let session = attachments[owner], let attachment = session.attachment,
              attachment.id == id, attachment.authorized(), attachment.allowed() else { return nil }
        return session
    }

    func disconnect(_ owner: ObjectIdentifier) {
        guard let session = attachments[owner] else { return }
        if session.resumeOwner != nil { detach(session, reason: .disconnected) }
        else { finish(session, reason: .disconnected) }
    }

    func detachAll(reason: MacTerminal.EndReason) {
        for session in Array(sessions.values) where session.attachment != nil {
            if session.resumeOwner != nil { detach(session, reason: reason) }
            else { finish(session, reason: reason) }
        }
    }

    func revoke(_ fingerprint: Data) {
        for session in Array(sessions.values) where session.resumeOwner?.fingerprint == fingerprint {
            finish(session, reason: .unavailable)
        }
    }

    func stop(_ owner: ObjectIdentifier, reason: MacTerminal.EndReason) {
        if let session = attachments[owner] { finish(session, reason: reason) }
    }

    func stopAll(reason: MacTerminal.EndReason) {
        for session in Array(sessions.values) { finish(session, reason: reason) }
    }

    private func detach(_ session: Session, reason: MacTerminal.EndReason) {
        guard let attachment = session.attachment else { return }
        attachment.live.withLock { $0 = false }
        attachments[ObjectIdentifier(attachment.connection)] = nil
        session.attachment = nil
        session.detachedUntil = now().advanced(by: detachedLifetime)
        session.process.discardPendingInput()
        server.sendMacTerminalEnded(reason, id: attachment.id, to: attachment.connection)
    }

    private func finish(_ session: Session, reason: MacTerminal.EndReason) {
        guard sessions.removeValue(forKey: session.key) === session else { return }
        detach(session, reason: reason)
        session.pump?.cancel()
        session.process.stop()
        countChanged(sessions.count)
    }

    private func pump(_ session: Session) async {
        while sessions[session.key] === session, !Task.isCancelled {
            if let attachment = session.attachment {
                if !attachment.stillLive() || !attachment.allowed() {
                    disconnect(ObjectIdentifier(attachment.connection))
                    continue
                }
                // Replay is sent while a resumed viewer still has input disabled. Opened is the
                // boundary after which new terminal replies and keyboard input are accepted.
                let command: MacTerminal.Command?
                if let first = attachment.replay.first { command = .output(first) }
                else if !attachment.opened { command = .opened }
                else { command = nil }
                if let command {
                    let result = await server.sendMacTerminal(.init(id: attachment.id, command: command),
                                                              to: attachment.connection, live: attachment.stillLive)
                    guard sessions[session.key] === session else { return }
                    if session.attachment === attachment {
                        switch result {
                        case .sent:
                            if !attachment.replay.isEmpty { attachment.replay.removeFirst() }
                            else { attachment.opened = true }
                        case .deferred: break
                        case .closed: disconnect(ObjectIdentifier(attachment.connection))
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(20))
                    continue
                }
                guard session.process.drainInput() else { finish(session, reason: .failed); return }
                if attachment.pendingOutput == nil {
                    if readOutput(session, attached: attachment) == .ended { return }
                }
                if let data = attachment.pendingOutput {
                    let result = await server.sendMacTerminal(.init(id: attachment.id, command: .output(data)),
                                                              to: attachment.connection, live: attachment.stillLive)
                    guard sessions[session.key] === session else { return }
                    if session.attachment === attachment {
                        switch result {
                        case .sent: attachment.pendingOutput = nil
                        case .deferred: break
                        case .closed: disconnect(ObjectIdentifier(attachment.connection))
                        }
                    }
                }
            } else {
                if let deadline = session.detachedUntil, now() >= deadline {
                    finish(session, reason: .exited)
                    return
                }
                // Drain without a viewer so commands continue running. Only bounded filtered
                // history survives, and it stays in this Mac process's memory.
                for _ in 0..<16 {
                    let result = readOutput(session, attached: nil)
                    if result == .ended { return }
                    if result == .idle { break }
                }
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private enum ReadResult { case idle, bytes, ended }

    private func readOutput(_ session: Session, attached: Attachment?) -> ReadResult {
        switch session.process.readOutput() {
        case .idle:
            return .idle
        case let .bytes(data):
            let output = session.filter.filter(data)
            if !output.isEmpty {
                let bytes = Data(output)
                session.remember(bytes)
                attached?.pendingOutput = bytes
            }
        case .ended:
            finish(session, reason: .exited)
            return .ended
        }
        return .bytes
    }
}
