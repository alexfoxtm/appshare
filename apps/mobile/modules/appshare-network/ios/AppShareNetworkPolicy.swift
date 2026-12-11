import Foundation

/// The JS-visible allowlist. Only engine management ops reach the Go engine.
/// `dial`/`close` carry the one-use bridge proof and `serve`/`claimIngress`/
/// `unserve` own host ingress: all are native-only and rejected here so they
/// can never be driven from JavaScript or from a generic dial.
///
/// Pure (Foundation only) so the offline proof calls this exact code.
enum AppShareNetworkPolicy {
    static let allowedOps: Set<String> = ["start", "status", "login", "stop", "logout"]
    static let deniedOps: Set<String> = ["dial", "close", "serve", "claimIngress", "unserve"]

    /// The verdict for one decoded `op` value.
    enum Verdict: Equatable {
        /// Forward to the engine.
        case forward
        /// Refuse with `not-allowed`; never touch the engine.
        case deny
        /// Refuse with `invalid-request` (missing or unknown op).
        case invalid
    }

    static func verdict(op: String?) -> Verdict {
        guard let op else { return .invalid }
        if allowedOps.contains(op) { return .forward }
        if deniedOps.contains(op) { return .deny }
        return .invalid
    }

    /// Decodes just the `op` field of a JSON request object.
    static func decodeOp(_ request: String) -> String? {
        guard let data = request.data(using: .utf8),
              let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let op = body["op"] as? String
        else { return nil }
        return op
    }

    /// `{"ok":false,"error":"<safe-code>"}` with no secret fields.
    static func deny(_ code: String = "not-allowed") -> String {
        let object: [String: Any] = ["ok": false, "error": code]
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{\"ok\":false}".utf8)
        return String(data: data, encoding: .utf8) ?? "{\"ok\":false}"
    }

    /// True when a pairing reply carries only the public Mac identity.
    /// Any `identity`, `proof`, `token`, `secret` or `handle` field fails.
    static func isSafePairingReply(_ reply: String) -> Bool {
        guard let data = reply.data(using: .utf8),
              let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              body["ok"] as? Bool == true
        else { return false }
        for forbidden in ["identity", "proof", "token", "secret", "handle"] {
            if body[forbidden] != nil { return false }
        }
        return body["peer"] is String && body["appId"] is String
            && body["macKey"] is String && body["environmentId"] is String
    }
}
