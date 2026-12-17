import Foundation

/// Explicit Mac → device single-file transfer over the authenticated AppShare session (kind 209).
///
/// Capability negotiation: a paired viewer advertises `Hello.fileReceive = 1`. The Mac never sends
/// kind 209 to an older viewer, an unpaired session, or a viewer that omitted `fileReceive = 1`.
///
/// Framing: a 1-byte op prefix followed by UTF-8 JSON for control messages or a fixed binary header
/// for chunks (adapted from the bounded-chunk, ack/backpressure, and SHA-256 concepts in
/// Saffsanity/sill#417 / #391):
/// - `1` `offer`    (host → device): JSON `{id, name, size, sha256, mimeType?}`
/// - `2` `chunk`    (host → device): `op(1) | id(36 ASCII lowercase UUID) | offset(8 BE UInt64) | bytes(1...65536)`
/// - `3` `accept`   (device → host): JSON `{id, window?}`
/// - `4` `ack`      (device → host): JSON `{id, received}`
/// - `5` `complete` (device → host): JSON `{id, verified}`
/// - `6` `cancel`   (both ways):     JSON `{id, reason}`
/// - `7`–`9` are opt-in Galaxy update controls. Downloads reuse the ordinary offer and chunk flow.
///
/// Pure Foundation only, so checks compile this directly without AppKit or Network.
public enum FileTransfer {
    public static let generation = 1
    public static let updateGeneration = 1
    public static let appleUpdateGeneration = 1
    public static let chunkSize = 65_536
    /// Maximum single-file payload supported per transfer: 100 MiB.
    public static let maxFileSize: UInt64 = 100 * 1024 * 1024
    /// Maximum bytes in flight ahead of receiver acknowledgements (4 × 64 KiB = 256 KiB).
    public static let maxWindowBytes: UInt64 = 4 * UInt64(chunkSize)
    public static let maxControlPayloadBytes = 2_048
    public static let maxDevicePayloadBytes = 2_048
    public static let tokenLength = 36
    public static let chunkHeaderBytes = 1 + tokenLength + 8
    public static let maxHostPayloadBytes = StreamMessage.maxHostFilePayload
    public static let maxFileNameBytes = 255
    public static let maxMimeTypeBytes = 128
    public static let offerTimeout: TimeInterval = 60
    public static let transferIdleTimeout: TimeInterval = 30
    public static let emptySHA256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

    public enum Op: UInt8, Sendable {
        case offer = 1
        case chunk = 2
        case accept = 3
        case ack = 4
        case complete = 5
        case cancel = 6
        case updateCheck = 7
        case updateInfo = 8
        case updateDownload = 9
        case appleUpdateCheck = 10
        case appleUpdateInfo = 11
        case appleUpdateInstall = 12
    }

    public enum CancelReason {
        public static let declined = "declined"
        public static let cancelled = "cancelled"
        public static let busy = "busy"
        public static let background = "background"
        public static let locked = "locked"
        public static let hashMismatch = "hashMismatch"
        public static let invalid = "invalid"
        public static let storage = "storage"
        public static let failed = "failed"
        public static let timeout = "timeout"
        public static let disconnected = "disconnected"

        /// Words for a destination-folder failure already carried in `Cancel.reason`.
        /// Nil for every other reason, which keeps its own sentence.
        public static func pathFailureSentence(_ reason: String) -> String? {
            switch reason {
            case "cantSave":
                return "Couldn’t save in that folder. Choose one you can write to, such as Downloads."
            case "noRoom":
                return "That folder doesn’t have enough free space. Free some space, or choose another."
            default:
                return nil
            }
        }
    }

    public struct Offer: Codable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let size: UInt64
        public let sha256: String
        public let mimeType: String?
        /// Set on device-to-Mac offers when the paired host advertises an exact grant.
        public let uploadGrant: UUID?

        public init(id: String, name: String, size: UInt64, sha256: String, mimeType: String? = nil, uploadGrant: UUID? = nil) {
            self.id = id
            self.name = name
            self.size = size
            self.sha256 = sha256
            self.mimeType = mimeType
            self.uploadGrant = uploadGrant
        }

