import Foundation

// Offline state/render fixture for the T2 scanner lane (round 3/3, plus the
// presenter-R2 regressions in sections 16-18).
//
// Compiles the exact module sources (no stubs, no camera, no devices, no
// Keychain, no live peers) and drives the model through the round-2
// contract: pre-camera guards, first-scan-only intake, one immutable prompt
// snapshot, stale-button/disabled answers, attempt-scoped once-only
// dismiss, push-driven refresh, and terminal outcomes.
//
// The fake below is the grounded, disposable overlay for T1 R2's frozen
// contract (666d2897): it speaks `card()` / `answer(prompt:)` /
// `dismiss(attempt)` / `outcome()` / `observe(_:)` — the shape of
// `displayedCard()` / `answerCard` / `dismissCard` / resolve-once `onResult`
// — without touching T1's in-flight files. Verified: T1 R2 offers no other
// state callback (only the resolve-once terminal `onResult`), so the
// per-attempt push interface here is T2-defined for future T1 binding.
//
// Build + run (from the repo root):
//   swiftc -o /tmp/scanner-proof \
//     apps/mobile/modules/appshare-network/ios/EmbeddedPairLink.swift \
//     apps/mobile/modules/appshare-network/ios/PairingWire.swift \
//     apps/mobile/modules/appshare-network/ios/PairingProof.swift \
//     apps/mobile/modules/appshare-network/ios/PairedMacs.swift \
//     apps/mobile/modules/appshare-network/ios/RemoteIdentity.swift \
//     apps/mobile/modules/appshare-network/ios/AppShareNetworkPolicy.swift \
//     apps/mobile/modules/appshare-network/ios/NetworkEngine.swift \
//     apps/mobile/modules/appshare-network/ios/HomePathStatus.swift \
//     apps/mobile/modules/appshare-network/ios/DeviceIdentity.swift \
//     apps/mobile/modules/appshare-network/ios/SessionDialer.swift \
//     apps/mobile/modules/appshare-network/ios/NetworkPairing.swift \
//     apps/mobile/modules/appshare-network/ios/AppSharePairingScannerModel.swift \
//     apps/mobile/modules/appshare-network/ios/ScannerProof/main.swift \
//   && /tmp/scanner-proof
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

// A scripted live attempt behind the R2 narrow control: interleaved cards,
// single-use prompts, attempt-scoped dismiss, terminal outcomes, and a
// recordable push feed. The stand-in for the T1 R2 coordinator + observer.
final class FakeAttempt {
    var card: PairingScannerCard?
    var outcome: PairingScannerOutcome?
    var livePrompts: Set<UInt64> = []
    var answers: [(UInt64, Bool)] = []
    var dismisses: [Int] = []
    var dismissResult: (Int) -> Bool = { _ in true }
    var notifies: [(Int?) -> Void] = []
    var cancelledTokens = 0

    func control() -> PairingScannerControl {
        PairingScannerControl(
            card: { [weak self] in self?.card },
            answer: { [weak self] prompt, accepted in
                guard let self, self.livePrompts.contains(prompt),
                      self.card?.prompt == prompt else { return false }
                self.livePrompts.remove(prompt)
                self.answers.append((prompt, accepted))
                return true
            },
            dismiss: { [weak self] attempt in
                // T1 revoke fidelity: ending the attempt clears the decision
                // synchronously, so the published card goes away with it.
                self?.card = nil
                self?.livePrompts.removeAll()
                self?.dismisses.append(attempt)
                return self?.dismissResult(attempt) ?? false
            },
            outcome: { [weak self] in self?.outcome },
            observe: { [weak self] notify in
                self?.notifies.append(notify)
                return PairingScannerObservation { [weak self] in self?.cancelledTokens += 1 }
            })
    }
}

