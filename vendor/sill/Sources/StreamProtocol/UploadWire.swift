import Foundation

/// The separately negotiated, device-to-host direction of authenticated file transfer (kind 209).
public enum UploadWire {
    public static let generation = 1
    public static let grantBindingGeneration = 1
    public static let maxFileSize = UploadNames.maxFileSize

    /// Kind 2 on the dedicated link. Never construct this by redacting a viewer catalog.
    public struct Status: Codable, Equatable, Sendable {
        public let filesOnly: Int
        public let locked: Bool
        public let hostFileReceive: Int?
        public let uploadGrant: UUID?

        public init(locked: Bool, grant: UUID?) {
            filesOnly = 1
            self.locked = locked
            uploadGrant = locked ? nil : grant
            hostFileReceive = uploadGrant == nil ? nil : generation
        }
    }

    public static func admitsFilesOnly(_ kind: StreamMessageKind, payload: Data) -> Bool {
        switch kind {
        case .ping, .goodbye: return true
        case .fileTransfer:
            switch payload.first.flatMap(Op.init(rawValue:)) {
            case .offer, .chunk, .cancel: return true
            default: return false
            }
        default: return false
        }
    }

    public static func validName(_ name: String) -> Bool {
        FileTransfer.isValidFileName(name) && !name.hasPrefix(".") && !name.contains(":")
            && name.unicodeScalars.allSatisfy { $0.properties.generalCategory != .format }
    }

    public enum Op: UInt8 { case offer = 13, accept, chunk, ack, complete, cancel }

    public struct Receipt: Codable, Equatable, Sendable {
        public let id: String
        public let verified: Bool
        public let savedFolder: String
        public let savedName: String
        public init(id: String, savedFolder: String, savedName: String) {
            self.id = id
            self.verified = true
            self.savedFolder = savedFolder
            self.savedName = savedName
        }
        public var path: String? {
            let components = savedFolder.split(separator: "/", omittingEmptySubsequences: false)
            guard verified, components.count >= 2, components.first == "",
                  components.dropFirst().allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                  !savedFolder.utf8.contains(0), validName(savedName) else { return nil }
            return savedFolder + "/" + savedName
        }
    }

    public enum Frame: Sendable {
        case offer(FileTransfer.Offer), accept(FileTransfer.Accept), chunk(FileTransfer.Chunk)
        case ack(FileTransfer.Ack), complete(Receipt), cancel(FileTransfer.Cancel)

        public var id: String {
            switch self {
            case .offer(let v): v.id
            case .accept(let v): v.id
            case .chunk(let v): v.id
            case .ack(let v): v.id
            case .complete(let v): v.id
            case .cancel(let v): v.id
            }
        }

        private var valid: Bool {
            guard FileTransfer.isValidToken(id) else { return false }
            switch self {
            case .offer(let v):
                return validName(v.name) && v.size <= maxFileSize && FileTransfer.isValidSHA256(v.sha256)
                    && FileTransfer.sanitizeMimeType(v.mimeType) == v.mimeType
            case .accept(let v): return v.isValid && (v.window ?? FileTransfer.maxWindowBytes) >= UInt64(FileTransfer.chunkSize)
            case .chunk(let v): return !v.data.isEmpty && v.data.count <= FileTransfer.chunkSize
                && v.offset <= maxFileSize && UInt64(v.data.count) <= maxFileSize - v.offset
            case .ack(let v): return v.received <= maxFileSize
            case .complete(let v): return v.path != nil
            case .cancel(let v): return v.isValid
            }
        }

        public func encoded() -> Data? {
            guard valid else { return nil }
            func control<T: Encodable>(_ op: Op, _ value: T) -> Data? {
                let payload = Data([op.rawValue]) + Wire.encode(value)
                return payload.count <= FileTransfer.maxControlPayloadBytes ? payload : nil
            }
            switch self {
            case .offer(let v): return control(.offer, v)
            case .accept(let v): return control(.accept, v)
            case .ack(let v): return control(.ack, v)
            case .complete(let v): return control(.complete, v)
            case .cancel(let v): return control(.cancel, v)
            case .chunk(let v):
                var data = Data([Op.chunk.rawValue])
                data.append(contentsOf: v.id.utf8)
                data.appendBigEndian(v.offset)
                data.append(v.data)
                return data
            }
        }

        public static func parse(_ data: Data, fromDevice: Bool) -> Frame? {
            guard let first = data.first, let op = Op(rawValue: first),
                  op == .cancel || fromDevice == (op == .offer || op == .chunk) else { return nil }
            let frame: Frame?
            if op == .chunk {
                guard data.count > FileTransfer.chunkHeaderBytes, data.count <= FileTransfer.maxHostPayloadBytes,
                      let id = String(bytes: data.dropFirst().prefix(FileTransfer.tokenLength), encoding: .ascii) else { return nil }
                frame = .chunk(.init(id: id, offset: data.readBigEndian(UInt64.self, at: 1 + FileTransfer.tokenLength),
                                     data: Data(data.dropFirst(FileTransfer.chunkHeaderBytes))))
            } else {
                guard data.count <= FileTransfer.maxControlPayloadBytes else { return nil }
                let json = Data(data.dropFirst())
                switch op {
                case .offer: frame = Wire.decode(FileTransfer.Offer.self, from: json).map(Frame.offer)
                case .accept: frame = Wire.decode(FileTransfer.Accept.self, from: json).map(Frame.accept)
                case .ack: frame = Wire.decode(FileTransfer.Ack.self, from: json).map(Frame.ack)
                case .complete: frame = Wire.decode(Receipt.self, from: json).map(Frame.complete)
                case .cancel: frame = Wire.decode(FileTransfer.Cancel.self, from: json).map(Frame.cancel)
                case .chunk: return nil
                }
            }
            return frame?.valid == true ? frame : nil
        }
    }
}
