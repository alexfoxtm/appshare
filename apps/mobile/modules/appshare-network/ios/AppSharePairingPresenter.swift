import Combine
import Foundation

@MainActor
protocol PairingBoundaryPort: AnyObject {
    func startNativePairing(link: EmbeddedPairLink, selectedPeer: String?, requestId: String,
                            onResult: @escaping (String) -> Void) -> Int?
    func currentCard() -> PairingCoordinator.DisplayedCard?
    func answerCard(prompt: UInt64, accepted: Bool) -> Bool
    func dismissCard(attempt: Int) -> Bool
    func observePresentationCard(for attempt: Int, onUpdate: @escaping () -> Void)
    func unobserveCard(for attempt: Int)
}

@MainActor
protocol PairingHostPort: AnyObject {
    var hasCallerOwnership: Bool { get }
    var isDetached: Bool { get }
    func present()
    func dismiss()
}

struct PairingHostEvents {
    let appeared: @MainActor () -> Void
    let attachmentChanged: @MainActor () -> Void
    let closeRequested: @MainActor () -> Void
    let callerSceneDisconnected: @MainActor () -> Void
}

typealias PairingHostFactory = @MainActor (AppSharePairingScannerModel, PairingHostEvents) -> any PairingHostPort
typealias PairingAttachmentWait = @MainActor () async throws -> Void

enum PairingHostRoute {
    case unavailable, notPresentable
    case ready(PairingHostFactory)
}

/// The request-scoped ownership of the one Network presentation. It mirrors
/// `HomeRequests` for the Network route, with its own state: a Home pairing is
/// never named or cancelled from here. `scanAndPair` admits one valid ID;
/// `cancelPairing` remembers its ID even when the cancel wins the race before
/// the scan reaches the main queue, so the later admission is refused instead
/// of presented. A cancel is retained for the lifetime of this owner (as in
/// `HomeRequests`): a delayed admission or a request waiting for main is never
/// forgotten because other IDs were cancelled in between. The same state
/// carries the removal revision: an ID is admitted under the revision current
/// at admission, and a start or save is refused once a forget or reset has
/// moved it.
final class NetworkPairingRequests: @unchecked Sendable {
    enum Admission: Equatable { case admitted, busy, cancelled }

    private let lock = NSLock()
    private var request: String?
    private var requestRevision = 0
    private var revision = 0
    private var ended = false
    private var cancelled = Set<String>()

    func admit(_ id: String) -> Admission {
        lock.withLock {
            guard !ended, !cancelled.contains(id) else { return .cancelled }
            guard request == nil else { return .busy }
            request = id
            requestRevision = revision
            return .admitted
        }
    }

    /// Remembers the cancel and reports whether it names the admitted
    /// request. A malformed ID is ignored without being remembered, and no
    /// cancel is evicted while this owner lives.
    func cancel(_ id: String) -> Bool {
        guard AppSharePairingOptions.isToken(id) else { return false }
        return lock.withLock {
            guard !ended else { return false }
            cancelled.insert(id)
            return request == id
        }
    }

    /// Whether the admitted request `id` may still start or commit: it is the
    /// one admitted ID, was admitted at the current removal revision, and no
    /// cancel named it. Called on the store boundary.
    func admitsWork(_ id: String) -> Bool {
        lock.withLock { !ended && request == id && requestRevision == revision && !cancelled.contains(id) }
    }

    func release(_ id: String) {
        lock.withLock { if request == id { request = nil } }
    }

    /// A forget or reset moved the store: an admission from before it can no
    /// longer start or save against the post-removal list.
    func noteRemoval() {
        lock.withLock { revision += 1 }
    }

    func end() {
        lock.withLock {
            ended = true
            request = nil
            cancelled.removeAll()
        }
    }
}

@MainActor
final class PairingPresentationSlot {
    static let shared = PairingPresentationSlot()
    #if os(iOS)
    var home: HomePresentation?
    #endif
    private(set) var activePairing: PairingPresentationDriver?
    private let waitForAttachmentCheck: PairingAttachmentWait

