import Foundation
import Network
import os
import StreamProtocol

/// Captured on the network queue for one uninterrupted foreground lifetime on one socket.
struct UploadForeground: Sendable {
    private let state: OSAllocatedUnfairLock<UUID?>
    let stamp: UUID

    init?(_ state: OSAllocatedUnfairLock<UUID?>) {
        guard let stamp = state.withLock({ $0 }) else { return nil }
        self.state = state
        self.stamp = stamp
    }

    var current: Bool { state.withLock { $0 == stamp } }

    func whileCurrent<T>(_ body: () -> T) -> T? {
        state.withLock { $0 == stamp ? body() : nil }
    }
}

package enum IncomingFileStatus: Equatable {
    case idle
    case receiving(UUID, name: String, received: UInt64, size: UInt64)
    case saved(UUID, URL)
    case failed(UUID, message: String)
}

@MainActor
final class HostFileReceiver {
    private final class Transfer {
        let token = UUID()
        let grant: UUID
        let store: HostFileStore
        let connection: NWConnection
        let lock: LockGate.Snapshot
        let foreground: UploadForeground
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        var authorized: @MainActor () -> Bool = { false }
        var writing = false
        var timer: DispatchWorkItem?
        init(_ store: HostFileStore, _ connection: NWConnection, _ grant: UUID, _ lock: LockGate.Snapshot, _ foreground: UploadForeground) {
            self.store = store
            self.connection = connection
            self.grant = grant
            self.lock = lock
            self.foreground = foreground
        }
    }

