import Combine
import ExpoModulesCore
import Foundation
import SwiftUI
import UIKit

// AppShare Apple pairing presenter binding (T3 round 2/3): the Route A entry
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
// Binding contract (Astra R1 items, fixed here):
// - One live presenter per module. A second overlapping call resolves
//   `busy` before constructing UI or touching another attempt. With a single
//   live presentation, no screen can display, answer or revoke another
//   attempt's prompt.
// - Exact attempt at the control boundary. `card()` returns nil until this
//   presentation owns a live attempt AND the atomic card names it; answers
//   and dismissals are likewise scoped to the owned attempt. A prompt is
//   never displayed without its exact owned attempt.
// - One model initialization. The view's `onAppear` is the single initializer;
//   the presenter never calls `model.present()` and never re-presents.
// - No Published reentry. The `$result` sink only enqueues
//   `DispatchQueue.main.async`; the QR-to-start transition runs post-publish
//   with an owner check (still `recognized`, still ours, nothing started).
// - Settle-vs-dismiss is serialized at the attempt boundary. A persisted
//   success (retired attempt) wins: `dismissCard` reports false and the
//   authoritative `onResult` settles the promise — this path never resolves
//   `cancelled`. Only an attempt the dismissal actually ends settles
//   `cancelled` here, including pre-attempt cancellation.
// - Retain until explicit cleanup. The file table holds the presentation
//   from `storeLive()` until dismissal teardown — no expiry timer, so a
//   pending promise always has an owner. The view's dismissal always drops
//   the host, even on a repeated teardown.
// - Stable host selection. The foreground-active scene's key window wins,
//   deterministically; a failed UIKit presentation settles and releases
//   with no live handle left behind.
// - Retry is a fresh call. The in-sheet Try Again is removed: after a
//   terminal the promise is settled and the old attempt retained, so
//   re-presenting would only restore the old failure. Done dismisses; JS
//   starts a new `scanAndPair` for retry.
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
/// from within a publish.
@MainActor
final class AppSharePairingPresentation {
    private static var nextToken = 0

    private let token: Int
    private weak var module: AppShareNetworkModule?
    private let selectedPeer: String?
    private var model: AppSharePairingScannerModel?
    private var host: UIViewController?
    private var promise: Promise?
    private var cancellable: AnyCancellable?

    /// The exact attempt this presentation started, stored before any card
    /// or outcome delivery. Every async path checks it.
    private var attempt: Int?
    /// The authoritative terminal, filled by `onResult` (B2). The model's
    /// `outcome()` reads this cache; a fast failure that settles before
    /// `observeCard` still surfaces and still resolves.
    private var cachedOutcome: PairingScannerOutcome?
    private var cachedReply: String?
    private var settled = false
    private var tornDown = false

    init(module: AppShareNetworkModule, selectedPeer: String?, promise: Promise) {
        AppSharePairingPresentation.nextToken += 1
        self.token = AppSharePairingPresentation.nextToken
        self.module = module
        self.selectedPeer = selectedPeer
        self.promise = promise
    }

    // MARK: Begin (main; the view initializes the model)

