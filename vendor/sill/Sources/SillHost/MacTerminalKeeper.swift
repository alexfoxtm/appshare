import Darwin
import Foundation
import os
import MacTerminalBridge
import Security
import StreamProtocol

/// Local IPC only. The peer's kernel audit token binds the code check to the connected process.
enum MacTerminalKeeperIPC {
    struct Shell: Codable, Hashable, Sendable {
        let host: Data
        let peer: Data
        let pairedAt: Double
        let session: UUID
        var valid: Bool { host.count == 32 && peer.count == 32 && pairedAt.isFinite && pairedAt > 0 }
    }

    enum Operation: String, Codable, Sendable {
        case start, reattach, pull, input, resize, detach, end, revoke, reconcile, clear, status
    }

    struct Request: Codable, Sendable, Equatable {
        let operation: Operation
        var shell: Shell? = nil
        var lease: UUID? = nil
        var grid: [Int]? = nil
        var bytes: Data? = nil
        var host: Data? = nil
        var peer: Data? = nil
        var pairings: [String: Double]? = nil
    }

    enum Result: String, Codable, Sendable { case ok, missing, busy, failed, exited, replaced }

    struct Reply: Codable, Sendable {
        var result: Result = .ok
        var lease: UUID? = nil
        var output: [Data] = []
        var count = 0
        var inputClosed: Bool? = nil
    }

    // Same signed executable in both roles. Match the product signing policy without relying
    // on a process path, attacker-controlled Info.plist, or a peer PID that can be recycled.
    static let requirement: SecRequirement? = {
        let text = #"identifier "dev.appshare.mac" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.1] exists and certificate leaf[subject.OU] = "5H4D7574Z4""#
        var requirement: SecRequirement?
        return SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess ? requirement : nil
    }()

    private static let ownRequirement: SecRequirement? = {
        var code: SecCode?
        var diskCode: SecStaticCode?
        var designated: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code, valid(code),
              SecCodeCopyStaticCode(code, [], &diskCode) == errSecSuccess, let diskCode,
              SecCodeCopyDesignatedRequirement(diskCode, [], &designated) == errSecSuccess else { return nil }
        return designated
    }()

    static var signedApp: Bool { ownRequirement != nil }

    /// Whether this process is AppShare itself: its own code meets the same designated requirement
    /// the keeper channel trusts. Sill's menu-bar build (`me.saffer.sill.mac`) does not, so it starts
    /// no keeper of AppShare's.
    static var runningAsAppShare: Bool {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess else { return false }
        return valid(code)
    }

    static func trusted(_ fd: Int32) -> Bool {
        var token = audit_token_t()
        let length = UInt32(MemoryLayout.size(ofValue: token))
        guard appshare_terminal_peer(fd, &token, length) != 0 else { return false }
        let data = withUnsafeBytes(of: &token) { Data($0) }
        var code: SecCode?
        let attributes = [kSecGuestAttributeAudit as String: data] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess,
              let code, valid(code), let ownRequirement else { return false }
        return SecCodeCheckValidity(code, [], ownRequirement) == errSecSuccess
    }

    private static func valid(_ code: SecCode?) -> Bool {
        var diskCode: SecStaticCode?
        var info: CFDictionary?
        guard geteuid() != 0, getuid() == geteuid(), let code, let requirement,
              SecCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess,
              SecCodeCopyStaticCode(code, [], &diskCode) == errSecSuccess, let diskCode,
              SecCodeCopySigningInformation(diskCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let flags = (info as? [String: Any])?[kSecCodeInfoFlags as String] as? NSNumber else { return false }
        // Security/CSCommon.h's kSecCodeSignatureRuntime is not imported into Swift.
        let hardenedRuntime: UInt32 = 0x10000
        return flags.uint32Value & hardenedRuntime != 0
    }

    private static let temporaryDirectory: URL? = {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let size = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        guard size > 1, size <= buffer.count else { return nil }
        return URL(fileURLWithPath: String(cString: buffer), isDirectory: true).resolvingSymlinksInPath()
    }()
    static let processDirectory = temporaryDirectory?.deletingLastPathComponent().path ?? ""
    static let directory = temporaryDirectory?.appendingPathComponent("appshare-pty-v3").path ?? ""
    static let path = directory + "/pty"
    private static let maxMessage = 384 * 1024 // 256 KiB replay plus base64 and JSON framing

    static func send<T: Encodable>(_ value: T, to fd: Int32) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard let body = try? encoder.encode(value), body.count <= maxMessage else { return false }
        var length = UInt32(body.count).bigEndian
        var wire = withUnsafeBytes(of: &length) { Data($0) }
        wire.append(body)
        return transfer(&wire, fd, writing: true)
    }

