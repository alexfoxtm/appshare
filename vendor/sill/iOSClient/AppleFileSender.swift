import Combine
import Foundation
import Network
import os
import StreamProtocol
import UIKit
import UniformTypeIdentifiers

/// Owned by a single viewer window. The socket, pairing generation and host launch are captured before
/// opening a picker, resolving a drop or accepting a handoff, and checked again after asynchronous work.
final class AppleFileSender: ObservableObject {
    enum SceneRequirement { case active, foreground, attached }
    struct Owner: Equatable {
        let sceneLifetime: UUID
        let grant: UInt64
        let hostGrant: UUID?
        let socket: NWConnection
        let pairing: MacTerminalSessionStore.Pairing
        let launch: String

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.sceneLifetime == rhs.sceneLifetime && lhs.socket === rhs.socket && lhs.grant == rhs.grant
                && lhs.hostGrant == rhs.hostGrant && lhs.pairing == rhs.pairing && lhs.launch == rhs.launch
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
    private(set) var needsConfirmation = false
    private var dropProgress: Progress?
    @Published var picking = false
    @Published private(set) var status: String?
    @Published private(set) var saved = false
    init(_ client: StreamClient) { self.client = client }

    deinit {
        cancellation.withLock { $0 = true }
        dropProgress?.cancel()
        removeOutbox()
    }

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
        else { queueConfirmation(files.count == 1 ? files[0].name : "\(files.count) files") }
        return true
    }

    func canDrop(in scene: UIWindowScene) -> Bool { dropOwner(in: scene) != nil }

    private func dropOwner(in scene: UIWindowScene) -> Owner? {
        guard !busy else { return nil }
        return client?.pictureDropOwner(in: scene)
    }

