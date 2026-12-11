import Foundation

// Offline state/render fixture for the T2 scanner lane (round 2/3).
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
