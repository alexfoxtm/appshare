import Foundation

// Minimal paired-Mac store for the 0.7.0 Apple bridge. It keeps only the
// public pin (base64url SHA-256 of the Mac's SPKI), the stable peer ID and the
// display label: never the device key, the dial/close tokens or the raw QR
// secret. A record is persisted only after the Mac's kind-20 proof verifies;
// an unverified peer is rejected and a failed or denied pairing resets any
// staged secret without writing.
//
// The legacy `Sill.savedMacs` list is deliberately not read here: no saved-Mac
// migration in 0.7.0. Storage is injected (UserDefaults in production, memory
// in the offline proof) so no test touches the Keychain.
//
// Pure (Foundation only) so the offline proof calls this exact code.

/// One verified pairing: the stable embedded-network peer, the Mac ID derived
/// from its pin, the pin itself and the label shown in the chooser.
struct PairedMac: Codable, Equatable {
    /// Stable embedded-network node ID (`EmbeddedPairLink.node`).
    var peer: String
    /// Stable app-facing ID derived from the pin at save time.
    var macID: String
    /// base64url SHA-256 of the Mac's SPKI (the pin). Canonical: no padding.
    var fingerprint: String
    /// Display label only; never authorization.
    var name: String
}

/// What a pairing attempt found. `saved` is the only path that writes.
enum PairingSaveDecision: Equatable {
    /// Host proof verified: persist `mac` (replacing any record for `peer`).
    case saved(PairedMac)
    /// Refuse: peer mismatch, pin mismatch, unverified proof or denial.
    /// Nothing is written.
    case rejected(String)
}

enum PairedMacs {
    static let storageKey = "AppShare.networkPairedMacs"
    static let cap = 16

    // MARK: - base64url (RFC 4648 section 5, no padding)

    static func encodeBase64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Nil for anything that is not canonical unpadded base64url.
    static func decodeBase64URL(_ text: String) -> Data? {
        guard text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }),
              text.count % 4 != 1 else { return nil }
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        s += String(repeating: "=", count: (4 - s.count % 4) % 4)
        guard let d = Data(base64Encoded: s), encodeBase64URL(d) == text else { return nil }
        return d
    }

    // MARK: - List codec

    static func decode(_ text: String?) -> [PairedMac] {
        guard let text, let data = text.data(using: .utf8) else { return [] }
        let decoder = JSONDecoder()
        guard let list = try? decoder.decode([PairedMac].self, from: data) else { return [] }
        return list.filter { !$0.peer.isEmpty && !$0.macID.isEmpty
            && decodeBase64URL($0.fingerprint).map({ $0.count == 32 }) ?? false }
    }

    static func encode(_ list: [PairedMac]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(list)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    // MARK: - Verified save

    /// The only writer. Call it after the Mac's proof verifies on the pinned
    /// TLS session. It replaces any record for `peer`, keeps the cap, and
    /// returns the new list. It never writes on the reject paths: callers
    /// must route every unverified outcome through `reject` instead.
    static func saving(_ mac: PairedMac, in list: [PairedMac]) -> [PairedMac] {
        var next = list.filter { $0.peer != mac.peer }
        next.append(mac)
        if next.count > cap { next.removeFirst(next.count - cap) }
        return next
    }

    /// Rejects an unverified peer without writing. `reason` is a safe
    /// error code (`wrong-mac`, `identity-mismatch`, `proof-rejected`,
    /// `denied`); the staged secret is wiped by the caller in `defer`.
    static func reject(reason: String) -> PairingSaveDecision {
        .rejected(reason)
    }

    /// The public chooser list: stable IDs and labels only. No pin, no key,
    /// no token, no secret.
    static func publicList(_ list: [PairedMac]) -> [[String: String]] {
        list.map { ["peer": $0.peer, "macId": $0.macID, "name": $0.name] }
    }

    /// Removes every record (Forget / reset). Secrets are never stored, so
    /// there is nothing else to wipe.
    static func reset() -> [PairedMac] { [] }
}
