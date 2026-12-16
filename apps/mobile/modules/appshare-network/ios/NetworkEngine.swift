import Foundation

// Ported from AppShare's Apache-2.0 sources at 612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02:
//   vendor/sill/iOSClient/EmbeddedNetwork.swift (engine `call` + `Bridge`,
//     fixed `dir`/`role`, login-URL handling)
//   vendor/sill/Sources/AppShareNetwork/AppShareNetwork.swift (C ABI wrapper)
//   network/CONTRACT.md + network/engine/engine.go (op shapes, safe codes)
// See this module's README for the notice.
//
// Process-wide: the native Go engine owns one app-private node. Every call
// runs on a dedicated serial queue; replies are applied on the caller's queue.
// Each TLS connection gets a fresh one-client loopback bridge; a bridge is
// released exactly once and never reused, and localhost ports are never
// persisted as the peer.
//
// Canonical requests (F2/F3): the caller's raw JSON is never forwarded. The
// policy layer accepts only `op` (+ an optional `displayName`); this layer
// builds a fresh request per operation with the native-owned state directory
// and role, then projects the reply to the safe fields for that operation.
// The one-use dial/close tokens and host-ingress fields never cross here:
// dial/close/serve/claimIngress/unserve are constructed only by the native
// session/pairing paths below, never from a caller string.
//
// No Expo import, so the simulator-SDK typecheck covers this file.

#if canImport(CAppShareNetwork)
import CAppShareNetwork
#endif

/// The raw JSON transport. Production is the C ABI; the offline proof swaps
/// in a fake engine with scripted replies.
protocol EngineTransport {
    func rawCall(_ request: String) -> String
}

struct CABIEngineTransport: EngineTransport {
    func rawCall(_ request: String) -> String {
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
}

enum NetworkEngine {
    static let queue = DispatchQueue(label: "dev.appshare.embedded-network", qos: .userInitiated)
    /// Swapped only by the offline proof (single-threaded, before any call).
    static var transport: EngineTransport = CABIEngineTransport()

    // MARK: - Engine generation

    /// Stop and Sign Out fence the whole route, including its LAN search.
    /// Restoring the same saved account during that search must not cancel it.
    private static let generationLock = NSLock()
    private static var engineGeneration: UInt64 = 0
    private static var resets = 0

    static var currentGeneration: UInt64 { generationLock.withLock { engineGeneration } }

    static func generationIsCurrent(_ generation: UInt64) -> Bool {
        generationLock.withLock { resets == 0 && engineGeneration == generation }
    }

    static func beginReset() {
        generationLock.withLock {
            resets += 1
            engineGeneration &+= 1
        }
    }

    static func endReset() {
        generationLock.withLock {
            resets -= 1
            engineGeneration &+= 1
        }
    }

    private static func retireGeneration() {
        generationLock.withLock { engineGeneration &+= 1 }
    }

    // MARK: - Retry admission

    /// Whether one retry after a transport loss may reuse the embedded
    /// engine: it is running and no Stop/Logout reset is in flight. Callers
    /// are off `queue`; the read runs there so the answer is the engine's own
    /// status, never a cached main-thread snapshot.
    static func retryEngineState() -> (running: Bool, resetting: Bool) {
        retryEngineState {
            let status = statusForSignIn().status
            return (ok: status["ok"] as? Bool == true, state: status["state"] as? String ?? "")
        }
    }

    /// The queue half with the engine read injected, so the offline proof can
    /// drive every status without a filesystem or the C ABI.
    static func retryEngineState(
        readStatus: () -> (ok: Bool, state: String)
    ) -> (running: Bool, resetting: Bool) {
        queue.sync {
            let resetting = isResetting
            guard !resetting else { return (running: false, resetting: true) }
            let status = readStatus()
            return (running: status.ok && status.state == "running", resetting: false)
        }
    }

    /// A Stop/Logout reset brackets the engine call: nothing may retry inside it.
    private static var isResetting: Bool { generationLock.withLock { resets > 0 } }

    // This bit of local intent never identifies a peer. A stopped account is
    // still signed in, while a failed sign-out must never start on its own.
    private enum Preference: String { case enabled, stopped, signedOut, signOutFailed }
    private static var awaitingAccount = false
    private static var logoutSequence = 0
    private static var lastLogout: [String: Any]?

    private static func preference(at directory: URL) -> Preference? {
        let marker = directory.appendingPathComponent("connection-preference")
        guard let text = try? String(contentsOf: marker, encoding: .utf8) else { return nil }
        return Preference(rawValue: text)
    }