let fingerprint = Data((0..<32).map { UInt8($0) })
let secret = Data(repeating: 0xAB, count: 32)
let secretHex = secret.map { String(format: "%02x", $0) }.joined()
guard let link = EmbeddedPairLink(node: "mac-mini-7", fingerprint: fingerprint, secret: secret) else {
    print("FAIL fixture-link could not build a valid EmbeddedPairLink")
    exit(1)
}
let qrText = link.url // exactly what the Mac's QR code carries

func enabled(_ v: Bool) -> () -> Bool { { v } }

// Availability bundles: real Info.plist reads, no camera.
let tmp = FileManager.default.temporaryDirectory
func makeBundle(name: String, plist: String) -> Bundle {
    let dir = tmp.appendingPathComponent(name)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try! plist.write(to: dir.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)
    return Bundle(path: dir.path)!
}
let onBundle = makeBundle(name: "ScannerAvailOn.bundle", plist: """
    <?xml version="1.0" encoding="UTF-8"?>
    <plist version="1.0"><dict>
        <key>AppSharePairingEnabled</key><true/>
        <key>NSCameraUsageDescription</key><string>Scan test.</string>
    </dict></plist>
    """)
let offBundle = makeBundle(name: "ScannerAvailOff.bundle", plist: """
    <?xml version="1.0" encoding="UTF-8"?>
    <plist version="1.0"><dict>
        <key>AppSharePairingEnabled</key><false/>
        <key>NSCameraUsageDescription</key><string>Scan test.</string>
    </dict></plist>
    """)
let noUsageBundle = makeBundle(name: "ScannerAvailNoUsage.bundle", plist: """
    <?xml version="1.0" encoding="UTF-8"?>
    <plist version="1.0"><dict>
        <key>AppSharePairingEnabled</key><true/>
    </dict></plist>
    """)

// 0. Availability reads (the before-camera guard inputs).
check("switch-on", PairingAvailability.isEnabled(in: onBundle))
check("switch-off", !PairingAvailability.isEnabled(in: offBundle))
check("usage-present", PairingAvailability.cameraConfigured(in: onBundle))
check("usage-missing", !PairingAvailability.cameraConfigured(in: noUsageBundle))

// 1. Switch off: present fails to unavailable before any camera work.
do {
    let model = AppSharePairingScannerModel(isPairingEnabled: enabled(false),
                                            isCameraConfigured: enabled(true))
    model.present()
    check("switch-off-unavailable", model.result.phase == "unavailable"
        && model.result.error == "pairing-unavailable", model.result.phase)
    check("switch-off-no-listen", !model.events.contains(.listening(presentation: 1)))
    check("switch-off-no-present", !model.isLive && model.presentationID == 0)
    check("switch-off-ingest-ignored", model.ingest(qrText) == .ignored)
    check("switch-off-nothing-held", model.consumeLink() == nil)
    model.dismiss() // no live presentation: no event, no control call
    check("switch-off-dismiss-quiet", model.events.isEmpty)
}

// 2. Missing TCC description: unconfigured, same fail-closed shape.
do {
    let model = AppSharePairingScannerModel(isPairingEnabled: enabled(true),
                                            isCameraConfigured: enabled(false))
    model.present()
    check("unconfigured-phase", model.result.phase == "unconfigured", model.result.phase)
    check("unconfigured-no-present", !model.isLive)
}

// 3. Valid QR round trip + first-scan-only: later payloads ignored.
do {
    let fake = FakeAttempt()
    let model = AppSharePairingScannerModel(control: fake.control(),
                                            isPairingEnabled: enabled(true),
                                            isCameraConfigured: enabled(true))
    model.present()
    check("present-listens", model.result.phase == "listening"
        && model.events == [.listening(presentation: 1)], "\(model.result.phase) \(model.events)")
    let outcome = model.ingest(qrText)
    check("valid-qr-recognized", outcome == .recognized(peer: "mac-mini-7"), "\(outcome)")
    check("second-scan-ignored", model.ingest(qrText) == .ignored)
    check("invalid-after-recognized-ignored", model.ingest("https://example.com/x") == .ignored
        && !model.showsInvalidCode)
    check("recognized-kept", model.result.phase == "recognized"
        && model.result.peer == "mac-mini-7", "\(model.result)")
}