    static func receive<T: Decodable>(_ type: T.Type, from fd: Int32) -> T? {
        var header = Data(count: 4)
        guard transfer(&header, fd, writing: false) else { return nil }
        let count = header.reduce(0) { ($0 << 8) | Int($1) }
        guard (1...maxMessage).contains(count) else { return nil }
        var body = Data(count: count)
        guard transfer(&body, fd, writing: false) else { return nil }
        return try? JSONDecoder().decode(type, from: body)
    }

    private static func transfer(_ data: inout Data, _ fd: Int32, writing: Bool) -> Bool {
        let count = UInt32(data.count)
        return data.withUnsafeMutableBytes {
            appshare_terminal_transfer(fd, $0.baseAddress, count, writing ? 1 : 0, 600) != 0
        }
    }
}

/// Owns persistent PTYs and bounded filtered history in the detached AppShare process.
@MainActor
package final class MacTerminalKeeper {
    typealias IPC = MacTerminalKeeperIPC

    private final class Session {
        let process: MacTerminalProcess
        var filter = MacTerminal.OutputFilter()
        var history: [Data] = []
        var pending = 0
        var lease: UUID?
        var detachedLease: UUID?
        var detachedUntil: ContinuousClock.Instant?
        var leaseUntil: ContinuousClock.Instant?
        var ptyEnded = false

        init(_ process: MacTerminalProcess) { self.process = process }
    }

    private var sessions: [IPC.Shell: Session] = [:]
    // A failed background PTY read stops immediately. Remember the exact lease long enough
    // for its next pull to distinguish that error from an ordinary exit.
    private var failedReads: [(shell: IPC.Shell, lease: UUID, until: ContinuousClock.Instant)] = []
    private let now: () -> ContinuousClock.Instant
    private let makeProcess: @MainActor (Int, Int) -> MacTerminalProcess?

    init(now: @escaping () -> ContinuousClock.Instant = { .now },
         makeProcess: (@MainActor (Int, Int) -> MacTerminalProcess?)? = nil) {
        self.now = now
        self.makeProcess = makeProcess ?? { MacTerminalProcess(columns: $0, rows: $1) }
    }

    package static func run() -> Int32 {
        guard !IPC.directory.isEmpty, IPC.signedApp else { return EXIT_FAILURE }
        let processLock = appshare_terminal_process_lock(IPC.processDirectory, 1)
        guard processLock >= 0 else { return EXIT_FAILURE }
        defer { close(processLock) }
        // Security resolves an audit-token guest back to its signed image. Keep its vnode and
        // sealed Info.plist addressable across app replacement until this keeper releases its PTYs.
        // A filesystem that cannot retain the links still uses the ordinary signed-peer check.
        let image = Bundle.main.executableURL.map {
            appshare_terminal_pin_image(IPC.directory, $0.path,
                Bundle.main.bundleURL.appendingPathComponent("Contents/Info.plist").path)
        } ?? -1
        defer { appshare_terminal_unpin_image(image) }
        let keeper = MacTerminalKeeper()
        var gate: Int32 = -1
        let listener = appshare_terminal_listen(IPC.directory, IPC.path, &gate)
        guard listener >= 0 else { return EXIT_FAILURE }
        defer {
            unlink(IPC.path)
            close(listener)
            close(gate)
        }
        return keeper.serve(listener: listener, trust: IPC.trusted)
    }

    /// One authenticated host channel at a time. EOF retires its leases even on host SIGKILL.
    func serve(listener: Int32, trust: (Int32) -> Bool) -> Int32 {
        var peer: Int32 = -1
        var emptyUntil = now() + .seconds(5)
        defer {
            if peer >= 0 { close(peer) }
            for key in Array(sessions.keys) { end(key) }
        }
        while true {
            if !sessions.isEmpty { emptyUntil = now() + .seconds(5) }
            else if now() >= emptyUntil { return EXIT_SUCCESS }
            let waiting = appshare_terminal_readable(peer >= 0 ? peer : listener, sessions.isEmpty ? 100 : 20)
            guard waiting >= 0 || errno == EINTR else { return EXIT_FAILURE }
            // Process an already readable detach, revoke or EOF before draining PTY input.
            guard waiting > 0 else { tick(); continue }
            if peer < 0 {
                let candidate = appshare_terminal_accept(listener)
                if candidate >= 0 {
                    if trust(candidate) { peer = candidate }
                    else { close(candidate) }
                }
            } else if let request = IPC.receive(IPC.Request.self, from: peer),
                      IPC.send(handle(request), to: peer) {
                continue
            } else {
                peerEnded()
                close(peer)
                peer = -1
            }
        }
    }

    func peerEnded() {
        let instant = now()
        for (key, session) in sessions where session.lease != nil {
            detach(key, session, at: instant)
        }
    }

    private func tick() {
        let instant = now()
        failedReads.removeAll { instant >= $0.until }
        for (key, session) in sessions {
            if let deadline = session.leaseUntil, instant >= deadline { detach(key, session, at: deadline) }
            guard sessions[key] != nil else { continue }
            if let deadline = session.detachedUntil, instant >= deadline {
                end(key)
                continue
            }
            if !session.ptyEnded, !collect(session, limit: 16) {
                if let lease = session.lease, let until = session.leaseUntil {
                    if failedReads.count == 4 { failedReads.removeFirst() }
                    failedReads.append((key, lease, until))
                }
                end(key)
                continue
            }
            if session.ptyEnded && session.lease == nil { end(key) }
        }
    }

    private func collect(_ session: Session, limit: Int) -> Bool {
        for _ in 0..<limit {
            guard session.pending < 64 else { break }
            switch session.process.readOutput() {
            case .idle: return true
            case .failed: return false
            case .ended:
                session.ptyEnded = true
                session.process.discardPendingInput()
                return true
            case .bytes(let data):
                let filtered = Data(session.filter.filter(data))
                guard !filtered.isEmpty else { continue }
                session.history.append(filtered)
                if session.history.count > 64 { session.history.removeFirst() }
                if session.lease != nil { session.pending += 1 }
            }
        }
        return true
    }

    func handle(_ request: IPC.Request) -> IPC.Reply {
        tick()
        var reply = perform(request)
        reply.count = sessions.count
        return reply
    }

    private func perform(_ request: IPC.Request) -> IPC.Reply {
        switch request.operation {
        case .status: return .init()
        case .clear:
            for key in Array(sessions.keys) { end(key) }
            return .init()
        case .revoke:
            for key in Array(sessions.keys) where key.host == request.host && key.peer == request.peer { end(key) }
            return .init()
        case .reconcile:
            guard let host = request.host, host.count == 32, let pairings = request.pairings else { return .init(result: .failed) }
            for key in Array(sessions.keys) where key.host != host || pairings[Base64URL.encode(key.peer)] != key.pairedAt {
                end(key)
            }
            return .init()
        default: break
        }

        guard let key = request.shell, key.valid else { return .init(result: .failed) }
        let grid = request.grid.flatMap { $0.count == 2 && (2...360).contains($0[0]) && (2...120).contains($0[1]) ? $0 : nil }
        if request.operation == .start || request.operation == .reattach {
            guard let grid else { return .init(result: .failed) }
            let session: Session
            if request.operation == .start {
                guard sessions[key] == nil, sessions.count < 4 else { return .init(result: .busy) }
                guard let process = makeProcess(grid[0], grid[1]) else { return .init(result: .failed) }
                session = Session(process)
                sessions[key] = session
            } else {
                guard let existing = sessions[key] else { return .init(result: .missing) }
                if existing.lease != nil { detach(key, existing, at: now()) }
                guard sessions[key] != nil else { return .init(result: .missing) }
                // Include a bounded final PTY drain in the replay cutoff, even when replacing
                // a lease whose unread window prevented the normal collector from draining.
                guard collect(existing, limit: 64) else { end(key); return .init(result: .failed) }
                guard !existing.ptyEnded else { end(key); return .init(result: .missing) }
                guard existing.process.resize(columns: grid[0], rows: grid[1]) else {
                    end(key)
                    return .init(result: .failed)
                }
                session = existing
            }
            let lease = UUID()
            session.lease = lease
            session.detachedLease = nil
            session.leaseUntil = now() + .seconds(30)
            session.detachedUntil = nil
            return .init(lease: lease, output: session.history)
        }

        guard let session = sessions[key] else {
            let failed = request.operation != .end && failedReads.contains { $0.shell == key && $0.lease == request.lease }
            return .init(result: failed ? .failed : .exited)
        }
        if request.operation == .end {
            guard let lease = request.lease, lease == (session.lease ?? session.detachedLease) else {
                return .init(result: .replaced)
            }
            end(key)
            return .init()
        }
        guard let lease = request.lease, session.lease == lease else { return .init(result: .failed) }
        session.leaseUntil = now() + .seconds(30)
        switch request.operation {
        case .pull:
            // Only a live exact lease pumps queued input. A detached process still drains output.
            if !session.ptyEnded, !session.process.drainInput() { end(key); return .init(result: .failed) }
            guard session.pending > 0 else {
                if session.ptyEnded { end(key); return .init(result: .exited) }
                return .init()
            }
            let output = session.history[session.history.count - session.pending]
            session.pending -= 1
            return .init(output: [output], inputClosed: session.ptyEnded)
        case .input:
            guard let bytes = request.bytes, (1...MacTerminal.maxChunkBytes).contains(bytes.count) else {
                return .init(result: .failed)
            }
            if !session.ptyEnded, !session.process.appendInput(bytes) { end(key); return .init(result: .failed) }
        case .resize:
            guard let grid else { return .init(result: .failed) }
            if !session.ptyEnded, !session.process.resize(columns: grid[0], rows: grid[1]) {
                end(key)
                return .init(result: .failed)
            }
        case .detach: detach(key, session, at: now())
        default: return .init(result: .failed)
        }
        return .init(inputClosed: session.ptyEnded)
    }

    private func end(_ key: IPC.Shell) { sessions.removeValue(forKey: key)?.process.stop() }

    private func detach(_ key: IPC.Shell, _ session: Session, at instant: ContinuousClock.Instant) {
        if session.ptyEnded { end(key); return }
        guard let lease = session.lease else { return }
        // On suspension even EOF can be observed after the original lease deadline.
        let retired = session.leaseUntil.map { min($0, instant) } ?? instant
        session.detachedLease = lease
        session.lease = nil
        session.leaseUntil = nil
        session.pending = 0
        session.detachedUntil = retired + .seconds(30 * 60)
        session.process.discardPendingInput()
    }
}

