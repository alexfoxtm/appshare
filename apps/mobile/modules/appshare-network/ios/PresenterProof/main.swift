import Foundation

// Offline presenter-binding fixture for the T3 presenter lane (round 2/3).
//
// Compiles the exact module sources (no stubs, no camera, no devices, no
// Keychain, no live peers, no UIKit/Expo) and drives the REAL wiring the R1
// fixture never executed:
//
// - `AppSharePairingPresenterPolicy.swift` (the exact file): gate bundles,
//   strict options admission (P7), single-presentation claim exclusivity
//   (P6/second presenter), safe-reply decoding.
// - The REAL `PairingCoordinator`: stale dismissal after a retired terminal
//   (saved-result-vs-cancel, P4), supersede fencing, single-use prompts.
// - The REAL `NetworkPairing.run`: a fast failure that settles before any
//   observer subscribes (early callback, B2) and an immediate deny against a
//   never-resolving read — both directions prove the terminal does not wait
//   for the other side.
// - Retention past the deadline (P1): an unfinished attempt with a held
//   claim is still live and still owned after a wait — there is no expiry
//   timer in the product code; only explicit release frees the slot.
//
// Build + run (from the repo root):
//   swiftc -o /tmp/presenter-proof \
//     apps/mobile/modules/appshare-network/ios/EmbeddedPairLink.swift \
//     apps/mobile/modules/appshare-network/ios/PairingWire.swift \
//     apps/mobile/modules/appshare-network/ios/PairingProof.swift \
//     apps/mobile/modules/appshare-network/ios/PairedMacs.swift \
//     apps/mobile/modules/appshare-network/ios/RemoteIdentity.swift \
//     apps/mobile/modules/appshare-network/ios/AppShareNetworkPolicy.swift \
//     apps/mobile/modules/appshare-network/ios/NetworkEngine.swift \
//     apps/mobile/modules/appshare-network/ios/DeviceIdentity.swift \
//     apps/mobile/modules/appshare-network/ios/SessionDialer.swift \
//     apps/mobile/modules/appshare-network/ios/NetworkPairing.swift \
//     apps/mobile/modules/appshare-network/ios/AppSharePairingScannerModel.swift \
//     apps/mobile/modules/appshare-network/ios/AppSharePairingPresenterPolicy.swift \
//     apps/mobile/modules/appshare-network/ios/PresenterProof/main.swift \
//   && /tmp/presenter-proof
//
// Excluded from the pod on purpose: the podspec's `source_files = '*.swift'`
// glob is top-level only, so this subdirectory never joins the app build.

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
        <key>AppSharePairingEnabled</key><false/>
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

// 1. Single-presentation claim: the second overlapping presenter is rejected.
do {
    let claim = PairingPresenterClaim()
    check("claim-first", claim.claim() && claim.isHeld)
    check("claim-second-rejected", !claim.claim() && claim.isHeld)
    claim.release()
    check("claim-after-release", claim.claim())
    claim.release()
    claim.release() // idempotent: a double teardown frees once
    check("claim-after-double-release", claim.claim())
    claim.release()
    let fresh = PairingPresenterClaim()
    fresh.release() // safe without a prior claim
    check("claim-release-without-claim", fresh.claim())
}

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

// 8. Retention past the deadline (P1): an unfinished attempt with a held
// claim is still live and still owned after a wait. There is no expiry
// timer in the product code — only explicit release frees the slot — so
// the 2 s wait stands in for the old 120 s backstop structurally.
do {
    let claim = PairingPresenterClaim()
    check("retention-claim", claim.claim())
    let coordinator = PairingCoordinator()
    let channel = FakePairingChannel(pin: fingerprint, read: suspendForever)
    let attempt = coordinator.start(link: link, selectedPeer: nil, existing: [],
                                    environmentID: { "appshare-\($0)" },
                                    deviceName: "iPad", deviceModel: nil, macLabel: "Mac mini",
                                    open: { _, _ in channel },
                                    onVerified: { _, _ in })
    // Async wait, not Thread.sleep: the body runs on the cooperative pool
    // (top-level await) and a blocking sleep would starve the live attempt.
    try? await Task.sleep(nanoseconds: 2_000_000_000)
    check("retention-claim-held", claim.isHeld)
    check("retention-attempt-live", coordinator.isCurrent(attempt))
    check("retention-dismiss-works", coordinator.cancelIfCurrent(attempt) == true)
    claim.release()
    check("retention-released", !claim.isHeld)
}

