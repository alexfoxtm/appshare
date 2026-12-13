import Foundation

/// AppShare's terminal channel on a paired connection, independent of window input.
public enum MacTerminal {
    public static let generation = 1
    public static let resumeGeneration = 1
    public static let persistenceGeneration = 1
    private static let headerBytes = 37
    public static let maxChunkBytes = 4096
    public static let maxPayloadBytes = headerBytes + maxChunkBytes

    public enum Direction: Sendable { case viewer, host }

    public enum EndReason: UInt8, Sendable {
        case exited, unavailable, busy, failed, locked, disconnected, paused, missing
    }

    public enum Command: Equatable, Sendable {
        case open(columns: Int, rows: Int)
        case start(session: UUID, columns: Int, rows: Int)
        case reattach(session: UUID, columns: Int, rows: Int)
        case opened
        case input(Data)
        case output(Data)
        case resize(columns: Int, rows: Int)
        case close
        case detach
        case ended(EndReason)

        public var opensAttachment: Bool {
            switch self {
            case .open, .start, .reattach: return true
            default: return false
            }
        }

        public var requiresPersistence: Bool {
            switch self {
            case .start, .reattach: return true
            default: return false
            }
        }
    }

    public struct Frame: Equatable, Sendable {
        public let id: UUID
        public let command: Command

        public init(id: UUID, command: Command) {
            self.id = id
            self.command = command
        }

        public func encoded() -> Data? {
            let operation: UInt8
            let body: Data
            switch command {
            case let .open(columns, rows), let .resize(columns, rows):
                guard MacTerminal.validSize(columns, rows) else { return nil }
                if case .open = command { operation = 1 } else { operation = 5 }
                body = Data([UInt8(columns >> 8), UInt8(columns & 255), UInt8(rows >> 8), UInt8(rows & 255)])
            case let .start(session, columns, rows), let .reattach(session, columns, rows):
                guard MacTerminal.validSize(columns, rows) else { return nil }
                if case .start = command { operation = 9 } else { operation = 10 }
                body = Data([UInt8(columns >> 8), UInt8(columns & 255), UInt8(rows >> 8), UInt8(rows & 255)]
                    + Array(session.uuidString.lowercased().utf8))
            case .opened:
                operation = 2
                body = Data()
            case let .input(bytes), let .output(bytes):
                guard (1...MacTerminal.maxChunkBytes).contains(bytes.count) else { return nil }
                if case .input = command { operation = 3 } else { operation = 4 }
                body = bytes
            case .close:
                operation = 6
                body = Data()
            case .detach:
                operation = 8
                body = Data()
            case let .ended(reason):
                operation = 7
                body = Data([reason.rawValue])
            }
            var wire = Data([operation])
            wire.append(contentsOf: id.uuidString.lowercased().utf8)
            wire.append(body)
            return wire
        }

        public static func decode(_ data: Data, from direction: Direction) -> Frame? {
            guard (MacTerminal.headerBytes...MacTerminal.maxPayloadBytes).contains(data.count),
                  let operation = data.first else { return nil }
            let text = String(decoding: data.dropFirst().prefix(MacTerminal.headerBytes - 1), as: UTF8.self)
            guard let id = UUID(uuidString: text), id.uuidString.lowercased() == text else { return nil }
            let body = data.dropFirst(MacTerminal.headerBytes)
            let command: Command
            switch (direction, operation) {
            case (.viewer, 1), (.viewer, 5), (.viewer, 9), (.viewer, 10):
                let hasSession = operation == 9 || operation == 10
                guard body.count == (hasSession ? 40 : 4) else { return nil }
                let dimensions = Array(body.prefix(4))
                let columns = Int(dimensions[0]) * 256 + Int(dimensions[1])
                let rows = Int(dimensions[2]) * 256 + Int(dimensions[3])
                guard MacTerminal.validSize(columns, rows) else { return nil }
                if hasSession {
                    let token = String(decoding: body.dropFirst(4), as: UTF8.self)
                    guard let session = UUID(uuidString: token), session.uuidString.lowercased() == token else { return nil }
                    command = operation == 9 ? .start(session: session, columns: columns, rows: rows)
                        : .reattach(session: session, columns: columns, rows: rows)
                } else {
                    command = operation == 1 ? .open(columns: columns, rows: rows) : .resize(columns: columns, rows: rows)
                }
            case (.host, 2) where body.isEmpty:
                command = .opened
            case (.viewer, 3), (.host, 4):
                guard !body.isEmpty else { return nil }
                command = operation == 3 ? .input(Data(body)) : .output(Data(body))
            case (.viewer, 6) where body.isEmpty:
                command = .close
            case (.viewer, 8) where body.isEmpty:
                command = .detach
            case (.host, 7):
                guard body.count == 1, let byte = body.first, let reason = EndReason(rawValue: byte) else { return nil }
                command = .ended(reason)
            default:
                return nil
            }
            return Frame(id: id, command: command)
        }
    }

    private static func validSize(_ columns: Int, _ rows: Int) -> Bool {
        (2...360).contains(columns) && (2...120).contains(rows)
    }
}