/// Re-enable becomes live only after accepted durable intent or confirmed keeper cleanup.
@MainActor
package enum MacTerminalAccessChange {
    package enum Result: Equatable { case applied, preferenceRejected, cleanupUnconfirmed }

    package static func apply(_ enabled: Bool, save: @escaping @MainActor (Bool) -> Bool,
                              clear: (@escaping @MainActor (Bool) -> Void) -> Void,
                              completed: @escaping @MainActor (Result) -> Void) {
        if !enabled, !save(false) {
            completed(.preferenceRejected)
            return
        }
        clear { confirmed in
            guard confirmed else { completed(.cleanupUnconfirmed); return }
            if enabled, !save(true) { completed(.preferenceRejected) }
            else { completed(.applied) }
        }
    }
}

/// One serial channel per host. Network input liveness is checked again before writing IPC.
final class MacTerminalKeeperClient: @unchecked Sendable {
    typealias IPC = MacTerminalKeeperIPC

    /// Never reused after EOF, a framing timeout, or any other loss of this descriptor.
    final class Generation: Sendable {
        private let live = OSAllocatedUnfairLock(initialState: true)
        var isCurrent: Bool { live.withLock { $0 } }
        fileprivate func retire() { live.withLock { $0 = false } }
    }

    struct Receipt: Sendable {
        let reply: IPC.Reply
        let generation: Generation?
        var isCurrent: Bool { generation?.isCurrent ?? true }
    }

