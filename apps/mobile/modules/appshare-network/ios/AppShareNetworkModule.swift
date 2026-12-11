import ExpoModulesCore
import Foundation
import UIKit

// The Expo boundary for the Apple network bridge. All surfaces are safe:
//
// - `call(request)`: the engine ABI. The raw string is strictly scanned
//   (duplicates, case-variants and unexpected keys fail closed) and only the
//   allowlisted `op` (+ an optional length-capped `displayName`) is honored.
//   The engine receives a canonically built native request with the fixed
//   app-private dir and `role: "ipad"`; the caller's JSON never reaches it.
//   Replies are projected per operation (status keeps chooser labels, the
//   self ID and a validated login URL; tokens, ports and ingress internals
//   are dropped). `dial`/`close`/`serve`/`claimIngress`/`unserve` return
//   `not-allowed` without touching the engine.
// - `getMacs()`: the chooser list. Stable IDs and labels only.
// - `pairingState()`: the UI-safe pairing phase for the native compare card
//   (`idle`/`waiting`/`comparing`/`failed`/`succeeded`, the six-digit code and
//   the Mac name). No secrets, tokens or URLs.
// - `acceptComparison()`, `declineComparison()`, `cancelPairing()`: the
//   person's answer to the six digits, and cancellation. Booleans only.
// - `forgetPairing(peer:)`, `resetPairings()`: record removal; reset also
//   forgets the device key.
//
// QR intake is native-only: there is deliberately no function taking a pairing
// URL. The link enters as a parsed `EmbeddedPairLink` from the future native
// scanner straight into `PairingCoordinator`; a JS string cannot be wiped, so
// none is accepted. Typed-code (PAKE) redemption is not offered: the UI must
// not offer it until a later round lands it.
//
// Secrets stay native: identity, dial/close tokens and the raw QR secret
// never cross this boundary. This file is a thin adapter; all logic lives in
// the simulator-SDK-typechecked files beside it.

public final class AppShareNetworkModule: Module {
    private let storeQueue = DispatchQueue(label: "dev.appshare.network-store")
    private var cachedMacs: [PairedMac]?
    private let coordinator = PairingCoordinator()

    public func definition() -> ModuleDefinition {
        Name("AppShareNetwork")

        AsyncFunction("call") { (request: String, promise: Promise) in
            let reply = Self.handleCall(request)
            promise.resolve(reply)
        }

        Function("getMacs") { () -> String in
            let list = self.loadMacs()
            let pub = PairedMacs.publicList(list)
            let data = (try? JSONSerialization.data(withJSONObject: pub)) ?? Data("[]".utf8)
            return String(data: data, encoding: .utf8) ?? "[]"
        }

        Function("pairingState") { () -> String in
            let state = self.coordinator.snapshot()
            let object: [String: Any] = [
                "phase": state.phase.rawValue,
                "code": state.code as Any,
                "mac": state.mac as Any,
                "error": state.error as Any,
            ]
            let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
            return String(data: data, encoding: .utf8) ?? "{}"
        }

        Function("acceptComparison") {
            self.coordinator.answer(true)
        }

        Function("declineComparison") {
            self.coordinator.answer(false)
        }

        Function("cancelPairing") {
            self.coordinator.cancel()
        }

        Function("forgetPairing") { (peer: String) -> String in
            var list = self.loadMacs()
            list.removeAll(where: { $0.peer == peer })
            self.persist(list)
            return "{\"ok\":true}"
        }

        Function("resetPairings") { () -> String in
            self.persist(PairedMacs.reset())
            DeviceIdentity.forget()
            self.coordinator.cancel()
            return "{\"ok\":true}"
        }
    }

    // MARK: - Engine management (canonical, native-owned)

    static func handleCall(_ request: String) -> String {
        EngineBoundary.handleCall(request, deviceName: UIDevice.current.name)
    }

    // MARK: - Store (this module only; no legacy migration)

    func loadMacs() -> [PairedMac] {
        storeQueue.sync {
            if let cachedMacs { return cachedMacs }
            let text = UserDefaults.standard.string(forKey: PairedMacs.storageKey)
            let list = PairedMacs.decode(text)
            cachedMacs = list
            return list
        }
    }

    func persist(_ list: [PairedMac]) {
        storeQueue.sync {
            cachedMacs = list
            UserDefaults.standard.set(PairedMacs.encode(list), forKey: PairedMacs.storageKey)
        }
    }

    // MARK: - Native scanner seam (future; no JS)

    /// Starts one QR redemption from a natively scanned link. Called by the
    /// future native scanner, never by JavaScript. The secret is wiped in
    /// `defer`; only a verified + accepted outcome persists.
    func startNativePairing(link: EmbeddedPairLink, selectedPeer: String?) {
        var mutableLink = link
        defer { EmbeddedPairLink.wipe(&mutableLink.secret) }
        coordinator.start(link: mutableLink, selectedPeer: selectedPeer, existing: loadMacs(),
                          environmentID: { "appshare-\($0)" },
                          deviceName: UIDevice.current.name,
                          deviceModel: Self.deviceModel(),
                          open: { link in
                              try? await SessionDialer.openPairingChannel(
                                  link: link, queue: NetworkEngine.queue)
                          },
                          onVerified: { [weak self] result in
                              guard let self else { return }
                              switch result {
                              case .success(let verified):
                                  let current = self.loadMacs()
                                  // Re-check the saved conflict under the store
                                  // lock: another pairing may have landed first.
                                  if PairedMacs.conflicts(peer: verified.peer,
                                                          fingerprint: link.fingerprint,
                                                          in: current) {
                                      return
                                  }
                                  self.persist(PairedMacs.saving(verified.mac, in: current))
                              case .failure:
                                  break
                              }
                          })
    }

    private static func deviceModel() -> String? {
        var system = utsname()
        uname(&system)
        let machine = withUnsafeBytes(of: system.machine) { bytes -> String? in
            let data = Data(bytes)
            return String(data: data.prefix(while: { $0 != 0 }), encoding: .ascii)
        }
        return machine
    }
}
