import CoreFoundation
import ExpoModulesCore
import Foundation
import UIKit

// The Expo boundary for the Apple network bridge. All surfaces are safe:
//
// - `call(request)` accepts status, stop and logout only. Native code builds
//   the canonical engine request. Sign-in owns start and login. No pairing
//   message, bridge or remote route is accessible through this function.
// - `getMacs()`: the chooser list. Stable IDs and labels only.
// - `signIn(requestId)` / `cancelSignIn(requestId)`: native-owned interactive
//   sign-in. JS names one opaque request ID, never a URL; the login URL stays
//   native and only a safe phase (`connected`/`opened`/`waiting`/`cancelled`/
//   `backgrounded`) or safe error returns. The browser opens only for that
//   exact live request while the app is active.
// - `pairingState()`: the UI-safe pairing phase for the native compare card
//   (`idle`/`waiting`/`comparing`/`failed`/`succeeded`, plus a safe error).
//   Diagnostics only: digits, label and prompt ID stay native. No secrets,
//   tokens, URLs or key material.
// - `forgetPairing(peer:)`, `resetPairings()`: record removal (reset also
//   forgets the device key and cancels any attempt). A forget naming the
//   live attempt's peer cancels it first: a forget beats an in-flight pair.
//
// There is deliberately no JS answer path: the person's answer is
// native-only, through the single-use prompt ID (`currentCard()` /
// `answerCard(prompt:accepted:)` / `dismissCard(attempt:)`) and the
// per-attempt card push (`observeCard(for:onUpdate:)` /
// `unobserveCard(for:)`). The one JS cancel is request-scoped
// (`cancelPairing(requestId)`): it can end only the presentation admitted
// for that exact non-secret ID, never a replacement or a Home pairing. The
// prompt ID never crosses this boundary, and a stale ID or a stale attempt
// answers and dismisses nothing.
//
// QR intake is native-only: there is deliberately no function taking a
// pairing URL. The native scanner passes a parsed `EmbeddedPairLink`
// straight into `startNativePairing` (in-process; the secret is wiped in
// `defer` at every scope it crosses). The Route A entry is
// `scanAndPair`: one fresh screen and model bound to the caller's anchor,
// gated by `AppSharePairingEnabled` + `NSCameraUsageDescription` before any
// UI or camera exists, resolving once with the safe envelope after the sheet
// has detached. Its required non-secret `requestId` names the one admitted
// presentation: `cancelPairing(requestId)` is remembered even before the
// screen is presented and can never reach a later request, a replacement or
// a Home pairing. A second overlapping call resolves `busy` before reading,
// answering or cancelling another attempt. The flag
// stays absent in every committed config, so until an owner enables a local
// test build the entry resolves `pairing-unavailable` and pairing cannot
// start. Typed-code (PAKE) redemption is not offered: the UI must not offer
// it until a later round lands it.
//
// One serialized ownership boundary: every store read-modify-write (save,
// forget, reset, load), every UI-success publication and every result
// observation runs on `boundary`, fenced by Expo module ownership and the
// coordinator generation. Retirement or cancel/reset/forget before the
// fence drops the stale outcome:
// no save, no success card, and the attempt-scoped observer settles
// `cancelled`. The admitted request is bound to its exact attempt here, so a
// request cancel or a removal revision that wins the race revokes the
// attempt before any durable save, while an already committed result stays.
// `startNativePairing` also runs its cancel-old, generation bump, store
// snapshot and label read here, and the pairing open checks the attempt and
// mints the key atomically in the same section, so a reset that lands first
// cannot be followed by a late mint. Lock order is always boundary →
// coordinator → DeviceIdentity, never the reverse.
//
// Secrets stay native: identity, dial/close tokens and the raw QR secret
// never cross this boundary. This file is a thin adapter; all logic lives in
// the simulator-SDK-typechecked files beside it.