extension MacTerminal {
    /// Remote text terminal profile. Allow ordinary VT control sequences and UTF-8 while
    /// dropping control strings that can load images, request local files or change the clipboard.
    /// A discarded string owns no buffer and can span any number of network frames.
    public struct OutputFilter: Sendable {
        private enum Mode: Sendable { case text, escape, charset, csi, skipCSI, controlString, stringEscape }
        public static let maxSequenceBytes = 68

        private var mode: Mode = .text
        private var utf8: [UInt8] = []
        private var utf8Length = 0
        private var escapeBytes: [UInt8] = []

        public init() {}

        public mutating func filter(_ bytes: Data) -> [UInt8] {
            var output: [UInt8] = []
            output.reserveCapacity(bytes.count)
            for byte in bytes {
                if !utf8.isEmpty {
                    if validContinuation(byte) {
                        utf8.append(byte)
                        if utf8.count == utf8Length {
                            let scalar = utf8
                            utf8.removeAll(keepingCapacity: true)
                            if scalar[0] == 0xc2, (0x80...0x9f).contains(scalar[1]) {
                                appendControl(scalar[1], to: &output)
                            } else {
                                appendScalar(scalar, to: &output)
                            }
                        }
                        continue
                    }
                    utf8.removeAll(keepingCapacity: true)
                }
                switch byte {
                case 0xc2...0xdf: utf8Length = 2
                case 0xe0...0xef: utf8Length = 3
                case 0xf0...0xf4: utf8Length = 4
                case 0...0x9f:
                    appendControl(byte, to: &output)
                    continue
                default:
                    continue
                }
                utf8.append(byte)
            }
            return output
        }

        private func validContinuation(_ byte: UInt8) -> Bool {
            guard (0x80...0xbf).contains(byte) else { return false }
            if utf8.count != 1 { return true }
            switch utf8[0] {
            case 0xe0: return byte >= 0xa0
            case 0xed: return byte <= 0x9f
            case 0xf0: return byte >= 0x90
            case 0xf4: return byte <= 0x8f
            default: return true
            }
        }

        private mutating func appendScalar(_ bytes: [UInt8], to output: inout [UInt8]) {
            switch mode {
            case .controlString, .stringEscape:
                mode = .controlString
            default:
                mode = .text
                escapeBytes.removeAll(keepingCapacity: true)
                output.append(contentsOf: bytes)
            }
        }

        private mutating func appendControl(_ byte: UInt8, to output: inout [UInt8]) {
            if mode == .controlString || mode == .stringEscape {
                if byte == 0x9c || byte == 0x07 || byte == 0x18 || byte == 0x1a
                    || (mode == .stringEscape && byte == 0x5c) {
                    mode = .text
                } else {
                    mode = byte == 0x1b ? .stringEscape : .controlString
                }
                return
            }
            if byte == 0x1b {
                mode = .escape
                escapeBytes.removeAll(keepingCapacity: true)
                return
            }
            if [0x90, 0x98, 0x9d, 0x9e, 0x9f].contains(byte) {
                mode = .controlString
                escapeBytes.removeAll(keepingCapacity: true)
                return
            }
            if byte < 0x20 {
                // Execute ordinary C0 controls outside the pending sequence. The renderer never
                // receives a partial ESC, so its state cannot disagree with ours after a control.
                if byte == 0x18 || byte == 0x1a {
                    mode = .text
                    escapeBytes.removeAll(keepingCapacity: true)
                }
                output.append(byte)
                return
            }
            if byte >= 0x7f { return }
            switch mode {
            case .text:
                output.append(byte)
            case .escape:
                switch byte {
                case 0x50, 0x58, 0x5d, 0x5e, 0x5f:
                    mode = .controlString
                case 0x5b:
                    mode = .csi
                case 0x28...0x2b, 0x23:
                    escapeBytes = [byte]
                    mode = .charset
                case 0x37, 0x38, 0x3d, 0x3e, 0x44, 0x45, 0x48, 0x4d, 0x63:
                    output.append(contentsOf: [0x1b, byte])
                    mode = .text
                default:
                    mode = .text
                }
            case .charset:
                if (0x30...0x7e).contains(byte), let introducer = escapeBytes.first {
                    output.append(contentsOf: [0x1b, introducer, byte])
                }
                escapeBytes.removeAll(keepingCapacity: true)
                mode = .text
            case .csi, .skipCSI:
                if (0x40...0x7e).contains(byte) {
                    if mode == .csi {
                        output.append(contentsOf: [0x1b, 0x5b])
                        output.append(contentsOf: escapeBytes)
                        output.append(byte)
                    }
                    escapeBytes.removeAll(keepingCapacity: true)
                    mode = .text
                } else if mode == .csi {
                    if escapeBytes.count < Self.maxSequenceBytes - 3 {
                        escapeBytes.append(byte)
                    } else {
                        mode = .skipCSI
                    }
                }
            case .controlString, .stringEscape:
                break
            }
        }
    }
}
