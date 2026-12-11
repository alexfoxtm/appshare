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
//   (`idle`/`waiting`/`comparing`/`failed`/`succeeded`, plus a safe error).
//   Diagnostics only: digits, label and prompt ID stay native. No secrets,
//   tokens, URLs or key material.
// - `forgetPairing(peer:)`, `resetPairings()`: record removal (reset also
//   forgets the device key and cancels any attempt). A forget naming the
//   live attempt's peer cancels it first: a forget beats an in-flight pair.
//
// There is deliberately no JS answer or cancel path: the person's answer
// and dismissal are native-only, through the single-use prompt ID
// (`currentCard()` / `answerCard(prompt:accepted:)` /
// `dismissCard(attempt:)`) and the per-attempt card push
// (`observeCard(for:onUpdate:)` / `unobserveCard(for:)`). The prompt ID
// never crosses this boundary, and a stale ID or a stale attempt answers
// and dismisses nothing.
//
// QR intake is native-only: there is deliberately no function taking a
// pairing URL. The native scanner passes a parsed `EmbeddedPairLink`
// straight into `startNativePairing(link:selectedPeer:)` (in-process; the
// secret is wiped in `defer` at every scope it crosses). The Route A entry is
// `scanAndPair`: one fresh screen and model bound to the caller's anchor,
// gated by `AppSharePairingEnabled` + `NSCameraUsageDescription` before any
// UI or camera exists, resolving once with the safe envelope after the sheet
// has detached. A second overlapping call resolves `busy` before reading,
// answering or cancelling another attempt. The flag
// stays absent in every committed config, so until an owner enables a local
// test build the entry resolves `pairing-unavailable` and pairing cannot
// start. Typed-code (PAKE) redemption is not offered: the UI must not offer
// it until a later round lands it.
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
    private static let storeBoundary = DispatchQueue(label: "dev.appshare.network-boundary")
    private var boundary: DispatchQueue { Self.storeBoundary }
    private var cachedMacs: [PairedMac]?
    private var didReconcileRestore = false
    private let coordinator = PairingCoordinator()

    public func definition() -> ModuleDefinition {
        Name("AppShareNetwork")

        View(AppSharePairingAnchorView.self) {
            ViewName("PairingAnchor")
        }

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
            // Diagnostics only: phase and safe error. Digits, label and
            // prompt ID stay native (see `currentCard()`); they never enter
            // a JS-visible projection.
            let state = self.coordinator.snapshot()
            let object: [String: Any] = [
                "phase": state.phase.rawValue,
                "error": state.error as Any,
            ]
            let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
            return String(data: data, encoding: .utf8) ?? "{}"
        }

        Function("isPairingAvailable") { () -> Bool in
            // Synchronous, configuration-only: the Route A off switch plus
            // the TCC description. No camera, no UI, no presentation.
            self.pairingAvailable()
        }

        AsyncFunction("scanAndPair") { (options: [String: Any]?, promise: Promise) in
            // Route A entry: re-checks the same gate before constructing any
            // UI or touching the camera, then presents one fresh screen +
            // model per call and resolves once with the safe envelope JSON
            // (or safe-error JSON). Never rejects; never takes a URL.
            self.startPairingPresentation(options: options, promise: promise)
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
                    self.settleCardLocked(for: killed, succeeded: false, code: "cancelled")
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
                self.settleCardLocked(for: killed, succeeded: false, code: "cancelled")
            }
            return "{\"ok\":true}"
        }
    }

    // MARK: - Store (single boundary; no legacy migration)

    // Cold Home entry needs the exact saved owner even before getMacs has run.
    // Publish the existing canonical snapshot in memory without repairing the store.
    static func savedHomeOwner(macId: String) async -> PairedMacs.Authorization? {
        await withCheckedContinuation { continuation in
            storeBoundary.async {
                let persisted = UserDefaults.standard.string(forKey: PairedMacs.storageKey)
                let records = PairedMacs.decode(persisted)
                guard records.filter({ $0.macID == macId }).count == 1,
                      !DeviceIdentity.knownMissing() else {
                    continuation.resume(returning: nil)
                    return
                }
                _ = PairedMacs.encode(records)
                let owner = PairedMacs.captureAuthorizations().first { $0.record.macID == macId }
                continuation.resume(returning: owner)
            }
        }
    }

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
                    settleCardLocked(for: attempt, succeeded: false, code: "invalid-request")
                    coordinator.retirePeer(attempt)
                    return
                }
                var list = loadLocked()
                if PairedMacs.conflicts(peer: verified.peer, fingerprint: fp, in: list) {
                    coordinator.publishOutcome(success: false, error: "identity-mismatch")
                    settleResultLocked(for: attempt, reply: NetworkPairing.safeError("identity-mismatch"))
                    settleCardLocked(for: attempt, succeeded: false, code: "identity-mismatch")
                    coordinator.retirePeer(attempt)
                    return
                }
                list = PairedMacs.saving(verified.mac, in: list)
                persistLocked(list)
                coordinator.publishOutcome(success: true, error: nil)
                // Resolve-once, after the durable save: the safe envelope.
                settleResultLocked(for: attempt, reply: NetworkPairing.safeReply(verified))
                settleCardLocked(for: attempt, succeeded: true, code: nil)
                coordinator.retirePeer(attempt)
            case .failure(let failure):
                let code = NetworkPairing.safeCode(failure)
                coordinator.publishOutcome(success: false, error: code)
                settleResultLocked(for: attempt, reply: NetworkPairing.safeError(code))
                settleCardLocked(for: attempt, succeeded: false, code: code)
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

    // MARK: - Native card event observation (push, per attempt)

    /// Card and terminal pushes for the concurrent scanner writer.
    /// `.card` carries the atomic displayed card (digits, label, single-use
    /// prompt, originating attempt); it may repeat with a fresh prompt when
    /// the one bounded busy retry re-asks. `.terminal` fires exactly once
    /// per observed attempt and then the observer is removed. Handlers run
    /// on `boundary` and must hop to the UI thread; they must not call back
    /// into the module synchronously.
    enum PairingCardUpdate: Equatable {
        case card(PairingCoordinator.DisplayedCard)
        case terminal(succeeded: Bool, code: String?)
    }

    /// Card observers by attempt, plus the latest pushed card per attempt so
    /// a registration racing the install still learns the live card.
    /// Boundary-owned only.
    private var cardObservers: [Int: (PairingCardUpdate) -> Void] = [:]
    private var lastCard: [Int: PairingCoordinator.DisplayedCard] = [:]

    /// Guards the one safe sink installation (T1-R3 B1, R2-hardened).
    /// Install and read share the coordinator's own lock
    /// (`setCardSinkIfAbsent(_:)` / `decide`): `ensureCardSink` runs both on
    /// `boundary` (from `startNativePairing`) and on arbitrary caller threads
    /// (from `observeCard`), and the install below takes no second lock, so
    /// no thread can observe a half-published closure.
    private func ensureCardSink() {
        _ = coordinator.setCardSinkIfAbsent { [weak self] card in
            guard let self else { return }
            self.boundary.async {
                // Ownership before caching: a callback queued behind a
                // retirement or cleanup drops entirely instead of reinserting
                // the retired attempt's comparison data for a later observer.
                guard self.coordinator.isCurrent(card.attempt) else { return }
                self.lastCard[card.attempt] = card
                guard let handler = self.cardObservers[card.attempt] else { return }
                handler(.card(card))
            }
        }
    }

    /// Observes one attempt's card and terminal pushes. If the card already
    /// installed, the current card is delivered synchronously before return.
    /// Replaces any previous observer for the attempt. Pair with
    /// `unobserveCard(for:)` when the presentation goes away.
    func observeCard(for attempt: Int, onUpdate: @escaping (PairingCardUpdate) -> Void) {
        ensureCardSink()
        boundary.sync {
            cardObservers[attempt] = onUpdate
            if let card = lastCard[attempt], coordinator.isCurrent(attempt) {
                onUpdate(.card(card))
            }
        }
    }

    /// Cancels a card observation. Terminal delivery already removes the
    /// observer; call this when the presentation goes away early.
    func unobserveCard(for attempt: Int) {
        boundary.sync {
            cardObservers.removeValue(forKey: attempt)
            lastCard.removeValue(forKey: attempt)
        }
    }

    /// Delivers a terminal card push and drops all state for `attempt`.
    /// Must be called on `boundary`.
    private func settleCardLocked(for attempt: Int, succeeded: Bool, code: String?) {
        guard let handler = cardObservers.removeValue(forKey: attempt) else {
            lastCard.removeValue(forKey: attempt)
            return
        }
        lastCard.removeValue(forKey: attempt)
        handler(.terminal(succeeded: succeeded, code: code))
    }

    // MARK: - Native scanner boundary

    /// Starts QR redemption from a natively scanned link and returns the attempt
    /// number. The secret is wiped in `defer`; only a verified + accepted outcome reaches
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
            self.ensureCardSink()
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
                                                             link: link,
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
            // A replacement supersedes whatever was live: settle its observers
            // instead of hanging them. Settling a finished attempt is a
            // no-op, so no condition is needed.
            self.settleResultLocked(for: superseded, reply: NetworkPairing.safeError("cancelled"))
            self.settleCardLocked(for: superseded, succeeded: false, code: "cancelled")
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
    /// observers `cancelled`. A stale dismiss (a replaced, forgotten, reset
    /// or already terminal attempt) reports false and changes nothing — it
    /// never clears a completed result.
    @discardableResult
    func dismissCard(attempt: Int) -> Bool {
        boundary.sync {
            guard coordinator.cancelIfCurrent(attempt) else { return false }
            settleResultLocked(for: attempt, reply: NetworkPairing.safeError("cancelled"))
            settleCardLocked(for: attempt, succeeded: false, code: "cancelled")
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

    @MainActor lazy var pairingPresentation = PairingPresentationSlot()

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