// 9. Settlement ownership (injected local driver, real unit — no camera,
// no host). The presenter delegates every settle/teardown decision to
// PairingPresentationSettlement; these orderings are the R3 root fixes.
do {
    let success = "{\"ok\":true,\"peer\":\"m\",\"appId\":\"a\",\"macKey\":\"k\",\"environmentId\":\"e\"}"
    let cancelled = NetworkPairing.safeError("cancelled")

    // S1 ordinary TLS cancel: the dismissal wins at the boundary and settles
    // cancelled once; the queued boundary callback resolves nothing further
    // but still releases the owner.
    do {
        let s = PairingPresentationSettlement(token: 1)
        s.noteAttempt(7)
        check("s1-cancel-settles", s.onViewDismiss(dismissWon: true, hadAttempt: true) == cancelled)
        check("s1-settled", s.isSettled && !s.mayReleaseOwner)
        check("s1-late-terminal-drops", s.onResult(reply: cancelled, token: 1) == nil)
        check("s1-owner-releases", s.mayReleaseOwner)
        check("s1-repeat-dismiss-quiet", s.onViewDismiss(dismissWon: false, hadAttempt: true) == nil)
    }

    // S2 queued saved success vs dismissal: no fabricated cancel; the late
    // authoritative success settles even though the screen is gone.
    do {
        let s = PairingPresentationSettlement(token: 2)
        s.noteAttempt(9)
        check("s2-dismiss-loses-quiet", s.onViewDismiss(dismissWon: false, hadAttempt: true) == nil)
        check("s2-pending", !s.isSettled && !s.mayReleaseOwner && !s.isLive)
        check("s2-success-wins", s.onResult(reply: success, token: 2) == success)
        check("s2-owner-releases", s.mayReleaseOwner)
    }

    // S3 stale token and foreign attempt settle nothing.
    do {
        let s = PairingPresentationSettlement(token: 3)
        s.noteAttempt(11)
        check("s3-stale-token-drops", s.onResult(reply: success, token: 99) == nil)
        check("s3-untouched", !s.isSettled && !s.mayReleaseOwner && s.isLive)
    }

    // S4 pre-attempt dismissal: the single scoped terminal, owner released.
    do {
        let s = PairingPresentationSettlement(token: 4)
        check("s4-pre-attempt-cancel", s.onViewDismiss(dismissWon: false, hadAttempt: false) == cancelled)
        check("s4-owner-releases", s.mayReleaseOwner)
    }

    // S5 refused presentation: closed terminal, nothing pending, released.
    do {
        let s = PairingPresentationSettlement(token: 5)
        check("s5-refused-settles", s.onTerminalClosed(reply: cancelled) == cancelled)
        check("s5-owner-releases", s.mayReleaseOwner && !s.isLive)
        check("s5-repeat-quiet", s.onTerminalClosed(reply: cancelled) == nil)
    }

    // S6 gate failure then a stale result: the gate code stands.
    do {
        let gate = NetworkPairing.safeError("pairing-unavailable")
        let s = PairingPresentationSettlement(token: 6)
        check("s6-gate-settles", s.onTerminalClosed(reply: gate) == gate)
        check("s6-stale-result-drops", s.onResult(reply: success, token: 6) == nil)
    }

    // S7 double dismissal with a pending native result settles nothing twice.
    do {
        let s = PairingPresentationSettlement(token: 7)
        s.noteAttempt(13)
        check("s7-first-awaits", s.onViewDismiss(dismissWon: false, hadAttempt: true) == nil)
        check("s7-second-quiet", s.onViewDismiss(dismissWon: false, hadAttempt: true) == nil)
        check("s7-terminal-then-settles", s.onResult(reply: cancelled, token: 7) == cancelled)
    }

    // S8 immediate reopen uses a fresh settlement: the old token cannot
    // settle the new presentation and vice versa.
    do {
        let old = PairingPresentationSettlement(token: 8)
        old.noteAttempt(15)
        _ = old.onViewDismiss(dismissWon: true, hadAttempt: true)
        let fresh = PairingPresentationSettlement(token: 9)
        check("s8-old-token-foreign", fresh.onResult(reply: success, token: 8) == nil)
        check("s8-fresh-unsettled", !fresh.isSettled)
    }

    // S9 the control dismissal is recorded once: a second teardown for the
    // same attempt reuses the recorded boundary answer instead of cancelling
    // twice, and still settles exactly once.
    do {
        let s = PairingPresentationSettlement(token: 10)
        s.noteAttempt(17)
        s.noteControlDismiss(won: true)
        s.noteControlDismiss(won: false) // late duplicate: first wins
        check("s9-recorded-once", s.controlDismissWon == true)
        check("s9-teardown-settles-once", s.onViewDismiss(dismissWon: true, hadAttempt: true) == cancelled)
        check("s9-repeat-quiet", s.onViewDismiss(dismissWon: true, hadAttempt: true) == nil)
    }
}

