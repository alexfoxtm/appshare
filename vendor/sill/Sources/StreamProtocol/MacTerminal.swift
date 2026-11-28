import Foundation

/// AppShare's terminal channel on a paired connection, independent of window input.
public enum MacTerminal {
    public static let generation = 1
    private static let headerBytes = 37
    public static let maxChunkBytes = 4096
    public static let maxPayloadBytes = headerBytes + maxChunkBytes

    public enum Direction: Sendable { case viewer, host }

    public enum EndReason: UInt8, Sendable {
        case exited, unavailable, busy, failed, locked, disconnected, paused
    }

    public enum Command: Equatable, Sendable {
        case open(columns: Int, rows: Int)
        case opened
        case input(Data)
        case output(Data)
        case resize(columns: Int, rows: Int)
        case close
        case ended(EndReason)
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
            case (.viewer, 1), (.viewer, 5):
                guard body.count == 4 else { return nil }
                let dimensions = Array(body)
                let columns = Int(dimensions[0]) * 256 + Int(dimensions[1])
                let rows = Int(dimensions[2]) * 256 + Int(dimensions[3])
                guard MacTerminal.validSize(columns, rows) else { return nil }
                command = operation == 1 ? .open(columns: columns, rows: rows) : .resize(columns: columns, rows: rows)
            case (.host, 2) where body.isEmpty:
                command = .opened
            case (.viewer, 3), (.host, 4):
                guard !body.isEmpty else { return nil }
                command = operation == 3 ? .input(Data(body)) : .output(Data(body))
            case (.viewer, 6) where body.isEmpty:
                command = .close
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
        private enum Mode: Sendable { case text, escape, controlString, stringEscape }

        private var mode: Mode = .text
        private var utf8: [UInt8] = []
        private var utf8Length = 0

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
            case .text, .escape:
                mode = .text
                output.append(contentsOf: bytes)
            case .controlString, .stringEscape:
                mode = .controlString
            }
        }

        private mutating func appendControl(_ byte: UInt8, to output: inout [UInt8]) {
            switch mode {
            case .controlString, .stringEscape:
                if byte == 0x9c || byte == 0x07 || byte == 0x18 || byte == 0x1a
                    || (mode == .stringEscape && byte == 0x5c) {
                    mode = .text
                } else {
                    mode = byte == 0x1b ? .stringEscape : .controlString
                }
            case .text, .escape:
                if byte == 0x1b {
                    mode = .escape
                } else if [0x90, 0x98, 0x9d, 0x9e, 0x9f].contains(byte)
                    || (mode == .escape && [0x50, 0x58, 0x5d, 0x5e, 0x5f].contains(byte)) {
                    mode = .controlString
                } else {
                    if byte < 0x80 {
                        if mode == .escape { output.append(0x1b) }
                        output.append(byte)
                    }
                    mode = .text
                }
            }
        }
    }
}