    static let standard = MacTerminalKeeperClient()

    private let queue = DispatchQueue(label: "AppShare.TerminalKeeper")
    private let directory: String
    private let path: String
    private let processDirectory: String
    private let requireSystemParent: Bool
    private let journal: MacTerminalCleanupJournal?
    private let executable: String?
    private let trust: @Sendable (Int32) -> Bool
    private var fd: Int32 = -1
    private var generation: Generation?
    private var cleanup: [IPC.Request] = []
    private var retryingCleanup = false
    private var endpointAbsent = false

    private convenience init?() {
        guard IPC.signedApp, !IPC.directory.isEmpty, let url = Bundle.main.executableURL else { return nil }
        self.init(directory: IPC.directory, processDirectory: IPC.processDirectory, requireSystemParent: true,
                  executable: url.path, storage: .appProtected(), trust: { IPC.trusted($0) })
    }

    init(directory: String, processDirectory: String, requireSystemParent: Bool = false,
         executable: String? = nil, storage: MacTerminalCleanupJournal.Storage? = nil,
         trust: @escaping @Sendable (Int32) -> Bool) {
        self.directory = directory
        self.path = directory + "/pty"
        self.processDirectory = processDirectory
        self.requireSystemParent = requireSystemParent
        self.journal = storage.map { MacTerminalCleanupJournal(directory: directory, storage: $0) }
        self.executable = executable
        self.trust = trust
    }