    /// Presents the screen. The view's `onAppear` is the single model
    /// initializer — this method never calls `model.present()`. Gate
    /// failures surface through the result observation below, after the
    /// single initialization, so the sheet shows words and the promise
    /// settles with no camera and no attempt. Call on main.
    func begin(with copy: PairingScreenCopy) {
        guard let module else {
            settleLocked(reply: NetworkPairing.safeError("cancelled"))
            tearDownTable()
            return
        }
        let model = AppSharePairingScannerModel(
            control: Self.makeControl(presentation: self, module: module),
            isPairingEnabled: { PairingAvailability.isEnabled() },
            isCameraConfigured: { PairingAvailability.cameraConfigured() })
        self.model = model
        guard let top = Self.topViewController() else {
            // No host to present from: leave no live handle. The claim and
            // the table entry are released; nothing was presented.
            settleLocked(reply: NetworkPairing.safeError("cancelled"))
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
    }

    /// Completion fallback: if UIKit could not present, settle and release
    /// with no live handle. A torn-down presentation ignores the callback.
    private func verifyPresented(host: UIViewController?) {
        guard !tornDown, let host else { return }
        guard host.presentingViewController != nil else {
            if !settled {
                settleLocked(reply: NetworkPairing.safeError("cancelled"))
            }
            teardown()
            return
        }
    }

    // MARK: Control (bound to module + presentation + exact attempt)

    /// The narrow control for our model: every closure is scoped to this
    /// presentation's token AND its owned attempt. No prompt is displayed
    /// without the exact owned attempt: `card()` returns nil until an
    /// attempt is stored and the atomic card names it. Outcome reads the
    /// `onResult` cache (authoritative). Observe is a bookkeeping no-op —
    /// the attempt relay below registers directly with the module.
    private static func makeControl(presentation: AppSharePairingPresentation,
                                    module: AppShareNetworkModule) -> PairingScannerControl {
        PairingScannerControl(
            card: { [weak presentation, weak module] in
                guard let presentation, !presentation.tornDown,
                      let owned = presentation.attempt else { return nil }
                // Atomic read on main; stale/superseded cards name another
                // attempt and are dropped here (the model also filters).
                // `currentCard()` briefly holds the boundary from main (the
                // accepted L-3 mint window); never called from a handler stack.
                guard let card = module?.currentCard(), card.attempt == owned else { return nil }
                return PairingScannerCard(code: card.code, mac: card.mac,
                                          prompt: card.prompt, attempt: card.attempt)
            },
            answer: { [weak presentation, weak module] prompt, accepted in
                guard let presentation, !presentation.tornDown,
                      presentation.attempt != nil else { return false }
                return module?.answerCard(prompt: prompt, accepted: accepted) ?? false
            },
            dismiss: { [weak presentation, weak module] attempt in
                guard let presentation, !presentation.tornDown,
                      presentation.attempt == attempt else { return false }
                return module?.dismissCard(attempt: attempt) ?? false
            },
            outcome: { [weak presentation] in
                guard let presentation, !presentation.tornDown else { return nil }
                return presentation.cachedOutcome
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
        guard !tornDown, model != nil else { return }
        switch result.phase {
        case "recognized" where attempt == nil:
            // Post-transition with owner check: re-validate after the hop.
            // A dismiss that landed first tears down, leaving nothing to do.
            startIfRecognized()
        case "unavailable", "unconfigured":
            // The single initialization reported a failed gate: words on
            // screen, promise settled, no camera, no attempt, claim released.
            settleLocked(reply: NetworkPairing.safeError(result.error ?? "pairing-unavailable"))
            teardown()
        case "failed", "succeeded":
            maybeSettleFromModel()
        default:
            break
        }
    }

    /// The QR-to-start transition. Takes the held link once, routes it to
    /// `startNativePairing`, wipes at the ownership boundary, and stores the
    /// returned attempt before any card or outcome delivery.
    private func startIfRecognized() {
        guard !tornDown, attempt == nil, let module, let model,
              model.result.phase == "recognized" else { return }
        guard var link = model.consumeLink() else { return }
        // The camera is already stopped: leaving `listening` unmounted the
        // scanner at first acceptance, through settlement.
        let token = token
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
        self.attempt = attempt
        model.noteStartedAttempt(attempt)
        wireCardRelay(for: attempt)
    }

    /// Observes one attempt's pushes. Every update hops to main and is scoped
    /// to our token + attempt; the `.card` payload is ignored (B3) and the
    /// atomic card is re-read there. Synchronous reentry is impossible: the
    /// handler only enqueues.
    private func wireCardRelay(for attempt: Int) {
        let token = token
        module?.observeCard(for: attempt) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.token == token, !self.tornDown,
                      self.attempt == attempt, let model = self.model else { return }
                // Re-read on main without replaying answered cards: the model
                // keeps the shown card when the atomic read is nil and an
                // attempt is owned (answer away, host unsettled).
                model.pushed(id: model.presentationID)
            }
        }
    }

    // MARK: Outcome (onResult authoritative; resolve-once)

    private func handleResult(reply: String, token: Int) {
        guard token == self.token, !tornDown else { return }
        if cachedReply == nil {
            cachedReply = reply
            cachedOutcome = presenterOutcome(of: reply)
        }
        // Surface the terminal even if it precedes the card subscription
        // (B2): the model reads the cache, not the push.
        model?.refresh()
        settleLocked(reply: cachedReply ?? reply)
    }

    /// The model reached terminal through the doorbell path without a cached
    /// `onResult` yet (superseded ordering): keep the screen truthful, but
    /// let `onResult` settle the promise so exactly one settlement wins.
    private func maybeSettleFromModel() {
        guard !settled, let reply = cachedReply else { return }
        settleLocked(reply: reply)
    }

    // MARK: Settle + teardown (scoped; exactly once; success wins)

    /// Resolves the promise once and only for this presentation. Terminal
    /// screens (failed/succeeded words, Done) stay up until the person
    /// closes them; cancel paths dismiss the host in `viewDismissed`.
    private func settleLocked(reply: String) {
        guard !settled else { return }
        settled = true
        promise?.resolve(reply)
        promise = nil
    }

    /// The view's `onDismiss` (Done/Cancel/swipe): ends our attempt through
    /// the attempt-scoped dismiss, drops the observation, releases the claim
    /// and the table entry. Settlement honors the dismissal return, so a
    /// persisted success wins over a stale dismissal: a retired or
    /// superseded attempt reports false and its authoritative `onResult`
    /// settles the promise — this path never resolves `cancelled` for it.
    /// Only an attempt this dismissal actually ends (or a pre-attempt
    /// cancellation, the single scoped terminal) settles `cancelled` here.
    /// The host is always dropped, even on a repeated teardown.
    private func viewDismissed() {
        if !tornDown {
            tornDown = true
            cancellable?.cancel()
            cancellable = nil
            if let attempt, let module {
                module.unobserveCard(for: attempt)
                if module.dismissCard(attempt: attempt), !settled {
                    settleLocked(reply: NetworkPairing.safeError("cancelled"))
                }
            } else if !settled {
                settleLocked(reply: NetworkPairing.safeError("cancelled"))
            }
            module?.presenterEnded()
            forgetLive()
        }
        if let host = host, host.presentingViewController != nil {
            host.dismiss(animated: true)
        }
        host = nil
    }

    /// Non-dismissal teardown (gate failure, no host). Settles first via the
    /// caller, then releases everything. Never dismisses an attempt: no
    /// attempt exists on these paths.
    private func teardown() {
        tornDown = true
        cancellable?.cancel()
        cancellable = nil
        model = nil
        module?.presenterEnded()
        forgetLive()
        if let host = host, host.presentingViewController != nil {
            host.dismiss(animated: true)
        }
        host = nil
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
        tornDown = true
        forgetLive()
    }

    /// Stable host selection: the foreground-active scene's key window wins;
    /// deterministic fallbacks after that, so the same state yields the same
    /// host. Never returns a host that is already presenting our sheet.
    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let ordered = scenes.sorted {
            func rank(_ s: UIWindowScene) -> Int {
                switch s.activationState {
                case .foregroundActive: return 0
                case .foregroundInactive: return 1
                default: return 2
                }
            }
            return rank($0) < rank($1)
        }
        for scene in ordered {
            if let key = scene.windows.first(where: { $0.isKeyWindow }) {
                var top = key.rootViewController
                while let presented = top?.presentedViewController { top = presented }
                if let top { return top }
            }
        }
        for scene in ordered {
            if let root = scene.windows.first?.rootViewController {
                var top = root
                while let presented = top.presentedViewController { top = presented }
                return top
            }
        }
        return nil
    }
}

// MARK: - Module entry points (Expo ABI for the T3 JS writer)

extension AppShareNetworkModule {
    /// Synchronous, configuration-only availability. No camera, no UI.
    /// ABI: `isPairingAvailable(): boolean`.
    func pairingAvailable() -> Bool {
        AppSharePairingPresenterGate.isAvailable()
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
            // acquisition point for every card/answer/dismiss call below,
            // and the presentation lives in the file table until its own
            // dismissal teardown — retained until explicit cleanup.
            let presentation = AppSharePairingPresentation(module: self,
                                                           selectedPeer: selectedPeer,
                                                           promise: promise)
            presentation.storeLive()
            presentation.begin(with: copy)
        }
    }
}
