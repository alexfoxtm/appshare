import Foundation

// Compile the native presenter, anchor and scanner model with the AppShare
// pairing sources, then run with TMPDIR set to a disposable fixture directory.

var failures = 0
func check(_ name: String, _ cond: @autoclosure () -> Bool, _ detail: String = "") {
    if cond() {
        print("PASS \(name)")
    } else {
        failures += 1
        print("FAIL \(name) \(detail)")
    }
}

// MARK: - Fake channel (real PairingChannel contract, scripted read)

final class FakePairingChannel: PairingChannel, @unchecked Sendable {
    var tlsPin: Data
    var deviceFingerprint: Data
    var read: () async throws -> PairResult

    init(pin: Data, read: @escaping () async throws -> PairResult) {
        self.tlsPin = pin
        self.deviceFingerprint = Data((100..<132).map { UInt8($0) })
        self.read = read
    }

    func sendPairRequest(_ request: PairRequest) async throws {}
    func readResult(deadline: TimeInterval) async throws -> PairResult { try await read() }
    func sendCompareAnswer(_ answer: PairCompareAnswer) async throws {}
    func close() {}
}

struct NeverError: Error {}

func suspendForever() async throws -> PairResult {
    try await Task.sleep(nanoseconds: 60_000_000_000)
    throw NeverError()
}

func failFast() async throws -> PairResult {
    throw NeverError() // maps to .unverifiedPeer: no result, no wait
}

let fingerprint = Data((0..<32).map { UInt8($0) })
let secret = Data(repeating: 0xAB, count: 32)
guard let link = EmbeddedPairLink(node: "mac-mini-7", fingerprint: fingerprint, secret: secret) else {
    print("FAIL fixture-link could not build a valid EmbeddedPairLink")
    exit(1)
}

// MARK: - Availability bundles (the before-camera guard inputs, no camera)

let tmp = FileManager.default.temporaryDirectory
func makeBundle(name: String, plist: String) -> Bundle {
    let dir = tmp.appendingPathComponent(name)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try! plist.write(to: dir.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)
    return Bundle(path: dir.path)!
}
let onBundle = makeBundle(name: "PresenterAvailOn.bundle", plist: """
    <?xml version="1.0" encoding="UTF-8"?>
    <plist version="1.0"><dict>
        <key>AppSharePairingEnabled</key><true/>
        <key>NSCameraUsageDescription</key><string>Scan test.</string>
    </dict></plist>
    """)
let offBundle = makeBundle(name: "PresenterAvailOff.bundle", plist: """
    <?xml version="1.0" encoding="UTF-8"?>
    <plist version="1.0"><dict>
        <key>NSCameraUsageDescription</key><string>Scan test.</string>
    </dict></plist>
    """)
let noUsageBundle = makeBundle(name: "PresenterAvailNoUsage.bundle", plist: """
    <?xml version="1.0" encoding="UTF-8"?>
    <plist version="1.0"><dict>
        <key>AppSharePairingEnabled</key><true/>
    </dict></plist>
    """)

// 0. Gate: configuration only, no camera.
check("gate-on", AppSharePairingPresenterGate.isAvailable(in: onBundle))
check("gate-off", !AppSharePairingPresenterGate.isAvailable(in: offBundle))
check("gate-no-usage", !AppSharePairingPresenterGate.isAvailable(in: noUsageBundle))
check("gate-error-off", AppSharePairingPresenterGate.gateError(in: offBundle) == "pairing-unavailable")
check("gate-error-no-usage", AppSharePairingPresenterGate.gateError(in: noUsageBundle) == "camera-unconfigured")

// 2. Strict options admission (P7): malformed explicit values reject.
do {
    check("options-nil", AppSharePairingOptions.parse(nil) != nil)
    check("options-empty", AppSharePairingOptions.parse([:])?.selectedPeer == nil)
    let ok = AppSharePairingOptions.parse(["selectedPeer": "mac-mini-7"])
    check("options-peer-ok", ok?.selectedPeer == "mac-mini-7")
    check("options-peer-bad-charset", AppSharePairingOptions.parse(["selectedPeer": "mac mini!"]) == nil)
    check("options-peer-empty", AppSharePairingOptions.parse(["selectedPeer": ""]) == nil)
    check("options-peer-nonstring-int", AppSharePairingOptions.parse(["selectedPeer": 42]) == nil)
    check("options-peer-nonstring-null", AppSharePairingOptions.parse(["selectedPeer": NSNull()]) == nil)
    check("options-copy-nondict", AppSharePairingOptions.parse(["copy": "words"]) == nil)
    let mixed = AppSharePairingOptions.parse(["copy": ["done": "Finished", "n": 7] as [String: Any]])
    check("options-copy-coerces", mixed?.copy == ["done": "Finished"], "\(String(describing: mixed?.copy))")
    let unknown = AppSharePairingOptions.parse(["copy": ["futureKey": "x"]])
    check("options-copy-unknown-rides", unknown?.copy == ["futureKey": "x"])
}