    init(waitForAttachmentCheck: @escaping PairingAttachmentWait = { try await Task.sleep(for: .seconds(2)) }) {
        self.waitForAttachmentCheck = waitForAttachmentCheck
    }

    // The bridge can call from any queue. Check config before crossing to main,
    // looking up a view, or constructing the scanner.
    nonisolated static func admit(_ options: [String: Any]?, in bundle: Bundle = .main,
                                  resolve: (String) -> Void) -> AppSharePairingOptions? {
        guard AppSharePairingPresenterGate.isAvailable(in: bundle) else {
            resolve(NetworkPairing.safeError(AppSharePairingPresenterGate.gateError(in: bundle)))
            return nil
        }
        guard let parsed = AppSharePairingOptions.parse(options) else {
            resolve(NetworkPairing.safeError("invalid-request"))
            return nil
        }
        guard parsed.anchorTag != nil else {
            resolve(NetworkPairing.safeError("anchor-required"))
            return nil
        }
        // The production JS interface always sends its non-secret request
        // handle; without one a later cancel could not name this attempt.
        guard parsed.requestId != nil else {
            resolve(NetworkPairing.safeError("invalid-request"))
            return nil
        }
        return parsed
    }

    func present(_ options: AppSharePairingOptions, requestId: String, boundary: any PairingBoundaryPort,
                 in bundle: Bundle = .main, route: (Int) -> PairingHostRoute,
                 resolve: @escaping (String) -> Void) {
        #if os(iOS)
        guard home == nil else { resolve(NetworkPairing.safeError("busy")); return }
        #endif
        guard activePairing == nil else {
            resolve(NetworkPairing.safeError("busy"))
            return
        }
        guard let tag = options.anchorTag else {
            resolve(NetworkPairing.safeError("anchor-required"))
            return
        }
        let makeHost: PairingHostFactory
        switch route(tag) {
        case .unavailable:
            resolve(NetworkPairing.safeError("anchor-unavailable"))
            return
        case .notPresentable:
            resolve(NetworkPairing.safeError("not-presentable"))
            return
        case .ready(let factory):
            makeHost = factory
        }
        let driver = PairingPresentationDriver(boundary: boundary, selectedPeer: options.selectedPeer,
                                               requestId: requestId,
                                               waitForAttachmentCheck: waitForAttachmentCheck) { [weak self] reply in
            self?.activePairing = nil
            resolve(reply)
        }
        activePairing = driver
        driver.present(makeHost: makeHost, in: bundle)
    }
}

@MainActor
final class PairingPresentationDriver {
    private var lease = PairingPresentationLease()
    private weak var boundary: (any PairingBoundaryPort)?
    private let selectedPeer: String?
    /// The one JS request this presentation was admitted for. A cancel names
    /// it; a replacement has a different one, so an old cancel cannot reach it.
    private let requestId: String
    private let waitForAttachmentCheck: PairingAttachmentWait
    private let finish: (String) -> Void
    private var host: (any PairingHostPort)?
    private var model: AppSharePairingScannerModel?
    private var observation: AnyCancellable?
    private var watchdog: Task<Void, Never>?

    init(boundary: any PairingBoundaryPort, selectedPeer: String?, requestId: String,
         waitForAttachmentCheck: @escaping PairingAttachmentWait, finish: @escaping (String) -> Void) {
        self.boundary = boundary
        self.selectedPeer = selectedPeer
        self.requestId = requestId
        self.waitForAttachmentCheck = waitForAttachmentCheck
        self.finish = finish
    }

    func present(makeHost: PairingHostFactory, in bundle: Bundle) {
        let model = AppSharePairingScannerModel(
            control: makeControl(),
            isPairingEnabled: { PairingAvailability.isEnabled(in: bundle) },
            isCameraConfigured: { PairingAvailability.cameraConfigured(in: bundle) })
        self.model = model
        observation = model.$result.sink { [weak self] result in
            // Leave Combine's willSet before reading the phase or changing the model.
            DispatchQueue.main.async { [weak self] in
                self?.scannerChanged(result)
            }
        }
        let host = makeHost(model, PairingHostEvents(
            appeared: { [weak self] in self?.didAppear() },
            attachmentChanged: { [weak self] in self?.checkDetachment() },
            closeRequested: { [weak self] in self?.requestClose() },
            callerSceneDisconnected: { [weak self] in self?.endPresentation(.callerSceneDisconnected) }))
        self.host = host
        host.present()
        // UIKit may establish the presentation relationship after present returns.
        if lease.visual == .presenting { watchAttachment() }
    }