// 4. Invalid QR while listening: transient, nothing stored.
do {
    let fake = FakeAttempt()
    let model = AppSharePairingScannerModel(control: fake.control(),
                                            isPairingEnabled: enabled(true),
                                            isCameraConfigured: enabled(true))
    model.present()
    check("invalid-outcome", model.ingest("not-a-code") == .notPairingCode)
    check("invalid-flag", model.showsInvalidCode)
    check("invalid-keeps-listening", model.result.phase == "listening")
    check("invalid-nothing-held", model.consumeLink() == nil)
}

// 5. Interleaved prompts: card A7 shown, superseded by A8 before the tap.
do {
    let fake = FakeAttempt()
    fake.card = PairingScannerCard(code: "482913", mac: "Mac mini", prompt: 0xA11CE7, attempt: 7)
    fake.livePrompts = [0xA11CE7]
    let model = AppSharePairingScannerModel(control: fake.control(),
                                            isPairingEnabled: enabled(true),
                                            isCameraConfigured: enabled(true))
    model.present()
    model.refresh()
    check("card-a7-shown", model.result.phase == "comparing" && model.result.code == "482913"
        && model.renderCard == fake.card, "\(model.result)")
    // Supersede: A8 replaces A7; the card swaps wholesale (immutable).
    fake.card = PairingScannerCard(code: "112233", mac: "Mac Studio", prompt: 0xDEAD08, attempt: 8)
    fake.livePrompts = [0xDEAD08]
    model.refresh()
    check("card-a8-swaps", model.result.code == "112233" && model.renderCard?.attempt == 8,
          "\(model.result)")
    // Stale button: the A7 render's token matches nothing now.
    check("stale-button-lands-nowhere", model.answer(prompt: 0xA11CE7, accepted: true) == false
        && fake.answers.isEmpty)
    // Current button lands once, then replays drop.
    check("current-button-lands", model.answer(prompt: 0xDEAD08, accepted: false) == true
        && fake.answers.count == 1 && fake.answers[0] == (0xDEAD08, false))
    check("prompt-single-use", model.answer(prompt: 0xDEAD08, accepted: true) == false
        && fake.answers.count == 1)
    // Host settles: terminal outcome surfaces the safe code and wipes.
    fake.card = nil
    fake.outcome = PairingScannerOutcome(succeeded: false, error: "refused-declined")
    model.refresh()
    check("terminal-failed", model.result.phase == "failed"
        && model.result.error == "refused-declined", "\(model.result)")
    check("terminal-wipes", model.consumeLink() == nil)
}

// 6. Disabled: no card, no outcome — every answer is refused, no call.
do {
    let fake = FakeAttempt()
    let model = AppSharePairingScannerModel(control: fake.control(),
                                            isPairingEnabled: enabled(true),
                                            isCameraConfigured: enabled(true))
    model.present()
    check("disabled-answers-nothing", model.answer(prompt: 0xBEEF, accepted: true) == false
        && fake.answers.isEmpty)
}

// 7. Push feed: live notify refreshes, revoked notify is ignored.
do {
    let fake = FakeAttempt()
    let model = AppSharePairingScannerModel(control: fake.control(),
                                            isPairingEnabled: enabled(true),
                                            isCameraConfigured: enabled(true))
    model.present()
    check("subscribed", fake.notifies.count == 1 && fake.cancelledTokens == 0)
    fake.card = PairingScannerCard(code: "000001", mac: "Pushed Mac", prompt: 0x111, attempt: 3)
    fake.livePrompts = [0x111]
    fake.notifies[0](3) // per-attempt push, no manual refresh
    check("push-applies", model.result.phase == "comparing" && model.result.code == "000001",
          model.result.phase)
    model.dismiss()
    let phaseBefore = model.result.phase
    fake.notifies[0](3) // late notify for the closed presentation
    check("revoked-notify-ignored", model.result.phase == phaseBefore && model.events.count == 2,
          "\(model.result.phase) \(model.events)")
    check("unsubscribed", fake.cancelledTokens == 1)
}

