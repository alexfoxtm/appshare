import CryptoKit
import Foundation

// Ported from AppShare's Apache-2.0 sources at 612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02:
//   vendor/sill/Sources/StreamProtocol/Pairing.swift (`PairingProof`, QR path)
// See this module's README for the notice. The typed code path runs
// PairingPAKE (a CPace-style exchange over X25519): six digits are too few to
// be a key, and the old offline-grindable `codeKey` is refused by the host.
// Only the QR path's HMAC lives here; the typed path is in LANPairing.
//
// proof_D = HMAC-SHA256(key, "appshare-pair-v1 device" 0x00 fp_device fp_mac)
// proof_M = HMAC-SHA256(key, "appshare-pair-v1 mac" 0x00 fp_mac fp_device)
// Each side takes the other's fingerprint from the TLS session, never from a
// message, so a relay presenting its own key makes the device bind the wrong
// fingerprint and the Mac rejects it.
//
// Pure (Foundation + CryptoKit) so the offline proof calls this exact code.

enum PairingProof {
    static let label = "appshare-pair-v1"

    /// The QR path's key: the link's 32-byte secret. Never leaves native code.
    static func qrKey(secret: Data) -> SymmetricKey { SymmetricKey(data: secret) }

    static func deviceMessage(deviceFingerprint: Data, macFingerprint: Data) -> Data {
        var m = Data("\(label) device".utf8); m.append(0); m.append(deviceFingerprint); m.append(macFingerprint)
        return m
    }

    static func macMessage(macFingerprint: Data, deviceFingerprint: Data) -> Data {
        var m = Data("\(label) mac".utf8); m.append(0); m.append(macFingerprint); m.append(deviceFingerprint)
        return m
    }

    /// proof_D, which the device sends in kind 19. `macFingerprint` is the
    /// Mac's key as this device saw it in the TLS session.
    static func deviceProof(key: SymmetricKey, deviceFingerprint: Data, macFingerprint: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(
            for: deviceMessage(deviceFingerprint: deviceFingerprint, macFingerprint: macFingerprint),
            using: key))
    }

    /// proof_M, which the Mac sends in kind 20.
    static func macProof(key: SymmetricKey, macFingerprint: Data, deviceFingerprint: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(
            for: macMessage(macFingerprint: macFingerprint, deviceFingerprint: deviceFingerprint),
            using: key))
    }

    /// The device's check of proof_M, in constant time.
    static func isValidMacProof(_ proof: Data, key: SymmetricKey, macFingerprint: Data, deviceFingerprint: Data) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(
            proof,
            authenticating: macMessage(macFingerprint: macFingerprint, deviceFingerprint: deviceFingerprint),
            using: key)
    }
}

/// The six digits the Mac and the device both show before either trusts the
/// other. They come from proof_M, which only a holder of the QR secret can
/// make, and which binds both TLS keys of this very connection. A relay in
/// the middle has a different key on each side, so the two screens show
/// different digits. Each side computes them on its own: the Mac from the
/// proof_M it is about to send, the device from the proof_M it expects. The
/// digits never go over the wire. The code itself is UI-safe: it is shown
/// openly on the Mac's pairing window.
enum PairingCompareCode {
    static let label = "appshare-pair-v1 compare"

    /// "482913": six ASCII digits from the expected proof_M.
    static func code(macProof: Data) -> String {
        var material = Data(label.utf8)
        material.append(0)
        material.append(macProof)
        let digest = Array(SHA256.hash(data: material))
        let value = digest.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } % 1_000_000
        return String(format: "%06u", value)
    }

    /// Runs of three, as both screens lay them out ("396987" → ["396","987"]).
    static func runs(_ code: String, width: Int = 3) -> [String] {
        guard width > 0 else { return [code] }
        var out: [String] = []
        var run = ""
        for digit in code {
            run.append(digit)
            if run.count == width { out.append(run); run = "" }
        }
        if !run.isEmpty { out.append(run) }
        return out
    }
}