    deinit { discardChannel() }

    static func isAbsent(directory: String = IPC.directory, processDirectory: String = IPC.processDirectory,
                         requireSystemParent: Bool = true) -> Bool {
        guard !processDirectory.isEmpty, !directory.isEmpty else { return false }
        let lock = appshare_terminal_process_lock(processDirectory, requireSystemParent ? 1 : 0)
        guard lock >= 0 else { return false }
        defer { close(lock) }
        return appshare_terminal_absent(directory, directory + "/pty") != 0
    }

    private func keeperIsAbsent() -> Bool {
        Self.isAbsent(directory: directory, processDirectory: processDirectory, requireSystemParent: requireSystemParent)
    }

    /// End and clear are accepted only after their control record survives process death.
    @discardableResult
    func retire(_ message: IPC.Request, allowEmptyKeeper: Bool = false,
                received: @escaping @Sendable (Receipt?) -> Void = { _ in }) -> Bool {
        if let intent = MacTerminalCleanupJournal.Intent(message) {
            guard let journal else {
                // Profile-free builds can only accept the command when the signed keeper
                // confirms it. There is no filesystem journal to trust or replay.
                queue.async {
                    let receipt = self.exchange(message, allowSpawn: intent == .clear && allowEmptyKeeper)
                    if intent == .clear, receipt?.reply.result == .ok { self.cleanup.removeAll() }
                    received(receipt)
                }
                return false
            }
            guard let entry = try? journal.record(intent, keeperAbsent: keeperIsAbsent) else {
                received(nil)
                return false
            }
            queue.async {
                if intent == .clear { self.cleanup.removeAll() }
                var confirmation: Receipt?
                let spawningFor = intent == .clear && allowEmptyKeeper ? entry.id : nil
                guard self.flushCleanup(spawningFor: spawningFor, onConfirmed: { id, receipt in
                    if id == entry.id { confirmation = receipt }
                }) else {
                    self.scheduleCleanup()
                    received(confirmation)
                    return
                }
                // Another queued request may already have confirmed the record. An exact End
                // can be checked again. A clear receipt must never clear a newer session.
                received(confirmation ?? (intent == .clear ? nil : self.exchange(message)))
            }
            return true
        }
        queue.async {
            if self.flushCleanup(), let receipt = self.exchange(message), self.confirms(message, receipt) {
                received(receipt)
            } else {
                if !self.cleanup.contains(message) { self.cleanup.append(message) }
                self.scheduleCleanup()
                received(nil)
            }
        }
        return true
    }

    @MainActor
    func clear(acceptDurableIntent: Bool, completed: @escaping @MainActor (Bool) -> Void) {
        let completedFromJournal = OSAllocatedUnfairLock(initialState: false)
        let recorded = retire(.init(operation: .clear), allowEmptyKeeper: true) { receipt in
            DispatchQueue.main.async {
                if !completedFromJournal.withLock({ $0 }) { completed(receipt?.reply.result == .ok) }
            }
        }
        if acceptDurableIntent, recorded {
            completedFromJournal.withLock { $0 = true }
            completed(true)
        }
    }

    func enqueue(_ message: IPC.Request, live: @escaping @Sendable () -> Bool = { true },
                 received: @escaping @Sendable (Receipt?) -> Void = { _ in }) {
        queue.async {
            guard live() else { received(nil); return }
            switch message.operation {
            case .start, .reattach:
                received(self.admit(message, live: live))
                return
            case .status:
                guard self.flushCleanup() else { received(nil); return }
            default: break
            }
            received(self.exchange(message, live: live))
        }
    }