// 8. Dismiss: attempt-scoped, once-only; terminal dismiss makes no call.
do {
    let fake = FakeAttempt()
    fake.card = PairingScannerCard(code: "999999", mac: "Dismiss Mac", prompt: 0xD15, attempt: 9)
    fake.livePrompts = [0xD15]
    let model = AppSharePairingScannerModel(control: fake.control(),
                                            isPairingEnabled: enabled(true),
                                            isCameraConfigured: enabled(true))
    model.present()
    model.refresh()
    model.dismiss()
    check("dismiss-scoped", fake.dismisses == [9], "\(fake.dismisses)")
    check("dismiss-event", model.events == [.listening(presentation: 1), .revoked(presentation: 1, attempt: 9)],
          "\(model.events)")
    model.dismiss() // late dismiss: nothing further
    check("dismiss-once", fake.dismisses == [9])
    // Terminal first, then dismiss: the attempt is finished, no call.
    let fake2 = FakeAttempt()
    let model2 = AppSharePairingScannerModel(control: fake2.control(),
                                             isPairingEnabled: enabled(true),
                                             isCameraConfigured: enabled(true))
    model2.present()
    fake2.outcome = PairingScannerOutcome(succeeded: true, error: nil)
    model2.refresh()
    check("completion-succeeded", model2.result.phase == "succeeded", model2.result.phase)
    model2.dismiss()
    check("terminal-dismiss-quiet", fake2.dismisses.isEmpty
        && model2.events == [.listening(presentation: 1), .revoked(presentation: 1, attempt: nil)],
        "\(fake2.dismisses) \(model2.events)")
}

// 9. Re-present revokes the previous presentation first.
do {
    let fake = FakeAttempt()
    let model = AppSharePairingScannerModel(control: fake.control(),
                                            isPairingEnabled: enabled(true),
                                            isCameraConfigured: enabled(true))
    model.present()
    model.present()
    check("re-present-revokes", model.events == [.listening(presentation: 1),
          .revoked(presentation: 1, attempt: nil), .listening(presentation: 2)], "\(model.events)")
    check("re-present-live", model.isLive && model.presentationID == 2)
}

// 11. Pre-prompt new attempt: start stored before any prompt exists.
do {
    let fake = FakeAttempt()
    let model = AppSharePairingScannerModel(control: fake.control(),
                                            isPairingEnabled: enabled(true),
                                            isCameraConfigured: enabled(true))
    model.present()
    model.noteStartedAttempt(9)
    check("pre-prompt-waiting", model.result.phase == "waiting" && model.ownedAttempt == 9,
          "\(model.result.phase)")
    fake.card = PairingScannerCard(code: "424242", mac: "Pre-prompt Mac", prompt: 0x90, attempt: 9)
    fake.livePrompts = [0x90]
    model.refresh()
    check("pre-prompt-card-arrives", model.result.phase == "comparing"
        && model.renderCard?.attempt == 9, "\(model.result)")
    model.dismiss()
    check("pre-prompt-dismiss-scoped", fake.dismisses == [9]
        && model.events.last == .revoked(presentation: 1, attempt: 9), "\(fake.dismisses)")
    // Storing a start with no live presentation is ignored.
    model.noteStartedAttempt(11)
    check("start-ignored-when-idle", model.ownedAttempt == nil && !model.isLive)
}