// 3. Safe-reply decoding (onResult is authoritative).
do {
    let good = presenterOutcome(of: "{\"ok\":true,\"peer\":\"m\",\"appId\":\"a\",\"macKey\":\"k\",\"environmentId\":\"e\"}")
    check("outcome-success", good == PairingScannerOutcome(succeeded: true, error: nil))
    let bad = presenterOutcome(of: "{\"ok\":false,\"error\":\"refused-declined\"}")
    check("outcome-code", bad == PairingScannerOutcome(succeeded: false, error: "refused-declined"))
    check("outcome-garbage", presenterOutcome(of: "not json") == PairingScannerOutcome(succeeded: false, error: "not-paired"))
    check("outcome-no-error", presenterOutcome(of: "{\"ok\":false}") == PairingScannerOutcome(succeeded: false, error: "not-paired"))
}

// 4. Saved result wins over a stale dismissal (P4, real coordinator).
do {
    let coordinator = PairingCoordinator()
    let channel = FakePairingChannel(pin: fingerprint, read: suspendForever)
    let attempt = coordinator.start(link: link, selectedPeer: nil, existing: [],
                                    environmentID: { "appshare-\($0)" },
                                    deviceName: "iPad", deviceModel: nil, macLabel: "Mac mini",
                                    open: { _, _ in channel },
                                    onVerified: { _, _ in })
    // The terminal lands (verified + saved + retired); a late Done for the
    // finished attempt must report false so the save stands and `cancelled`
    // is never resolved for it. Retirement keeps the generation (no bump),
    // so the finished result still reads current — it is the dismissal that
    // is rejected, not the result that is dropped.
    coordinator.retirePeer(attempt)
    check("retired-dismiss-rejected", coordinator.cancelIfCurrent(attempt) == false)
    check("retired-keeps-result", coordinator.isCurrent(attempt))
}

// 5. Supersede fencing (real coordinator): the old attempt is dead.
do {
    let coordinator = PairingCoordinator()
    let channel = FakePairingChannel(pin: fingerprint, read: suspendForever)
    let starter: (PairingCoordinator) -> Int = { c in
        c.start(link: link, selectedPeer: nil, existing: [],
                environmentID: { "appshare-\($0)" },
                deviceName: "iPad", deviceModel: nil, macLabel: "Mac mini",
                open: { _, _ in channel },
                onVerified: { _, _ in })
    }
    let a = starter(coordinator)
    let b = starter(coordinator)
    check("supersede-old-dead", b != a && !coordinator.isCurrent(a) && coordinator.isCurrent(b))
    check("stale-dismiss-quiet", coordinator.cancelIfCurrent(a) == false)
    check("current-dismiss-wins", coordinator.cancelIfCurrent(b) == true)
}

