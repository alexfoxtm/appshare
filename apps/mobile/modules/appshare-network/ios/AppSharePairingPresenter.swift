import Combine
import ExpoModulesCore
import Foundation
import SwiftUI
import UIKit

// AppShare Apple pairing presenter binding (T3 round 3/3): the Route A entry
// point the scanner (T2) and lifecycle (T1) lanes folded toward.
//
// - `isPairingAvailable()`: synchronous, configuration-only (see
//   `AppSharePairingPresenterPolicy.swift`). No camera, no UI.
// - `scanAndPair({selectedPeer?, copy?})`: re-checks the same gate on the
//   calling thread, claims the single-presentation slot (`busy` when another
//   presentation is live), then hops to main, builds one fresh screen + model
//   per call, presents it, and resolves once with the safe envelope JSON (or
//   safe-error JSON). It never rejects, never takes a pairing URL or digits
//   from JS, and never logs a secret.
//
// Binding contract (Astra R2 items, fixed here):
// - Visual teardown and terminal settlement are separate, with a single
//   cancel owner. Dismissal ends the attempt exactly once at the module
//   boundary; the promise settles from the authoritative native callback
//   even when it arrives after the screen is gone. All settlement decisions
//   live in `PairingPresentationSettlement` (policy file) — this class only
//   executes them — so a dismissed screen never drops a retained result or
//   promise before the native callback, a queued saved success still wins,
//   and no cancel is fabricated for an already-terminal attempt.
// - The initiating controller comes from the Expo UI actor
//   (`appContext?.utilities?.currentViewController()`): the foregrounded
//   scene's key window, skipping controllers that are being dismissed. No
//   hand-rolled scene enumeration, no unrelated modal/sheet, no stale
//   window. When no initiating controller can be established, the call
//   settles `cancelled` with no host, no claim leak and no live handle.
// - A refused presentation is detected even when UIKit never calls the
//   presentation completion: a bounded startup acknowledgment re-checks
//   attachment shortly after presenting, and settles + releases on refusal.
//   The busy claim is held until actual dismissal (dismissal completion with
//   the same bounded fallback), so an immediate reopen targets a live host.
// - One live presenter per module; exact attempt at the control boundary;
//   one model initialization (the view's `onAppear`); the `$result` sink only
//   enqueues; retry is a fresh call.
//
// Reference UI (CodeScanner / PairingCompareView) is Apache-2.0; see the
// module README notice. No camera, host, key, signing or live pairing here.

extension PairingScreenCopy {
    /// Applies JS-supplied plain strings for the known keys. Unknown keys are
    /// ignored; the closure-shaped copy (peer/code interpolation) keeps its
    /// native defaults so JS can never inject format code.
    mutating func applyPresenterCopy(_ dict: [String: String]) {
        for (key, value) in dict {
            switch key {
            case "screenTitle": screenTitle = value
            case "cancel": cancel = value
            case "done": done = value
            case "tryAgain": tryAgain = value
            case "openSettings": openSettings = value
            case "allowCamera": allowCamera = value
            case "viewfinderLabel": viewfinderLabel = value
            case "listeningCaption": listeningCaption = value
            case "invalidCaption": invalidCaption = value
            case "notDeterminedTitle": notDeterminedTitle = value
            case "notDeterminedBody": notDeterminedBody = value
            case "deniedTitle": deniedTitle = value
            case "deniedBody": deniedBody = value
            case "unsupportedTitle": unsupportedTitle = value
            case "unsupportedBody": unsupportedBody = value
            case "unavailableTitle": unavailableTitle = value
            case "unavailableBody": unavailableBody = value
            case "unconfiguredTitle": unconfiguredTitle = value
            case "unconfiguredBody": unconfiguredBody = value
            case "hardwareUnavailableTitle": hardwareUnavailableTitle = value
            case "hardwareUnavailableBody": hardwareUnavailableBody = value
            case "startFailedTitle": startFailedTitle = value
            case "startFailedBody": startFailedBody = value
            case "recognizedBody": recognizedBody = value
            case "startingCaption": startingCaption = value
            case "startingBody": startingBody = value
            case "checkingCamera": checkingCamera = value
            case "compareCaption": compareCaption = value
            case "compareWaitingCaption": compareWaitingCaption = value
            case "codesMatch": codesMatch = value
            case "dontMatch": dontMatch = value
            case "waitingForMac": waitingForMac = value
            case "failedTitle": failedTitle = value
            case "failedBody": failedBody = value
            case "succeededTitle": succeededTitle = value
            case "succeededBody": succeededBody = value
            case "foundAnnouncement": foundAnnouncement = value
            case "compareAnnouncement": compareAnnouncement = value
            case "pairedAnnouncement": pairedAnnouncement = value
            case "failedAnnouncement": failedAnnouncement = value
            default: break
            }
        }
    }
}

