import Foundation
import Network
import os
import StreamProtocol

/// Observable state of the Mac host's single active or most recent Mac → device file transfer.
package struct FileTransferStatus: Equatable {
    package enum Phase: Equatable {
        case idle
        case preparing(fileName: String, recipientName: String)
        case waitingForAcceptance(fileName: String, recipientName: String, size: UInt64)
        case sending(fileName: String, recipientName: String, sentBytes: UInt64, totalBytes: UInt64)
        case completed(fileName: String, recipientName: String)
        case failed(fileName: String?, message: String)
    }

    /// One Mac → device transfer attempt: the same across every phase it passes through, and
    /// never reused, so a menu action built for one transfer cannot act on the next one that
    /// happens to show the same file, device and phase.
    package let id: UUID

    package var phase: Phase = .idle

    package var isActive: Bool {
        switch phase {
        case .preparing, .waitingForAcceptance, .sending: return true
        case .idle, .completed, .failed: return false
        }
    }

    package init(phase: Phase = .idle, id: UUID = UUID()) {
        self.id = id
        self.phase = phase
    }
}

/// Mac host controller for explicit single-file transfer over kind 209.
/// Enforces single active transfer, exact paired-connection ownership fencing, bounded chunk reads
/// and in-flight windowing, timeouts, and immediate cleanup on lock, revoke, background, or disconnect.
@MainActor
final class HostFileTransfer {
    private final class ActiveTransfer {
        let token = UUID()
        let recipient: ScopedRecipientChoice
        let recipientName: String
        var session: FileSendSession
        var fileHandle: FileHandle?
        let liveBox = OSAllocatedUnfairLock(initialState: true)
        var readInFlight = false
        var timeoutTask: Task<Void, Never>?

        init(recipient: ScopedRecipientChoice, recipientName: String, session: FileSendSession, fileHandle: FileHandle) {
            self.recipient = recipient
            self.recipientName = recipientName
            self.session = session
            self.fileHandle = fileHandle
        }

        func invalidate() {
            liveBox.withLock { $0 = false }
            timeoutTask?.cancel()
            timeoutTask = nil
            if let handle = fileHandle {
                fileHandle = nil
                try? handle.close()
            }
        }
    }

    private struct PreparingTransfer {
        let token = UUID()
        let recipient: ScopedRecipientChoice
        let recipientName: String
        let cancelled = OSAllocatedUnfairLock(initialState: false)
    }

    private let server: StreamServer
    private let ioQueue = DispatchQueue(label: "dev.appshare.file.read", qos: .utility)
    private var preparing: PreparingTransfer?
    private var active: ActiveTransfer?
    // Complete confirms verification. The Galaxy may still be waiting for a save destination.
    private var completed: (id: String, fileName: String, recipient: ScopedRecipientChoice)?
    private var recipientIsCurrent: ((ScopedRecipientChoice) -> Bool)?

    private(set) var status = FileTransferStatus()

    init(server: StreamServer) {
        self.server = server
    }

    func start(fileURL: URL, to recipient: ScopedRecipientChoice, recipientName: String,
               update: (id: String, artifact: FileTransfer.UpdateArtifact)? = nil,
               isCurrent: @escaping (ScopedRecipientChoice) -> Bool) {
        guard !status.isActive else { return }
        completed = nil
        recipientIsCurrent = isCurrent
        guard isCurrent(recipient) else {
            status = .init(phase: .failed(fileName: nil, message: "That device is no longer connected."))
            return
        }
        let displayName = FileTransfer.sanitizeFileName(fileURL.lastPathComponent) ?? "file"
        let prep = PreparingTransfer(recipient: recipient, recipientName: recipientName)
        preparing = prep
        status = .init(phase: .preparing(fileName: displayName, recipientName: recipientName))

        let token = prep.token
        let cancelFlag = prep.cancelled
        ioQueue.async { [weak self] in
            let result = FileTransferIO.prepare(url: fileURL, isCancelled: { cancelFlag.withLock { $0 } })
            Task { @MainActor [weak self] in
                guard let self, self.preparing?.token == token else {
                    if case .success(let prepared) = result { try? prepared.handle.close() }
                    return
                }
                self.preparing = nil
                switch result {
                case .failure(let error):
                    if let update, error != .cancelled {
                        self.sendUpdateError(error.userMessage, id: update.id, to: recipient.connection)
                    }
                    if error == .cancelled {
                        if case .preparing = self.status.phase { self.status.phase = .idle }
                    } else {
                        self.status.phase = .failed(fileName: displayName, message: error.userMessage)
                    }
                case .success(let prepared):
                    self.beginPrepared(prepared, to: recipient, recipientName: recipientName, update: update,
                                       isCurrent: isCurrent)
                }
            }
        }
    }