// 6. Prompt single-use through the real decision (no fake control).
do {
    let coordinator = PairingCoordinator()
    let channel = FakePairingChannel(pin: fingerprint, read: suspendForever)
    let attempt = coordinator.start(link: link, selectedPeer: nil, existing: [],
                                    environmentID: { "appshare-\($0)" },
                                    deviceName: "iPad", deviceModel: nil, macLabel: "Mac mini",
                                    open: { _, _ in channel },
                                    onVerified: { _, _ in })
    var card: PairingCoordinator.DisplayedCard?
    for _ in 0..<500 {
        if let live = coordinator.displayedCard() { card = live; break }
        // Async yield, not usleep: this file has a top-level await, so the
        // body runs on the cooperative pool and a blocking sleep starves the
        // very tasks installing the card.
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    check("real-card-installs", card != nil && card?.attempt == attempt)
    if let card {
        check("real-answer-lands", coordinator.answer(prompt: card.prompt, accepted: true) == true)
        check("real-answer-single-use", coordinator.answer(prompt: card.prompt, accepted: true) == false)
        check("real-answer-foreign", coordinator.answer(prompt: card.prompt &+ 1, accepted: true) == false)
    }
    coordinator.cancel()
}

// 7. Early callback, both directions (real exchange, B2 wiring).
do {
    // Fast failure + slow decision: the terminal must not wait for the
    // observer/decision side. The 3 s sleeper proves non-waiting.
    let t0 = Date()
    let outcome = await NetworkPairing.run(link: link, selectedPeer: nil, existing: [],
                                           environmentID: { "appshare-\($0)" },
                                           deviceName: "iPad", deviceModel: nil, macLabel: "Mac mini",
                                           open: { _ in FakePairingChannel(pin: fingerprint, read: failFast) },
                                           decide: { _, _ in
                                               try? await Task.sleep(nanoseconds: 3_000_000_000)
                                               return true
                                           })
    let fastFail = Date().timeIntervalSince(t0)
    if case .failure = outcome {
        check("early-failure-settles", true)
    } else {
        check("early-failure-settles", false, "\(outcome)")
    }
    check("early-failure-fast", fastFail < 2.0, "\(fastFail)s")

    // Immediate deny + never-resolving read: the decision side settles
    // without waiting for the result side.
    let t1 = Date()
    let denied = await NetworkPairing.run(link: link, selectedPeer: nil, existing: [],
                                          environmentID: { "appshare-\($0)" },
                                          deviceName: "iPad", deviceModel: nil, macLabel: "Mac mini",
                                          open: { _ in FakePairingChannel(pin: fingerprint, read: suspendForever) },
                                          decide: { _, _ in false },
                                          timeouts: PairingTimeouts(overall: 20, read: 20))
    let fastDeny = Date().timeIntervalSince(t1)
    if case .failure(.denied) = denied {
        check("early-deny-settles", true)
    } else {
        check("early-deny-settles", false, "\(denied)")
    }
    check("early-deny-fast", fastDeny < 5.0, "\(fastDeny)s")
}

// 8. Saved preflight and lost answers (real exchange).
do {
    final class Opens: @unchecked Sendable { var count = 0 }
    let opens = Opens()
    let duplicate = await NetworkPairing.run(link: link, selectedPeer: nil, existing: [], saved: .duplicate,
                                             environmentID: { "appshare-\($0)" },
                                             deviceName: "iPad", deviceModel: nil, macLabel: "Mac mini",
                                             open: { _ in
                                                 opens.count += 1
                                                 return FakePairingChannel(pin: fingerprint, read: failFast)
                                             },
                                             decide: { _, _ in true })
    check("saved-duplicate-refused-before-open", duplicate == .failure(.duplicate) && opens.count == 0,
          "\(duplicate) opens \(opens.count)")
    let replace = await NetworkPairing.run(link: link, selectedPeer: nil, existing: [], saved: .rePairRequired,
                                           environmentID: { "appshare-\($0)" },
                                           deviceName: "iPad", deviceModel: nil, macLabel: "Mac mini",
                                           open: { _ in
                                               opens.count += 1
                                               return FakePairingChannel(pin: fingerprint, read: failFast)
                                           },
                                           decide: { _, _ in true })
    check("saved-replace-refused-before-open", replace == .failure(.rePairRequired) && opens.count == 0,
          "\(replace) opens \(opens.count)")
    check("saved-codes", NetworkPairing.safeCode(.duplicate) == "duplicate"
          && NetworkPairing.safeCode(.rePairRequired) == "re-pair-required"
          && NetworkPairing.safeCode(.unconfirmed) == "unconfirmed")

    // Codes Match, then the Mac's answer is lost: unconfirmed (the Mac may
    // have trusted this device), not a plain read failure. The gate makes the
    // event order deterministic.
    actor Gate {
        private var accepted = false
        func mark() { accepted = true }
        func wait() async { while !accepted { await Task.yield() } }
    }
    let gate = Gate()
    let lost = await NetworkPairing.run(link: link, selectedPeer: nil, existing: [],
                                        environmentID: { "appshare-\($0)" },
                                        deviceName: "iPad", deviceModel: nil, macLabel: "Mac mini",
                                        open: { _ in FakePairingChannel(pin: fingerprint, read: {
                                            await gate.wait()
                                            throw NeverError()
                                        }) },
                                        decide: { _, _ in await gate.mark(); return true },
                                        timeouts: PairingTimeouts(overall: 5, read: 5))
    check("accepted-lost-read-is-unconfirmed", lost == .failure(.unconfirmed), "\(lost)")

    // Without acceptance the same lost read stays a plain failure.
    let lostNoVote = await NetworkPairing.run(link: link, selectedPeer: nil, existing: [],
                                              environmentID: { "appshare-\($0)" },
                                              deviceName: "iPad", deviceModel: nil, macLabel: "Mac mini",
                                              open: { _ in FakePairingChannel(pin: fingerprint, read: failFast) },
                                              decide: { _, _ in
                                                  try? await Task.sleep(nanoseconds: 3_000_000_000)
                                                  return true
                                              })
    check("unaccepted-lost-read-is-unverified", lostNoVote == .failure(.unverifiedPeer), "\(lostNoVote)")

    // Codes Match, then the deadline passes with no answer: unconfirmed too.
    let fresh = Gate()
    let expired = await NetworkPairing.run(link: link, selectedPeer: nil, existing: [],
                                           environmentID: { "appshare-\($0)" },
                                           deviceName: "iPad", deviceModel: nil, macLabel: "Mac mini",
                                           open: { _ in FakePairingChannel(pin: fingerprint, read: suspendForever) },
                                           decide: { _, _ in await fresh.mark(); return true },
                                           timeouts: PairingTimeouts(overall: 0.3, read: 0.3))
    check("accepted-deadline-is-unconfirmed", expired == .failure(.unconfirmed), "\(expired)")
}

// MARK: - The production driver, scanner model and admission slot

final class FakeWindow {}

@MainActor
final class FakeController: PairingWindowedController {
    let pairingWindow: FakeWindow?
    var presentedViewController: FakeController?
    var isBeingPresented = false
    var isBeingDismissed = false

    init(_ window: FakeWindow?) { pairingWindow = window }
}

@MainActor
final class ScriptedModal: PairingHostPort {
    let model: AppSharePairingScannerModel
    let controller: FakeController
    let events: PairingHostEvents
    let acceptsPresent: Bool
    let isAnchorCurrent: @MainActor () -> Bool
    var isMountedInCallerWindow = false
    private(set) var isDetached = true
    private(set) var dismissals = 0

    init(_ model: AppSharePairingScannerModel, _ controller: FakeController,
         _ events: PairingHostEvents, acceptsPresent: Bool, isAnchorCurrent: @escaping @MainActor () -> Bool) {
        self.model = model
        self.controller = controller
        self.events = events
        self.acceptsPresent = acceptsPresent
        self.isAnchorCurrent = isAnchorCurrent
    }

    var hasCallerOwnership: Bool { isMountedInCallerWindow && isAnchorCurrent() }

    func present() { isDetached = !acceptsPresent }
    func dismiss() { dismissals += 1 } // No completion, even if dismiss was accepted.

    func attach() { isDetached = false }

    func appear(inCallerWindow: Bool = true) {
        isMountedInCallerWindow = inCallerWindow
        model.present()
        events.appeared()
    }

    func done() {
        model.dismiss()
        events.closeRequested()
    }

    func detach() {
        isDetached = true
        events.attachmentChanged()
    }
}

@MainActor
final class ScriptedBoundary: PairingBoundaryPort {
    var callbacks: [(String) -> Void] = []
    var dismissed: [Int] = []
    var removed: [Int] = []
    var selectedPeers: [String?] = []
    var startedRequests: [String] = []
    var liveCard: PairingCoordinator.DisplayedCard?
    var cardUpdate: (() -> Void)?
    var synchronousStartReply: String?
    var acceptsStart = true
    var cancelWins = true
    var answers: [UInt64] = []

    func startNativePairing(link: EmbeddedPairLink, selectedPeer: String?, requestId: String,
                            onResult: @escaping (String) -> Void) -> Int? {
        guard acceptsStart else { return nil }
        callbacks.append(onResult)
        selectedPeers.append(selectedPeer)
        startedRequests.append(requestId)
        if let synchronousStartReply { onResult(synchronousStartReply) }
        return callbacks.count
    }

    func currentCard() -> PairingCoordinator.DisplayedCard? { liveCard }

    func answerCard(prompt: UInt64, accepted: Bool) -> Bool {
        answers.append(prompt)
        return accepted
    }

    func dismissCard(attempt: Int) -> Bool {
        dismissed.append(attempt)
        if cancelWins { callbacks[attempt - 1](NetworkPairing.safeError("cancelled")) }
        return cancelWins
    }

    func observePresentationCard(for attempt: Int, onUpdate: @escaping () -> Void) { cardUpdate = onUpdate }

    func unobserveCard(for attempt: Int) {
        removed.append(attempt)
        cardUpdate = nil
    }
}

@MainActor
final class PresentationFixture {
    let slot: PairingPresentationSlot
    let boundary = ScriptedBoundary()
    var anchors: [Int: (FakeWindow, FakeController)] = [:]
    var lookups: [Int] = []
    var modals: [ScriptedModal] = []
    var replies: [String] = []
    var acceptsPresent = true
    var onReply: ((String) -> Void)?
    let requests = NetworkPairingRequests()
    /// One admitted request waiting for the main-queue hop, exactly as the
    /// module holds it between the JS admission and presentation.
    private var pending: (AppSharePairingOptions, String)?
    private var calls = 0

    init(slot: PairingPresentationSlot? = nil) {
        self.slot = slot ?? PairingPresentationSlot()
    }

    private func settle(_ reply: String) {
        replies.append(reply)
        onReply?(reply)
    }

    /// Admits and (unless `deferred`) presents. `deferred` models the
    /// production hop: the request is admitted on the JS side and only
    /// `deliver` presents it on main.
    @discardableResult
    func open(_ tag: Int, requestId: String? = nil, deferred: Bool = false) -> String {
        calls += 1
        let id = requestId ?? "request-\(calls)"
        call(["anchorTag": Double(tag), "selectedPeer": "mac-mini-7", "requestId": id], deferred: deferred)
        return id
    }

    /// The main-queue half of `scanAndPair`: present only while the admission
    /// is still valid, exactly like the module.
    func deliver() {
        guard let (admitted, requestId) = pending else { return }
        pending = nil
        guard requests.admitsWork(requestId) else {
            requests.release(requestId)
            settle(NetworkPairing.safeError("cancelled"))
            return
        }
        present(admitted, requestId: requestId)
    }

    /// The synchronous JS cancel: it reaches only the presentation admitted for
    /// this exact ID, through the same driver check the module uses.
    func cancel(_ requestId: String) {
        guard requests.cancel(requestId) else { return }
        slot.activePairing?.cancelIfOwned(by: boundary, requestId: requestId)
    }

    func call(_ options: [String: Any]?, in bundle: Bundle = onBundle, deferred: Bool = false) {
        let resolve: (String) -> Void = { [unowned self] reply in settle(reply) }
        guard let admitted = PairingPresentationSlot.admit(options, in: bundle, resolve: resolve) else { return }
        guard let requestId = admitted.requestId else {
            resolve(NetworkPairing.safeError("invalid-request"))
            return
        }
        switch requests.admit(requestId) {
        case .admitted: break
        case .busy: resolve(NetworkPairing.safeError("busy")); return
        case .cancelled: resolve(NetworkPairing.safeError("cancelled")); return
        }
        if deferred {
            pending = (admitted, requestId)
        } else {
            present(admitted, requestId: requestId)
        }
    }

    private func present(_ admitted: AppSharePairingOptions, requestId: String) {
        slot.present(admitted, requestId: requestId, boundary: boundary, in: onBundle, route: { tag in
            lookups.append(tag)
            guard let (window, initial) = anchors[tag] else { return .unavailable }
            guard let presenter = PairingAnchorResolver.presenter(from: initial, in: window) else {
                return .notPresentable
            }
            return .ready { [unowned self] model, events in
                let modal = ScriptedModal(model, presenter, events, acceptsPresent: acceptsPresent) { [weak self] in
                    guard let (currentWindow, currentAnchor) = self?.anchors[tag] else { return false }
                    return currentWindow === window && currentAnchor === initial
                }
                modals.append(modal)
                return modal
            }
        }, resolve: { [unowned self] reply in
            requests.release(requestId)
            settle(reply)
        })
    }
}

@MainActor
func drainPresenterCallbacks() async {
    await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
    }
}

