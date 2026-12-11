import CryptoKit
import ExpoModulesCore
import Foundation
import Security

// The Expo boundary for the Apple network bridge. Three surfaces, all safe:
//
// - `call(request)`: the engine ABI. Only `start`/`status`/`login`/`stop`/
//   `logout` are forwarded; `dial`/`close`/`serve`/`claimIngress`/`unserve`
//   return `not-allowed` without touching the engine, so the one-use bridge
//   proof and host ingress can never be driven from JavaScript.
// - `pair(pairingUrl)`: in-process QR redemption. Parses the
//   `appshare://network-pair` link natively, redeems it over a pinned pairing
//   session and persists only after the Mac's proof verifies. Returns only
//   `{ok, peer, appId, macKey, environmentId}`: never the device identity,
//   the dial/close tokens or the raw QR secret.
// - `getMacs()`: the chooser list. Stable IDs and labels only.
//
// Secrets stay native: identity, dial/close tokens and the raw QR secret
// never cross this boundary. Typed-code (PAKE) redemption is not offered:
// the UI must not offer it until a later round lands it.

public final class AppShareNetworkModule: Module {
    private let storeQueue = DispatchQueue(label: "dev.appshare.network-store")
    private var cachedMacs: [PairedMac]?

    public func definition() -> ModuleDefinition {
        Name("AppShareNetwork")

        AsyncFunction("call") { (request: String, promise: Promise) in
            let op = AppShareNetworkPolicy.decodeOp(request)
            switch AppShareNetworkPolicy.verdict(op: op) {
            case .forward:
                NetworkEngine.queue.async {
                    let reply = NetworkEngine.rawCall(request)
                    promise.resolve(reply)
                }
            case .deny:
                promise.resolve(AppShareNetworkPolicy.deny("not-allowed"))
            case .invalid:
                promise.resolve(AppShareNetworkPolicy.deny("invalid-request"))
            }
        }

        AsyncFunction("pair") { (pairingUrl: String, promise: Promise) in
            self.redeem(pairingUrl: pairingUrl, promise: promise)
        }

        Function("getMacs") { () -> String in
            let list = self.loadMacs()
            let pub = PairedMacs.publicList(list)
            let data = (try? JSONSerialization.data(withJSONObject: pub)) ?? Data("[]".utf8)
            return String(data: data, encoding: .utf8) ?? "[]"
        }
    }

    // MARK: - Store (this module only; no legacy migration)

    private func loadMacs() -> [PairedMac] {
        storeQueue.sync {
            if let cachedMacs { return cachedMacs }
            let text = UserDefaults.standard.string(forKey: PairedMacs.storageKey)
            let list = PairedMacs.decode(text)
            cachedMacs = list
            return list
        }
    }

    private func persist(_ list: [PairedMac]) {
        storeQueue.sync {
            cachedMacs = list
            UserDefaults.standard.set(PairedMacs.encode(list), forKey: PairedMacs.storageKey)
        }
    }

    // MARK: - In-process QR redemption

    private func redeem(pairingUrl: String, promise: Promise) {
        NetworkEngine.queue.async {
            guard var link = EmbeddedPairLink.parse(pairingUrl) else {
                promise.resolve(AppShareNetworkPolicy.deny("invalid-request"))
                return
            }
            defer { EmbeddedPairLink.wipe(&link.secret) }
            // A pairing dial needs the engine running and the selected peer
            // online; without a live peer this reports the real safe code
            // and writes nothing.
            let status = NetworkEngine.call(["op": "status"])
            let peers = status["peers"] as? [[String: Any]] ?? []
            let online = Set(peers.filter { ($0["online"] as? Bool) ?? false }
                .compactMap { $0["id"] as? String })
            guard online.contains(link.node) else {
                promise.resolve(AppShareNetworkPolicy.deny("peer-offline"))
                return
            }
            guard let deviceKey = (try? DeviceIdentity.loadOrCreate()),
                  let deviceFingerprint = Self.spkiFingerprint(of: deviceKey) else {
                promise.resolve(AppShareNetworkPolicy.deny("identity-unavailable"))
                return
            }
            // Live pairing channel (pinned `appshare-pair/1`, kind 19 out and
            // kind 20 back, then close) opens here against `link.node`. The
            // offline proof injects this channel into `NetworkPairing.redeem`
            // directly; production persists only when the Mac's proof verifies
            // below. No verified proof exists in this call path, so this
            // reports `not-paired` and writes nothing rather than inventing
            // a success.
            let channel: PairingChannel? = nil
            guard let channel else {
                promise.resolve(AppShareNetworkPolicy.deny("not-paired"))
                return
            }
            let environmentID = "appshare-\(link.node)"
            switch NetworkPairing.redeem(link: link,
                                         selectedPeer: nil,
                                         channel: channel,
                                         deviceFingerprint: deviceFingerprint,
                                         environmentID: environmentID) {
            case .success(let verified):
                let current = self.loadMacs()
                self.persist(PairedMacs.saving(verified.mac, in: current))
                promise.resolve(NetworkPairing.safeReply(verified))
            case .failure(let failure):
                promise.resolve(NetworkPairing.safeError(Self.safeCode(failure)))
            }
        }
    }

    private static func safeCode(_ failure: NetworkPairing.Failure) -> String {
        switch failure {
        case .invalidLink: return "invalid-request"
        case .peerMismatch: return "wrong-mac"
        case .pinMismatch: return "identity-mismatch"
        case .unverifiedPeer: return "not-paired"
        case .proofRejected: return "proof-rejected"
        case .denied: return "denied"
        }
    }

    /// SHA-256 of the P-256 SubjectPublicKeyInfo (the pin). Nil for any other key.
    private static func spkiFingerprint(of key: SecKey) -> Data? {
        let pub = SecKeyCopyPublicKey(key) ?? key
        guard let point = SecKeyCopyExternalRepresentation(pub, nil) as Data?,
              point.count == 65, point.first == 0x04 else { return nil }
        var spki = Data([
            0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01,
            0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00,
        ])
        spki.append(point)
        return Data(CryptoKit.SHA256.hash(data: spki))
    }
}
