import CryptoKit
import Foundation

/// The regular Pair Device QR. Neither its display label nor its remote port is a route.
struct LANPairLink {
    let macID: String
    let pin: Data
    let key: SymmetricKey

    init?(_ qr: Data) {
        let prefix = "appshare://pair?"
        guard qr.count <= 2048, qr.allSatisfy({ (33...126).contains($0) }),
              let text = String(data: qr, encoding: .ascii), text.hasPrefix(prefix) else { return nil }
        var fields = [String: String]()
        for item in text.dropFirst(prefix.count).split(separator: "&", omittingEmptySubsequences: false) {
            let parts = item.split(separator: "=", omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[1].isEmpty else { return nil }
            let field = String(parts[0])
            guard ["v", "m", "k", "s", "n", "p"].contains(field), fields[field] == nil else { return nil }
            fields[field] = String(parts[1])
        }
        if let escaped = fields["n"] {
            let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:")
            guard let name = escaped.removingPercentEncoding, name.count <= 64,
                  name.rangeOfCharacter(from: .controlCharacters) == nil,
                  name.addingPercentEncoding(withAllowedCharacters: allowed) == escaped else { return nil }
        }
        guard fields["v"] == "1", let id = fields["m"],
              let k = fields["k"], let pin = Base64URL.decode(k), pin.count == 32,
              id == MacID.make(fingerprint: pin),
              let p = fields["p"], p.count <= 5, let port = UInt16(p), port > 0, String(port) == p,
              let s = fields["s"], var secret = Base64URL.decode(s) else { return nil }
        defer { secret.resetBytes(in: secret.indices) }
        guard secret.count == 16 else { return nil }
        self.macID = id
        self.pin = pin
        self.key = PairingProof.qrKey(secret: secret)
    }
}