    private func sendUpdateError(_ message: String, id: String, to connection: NWConnection) {
        server.sendFileTransfer(.updateInfo(.init(id: id, error: message)), to: connection)
    }

    private func beginPrepared(_ prepared: FileTransferIO.PreparedFile, to recipient: ScopedRecipientChoice,
                               recipientName: String, update: (id: String, artifact: FileTransfer.UpdateArtifact)?,
                               isCurrent: @escaping (ScopedRecipientChoice) -> Bool) {
        guard isCurrent(recipient) else {
            try? prepared.handle.close()
            status.phase = .failed(fileName: prepared.name, message: "That device is no longer connected.")
            return
        }
        if let update, prepared.size != update.artifact.size || prepared.sha256 != update.artifact.sha256 {
            try? prepared.handle.close()
            let message = "The staged update changed. Check for an update again."
            status.phase = .failed(fileName: prepared.name, message: message)
            sendUpdateError(message, id: update.id, to: recipient.connection)
            return
        }
        let name = update.map { "AppShare-Galaxy-\($0.artifact.versionName)-\($0.artifact.build).apk" } ?? prepared.name
        let offer = FileTransfer.Offer(id: update?.id ?? UUID().uuidString.lowercased(), name: name,
                                       size: prepared.size, sha256: prepared.sha256, mimeType: prepared.mimeType)
        guard let sendSession = FileSendSession(offer: offer, now: ProcessInfo.processInfo.systemUptime) else {
            try? prepared.handle.close()
            status.phase = .failed(fileName: prepared.name, message: "That file couldn’t be offered.")
            return
        }
        let transfer = ActiveTransfer(recipient: recipient, recipientName: recipientName,
                                      session: sendSession, fileHandle: prepared.handle)
        active = transfer
        status.phase = .waitingForAcceptance(fileName: offer.name, recipientName: recipientName, size: offer.size)
        startTimeoutWatch(for: transfer)

        let token = transfer.token
        let liveBox = transfer.liveBox
        server.sendFileTransfer(.offer(offer), to: recipient.connection, live: { liveBox.withLock { $0 } }) { [weak self] result in
            guard result != .sent else { return }
            Task { @MainActor [weak self] in
                guard let self, self.active?.token == token else { return }
                self.handleSendResult(result, isOffer: true)
            }
        }
    }