public final class AppShareNetworkModule: Module {
    private var boundary: DispatchQueue { PairedMacs.store.boundary }
    // Set by the Expo lifetime hooks, on the shared store boundary.
    private static weak var pairingOwner: AppShareNetworkModule?
    private let coordinator = PairingCoordinator()
    let homeRequests = HomeRequests()
    let pairingRequests = NetworkPairingRequests()
    /// Native-owned interactive sign-in. The engine's login URL lives only
    /// inside this driver; JS sees an opaque request ID and a safe phase.
    let signIn = NetworkSignIn()
    /// The one live attempt and the exact request that started it.
    /// Boundary-owned: set with the start, read by the request cancel, checked
    /// before the durable save, cleared at every terminal path. At most one
    /// attempt is live, so a stale request can never name a successor.
    private var liveAttempt: (attempt: Int, request: String)?

    private func endPresentations() {
        homeRequests.cancel(end: true)
        pairingRequests.end()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            PairingPresentationSlot.shared.activePairing?.cancelIfOwned(by: self)
        }
    }

    /// Request-scoped cancel from JS. The ID is remembered even when the scan
    /// has not reached the main queue yet, so a cancel that wins the race
    /// refuses the later admission instead of being dropped. It only ever
    /// ends this module's own Network presentation for that exact ID: a
    /// replacement, a retired request and any Home pairing are untouched.
    /// Revocation runs on the same serial boundary as the start and the
    /// verified save, before this returns to JS: a cancel that wins leaves
    /// nothing written and settles once as cancelled, while a save that
    /// already committed is preserved. The main-queue hop below is only the
    /// UIKit half.
    func cancelNetworkPairing(_ requestId: String) {
        guard pairingRequests.cancel(requestId) else { return }
        boundary.sync {
            guard ownsPairingLocked, let live = liveAttempt, live.request == requestId else { return }
            _ = dismissCardLocked(for: live.attempt)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            PairingPresentationSlot.shared.activePairing?.cancelIfOwned(by: self, requestId: requestId)
        }
    }

    private let discoveryLock = NSLock()
    private var discoveries: [String: HomeDiscoveryObservation] = [:]
    private var discoveryClosed = false

    public func definition() -> ModuleDefinition {
        Name("AppShareNetwork")
        Events("onHomeDiscovery")

        Function("startHomeDiscovery") { [weak self] () -> String in
            self?.startHomeDiscovery() ?? ""
        }
        Function("stopHomeDiscovery") { [weak self] (token: String) in
            guard let self else { return }
            discoveryLock.withLock { self.discoveries[token] = nil }
        }

        OnAppContextDestroys { [weak self] in
            self?.endPresentations()
            self?.closeDiscovery()
            self?.signIn.cancelAll()
        }

        OnCreate { [weak self] in
            guard let self else { return }
            self.boundary.sync {
                let previous = Self.pairingOwner
                Self.pairingOwner = self
                if let previous, previous !== self {
                    previous.endPresentations()
                    previous.closeDiscovery()
                    previous.signIn.cancelAll()
                    if previous.coordinator.livePeer != nil { previous.cancelPairingLocked() }
                }
            }
            self.signIn.restoreOnActivation()
        }

        OnDestroy { [weak self] in
            guard let self else { return }
            self.endPresentations()
            self.closeDiscovery()
            self.signIn.cancelAll()
            self.boundary.sync {
                guard self.ownsPairingLocked else { return }
                Self.pairingOwner = nil
                if self.coordinator.livePeer != nil { self.cancelPairingLocked() }
            }
        }

        View(AppSharePairingAnchorView.self) {
            ViewName("PairingAnchor")
        }

        Function("isHomePairingAvailable") { HomeRequest.available }
        AsyncFunction("presentHomePairing") { (request: [String: Any], promise: Promise) in
            self.presentHome(request, promise: promise)
        }
        Function("cancelHomePairing") { (id: String) in self.homeRequests.cancel(id) }
        AsyncFunction("listHomeMacs") { (promise: Promise) in
            self.boundary.async {
                guard self.ownsPairingLocked else { promise.resolve(["status": "unavailable"]); return }
                promise.resolve(HomePairingStore.shared.list())
            }
        }
        AsyncFunction("forgetHomeMac") { (id: String, revision: String, promise: Promise) in
            self.boundary.async {
                guard self.ownsPairingLocked, MacID.isWellFormed(id), revision.utf8.count <= 96 else {
                    promise.resolve(["status": "stale"])
                    return
                }
                let status = HomePairingStore.shared.forget(id, revision) {
                    self.homeRequests.cancel()
                    if self.coordinator.livePeer != nil { self.cancelPairingLocked() }
                }
                if status == "forgotten" { self.pairingRequests.noteRemoval() }
                promise.resolve(["status": status])
            }
        }

        AsyncFunction("call") { (request: String, promise: Promise) in
            let op = try? AppShareNetworkPolicy.strictOp(request).get()
            if op == "stop" || op == "logout" {
                self.signIn.performEngineReset({
                    EngineBoundary.handleCall(request, deviceName: "")
                }, reply: { promise.resolve($0) })
            } else if op == "status" {
                NetworkEngine.queue.async {
                    promise.resolve(EngineBoundary.handleCall(request, deviceName: ""))
                }
            } else {
                // Interactive start and login belong to one foreground sign-in request.
                promise.resolve(AppShareNetworkPolicy.deny())
            }
        }

        AsyncFunction("signIn") { (requestId: String, promise: Promise) in
            self.signIn.begin(requestId: requestId) { reply in
                promise.resolve(Self.json(reply))
            }
        }

        Function("cancelSignIn") { (requestId: String) in
            self.signIn.cancel(requestId: requestId)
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

        Function("cancelPairing") { (requestId: String) in
            // Synchronous and request-scoped: it never answers a card, never
            // cancels a different request and never touches Home pairing.
            self.cancelNetworkPairing(requestId)
        }

        Function("forgetPairing") { (peer: String) -> String in
            self.boundary.sync {
                guard self.ownsPairingLocked else { return NetworkPairing.safeError("cancelled") }
                guard !peer.isEmpty else { return NetworkPairing.safeError("wrong-mac") }
                var list = self.loadLocked()
                list.removeAll(where: { $0.peer == peer })
                self.homeRequests.cancel()
                guard HomePairingStore.shared.networkWrite(list, peer: peer) else {
                    return NetworkPairing.safeError("identity-mismatch")
                }
                // A removal moves the store: an admission from before it can
                // no longer start or save against the post-removal list. A
                // fresh press after the removal admits under the new revision.
                self.pairingRequests.noteRemoval()
                // A forget beats an in-flight pair to the same Mac: if the
                // live attempt targets this peer, cancel it so it can neither
                // save nor flip the card after the forget.
                if self.coordinator.livePeer == peer {
                    self.cancelPairingLocked()
                }
                return "{\"ok\":true}"
            }
        }

        Function("resetPairings") { () -> String in
            self.boundary.sync {
                guard self.ownsPairingLocked else { return NetworkPairing.safeError("cancelled") }
                self.homeRequests.cancel()
                self.cancelPairingLocked()
                guard HomePairingStore.shared.reset() else { return NetworkPairing.safeError("identity-mismatch") }
                // Same removal fence as forget: an older admission cannot
                // start or save against the reset store.
                self.pairingRequests.noteRemoval()
                return "{\"ok\":true}"
            }
        }

#if DEBUG
        // r13 fake-Mac lane only (Debug builds): paste a home QR and pair with
        // the loopback test door. Absent from every Release build.
        AsyncFunction("debugPairTestMac") { (link: String, promise: Promise) in
            self.debugPairTestMac(link, promise: promise)
        }
        Function("debugForgetTestMac") {
            DebugTestMac.forget()
        }
#endif
    }

    private func startHomeDiscovery() -> String {
        guard let flag = Bundle.main.object(forInfoDictionaryKey: "AppShareMirrorLiveEnabled") as? NSNumber,
              CFGetTypeID(flag) == CFBooleanGetTypeID(), flag.boolValue else { return "" }
        let token = UUID().uuidString
        let observation = HomeDiscoveryObservation { [weak self] snapshot in
            guard let self, discoveryLock.withLock({ self.discoveries[token] != nil }) else { return }
            sendEvent("onHomeDiscovery", ["token": token, "phase": snapshot.phase.rawValue,
                                          "names": snapshot.names, "unnamedCount": snapshot.unnamedCount])
        }
        return discoveryLock.withLock {
            guard !discoveryClosed else { return "" }
            self.discoveries[token] = observation
            DispatchQueue.main.async { [weak self] in
                guard let self, UIApplication.shared.applicationState == .active else { return }
                // Stop and module replacement can win while this start is queued.
                let current = discoveryLock.withLock {
                    let current = self.discoveries[token]
                    current?.start(unlock: UIApplication.protectedDataDidBecomeAvailableNotification,
                                   resign: UIApplication.willResignActiveNotification)
                    return current
                }
                current?.refresh()
            }
            return token
        }
    }

    private func closeDiscovery() {
        discoveryLock.withLock {
            discoveryClosed = true
            discoveries.removeAll()
        }
    }

    // MARK: - Store (single boundary; no legacy migration)

    private func loadMacs() -> [PairedMac] {
        boundary.sync {
            guard ownsPairingLocked else { return [] }
            return HomePairingStore.shared.networkChooser()
        }
    }

    private func loadLocked() -> [PairedMac] {
        PairedMacs.store.loadLocked(identityKnownMissing: DeviceIdentity.knownMissing)
    }

    // MARK: - Verified-save fence (the boundary)

    private func handleVerified(_ result: Result<VerifiedPairing, NetworkPairing.Failure>, attempt: Int) {
        boundary.sync {
            guard ownsPairingLocked, coordinator.isCurrent(attempt) else { return }
            // The attempt commits only while the exact request that started
            // it is still admitted, uncancelled and at the admission's
            // removal revision. A cancel or forget/reset that won the race
            // settles once as cancelled and writes nothing; a committed
            // result was already retired with its request unbound, so this
            // fence never reaches it.
            guard let live = liveAttempt, live.attempt == attempt,
                  pairingRequests.admitsWork(live.request) else {
                if coordinator.cancelIfCurrent(attempt) {
                    if liveAttempt?.attempt == attempt { liveAttempt = nil }
                    settleResultLocked(for: attempt, reply: NetworkPairing.safeError("cancelled"))
                    settleCardLocked(for: attempt, succeeded: false, code: "cancelled")
                }
                return
            }
            switch result {
            case .success(let verified):
                guard let fp = Base64URL.decode(verified.mac.fingerprint), fp.count == 32 else {
                    coordinator.publishOutcome(success: false, error: "invalid-request")
                    settleResultLocked(for: attempt, reply: NetworkPairing.safeError("invalid-request"))
                    settleCardLocked(for: attempt, succeeded: false, code: "invalid-request")
                    retireLocked(attempt)
                    return
                }
                let list = loadLocked()
                if PairedMacs.conflicts(peer: verified.peer, fingerprint: fp, in: list) ||
                    !HomePairingStore.shared.networkWrite(PairedMacs.saving(verified.mac, in: list),
                                                          peer: nil, verified: verified) {
                    coordinator.publishOutcome(success: false, error: "identity-mismatch")
                    settleResultLocked(for: attempt, reply: NetworkPairing.safeError("identity-mismatch"))
                    settleCardLocked(for: attempt, succeeded: false, code: "identity-mismatch")
                    retireLocked(attempt)
                    return
                }
                coordinator.publishOutcome(success: true, error: nil)
                // Resolve-once, after the durable save: the safe envelope.
                settleResultLocked(for: attempt, reply: NetworkPairing.safeReply(verified))
                settleCardLocked(for: attempt, succeeded: true, code: nil)
                retireLocked(attempt)
            case .failure(let failure):
                let code = NetworkPairing.safeCode(failure)
                coordinator.publishOutcome(success: false, error: code)
                settleResultLocked(for: attempt, reply: NetworkPairing.safeError(code))
                settleCardLocked(for: attempt, succeeded: false, code: code)
                retireLocked(attempt)
            }
        }
    }

    /// Terminal bookkeeping for one attempt, on the boundary: retire it so a
    /// later dismissal cannot clear the outcome, and drop its request
    /// binding. Only the binding for this attempt is removed; a newer one is
    /// left alone.
    private func retireLocked(_ attempt: Int) {
        coordinator.retirePeer(attempt)
        if liveAttempt?.attempt == attempt { liveAttempt = nil }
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

    private func ensureCardSink() {
        _ = coordinator.setCardSinkIfAbsent { [weak self] card in
            guard let self else { return }
            self.boundary.async {
                // Ownership before caching: a callback queued behind a
                // retirement or cleanup drops entirely instead of reinserting
                // the retired attempt's comparison data for a later observer.
                guard self.ownsPairingLocked, self.coordinator.isCurrent(card.attempt) else { return }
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
        boundary.sync {
            guard ownsPairingLocked, coordinator.isCurrent(attempt) else { return }
            cardObservers[attempt] = onUpdate
            if let card = lastCard[attempt] {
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

    private func cancelPairingLocked() {
        let killed = coordinator.latestAttempt
        coordinator.cancel()
        if liveAttempt?.attempt == killed { liveAttempt = nil }
        settleResultLocked(for: killed, reply: NetworkPairing.safeError("cancelled"))
        settleCardLocked(for: killed, succeeded: false, code: "cancelled")
    }

    // MARK: - Native scanner boundary

    private var ownsPairingLocked: Bool { Self.pairingOwner === self }

    func ownsPairingPresentation() -> Bool {
        boundary.sync { ownsPairingLocked }
    }

    /// Starts QR redemption from a natively scanned link and returns the attempt
    /// number, or nil when the Expo module is no longer current. The secret is
    /// wiped in `defer`; only a verified + accepted outcome reaches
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
    func startNativePairing(link: EmbeddedPairLink, selectedPeer: String?, requestId: String,
                            onResult: @escaping (String) -> Void = { _ in }) -> Int? {
        var mutableLink = link
        defer { EmbeddedPairLink.wipe(&mutableLink.secret) }
        return boundary.sync {
            guard ownsPairingLocked else { return nil }
            // A cancel or a forget/reset that landed since admission refuses
            // the start: no fresh generation against the post-removal store,
            // and no attempt a stale request could still reach.
            guard pairingRequests.admitsWork(requestId) else { return nil }
            let superseded = self.coordinator.latestAttempt
            self.ensureCardSink()
            let existing = self.loadLocked()
            // Saved over Wi-Fi: refuse before the open, so the Mac never trusts
            // a phone whose save would then fail.
            let saved: NetworkPairing.Failure? = switch HomePairingStore.shared.saved(
                pin: mutableLink.fingerprint, peer: mutableLink.node) {
            case .duplicate: .duplicate
            case .continuity: .rePairRequired
            default: nil
            }
            let name = existing.first { $0.peer == mutableLink.node }?.name
            let label = name.flatMap { $0.isEmpty ? nil : $0 } ?? selectedPeer ?? mutableLink.node
            let attempt = self.coordinator.start(link: mutableLink, selectedPeer: selectedPeer, existing: existing,
                                                 saved: saved,
                                                 environmentID: { "appshare-\($0)" },
                                                 deviceName: UIDevice.current.name,
                                                 deviceModel: Self.deviceModel(),
                                                 macLabel: label,
                                                 open: { [weak self] link, attempt in
                                                     guard let self else { throw DialError.cancelled }
                                                     #if DEBUG
                                                     // r13 fake-Mac lane only: a pasted home QR pairs
                                                     // with the loopback test door; every other link
                                                     // takes the production engine dial below.
                                                     if let channel = try await DebugTestMac.openPairingChannel(
                                                         module: self, link: link, attempt: attempt) {
                                                         return channel
                                                     }
                                                     #endif
                                                     do {
                                                         return try await SessionDialer.openPairingChannel(
                                                             link: link,
                                                             mintIdentity: { [weak self] in
                                                                 guard let self else { throw DialError.cancelled }
                                                                 return try self.boundary.sync {
                                                                     // Atomic with reset/forget/replace: the
                                                                     // currency check and the mint share one
                                                                     // critical section.
                                                                     guard self.ownsPairingLocked,
                                                                           self.coordinator.isCurrent(attempt) else {
                                                                         throw DialError.cancelled
                                                                     }
                                                                     do {
                                                                         return try DeviceIdentity.loadOrCreate(
                                                                             beforeCreate: HomePairingStore.shared.checkCreation)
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
            // Bind the request to this exact attempt in the same boundary
            // section that started it: the cancel and the save fence read it
            // here, never a recycled tag or a successor.
            self.liveAttempt = (attempt, requestId)
            return attempt
        }
    }

    // MARK: - Native card authority (Swift-only; the T2 screen calls these)

    /// The live card with its answer ID, read atomically. Nil unless a
    /// decision is installed.
    func currentCard() -> PairingCoordinator.DisplayedCard? {
        boundary.sync { ownsPairingLocked ? coordinator.displayedCard() : nil }
    }

    /// Answers the installed card through its single-use prompt ID. Stale
    /// IDs answer nothing and report false.
    @discardableResult
    func answerCard(prompt: UInt64, accepted: Bool) -> Bool {
        boundary.sync { ownsPairingLocked && coordinator.answer(prompt: prompt, accepted: accepted) }
    }

    /// Dismisses the card bound to the originating attempt, settling its
    /// observers `cancelled`. A stale dismiss (a replaced, forgotten, reset
    /// or already terminal attempt) reports false and changes nothing — it
    /// never clears a completed result.
    @discardableResult
    func dismissCard(attempt: Int) -> Bool {
        boundary.sync { dismissCardLocked(for: attempt) }
    }

    /// The body of `dismissCard` for callers already on `boundary` (the
    /// request cancel), where a nested `sync` would deadlock.
    @discardableResult
    private func dismissCardLocked(for attempt: Int) -> Bool {
        guard ownsPairingLocked, coordinator.cancelIfCurrent(attempt) else { return false }
        if liveAttempt?.attempt == attempt { liveAttempt = nil }
        settleResultLocked(for: attempt, reply: NetworkPairing.safeError("cancelled"))
        settleCardLocked(for: attempt, succeeded: false, code: "cancelled")
        return true
    }

    /// Byte-stable JSON for the safe sign-in envelope. The URL is never part
    /// of the dictionary passed here.
    private static func json(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]))
            ?? Data("{\"ok\":false}".utf8)
        return String(data: data, encoding: .utf8) ?? "{\"ok\":false}"
    }

#if DEBUG
    // r13 fake-Mac lane only (Debug builds; none of this exists in Release).
    // Pairs with a pasted home QR over the loopback test door and answers the
    // compare card as this lane's own device would. The saved record is the
    // real Network record the exchange verified; nothing is faked in the store.
    func debugPairTestMac(_ text: String, promise: Promise) {
        guard let parsed = DebugTestMac.parseHomeLink(text) else {
            promise.resolve(["status": "failed", "code": "invalid-link"])
            return
        }
        let requestId = "r13-" + UUID().uuidString
        guard pairingRequests.admit(requestId) == .admitted else {
            promise.resolve(["status": "failed", "code": "busy"])
            return
        }
        let attempt = startNativePairing(link: parsed.link, selectedPeer: nil, requestId: requestId) { [weak self] reply in
            self?.pairingRequests.release(requestId)
            promise.resolve(DebugTestMac.reply(reply))
        }
        guard let attempt else {
            pairingRequests.release(requestId)
            promise.resolve(["status": "failed", "code": "busy"])
            return
        }
        // Unattended: Codes Match for the compare card this lane itself shows.
        observeCard(for: attempt) { [weak self] update in
            guard case .card(let card) = update else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self?.answerCard(prompt: card.prompt, accepted: true)
            }
        }
    }

    /// The same boundary-owned mint the QR path does: current attempt, no
    /// late key after a reset or replacement.
    func debugMintIdentity(attempt: Int) throws -> RemoteIdentity {
        try boundary.sync {
            guard ownsPairingLocked, coordinator.isCurrent(attempt) else { throw DialError.cancelled }
            do {
                return try DeviceIdentity.loadOrCreate(beforeCreate: HomePairingStore.shared.checkCreation)
            } catch {
                throw DialError.identityUnavailable
            }
        }
    }
#endif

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
