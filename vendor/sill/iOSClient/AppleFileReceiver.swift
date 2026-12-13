import Combine
import Foundation
import Network
import StreamProtocol

/// One explicitly accepted file on an exact paired connection. UI and transfer state are on main.
/// The receipt and all filesystem operations belong to the serial file queue.
final class AppleFileReceiver: ObservableObject {
    enum State: Equatable {
        case idle
        case offered(FileTransfer.Offer, UUID)
        case receiving(FileTransfer.Offer, UInt64)
        case ready(FileTransfer.Offer)
        case notice(String)
    }

    struct Export: Identifiable {
        let id = UUID()
        let url: URL
    }

    /// The one notice that reports success; the card draws it as a success banner, every other notice
    /// as an error banner.
    static let savedNotice = "Saved to Files."

    @Published private(set) var state: State = .idle
    @Published private(set) var export: Export?

    private final class Transfer {
        let id = UUID()
        let offer: FileTransfer.Offer
        let owner: NWConnection
        // Main thread. Reserve incoming offsets before queueing disk work, so the outstanding
        // window includes writes that have not been acknowledged yet.
        var accepted = false
        var nextOffset: UInt64 = 0
        var acknowledged: UInt64 = 0
        var lastProgressAt: TimeInterval = 0
        var verifiedURL: URL?
        // File queue only.
        var receipt: AppleFileReceipt?
        private let lock = NSLock()
        private var valid = true
        var live: Bool { lock.withLock { valid } }
        func invalidate() { lock.withLock { valid = false } }

        init(offer: FileTransfer.Offer, owner: NWConnection) {
            self.offer = offer
            self.owner = owner
        }
    }

    private weak var client: StreamClient?
    private let files = DispatchQueue(label: "appshare.file-receipts", qos: .utility)
    private var transfer: Transfer?
    private var deadline: DispatchWorkItem?

    init(client: StreamClient) { self.client = client }

    /// `handled` returns the network reader's admission slot. Disk-bound chunks hold their slot
    /// until the write's result is applied on main.
    func receive(_ message: FileTransfer.Message, on owner: NWConnection, handled: @escaping () -> Void) {
        switch message {
        case .offer(let offer):
            defer { handled() }
            if let transfer {
                // A repeat of the active offer cannot extend the consent deadline or cancel it.
                if transfer.owner === owner, transfer.offer.id == offer.id { return }
                _ = client?.sendFileControl(.cancel(.init(id: offer.id, reason: FileTransfer.CancelReason.busy)), on: owner)
                return
            }
            let current = Transfer(offer: offer, owner: owner)
            transfer = current
            state = .offered(offer, current.id)
            scheduleDeadline(current, after: FileTransfer.offerTimeout)
        case .chunk(let chunk):
            receiveChunk(chunk, on: owner, handled: handled)
        case .cancel(let cancel):
            defer { handled() }
            guard let current = transfer, current.owner === owner, current.offer.id == cancel.id,
                  current.verifiedURL == nil else { return }
            finish(current, notice: "The Mac ended the file transfer.")
        case .accept, .ack, .complete, .updateCheck, .updateInfo, .updateDownload, .appleUpdateCheck, .appleUpdateInfo, .appleUpdateInstall:
            handled()
        }
    }

    func overloaded(id: String, on owner: NWConnection) {
        guard let current = transfer, current.owner === owner, current.offer.id == id,
              current.verifiedURL == nil else { return }
        finish(current, reason: FileTransfer.CancelReason.invalid, notice: "The transfer exceeded the receive queue.")
    }

    private func offeredTransfer(_ id: UUID) -> Transfer? {
        guard case .offered(_, let displayedID) = state, displayedID == id,
              let current = transfer, current.id == id else { return nil }
        return current
    }

    func accept(_ id: UUID) {
        guard let current = offeredTransfer(id) else { return }
        guard client?.canReceiveFile(on: current.owner) == true else { finish(current); return }
        state = .receiving(current.offer, 0)
        scheduleDeadline(current, after: FileTransfer.transferIdleTimeout)
        files.async { [weak self] in
            guard current.live else { return }
            let result = Result<URL?, Error> {
                let receipt = try AppleFileReceipt(offer: current.offer)
                current.receipt = receipt
                if current.offer.size > 0 { return nil }
                try receipt.verify()
                return receipt.url
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.checkOwnership(current) else { return }
                switch result {
                case .failure(let error):
                    self.fail(current, error)
                case .success(let url):
                    let accept = FileTransfer.Accept(id: current.offer.id, window: FileTransfer.maxWindowBytes)
                    guard self.send(.accept(accept), for: current) else { self.connectionLost(current); return }
                    current.accepted = true
                    if let url { self.complete(current, verifiedURL: url) }
                }
            }
        }
    }

