import Combine
import Foundation
import Network
import os
import StreamProtocol
import UIKit

/// Owned by a single viewer window. The socket, pairing generation and host launch are captured before
/// opening a picker or accepting a handoff, and checked again after every asynchronous operation.
final class AppleFileSender: ObservableObject {
    enum SceneRequirement { case active, foreground, attached }
    struct Owner: Equatable {
        let sceneLifetime: UUID
        let grant: UInt64
        let socket: NWConnection
        let pairing: MacTerminalSessionStore.Pairing
        let launch: String

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.sceneLifetime == rhs.sceneLifetime && lhs.socket === rhs.socket && lhs.grant == rhs.grant
                && lhs.pairing == rhs.pairing && lhs.launch == rhs.launch
        }
    }
    private weak var client: StreamClient?
    private let io = DispatchQueue(label: "dev.appshare.upload.read", qos: .utility)
    private var owner: Owner?
    private var cancellation = OSAllocatedUnfairLock(initialState: false)
    private var urls = [URL]()
    private var outbox: URL?
    private var scoped: URL?
    private var file: FileTransferIO.PreparedFile?
    private var session: FileSendSession?
    private var reading = false
    private var clock: DispatchWorkItem?
    private var paths = [String]()
    private(set) var generation = UUID()
    private var pending = false
    @Published var picking = false
    @Published private(set) var status: String?
    @Published private(set) var saved = false
    var needsConfirmation: Bool { pending }
    init(_ client: StreamClient) { self.client = client }

    func pick() {
        guard !busy, let owner = client?.uploadOwner() else { return }
        clear()
        self.owner = owner
        picking = true
    }

    func picked(_ result: Result<URL, Error>, generation: UUID) {
        guard generation == self.generation else { return }
        guard current(.active) else { clear(); return }
        guard case .success(let url) = result else { clear(); return }
        urls = [url]
        prepare()
    }

    func take(_ files: [SharedInboxServer.ReceivedFile], immediately: Bool) -> Bool {
        guard !busy, !files.isEmpty, let owner = client?.uploadOwner(.attached) else { return false }
        clear()
        self.owner = owner
        urls = files.map(\.url)
        outbox = files[0].url.deletingLastPathComponent()
        if immediately && current(.active) { prepare() }
        else {
            pending = true
            status = "Send \(files.count == 1 ? files[0].name : "\(files.count) files") to \(client?.hostName ?? "Mac")?"
            arm(60)
        }
        return true
    }

    private func current(_ scene: SceneRequirement) -> Bool {
        guard let owner else { return false }
        return client?.canUpload(owner, scene) == true
    }

    var busy: Bool { picking || pending || !urls.isEmpty }
    func confirm() {
        guard pending, current(.active) else { return }
        pending = false
        prepare()
    }

    private func prepare() {
        guard current(.foreground), let url = urls.first else { clear(); return }
        if outbox == nil, url.startAccessingSecurityScopedResource() { scoped = url }
        status = "Preparing \(url.lastPathComponent)…"
        arm(FileTransfer.offerTimeout)
        let flag = cancellation
        io.async {
            let result = FileTransferIO.prepare(url: url, maximum: UploadWire.maxFileSize, followSymlinks: false) { flag.withLock { $0 } }
            DispatchQueue.main.async { [weak self] in
                guard !flag.withLock({ $0 }), let self else { return }
                guard self.current(.foreground), let owner = self.owner else { self.clear(); return }
                switch result {
                case .failure(let error): self.fail(error.userMessage)
                case .success(let file):
                    let offer = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: UploadNames.clean(file.name),
                                                   size: file.size, sha256: file.sha256, mimeType: file.mimeType)
                    guard let session = FileSendSession(offer: offer, now: self.now, maximum: UploadWire.maxFileSize) else {
                        self.fail("This file can’t be sent."); return
                    }
                    self.file = file
                    self.session = session
                    self.status = "Sending \(offer.name)…"
                    guard self.client?.sendUpload(.offer(offer), owner) == true else { self.fail("The file connection ended."); return }
                    self.arm(FileTransfer.offerTimeout)
                }
            }
        }
    }

    private var now: Double { ProcessInfo.processInfo.systemUptime }
    func receive(_ frame: UploadWire.Frame, on socket: NWConnection) {
        guard current(.foreground), owner?.socket === socket, var s = session, s.id == frame.id else { return }
        switch frame {
        case .accept(let v):
            guard s.onAccept(v, now: now) else { return }
        case .ack(let v):
            guard v.received > s.ackedOffset else { return }
            guard s.onAck(v, now: now) else { fail("The Mac acknowledged an invalid offset."); return }
            if s.offer.size > 0 {
                let text = "Sending \(s.offer.name)… \(100 * s.ackedOffset / s.offer.size)%"
                if text != status { status = text }
            }
        case .cancel(let v): fail("The Mac stopped this transfer (\(v.reason))."); return
        case .complete(let v):
            guard let path = v.path, s.onComplete(.init(id: v.id, verified: v.verified), now: now) else { return }
            releaseFile()
            paths.append(path)
            urls.removeFirst()
            if !urls.isEmpty {
                // Remain below the Mac’s per-peer offer admission limit, including empty files.
                let flag = cancellation
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.52) { [weak self] in
                    if !flag.withLock({ $0 }) { self?.prepare() }
                }
            } else {
                removeOutbox()
                saved = true
                status = "Saved in \((v.savedFolder as NSString).lastPathComponent)"
                restartReceiptClock()
                UIAccessibility.post(notification: .announcement, argument: status)
            }
            return
        default: return
        }
        session = s
        arm(FileTransfer.transferIdleTimeout)
        pump()
    }

    private func pump() {
        guard !reading, current(.foreground), let s = session, let file, let range = s.nextChunkRange() else { return }
        let flag = cancellation
        reading = true
        io.async {
            let data = FileTransferIO.readChunk(from: file.handle, offset: range.lowerBound, length: Int(range.count)) { flag.withLock { $0 } }
            DispatchQueue.main.async { [weak self] in
                guard !flag.withLock({ $0 }), let self, self.session?.id == s.id else { return }
                self.reading = false
                guard self.current(.foreground), let owner = self.owner, let data,
                      self.session?.noteChunkSent(endOffset: range.upperBound, now: self.now) == true,
                      self.client?.sendUpload(.chunk(.init(id: s.id, offset: range.lowerBound, data: data)), owner) == true
                else { self.fail("The transfer was interrupted."); return }
                self.pump()
            }
        }
    }

    var copyTitle: String { paths.count > 1 ? "Copy Paths" : "Copy Path" }
    func copy() {
        guard current(.active), saved, let owner, let value = UploadPaths.shellFormatPaths(paths) else { return }
        if client?.copySavedPaths(value, owner: owner) == true { clear() }
    }

    func restartReceiptClock() {
        guard saved else { return }
        clock?.cancel()
        if !UIAccessibility.isVoiceOverRunning { arm(12) }
    }

    private func arm(_ seconds: TimeInterval) {
        clock?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.busy { self.fail("The file transfer timed out.") } else { self.clear() }
        }
        clock = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func releaseFile() {
        file = nil
        session = nil
        scoped?.stopAccessingSecurityScopedResource()
        scoped = nil
    }

    private func removeOutbox() {
        if let outbox { try? FileManager.default.removeItem(at: outbox) }
        outbox = nil
    }

    private func fail(_ message: String) { clear(); status = message; arm(12) }

    func dismiss() {
        // An error with no remaining owner can still be dismissed in its own active viewer.
        guard owner == nil ? client?.sceneInFront == true : current(.active) else { return }
        clear()
    }

    func clear() {
        if let s = session, let owner { _ = client?.sendUpload(.cancel(.init(id: s.id, reason: "cancelled")), owner) }
        generation = UUID()
        cancellation.withLock { $0 = true }
        cancellation = OSAllocatedUnfairLock(initialState: false)
        clock?.cancel()
        clock = nil
        releaseFile()
        removeOutbox()
        reading = false
        owner = nil
        urls = []
        paths = []
        picking = false
        pending = false
        saved = false
        status = nil
    }
}
