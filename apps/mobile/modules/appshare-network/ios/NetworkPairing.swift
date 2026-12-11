import CryptoKit
import Foundation

// QR redemption, kept entirely native. The raw link secret, the device key
// and the dial/close tokens never cross JavaScript and never enter a generic
// dial: redemption happens in process, one bridge per attempt, released in
// `defer`, with the secret zeroed before return.
//
// Ported from AppShare's Apache-2.0 sources at 612a9efd...:
//   vendor/sill/iOSClient/StreamClient+Remote.swift (`pairEmbedded(peer:link:)`,
//     QR pin + `PairingProof.qrKey(secret:)`)
//   vendor/sill/iOSClient/RemoteConnector.swift (pairing dial: one address at
//     a time, pinned to the link's key; a relay is refused before a byte is sent)
//   vendor/sill/iOSClient/EmbeddedBridgeFramer.swift (proof preamble)
//   vendor/sill/Sources/StreamProtocol/EmbeddedPairLink.swift,
//     Pairing.swift, PairingPAKE.swift, RemoteTLS.swift (client half)
// See this module's README for the notice.
//
// Live exchange (kind 19 out, kind 20 back over `appshare-pair/1`, then
// close) runs through `SessionDialer.pairingChannel(to:pinnedTo:)` against a
// live peer. The offline proof below injects the dial and the host proof, so
// no test needs a real peer; the save/reject rules are the production code.

/// What the live pairing channel must do. Production: dial the peer's bridge,
/// complete TLS `appshare-pair/1` pinned to the link key, exchange kind 19/20
/// and close. Offline proof: an injected stub with the same contract.
struct PairingChannel {
    /// The Mac's key as the TLS session saw it (the pin, or nil when the
    /// session presented no P-256 key).
    var macFingerprint: Data?
    /// The Mac's kind-20 proof as received (nil when the Mac refused).
    var macProof: Data?
    /// This device's key fingerprint as the session saw it.
    var deviceFingerprint: Data?
    /// The Mac's stable app ID for the reply envelope.
    var appID: String?
    /// The label the Mac reported for the chooser.
    var macName: String?
}

/// The verified outcome: the only path that may write `PairedMacs`.
struct VerifiedPairing: Equatable {
    var peer: String
    var appID: String
    var macKey: String
    var environmentID: String
    var mac: PairedMac
}

enum NetworkPairing {
    enum Failure: Error, Equatable {
        case invalidLink
        case peerMismatch(expected: String)
        case pinMismatch
        case unverifiedPeer
        case proofRejected
        case denied
    }

    /// Pure redemption core: parses `pairingUrl`, checks the node against the
    /// selected peer, checks the session pin against the link key, checks the
    /// host proof in constant time, and returns the verified record. Every
    /// failure rejects without writing; the caller wipes the secret in `defer`
    /// and persists only on `.success`.
    ///
    /// - `linkSecret`: the link's 32-byte secret (wiped by the caller).
    /// - `channel`: what the pinned pairing session saw and received.
    /// - `deviceFingerprint`: this device's key fingerprint for the proof.
    /// - `environmentID`: the app-facing environment for the reply envelope.
    static func redeem(link: EmbeddedPairLink,
                       selectedPeer: String?,
                       channel: PairingChannel,
                       deviceFingerprint: Data,
                       environmentID: String) -> Result<VerifiedPairing, Failure> {
        if let selectedPeer, selectedPeer != link.node {
            return .failure(.peerMismatch(expected: selectedPeer))
        }
        guard let seen = channel.macFingerprint, seen == link.fingerprint else {
            return .failure(.pinMismatch)
        }
        guard let proof = channel.macProof,
              let appID = channel.appID, !appID.isEmpty,
              let macName = channel.macName, !macName.isEmpty else {
            return .failure(.proofRejected)
        }
        let key = PairingProof.qrKey(secret: link.secret)
        guard PairingProof.isValidMacProof(proof, key: key,
                                           macFingerprint: link.fingerprint,
                                           deviceFingerprint: deviceFingerprint) else {
            return .failure(.proofRejected)
        }
        let macKey = PairedMacs.encodeBase64URL(link.fingerprint)
        let mac = PairedMac(peer: link.node,
                            macID: appID,
                            fingerprint: macKey,
                            name: macName)
        return .success(VerifiedPairing(peer: link.node,
                                        appID: appID,
                                        macKey: macKey,
                                        environmentID: environmentID,
                                        mac: mac))
    }

    /// Parses then redeems; nil or malformed links fail as `invalidLink`
    /// without touching storage. The secret is wiped in `defer`.
    static func redeem(url pairingUrl: String,
                       selectedPeer: String?,
                       openChannel: (EmbeddedPairLink) -> PairingChannel?,
                       deviceFingerprint: Data,
                       environmentID: String) -> Result<VerifiedPairing, Failure> {
        guard var link = EmbeddedPairLink.parse(pairingUrl) else {
            return .failure(.invalidLink)
        }
        defer { EmbeddedPairLink.wipe(&link.secret) }
        guard let channel = openChannel(link) else {
            return .failure(.unverifiedPeer)
        }
        return redeem(link: link,
                      selectedPeer: selectedPeer,
                      channel: channel,
                      deviceFingerprint: deviceFingerprint,
                      environmentID: environmentID)
    }

    /// The safe JS reply: stable IDs and the public pin only. No identity,
    /// proof, token, secret or handle.
    static func safeReply(_ verified: VerifiedPairing) -> String {
        let object: [String: Any] = [
            "ok": true,
            "peer": verified.peer,
            "appId": verified.appID,
            "macKey": verified.macKey,
            "environmentId": verified.environmentID,
        ]
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{\"ok\":false}".utf8)
        return String(data: data, encoding: .utf8) ?? "{\"ok\":false}"
    }

    static func safeError(_ code: String) -> String {
        AppShareNetworkPolicy.deny(code)
    }
}