// 12. Delayed old dismissal: view A tears down after view B re-presented.
do {
    let fake = FakeAttempt()
    fake.card = PairingScannerCard(code: "070707", mac: "Shared Mac", prompt: 0xA07, attempt: 7)
    fake.livePrompts = [0xA07]
    let model = AppSharePairingScannerModel(control: fake.control(),
                                            isPairingEnabled: enabled(true),
                                            isCameraConfigured: enabled(true))
    model.present() // view A, presentation 1
    model.refresh()
    model.noteStartedAttempt(7)
    model.present() // view B re-presents: revokes 1 (attempt 7), listens as 2
    check("re-present-dismisses-a7", fake.dismisses == [7], "\(fake.dismisses)")
    // T1's revoke clears the decision: the fake models the cleared card.
    fake.card = nil
    fake.livePrompts = []
    model.refresh()
    model.dismiss(presentation: 1) // delayed view-A teardown: must not touch B
    check("delayed-a-dismiss-ignored", fake.dismisses == [7] && model.isLive
        && model.presentationID == 2, "\(fake.dismisses) live=\(model.isLive)")
    check("delayed-a-no-event", model.events == [.listening(presentation: 1),
          .revoked(presentation: 1, attempt: 7), .listening(presentation: 2)], "\(model.events)")
    model.dismiss(presentation: 2) // view B's own teardown works
    check("b-dismiss-works", !model.isLive
        && model.events.last == .revoked(presentation: 2, attempt: nil), "\(model.events)")
}

// 13. Queued second QR: same-batch duplicate ignored, take does not re-arm.
do {
    let fake = FakeAttempt()
    let model = AppSharePairingScannerModel(control: fake.control(),
                                            isPairingEnabled: enabled(true),
                                            isCameraConfigured: enabled(true))
    model.present()
    check("first-qr-accepted", model.ingest(qrText) == .recognized(peer: "mac-mini-7"))
    check("queued-second-qr-ignored", model.ingest(qrText) == .ignored)
    let taken = model.consumeLink()
    check("take-transfers", taken?.node == "mac-mini-7")
    check("take-does-not-rearm", model.result.phase == "recognized", model.result.phase)
    check("post-take-qr-ignored", model.ingest(qrText) == .ignored)
    model.dismiss()
    check("post-dismiss-quiet", fake.dismisses.isEmpty && model.events.count == 2)
}

// 14. Answer-sent follows the displayed prompt, clearing on a new card.
do {
    let fake = FakeAttempt()
    fake.card = PairingScannerCard(code: "808080", mac: "Answer Mac", prompt: 0xA08, attempt: 8)
    fake.livePrompts = [0xA08, 0xA09]
    let model = AppSharePairingScannerModel(control: fake.control(),
                                            isPairingEnabled: enabled(true),
                                            isCameraConfigured: enabled(true))
    model.present()
    model.refresh()
    check("answer-marks-prompt", model.answer(prompt: 0xA08, accepted: true) == true
        && model.answeredPrompt == 0xA08)
    fake.card = PairingScannerCard(code: "090909", mac: "New Mac", prompt: 0xA09, attempt: 9)
    model.refresh()
    check("new-prompt-clears-mark", model.answeredPrompt == nil
        && model.renderCard?.prompt == 0xA09, "\(String(describing: model.answeredPrompt))")
}

// 15. Full completion with a held link: terminal clears the held secret.
do {
    let fake = FakeAttempt()
    fake.card = PairingScannerCard(code: "151515", mac: "Held Mac", prompt: 0xF15, attempt: 15)
    fake.livePrompts = [0xF15]
    let model = AppSharePairingScannerModel(control: fake.control(),
                                            isPairingEnabled: enabled(true),
                                            isCameraConfigured: enabled(true))
    model.present()
    model.ingest(qrText)
    model.refresh()
    check("held-completion-answers", model.answer(prompt: 0xF15, accepted: true) == true)
    fake.card = nil
    fake.outcome = PairingScannerOutcome(succeeded: true, error: nil)
    model.refresh()
    check("held-terminal-succeeds", model.result.phase == "succeeded", model.result.phase)
    check("held-terminal-clears-link", model.consumeLink() == nil)
}

