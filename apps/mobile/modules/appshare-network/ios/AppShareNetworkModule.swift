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
//   Replies are projected per operation. `dial`/`close`/`serve`/
//   `claimIngress`/`unserve` return `not-allowed` without touching the engine.
// - `getMacs()`: the chooser list. Stable IDs and labels only.
// - `pairingState()`: the UI-safe pairing phase for the native compare card
//   (`idle`/`waiting`/`comparing`/`failed`/`succeeded`, the six-digit code,
//   the Mac name, a safe error). Diagnostics only. No secrets, tokens, URLs
//   or key material.
// - `forgetPairing(peer:)`, `resetPairings()`: record removal (reset also
//   forgets the device key and cancels any attempt). A forget naming the
//   live attempt's peer cancels it first: a forget beats an in-flight pair.
//
// There is deliberately no JS answer or cancel path: the person's answer
// and dismissal are native-only, through the single-use prompt ID
// (`currentCard()` / `answerCard(prompt:accepted:)` /
// `dismissCard(attempt:)`). The prompt ID never crosses this boundary, and
// a stale ID or a stale attempt answers and dismisses nothing.
//
// QR intake is native-only: there is deliberately no function taking a
// pairing URL. The future native scanner passes a parsed `EmbeddedPairLink`
// straight into `startNativePairing(link:selectedPeer:)` (in-process; the
// secret is wiped in `defer` at every scope it crosses). No caller exists yet:
// until the scanner lane lands, pairing cannot start and `pairingState`
// stays `idle`. Typed-code (PAKE) redemption is not offered: the UI must not
// offer it until a later round lands it.
//
// One serialized ownership boundary: every store read-modify-write (save,
// forget, reset, load), every UI-success publication and every result
// observation runs on `boundary`, fenced by the coordinator generation. A
// cancel/reset/forget that lands before the fence drops the stale outcome:
// no save, no success card, and the attempt-scoped observer settles
// `cancelled`. `startNativePairing` also runs its cancel-old, generation
// bump, store snapshot and label read here, and the pairing open checks the
// attempt and mints the key atomically in the same section, so a reset that
// lands first cannot be followed by a late mint. Lock order is always
// boundary → coordinator → DeviceIdentity, never the reverse.
//
// Secrets stay native: identity, dial/close tokens and the raw QR secret
// never cross this boundary. This file is a thin adapter; all logic lives in
// the simulator-SDK-typechecked files beside it.

public final class AppShareNetworkModule: Module {
    /// The single serialized ownership boundary for the store and for UI
    /// success. All `cachedMacs` access happens here.
    private let boundary = DispatchQueue(label: "dev.appshare.network-boundary")
    private var cachedMacs: [PairedMac]?
    private var didReconcileRestore = false
    private let coordinator = PairingCoordinator()