    private func receiveChunk(_ chunk: FileTransfer.Chunk, on owner: NWConnection, handled: @escaping () -> Void) {
        guard let current = transfer, current.owner === owner, current.offer.id == chunk.id,
              current.verifiedURL == nil else { handled(); return }
        let end = chunk.offset + UInt64(chunk.data.count)
        guard current.accepted, chunk.offset == current.nextOffset, end <= current.offer.size,
              end - current.acknowledged <= FileTransfer.maxWindowBytes else {
            handled()
            finish(current, reason: FileTransfer.CancelReason.invalid, notice: "The transfer arrived out of order.")
            return
        }
        current.nextOffset = end
        files.async { [weak self] in
            guard current.live, let receipt = current.receipt else { handled(); return }
            let result = Result<URL?, Error> {
                try receipt.append(chunk)
                if end < current.offer.size { return nil }
                try receipt.verify()
                return receipt.url
            }
            DispatchQueue.main.async { [weak self] in
                defer { handled() }
                guard let self, self.checkOwnership(current) else { return }
                switch result {
                case .failure(let error):
                    self.fail(current, error)
                case .success(let url):
                    guard self.send(.ack(.init(id: chunk.id, received: end)), for: current) else {
                        self.connectionLost(current)
                        return
                    }
                    current.acknowledged = end
                    if let url {
                        self.complete(current, verifiedURL: url)
                    } else {
                        let now = ProcessInfo.processInfo.systemUptime
                        if now - current.lastProgressAt >= 0.1 {
                            current.lastProgressAt = now
                            self.state = .receiving(current.offer, end)
                        }
                        self.scheduleDeadline(current, after: FileTransfer.transferIdleTimeout)
                    }
                }
            }
        }
    }

    private func complete(_ current: Transfer, verifiedURL: URL) {
        guard send(.complete(.init(id: current.offer.id, verified: true)), for: current) else {
            connectionLost(current)
            return
        }
        deadline?.cancel()
        deadline = nil
        current.verifiedURL = verifiedURL
        state = .ready(current.offer)
    }

    func decline(_ id: UUID) {
        guard let current = offeredTransfer(id) else { return }
        finish(current, reason: FileTransfer.CancelReason.declined)
    }

    func cancel() {
        guard let current = transfer, export == nil else { return }
        if case .offered = state { return }
        finish(current, reason: current.verifiedURL == nil ? FileTransfer.CancelReason.cancelled : nil)
    }

    func dismissNotice() { if case .notice = state { state = .idle } }

    func beginExport(relinquishInput: () -> Void = {}) -> Bool {
        guard export == nil, let current = transfer, current.live, let url = current.verifiedURL,
              client?.canReceiveFile(on: current.owner) == true else { return false }
        relinquishInput()
        export = Export(url: url)
        return true
    }

    func endExport(_ request: Export, saved: Bool) {
        guard export?.id == request.id, let current = transfer else { return }
        export = nil
        if saved { finish(current, notice: Self.savedNotice) }
        else if !current.live || client?.canReceiveFile(on: current.owner, requireForeground: false) != true {
            finish(current)
        }
        // A cancelled Files picker keeps the verified receipt available while the original
        // session still owns it.
    }

    func interrupt(reason: String? = nil, preservingExport: Bool = false) {
        if let current = transfer {
            // A user-selected export is already in Files' hands. Keep the source until the
            // picker returns, including when a provider temporarily backgrounds the app.
            if export != nil {
                if !preservingExport { current.invalidate() }
                return
            }
            finish(current, reason: current.verifiedURL == nil ? reason : nil)
        } else {
            state = .idle
        }
    }

    private func checkOwnership(_ current: Transfer) -> Bool {
        guard transfer === current else { return false }
        guard client?.canReceiveFile(on: current.owner) == true else {
            connectionLost(current)
            return false
        }
        return true
    }

    private func send(_ message: FileTransfer.Message, for current: Transfer) -> Bool {
        transfer === current && client?.sendFileControl(message, on: current.owner) == true
    }

    private func connectionLost(_ current: Transfer) {
        finish(current, notice: "The connection ended before the file was received.")
    }

    private func fail(_ current: Transfer, _ error: Error) {
        switch error as? AppleFileReceipt.Fault {
        case .invalid:
            finish(current, reason: FileTransfer.CancelReason.invalid, notice: "The file data was incomplete.")
        case .hashMismatch:
            finish(current, reason: FileTransfer.CancelReason.hashMismatch, notice: "The file didn’t pass verification. Send it again.")
        case .storage, nil:
            finish(current, reason: FileTransfer.CancelReason.storage, notice: "AppShare couldn’t store the file.")
        }
    }

    private func scheduleDeadline(_ current: Transfer, after interval: TimeInterval) {
        deadline?.cancel()
        let work = DispatchWorkItem { [weak self, weak current] in
            guard let self, let current, self.transfer === current else { return }
            self.finish(current, reason: FileTransfer.CancelReason.timeout, notice: "The file transfer timed out.")
        }
        deadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + interval, execute: work)
    }

    private func finish(_ current: Transfer, reason: String? = nil, notice: String? = nil) {
        guard transfer === current else { return }
        if let reason { _ = send(.cancel(.init(id: current.offer.id, reason: reason)), for: current) }
        current.invalidate()
        transfer = nil
        deadline?.cancel()
        deadline = nil
        files.async {
            current.receipt?.discard()
            current.receipt = nil
        }
        state = notice.map(State.notice) ?? .idle
    }
}
