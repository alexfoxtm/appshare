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
        let keeperFence = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)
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
            let live = live, authorized = authorized, keeperFence = keeperFence
            return {
                live.withLock { $0 } && authorized() && keeperFence.withLock { deadline in
                    deadline.map { ContinuousClock.now < $0 } ?? true
                }
            }
        }

        func refreshKeeperFence() { keeperFence.withLock { $0 = .now + .seconds(25) } }
    }

    private final class Session {
        let key: SessionKey
        let resumeOwner: ResumeOwner?
        let process: MacTerminalProcess?
        let kept: (shell: MacTerminalKeeperIPC.Shell, lease: UUID)?
        var attachment: Attachment?
        var detachedUntil: ContinuousClock.Instant?
        var filter = MacTerminal.OutputFilter()
        var history: [Data] = []
        var historyBytes = 0
        var pump: Task<Void, Never>?

        init(key: SessionKey, resumeOwner: ResumeOwner?, process: MacTerminalProcess? = nil,
             kept: (MacTerminalKeeperIPC.Shell, UUID)? = nil) {
            self.key = key
            self.resumeOwner = resumeOwner
            self.process = process
            self.kept = kept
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
    private let keeper: MacTerminalKeeperClient?
    private var keeperCount = 0
    private var keeperStatusTask: Task<Void, Never>?
    private var openingKeptShell = false
    private var sessions: [SessionKey: Session] = [:]
    private var attachments: [ObjectIdentifier: Session] = [:]

    init(server: StreamServer, detachedLifetime: Duration = .seconds(30 * 60),
         now: @escaping () -> ContinuousClock.Instant = { .now },
         keeper: MacTerminalKeeperClient? = nil,
         countChanged: @escaping (Int) -> Void) {
        self.server = server
        self.detachedLifetime = detachedLifetime
        self.now = now
        self.keeper = keeper
        self.countChanged = countChanged
    }

    func receive(_ frame: MacTerminal.Frame, from connection: NWConnection,
                 resumableOwner: ResumeOwner? = nil, hostIdentity: Data? = nil,
                 live: @escaping @Sendable () -> Bool, allowed: @escaping () -> Bool) async {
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
            if let keeper {
                guard let hostIdentity else { return }
                let shell = MacTerminalKeeperIPC.Shell(host: hostIdentity, peer: resumableOwner.fingerprint,
                                                      pairedAt: resumableOwner.pairedAt, session: token)
                let opens: Bool
                if case .start = frame.command { opens = true } else { opens = false }
                await attachKept(keeper, shell: shell, key: key, pairing: resumableOwner, start: opens,
                                 id: frame.id, to: connection, grid: [columns, rows], live: live, allowed: allowed)
                return
            }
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
            if let kept = session.kept {
                await sendKept(.init(operation: .input, shell: kept.shell, lease: kept.lease, bytes: bytes), for: session)
            } else if session.process?.appendInput(bytes) != true { finish(session, reason: .failed) }
        case let .resize(columns, rows):
            guard let session = current(owner, id: frame.id) else { return }
            if let kept = session.kept {
                await sendKept(.init(operation: .resize, shell: kept.shell, lease: kept.lease, grid: [columns, rows]), for: session)
            } else if session.process?.resize(columns: columns, rows: rows) != true { finish(session, reason: .failed) }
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

    private func attachKept(_ keeper: MacTerminalKeeperClient, shell: MacTerminalKeeperIPC.Shell,
                            key: SessionKey, pairing: ResumeOwner, start: Bool, id: UUID, to connection: NWConnection,
                            grid: [Int], live: @escaping @Sendable () -> Bool, allowed: @escaping () -> Bool) async {
        let route = ObjectIdentifier(connection)
        if let attached = attachments[route] {
            if attached.attachment?.stillLive() != true || attached.attachment?.allowed() != true {
                disconnect(route)
            } else if attached.attachment?.id == id { return }
            else if attached.key != key || start {
                server.sendMacTerminalEnded(.busy, id: id, to: connection)
                return
            }
        }
        guard !openingKeptShell, !start || ownedCount < 4 else {
            server.sendMacTerminalEnded(.busy, id: id, to: connection)
            return
        }
        openingKeptShell = true
        defer { openingKeptShell = false }
        if !start, let previous = sessions[key] { detach(previous, reason: .disconnected) }
        let reply = await keeper.request(.init(operation: start ? .start : .reattach, shell: shell, grid: grid), live: live)
        if let reply { updateKeeperCount(reply.count) }
        guard live(), allowed(), attachments[route] == nil else {
            if let lease = reply?.lease { keeper.enqueue(.init(operation: .detach, shell: shell, lease: lease)) }
            return
        }
        guard let reply, reply.result == .ok, let lease = reply.lease else {
            let reason: MacTerminal.EndReason
            switch reply?.result {
            case .missing: reason = .missing
            case .busy: reason = .busy
            default: reason = .failed
            }
            server.sendMacTerminalEnded(reason, id: id, to: connection)
            return
        }
        let session = Session(key: key, resumeOwner: pairing, kept: (shell, lease))
        sessions[key] = session
        installAttachment(session, to: connection, id: id, replay: reply.output, live: live, allowed: allowed)
    }

    private func sendKept(_ request: MacTerminalKeeperIPC.Request, for session: Session) async {
        guard let attachment = session.attachment else { return }
        let reply = await keeper?.request(request, live: attachment.stillLive)
        guard session.attachment === attachment else { return }
        if let reply { updateKeeperCount(reply.count) }
        if reply?.result == .ok { attachment.refreshKeeperFence() }
        else { disconnect(ObjectIdentifier(attachment.connection)) }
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
            guard existing.process?.resize(columns: columns, rows: rows) == true else {
                finish(existing, reason: .failed)
                server.sendMacTerminalEnded(.failed, id: id, to: connection)
                return
            }
            session = existing
            // A detached PTY can already have output ready when the viewer arrives.
            for _ in 0..<64 {
                let result = readOutput(session, attached: nil)
                if result == .ended {
                    let reason: MacTerminal.EndReason
                    if case .persistent = session.key { reason = .missing } else { reason = .exited }
                    server.sendMacTerminalEnded(reason, id: id, to: connection)
                    return
                }
                if result == .idle { break }
            }
        } else {
            guard ownedCount < 4, !openingKeptShell else {
                server.sendMacTerminalEnded(.busy, id: id, to: connection)
                return
            }
            guard let process = MacTerminalProcess(columns: columns, rows: rows) else {
                server.sendMacTerminalEnded(.failed, id: id, to: connection)
                return
            }
            session = Session(key: key, resumeOwner: pairing, process: process)
            sessions[key] = session
            countChanged(ownedCount)
        }
        installAttachment(session, to: connection, id: id, replay: session.history, live: live, allowed: allowed)
    }

    private var ownedCount: Int { keeperCount + sessions.values.filter { $0.kept == nil }.count }

    private func updateKeeperCount(_ count: Int) {
        guard keeperCount != count else { return }
        keeperCount = count
        countChanged(ownedCount)
        if count == 0 {
            keeperStatusTask?.cancel()
            keeperStatusTask = nil
        } else if keeperStatusTask == nil, let keeper {
            keeperStatusTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled, self != nil else { return }
                    if let reply = await keeper.request(.init(operation: .status)) {
                        self?.updateKeeperCount(reply.count)
                    }
                }
            }
        }
    }

    func reconcileKeeper(host: Data?, pairings: [String: Double], enabled: Bool) async {
        guard let keeper else { return }
        let request: MacTerminalKeeperIPC.Request
        if enabled, let host { request = .init(operation: .reconcile, host: host, pairings: pairings) }
        else { request = .init(operation: .clear) }
        if let reply = await keeper.request(request) { updateKeeperCount(reply.count) }
    }

    private func admin(_ request: MacTerminalKeeperIPC.Request, on keeper: MacTerminalKeeperClient) {
        keeper.enqueue(request, received: { [weak self] reply in
            DispatchQueue.main.async { [weak self] in
                if let reply { self?.updateKeeperCount(reply.count) }
            }
        })
    }

    private func installAttachment(_ session: Session, to connection: NWConnection, id: UUID, replay: [Data],
                                   live: @escaping @Sendable () -> Bool, allowed: @escaping () -> Bool) {
        session.detachedUntil = nil
        let attachment = Attachment(connection: connection, id: id, replay: replay, authorized: live, allowed: allowed)
        if session.kept != nil { attachment.refreshKeeperFence() }
        session.attachment = attachment
        attachments[ObjectIdentifier(connection)] = session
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
              attachment.id == id, attachment.stillLive(), attachment.allowed() else { return nil }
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

    func revoke(_ fingerprint: Data, host: Data? = nil) {
        for session in Array(sessions.values) where session.resumeOwner?.fingerprint == fingerprint {
            finish(session, reason: .unavailable)
        }
        if let keeper, let host { admin(.init(operation: .revoke, host: host, peer: fingerprint), on: keeper) }
    }

    func stop(_ owner: ObjectIdentifier, reason: MacTerminal.EndReason) {
        if let session = attachments[owner] { finish(session, reason: reason) }
    }

    func stopAll(reason: MacTerminal.EndReason) {
        for session in Array(sessions.values) { finish(session, reason: reason) }
        if let keeper { admin(.init(operation: .clear), on: keeper) }
    }

    func quit() {
        keeperStatusTask?.cancel()
        keeperStatusTask = nil
        for session in Array(sessions.values) {
            if session.kept != nil { detach(session, reason: .disconnected) }
            else { finish(session, reason: .exited) }
        }
    }

    private func detach(_ session: Session, reason: MacTerminal.EndReason, ending: Bool = false) {
        guard let attachment = session.attachment else { return }
        attachment.live.withLock { $0 = false }
        attachments[ObjectIdentifier(attachment.connection)] = nil
        session.attachment = nil
        if let kept = session.kept, let keeper {
            sessions[session.key] = nil
            session.pump?.cancel()
            admin(.init(operation: ending ? .end : .detach, shell: kept.shell, lease: kept.lease), on: keeper)
        } else {
            session.detachedUntil = now().advanced(by: detachedLifetime)
            session.process?.discardPendingInput()
        }
        server.sendMacTerminalEnded(reason, id: attachment.id, to: attachment.connection)
    }

    private func finish(_ session: Session, reason: MacTerminal.EndReason) {
        guard sessions.removeValue(forKey: session.key) === session else { return }
        detach(session, reason: reason, ending: true)
        session.pump?.cancel()
        session.process?.stop()
        countChanged(ownedCount)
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
                if attachment.pendingOutput == nil {
                    if let kept = session.kept {
                        let reply = await keeper?.request(.init(operation: .pull, shell: kept.shell, lease: kept.lease),
                                                          live: attachment.stillLive)
                        guard session.attachment === attachment else { return }
                        if let reply { updateKeeperCount(reply.count) }
                        guard reply?.result == .ok else {
                            detach(session, reason: reply?.result == .exited ? .exited : .disconnected)
                            return
                        }
                        attachment.refreshKeeperFence()
                        attachment.pendingOutput = reply?.output.first
                    } else {
                        guard session.process?.drainInput() == true else { finish(session, reason: .failed); return }
                        if readOutput(session, attached: attachment) == .ended { return }
                    }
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
        guard let process = session.process else { return .ended }
        switch process.readOutput() {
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
