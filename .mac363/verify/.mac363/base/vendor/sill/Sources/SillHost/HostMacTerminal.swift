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
        let generation: MacTerminalKeeperClient.Generation?
        let live = OSAllocatedUnfairLock(initialState: true)
        let keeperFence = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)
        var replay: [Data]
        var opened = false
        var inputClosed = false
        var pendingOutput: Data?

        init(connection: NWConnection, id: UUID, replay: [Data], generation: MacTerminalKeeperClient.Generation?,
             authorized: @escaping @Sendable () -> Bool, allowed: @escaping () -> Bool) {
            self.connection = connection
            self.id = id
            self.replay = replay
            self.generation = generation
            self.authorized = authorized
            self.allowed = allowed
        }

        var stillLive: @Sendable () -> Bool {
            let live = live, authorized = authorized, keeperFence = keeperFence, generation = generation
            return {
                live.withLock { $0 } && (generation?.isCurrent ?? true) && authorized() && keeperFence.withLock { deadline in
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
        var accessHints = MacTerminal.AccessHintDetector()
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
    /// One completion per nonresumable attachment that ends or fails, with its connection and id.
    /// The coordinator matches it to the original selection before retiring anything.
    private let finished: (NWConnection, UUID) -> Void
    private let detachedLifetime: Duration
    private let now: () -> ContinuousClock.Instant
    private let keeper: MacTerminalKeeperClient?
    private let requiresKeeper: Bool
    /// A refusal of a guarded file by the shell, once per message, for the Mac's menu.
    private let accessHint: (MacTerminal.AccessHint) -> Void
    private var keeperCount = 0
    private var keeperStatusTask: Task<Void, Never>?
    /// Serializes the capacity check with the open it guards. A second device waits for the
    /// current opener instead of being refused, and the wait is bounded to the session cap.
    private var openingShell = false
    private var waitingShellOpens: [CheckedContinuation<Void, Never>] = []
    private static let maxWaitingShellOpens = 3
    private var sessions: [SessionKey: Session] = [:]
    private var attachments: [ObjectIdentifier: Session] = [:]

    init(server: StreamServer, detachedLifetime: Duration = .seconds(30 * 60),
         now: @escaping () -> ContinuousClock.Instant = { .now },
         keeper: MacTerminalKeeperClient? = nil, requiresKeeper: Bool = false,
         accessHint: @escaping (MacTerminal.AccessHint) -> Void = { _ in },
         countChanged: @escaping (Int) -> Void,
         finished: @escaping (NWConnection, UUID) -> Void = { _, _ in }) {
        self.server = server
        self.detachedLifetime = detachedLifetime
        self.now = now
        self.keeper = keeper
        self.requiresKeeper = requiresKeeper
        self.accessHint = accessHint
        self.countChanged = countChanged
        self.finished = finished
    }

    var offersPersistence: Bool { keeper != nil || !requiresKeeper }

    func receive(_ frame: MacTerminal.Frame, from connection: NWConnection,
                 resumableOwner: ResumeOwner? = nil, hostIdentity: Data? = nil,
                 live: @escaping @Sendable () -> Bool, allowed: @escaping () -> Bool) async {
        let owner = ObjectIdentifier(connection)
        guard live(), allowed() else {
            finished(connection, frame.id)
            return
        }
        switch frame.command {
        case let .open(columns, rows):
            guard await beginOpening() else {
                server.sendMacTerminalEnded(.busy, id: frame.id, to: connection)
                finished(connection, frame.id)
                return
            }
            defer { endOpening() }
            guard live(), allowed() else {
                finished(connection, frame.id)
                return
            }
            // A preceding open may have installed this pairing's shell while we waited.
            reapExpired()
            let legacy = resumableOwner.flatMap { pairing in
                sessions.values.first {
                    if case .legacy = $0.key { return $0.resumeOwner == pairing }
                    return false
                }
            }
            if legacy == nil {
                let countIsKnown = await checkCapacity(live: live)
                guard live(), allowed() else {
                    finished(connection, frame.id)
                    return
                }
                guard countIsKnown else {
                    server.sendMacTerminalEnded(.unavailable, id: frame.id, to: connection)
                    finished(connection, frame.id)
                    return
                }
            }
            attach(legacy, key: .legacy(UUID()), pairing: resumableOwner, id: frame.id,
                   to: connection, columns: columns, rows: rows, live: live, allowed: allowed)
        case let .start(token, columns, rows), let .reattach(token, columns, rows):
            guard let resumableOwner, offersPersistence else {
                server.sendMacTerminalEnded(.unavailable, id: frame.id, to: connection)
                return
            }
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
            guard let session = current(owner, id: frame.id), let attachment = session.attachment,
                  attachment.opened, !attachment.inputClosed else { return }
            if let kept = session.kept {
                await sendKept(.init(operation: .input, shell: kept.shell, lease: kept.lease, bytes: bytes), for: session)
            } else if session.process?.appendInput(bytes) != true { finish(session, reason: .failed) }
        case let .resize(columns, rows):
            guard let session = current(owner, id: frame.id), session.attachment?.inputClosed == false else { return }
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

    /// Takes the open turn. A bounded wait turns a flood into refusals instead of growth.
    private func beginOpening() async -> Bool {
        if !openingShell {
            openingShell = true
            return true
        }
        guard waitingShellOpens.count < Self.maxWaitingShellOpens else { return false }
        await withCheckedContinuation { waitingShellOpens.append($0) }
        return true
    }

    /// Hands the turn straight to the next waiter, so no other open can slip in between.
    private func endOpening() {
        if waitingShellOpens.isEmpty { openingShell = false }
        else { waitingShellOpens.removeFirst().resume() }
    }

    private func checkCapacity(live: @escaping @Sendable () -> Bool) async -> Bool {
        guard let keeper else { return !requiresKeeper || MacTerminalKeeperClient.isAbsent() }
        guard let receipt = await keeper.request(.init(operation: .status), live: live),
              receipt.isCurrent, receipt.reply.result == .ok else { return false }
        updateKeeperCount(receipt.reply.count)
        return true
    }

    private func attachKept(_ keeper: MacTerminalKeeperClient, shell: MacTerminalKeeperIPC.Shell,
                            key: SessionKey, pairing: ResumeOwner, start: Bool, id: UUID, to connection: NWConnection,
                            grid: [Int], live: @escaping @Sendable () -> Bool, allowed: @escaping () -> Bool) async {
        let route = ObjectIdentifier(connection)
        guard await beginOpening() else {
            server.sendMacTerminalEnded(.busy, id: id, to: connection)
            return
        }
        defer { endOpening() }
        guard live(), allowed() else { return }
        // Checked under the turn: another open from this connection may have installed its
        // attachment while this one waited.
        if let attached = attachments[route] {
            if attached.attachment?.stillLive() != true || attached.attachment?.allowed() != true {
                disconnect(route)
            } else if attached.attachment?.id == id { return }
            else if attached.key != key || start {
                server.sendMacTerminalEnded(.busy, id: id, to: connection)
                return
            }
        }
        if start {
            let countIsKnown = await checkCapacity(live: live)
            guard live(), allowed() else { return }
            guard countIsKnown, ownedCount < 4 else {
                server.sendMacTerminalEnded(countIsKnown ? .busy : .unavailable, id: id, to: connection)
                return
            }
        }
        if !start, let previous = sessions[key] { detach(previous, reason: .disconnected) }
        let receipt = await keeper.request(.init(operation: start ? .start : .reattach, shell: shell, grid: grid), live: live)
        let reply = receipt?.isCurrent == true ? receipt?.reply : nil
        if let reply { updateKeeperCount(reply.count) }
        guard live(), allowed(), attachments[route] == nil else {
            if let lease = reply?.lease { keeper.enqueue(.init(operation: .detach, shell: shell, lease: lease)) }
            return
        }
        guard let reply, reply.result == .ok, let lease = reply.lease, let generation = receipt?.generation else {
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
        installAttachment(session, to: connection, id: id, replay: reply.output, generation: generation, live: live, allowed: allowed)
    }

    private func sendKept(_ request: MacTerminalKeeperIPC.Request, for session: Session) async {
        guard let attachment = session.attachment else { return }
        let receipt = await keeper?.request(request, live: attachment.stillLive)
        guard session.attachment === attachment else { return }
        let reply = receipt?.isCurrent == true ? receipt?.reply : nil
        if let reply { updateKeeperCount(reply.count) }
        if reply?.result == .ok {
            if reply?.inputClosed == true { attachment.inputClosed = true }
            attachment.refreshKeeperFence()
        }
        else { detach(session, reason: reply?.result == .failed ? .failed : .disconnected) }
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
                finished(connection, id)
                return
            }
        }

        let session: Session
        if let existing {
            detach(existing, reason: .disconnected)
            guard existing.process?.resize(columns: columns, rows: rows) == true else {
                finish(existing, reason: .failed)
                server.sendMacTerminalEnded(.failed, id: id, to: connection)
                finished(connection, id)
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
                    finished(connection, id)
                    return
                }
                if result == .failed {
                    server.sendMacTerminalEnded(.failed, id: id, to: connection)
                    finished(connection, id)
                    return
                }
                if result == .idle { break }
            }
        } else {
            guard ownedCount < 4 else {
                server.sendMacTerminalEnded(.busy, id: id, to: connection)
                finished(connection, id)
                return
            }
            // The last witness read, in the same main-actor turn as the process: a withdrawal
            // read while capacity was pending cannot slip between an earlier check and this one.
            guard live(), allowed() else {
                finished(connection, id)
                return
            }
            guard let process = MacTerminalProcess(columns: columns, rows: rows) else {
                server.sendMacTerminalEnded(.failed, id: id, to: connection)
                finished(connection, id)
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
        if keeperCount != count {
            keeperCount = count
            countChanged(ownedCount)
        }
        if count == 0 {
            keeperStatusTask?.cancel()
            keeperStatusTask = nil
        } else { refreshKeeperStatus() }
    }

    private func refreshKeeperStatus() {
        guard keeperStatusTask == nil, let keeper else { return }
        keeperStatusTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, self != nil else { return }
                if let receipt = await keeper.request(.init(operation: .status)), receipt.isCurrent,
                   receipt.reply.result == .ok, !Task.isCancelled {
                    self?.updateKeeperCount(receipt.reply.count)
                }
            }
        }
    }

    func reconcileKeeper(host: Data?, pairings: [String: Double], enabled: Bool) async {
        guard let keeper else { return }
        let request: MacTerminalKeeperIPC.Request
        if enabled {
            // A provisional coordinator has neither authoritative identity nor pairing state.
            guard let host else { return }
            request = .init(operation: .reconcile, host: host, pairings: pairings)
        } else { request = .init(operation: .clear) }
        let receipt = await withCheckedContinuation { continuation in
            keeper.retire(request) { continuation.resume(returning: $0) }
        }
        if let receipt, receipt.isCurrent, receipt.reply.result == .ok { updateKeeperCount(receipt.reply.count) }
        else { refreshKeeperStatus() }
    }

    private func admin(_ request: MacTerminalKeeperIPC.Request, on keeper: MacTerminalKeeperClient) {
        keeper.retire(request, received: { [weak self] receipt in
            DispatchQueue.main.async { [weak self] in
                if let receipt, receipt.isCurrent { self?.updateKeeperCount(receipt.reply.count) }
            }
        })
    }

    private func installAttachment(_ session: Session, to connection: NWConnection, id: UUID, replay: [Data],
                                   generation: MacTerminalKeeperClient.Generation? = nil,
                                   live: @escaping @Sendable () -> Bool, allowed: @escaping () -> Bool) {
        session.detachedUntil = nil
        let attachment = Attachment(connection: connection, id: id, replay: replay, generation: generation,
                                    authorized: live, allowed: allowed)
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

    func stopAll(reason: MacTerminal.EndReason, completed: @escaping @MainActor (Bool) -> Void = { _ in }) {
        var keptViewers: [(NWConnection, UUID)] = []
        for session in Array(sessions.values) {
            if session.kept != nil, let attachment = takeAttachment(session) {
                sessions[session.key] = nil
                session.pump?.cancel()
                keptViewers.append((attachment.connection, attachment.id))
            } else {
                finish(session, reason: reason)
            }
        }
        guard let keeper else {
            completed(!requiresKeeper)
            return
        }
        let viewers = keptViewers
        keeper.retire(.init(operation: .clear), allowEmptyKeeper: true) { [weak self] receipt in
            DispatchQueue.main.async { [weak self] in
                let confirmed = receipt?.reply.result == .ok
                defer { completed(confirmed) }
                guard let self else { return }
                if let receipt, receipt.isCurrent { self.updateKeeperCount(receipt.reply.count) }
                for (connection, id) in viewers {
                    self.server.sendMacTerminalEnded(confirmed ? reason : .disconnected, id: id, to: connection)
                }
            }
        }
    }

    func quit() {
        keeperStatusTask?.cancel()
        keeperStatusTask = nil
        for session in Array(sessions.values) {
            if session.kept != nil { detach(session, reason: .disconnected) }
            else { finish(session, reason: .exited) }
        }
    }

    private func takeAttachment(_ session: Session) -> Attachment? {
        guard let attachment = session.attachment else { return nil }
        attachment.live.withLock { $0 = false }
        attachments[ObjectIdentifier(attachment.connection)] = nil
        session.attachment = nil
        return attachment
    }

    private func detach(_ session: Session, reason: MacTerminal.EndReason) {
        guard let attachment = takeAttachment(session) else { return }
        if let kept = session.kept, let keeper {
            sessions[session.key] = nil
            session.pump?.cancel()
            let generation = attachment.generation
            keeper.enqueue(.init(operation: .detach, shell: kept.shell, lease: kept.lease),
                           live: { generation?.isCurrent == true })
        } else {
            session.detachedUntil = now().advanced(by: detachedLifetime)
            session.process?.discardPendingInput()
        }
        server.sendMacTerminalEnded(reason, id: attachment.id, to: attachment.connection)
    }

    private func finish(_ session: Session, reason: MacTerminal.EndReason) {
        guard sessions.removeValue(forKey: session.key) === session else { return }
        session.pump?.cancel()
        if let kept = session.kept, let keeper, let attachment = takeAttachment(session) {
            let connection = attachment.connection, id = attachment.id
            keeper.retire(.init(operation: .end, shell: kept.shell, lease: kept.lease)) { [weak self] receipt in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if let receipt, receipt.isCurrent { self.updateKeeperCount(receipt.reply.count) }
                    let stopped = receipt?.reply.result == .ok || receipt?.reply.result == .exited
                    self.server.sendMacTerminalEnded(stopped ? reason : .disconnected, id: id, to: connection)
                }
            }
            // The consent link is retired whether or not the end above can be delivered.
            finished(connection, id)
            return
        }
        if let attachment = takeAttachment(session) {
            server.sendMacTerminalEnded(reason, id: attachment.id, to: attachment.connection)
            // One completion for the nonresumable open, after the end is queued: the coordinator
            // clears the grant, releases the shared slot and closes the link.
            finished(attachment.connection, attachment.id)
        }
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
                        let receipt = await keeper?.request(.init(operation: .pull, shell: kept.shell, lease: kept.lease),
                                                            live: attachment.stillLive)
                        guard session.attachment === attachment else { return }
                        let reply = receipt?.isCurrent == true ? receipt?.reply : nil
                        if let reply { updateKeeperCount(reply.count) }
                        guard reply?.result == .ok else {
                            let reason: MacTerminal.EndReason
                            switch reply?.result {
                            case .exited: reason = .exited
                            case .failed: reason = .failed
                            default: reason = .disconnected
                            }
                            detach(session, reason: reason)
                            return
                        }
                        if reply?.inputClosed == true { attachment.inputClosed = true }
                        attachment.refreshKeeperFence()
                        attachment.pendingOutput = reply?.output.first
                        if let pulled = attachment.pendingOutput { noteAccessHint(pulled, session) }
                    } else {
                        guard session.process?.drainInput() == true else { finish(session, reason: .failed); return }
                        let result = readOutput(session, attached: attachment)
                        if result == .ended || result == .failed { return }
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
                    if result == .ended || result == .failed { return }
                    if result == .idle { break }
                }
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private enum ReadResult { case idle, bytes, ended, failed }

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
                noteAccessHint(bytes, session)
            }
        case .ended:
            finish(session, reason: .exited)
            return .ended
        case .failed:
            finish(session, reason: .failed)
            return .failed
        }
        return .bytes
    }

    /// Watches the shell's own output for a TCC refusal. The message stays in the stream; the hint
    /// only says which System Settings pane grants the folder.
    private func noteAccessHint(_ bytes: Data, _ session: Session) {
        if let hint = session.accessHints.feed(bytes) { accessHint(hint) }
    }
}