    public func definition() -> ModuleDefinition {
        Name("AppShareNetwork")

        AsyncFunction("call") { (request: String, promise: Promise) in
            let reply = EngineBoundary.handleCall(request, deviceName: UIDevice.current.name)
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

        Function("forgetPairing") { (peer: String) -> String in
            self.boundary.sync {
                var list = self.loadLocked()
                list.removeAll(where: { $0.peer == peer })
                self.persistLocked(list)
                // A forget beats an in-flight pair to the same Mac: if the
                // live attempt targets this peer, cancel it so it can neither
                // save nor flip the card after the forget.
                if self.coordinator.livePeer == peer {
                    let killed = self.coordinator.latestAttempt
                    self.coordinator.cancel()
                    self.settleResultLocked(for: killed, reply: NetworkPairing.safeError("cancelled"))
                }
            }
            return "{\"ok\":true}"
        }

        Function("resetPairings") { () -> String in
            self.boundary.sync {
                let killed = self.coordinator.latestAttempt
                self.persistLocked(PairedMacs.reset())
                self.coordinator.cancel()
                // Inside the same boundary: a start that lands after this
                // point snapshots the cleared store, and key creation is
                // checked and minted atomically with currency, so the
                // forgotten key can never serve a new attempt.
                DeviceIdentity.forget()
                self.settleResultLocked(for: killed, reply: NetworkPairing.safeError("cancelled"))
            }
            return "{\"ok\":true}"
        }
    }

    // MARK: - Store (single boundary; no legacy migration)

    private func loadMacs() -> [PairedMac] {
        boundary.sync { loadLocked() }
    }

    /// Reads the store, clearing pins whose key is provably gone (a restore
    /// from a backup: the ThisDeviceOnly key did not travel, `knownMissing`).
    /// Runs once; later loads use the cache.
    private func loadLocked() -> [PairedMac] {
        if let cachedMacs { return cachedMacs }
        var list = PairedMacs.decode(UserDefaults.standard.string(forKey: PairedMacs.storageKey))
        if !didReconcileRestore {
            didReconcileRestore = true
            if !list.isEmpty && DeviceIdentity.knownMissing() {
                list = []
            }
        }
        persistLocked(list)
        cachedMacs = list
        return list
    }

    private func persistLocked(_ list: [PairedMac]) {
        UserDefaults.standard.set(PairedMacs.encode(list), forKey: PairedMacs.storageKey)
        cachedMacs = list
    }

    // MARK: - Verified-save fence (the boundary)

    private func handleVerified(_ result: Result<VerifiedPairing, NetworkPairing.Failure>, attempt: Int) {
        boundary.sync {
            guard coordinator.isCurrent(attempt) else { return }
            switch result {
            case .success(let verified):
                guard let fp = Base64URL.decode(verified.mac.fingerprint), fp.count == 32 else {
                    coordinator.publishOutcome(success: false, error: "invalid-request")
                    settleResultLocked(for: attempt, reply: NetworkPairing.safeError("invalid-request"))
                    coordinator.retirePeer(attempt)
                    return
                }
                var list = loadLocked()
                if PairedMacs.conflicts(peer: verified.peer, fingerprint: fp, in: list) {
                    coordinator.publishOutcome(success: false, error: "identity-mismatch")
                    settleResultLocked(for: attempt, reply: NetworkPairing.safeError("identity-mismatch"))
                    coordinator.retirePeer(attempt)
                    return
                }
                list = PairedMacs.saving(verified.mac, in: list)
                persistLocked(list)
                coordinator.publishOutcome(success: true, error: nil)
                // Resolve-once, after the durable save: the safe envelope.
                settleResultLocked(for: attempt, reply: NetworkPairing.safeReply(verified))
                coordinator.retirePeer(attempt)
            case .failure(let failure):
                let code = NetworkPairing.safeCode(failure)
                coordinator.publishOutcome(success: false, error: code)
                settleResultLocked(for: attempt, reply: NetworkPairing.safeError(code))
                coordinator.retirePeer(attempt)
            }
        }
    }

    // MARK: - Attempt-scoped result observation (resolve-once)

    /// Observers waiting on one attempt's terminal outcome, called on the
    /// boundary with the safe reply (envelope or code) exactly once. A
    /// superseded, forgotten or reset attempt settles `cancelled` instead of
    /// hanging. Handlers must not call back into the module synchronously.
    private var resultObservers: [Int: (String) -> Void] = [:]

    /// Fires and removes the observer for `attempt`, if one is still
    /// installed. Must be called on `boundary`.
    private func settleResultLocked(for attempt: Int, reply: String) {
        guard let handler = resultObservers.removeValue(forKey: attempt) else { return }
        handler(reply)
    }

    // MARK: - Native scanner seam (future; no JS, no caller yet)

    /// Starts one QR redemption from a natively scanned link. Planned
    /// scanner entry point: currently nothing calls it, so pairing cannot
    /// start and the card stays `idle`. Returns the attempt number. The
    /// secret is wiped in `defer`; only a verified + accepted outcome reaches
    /// `handleVerified`, which saves under the single boundary. The whole
    /// start (cancel-old, generation bump, store snapshot, label read) runs
    /// on the boundary, and the pairing open checks the attempt and mints
    /// the key atomically in the same section, so a reset that lands first
    /// cannot be followed by a late mint.
    ///
    /// - `onResult`: resolve-once observation for the attempt, called on the
    ///   boundary with the safe reply (the envelope after the durable save,
    ///   or a safe code) exactly once. A superseded, forgotten or reset
    ///   attempt settles `cancelled`. No raw QR, secret, token or key
    ///   material crosses here — the reply is the safe envelope or a code.
    @discardableResult
    func startNativePairing(link: EmbeddedPairLink, selectedPeer: String?,
                            onResult: @escaping (String) -> Void = { _ in }) -> Int {
        var mutableLink = link
        defer { EmbeddedPairLink.wipe(&mutableLink.secret) }
        return boundary.sync {
            let superseded = self.coordinator.latestAttempt
            let label = self.labelLocked(for: mutableLink.node, selected: selectedPeer)
            let existing = self.loadLocked()
            let attempt = self.coordinator.start(link: mutableLink, selectedPeer: selectedPeer, existing: existing,
                                                 environmentID: { "appshare-\($0)" },
                                                 deviceName: UIDevice.current.name,
                                                 deviceModel: Self.deviceModel(),
                                                 macLabel: label,
                                                 open: { [weak self] link, attempt in
                                                     guard let self else { throw DialError.cancelled }
                                                     do {
                                                         return try await SessionDialer.openPairingChannel(
                                                             link: link, queue: NetworkEngine.queue,
                                                             mintIdentity: { [weak self] in
                                                                 guard let self else { throw DialError.cancelled }
                                                                 return try self.boundary.sync {
                                                                     // Atomic with reset/forget/replace: the
                                                                     // currency check and the mint share one
                                                                     // critical section.
                                                                     guard self.coordinator.isCurrent(attempt) else {
                                                                         throw DialError.cancelled
                                                                     }
                                                                     do {
                                                                         return try DeviceIdentity.loadOrCreate()
                                                                     } catch {
                                                                         throw DialError.identityUnavailable
                                                                     }
                                                                 }
                                                             })
                                                     } catch is CancellationError {
                                                         throw CancellationError()
                                                     } catch let error as DialError {
                                                         // Typed failures keep their codes
                                                         // (`timeout`, `cancelled`,
                                                         // `bridge-unavailable`,
                                                         // `identity-unavailable`) instead
                                                         // of collapsing to `not-paired`.
                                                         throw error
                                                     } catch {
                                                         return nil
                                                     }
                                                 },
                                                 onVerified: { [weak self] result, attempt in
                                                     self?.handleVerified(result, attempt: attempt)
                                                 })
            // A replacement supersedes whatever was live: settle its observer
            // instead of hanging it. Already-settled attempts are no-ops.
            if superseded != attempt {
                self.settleResultLocked(for: superseded, reply: NetworkPairing.safeError("cancelled"))
            }
            self.resultObservers[attempt] = onResult
            return attempt
        }
    }

    // MARK: - Native card authority (Swift-only; the T2 screen calls these)

    /// The live card with its answer ID, read atomically. Nil unless a
    /// decision is installed.
    func currentCard() -> PairingCoordinator.DisplayedCard? {
        boundary.sync { coordinator.displayedCard() }
    }

    /// Answers the installed card through its single-use prompt ID. Stale
    /// IDs answer nothing and report false.
    @discardableResult
    func answerCard(prompt: UInt64, accepted: Bool) -> Bool {
        boundary.sync { coordinator.answer(prompt: prompt, accepted: accepted) }
    }

    /// Dismisses the card bound to the originating attempt, settling its
    /// observer `cancelled`. A stale dismiss reports false and changes
    /// nothing.
    @discardableResult
    func dismissCard(attempt: Int) -> Bool {
        boundary.sync {
            guard coordinator.cancelIfCurrent(attempt) else { return false }
            settleResultLocked(for: attempt, reply: NetworkPairing.safeError("cancelled"))
            return true
        }
    }

    /// The card label for a peer: the saved name when known, else the
    /// selected id, else the node. Labels only, never authorization.
    private func labelLocked(for node: String, selected: String?) -> String {
        if let saved = (cachedMacs ?? []).first(where: { $0.peer == node }), !saved.name.isEmpty {
            return saved.name
        }
        return selected ?? node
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