        public var isValid: Bool { valid(upTo: FileTransfer.maxFileSize) }

        fileprivate func valid(upTo limit: UInt64) -> Bool {
            FileTransfer.isValidToken(id)
                && FileTransfer.isValidFileName(name)
                && size <= limit
                && FileTransfer.isValidSHA256(sha256)
                && (mimeType == nil || FileTransfer.sanitizeMimeType(mimeType) == mimeType)
        }
    }

    public struct Chunk: Equatable, Sendable {
        public let id: String
        public let offset: UInt64
        public let data: Data

        public init(id: String, offset: UInt64, data: Data) {
            self.id = id
            self.offset = offset
            self.data = data
        }

        public var isValid: Bool {
            FileTransfer.isValidToken(id)
                && !data.isEmpty
                && data.count <= FileTransfer.chunkSize
                && offset <= FileTransfer.maxFileSize
                && UInt64(data.count) <= FileTransfer.maxFileSize - offset
        }
    }

    public struct Accept: Codable, Equatable, Sendable {
        public let id: String
        public let window: UInt64?

        public init(id: String, window: UInt64? = nil) {
            self.id = id
            self.window = window
        }

        public var isValid: Bool {
            guard FileTransfer.isValidToken(id) else { return false }
            if let window, window == 0 || window > FileTransfer.maxWindowBytes * 4 { return false }
            return true
        }
    }

    public struct Ack: Codable, Equatable, Sendable {
        public let id: String
        public let received: UInt64

        public init(id: String, received: UInt64) {
            self.id = id
            self.received = received
        }

        public var isValid: Bool {
            FileTransfer.isValidToken(id) && received <= FileTransfer.maxFileSize
        }
    }

    public struct Complete: Codable, Equatable, Sendable {
        public let id: String
        public let verified: Bool

        public init(id: String, verified: Bool) {
            self.id = id
            self.verified = verified
        }

        public var isValid: Bool { FileTransfer.isValidToken(id) }
    }

    public struct Cancel: Codable, Equatable, Sendable {
        public let id: String
        public let reason: String

        public init(id: String, reason: String) {
            self.id = id
            self.reason = reason
        }

        public var isValid: Bool {
            FileTransfer.isValidToken(id) && !reason.isEmpty && reason.utf8.count <= 64
                && reason.unicodeScalars.allSatisfy { $0.value >= 0x21 && $0.value <= 0x7E }
        }
    }

    public struct UpdateArtifact: Codable, Equatable, Sendable {
        public let packageName: String
        public let versionName: String
        public let build: Int
        public let size: UInt64
        public let sha256: String

        public init(packageName: String, versionName: String, build: Int, size: UInt64, sha256: String) {
            self.packageName = packageName
            self.versionName = versionName
            self.build = build
            self.size = size
            self.sha256 = sha256
        }

        public var isValid: Bool {
            (packageName == "dev.appshare.android" || packageName == "dev.appshare.android.debug")
                && FileTransfer.isVersionLabel(versionName)
                && (1...Int(Int32.max)).contains(build)
                && size > 0 && size <= FileTransfer.maxFileSize && FileTransfer.isValidSHA256(sha256)
        }
    }

    public struct UpdateCheck: Codable, Equatable, Sendable {
        public let id: String
        public init(id: String) { self.id = id }
        public var isValid: Bool { FileTransfer.isValidToken(id) }
    }

    public struct UpdateInfo: Codable, Equatable, Sendable {
        public let id: String
        public let artifact: UpdateArtifact?
        public let error: String?

        public init(id: String, artifact: UpdateArtifact? = nil, error: String? = nil) {
            self.id = id
            self.artifact = artifact
            self.error = error
        }

        public var isValid: Bool {
            guard FileTransfer.isValidToken(id), artifact?.isValid != false else { return false }
            guard let error else { return true }
            return artifact == nil && !error.isEmpty && error.utf8.count <= 160
        }
    }

    public struct UpdateDownload: Codable, Equatable, Sendable {
        public let id: String
        public let sha256: String

        public init(id: String, sha256: String) { self.id = id; self.sha256 = sha256 }

        public var isValid: Bool { FileTransfer.isValidToken(id) && FileTransfer.isValidSHA256(sha256) }
    }

    public struct AppleUpdateCheck: Codable, Equatable, Sendable {
        public let id: String
        public let build: Int

        public init(id: String, build: Int) { self.id = id; self.build = build }

        public var isValid: Bool { FileTransfer.isValidToken(id) && (1...999_999_999).contains(build) }
    }

    public struct AppleUpdateOffer: Codable, Equatable, Sendable {
        public let ticket: String
        public let version: String
        public let build: Int

        public init(ticket: String, version: String, build: Int) {
            self.ticket = ticket
            self.version = version
            self.build = build
        }

        public var isValid: Bool {
            FileTransfer.isValidToken(ticket) && (1...999_999_999).contains(build)
                && FileTransfer.isVersionLabel(version)
        }
    }

    public struct AppleUpdateInfo: Codable, Equatable, Sendable {
        public let id: String
        public let offer: AppleUpdateOffer?
        public let note: String?

        public init(id: String, offer: AppleUpdateOffer? = nil, note: String? = nil) {
            self.id = id
            self.offer = offer
            self.note = note
        }

        public var isValid: Bool {
            guard FileTransfer.isValidToken(id) else { return false }
            if let offer { return offer.isValid && note == nil }
            return note.map { !$0.isEmpty && $0.utf8.count <= 240 } == true
        }
    }

    public struct AppleUpdateInstall: Codable, Equatable, Sendable {
        public let id: String
        public let ticket: String

        public init(id: String, ticket: String) { self.id = id; self.ticket = ticket }

        public var isValid: Bool { FileTransfer.isValidToken(id) && FileTransfer.isValidToken(ticket) }
    }

    public enum Message: Equatable, Sendable {
        case offer(Offer)
        case chunk(Chunk)
        case accept(Accept)
        case ack(Ack)
        case complete(Complete)
        case cancel(Cancel)
        case updateCheck(UpdateCheck)
        case updateInfo(UpdateInfo)
        case updateDownload(UpdateDownload)
        case appleUpdateCheck(AppleUpdateCheck)
        case appleUpdateInfo(AppleUpdateInfo)
        case appleUpdateInstall(AppleUpdateInstall)

        public func encoded() -> Data? {
            switch self {
            case .offer(let o):
                guard o.isValid else { return nil }
                return encodeControl(op: .offer, value: o)
            case .chunk(let c):
                guard c.isValid else { return nil }
                var out = Data(capacity: FileTransfer.chunkHeaderBytes + c.data.count)
                out.append(Op.chunk.rawValue)
                out.append(contentsOf: c.id.utf8)
                out.appendBigEndian(c.offset)
                out.append(c.data)
                return out.count <= FileTransfer.maxHostPayloadBytes ? out : nil
            case .accept(let a):
                guard a.isValid else { return nil }
                return encodeControl(op: .accept, value: a)
            case .ack(let a):
                guard a.isValid else { return nil }
                return encodeControl(op: .ack, value: a)
            case .complete(let c):
                guard c.isValid else { return nil }
                return encodeControl(op: .complete, value: c)
            case .cancel(let c):
                guard c.isValid else { return nil }
                return encodeControl(op: .cancel, value: c)
            case .updateCheck(let check):
                guard check.isValid else { return nil }
                return encodeControl(op: .updateCheck, value: check)
            case .updateInfo(let info):
                guard info.isValid else { return nil }
                return encodeControl(op: .updateInfo, value: info)
            case .updateDownload(let download):
                guard download.isValid else { return nil }
                return encodeControl(op: .updateDownload, value: download)
            case .appleUpdateCheck(let check):
                guard check.isValid else { return nil }
                return encodeControl(op: .appleUpdateCheck, value: check)
            case .appleUpdateInfo(let info):
                guard info.isValid else { return nil }
                return encodeControl(op: .appleUpdateInfo, value: info)
            case .appleUpdateInstall(let install):
                guard install.isValid else { return nil }
                return encodeControl(op: .appleUpdateInstall, value: install)
            }
        }

        private func encodeControl<T: Encodable>(op: Op, value: T) -> Data? {
            let body = Wire.encode(value)
            guard !body.isEmpty, 1 + body.count <= FileTransfer.maxControlPayloadBytes else { return nil }
            var out = Data(capacity: 1 + body.count)
            out.append(op.rawValue)
            out.append(body)
            return out
        }

        public static func parse(_ payload: Data) -> Message? {
            guard let first = payload.first, let op = Op(rawValue: first) else { return nil }
            switch op {
            case .offer:
                guard payload.count <= FileTransfer.maxControlPayloadBytes,
                      let o = Wire.decode(Offer.self, from: Data(payload.dropFirst())), o.isValid else { return nil }
                return .offer(o)
            case .chunk:
                guard payload.count > FileTransfer.chunkHeaderBytes,
                      payload.count <= FileTransfer.maxHostPayloadBytes else { return nil }
                let idStart = payload.startIndex + 1
                let idEnd = idStart + FileTransfer.tokenLength
                guard let id = String(data: payload.subdata(in: idStart..<idEnd), encoding: .utf8),
                      FileTransfer.isValidToken(id) else { return nil }
                let offset = payload.readBigEndian(UInt64.self, at: 1 + FileTransfer.tokenLength)
                let body = payload.subdata(in: (payload.startIndex + FileTransfer.chunkHeaderBytes)..<payload.endIndex)
                let chunk = Chunk(id: id, offset: offset, data: body)
                return chunk.isValid ? .chunk(chunk) : nil
            case .accept:
                guard payload.count <= FileTransfer.maxControlPayloadBytes,
                      let a = Wire.decode(Accept.self, from: Data(payload.dropFirst())), a.isValid else { return nil }
                return .accept(a)
            case .ack:
                guard payload.count <= FileTransfer.maxControlPayloadBytes,
                      let a = Wire.decode(Ack.self, from: Data(payload.dropFirst())), a.isValid else { return nil }
                return .ack(a)
            case .complete:
                guard payload.count <= FileTransfer.maxControlPayloadBytes,
                      let c = Wire.decode(Complete.self, from: Data(payload.dropFirst())), c.isValid else { return nil }
                return .complete(c)
            case .cancel:
                guard payload.count <= FileTransfer.maxControlPayloadBytes,
                      let c = Wire.decode(Cancel.self, from: Data(payload.dropFirst())), c.isValid else { return nil }
                return .cancel(c)
            case .updateCheck:
                guard payload.count <= FileTransfer.maxControlPayloadBytes,
                      let check = Wire.decode(UpdateCheck.self, from: Data(payload.dropFirst())), check.isValid else { return nil }
                return .updateCheck(check)
            case .updateInfo:
                guard payload.count <= FileTransfer.maxControlPayloadBytes,
                      let info = Wire.decode(UpdateInfo.self, from: Data(payload.dropFirst())), info.isValid else { return nil }
                return .updateInfo(info)
            case .updateDownload:
                guard payload.count <= FileTransfer.maxControlPayloadBytes,
                      let download = Wire.decode(UpdateDownload.self, from: Data(payload.dropFirst())), download.isValid else { return nil }
                return .updateDownload(download)
            case .appleUpdateCheck:
                guard payload.count <= FileTransfer.maxControlPayloadBytes,
                      let check = Wire.decode(AppleUpdateCheck.self, from: Data(payload.dropFirst())), check.isValid else { return nil }
                return .appleUpdateCheck(check)
            case .appleUpdateInfo:
                guard payload.count <= FileTransfer.maxControlPayloadBytes,
                      let info = Wire.decode(AppleUpdateInfo.self, from: Data(payload.dropFirst())), info.isValid else { return nil }
                return .appleUpdateInfo(info)
            case .appleUpdateInstall:
                guard payload.count <= FileTransfer.maxControlPayloadBytes,
                      let install = Wire.decode(AppleUpdateInstall.self, from: Data(payload.dropFirst())), install.isValid else { return nil }
                return .appleUpdateInstall(install)
            }
        }
    }

    private static func isVersionLabel(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 64 && value.utf8.allSatisfy {
            (0x30...0x39).contains($0) || (0x41...0x5A).contains($0)
                || (0x61...0x7A).contains($0) || [0x2D, 0x2E, 0x2B, 0x5F].contains($0)
        }
    }

    public static func isValidToken(_ value: String) -> Bool {
        WindowPickerMessage.isLowercaseUUID(value)
    }

    public static func isValidSHA256(_ value: String) -> Bool {
        guard value.utf8.count == 64 else { return false }
        return value.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }

    /// Strict single-component file name: no path separators, relative markers, NUL, controls, or bidi overrides.
    public static func isValidFileName(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= maxFileNameBytes else { return false }
        guard value != ".", value != ".." else { return false }
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        for s in value.unicodeScalars {
            if s == "/" || s == "\\" || s.value == 0 { return false }
            if s.value < 0x20 || s.value == 0x7F || (0x80...0x9F).contains(s.value) { return false }
            if (0x2028...0x202E).contains(s.value) || (0x2066...0x2069).contains(s.value) { return false }
            if (0x200B...0x200F).contains(s.value) || (0x2060...0x2064).contains(s.value) || s.value == 0xFEFF { return false }
        }
        return true
    }

    /// Produces a valid single-component name from a local Mac filename, preserving its extension when truncated.
    public static func sanitizeFileName(_ raw: String) -> String? {
        let filtered = String(String.UnicodeScalarView(raw.unicodeScalars.filter { s in
            if s == "/" || s == "\\" || s.value == 0 { return false }
            if s.value < 0x20 || s.value == 0x7F || (0x80...0x9F).contains(s.value) { return false }
            if (0x2028...0x202E).contains(s.value) || (0x2066...0x2069).contains(s.value) { return false }
            if (0x200B...0x200F).contains(s.value) || (0x2060...0x2064).contains(s.value) || s.value == 0xFEFF { return false }
            return true
        })).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !filtered.isEmpty, filtered != ".", filtered != ".." else { return nil }
        if filtered.utf8.count <= maxFileNameBytes {
            return isValidFileName(filtered) ? filtered : nil
        }
        let ext = (filtered as NSString).pathExtension
        let suffix = !ext.isEmpty && ext.utf8.count <= 32 ? ".\(ext)" : ""
        let budget = maxFileNameBytes - suffix.utf8.count
        var stem = ""
        for ch in filtered {
            let next = String(ch)
            if stem.utf8.count + next.utf8.count > budget { break }
            stem.append(ch)
        }
        let candidate = (stem + suffix).trimmingCharacters(in: .whitespacesAndNewlines)
        return isValidFileName(candidate) ? candidate : nil
    }

    public static func sanitizeMimeType(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, trimmed.utf8.count <= maxMimeTypeBytes else { return nil }
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        func isToken(_ part: Substring) -> Bool {
            part.unicodeScalars.allSatisfy { s in
                (s.value >= 0x30 && s.value <= 0x39)
                    || (s.value >= 0x61 && s.value <= 0x7A)
                    || s == "." || s == "-" || s == "+" || s == "_"
            }
        }
        return isToken(parts[0]) && isToken(parts[1]) ? trimmed : nil
    }
}

