import Foundation

/// The JS-visible allowlist. Only engine management ops reach the Go engine,
/// and only as canonically built native requests (see NetworkEngine): the
/// caller's raw JSON is never forwarded. `dial`/`close`/`serve`/`claimIngress`/
/// `unserve` carry the one-use bridge proof or own host ingress: all are
/// native-only and refused here, so they can never be driven from JavaScript.
///
/// Why strict: Foundation's `JSONSerialization` keeps the first of duplicate
/// keys while Go's `encoding/json` keeps the last and folds `"Op"` to `op`.
/// Decoding `op` with one decoder and dispatching with another lets
/// `{"op":"status","op":"dial",…}` or `{"op":"status","Op":"dial",…}` through
/// as `forward` while Go runs `dial` and returns its token/handle to JS. So
/// the raw string is scanned first: duplicate top-level keys, any
/// case-variant of `op`, and any key outside the allowed set fail closed.
///
/// Pure (Foundation only) so the offline proof calls this exact code.
enum AppShareNetworkPolicy {
    static let allowedOps: Set<String> = ["start", "status", "login", "stop", "logout"]
    static let deniedOps: Set<String> = ["dial", "close", "serve", "claimIngress", "unserve"]
    /// The only top-level keys the JS request object may carry. `op` selects
    /// the operation; `displayName` (length-capped, see NetworkEngine) is the
    /// only caller-supplied value that ever reaches the engine. `dir`, `role`,
    /// `port`, `peer`, `handle`, `sourcePort` and `generation` are
    /// native-owned and rejected here.
    static let allowedKeys: Set<String> = ["op", "displayName"]
    static let maxDisplayName = 128

    /// The verdict for one decoded `op` value.
    enum Verdict: Equatable {
        /// Forward as a canonically built native request.
        case forward
        /// Refuse with `not-allowed`; never touch the engine.
        case deny
        /// Refuse with `invalid-request` (missing or unknown op).
        case invalid
    }

    enum StrictError: Error, Equatable {
        case invalidJSON
        case duplicateKey(String)
        case opCaseVariant
        case unexpectedKey(String)
        case missingOp
        case unknownOp(String)
    }

    /// Scans the raw request's top-level keys in order (handling escapes),
    /// then resolves `op`. Any duplicate key, any `"Op"` case-variant, any
    /// unexpected key, or any unknown op fails; the caller maps every failure
    /// to `invalid-request` without touching the engine.
    static func strictOp(_ request: String) -> Result<String, StrictError> {
        guard let keys = topLevelKeys(request) else { return .failure(.invalidJSON) }
        var seen = Set<String>()
        for key in keys {
            if key == "Op" || (key.lowercased() == "op" && key != "op") {
                return .failure(.opCaseVariant)
            }
            if !seen.insert(key).inserted {
                return .failure(.duplicateKey(key))
            }
        }
        guard let data = request.data(using: .utf8),
              let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let op = body["op"] as? String else {
            return .failure(.missingOp)
        }
        // Denied engine ops fail here, before the unexpected-key check, so a
        // dial-shaped request always answers `not-allowed` (never touches the
        // engine) no matter what else it carries.
        if deniedOps.contains(op) { return .failure(.unknownOp(op)) }
        if !allowedOps.contains(op) { return .failure(.unknownOp(op)) }
        for key in keys where !allowedKeys.contains(key) {
            return .failure(.unexpectedKey(key))
        }
        return .success(op)
    }

    static func verdict(op: String?) -> Verdict {
        guard let op else { return .invalid }
        if allowedOps.contains(op) { return .forward }
        return .invalid
    }

