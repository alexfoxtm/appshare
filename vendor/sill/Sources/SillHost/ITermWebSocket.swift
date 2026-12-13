import Carbon
import CryptoKit
import Darwin
import Foundation

/// iTerm's local WebSocket endpoint uses AF_UNIX. Check the peer PID on the connected
/// socket before sending any credentials or terminal content.
final class ITermWebSocket {
    private var fd: Int32
    private var buffered = Data()

    private static let frameLimit = 512 * 1024
    private static let deadline: UInt64 = 250_000_000

    init?(path: String, peerPID: pid_t) {
        var address = sockaddr_un()
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes.map(UInt8.init(bitPattern:))) }

        fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var one: Int32 = 1
        let size = socklen_t(MemoryLayout<Int32>.size)
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, size) == 0 else {
            invalidate()
            return nil
        }
        let addressSize = socklen_t(address.sun_len)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, addressSize)
            }
        }
        var actualPID: pid_t = 0
        var pidSize = socklen_t(MemoryLayout<pid_t>.size)
        guard result == 0,
              getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &actualPID, &pidSize) == 0,
              pidSize == MemoryLayout<pid_t>.size, actualPID == peerPID else {
            invalidate()
            return nil
        }
    }

    deinit { invalidate() }

    func invalidate() {
        if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
        buffered.removeAll()
    }

    func upgrade(cookie: String) -> Bool {
        let until = DispatchTime.now().uptimeNanoseconds + Self.deadline
        let key = Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
        let headers = [
            "GET / HTTP/1.1", "Host: localhost", "Origin: ws://localhost/",
            "Upgrade: websocket", "Connection: Upgrade", "Sec-WebSocket-Version: 13",
            "Sec-WebSocket-Key: \(key)", "Sec-WebSocket-Protocol: api.iterm2.com",
            "x-iterm2-cookie: \(cookie)", "x-iterm2-disable-auth-ui: true",
            "x-iterm2-library-version: appshare 1.0"
        ]
        guard write(Data((headers.joined(separator: "\r\n") + "\r\n\r\n").utf8), until: until) else {
            return false
        }
        let end = Data("\r\n\r\n".utf8)
        while buffered.count < 16 * 1024 {
            if let range = buffered.range(of: end) {
                let response = String(data: buffered.prefix(upTo: range.lowerBound), encoding: .utf8)
                buffered.removeSubrange(buffered.startIndex..<range.upperBound)
                let accept = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8)))
                    .base64EncodedString()
                let lines = response?.components(separatedBy: "\r\n") ?? []
                let status = lines.first?.split(separator: " ")
                let fields = lines.dropFirst().reduce(into: [String: [String]]()) { result, line in
                    guard let colon = line.firstIndex(of: ":") else { return }
                    let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    result[line[..<colon].lowercased(), default: []].append(value)
                }
                return status?.prefix(2) == ["HTTP/1.1", "101"]
                    && fields["sec-websocket-accept"] == [accept]
                    && fields["sec-websocket-protocol"] == ["api.iterm2.com"]
                    && fields["upgrade"]?.map { $0.lowercased() } == ["websocket"]
                    && fields["sec-websocket-extensions"] == nil
            }
            guard readChunk(until: until) else { return false }
        }
        return false
    }

    func exchange(_ message: Data, fence: ITermInputFence?, extrasEpoch: UInt64? = nil,
                  onSkip: (() -> Void)? = nil) -> Data? {
        let until = DispatchTime.now().uptimeNanoseconds + Self.deadline
        guard writeFrame(opcode: 2, data: message, until: until, fence: fence,
                         extrasEpoch: extrasEpoch, onSkip: onSkip) else { return nil }
        // No extension was negotiated. iTerm sends whole unmasked binary messages.
        while let header = read(count: 2, until: until) {
            let bytes = Array(header)
            guard bytes[0] & 0xf0 == 0x80, bytes[1] & 0x80 == 0 else { return nil }
            let opcode = bytes[0] & 0x0f
            var size = UInt64(bytes[1])
            if size == 126 || size == 127 {
                guard let length = read(count: size == 126 ? 2 : 8, until: until) else { return nil }
                size = length.reduce(0) { ($0 << 8) | UInt64($1) }
            }
            guard size <= Self.frameLimit, opcode < 8 || size <= 125,
                  let frame = read(count: Int(size), until: until) else { return nil }
            switch opcode {
            case 2: return frame
            case 9: // ping
                guard writeFrame(opcode: 10, data: frame, until: until) else { return nil }
            case 10: continue
            default: return nil
            }
        }
        return nil
    }

    private func writeFrame(opcode: UInt8, data: Data, until: UInt64, fence: ITermInputFence? = nil,
                            extrasEpoch: UInt64? = nil, onSkip: (() -> Void)? = nil) -> Bool {
        guard data.count <= UInt16.max else { return false }
        var frame = Data([0x80 | opcode])
        if data.count < 126 {
            frame.append(0x80 | UInt8(data.count))
        } else {
            frame.append(contentsOf: [0xfe, UInt8(data.count >> 8), UInt8(truncatingIfNeeded: data.count)])
        }
        let mask = (0..<4).map { _ in UInt8.random(in: 0...255) }
        frame.append(contentsOf: mask)
        frame.append(contentsOf: data.enumerated().map { $0.element ^ mask[$0.offset % 4] })
        if let fence {
            guard wait(for: Int16(POLLOUT), until: until) else { return false }
            return fence.send(extrasEpoch: extrasEpoch, onSkip: onSkip) {
                guard !IsSecureEventInputEnabled() else { return false }
                return frame.withUnsafeBytes { bytes in
                    Darwin.send(fd, bytes.baseAddress, bytes.count, 0) == bytes.count
                }
            }
        }
        return write(frame, until: until)
    }

    private func read(count: Int, until: UInt64) -> Data? {
        while buffered.count < count {
            guard readChunk(until: until) else { return nil }
        }
        let data = Data(buffered.prefix(count))
        buffered.removeFirst(count)
        return data
    }

    private func readChunk(until: UInt64) -> Bool {
        guard wait(for: Int16(POLLIN), until: until) else { return false }
        var block = [UInt8](repeating: 0, count: 4_096)
        let count = Darwin.recv(fd, &block, block.count, 0)
        guard count > 0 else { return false }
        buffered.append(contentsOf: block.prefix(count))
        return true
    }

    private func write(_ data: Data, until: UInt64) -> Bool {
        data.withUnsafeBytes { bytes in
            guard let address = bytes.baseAddress else { return false }
            var offset = 0
            while offset < bytes.count {
                guard wait(for: Int16(POLLOUT), until: until) else { return false }
                let count = Darwin.send(fd, address.advanced(by: offset), bytes.count - offset, 0)
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
    }

    private func wait(for events: Int16, until: UInt64) -> Bool {
        let now = DispatchTime.now().uptimeNanoseconds
        guard fd >= 0, now < until else { return false }
        var descriptor = pollfd(fd: fd, events: events, revents: 0)
        let milliseconds = Int32((until - now + 999_999) / 1_000_000)
        return poll(&descriptor, 1, milliseconds) == 1 && descriptor.revents & events != 0
    }
}