// MARK: - Presentation lifetime (file-owned; extensions hold no state)

private let gPresentationLock = NSLock()
private var gLivePresentations: [ObjectIdentifier: AppSharePairingPresentation] = [:]

// MARK: - Presentation (one per call; main-actor confined)

/// One presented pairing attempt. Fresh screen + model per `scanAndPair`
/// call; never re-shown, never shared between overlapping presentations.
/// All entry points are main-actor; module callbacks hop here with
/// `DispatchQueue.main.async` and are scoped by token + attempt. The `$result`
/// sink and every module handler only enqueue — no synchronous model writes
/// from inside a publish.
///
/// Settlement ownership: every settle/teardown decision is computed by
/// `settlement` (the exact unit the offline harness drives); this class
/// executes the returned action (resolve, dismiss host, release claim/table)
/// and nothing more.
@MainActor
final class AppSharePairingPresentation {
    private static var nextToken = 0

    private let settlement: PairingPresentationSettlement
    private weak var module: AppShareNetworkModule?
    private let selectedPeer: String?
    private var model: AppSharePairingScannerModel?
    private var host: UIViewController?
    private var promise: Promise?
    private var cancellable: AnyCancellable?
    /// Claim release is once-only and happens at actual dismissal (or on a
    /// pre-host exit path), never at dismissal start.
    private var claimReleased = false

    init(module: AppShareNetworkModule, selectedPeer: String?, promise: Promise) {
        AppSharePairingPresentation.nextToken += 1
        self.settlement = PairingPresentationSettlement(token: AppSharePairingPresentation.nextToken)
        self.module = module
        self.selectedPeer = selectedPeer
        self.promise = promise
    }

    // MARK: Begin (main; the view initializes the model)