// 16. Owned-attempt filter: a foreign card never swaps the shown digits
// (presenter B3 / scanner V3). With no owned attempt, any card is accepted.
do {
    let fake = FakeAttempt()
    fake.card = PairingScannerCard(code: "111111", mac: "Own Mac", prompt: 0xAAA, attempt: 21)
    fake.livePrompts = [0xAAA]
    let model = AppSharePairingScannerModel(control: fake.control(),
                                            isPairingEnabled: enabled(true),
                                            isCameraConfigured: enabled(true))
    model.present()
    model.noteStartedAttempt(21)
    model.refresh()
    check("own-card-shows", model.result.phase == "comparing" && model.result.code == "111111",
          "\(model.result)")
    fake.card = PairingScannerCard(code: "222222", mac: "Foreign Mac", prompt: 0xBBB, attempt: 22)
    fake.livePrompts.formUnion([0xBBB])
    model.refresh()
    check("foreign-card-ignored", model.result.code == "111111"
        && model.renderCard?.attempt == 21, "\(model.result)")
    check("foreign-answer-refused", model.answer(prompt: 0xBBB, accepted: true) == false
        && !fake.answers.contains(where: { $0.0 == 0xBBB }))
    model.dismiss()
    check("filter-dismiss-scoped", fake.dismisses == [21], "\(fake.dismisses)")
}

// 17. Early terminal before any card (presenter B2: onResult authoritative).
// A settled failure with no card surfaces the safe code; a later stale card
// for the finished attempt cannot revive comparing.
do {
    let fake = FakeAttempt()
    let model = AppSharePairingScannerModel(control: fake.control(),
                                            isPairingEnabled: enabled(true),
                                            isCameraConfigured: enabled(true))
    model.present()
    model.noteStartedAttempt(31)
    model.refresh()
    check("pre-prompt-waiting-31", model.result.phase == "waiting", "\(model.result.phase)")
    fake.outcome = PairingScannerOutcome(succeeded: false, error: "timeout")
    model.refresh()
    check("early-terminal-fails", model.result.phase == "failed"
        && model.result.error == "timeout", "\(model.result)")
    // Production fidelity: T1 clears the decision at terminal, so the atomic
    // card reads nil afterwards — a late card for the finished attempt cannot
    // exist. The terminal sticks across refreshes and answers nothing.
    model.refresh()
    check("terminal-sticks", model.result.phase == "failed"
        && model.renderCard == nil, "\(model.result)")
    check("terminal-answers-nothing", model.answer(prompt: 0xCCC, accepted: true) == false
        && fake.answers.isEmpty)
}

// 18. Delayed presentation push is ignored (stale observer regression).
do {
    let fake = FakeAttempt()
    let model = AppSharePairingScannerModel(control: fake.control(),
                                            isPairingEnabled: enabled(true),
                                            isCameraConfigured: enabled(true))
    model.present() // presentation 1
    let firstID = model.presentationID
    model.present() // presentation 2 revokes 1
    fake.card = PairingScannerCard(code: "444444", mac: "Stale Mac", prompt: 0xDDD, attempt: 41)
    fake.livePrompts = [0xDDD]
    model.pushed(id: firstID) // delayed push for the closed presentation
    check("stale-push-ignored", model.result.phase == "listening"
        && model.renderCard == nil, "\(model.result.phase)")
    model.dismiss(presentation: firstID)
    check("stale-dismiss-quiet", model.isLive && model.presentationID == 2)
    model.dismiss()
    check("current-dismiss-works", !model.isLive)
}

// 10. Safe-result audit: no secret material in any surfaced string.
do {
    let fake = FakeAttempt()
    let model = AppSharePairingScannerModel(control: fake.control(),
                                            isPairingEnabled: enabled(true),
                                            isCameraConfigured: enabled(true))
    model.present()
    model.ingest(qrText)
    let fields = [model.result.phase, model.result.peer, model.result.mac,
                  model.result.code, model.result.error]
    let blob = fields.compactMap { $0 }.joined(separator: "|")
    check("result-carries-no-secret", !blob.contains(secretHex) && !blob.contains(qrText), blob)
}

if failures == 0 {
    print("OK scanner-proof: all checks passed (no camera, no devices, no Keychain, no peers)")
} else {
    print("FAIL scanner-proof: \(failures) check(s) failed")
    exit(1)
}