    private func makeControl() -> PairingScannerControl {
        PairingScannerControl(
            card: { [weak self] in
                guard let self, self.lease.acceptsInput, let attempt = self.lease.attempt,
                      let card = self.boundary?.currentCard(), card.attempt == attempt else { return nil }
                return PairingScannerCard(code: card.code, mac: card.mac, prompt: card.prompt, attempt: attempt)
            },
            answer: { [weak self] prompt, accepted in
                guard let self, self.lease.acceptsInput, let attempt = self.lease.attempt,
                      let card = self.boundary?.currentCard(), card.attempt == attempt,
                      card.prompt == prompt else { return false }
                return self.boundary?.answerCard(prompt: prompt, accepted: accepted) ?? false
            },
            dismiss: { [weak self] attempt in self?.cancelAttempt(attempt) ?? false },
            outcome: { [weak self] in self?.lease.result.map(presenterOutcome) },
            observe: { _ in PairingScannerObservation {} })
    }

    private func scannerChanged(_ result: PairingScannerResult) {
        guard !lease.closing else { return }
        switch result.phase {
        case "recognized":
            startIfRecognized()
        case "unavailable", "unconfigured":
            guard lease.attempt == nil else { return }
            lease.preAttemptError = result.error ?? "pairing-unavailable"
            requestClose()
        default:
            break
        }
    }

    private func startIfRecognized() {
        guard lease.acceptsInput, lease.attempt == nil, let model,
              model.result.phase == "recognized" else { return }
        // React can remove or move the initiating view between appearance and
        // QR recognition. Recheck on main before taking the secret.
        guard host?.hasCallerOwnership == true else {
            callerUnavailable()
            return
        }
        guard let boundary else {
            requestClose()
            return
        }
        guard var link = model.consumeLink() else { return }
        defer { EmbeddedPairLink.wipe(&link.secret) }
        let attempt = boundary.startNativePairing(link: link, selectedPeer: selectedPeer,
                                                  requestId: requestId) { [weak self] reply in
            // One attempt per driver. A weak reference to this exact driver
            // fences both early callbacks and callbacks from an old lease.
            DispatchQueue.main.async { [weak self] in self?.didReceive(reply) }
        }
        guard let attempt else {
            requestClose()
            return
        }
        lease.attempt = attempt
        model.noteStartedAttempt(attempt)
        boundary.observePresentationCard(for: attempt) { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.lease.acceptsInput, self.lease.attempt == attempt,
                      let model = self.model else { return }
                model.pushed(id: model.presentationID)
            }
        }
    }

    private func didReceive(_ reply: String) {
        guard lease.attempt != nil, lease.result == nil else { return }
        // This is the attempt's outcome at the native boundary. A later
        // reset or forget can change the store without changing this reply.
        lease.result = reply
        if !lease.closing { model?.refresh() }
        finishIfDone()
    }

    private func didAppear() {
        guard lease.visual == .presenting else { return }
        lease.visual = .appeared
        watchdog?.cancel()
        watchdog = nil
        if lease.closing {
            dismissHost()
        } else if host?.hasCallerOwnership != true {
            callerUnavailable()
        } else {
            startIfRecognized()
        }
    }

    private func callerUnavailable() {
        lease.preAttemptError = "not-presentable"
        requestClose()
    }

    private func cancelAttempt(_ attempt: Int) -> Bool {
        guard lease.attempt == attempt, lease.result == nil, !lease.cancellationRequested else { return false }
        lease.cancellationRequested = true
        return boundary?.dismissCard(attempt: attempt) ?? false
    }

    func cancelIfOwned(by caller: any PairingBoundaryPort) {
        if boundary === caller { requestClose() }
    }

    /// Request-scoped cancel from JS: only the admitted request ID of this
    /// exact presentation, owned by this exact module, may end it. A stale ID,
    /// a replacement's ID or a cancel meant for a Home pairing matches nothing.
    func cancelIfOwned(by caller: any PairingBoundaryPort, requestId: String) {
        if boundary === caller, self.requestId == requestId { requestClose() }
    }

    private func requestClose() {
        guard !lease.closing else { return }
        lease.closing = true
        if let attempt = lease.attempt {
            _ = cancelAttempt(attempt)
            boundary?.unobserveCard(for: attempt)
        }
        observation?.cancel()
        model?.dismiss()
        if lease.visual == .appeared { dismissHost() }
    }

    private func dismissHost() {
        lease.visual = .dismissing
        host?.dismiss()
        checkDetachment()
        if lease.visual == .dismissing { watchAttachment() }
    }

    private func checkDetachment() {
        guard host?.isDetached == true else { return }
        endPresentation(.detached)
    }

    private func endPresentation(_ reason: PairingPresentationLease.End) {
        if case .ended = lease.visual { return }
        lease.visual = .ended(reason)
        watchdog?.cancel()
        watchdog = nil
        requestClose()
        finishIfDone()
    }

    private func watchAttachment() {
        guard watchdog == nil else { return }
        watchdog = Task { [weak self, waitForAttachmentCheck] in
            while !Task.isCancelled {
                do { try await waitForAttachmentCheck() } catch { return }
                guard !Task.isCancelled, let self else { return }
                // Missing UIKit callbacks never imply that the host is gone.
                self.checkDetachment()
            }
        }
    }

    private func finishIfDone() {
        guard let reply = lease.finishIfDone() else { return }
        // The caller can reopen from inside the callback.
        finish(reply)
        host = nil
        model = nil
        observation = nil
    }
}

