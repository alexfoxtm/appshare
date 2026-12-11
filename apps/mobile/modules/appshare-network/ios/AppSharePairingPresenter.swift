import Combine
import ExpoModulesCore
import Foundation
import SwiftUI
import UIKit

// AppShare Apple pairing presenter binding (T3 round 1/3): the Route A entry
// point the scanner (T2) and lifecycle (T1) lanes folded toward.
//
// - `isPairingAvailable()`: synchronous, configuration-only. Reads
//   `AppSharePairingEnabled` + `NSCameraUsageDescription` from the bundle and
//   nothing else: no `AVCaptureDevice`, no view, no presentation. True only
//   when both permit. The flag stays absent in every committed config, so
//   this reports false until an owner enables a local test build.
// - `scanAndPair({selectedPeer?, copy?})`: re-checks the same gate on the
//   calling thread before constructing any UI or touching the camera, then
//   hops to main, builds one fresh screen + model per call, presents it, and
//   resolves once with the safe envelope JSON (or safe-error JSON). It never
//   rejects, never takes a pairing URL or digits from JS, and never logs a
//   secret: the only QR that exists is the native `Data` the camera parsed,
//   held between `consumeLink()` and `startNativePairing`, wiped at the
//   ownership boundary.
//
// Binding contract (from the T1-R3 + T2-R3 reviews):
// - B1: the card-sink producer race is fixed in the module (single locked
//   install). This file adds no second installer.
// - B2: `onResult` is authoritative and resolve-once. The presentation caches
//   the reply the moment it lands — even before `observeCard` registers —
//   drives the model's terminal through that cache, and settles the promise
//   exactly once. A `.terminal` push is a doorbell only.
// - B3: every `.card` payload is ignored; the model re-reads the atomic
//   `currentCard()` on main and drops foreign attempts (model-side filter).
// - Reentrancy: module handlers run on the serial boundary and must never
//   call back synchronously. Every handler here does only
//   `DispatchQueue.main.async`, and every module call runs from main, never
//   from a handler stack.
// - Scoping: the returned attempt is stored before any card or outcome
//   delivery (`noteStartedAttempt` on main, immediately after start returns);
//   every async path is guarded by the exact presenter token + attempt. A
//   late push for a closed presentation, or a superseded attempt's outcome,
//   settles nothing.
// - Camera: the first accepted QR leaves `listening`, which unmounts the
//   scanner; intake never re-arms within the presentation, so the camera
//   stops at first acceptance through settlement.
//
// Reference UI (CodeScanner / PairingCompareView) is Apache-2.0; see the
// module README notice. No camera, host, key, signing or live pairing here.

// MARK: - Gate + options (configuration only; safe on any thread)

/// The Route A gate, read twice: once synchronously for
/// `isPairingAvailable`, once at the top of `scanAndPair` before any UI or
/// camera exists. No `AVCaptureDevice`, no view, no presentation.
enum AppSharePairingPresenterGate {
    static func isAvailable(in bundle: Bundle = .main) -> Bool {
        PairingAvailability.isEnabled(in: bundle) && PairingAvailability.cameraConfigured(in: bundle)
    }

    /// The gate failure code, matching the model's fail-closed phases.
    static func gateError(in bundle: Bundle = .main) -> String {
        PairingAvailability.isEnabled(in: bundle) ? "camera-unconfigured" : "pairing-unavailable"
    }
}

/// The JS options for `scanAndPair`. `selectedPeer` is the optional expected
/// Mac node (a `wrong-mac` refusal before any byte is sent on mismatch);
/// `copy` is plain localized strings for the known screen keys (unknown or
/// non-string entries are ignored; closures keep their defaults).
struct AppSharePairingOptions {
    var selectedPeer: String?
    var copy: [String: String] = [:]