    /// Presents on the initiating controller from the Expo UI actor. The
    /// view's `onAppear` is the single model initializer — this method never
    /// calls `model.present()`. Gate failures surface through the result
    /// observation after the single initialization. When no initiating
    /// controller can be established, settles `cancelled` with no host, no
    /// claim leak and no live handle. Call on main.
    func begin(with copy: PairingScreenCopy) {
        guard let module else {
            // The module is Expo-retained for app lifetime, so this is
            // defensive only: the claim lives on the module and dies with it
            // (no leak), and only the file-table entry — owned here — needs
            // dropping.
            resolveTerminalClosed(NetworkPairing.safeError("cancelled"))
            tearDownTable()
            return
        }
        let model = AppSharePairingScannerModel(
            control: Self.makeControl(presentation: self, module: module),
            isPairingEnabled: { PairingAvailability.isEnabled() },
            isCameraConfigured: { PairingAvailability.cameraConfigured() })
        self.model = model
        guard let top = module.initiatingViewController() else {
            resolveTerminalClosed(NetworkPairing.safeError("cancelled"))
            self.model = nil
            teardown()
            return
        }
        // Subscribe before the view can emit. The sink only enqueues: every
        // transition below runs post-publish with an owner check, never
        // inside the `$result` willSet.
        cancellable = model.$result.sink { [weak self] result in
            DispatchQueue.main.async { [weak self] in
                self?.didUpdateResult(result)
            }
        }
        let screen = AppSharePairingScannerScreen(model: model, copy: copy) { [weak self] in
            self?.viewDismissed()
        }
        let host = UIHostingController(rootView: screen)
        host.modalPresentationStyle = .formSheet
        self.host = host
        top.present(host, animated: true) { [weak self, weak host] in
            self?.verifyPresented(host: host)
        }
        // Bounded startup acknowledgment: a refusal that never calls the
        // completion still releases everything. The check is scoped (live,
        // unsettled, unattached) so a normal dismissal or a settled terminal
        // never triggers it.
        let token = settlement.token
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            self?.verifyAttached(token: token)
        }
    }

    /// Presentation completion: attach confirmed, or refusal detected.
    private func verifyPresented(host: UIViewController?) {
        guard settlement.isLive, !settlement.isSettled, let host else { return }
        guard host.presentingViewController != nil else {
            refusePresentation()
            return
        }
    }

    /// Bounded fallback for a completion that never fires.
    private func verifyAttached(token: Int) {
        guard token == settlement.token, settlement.isLive, !settlement.isSettled else { return }
        guard let host = host, host.presentingViewController != nil else {
            refusePresentation()
            return
        }
    }

    /// A refused presentation settles once and releases everything: no host
    /// to dismiss, no attempt to cancel, no live handle left behind.
    private func refusePresentation() {
        resolveTerminalClosed(NetworkPairing.safeError("cancelled"))
        teardown()
    }

    // MARK: Control (bound to module + presentation + exact attempt)

    /// The narrow control for our model: every closure is scoped to this
    /// presentation's token AND its owned attempt. No prompt is displayed
    /// without the exact owned attempt: `card()` returns nil until an
    /// attempt is stored and the atomic card names it. Outcome reads the
    /// `onResult` cache (authoritative). Observe is bookkeeping only — the
    /// live relay registers directly with the module.
    private static func makeControl(presentation: AppSharePairingPresentation,
                                    module: AppShareNetworkModule) -> PairingScannerControl {
        PairingScannerControl(
            card: { [weak presentation, weak module] in
                guard let presentation, presentation.settlement.isLive,
                      let owned = presentation.settlement.attempt else { return nil }
                // Atomic read on main; stale/superseded cards name another
                // attempt and are dropped here (the model also filters).
                // `currentCard()` briefly holds the boundary from main (the
                // accepted L-3 mint window); never called from a handler stack.
                guard let card = module?.currentCard(), card.attempt == owned else { return nil }
                return PairingScannerCard(code: card.code, mac: card.mac,
                                          prompt: card.prompt, attempt: card.attempt)
            },
            answer: { [weak presentation, weak module] prompt, accepted in
                guard let presentation, presentation.settlement.isLive,
                      presentation.settlement.attempt != nil else { return false }
                return module?.answerCard(prompt: prompt, accepted: accepted) ?? false
            },
            dismiss: { [weak presentation, weak module] attempt in
                guard let presentation, presentation.settlement.isLive,
                      presentation.settlement.attempt == attempt else { return false }
                // A missing module cannot settle: treat as won so the promise
                // never hangs. (The module is Expo-retained for app lifetime;
                // this is defensive only.) The answer is recorded so the host
                // teardown never cancels the same attempt twice.
                let won = module?.dismissCard(attempt: attempt) ?? true
                presentation.settlement.noteControlDismiss(won: won)
                return won
            },
            outcome: { [weak presentation] in
                guard let presentation, presentation.settlement.isLive else { return nil }
                return presentation.settlement.cachedOutcome
            },
            observe: { _ in
                // Bookkeeping only: the model holds the token and cancels it
                // on dismiss. The live relay is wired per attempt below.
                PairingScannerObservation {}
            })
    }

    // MARK: Result transitions (always post-publish, always owner-checked)

    /// Runs after the publish, never inside it. Starts the pairing once when
    /// the model first reports `recognized`; settles gate failures;
    /// otherwise defers to the authoritative `onResult`.
    private func didUpdateResult(_ result: PairingScannerResult) {
        guard settlement.isLive, model != nil else { return }
        switch result.phase {
        case "recognized" where settlement.attempt == nil:
            // Post-transition with owner check: re-validate after the hop.
            // A dismiss that landed first tears down, leaving nothing to do.
            startIfRecognized()
            return
        case "unavailable", "unconfigured":
            // The single initialization reported a failed gate: words on
            // screen, promise settled, no camera, no attempt, claim released.
            resolveTerminalClosed(NetworkPairing.safeError(result.error ?? "pairing-unavailable"))
            teardown()
        case "failed", "succeeded":
            // The doorbell path: the authoritative callback settles; this
            // only covers a model terminal reached without one (superseded
            // ordering keeps the screen truthful).
            if let cached = settlement.cachedReply, !settlement.isSettled {
                resolveNow(cached)
            }
        default:
            break
        }
    }

    /// The QR-to-start transition. Takes the held link once, routes it to
    /// `startNativePairing`, wipes at the ownership boundary, and stores the
    /// returned attempt before any card or outcome delivery.
    private func startIfRecognized() {
        guard settlement.isLive, settlement.attempt == nil, let module, let model,
              model.result.phase == "recognized" else { return }
        guard var link = model.consumeLink() else { return }
        // The camera is already stopped: leaving `listening` unmounted the
        // scanner at first acceptance, through settlement.
        let token = settlement.token
        let linkCopy = link
        // `onResult` runs on the serial boundary and only enqueues: it can
        // never execute before this main-actor method returns, so the attempt
        // below is stored before any cached outcome is applied.
        let attempt = module.startNativePairing(link: linkCopy, selectedPeer: selectedPeer) { [weak self] reply in
            DispatchQueue.main.async { [weak self] in
                self?.handleResult(reply: reply, token: token)
            }
        }
        // Wipe our copy at the ownership boundary; the module wiped its own
        // in `defer`. The QR string itself never leaves native code (Route A
        // accepted limit) and nothing is logged.
        EmbeddedPairLink.wipe(&link.secret)
        settlement.noteAttempt(attempt)
        model.noteStartedAttempt(attempt)
        wireCardRelay(for: attempt)
    }

    /// Observes one attempt's pushes. Every update hops to main and is scoped
    /// to our token + attempt; the `.card` payload is ignored (B3) and the
    /// atomic card is re-read there. Synchronous reentry is impossible: the
    /// handler only enqueues.
    private func wireCardRelay(for attempt: Int) {
        let token = settlement.token
        module?.observeCard(for: attempt) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.settlement.token == token, self.settlement.isLive,
                      self.settlement.attempt == attempt, let model = self.model else { return }
                // Re-read on main without replaying answered cards: the model
                // keeps the shown card when the atomic read is nil and an
                // attempt is owned (answer away, host unsettled).
                model.pushed(id: model.presentationID)
            }
        }
    }

    // MARK: Outcome (onResult authoritative; resolve-once; survives dismissal)

    /// The settlement unit accepts the reply for the matching token — even
    /// after visual dismissal, and even when the dismissal already settled —
    /// so a queued saved success still wins over a stale dismissal, a queued
    /// terminal still resolves an ordinary cancellation, and arrival always
    /// releases the owner. Stale tokens settle nothing.
    private func handleResult(reply: String, token: Int) {
        if let resolved = settlement.onResult(reply: reply, token: token) {
            model?.refresh()
            resolveNow(resolved)
        }
        releaseOwnerIfSettled()
    }

    // MARK: Settle + teardown (scoped; exactly once; success wins)

    /// Resolves the promise once. Terminal screens (failed/succeeded words,
    /// Done) stay up until the person closes them.
    private func resolveNow(_ reply: String) {
        promise?.resolve(reply)
        promise = nil
    }

    /// Resolves a closed terminal (gate failure, no host, refused present):
    /// exactly once per the unit, then releases everything on these
    /// attempt-less paths.
    private func resolveTerminalClosed(_ reply: String) {
        guard let resolved = settlement.onTerminalClosed(reply: reply) else { return }
        resolveNow(resolved)
    }

    /// Drops the table retain once settlement allows: settled with no native
    /// callback outstanding. A dismissed screen awaiting its authoritative
    /// result stays retained — the promise always has an owner.
    private func releaseOwnerIfSettled() {
        guard settlement.mayReleaseOwner else { return }
        forgetLive()
    }

    /// The view's `onDismiss` (Done/Cancel/swipe): ends the owned attempt
    /// exactly once at the module boundary (the single cancel owner). The
    /// view-side control dismissal (model Cancel/Done) reaches the boundary
    /// first and its recorded answer is reused here, so the same attempt is
    /// never cancelled twice. Drops the card observation, and settles per
    /// the unit — a won dismissal settles `cancelled`, a lost race (already
    /// terminal or superseded) leaves settlement to the pending authoritative
    /// callback and fabricates nothing, and a pre-attempt dismissal is the
    /// single scoped terminal. The claim stays held until the dismissal
    /// actually completes (completion plus a bounded fallback); the host
    /// always drops.
    private func viewDismissed() {
        let hadAttempt = settlement.attempt != nil
        let dismissWon: Bool
        if let attempt = settlement.attempt {
            module?.unobserveCard(for: attempt)
            if let recorded = settlement.controlDismissWon {
                dismissWon = recorded
            } else {
                // A missing module cannot settle: treat as won so the
                // promise never hangs. (The module is Expo-retained for app
                // lifetime; this is defensive only.)
                dismissWon = module?.dismissCard(attempt: attempt) ?? true
            }
        } else {
            dismissWon = false
        }
        if let reply = settlement.onViewDismiss(dismissWon: dismissWon, hadAttempt: hadAttempt) {
            resolveNow(reply)
        }
        releaseOwnerIfSettled()
        if let host = host, host.presentingViewController != nil {
            host.dismiss(animated: true) { [weak self] in
                self?.finishVisualTeardown()
            }
            // Bounded fallback: a dismissal completion that never fires must
            // not hold the busy slot past an immediate reopen.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                self?.finishVisualTeardown()
            }
        } else {
            finishVisualTeardown()
        }
        host = nil
    }

    /// Non-dismissal teardown (gate failure, no host, refused present):
    /// nothing was presented and no attempt can exist on these paths.
    private func teardown() {
        cancellable?.cancel()
        cancellable = nil
        model = nil
        finishVisualTeardown()
        releaseOwnerIfSettled()
        if let host = host, host.presentingViewController != nil {
            host.dismiss(animated: true)
        }
        host = nil
    }

    /// Releases the busy claim exactly once: at actual dismissal, or on a
    /// path that never presented. Idempotent by flag as well as by the
    /// lock-guarded claim itself.
    private func finishVisualTeardown() {
        guard !claimReleased else { return }
        claimReleased = true
        module?.presenterEnded()
    }

    /// Drops the file table's retain. Exactly-once release per presentation.
    private func forgetLive() {
        _ = gPresentationLock.withLock {
            gLivePresentations.removeValue(forKey: ObjectIdentifier(self))
        }
    }

    fileprivate func storeLive() {
        gPresentationLock.withLock {
            gLivePresentations[ObjectIdentifier(self)] = self
        }
    }

    /// Releases the table entry without touching module state (module gone).
    private func tearDownTable() {
        forgetLive()
    }
}