#if os(iOS)
import ExpoModulesCore
import SwiftUI
import UIKit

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
            case "restrictedTitle": restrictedTitle = value
            case "restrictedBody": restrictedBody = value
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

extension AppShareNetworkModule: PairingBoundaryPort {
    func observePresentationCard(for attempt: Int, onUpdate: @escaping () -> Void) {
        observeCard(for: attempt) { _ in onUpdate() }
    }

    func pairingAvailable() -> Bool {
        AppSharePairingPresenterGate.isAvailable()
    }

    func startPairingPresentation(options: [String: Any]?, promise: Promise) {
        guard let parsed = PairingPresentationSlot.admit(options, resolve: { promise.resolve($0) }) else { return }
        // Admission already checked the shape; this is the one ID the request
        // table and the driver correlate on.
        guard let requestId = parsed.requestId else {
            promise.resolve(NetworkPairing.safeError("invalid-request"))
            return
        }
        switch pairingRequests.admit(requestId) {
        case .admitted:
            break
        case .busy:
            promise.resolve(NetworkPairing.safeError("busy"))
            return
        case .cancelled:
            promise.resolve(NetworkPairing.safeError("cancelled"))
            return
        }
        // The non-secret mount token names the anchor instance; the numeric tag
        // alone can name a replacement view. It is not part of the screen
        // options and never carries QR content, digits or a route. Omitted
        // tokens keep the older admission shape; this app always sends one.
        let expectedMount = (options?["mountToken"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        DispatchQueue.main.async { [weak self] in
            // The main hop re-checks the whole admission: a cancel or a
            // forget/reset that landed after admission refuses presentation.
            guard let self, self.ownsPairingPresentation(),
                  self.pairingRequests.admitsWork(requestId) else {
                self?.pairingRequests.release(requestId)
                promise.resolve(NetworkPairing.safeError("cancelled"))
                return
            }
            PairingPresentationSlot.shared.present(parsed, requestId: requestId, boundary: self, route: { tag in
                guard let context = self.appContext,
                      let anchor = context.findView(withTag: tag, ofType: AppSharePairingAnchorView.self) else {
                    return .unavailable
                }
                // A tag can name a replacement view before the first lookup.
                // Reject it before any presentation; the original identity
                // check stays in the registered closure below.
                if let expectedMount, PairingAnchorMount.token(of: anchor) != expectedMount {
                    return .unavailable
                }
                return anchor.route(copy: parsed.copy) { [weak context, weak anchor] in
                    guard let anchor else { return false }
                    return context?.findView(withTag: tag, ofType: AppSharePairingAnchorView.self) === anchor
                }
            }, resolve: { [weak self] reply in
                self?.pairingRequests.release(requestId)
                promise.resolve(reply)
            })
        }
    }
}

@MainActor
final class AppSharePairingHostController: UIHostingController<AppSharePairingScannerScreen>,
                                            PairingHostPort, UIAdaptivePresentationControllerDelegate {
    private weak var presenter: UIViewController?
    private weak var anchor: AppSharePairingAnchorView?
    private weak var callerWindow: UIWindow?
    private weak var callerScene: UIWindowScene?
    private let isAnchorRegistered: @MainActor () -> Bool
    private let events: PairingHostEvents

    init(model: AppSharePairingScannerModel, copy: PairingScreenCopy, anchor: AppSharePairingAnchorView,
         window: UIWindow, scene: UIWindowScene, presenter: UIViewController,
         isAnchorRegistered: @escaping @MainActor () -> Bool, events: PairingHostEvents) {
        self.anchor = anchor
        self.callerWindow = window
        self.callerScene = scene
        self.presenter = presenter
        self.isAnchorRegistered = isAnchorRegistered
        self.events = events
        super.init(rootView: AppSharePairingScannerScreen(model: model, copy: copy, onDismiss: events.closeRequested))
        modalPresentationStyle = .formSheet
        NotificationCenter.default.addObserver(self, selector: #selector(callerSceneDidDisconnect(_:)),
                                               name: UIScene.didDisconnectNotification, object: scene)
    }

    @MainActor @preconcurrency required dynamic init?(coder: NSCoder) { nil }

    var isDetached: Bool {
        presentingViewController == nil && viewIfLoaded?.window == nil && !isBeingPresented && !isBeingDismissed
    }

    var hasCallerOwnership: Bool {
        guard let window = callerWindow, let scene = callerScene, window.windowScene === scene,
              !window.isHidden, anchor?.window === window, viewIfLoaded?.window === window,
              scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive else {
            return false
        }
        return isAnchorRegistered()
    }

    func present() {
        presenter?.present(self, animated: true) { [weak self] in self?.events.attachmentChanged() }
        presentationController?.delegate = self
    }

    func dismiss() {
        guard let window = callerWindow, let scene = callerScene, window.windowScene === scene,
              viewIfLoaded?.window == nil || viewIfLoaded?.window === window,
              !isBeingDismissed, let presenter = presentingViewController,
              presenter.viewIfLoaded?.window == nil || presenter.viewIfLoaded?.window === window,
              !presenter.isBeingDismissed else { return }
        dismiss(animated: true) { [weak self] in self?.events.attachmentChanged() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        presentationController?.delegate = self
        events.appeared()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController?.isBeingDismissed == true {
            events.closeRequested()
        }
        // UIKit can clear the presentation relationship after this callback.
        DispatchQueue.main.async { [weak self] in self?.events.attachmentChanged() }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        guard presentationController.presentedViewController === self else { return }
        events.attachmentChanged()
    }

    @objc private func callerSceneDidDisconnect(_ notification: Notification) {
        guard let scene = callerScene, let removed = notification.object as? UIWindowScene, removed === scene else {
            return
        }
        if let mountedWindow = viewIfLoaded?.window {
            guard mountedWindow === callerWindow,
                  mountedWindow.windowScene == nil || mountedWindow.windowScene === scene else { return }
        }
        // The OS removed this scene. UIKit may still retain the controller
        // relationship, so end the lease without asking UIKit to dismiss.
        events.callerSceneDisconnected()
    }
}
#endif
