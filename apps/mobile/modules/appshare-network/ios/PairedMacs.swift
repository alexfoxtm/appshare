import Foundation

// Minimal paired-Mac store for the 0.7.0 Apple bridge. It keeps only the
// public pin (base64url SHA-256 of the Mac's SPKI), the stable peer ID, the
// derived Mac ID, the recognition key and the display label: never the device
// key, the dial/close tokens or the raw QR secret. A record is persisted only
// after the Mac's kind-20 proof verifies on the pinned session and the
// comparison lifecycle accepts; an unverified peer is rejected and a failed or
// denied pairing resets any staged secret without writing.
//
// The legacy `Sill.savedMacs` list is deliberately not read here: no saved-Mac
// migration in 0.7.0. Storage is injected (UserDefaults in production, memory
// in the offline proof) so no test touches the Keychain.
//
// Pure (Foundation only) so the offline proof calls this exact code.

/// One verified pairing: the stable embedded-network peer, the Mac ID derived
/// from its pin, the pin itself, the recognition key and the chooser label.
/// Public so the cross-pod session seam can carry the saved list; every field
/// is stable IDs, the public pin or a label — never secrets.
public struct PairedMac: Codable, Equatable {
    /// Stable embedded-network node ID (`EmbeddedPairLink.node`).
    public var peer: String
    /// `MacID.make(fingerprint)`: keyed by the pin, never by name.
    public var macID: String
    /// base64url SHA-256 of the Mac's SPKI (the pin). Canonical: no padding.
    public var fingerprint: String
    /// base64url of 32 bytes that resolve the Mac's Bonjour TXT tag. Checked
    /// at save; sent nowhere else.
    public var recognitionKey: String
    /// Display label only; never authorization.
    public var name: String

    public init(peer: String, macID: String, fingerprint: String, recognitionKey: String, name: String) {
        self.peer = peer; self.macID = macID; self.fingerprint = fingerprint
        self.recognitionKey = recognitionKey; self.name = name
    }
}

/// What a pairing attempt found. `saved` is the only path that writes.
enum PairingSaveDecision: Equatable {
    /// Host proof verified and accepted: persist `mac`.
    case saved(PairedMac)
    /// Refuse: peer mismatch, pin mismatch, unverified proof, denial, or a
    /// saved conflict. Nothing is written.
    case rejected(String)
}

enum PairedMacs {
    static let storageKey = "AppShare.networkPairedMacs"
    static let cap = 16

    // MARK: - List codec

    static func decode(_ text: String?) -> [PairedMac] {
        guard let text, let data = text.data(using: .utf8) else { return [] }
        let decoder = JSONDecoder()
        guard let list = try? decoder.decode([PairedMac].self, from: data) else { return [] }
        return list.filter { isValid($0) }
    }

    /// A record is valid only when its Mac ID is its pin's, its pin is 32
    /// bytes and its recognition key is 32 bytes. A forged or damaged record
    /// (right name, wrong key) is dropped, never pinned.
    static func isValid(_ mac: PairedMac) -> Bool {
        guard !mac.peer.isEmpty, MacID.isWellFormed(mac.macID) else { return false }
        guard let pin = Base64URL.decode(mac.fingerprint), pin.count == 32,
              let recognition = Base64URL.decode(mac.recognitionKey), recognition.count == 32 else { return false }
        return mac.macID == MacID.make(fingerprint: pin)
    }

    static func encode(_ list: [PairedMac]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(list)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    // MARK: - Verified save

    /// Whether a saved record for `peer` already pins a different key. A
    /// re-pairing over a Mac that was set up again is refused until the
    /// person forgets that Mac: silently replacing the pin would trust a
    /// stranger's Mac under a familiar name.
    static func conflicts(peer: String, fingerprint: Data, in list: [PairedMac]) -> Bool {
        guard let saved = list.first(where: { $0.peer == peer }),
              let savedPin = Base64URL.decode(saved.fingerprint) else { return false }
        return savedPin != fingerprint
    }

    /// The only writer. Call it after the Mac's proof verifies on the pinned
    /// session and the comparison lifecycle accepts. It replaces any record
    /// for `peer`, keeps the cap, and returns the new list. It never writes
    /// on the reject paths: callers must route every unverified outcome
    /// through `reject` instead.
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

    /// The public chooser list: stable IDs and labels only. No pin, key,
    /// recognition key, token, secret or handle.
    static func publicList(_ list: [PairedMac]) -> [[String: String]] {
        list.map { ["peer": $0.peer, "macId": $0.macID, "name": $0.name] }
    }

    /// Removes every record (Forget / reset). Secrets are never stored, so
    /// there is nothing else to wipe.
    static func reset() -> [PairedMac] { [] }
}