/// Pure sender-side state machine for one Mac → device file transfer. Enforces single-transfer
/// lifecycle, exact transfer ID matching, monotonic acknowledgements, bounded backpressure window,
/// and finite timeouts.
public struct FileSendSession: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case offered
        case sending
        case completed
        case cancelled(String)
    }

    public let offer: FileTransfer.Offer
    public private(set) var phase: Phase = .offered
    public private(set) var sentOffset: UInt64 = 0
    public private(set) var ackedOffset: UInt64 = 0
    public private(set) var windowBytes: UInt64 = FileTransfer.maxWindowBytes
    public let startedAt: TimeInterval
    public private(set) var lastActivityAt: TimeInterval

    public init?(offer: FileTransfer.Offer, now: TimeInterval, maximum: UInt64 = FileTransfer.maxFileSize) {
        guard offer.valid(upTo: maximum) else { return nil }
        self.offer = offer
        self.startedAt = now
        self.lastActivityAt = now
    }

    public var id: String { offer.id }
    public var isActive: Bool {
        switch phase {
        case .offered, .sending: return true
        case .completed, .cancelled: return false
        }
    }

    public mutating func onAccept(_ accept: FileTransfer.Accept, now: TimeInterval) -> Bool {
        guard phase == .offered, accept.isValid, accept.id == offer.id else { return false }
        if let requested = accept.window {
            windowBytes = min(max(UInt64(FileTransfer.chunkSize), requested), FileTransfer.maxWindowBytes)
        } else {
            windowBytes = FileTransfer.maxWindowBytes
        }
        phase = .sending
        lastActivityAt = now
        return true
    }

    /// Returns the next sequential chunk byte range permitted by the backpressure window and optional
    /// transport credit bounds (`maxWindowBytes`, `maxChunkBytes`), or nil.
    public func nextChunkRange(maxWindowBytes: UInt64? = nil, maxChunkBytes: Int? = nil) -> Range<UInt64>? {
        guard phase == .sending, sentOffset < offer.size else { return nil }
        let effectiveWindow = maxWindowBytes.map { min(windowBytes, max(1, $0)) } ?? windowBytes
        let effectiveChunk = maxChunkBytes.map { min(FileTransfer.chunkSize, max(1, $0)) } ?? FileTransfer.chunkSize
        guard sentOffset >= ackedOffset, sentOffset - ackedOffset < effectiveWindow else { return nil }
        let remaining = offer.size - sentOffset
        let windowRoom = effectiveWindow - (sentOffset - ackedOffset)
        let length = min(UInt64(effectiveChunk), min(remaining, windowRoom))
        guard length > 0 else { return nil }
        return sentOffset..<(sentOffset + length)
    }

    public mutating func noteChunkSent(endOffset: UInt64, now: TimeInterval) -> Bool {
        _ = now
        guard phase == .sending, endOffset > sentOffset, endOffset <= offer.size,
              endOffset - sentOffset <= UInt64(FileTransfer.chunkSize),
              endOffset - ackedOffset <= windowBytes else { return false }
        sentOffset = endOffset
        return true
    }

    public mutating func onAck(_ ack: FileTransfer.Ack, now: TimeInterval) -> Bool {
        guard phase == .sending, ack.id == offer.id,
              ack.received >= ackedOffset, ack.received <= sentOffset, ack.received <= offer.size else { return false }
        if ack.received > ackedOffset {
            ackedOffset = ack.received
            lastActivityAt = now
        }
        return true
    }

    public mutating func onComplete(_ complete: FileTransfer.Complete, now: TimeInterval) -> Bool {
        guard phase == .sending, complete.isValid, complete.id == offer.id,
              complete.verified, sentOffset == offer.size else { return false }
        ackedOffset = offer.size
        lastActivityAt = now
        phase = .completed
        return true
    }

    public mutating func onCancel(_ cancel: FileTransfer.Cancel) -> Bool {
        guard isActive, cancel.isValid, cancel.id == offer.id else { return false }
        phase = .cancelled(cancel.reason)
        return true
    }

    public mutating func cancelLocally(reason: String) -> FileTransfer.Cancel? {
        guard isActive else { return nil }
        phase = .cancelled(reason)
        return FileTransfer.Cancel(id: offer.id, reason: reason)
    }

    public func isTimedOut(now: TimeInterval) -> Bool {
        switch phase {
        case .offered: return now - startedAt >= FileTransfer.offerTimeout
        case .sending: return now - lastActivityAt >= FileTransfer.transferIdleTimeout
        case .completed, .cancelled: return false
        }
    }
}
