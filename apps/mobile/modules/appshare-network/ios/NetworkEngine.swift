import Foundation

// Ported from AppShare's Apache-2.0 sources at 612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02:
//   vendor/sill/iOSClient/EmbeddedNetwork.swift (engine `call` + `Bridge`)
//   vendor/sill/Sources/AppShareNetwork/AppShareNetwork.swift (C ABI wrapper)
// See this module's README for the notice.
//
// Process-wide: the native Go engine owns one app-private node. Every call
// runs on a dedicated serial queue; replies are applied on the caller's queue.
// Each TLS connection gets a fresh one-client loopback bridge; a bridge is
// released exactly once and never reused, and localhost ports are never
// persisted as the peer.

#if canImport(CAppShareNetwork)
import CAppShareNetwork
#endif

enum NetworkEngine {
    static let queue = DispatchQueue(label: "dev.appshare.embedded-network", qos: .userInitiated)

    // MARK: - C ABI

    /// One synchronous JSON call into the Go engine. Returns the raw JSON
    /// reply, or a safe `bridge-unavailable` envelope when the provisioned
    /// `CAppShareNetwork.xcframework` is absent (see README "Artifact wiring").
    /// Never logs the request, reply or login URL.
    static func rawCall(_ request: String) -> String {
#if canImport(CAppShareNetwork)
        return request.withCString { utf8 in
            guard let reply = appshare_net_call(utf8) else {
                return #"{"ok":false,"error":"bridge-allocation"}"#
            }
            defer { appshare_net_free(reply) }
            return String(cString: reply)
        }
#else
        return #"{"ok":false,"error":"bridge-unavailable"}"#
#endif
    }

    static func call(_ request: [String: String]) -> [String: Any] {
        guard let bytes = try? JSONSerialization.data(withJSONObject: request),
              let text = String(data: bytes, encoding: .utf8) else {
            return ["ok": false, "error": "invalid-request"]
        }
        let reply = rawCall(text)
        guard let data = reply.data(using: .utf8),
              let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ["ok": false, "error": "invalid-reply"]
        }
        return body
    }

    // MARK: - Bridge

    /// One one-client loopback bridge to the Mac, resolved through the
    /// embedded network map. The 32 proof bytes are presented to the local
    /// bridge before AppShare TLS; the bridge consumes that preamble locally.
    final class Bridge {
        let port: UInt16
        let token: Data
        private let handle: String
        private let lock = NSLock()
        private var closed = false

        init(port: UInt16, handle: String, token: Data) {
            self.port = port
            self.handle = handle
            self.token = token
        }

        /// Idempotent: the handle is closed exactly once, off the caller's thread.
        func close() {
            let shouldClose = lock.withLock {
                guard !closed else { return false }
                closed = true
                return true
            }
            guard shouldClose else { return }
            let handle = self.handle
            NetworkEngine.queue.async { _ = NetworkEngine.call(["op": "close", "handle": handle]) }
        }

        deinit { close() }
    }

    /// Resolves `peer` to a fresh bridge. Returns nil unless the reply carries
    /// a handle, a loopback port and a 64-hex one-use token; a handle without
    /// a usable token is closed at once. Callers release the bridge in `defer`
    /// and never persist the port or token.
    static func dial(peerID: String) -> Bridge? {
        let reply = call(["op": "dial", "peer": peerID])
        return acceptBridge(reply)
    }

    static func acceptBridge(_ reply: [String: Any]) -> Bridge? {
        guard reply["ok"] as? Bool == true,
              let handle = reply["handle"] as? String, !handle.isEmpty else { return nil }
        guard let port = reply["port"] as? Int, port > 0, port <= 65_535,
              let hex = reply["token"] as? String, hex.utf8.count == 64 else {
            _ = call(["op": "close", "handle": handle])
            return nil
        }
        let digits = Array(hex.utf8)
        var bytes = Data(capacity: 32)
        for index in stride(from: 0, to: digits.count, by: 2) {
            let pair = String(decoding: digits[index...index + 1], as: UTF8.self)
            guard let byte = UInt8(pair, radix: 16) else {
                _ = call(["op": "close", "handle": handle])
                return nil
            }
            bytes.append(byte)
        }
        guard bytes.count == 32 else {
            _ = call(["op": "close", "handle": handle])
            return nil
        }
        guard let portValue = UInt16(exactly: port) else {
            _ = call(["op": "close", "handle": handle])
            return nil
        }
        return Bridge(port: portValue, handle: handle, token: bytes)
    }

    // MARK: - App-private state dir

    /// The engine's app-specific 0700 non-backup state directory.
    static func stateDirectory() throws -> URL {
        let files = FileManager.default
        guard var state = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("AppShareNetwork", isDirectory: true) else {
            throw CocoaError(.fileNoSuchFile)
        }
        try files.createDirectory(at: state, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: state.path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try state.setResourceValues(values)
        return state
    }
}