    private let server: StreamServer
    private let gate: LockGate
    private let io = DispatchQueue(label: "dev.appshare.upload.write", qos: .utility)
    private var statusOwner: ObjectIdentifier?
    private var statusForeground: UUID?
    private(set) var status = IncomingFileStatus.idle
    private(set) var idleAssertion: NSObjectProtocol?
    /// When the last transfer ended (systemUptime) and the connection it was on, for the lock's hold:
    /// a sender's next queued file follows within about 2 s of one ending.
    private var lastEndedAt: TimeInterval?
    private weak var lastEndedOn: NWConnection?
    private var active: Transfer? {
        didSet {
            if let ended = oldValue, active == nil {
                lastEndedAt = ProcessInfo.processInfo.systemUptime
                lastEndedOn = ended.connection
            }
            if let idleAssertion { ProcessInfo.processInfo.endActivity(idleAssertion) }
            idleAssertion = active.map { _ in
                ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "Receiving a file")
            }
        }
    }

    deinit {
        if let idleAssertion { ProcessInfo.processInfo.endActivity(idleAssertion) }
    }

    var canChangeFolder: Bool {
        guard active == nil else { return false }
        // Finish handing off a just-queued receipt or cancellation under its original grant.
        server.queue.sync {}
        return true
    }

    /// What Lock this Mac when the last device leaves reads at its tick (PrivacyLock): a file being
    /// received, or one ended a moment ago on a connection still open (its sender's next queued file may
    /// start right away), for the lock to wait on. Nothing for an old end or a link that left.
    func fileActivity(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> PrivacyPolicy.FileActivity {
        if active != nil { return .init(sending: true) }
        guard let at = lastEndedAt, let link = lastEndedOn, link.state == .ready else { return .init() }
        return .init(endedAgo: now - at)
    }

    func dismiss(_ token: UUID) {
        switch status {
        case .receiving(let current, _, _, _) where token == current: interrupt()
        case .saved(let current, _) where token == current:
            status = .idle
            statusOwner = nil
            statusForeground = nil
        case .failed(let current, _) where token == current:
            status = .idle
            statusOwner = nil
            statusForeground = nil
        default: break
        }
    }

    init(server: StreamServer, gate: LockGate) { self.server = server; self.gate = gate }

    /// What the Mac's menu says about a stopped upload, when it has anything to say: folder
    /// failures keep their existing words, and a corrupt or quiet transfer gets its own.
    static func failureSentence(_ reason: String) -> String? {
        switch reason {
        case "hashMismatch": return "The file was damaged on the way. Ask the device to send it again."
        case "timeout": return "The transfer stopped because the device went quiet."
        default: return FileTransfer.CancelReason.pathFailureSentence(reason)
        }
    }

    func interrupt(_ connection: ObjectIdentifier? = nil, foreground: UUID? = nil, reason: String = "cancelled") {
        // A running transfer's row ends with it. A saved or failed result is the Mac's receipt,
        // like the outgoing side's outcome: it stays (hidden while locked) until Dismiss or the
        // next transfer, whichever connection ended.
        if case .receiving = status, (connection == nil || statusOwner == connection),
           foreground == nil || statusForeground == foreground {
            if let sentence = Self.failureSentence(reason) {
                status = .failed(UUID(), message: sentence)
            } else {
                status = .idle
            }
            statusOwner = nil
            statusForeground = nil
        }
        guard let t = active, connection == nil || ObjectIdentifier(t.connection) == connection,
              foreground == nil || t.foreground.stamp == foreground else { return }
        t.cancelled.withLock { $0 = true }
        active = nil
        t.timer?.cancel()
        server.replyUpload(.cancel(.init(id: t.store.offer.id, reason: reason)), to: t.connection, grant: t.grant, lock: t.lock, foreground: t.foreground)
    }

    private func deadline(_ t: Transfer) {
        t.timer?.cancel()
        let timeout = DispatchWorkItem { [weak self, weak t] in
            guard let self, let t, self.active === t else { return }
            self.interrupt(reason: "timeout")
        }
        t.timer = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + FileTransfer.transferIdleTimeout, execute: timeout)
    }

    func receive(_ frame: UploadWire.Frame, connection: NWConnection, grant: UUID, folder: String, lock: LockGate.Snapshot,
                 foreground: UploadForeground, authorized: @escaping @MainActor () -> Bool, done: @escaping () -> Void) {
        func reject(_ reason: String) { server.replyUpload(.cancel(.init(id: frame.id, reason: reason)), to: connection, grant: grant, lock: lock, foreground: foreground) }
        guard foreground.current, authorized(), gate.snapshot == lock, lock.reading == .unlocked else { done(); return }
        if case .offer(let offer) = frame {
            if let t = active {
                if t.connection !== connection || t.store.offer.id != offer.id { reject("busy") }
                done(); return
            }
            do {
                let store = try HostFileStore(folder: folder, offer: offer)
                let t = Transfer(store, connection, grant, lock, foreground)
                t.authorized = authorized
                active = t
                statusOwner = ObjectIdentifier(connection)
                statusForeground = foreground.stamp
                status = .receiving(t.token, name: offer.name, received: 0, size: offer.size)
                deadline(t)
                server.replyUpload(.accept(.init(id: offer.id, window: UInt64(FileTransfer.chunkSize))), to: connection, grant: grant, lock: lock, foreground: foreground, remaining: offer.size)
                if offer.size == 0 { write(nil, to: t, done: done); return }
            } catch {
                let reason = (error as? HostFileStore.Failure)?.rawValue ?? "cantSave"
                reject(reason)
                if let sentence = FileTransfer.CancelReason.pathFailureSentence(reason) {
                    status = .failed(UUID(), message: sentence)
                }
            }
            done()
            return
        }
        guard let t = active, t.connection === connection, t.grant == grant, frame.id == t.store.offer.id,
              t.lock == lock, t.foreground.stamp == foreground.stamp, t.foreground.current, t.store.folder == folder else { done(); return }
        switch frame {
        case .cancel: interrupt(ObjectIdentifier(connection)); done()
        case .chunk(let chunk):
            guard !t.writing else { interrupt(reason: "invalid"); done(); return }
            write(chunk, to: t, done: done)
        default: done()
        }
    }

    private func write(_ chunk: FileTransfer.Chunk?, to t: Transfer, done: @escaping () -> Void) {
        t.writing = true
        let store = t.store
        io.async { [weak self] in
            let result = Result { () -> UInt64 in
                if let chunk { try store.write(chunk) }
                if store.written == store.offer.size { try store.verify() }
                return store.written
            }
            DispatchQueue.main.async {
                guard let self, self.active === t else { done(); return }
                guard t.foreground.current, t.authorized(), t.connection.state == .ready, self.gate.snapshot == t.lock else {
                    self.interrupt(reason: "cancelled"); done(); return
                }
                do {
                    let received = try result.get()
                    guard received == store.offer.size else {
                        t.writing = false
                        self.status = .receiving(t.token, name: store.offer.name, received: received, size: store.offer.size)
                        self.deadline(t)
                        self.server.replyUpload(.ack(.init(id: store.offer.id, received: received)), to: t.connection, grant: t.grant, lock: t.lock, foreground: t.foreground, remaining: store.offer.size - received)
                        done()
                        return
                    }
                    self.place(t, done: done)
                } catch {
                    t.writing = false
                    self.interrupt(reason: (error as? HostFileStore.Failure)?.rawValue ?? "cantSave")
                    done()
                }
            }
        }
    }

    /// Places the verified bytes away from the main thread, so a large copy never beachballs it.
    /// Each bounded step re-checks the upload authority, lock epoch and foreground through
    /// `HostFileStore.commit`, which holds those locks only around that step.
    private func place(_ t: Transfer, done: @escaping () -> Void) {
        // Every byte is here: a local copy is not device inactivity, so the quiet-device deadline
        // must not cancel a large save while it is placed.
        t.timer?.cancel()
        let server = self.server
        let store = t.store
        io.async { [weak self] in
            let placed = Result {
                try store.commit { _, placement in
                    guard !t.cancelled.withLock({ $0 }) else { return nil }
                    return server.whileUploadAuthorized(t.grant, for: ObjectIdentifier(t.connection), at: t.lock) {
                        t.foreground.whileCurrent(placement)
                    } ?? nil
                }
            }
            DispatchQueue.main.async {
                defer { done() }
                guard let self, self.active === t else { return }
                t.writing = false
                switch placed {
                case .success(let receipt):
                    self.active = nil
                    self.status = .saved(t.token, URL(fileURLWithPath: receipt.savedFolder).appendingPathComponent(receipt.savedName))
                    t.timer?.cancel()
                    self.server.replyUpload(.complete(receipt), to: t.connection, grant: t.grant, lock: t.lock, foreground: t.foreground)
                case .failure(let error):
                    self.interrupt(reason: (error as? HostFileStore.Failure)?.rawValue ?? "cantSave")
                }
            }
        }
    }
}