    private func admit(_ message: IPC.Request, live: @escaping @Sendable () -> Bool) -> Receipt? {
        guard flushCleanup(), live() else { return nil }
        guard let journal else { return exchange(message, live: live) }
        // A connect alone can sit in the listener backlog. A status reply proves the
        // keeper has retired the previous broker and is serving this exact channel.
        guard let status = exchange(.init(operation: .status), live: live, allowSpawn: message.operation == .start),
              status.isCurrent, status.reply.result == .ok else { return nil }
        do {
            for _ in 0..<2 {
                if let receipt = try journal.whileClear({ () -> Receipt? in
                    guard status.isCurrent, live() else { return nil }
                    if status.generation == nil {
                        guard message.operation == .reattach, keeperIsAbsent() else { return nil }
                        return Receipt(reply: .init(result: .missing), generation: nil)
                    }
                    return exchange(message, live: { status.isCurrent && live() })
                }) { return receipt }
                guard status.isCurrent, live(), flushCleanup() else { return nil }
            }
        } catch { return nil }
        return nil
    }

    func request(_ message: IPC.Request, live: @escaping @Sendable () -> Bool = { true }) async -> Receipt? {
        await withCheckedContinuation { continuation in
            enqueue(message, live: live) { continuation.resume(returning: $0) }
        }
    }

    private func confirms(_ message: IPC.Request, _ receipt: Receipt) -> Bool {
        receipt.reply.result == .ok ||
            (message.operation == .end && [.exited, .replaced].contains(receipt.reply.result))
    }

    private func flushCleanup(spawningFor: UUID? = nil, onConfirmed: ((UUID, Receipt) -> Void)? = nil) -> Bool {
        do {
            while let journal, let entry = try journal.first(keeperAbsent: keeperIsAbsent) {
                // Recheck the entry once we have the keeper's single authenticated channel.
                // A previous broker may have confirmed it while we were connecting.
                guard let status = exchange(.init(operation: .status), allowSpawn: spawningFor == entry.id),
                      status.isCurrent, status.reply.result == .ok else { return false }
                guard try journal.first() == entry else { continue }
                let message = entry.intent.request
                if status.generation == nil {
                    guard keeperIsAbsent() else { return false }
                    try journal.confirm(entry)
                    continue
                }
                guard let receipt = exchange(message, live: { status.isCurrent }), confirms(message, receipt) else { return false }
                try journal.confirm(entry)
                onConfirmed?(entry.id, receipt)
            }
        } catch {
            return false
        }
        while let message = cleanup.first {
            guard let receipt = exchange(message), confirms(message, receipt) else { return false }
            cleanup.removeFirst()
        }
        return true
    }

    private func scheduleCleanup() {
        guard !retryingCleanup else { return }
        retryingCleanup = true
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            self.retryingCleanup = false
            if !self.flushCleanup() { self.scheduleCleanup() }
        }
    }

    private func exchange(_ message: IPC.Request, live: () -> Bool = { true }, allowSpawn: Bool = false) -> Receipt? {
        guard live() else { return nil }
        if fd >= 0 && appshare_terminal_readable(fd, 0) != 0 { discardChannel() }
        guard live() else { return nil }
        guard connect(spawn: message.operation == .start || allowSpawn) else {
            guard endpointAbsent else { return nil }
            // An empty namespace can answer discovery. End and clear need a keeper reply.
            switch message.operation {
            case .status, .revoke, .reconcile, .detach: return .init(reply: .init(), generation: nil)
            case .reattach: return .init(reply: .init(result: .missing), generation: nil)
            default: return nil
            }
        }
        guard live() else { return nil }
        guard IPC.send(message, to: fd), let reply = IPC.receive(IPC.Reply.self, from: fd) else {
            discardChannel()
            return nil
        }
        return .init(reply: reply, generation: generation)
    }

    private func discardChannel() {
        generation?.retire()
        generation = nil
        if fd >= 0 { close(fd); fd = -1 }
    }

    private func connect(spawn: Bool) -> Bool {
        if fd >= 0 { return true }
        if connectOnce() { return true }
        guard spawn, let executable, endpointAbsent else { return false }
        let pid = appshare_terminal_spawn(executable)
        guard pid > 0 else { return false }
        DispatchQueue.global(qos: .utility).async {
            while waitpid(pid, nil, 0) < 0 && errno == EINTR {}
        }
        for _ in 0..<30 {
            usleep(20_000)
            if connectOnce() { return true }
        }
        return false
    }

    private func connectOnce() -> Bool {
        let candidate = appshare_terminal_connect(path)
        if candidate < 0 {
            let missing = errno == ENOENT || errno == ECONNREFUSED
            endpointAbsent = missing && keeperIsAbsent()
            return false
        }
        endpointAbsent = false
        guard trust(candidate) else { close(candidate); return false }
        generation = Generation()
        fd = candidate
        return true
    }
}
