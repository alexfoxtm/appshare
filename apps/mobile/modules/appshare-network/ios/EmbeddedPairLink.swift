import Foundation

// Ported from AppShare's Apache-2.0 sources at 612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02:
//   vendor/sill/Sources/StreamProtocol/EmbeddedPairLink.swift
// See this module's README for the notice. Only the QR link is kept: the node
// selects a peer in the embedded network, the fingerprint authenticates the
// Mac's TLS key before any proof crosses that route, and the secret is the
// one-use QR key. The typed (PAKE) path is not in this round.
//
// Pure (Foundation only) so the offline proof calls this exact code.

/// A one-use AppShare pairing invitation. The node ID selects a peer in the
/// embedded network; the fingerprint authenticates the Mac's TLS key.
struct EmbeddedPairLink: Equatable {
    let node: String
    let fingerprint: Data
    var secret: Data

    private static let prefix = "appshare://network-pair?"

    init?(node: String, fingerprint: Data, secret: Data) {
        guard (1...128).contains(node.utf8.count),
              node.utf8.allSatisfy({
                  (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
              }),
              fingerprint.count == 32, secret.count == 32 else { return nil }
        self.node = node
        self.fingerprint = fingerprint
        self.secret = secret
    }

#if DEBUG
    /// r13 fake-Mac lane only: the home QR carries a 16-byte one-use secret and
    /// no network node, so a loopback test door takes the secret as it is and
    /// a lane-chosen node ID. Never built outside a Debug configuration.
    init?(testNode: String, fingerprint: Data, secret: Data) {
        guard (1...128).contains(testNode.utf8.count),
              testNode.utf8.allSatisfy({
                  (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
              }),
              fingerprint.count == 32, secret.count == 16 else { return nil }
        self.node = testNode
        self.fingerprint = fingerprint
        self.secret = secret
    }
#endif

    var url: String {
        let pin = fingerprint.map { String(format: "%02x", $0) }.joined()
        let key = secret.map { String(format: "%02x", $0) }.joined()
        return "\(Self.prefix)v=1&node=\(node)&pin=\(pin)&secret=\(key)"
    }

    static func parse(_ text: String) -> EmbeddedPairLink? {
        guard text.utf8.count <= 320, text.hasPrefix(prefix) else { return nil }
        let fields = text.dropFirst(prefix.count).split(separator: "&", omittingEmptySubsequences: false)
        guard fields.count == 4 else { return nil }
        var values: [Substring: Substring] = [:]
        for field in fields {
            let pair = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2, values.updateValue(pair[1], forKey: pair[0]) == nil else { return nil }
        }
        guard values["v"] == "1", let node = values["node"], let pin = values["pin"], let secret = values["secret"],
              let fingerprint = decodeHex(pin), let key = decodeHex(secret) else { return nil }
        return EmbeddedPairLink(node: String(node), fingerprint: fingerprint, secret: key)
    }

    /// Zeroes a secret buffer in place after redemption (called in `defer`).
    static func wipe(_ secret: inout Data) {
        secret.resetBytes(in: 0..<secret.count)
    }

    private static func decodeHex(_ text: Substring) -> Data? {
        let bytes = Array(text.utf8)
        guard bytes.count == 64 else { return nil }
        var decoded = Data(capacity: 32)
        for i in stride(from: 0, to: bytes.count, by: 2) {
            guard let high = hexDigit(bytes[i]), let low = hexDigit(bytes[i + 1]) else { return nil }
            decoded.append(high << 4 | low)
        }
        return decoded
    }

    private static func hexDigit(_ ascii: UInt8) -> UInt8? {
        switch ascii {
        case 48...57: ascii - 48
        case 97...102: ascii - 87
        default: nil
        }
    }
}