    static func parse(_ raw: [String: Any]?) -> AppSharePairingOptions? {
        var out = AppSharePairingOptions()
        if let peer = raw?["selectedPeer"] as? String {
            guard (1...128).contains(peer.utf8.count),
                  peer.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                      || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
            out.selectedPeer = peer
        }
        if let copy = raw?["copy"] as? [String: Any] {
            for (key, value) in copy {
                if let text = value as? String { out.copy[key] = text }
            }
        }
        return out
    }
}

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
/// `DispatchQueue.main.async` and are scoped by token + attempt.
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
    private var observationNotify: ((Int?) -> Void)?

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

    // MARK: Begin (main)

    /// Presents after the gate re-check. Call on main.
    func begin(with copy: PairingScreenCopy) {
        guard let module else {
            settleLocked(reply: NetworkPairing.safeError("cancelled"))
            return
        }
        let model = AppSharePairingScannerModel(
            control: Self.makeControl(presentation: self, module: module),
            isPairingEnabled: { PairingAvailability.isEnabled() },
            isCameraConfigured: { PairingAvailability.cameraConfigured() })
        self.model = model
        guard let top = Self.topViewController() else {
            settleLocked(reply: NetworkPairing.safeError("cancelled"))
            self.model = nil
            return
        }
        // Subscribe the model to the presentation relay before it can emit:
        // the relay forwards module pushes for our attempt only.
        cancellable = model.$result.sink { [weak self] result in
            self?.didUpdateResult(result)
        }
        model.present()
        // A gate failure (switch flipped between the pre-check and now, or a
        // missing TCC description) surfaces as words, and the promise settles
        // without any camera or attempt. Nothing was constructed before this.
        guard model.isLive else {
            let code = model.result.error ?? "pairing-unavailable"
            settleLocked(reply: NetworkPairing.safeError(code))
            teardown(dismissHost: false)
            return
        }
        let screen = AppSharePairingScannerScreen(model: model, copy: copy) { [weak self] in
            self?.viewDismissed()
        }
        let host = UIHostingController(rootView: screen)
        host.modalPresentationStyle = .formSheet
        self.host = host
        top.present(host, animated: true)
    }

    // MARK: Control (bound to module + presentation)

    /// The narrow control for our model: every closure is scoped to this
    /// presentation's token. Card reads are atomic and main-thread; outcome
    /// reads the `onResult` cache (authoritative); observe stores the notify
    /// for the attempt relay wired at start.
    private static func makeControl(presentation: AppSharePairingPresentation,
                                    module: AppShareNetworkModule) -> PairingScannerControl {
        PairingScannerControl(
            card: { [weak presentation, weak module] in
                guard let presentation, !presentation.tornDown else { return nil }
                // Atomic read on main; the model drops foreign attempts.
                // `currentCard()` briefly holds the boundary from main (the
                // accepted L-3 mint window); never called from a handler stack.
                guard let card = module?.currentCard() else { return nil }
                return PairingScannerCard(code: card.code, mac: card.mac,
                                          prompt: card.prompt, attempt: card.attempt)
            },
            answer: { [weak presentation, weak module] prompt, accepted in
                guard let presentation, !presentation.tornDown else { return false }
                return module?.answerCard(prompt: prompt, accepted: accepted) ?? false
            },
            dismiss: { [weak presentation, weak module] attempt in
                guard let presentation, !presentation.tornDown else { return false }
                return module?.dismissCard(attempt: attempt) ?? false
            },
            outcome: { [weak presentation] in
                guard let presentation, !presentation.tornDown else { return nil }
                return presentation.cachedOutcome
            },
            observe: { [weak presentation] notify in
                guard let presentation, !presentation.tornDown else { return nil }
                presentation.observationNotify = notify
                return PairingScannerObservation { [weak presentation] in
                    Task { @MainActor in presentation?.observationNotify = nil }
                }
            })
    }

    // MARK: QR -> start (main; owns the native link briefly)

    /// The model publishes `recognized` with the held link. Take it once,
    /// route it to `startNativePairing`, wipe at the ownership boundary, and
    /// capture the returned attempt before any card or outcome delivery.
    private func didUpdateResult(_ result: PairingScannerResult) {
        guard !tornDown, let model else { return }
        if result.phase == "recognized", attempt == nil {
            startIfRecognized()
            return
        }
        if result.phase == "failed" || result.phase == "succeeded" {
            _ = model
            maybeSettleFromModel()
        }
    }

    private func startIfRecognized() {
        guard !tornDown, attempt == nil, let module, let model else { return }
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
        // A start failure that settles synchronously (invalid peer, stored
        // conflict) lands through `onResult` on the boundary; the cache +
        // refresh below covers the order where it precedes registration.
        model.refresh()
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
            cachedOutcome = Self.outcome(of: reply)
        }
        // Surface the terminal even if it precedes the card subscription
        // (B2): the model reads the cache, not the push.
        model?.refresh()
        settleLocked(reply: cachedReply ?? reply)
    }

    /// Decodes the safe envelope into the model's terminal vocabulary. Only
    /// the safe shape is honored; anything else fails closed.
    private static func outcome(of reply: String) -> PairingScannerOutcome {
        guard let data = reply.data(using: .utf8),
              let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return PairingScannerOutcome(succeeded: false, error: "not-paired")
        }
        if body["ok"] as? Bool == true {
            return PairingScannerOutcome(succeeded: true, error: nil)
        }
        let code = body["error"] as? String ?? "not-paired"
        return PairingScannerOutcome(succeeded: false, error: code)
    }

    /// The model reached terminal through the doorbell path without a cached
    /// `onResult` yet (superseded ordering): keep the screen truthful, but
    /// let `onResult` settle the promise so exactly one settlement wins.
    private func maybeSettleFromModel() {
        guard !settled, let reply = cachedReply else { return }
        settleLocked(reply: reply)
    }

    // MARK: Settle + teardown (scoped; exactly once)

    /// Resolves the promise once and only for this presentation. Terminal
    /// screens (failed/succeeded words, Done) stay up until the person
    /// closes them; cancel paths dismiss the host here.
    private func settleLocked(reply: String) {
        guard !settled else { return }
        settled = true
        promise?.resolve(reply)
        promise = nil
    }

    /// The view's `onDismiss` (Done/Cancel/swipe): ends our attempt through
    /// the attempt-scoped dismiss, drops the observation, and settles
    /// `cancelled` when nothing terminal arrived. Scoped to our attempt: a
    /// delayed teardown names our own presentation only.
    private func viewDismissed() {
        guard !tornDown else { return }
        tornDown = true
        cancellable?.cancel()
        cancellable = nil
        observationNotify = nil
        if let attempt {
            module?.unobserveCard(for: attempt)
            _ = module?.dismissCard(attempt: attempt)
        }
        if !settled {
            settleLocked(reply: NetworkPairing.safeError("cancelled"))
        }
        if let host = host, host.presentingViewController != nil {
            host.dismiss(animated: true)
        }
        host = nil
        forgetLive()
    }

    private func teardown(dismissHost: Bool) {
        tornDown = true
        cancellable?.cancel()
        cancellable = nil
        observationNotify = nil
        if let attempt {
            module?.unobserveCard(for: attempt)
        }
        if dismissHost, let host = host, host.presentingViewController != nil {
            host.dismiss(animated: true)
        }
        host = nil
        forgetLive()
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
        // Backstop release: bounded by the pairing deadline plus slack. The
        // view dismissal path above is the normal release.
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000_000)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.forgetLive()
            }
        }
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            for window in scene.windows where window.isKeyWindow {
                var top = window.rootViewController
                while let presented = top?.presentedViewController { top = presented }
                if let top { return top }
            }
        }
        for scene in scenes {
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
    /// exists. Never rejects; never takes a pairing URL or digits.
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
            // One fresh presentation + model per call. The module is the
            // atomic acquisition point: every card/answer/dismiss call below
            // funnels through it, and the presentation lives in the file
            // table until its own dismissal.
            let presentation = AppSharePairingPresentation(module: self,
                                                           selectedPeer: selectedPeer,
                                                           promise: promise)
            presentation.storeLive()
            presentation.begin(with: copy)
        }
    }
}