// 10. Presenter-ordered boundary sequences (real coordinator + real unit).
// The view-side control dismissal reaches the boundary before the host
// teardown; the teardown reuses the recorded answer. Both the cancelled and
// the saved-terminal orderings settle exactly once.
do {
    let cancelled = NetworkPairing.safeError("cancelled")
    let success = "{\"ok\":true,\"peer\":\"m\",\"appId\":\"a\",\"macKey\":\"k\",\"environmentId\":\"e\"}"

    // T-cancelled: control cancel wins, teardown reuses it, late queued
    // terminal resolves nothing further but releases the owner.
    do {
        let coordinator = PairingCoordinator()
        let channel = FakePairingChannel(pin: fingerprint, read: suspendForever)
        let attempt = coordinator.start(link: link, selectedPeer: nil, existing: [],
                                        environmentID: { "appshare-\($0)" },
                                        deviceName: "iPad", deviceModel: nil, macLabel: "Mac mini",
                                        open: { _, _ in channel },
                                        onVerified: { _, _ in })
        let s = PairingPresentationSettlement(token: 20)
        s.noteAttempt(attempt)
        let won = coordinator.cancelIfCurrent(attempt) // view-side control
        check("t-cancel-control-wins", won == true)
        s.noteControlDismiss(won: won)
        // Host teardown: must not cancel again — the recorded answer decides.
        let already = s.controlDismissWon
        check("t-cancel-no-recancel", already == true)
        check("t-cancel-settles", s.onViewDismiss(dismissWon: already ?? false, hadAttempt: true) == cancelled)
        check("t-cancel-late-quiet", s.onResult(reply: cancelled, token: 20) == nil)
        check("t-cancel-owner-releases", s.mayReleaseOwner)
        check("t-cancel-second-teardown-quiet", s.onViewDismiss(dismissWon: true, hadAttempt: true) == nil)
    }

    // T-saved: the terminal (retire = verified + saved) lands first; both
    // the control and the teardown lose the race, fabricate nothing, and the
    // queued authoritative success settles the promise after dismissal.
    do {
        let coordinator = PairingCoordinator()
        let channel = FakePairingChannel(pin: fingerprint, read: suspendForever)
        let attempt = coordinator.start(link: link, selectedPeer: nil, existing: [],
                                        environmentID: { "appshare-\($0)" },
                                        deviceName: "iPad", deviceModel: nil, macLabel: "Mac mini",
                                        open: { _, _ in channel },
                                        onVerified: { _, _ in })
        coordinator.retirePeer(attempt) // verified + saved at the boundary
        let s = PairingPresentationSettlement(token: 21)
        s.noteAttempt(attempt)
        let won = coordinator.cancelIfCurrent(attempt) // view-side control
        check("t-saved-control-loses", won == false)
        s.noteControlDismiss(won: won)
        check("t-saved-teardown-quiet", s.onViewDismiss(dismissWon: won, hadAttempt: true) == nil)
        check("t-saved-pending", !s.isSettled && !s.mayReleaseOwner)
        check("t-saved-success-wins", s.onResult(reply: success, token: 21) == success)
        check("t-saved-owner-releases", s.mayReleaseOwner)
    }
}

if failures == 0 {
    print("OK presenter-proof: all checks passed (no camera, no devices, no Keychain, no peers)")
} else {
    print("FAIL presenter-proof: \(failures) check(s) failed")
    exit(1)
}