    /// Top-level string keys of a JSON object, in order. Nil when the text is
    /// not a JSON object at all. Only unescapes `"` and `\` enough to find key
    /// boundaries; keys are compared decoded.
    static func topLevelKeys(_ text: String) -> [String]? {
        let chars = Array(text.utf8)
        var i = chars.startIndex
        func skipWS() { while i < chars.endIndex && (chars[i] == 0x20 || chars[i] == 0x09 || chars[i] == 0x0A || chars[i] == 0x0D) { i += 1 } }
        skipWS()
        guard i < chars.endIndex, chars[i] == UInt8(ascii: "{") else { return nil }
        i += 1
        var keys: [String] = []
        skipWS()
        if i < chars.endIndex, chars[i] == UInt8(ascii: "}") { return keys }
        while true {
            skipWS()
            guard i < chars.endIndex, chars[i] == UInt8(ascii: "\"") else { return nil }
            i += 1
            var key: [UInt8] = []
            var closed = false
            while i < chars.endIndex {
                let c = chars[i]
                if c == UInt8(ascii: "\\") {
                    guard i + 1 < chars.endIndex else { return nil }
                    key.append(chars[i + 1])
                    i += 2
                } else if c == UInt8(ascii: "\"") {
                    closed = true
                    i += 1
                    break
                } else {
                    key.append(c)
                    i += 1
                }
            }
            guard closed, let name = String(bytes: key, encoding: .utf8) else { return nil }
            keys.append(name)
            skipWS()
            guard i < chars.endIndex, chars[i] == UInt8(ascii: ":") else { return nil }
            i += 1
            // Skip the value: strings, nesting and escapes, primitives.
            skipWS()
            guard i < chars.endIndex else { return nil }
            let v = chars[i]
            if v == UInt8(ascii: "\"") {
                i += 1
                while i < chars.endIndex {
                    if chars[i] == UInt8(ascii: "\\") { i += 2 }
                    else if chars[i] == UInt8(ascii: "\"") { i += 1; break }
                    else { i += 1 }
                }
            } else if v == UInt8(ascii: "{") || v == UInt8(ascii: "[") {
                let open = v
                let close: UInt8 = open == UInt8(ascii: "{") ? UInt8(ascii: "}") : UInt8(ascii: "]")
                var depth = 0
                var inString = false
                while i < chars.endIndex {
                    let c = chars[i]
                    if inString {
                        if c == UInt8(ascii: "\\") { i += 2; continue }
                        if c == UInt8(ascii: "\"") { inString = false }
                        i += 1
                    } else if c == UInt8(ascii: "\"") {
                        inString = true; i += 1
                    } else {
                        if c == open { depth += 1 }
                        if c == close { depth -= 1; if depth == 0 { i += 1; break } }
                        i += 1
                    }
                }
                guard depth == 0 else { return nil }
            } else {
                while i < chars.endIndex && ![UInt8(ascii: ","), UInt8(ascii: "}")].contains(chars[i]) { i += 1 }
            }
            skipWS()
            guard i < chars.endIndex else { return nil }
            if chars[i] == UInt8(ascii: ",") { i += 1; continue }
            if chars[i] == UInt8(ascii: "}") { return keys }
            return nil
        }
    }

    /// The caller-supplied `displayName`, if any. `.absent` means omitted
    /// (the native device name is used for `start`); `.invalid` means present
    /// but not a usable string (the whole call is refused); `.valid` rides
    /// along length-capped (see NetworkEngine).
    enum DisplayNameInput: Equatable {
        case absent
        case invalid
        case valid(String)
    }

    static func callerDisplayName(_ request: String) -> DisplayNameInput {
        guard let data = request.data(using: .utf8),
              let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .invalid
        }
        guard let raw = body["displayName"] else { return .absent }
        guard let name = raw as? String,
              (1...maxDisplayName).contains(name.count),
              name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            return .invalid
        }
        return .valid(name)
    }

    /// `{"ok":false,"error":"<safe-code>"}` with no secret fields. Keys are
    /// sorted for byte-stable output: the JSON shape is the ABI, and stable
    /// bytes keep offline proofs and log diffs deterministic.
    static func deny(_ code: String = "not-allowed") -> String {
        let object: [String: Any] = ["ok": false, "error": code]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{\"ok\":false}".utf8)
        return String(data: data, encoding: .utf8) ?? "{\"ok\":false}"
    }

    /// True when a pairing reply carries only the public Mac identity.
    /// Any `identity`, `proof`, `token`, `secret`, `handle`, `authURL`,
    /// `port` or `peer`-route field fails.
    static func isSafePairingReply(_ reply: String) -> Bool {
        guard let data = reply.data(using: .utf8),
              let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              body["ok"] as? Bool == true else { return false }
        for forbidden in ["identity", "proof", "token", "secret", "handle", "authURL", "port"] {
            if body[forbidden] != nil { return false }
        }
        return body["peer"] is String && body["appId"] is String
            && body["macKey"] is String && body["environmentId"] is String
    }
}