    private static func remember(_ value: Preference, at directory: URL) throws {
        if preference(at: directory) == value { return }
        try Data(value.rawValue.utf8).write(to: directory.appendingPathComponent("connection-preference"),
                                            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Only an earlier, successful sign-in can start this path. Interactive
    /// login and opening the browser remain exclusive to a fresh button press.
    static func restoreIfEnabled(displayName: String) {
        guard let dir = try? stateDirectory(), awaitingAccount || preference(at: dir) == .enabled else { return }
        guard manage(op: "status")["state"] as? String == "stopped" else { return }
        guard preference(at: dir) == .enabled else { return }
        _ = manage(op: "start", displayName: isValidDisplayName(displayName) ? displayName : nil)
    }

    private static func withAccountState(_ reply: [String: Any], directory: URL) -> [String: Any] {
        guard reply["ok"] as? Bool == true, let state = reply["state"] as? String else { return reply }
        let connected = state == "running" || state == "needsApproval"
        if connected && awaitingAccount {
            do {
                try remember(.enabled, at: directory)
                awaitingAccount = false
            } catch { /* An active connection can still continue until exit. */ }
        }
        var status = reply
        let stored = preference(at: directory)
        let saved = stored == .enabled || stored == .stopped
        if let lastLogout { status["lastLogout"] = lastLogout }
        status["autoStartConsent"] = stored == .enabled
        status["canSignOut"] = connected || saved || stored == .signOutFailed
        if stored == .signOutFailed && !connected {
            status["failure"] = "logout-state"
        } else {
            status["accountSaved"] = connected || (saved && state != "needsLogin")
        }
        return status
    }

    // MARK: - Canonical management calls

    /// Runs one allowlisted management op. The request is built fresh here:
    /// `dir` is always the native 0700 non-backup state directory and `role`
    /// is always `ipad`; any caller-supplied dir/role/port/peer/handle is
    /// impossible by construction. Returns the projected safe reply.
    static func manage(op: String, displayName: String? = nil) -> [String: Any] {
        guard let directory = try? stateDirectory() else {
            return ["ok": false, "error": "invalid-installation"]
        }
        var markerFailed = false
        if (op == "stop" || op == "logout") && displayName == nil {
            awaitingAccount = false
            let old = preference(at: directory)
            do {
                if op == "logout" { try remember(.signOutFailed, at: directory) }
                else if old == .enabled { try remember(.stopped, at: directory) }
            } catch { markerFailed = true }
        }
        let reply = manage(op: op, displayName: displayName, dir: directory.path)
        guard reply["ok"] as? Bool == true else { return reply }
        switch op {
        case "status": return withAccountState(reply, directory: directory)
        case "start": awaitingAccount = true
        case "logout":
            do { try remember(.signedOut, at: directory) }
            catch { return ["ok": false, "error": "logout-state"] }
            lastLogout = reply
        case "stop" where markerFailed: return ["ok": false, "error": "stop-failed"]
        default: break
        }
        return reply
    }

    /// The canonical request builder, with the native `dir` injected by the
    /// caller above (or by the proof with a fixture path, so no filesystem is
    /// touched offline). Never takes caller JSON.
    static func manage(op: String, displayName: String?, dir: String) -> [String: Any] {
        switch op {
        case "start":
            var request: [String: String] = ["op": "start", "dir": dir, "role": "ipad"]
            if let displayName {
                guard isValidDisplayName(displayName) else {
                    return ["ok": false, "error": "invalid-request"]
                }
                request["displayName"] = displayName
            }
            return projectManagement(call(request), op: op)
        case "logout":
            retireGeneration()
            return projectManagement(call(["op": "logout", "dir": dir, "role": "ipad"]), op: op)
        case "status", "login", "stop":
            if displayName != nil { return ["ok": false, "error": "invalid-request"] }
            if op == "stop" { retireGeneration() }
            if op == "status" {
                let (reply, engine) = statusForActivePath()
                return projectStatus(reply, engine: engine)
            }
            return projectManagement(call(["op": op]), op: op)
        default:
            return ["ok": false, "error": "not-allowed"]
        }
    }

    /// One status read scoped to the active overlay path. The peer is the exact
    /// ID a saved-Mac dial succeeded on (`HomeMirrorRoute` records it); no name
    /// is ever matched. The reply is released to the path projection only when
    /// its `peerStatus` names that same peer; the projection then re-checks the
    /// captured record under its own lock, so a peer switch or a move to LAN
    /// after this read retires every measured fact of the earlier Mac. A LAN
    /// record names no peer and receives no engine facts.
    private static func statusForActivePath() -> ([String: Any], EnginePathReport?) {
        let generation = currentGeneration
        let wanted = HomePathStatus.enginePeer().flatMap {
            $0.generation == generation ? $0 : nil
        }
        var request: [String: String] = ["op": "status"]
        if let wanted { request["peer"] = wanted.peer }
        let reply = call(request)
        guard let wanted,
              reply["ok"] as? Bool == true,
              let peerStatus = reply["peerStatus"] as? [String: Any],
              peerStatus["id"] as? String == wanted.peer
        else { return (reply, nil) }
        return (reply, EnginePathReport(status: reply, owner: wanted))
    }

    /// Caller display names ride along only: 1...128 chars, no controls.
    /// Nil means omitted; an invalid value refuses the whole call.
    static func isValidDisplayName(_ name: String) -> Bool {
        (1...maxDisplayName).contains(name.count)
            && name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
    }
    private static let maxDisplayName = 128

    /// Management replies carry only the outcome. The engine guarantees safe
    /// error codes (no backend text), but anything outside `{ok, error}` is
    /// still dropped here so a future engine field cannot leak to JS.
    private static func projectManagement(_ reply: [String: Any], op: String) -> [String: Any] {
        var out: [String: Any] = ["ok": reply["ok"] as? Bool ?? false]
        if let error = reply["error"] as? String { out["error"] = errorCode(error) }
        if op == "logout", reply["ok"] as? Bool == true {
            logoutSequence += 1
            let revoked = reply["remoteRevoked"] as? Bool == true
            out["generation"] = logoutSequence
            out["completed"] = true
            out["state"] = "stopped"
            out["remoteRevoked"] = revoked
            out["failure"] = revoked ? "signed-out" : "remote-revocation-unconfirmed"
        }
        return out
    }

    /// Status replies carry only the chooser-safe fields. Port/handle/token,
    /// ingress generation and revocation internals are dropped. The engine's
    /// one-shot `authURL` is never projected: interactive sign-in is
    /// native-only (`NetworkSignIn`), so a login URL cannot reach JavaScript,
    /// state, props, an error, diagnostics or the clipboard.
    ///
    /// `engine` is the verified reply whose measured path may accompany the
    /// active record; nil when the record is LAN, stale or no longer the one
    /// the read was for.
    static func projectStatus(_ reply: [String: Any], engine: EnginePathReport? = nil) -> [String: Any] {
        var out: [String: Any] = ["ok": reply["ok"] as? Bool ?? false]
        if let error = reply["error"] as? String, out["ok"] as? Bool != true {
            out["error"] = errorCode(error)
            return out
        }
        guard out["ok"] as? Bool == true else { return out }
        let states: Set<String> = ["stopped", "starting", "needsLogin", "needsApproval", "running", "error"]
        let state = (reply["state"] as? String).flatMap { states.contains($0) ? $0 : nil } ?? "error"
        out["state"] = state
        if state == "running", let peers = reply["peers"] as? [[String: Any]] {
            out["peers"] = peers.compactMap { row -> [String: Any]? in
                guard let id = row["id"] as? String, !id.isEmpty,
                      let name = row["name"] as? String,
                      let online = row["online"] as? Bool,
                      isPublicText(id), isPublicText(name) else { return nil }
                var peer: [String: Any] = ["id": id, "name": name, "online": online]
                if let display = row["displayName"] as? String, isPublicText(display) { peer["displayName"] = display }
                return peer
            }
        } else {
            out["peers"] = [[String: Any]]()
        }
        // The Home Mirror path in use, exactly as the route decision observed
        // it. Addresses stay numeric LAN literals and never enter logs.
        if let path = HomePathStatus.payload(currentGeneration: currentGeneration,
                                             engine: engine) {
            out["path"] = path
        }
        for key in ["name", "displayName", "selfID", "account", "tailnet"] {
            if let value = reply[key] as? String, isPublicText(value) { out[key] = value }
        }
        if let warning = reply["warning"] as? String, isPublicText(warning) { out["warning"] = warning }
        return out
    }

    /// Native-only status for the sign-in driver: the same safe projection and
    /// the validated login URL held separately, so the URL can never be
    /// serialized into a reply meant for JavaScript.
    static func statusForSignIn() -> (status: [String: Any], authURL: String?) {
        let reply = call(["op": "status"])
        let url = (reply["authURL"] as? String).flatMap { isLoginURL($0) ? $0 : nil }
        let projected = projectStatus(reply)
        var status = (try? stateDirectory()).map { withAccountState(projected, directory: $0) } ?? projected
        guard let rawState = reply["state"] as? String, status["state"] as? String == rawState else {
            return (["ok": false, "error": "engine-error"], nil)
        }
        if reply["accountSaved"] as? Bool == true || (reply["account"] as? String)?.isEmpty == false {
            status["accountSaved"] = true
        }
        return (status, url)
    }

    /// Diagnostic text may not carry a URL (in particular the login URL) into
    /// JavaScript. The engine contract already promises safe text; this keeps
    /// a future engine field from leaking one anyway.
    static func isPublicText(_ text: String) -> Bool {
        let lower = text.lowercased()
        return !text.isEmpty && !lower.contains("http://") && !lower.contains("https://")
            && !lower.contains("/a/")
    }

    /// `https://login.tailscale.com/a/…` or `controlplane.tailscale.com`,
    /// no user/password/port/query/fragment. Anything else is dropped.
    static func isLoginURL(_ text: String) -> Bool {
        let prefixes = ["https://login.tailscale.com/a/", "https://controlplane.tailscale.com/a/"]
        guard let prefix = prefixes.first(where: { text.hasPrefix($0) }) else { return false }
        let token = text.utf8.dropFirst(prefix.utf8.count)
        return (1...256).contains(token.count) && token.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                || $0 == 45 || $0 == 95
        }
    }

    private static func errorCode(_ value: String) -> String {
        guard (1...41).contains(value.utf8.count), let first = value.utf8.first, (97...122).contains(first),
              value.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 })
        else { return "engine-error" }
        return value
    }