// MARK: - Module entry points (Expo ABI for the T3 JS writer)

extension AppShareNetworkModule {
    /// Synchronous, configuration-only availability. No camera, no UI.
    /// ABI: `isPairingAvailable(): boolean`.
    func pairingAvailable() -> Bool {
        AppSharePairingPresenterGate.isAvailable()
    }

    /// The initiating controller for a presentation, from the Expo UI actor:
    /// the foregrounded scene's key window with dismissing controllers
    /// skipped. Nil when no initiating scene can be established — the caller
    /// then fails safe with no host and no live handle. Never falls back to
    /// an unrelated scene's modal or a stale window.
    func initiatingViewController() -> UIViewController? {
        appContext?.utilities?.currentViewController()
    }

    /// Async entry: one safe envelope or safe-error JSON, resolved once.
    /// ABI: `scanAndPair({selectedPeer?: string, copy?: {[key]: string}}):
    /// Promise<string>`. The gate runs again here before any UI or camera
    /// exists; a live presentation rejects the second call with `busy`
    /// before it can read, answer or cancel another attempt. Never rejects;
    /// never takes a pairing URL or digits.
    func startPairingPresentation(options: [String: Any]?, promise: Promise) {
        guard AppSharePairingPresenterGate.isAvailable() else {
            promise.resolve(NetworkPairing.safeError(AppSharePairingPresenterGate.gateError()))
            return
        }
        guard let parsed = AppSharePairingOptions.parse(options) else {
            promise.resolve(NetworkPairing.safeError("invalid-request"))
            return
        }
        var copy = PairingScreenCopy.standard
        copy.applyPresenterCopy(parsed.copy)
        let selectedPeer = parsed.selectedPeer
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                promise.resolve(NetworkPairing.safeError("cancelled"))
                return
            }
            // Atomic admission: one live presentation per module.
            guard self.claimPresenterSlot() else {
                promise.resolve(NetworkPairing.safeError("busy"))
                return
            }
            // One fresh presentation + model per call. The module is the
            // acquisition point for every card/answer/dismiss call below;
            // the presentation lives in the file table until settlement
            // allows its release, and the claim holds until actual dismissal.
            let presentation = AppSharePairingPresentation(module: self,
                                                           selectedPeer: selectedPeer,
                                                           promise: promise)
            presentation.storeLive()
            presentation.begin(with: copy)
        }
    }
}
