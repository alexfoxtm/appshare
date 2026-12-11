import CryptoKit
import Foundation

// Ported from AppShare's Apache-2.0 sources at 612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02:
//   vendor/sill/Sources/StreamProtocol/Pairing.swift (`PairingProof`, QR path only)
// See this module's README for the notice. The typed code path runs PairingPAKE
// (a CPace-style exchange over X25519) and is not in this round: six digits
// are too few to be a key, and the old offline-grindable `codeKey` is refused
// by the host. Only the QR path is kept here.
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