    // MARK: - Raw call (canonical requests only)

    static func call(_ request: [String: String]) -> [String: Any] {
        guard let bytes = try? JSONSerialization.data(withJSONObject: request),
              let text = String(data: bytes, encoding: .utf8) else {
            return ["ok": false, "error": "invalid-request"]
        }
        let reply = transport.rawCall(text)
        guard let data = reply.data(using: .utf8),
              let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ["ok": false, "error": "invalid-reply"]
        }
        return body
    }

    // MARK: - Bridge (native-owned dial/close only)

    /// One one-client loopback bridge to the Mac, resolved through the
    /// embedded network map. The 32 proof bytes are presented to the local
    /// bridge before AppShare TLS; the bridge consumes that preamble locally.
    /// The token buffer is wiped when the bridge closes; the framer holds its
    /// own copy only until its write completes.
    final class Bridge {
        let port: UInt16
        private var token: Data
        private let handle: String
        private let lock = NSLock()
        private var closed = false

        init(port: UInt16, handle: String, token: Data) {
            self.port = port
            self.handle = handle
            self.token = token
        }

        /// The proof bytes for the framer. Valid only until `close`.
        func takeToken() -> Data { lock.withLock { token } }

        /// Idempotent: the handle is closed exactly once, off the caller's
        /// thread, and the token buffer is wiped.
        func close() {
            let handle: String? = lock.withLock {
                guard !closed else { return nil }
                closed = true
                token.resetBytes(in: 0..<token.count)
                return self.handle
            }
            guard let handle else { return }
            NetworkEngine.queue.async { _ = NetworkEngine.call(["op": "close", "handle": handle]) }
        }

        deinit { close() }
    }

    /// Resolves `peer` to a fresh bridge. `peer` must be a stable node ID
    /// (1...128 of `[A-Za-z0-9_-]`, as in the QR link). Returns nil unless the
    /// reply carries a handle, a loopback port and a 64-hex one-use token; a
    /// handle without a usable token is closed at once. Callers release the
    /// bridge in `defer` and never persist the port or token.
    static func dial(peerID: String) -> Bridge? {
        guard (1...128).contains(peerID.utf8.count),
              peerID.utf8.allSatisfy({
                  (48...57).contains($0) || (65...90).contains($0)
                      || (97...122).contains($0) || $0 == 45 || $0 == 95
              }) else { return nil }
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

    /// The engine's app-specific 0700 non-backup state directory. The only
    /// `dir` the engine ever sees.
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

// MARK: - JS boundary (the exact function the Expo adapter calls)

// Non-Expo so the offline proof tests the production boundary verbatim:
// strict scan → canonical native request → projected safe reply. The raw
// caller string never reaches the engine; only `op` (+ an optional valid
// `displayName`) is honored, with the native dir, native role and a fallback
// device name supplied by the caller (the Expo adapter passes
// `UIDevice.current.name`).
enum EngineBoundary {
    static func handleCall(_ request: String, deviceName: String) -> String {
        let op: String
        var displayName: String?
        switch AppShareNetworkPolicy.strictOp(request) {
        case .success(let allowed):
            op = allowed
            switch AppShareNetworkPolicy.callerDisplayName(request) {
            case .absent:
                break
            case .invalid:
                return AppShareNetworkPolicy.deny("invalid-request")
            case .valid(let name):
                displayName = name
            }
        case .failure(let strict):
            // Denied engine ops fail closed with `not-allowed` (never touch
            // the engine); everything else is a malformed request.
            if case .unknownOp(let op) = strict, AppShareNetworkPolicy.deniedOps.contains(op) {
                return AppShareNetworkPolicy.deny("not-allowed")
            }
            return AppShareNetworkPolicy.deny("invalid-request")
        }
        if op == "start", displayName == nil {
            displayName = deviceName
        }
        let reply = NetworkEngine.manage(op: op, displayName: displayName)
        let data = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{\"ok\":false}".utf8)
        return String(data: data, encoding: .utf8) ?? "{\"ok\":false}"
    }
}