    // Claim the representation before UIDropInteraction's performDrop returns.
    func drop(_ provider: NSItemProvider, type: UTType, in scene: UIWindowScene) {
        guard let owner = dropOwner(in: scene) else { return }
        clear()
        self.owner = owner
        let flag = cancellation
        let suggested = provider.suggestedName
        let finish: @MainActor @Sendable (Result<URL, FileTransferIO.PrepareError>) -> Void = { [weak self] result in
            if let self, !flag.withLock({ $0 }) {
                self.dropProgress = nil
                if self.current(.foreground) {
                    switch result {
                    case .failure(let error): self.fail(error.userMessage)
                    case .success(let staged):
                        self.outbox = staged.deletingLastPathComponent()
                        self.urls = [staged]
                        self.queueConfirmation(staged.lastPathComponent)
                    }
                    return
                }
                self.clear()
            }
            if case .success(let staged) = result {
                try? FileManager.default.removeItem(at: staged.deletingLastPathComponent())
            }
        }
        let resolve: @Sendable (URL?, Bool) -> Void = { source, requiresSecurityScope in
            guard !flag.withLock({ $0 }) else { return }
            guard let source, source.isFileURL,
                  !requiresSecurityScope || source.startAccessingSecurityScopedResource() else {
                DispatchQueue.main.async { finish(.failure(.unreadable)) }
                return
            }
            defer { if requiresSecurityScope { source.stopAccessingSecurityScopedResource() } }
            let result = Self.stageDrop(source, suggested: suggested, type: type, cancelled: { flag.withLock { $0 } })
            DispatchQueue.main.async { finish(result) }
        }
        if type.conforms(to: .fileURL) {
            dropProgress = provider.loadObject(ofClass: NSURL.self) { object, error in
                resolve(error == nil ? object as? URL : nil, true)
            }
        } else {
            dropProgress = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                resolve(error == nil ? url : nil, false)
            }
        }
        status = "Preparing dropped file…"
        arm(FileTransfer.offerTimeout)
    }

    // Keep the provider's first concrete file type. A preview may be registered after the original.
    static func dropType(for provider: NSItemProvider) -> UTType? {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        guard !types.contains(where: { $0.conforms(to: .directory) || $0.conforms(to: .package) || $0.conforms(to: .livePhoto) })
        else { return nil }
        let hasLink = types.contains { $0.conforms(to: .url) && !$0.conforms(to: .fileURL) }
        return types.first {
            $0 != .data && $0.conforms(to: .data) && !$0.conforms(to: .url) && !(hasLink && $0.conforms(to: .text))
        } ?? types.first { $0.conforms(to: .fileURL) }
            ?? (!hasLink && types.contains(.data) ? .data : nil)
    }

    // The provider can delete its temporary URL as soon as the completion returns.
    private static func stageDrop(_ url: URL, suggested: String?, type: UTType,
                                  cancelled: () -> Bool) -> Result<URL, FileTransferIO.PrepareError> {
        guard !cancelled() else { return .failure(.cancelled) }
        let base = suggested?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name: String
        if type == .data {
            let filename = base ?? url.lastPathComponent
            name = UploadNames.clean(filename)
            guard FileTransfer.isValidFileName(filename), name != UploadNames.fallback || filename == name else {
                return .failure(.invalidName)
            }
        } else {
            let stem = base.flatMap { $0.isEmpty ? nil : $0 } ?? url.deletingPathExtension().lastPathComponent
            let ext = type.preferredFilenameExtension ?? url.pathExtension
            let stemExtension = (stem as NSString).pathExtension
            let stemType = UTType(filenameExtension: stemExtension)
            let hasExtension = stemExtension.caseInsensitiveCompare(ext) == .orderedSame
                || stemType.map { type.conforms(to: $0) || $0.conforms(to: type) } == true
            name = UploadNames.clean(ext.isEmpty || hasExtension ? stem : "\(stem).\(ext)")
        }

        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return .failure(.unreadable) }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, metadata.st_size >= 0 else { return .failure(.unreadable) }
        guard (metadata.st_mode & S_IFMT) == S_IFREG else { return .failure(.notRegularFile) }
        guard UInt64(metadata.st_size) <= UploadWire.maxFileSize else { return .failure(.tooLarge(maxBytes: UploadWire.maxFileSize)) }

        // Static initialization finishes before any scene can create a drop directory.
        _ = Self.sweepAbandonedDrops
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("\(dropFolderPrefix)\(UUID().uuidString)", isDirectory: true)
        let target = folder.appendingPathComponent(name)
        var staged = false
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { if !staged { try? fm.removeItem(at: folder) } }
            let out = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard out >= 0 else { return .failure(.unreadable) }
            let output = FileHandle(fileDescriptor: out, closeOnDealloc: true)
            var remaining = UInt64(metadata.st_size)
            while remaining > 0 {
                guard !cancelled() else { return .failure(.cancelled) }
                let limit = Int(min(remaining, UInt64(FileTransfer.chunkSize)))
                let copied = try autoreleasepool { () throws -> Int in
                    guard let chunk = try input.read(upToCount: limit), !chunk.isEmpty else { return 0 }
                    try output.write(contentsOf: chunk)
                    return chunk.count
                }
                guard copied > 0 else { return .failure(.changedDuringRead) }
                remaining -= UInt64(copied)
            }
            guard !cancelled() else { return .failure(.cancelled) }
            guard try input.read(upToCount: 1)?.isEmpty != false else { return .failure(.changedDuringRead) }
            try output.close()
            staged = true
            return .success(target)
        } catch {
            return .failure(.unreadable)
        }
    }

    private static let dropFolderPrefix = "appshare-drop-"
    static let sweepAbandonedDrops: Void = {
        let root = FileManager.default.temporaryDirectory.path
        let rootFD = open(root, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else { return }
        defer { close(rootFD) }
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: root) else { return }
        for entry in entries where entry.hasPrefix(dropFolderPrefix) {
            let suffix = String(entry.dropFirst(dropFolderPrefix.count))
            guard UUID(uuidString: suffix)?.uuidString == suffix else { continue }
            let fd = openat(rootFD, entry, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { continue }
            guard let dir = fdopendir(fd) else { close(fd); continue }
            // Drops stage a flat directory. Remove entries without following links or recursing.
            while let child = readdir(dir) {
                withUnsafePointer(to: &child.pointee.d_name) { name in
                    name.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                        guard strcmp($0, ".") != 0, strcmp($0, "..") != 0 else { return }
                        _ = unlinkat(fd, $0, 0)
                    }
                }
            }
            closedir(dir)
            _ = unlinkat(rootFD, entry, AT_REMOVEDIR)
        }
    }()

    private func queueConfirmation(_ name: String) {
        needsConfirmation = true
        status = "Send \(name) to \(client?.hostName ?? "Mac")?"
        arm(60)
    }

    private func current(_ scene: SceneRequirement) -> Bool {
        guard let owner else { return false }
        return client?.canUpload(owner, scene) == true
    }

    var busy: Bool { picking || dropProgress != nil || needsConfirmation || !urls.isEmpty }
    func confirm() {
        guard needsConfirmation, current(.active) else { return }
        needsConfirmation = false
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
                                                   size: file.size, sha256: file.sha256, mimeType: file.mimeType,
                                                   uploadGrant: owner.hostGrant)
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

    /// The reason the Mac sends with a cancel frame, as something a person can act on.
    static func describeMacCancel(_ reason: String) -> String {
        switch reason {
        case "cantSave":
            return "The Mac could not save the file. Check that the destination folder on the Mac can be written to, then try again."
        case "noRoom":
            return "The Mac does not have enough free space for this file. Free up space on the Mac, then try again."
        case "invalid":
            return "The Mac received data it could not use. Try sending the file again."
        case "hashMismatch":
            return "The file did not arrive intact. Try sending it again."
        case "cancelled":
            return "The transfer was stopped on the Mac."
        case "busy":
            return "The Mac is already receiving a file. Try again when it finishes."
        case "rateLimited":
            return "The Mac is receiving files too quickly. Wait a moment, then try again."
        case "timeout":
            return "The transfer took too long and stopped. Try again."
        case "unconsented":
            return "The Mac no longer accepts files from this device. Allow it again on the Mac, then try again."
        default:
            return "The Mac stopped this transfer."
        }
    }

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
        case .cancel(let v): fail(Self.describeMacCancel(v.reason)); return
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
        dropProgress?.cancel()
        dropProgress = nil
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
        needsConfirmation = false
        saved = false
        status = nil
    }
}