    func receive(_ message: StreamMessage, from connection: NWConnection) {
        guard let transfer = active else {
            if let completed, completed.recipient.connection === connection,
               recipientIsCurrent?(completed.recipient) == true,
               message.payload.count <= FileTransfer.maxDevicePayloadBytes,
               case .cancel(let cancel) = FileTransfer.Message.parse(message.payload),
               cancel.id == completed.id,
               let sentence = FileTransfer.CancelReason.pathFailureSentence(cancel.reason) {
                self.completed = nil
                status.phase = .failed(fileName: completed.fileName, message: sentence)
            }
            return
        }
        guard transfer.recipient.connection === connection,
              recipientIsCurrent?(transfer.recipient) == true else { return }
        guard message.payload.count <= FileTransfer.maxDevicePayloadBytes,
              let parsed = FileTransfer.Message.parse(message.payload) else {
            finishWithFailure(message: "Transfer stopped due to an invalid response.",
                              notifyReason: FileTransfer.CancelReason.invalid)
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        switch parsed {
        case .accept(let accept):
            guard accept.id == transfer.session.id else { return }
            guard transfer.session.onAccept(accept, now: now) else {
                finishWithFailure(message: "Transfer stopped due to an unexpected response.",
                                  notifyReason: FileTransfer.CancelReason.invalid)
                return
            }
            status.phase = .sending(fileName: transfer.session.offer.name,
                                    recipientName: transfer.recipientName,
                                    sentBytes: 0, totalBytes: transfer.session.offer.size)
            pumpChunks()
        case .ack(let ack):
            guard ack.id == transfer.session.id else { return }
            guard transfer.session.onAck(ack, now: now) else {
                finishWithFailure(message: "Transfer stopped due to an invalid acknowledgement.",
                                  notifyReason: FileTransfer.CancelReason.invalid)
                return
            }
            status.phase = .sending(fileName: transfer.session.offer.name,
                                    recipientName: transfer.recipientName,
                                    sentBytes: transfer.session.ackedOffset,
                                    totalBytes: transfer.session.offer.size)
            pumpChunks()
        case .complete(let complete):
            guard complete.id == transfer.session.id else { return }
            if transfer.session.onComplete(complete, now: now) {
                let fileName = transfer.session.offer.name
                let recipientName = transfer.recipientName
                transfer.invalidate()
                active = nil
                completed = (complete.id, fileName, transfer.recipient)
                status.phase = .completed(fileName: fileName, recipientName: recipientName)
            } else if !complete.verified {
                finishWithFailure(message: "The file couldn’t be verified on \(transfer.recipientName).",
                                  notifyReason: FileTransfer.CancelReason.hashMismatch)
            }
        case .cancel(let cancel):
            guard cancel.id == transfer.session.id else { return }
            guard transfer.session.onCancel(cancel) else { return }
            let fileName = transfer.session.offer.name
            let msg = Self.describeRemoteCancel(cancel.reason, recipientName: transfer.recipientName)
            transfer.invalidate()
            active = nil
            status.phase = .failed(fileName: fileName, message: msg)
        case .offer, .chunk, .updateCheck, .updateInfo, .updateDownload,
             .appleUpdateCheck, .appleUpdateInfo, .appleUpdateInstall:
            break
        }
    }

    func cancelByUser(_ id: UUID? = nil) {
        if let id, id != status.id { return }
        cancelInternal(reason: FileTransfer.CancelReason.cancelled,
                       userMessage: nil, notifyPeer: true, resetToIdle: true)
    }

    func macLocked() {
        completed = nil
        guard preparing != nil || active != nil else { return }
        cancelInternal(reason: FileTransfer.CancelReason.locked,
                       userMessage: "File transfer stopped because this Mac locked.",
                       notifyPeer: true, resetToIdle: false)
    }

    func peerBackgrounded(_ id: ObjectIdentifier) {
        if preparing?.recipient.id == id || active?.recipient.id == id {
            cancelInternal(reason: FileTransfer.CancelReason.background,
                           userMessage: "File transfer stopped because the device left AppShare.",
                           notifyPeer: false, resetToIdle: false)
        }
    }

    func peerDisconnected(_ id: ObjectIdentifier) {
        if completed?.recipient.id == id { completed = nil }
        if preparing?.recipient.id == id || active?.recipient.id == id {
            cancelInternal(reason: FileTransfer.CancelReason.disconnected,
                           userMessage: "File transfer stopped because the device disconnected.",
                           notifyPeer: false, resetToIdle: false)
        }
    }

    func peerRevoked(_ id: ObjectIdentifier) {
        if completed?.recipient.id == id { completed = nil }
        if preparing?.recipient.id == id || active?.recipient.id == id {
            cancelInternal(reason: FileTransfer.CancelReason.disconnected,
                           userMessage: "File transfer stopped because this device’s access was removed.",
                           notifyPeer: false, resetToIdle: false)
        }
    }

    func shutdown() {
        completed = nil
        cancelInternal(reason: FileTransfer.CancelReason.cancelled,
                       userMessage: nil, notifyPeer: false, resetToIdle: true)
    }

    func dismissStatus(_ id: UUID? = nil) {
        guard !status.isActive else { return }
        if let id, id != status.id { return }
        status.phase = .idle
    }

    private func pumpChunks() {
        guard let transfer = active, !transfer.readInFlight,
              transfer.session.phase == .sending else { return }
        guard recipientIsCurrent?(transfer.recipient) == true else {
            finishWithFailure(message: "File transfer stopped because the device disconnected.", notifyReason: nil)
            return
        }
        let allowance = server.fileTransferAllowance(for: transfer.recipient.connection)
        guard let range = transfer.session.nextChunkRange(maxWindowBytes: allowance.windowBytes,
                                                          maxChunkBytes: allowance.chunkPayloadBytes),
              let handle = transfer.fileHandle else { return }
        transfer.readInFlight = true
        let token = transfer.token
        let transferID = transfer.session.id
        let offset = range.lowerBound
        let length = Int(range.count)
        let endOffset = range.upperBound
        let liveBox = transfer.liveBox

        ioQueue.async { [weak self] in
            let chunkData = FileTransferIO.readChunk(from: handle, offset: offset, length: length,
                                                     isCancelled: { !liveBox.withLock { $0 } })
            Task { @MainActor [weak self] in
                guard let self, let current = self.active, current.token == token else { return }
                current.readInFlight = false
                guard current.session.phase == .sending,
                      self.recipientIsCurrent?(current.recipient) == true else { return }
                guard let chunkData, chunkData.count == length else {
                    self.finishWithFailure(message: "AppShare couldn’t finish reading the file.",
                                           notifyReason: FileTransfer.CancelReason.failed)
                    return
                }
                let now = ProcessInfo.processInfo.systemUptime
                guard current.session.noteChunkSent(endOffset: endOffset, now: now) else {
                    self.finishWithFailure(message: "File transfer stopped.",
                                           notifyReason: FileTransfer.CancelReason.failed)
                    return
                }
                let chunk = FileTransfer.Chunk(id: transferID, offset: offset, data: chunkData)
                self.server.sendFileTransfer(.chunk(chunk), to: current.recipient.connection,
                                             live: { liveBox.withLock { $0 } }) { [weak self] result in
                    Task { @MainActor [weak self] in
                        guard let self, self.active?.token == token else { return }
                        if result == .sent {
                            self.pumpChunks()
                        } else {
                            self.handleSendResult(result, isOffer: false)
                        }
                    }
                }
                self.pumpChunks()
            }
        }
    }

    private func handleSendResult(_ result: FileTransferSendResult, isOffer: Bool) {
        switch result {
        case .sent, .cancelled:
            return
        case .disconnected:
            finishWithFailure(
                message: isOffer ? "Couldn’t send the file offer." : "File transfer stopped because the device disconnected.",
                notifyReason: nil
            )
        case .revoked:
            finishWithFailure(
                message: "File transfer stopped because this device’s access was removed.",
                notifyReason: nil
            )
        case .locked:
            finishWithFailure(
                message: "File transfer stopped because this Mac locked.",
                notifyReason: nil
            )
        case .backgroundPaused:
            finishWithFailure(
                message: "File transfer stopped because the device left AppShare.",
                notifyReason: nil
            )
        case .policyRefused:
            finishWithFailure(
                message: isOffer ? "Couldn’t send the file offer." : "File transfer couldn’t be sent to this device.",
                notifyReason: FileTransfer.CancelReason.failed
            )
        }
    }

    private func startTimeoutWatch(for transfer: ActiveTransfer) {
        let token = transfer.token
        transfer.timeoutTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, let current = self.active, current.token == token else { return }
                let now = ProcessInfo.processInfo.systemUptime
                if current.session.isTimedOut(now: now) {
                    let message = current.session.phase == .offered
                        ? "\(current.recipientName) didn’t respond to the file offer."
                        : "File transfer timed out."
                    self.finishWithFailure(message: message, notifyReason: FileTransfer.CancelReason.timeout)
                    return
                }
            }
        }
    }

    private func finishWithFailure(message: String, notifyReason: String?) {
        guard let transfer = active else { return }
        let fileName = transfer.session.offer.name
        let cancelMsg = notifyReason.flatMap { transfer.session.cancelLocally(reason: $0) }
        let connection = transfer.recipient.connection
        transfer.invalidate()
        active = nil
        if let cancelMsg {
            server.sendFileTransfer(.cancel(cancelMsg), to: connection)
        }
        status.phase = .failed(fileName: fileName, message: message)
    }

    private func cancelInternal(reason: String, userMessage: String?, notifyPeer: Bool, resetToIdle: Bool) {
        if let prep = preparing {
            prep.cancelled.withLock { $0 = true }
            preparing = nil
            status.phase = resetToIdle ? .idle
                : .failed(fileName: nil, message: userMessage ?? "Transfer cancelled.")
        }
        guard let transfer = active else { return }
        let fileName = transfer.session.offer.name
        let cancelMsg = transfer.session.cancelLocally(reason: reason)
        let connection = transfer.recipient.connection
        transfer.invalidate()
        active = nil
        if notifyPeer, let cancelMsg {
            server.sendFileTransfer(.cancel(cancelMsg), to: connection)
        }
        status.phase = resetToIdle ? .idle
            : .failed(fileName: fileName, message: userMessage ?? "Transfer cancelled.")
    }

    private static func describeRemoteCancel(_ reason: String, recipientName: String) -> String {
        if let sentence = FileTransfer.CancelReason.pathFailureSentence(reason) { return sentence }
        switch reason {
        case FileTransfer.CancelReason.declined: return "\(recipientName) declined the file."
        case FileTransfer.CancelReason.busy: return "\(recipientName) is already receiving a file."
        case FileTransfer.CancelReason.background: return "\(recipientName) left AppShare."
        case FileTransfer.CancelReason.locked: return "\(recipientName) is locked."
        case FileTransfer.CancelReason.hashMismatch: return "The file didn’t verify on \(recipientName)."
        case FileTransfer.CancelReason.storage: return "\(recipientName) couldn’t store the file."
        case FileTransfer.CancelReason.timeout: return "The transfer timed out."
        case FileTransfer.CancelReason.cancelled: return "\(recipientName) cancelled the transfer."
        default: return "Transfer stopped."
        }
    }
}