@MainActor
func provePresenter() async {
    let cancelled = NetworkPairing.safeError("cancelled")
    let busy = NetworkPairing.safeError("busy")
    let wrongMac = NetworkPairing.safeError("wrong-mac")
    let saved = #"{"ok":true,"peer":"mac-mini-7","appId":"app","macKey":"public","environmentId":"env"}"#

    let a = FakeWindow()
    let b = FakeWindow()
    let controllerA = FakeController(a)
    let controllerB = FakeController(b)
    let topB = FakeController(b)
    controllerB.presentedViewController = topB
    let f = PresentationFixture()
    f.anchors = [11: (a, controllerA), 22: (b, controllerB)]

    f.call(["anchorTag": 22], in: offBundle)
    f.call(["anchorTag": "invalid"], in: offBundle)
    f.call(["anchorTag": 22], in: noUsageBundle)
    check("gate-before-validation-and-lookup", f.lookups.isEmpty && f.modals.isEmpty
          && f.replies == [NetworkPairing.safeError("pairing-unavailable"), NetworkPairing.safeError("pairing-unavailable"),
                           NetworkPairing.safeError("camera-unconfigured")])
    f.replies = []
    f.call(nil)
    f.call([:])
    for value: Any in [0, -1, true, NSNull(), "22", 22.1, Double.infinity, Int(Int32.max) + 1] {
        f.call(["anchorTag": value])
    }
    check("anchor-required-or-invalid", f.lookups.isEmpty && f.slot.activePairing == nil
          && f.replies == Array(repeating: NetworkPairing.safeError("anchor-required"), count: 2)
                        + Array(repeating: NetworkPairing.safeError("invalid-request"), count: 8))
    f.replies = []
    f.open(33) // Stale/wrong-type views are collapsed to unavailable by the typed lookup.
    topB.isBeingDismissed = true
    f.open(22)
    topB.isBeingDismissed = false
    controllerB.presentedViewController = controllerA
    f.open(22)
    controllerB.presentedViewController = topB
    check("unavailable-and-unpresentable-allocate-no-lease", f.modals.isEmpty && f.slot.activePairing == nil
          && f.replies == [NetworkPairing.safeError("anchor-unavailable"), NetworkPairing.safeError("not-presentable"),
                           NetworkPairing.safeError("not-presentable")])
    let (probes, probe) = AsyncStream<Void>.makeStream()
    let refused = PresentationFixture(slot: PairingPresentationSlot(waitForAttachmentCheck: {
        var iterator = probes.makeAsyncIterator()
        guard await iterator.next() != nil else { throw CancellationError() }
    }))
    refused.anchors = f.anchors
    refused.acceptsPresent = false
    refused.open(22)
    check("unattached-startup-is-pending-before-first-probe",
          refused.replies.isEmpty && refused.slot.activePairing != nil)
    await withCheckedContinuation { continuation in
        refused.onReply = { _ in continuation.resume() }
        probe.yield()
    }
    check("refusal-with-no-completion-releases-at-watchdog", refused.replies == [cancelled]
          && refused.modals.last?.isDetached == true && refused.slot.activePairing == nil)
    probe.finish()
    refused.onReply = nil

    f.replies = []
    f.acceptsPresent = false

    f.open(22)
    let first = f.modals.last!
    let firstDriver = { [weak driver = f.slot.activePairing] in driver }
    check("accepted-start-can-register-attachment-late", first.isDetached && firstDriver() != nil)
    first.attach()
    f.acceptsPresent = true
    check("second-window-routes-to-its-own-top", first.controller === topB)
    first.appear()
    f.open(11)
    check("overlap-rejected-before-lookup", f.replies == [busy] && f.lookups.last == 22)
    f.replies = []
    check("native-qr-enters-real-model", first.model.ingest(link.url) == .recognized(peer: "mac-mini-7"))
    await drainPresenterCallbacks()
    check("native-start-binds-selected-peer", f.boundary.selectedPeers == ["mac-mini-7"])
    f.boundary.liveCard = .init(code: "123456", mac: "Fixture Mac", prompt: 101, attempt: 1)
    f.boundary.cardUpdate?()
    await drainPresenterCallbacks()
    check("card-delivered-within-native-model", first.model.result.phase == "comparing")
    f.boundary.liveCard = nil
    f.boundary.callbacks[0](saved)
    await drainPresenterCallbacks()
    first.events.attachmentChanged() // A presentation completion does not detach the sheet.
    check("saved-success-keeps-screen-and-owner", f.replies.isEmpty && firstDriver() != nil
          && first.model.result.phase == "succeeded")
    first.done()
    f.open(11)
    check("done-issues-one-dismiss-and-holds-while-attached", first.dismissals == 1 && f.replies == [busy]
          && f.boundary.dismissed.isEmpty && f.slot.activePairing === firstDriver())
    f.replies = []
    f.onReply = { [unowned f] _ in
        check("callback-observes-free-slot-and-detached-host", first.isDetached && f.slot.activePairing == nil)
        f.onReply = nil
        f.open(11)
    }
    first.detach()
    let second = f.modals.last!
    check("success-reopens-in-same-callback", f.replies == [saved] && firstDriver() == nil && second.controller === controllerA)
    second.appear()
    f.boundary.callbacks[0](wrongMac)
    first.events.closeRequested()
    first.events.attachmentChanged()
    await drainPresenterCallbacks()
    check("stale-host-and-reply-do-not-touch-new-lease", second.model.result.phase == "listening"
          && second.dismissals == 0 && f.replies == [saved] && f.slot.activePairing != nil)
    second.detach()
    check("pre-attempt-swipe-releases-once", f.replies == [saved, cancelled] && f.slot.activePairing == nil
          && f.boundary.dismissed.isEmpty)

    f.replies = []
    f.boundary.acceptsStart = false
    let callbacksBeforeRefusal = f.boundary.callbacks.count
    f.open(22)
    let retired = f.modals.last!
    retired.appear()
    _ = retired.model.ingest(link.url)
    await drainPresenterCallbacks()
    check("retired-start-dismisses-without-registering-an-attempt", retired.dismissals == 1 && f.replies.isEmpty
          && f.boundary.callbacks.count == callbacksBeforeRefusal && f.boundary.cardUpdate == nil)
    f.onReply = { [unowned f] _ in
        f.onReply = nil
        f.boundary.acceptsStart = true
        f.open(11)
    }
    retired.detach()
    let reopenedAfterRefusal = f.modals.last!
    retired.events.attachmentChanged()
    check("retired-start-settles-after-detach-and-can-reopen", f.replies == [cancelled]
          && reopenedAfterRefusal !== retired && reopenedAfterRefusal.dismissals == 0 && f.slot.activePairing != nil)
    reopenedAfterRefusal.detach()

    // Drive both orderings of a synchronous cancel callback, a cancellation
    // that loses to a queued save, and external detachment during compare.
    for (name, detachFirst, cancelWins, swipe) in [
        ("cancel-result-first", false, true, false),
        ("cancel-detach-first", true, true, false),
        ("swipe-with-active-attempt", true, true, true),
        ("save-wins-dismiss-race", true, false, false),
    ] {
        f.replies = []
        f.boundary.cancelWins = cancelWins
        f.open(22)
        let modal = f.modals.last!
        let driver = { [weak active = f.slot.activePairing] in active }
        modal.appear()
        _ = modal.model.ingest(link.url)
        await drainPresenterCallbacks()
        let attempt = f.boundary.callbacks.count
        f.boundary.liveCard = .init(code: "234567", mac: "Fixture Mac", prompt: 200, attempt: attempt)
        f.boundary.cardUpdate?()
        await drainPresenterCallbacks()
        check("\(name)-compare-screen-active", modal.model.result.phase == "comparing")
        f.boundary.liveCard = nil
        let before = f.boundary.dismissed
        let authoritativeReply = cancelWins ? cancelled : saved
        if !cancelWins { f.boundary.callbacks[attempt - 1](saved) }
        if swipe { modal.detach() } else { modal.done() }
        if detachFirst {
            modal.detach()
            check("\(name)-detachment-waits-for-result", driver() != nil && f.replies.isEmpty)
        }
        await drainPresenterCallbacks()
        if !detachFirst {
            check("\(name)-result-waits-for-detachment", driver() != nil && f.replies.isEmpty)
            modal.detach()
        }
        f.boundary.callbacks[attempt - 1](wrongMac)
        modal.events.attachmentChanged()
        await drainPresenterCallbacks()
        check("\(name)-settles-once", f.replies == [authoritativeReply] && modal.isDetached
              && f.slot.activePairing == nil && driver() == nil && f.boundary.dismissed == before + [attempt]
              && f.boundary.removed.last == attempt)
    }

    for (name, inCallerWindow) in [("early-close", true), ("early-close-window-lost", false)] {
        f.replies = []
        f.open(22)
        let early = f.modals.last!
        early.events.closeRequested()
        check("\(name)-defers-dismiss", early.dismissals == 0 && f.replies.isEmpty)
        early.appear(inCallerWindow: inCallerWindow)
        check("\(name)-appearance-drains-deferred-close", early.dismissals == 1 && f.slot.activePairing != nil)
        early.detach()
        check("\(name)-settles-after-detach", f.replies == [cancelled] && f.slot.activePairing == nil)
    }

    f.replies = []
    f.open(22)
    let unmounted = f.modals.last!
    unmounted.events.attachmentChanged()
    check("accepted-without-appearance-stays-owned-while-attached", f.replies.isEmpty && f.slot.activePairing != nil)
    unmounted.detach()
    check("unmounted-accepted-dismissal-settles", f.replies == [cancelled] && f.slot.activePairing == nil)

    f.replies = []
    let attemptsBeforeCancel = f.boundary.callbacks.count
    let dismissalsBeforeCancel = f.boundary.dismissed
    f.open(22)
    let preAttempt = f.modals.last!
    preAttempt.appear()
    preAttempt.done()
    f.open(11)
    check("cancel-after-appearance-without-attempt-keeps-slot-until-detach",
          f.replies == [busy] && preAttempt.dismissals == 1 && f.slot.activePairing != nil)
    preAttempt.detach()
    check("cancel-after-appearance-without-attempt-releases-once",
          f.replies == [busy, cancelled] && f.slot.activePairing == nil
          && f.boundary.callbacks.count == attemptsBeforeCancel && f.boundary.dismissed == dismissalsBeforeCancel)

    f.replies = []
    f.open(22)
    let wrongWindow = f.modals.last!
    wrongWindow.appear(inCallerWindow: false)
    wrongWindow.detach()
    check("wrong-window-cannot-start", f.replies == [NetworkPairing.safeError("not-presentable")]
          && f.slot.activePairing == nil)

    f.replies = []
    f.boundary.synchronousStartReply = wrongMac
    f.open(22)
    let failed = f.modals.last!
    failed.appear()
    _ = failed.model.ingest(link.url)
    await drainPresenterCallbacks()
    await drainPresenterCallbacks()
    check("synchronous-start-result-surfaces-failure-without-settling", failed.model.result.phase == "failed"
          && f.replies.isEmpty && f.slot.activePairing != nil)
    failed.done()
    failed.detach()
    check("failure-resolves-only-on-detachment", f.replies == [wrongMac] && f.slot.activePairing == nil)

    f.boundary.synchronousStartReply = nil
    f.replies = []
    let attemptsBeforeAnchorLoss = f.boundary.callbacks.count
    f.open(22)
    let removedAnchor = f.modals.last!
    removedAnchor.appear()
    f.anchors[22] = nil
    check("removed-anchor-qr-enters-native-model", removedAnchor.model.ingest(link.url) == .recognized(peer: "mac-mini-7"))
    await drainPresenterCallbacks()
    check("removed-anchor-closes-only-its-own-host-before-native-start",
          removedAnchor.dismissals == 1 && removedAnchor.model.consumeLink() == nil
          && f.boundary.callbacks.count == attemptsBeforeAnchorLoss && f.replies.isEmpty
          && f.slot.activePairing != nil && second.dismissals == 0)
    removedAnchor.detach()
    check("removed-anchor-settles-after-detach", f.replies == [NetworkPairing.safeError("not-presentable")]
          && f.slot.activePairing == nil)
    f.anchors[22] = (b, controllerB)

    f.replies = []
    f.open(22)
    let disconnectedBeforeAppearance = f.modals.last!
    let startupDriver = { [weak owner = f.slot.activePairing] in owner }
    f.onReply = { [unowned f] _ in
        check("startup-disconnect-releases-with-stale-relationship",
              !disconnectedBeforeAppearance.isDetached && disconnectedBeforeAppearance.dismissals == 0
              && f.slot.activePairing == nil)
        f.onReply = nil
        f.open(11)
    }
    disconnectedBeforeAppearance.events.callerSceneDisconnected()
    let reopened = f.modals.last!
    reopened.appear()
    disconnectedBeforeAppearance.events.appeared()
    disconnectedBeforeAppearance.events.callerSceneDisconnected()
    disconnectedBeforeAppearance.events.attachmentChanged()
    check("startup-disconnect-immediately-reopens-in-other-window",
          startupDriver() == nil && f.replies == [cancelled] && reopened.controller === controllerA
          && reopened.model.result.phase == "listening" && reopened.dismissals == 0
          && f.boundary.callbacks.count == attemptsBeforeAnchorLoss)

    f.replies = []
    f.boundary.cancelWins = false
    _ = reopened.model.ingest(link.url)
    await drainPresenterCallbacks()
    let savedAttempt = f.boundary.callbacks.count
    let priorDismissals = f.boundary.dismissed
    f.boundary.callbacks[savedAttempt - 1](saved)
    reopened.events.callerSceneDisconnected()
    check("shown-scene-disconnect-holds-lease-for-authoritative-result",
          f.slot.activePairing != nil && f.replies.isEmpty && !reopened.isDetached && reopened.dismissals == 0)
    await drainPresenterCallbacks()
    check("shown-scene-disconnect-settles-saved-result-once",
          f.slot.activePairing == nil && f.replies == [saved] && !reopened.isDetached && reopened.dismissals == 0
          && f.boundary.dismissed == priorDismissals + [savedAttempt] && f.boundary.removed.last == savedAttempt)

    // Request-scoped cancel: one non-secret ID names exactly one admitted
    // presentation, and a stale ID never reaches its replacement.
    f.replies = []
    let firstRequest = f.open(22)
    let firstPresentation = f.modals.last!
    f.cancel(firstRequest)
    firstPresentation.detach()
    check("request-cancel-settles-its-own-once",
          f.replies == [cancelled] && f.slot.activePairing == nil)

    f.replies = []
    f.open(22)
    let replacement = f.modals.last!
    let replacementDriver = f.slot.activePairing
    f.cancel(firstRequest) // Already settled: no admitted request carries it.
    f.slot.activePairing?.cancelIfOwned(by: f.boundary, requestId: firstRequest)
    let earlyRequest = "request-before-admit"
    f.cancel(earlyRequest) // Not admitted yet: remembered, nothing to end.
    // A cancel is kept for the owner's lifetime: 40 later distinct cancels
    // must not evict it (the old 32-entry history did).
    for i in 0..<40 { f.cancel("noise-\(i)") }
    f.open(22, requestId: earlyRequest)
    check("stale-and-early-cancels-spare-the-live-request",
          f.replies == [cancelled] && f.slot.activePairing === replacementDriver
          && replacement.dismissals == 0)
    replacement.detach()

    // The production queue delay: an admission waiting for main is refused by
    // a cancel even after many other cancels, and presents nothing.
    f.replies = []
    let queuedModals = f.modals.count
    let queued = f.open(22, requestId: "queued-request", deferred: true)
    f.cancel(queued)
    for i in 0..<40 { f.cancel("queued-noise-\(i)") }
    f.deliver()
    check("cancel-before-presentation-survives-history",
          f.replies == [cancelled] && f.modals.count == queuedModals && f.slot.activePairing == nil)

    // The same hop without a cancel still presents, and the started attempt
    // carries that exact request.
    f.replies = []
    let liveQueued = f.open(22, requestId: "queued-live", deferred: true)
    f.deliver()
    let queuedPresentation = f.modals.last!
    check("uncancelled-admission-presents-after-hop",
          f.modals.count == queuedModals + 1 && f.slot.activePairing != nil)
    queuedPresentation.appear()
    _ = queuedPresentation.model.ingest(link.url)
    await drainPresenterCallbacks()
    let committedAttempt = f.boundary.callbacks.count
    check("queued-live-start-carries-its-request", f.boundary.startedRequests.last == liveQueued)

    // A late cancel after the verified result reached the driver preserves
    // the committed reply: the lease never clears a saved result.
    f.boundary.callbacks[committedAttempt - 1](saved)
    await drainPresenterCallbacks()
    let dismissedBeforeLateCancel = f.boundary.dismissed
    f.cancel(liveQueued)
    await drainPresenterCallbacks()
    check("late-cancel-preserves-committed-result",
          f.replies.isEmpty && f.boundary.dismissed == dismissedBeforeLateCancel
          && f.slot.activePairing != nil)
    queuedPresentation.detach()
    check("committed-result-settles-after-detach", f.replies == [saved])

    // A removal revision captured at admission refuses the queued start, while
    // a fresh press admitted after the removal remains valid.
    f.replies = []
    f.open(22, requestId: "queued-removed", deferred: true)
    f.requests.noteRemoval()
    f.deliver()
    check("removal-before-presentation-refuses",
          f.replies == [cancelled] && f.slot.activePairing == nil)
    f.replies = []
    f.open(22, requestId: "fresh-after-removal", deferred: true)
    f.deliver()
    check("fresh-after-removal-presents", f.slot.activePairing != nil && f.modals.last?.isDetached == false)
    f.modals.last!.detach()

    // The request table itself: cancels are kept for the owner's lifetime and
    // a removal revision refuses an admission from before it.
    do {
        let requests = NetworkPairingRequests()
        check("requests-admit", requests.admit("a") == .admitted && requests.admitsWork("a"))
        check("requests-busy", requests.admit("b") == .busy)
        check("requests-cancel-names-admitted", requests.cancel("a"))
        check("requests-cancel-refuses-work", !requests.admitsWork("a"))
        requests.release("a")
        check("requests-cancelled-never-readmitted", requests.admit("a") == .cancelled)
        for i in 0..<64 { _ = requests.cancel("history-\(i)") }
        check("requests-cancel-outlives-history", requests.admit("a") == .cancelled)
        check("requests-fresh-admits", requests.admit("b") == .admitted)
        requests.noteRemoval()
        check("requests-removal-refuses-old-admission", !requests.admitsWork("b"))
        requests.release("b")
        check("requests-fresh-after-removal", requests.admit("c") == .admitted && requests.admitsWork("c"))
        check("requests-malformed-cancel-ignored", !requests.cancel("not a token"))
        requests.end()
        check("requests-ended-refuses", requests.admit("d") == .cancelled && !requests.cancel("d"))
    }
}

await provePresenter()
if failures != 0 {
    print("FAIL presenter-proof (\(failures) checks)")
    exit(1)
}
print("OK presenter-proof")
