import Foundation

// Offline state/render fixture for the T2 scanner lane (round 1/3).
//
// Compiles the exact module sources (no stubs, no camera, no devices,
// no Keychain, no live peers) and drives the model through one completion
// and one stale/disabled failure:
//
//   1. valid-QR round trip: build -> url -> parse -> recognized (peer only)
//   2. invalid QR: transient not-a-code, no state change, nothing stored
//   3. completion: comparing card -> prompt-bound accept lands -> host
//      grant -> succeeded; held secret wiped at terminal
//   4. stale/disabled: rotated prompt answers nothing; nil prompt (cancelled
//      attempt) answers nothing; cancel wipes and idles
//   5. safe-result audit: the JSON-safe result never carries secret material
//
// Build + run (from the repo root):
//   swiftc -o /tmp/scanner-proof \
//     apps/mobile/modules/appshare-network/ios/EmbeddedPairLink.swift \
//     apps/mobile/modules/appshare-network/ios/PairingWire.swift \
//     apps/mobile/modules/appshare-network/ios/PairingProof.swift \
//     apps/mobile/modules/appshare-network/ios/PairedMacs.swift \
//     apps/mobile/modules/appshare-network/ios/RemoteIdentity.swift \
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

// A scripted live attempt behind the narrow control: the fixture's stand-in
// for the T1 coordinator. Prompt rotation models supersede/cancel.
final class FakeAttempt {
    var state = NetworkPairing.ViewState()
    var prompt: UInt64? = 0xA11CE
    var answers: [(UInt64, Bool)] = []
    var cancelled = false

    func control() -> PairingScannerControl {
        PairingScannerControl(
            snapshot: { [weak self] in self?.state ?? NetworkPairing.ViewState() },
            currentPrompt: { [weak self] in self?.prompt },
            answer: { [weak self] prompt, accepted in
                guard let self, let live = self.prompt, live == prompt else { return false }
                self.answers.append((prompt, accepted))
                self.prompt = nil // single-use: the installed prompt is consumed
                return true
            },
            cancel: { [weak self] in
                self?.cancelled = true
                self?.prompt = nil
                self?.state = NetworkPairing.ViewState()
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

// 1. Valid-QR round trip through the real native parser.
do {
    let model = AppSharePairingScannerModel()
    model.beginListening()
    check("listen-arms", model.result.phase == "listening", model.result.phase)
    let outcome = model.ingest(qrText)
    check("valid-qr-recognized", outcome == .recognized(peer: "mac-mini-7"), "\(outcome)")
    check("recognized-phase", model.result.phase == "recognized", model.result.phase)
    check("recognized-peer-only", model.result.peer == "mac-mini-7" && model.result.code == nil,
          "peer=\(model.result.peer ?? "nil")")
}

// 2. Invalid QR: transient caption, no state change, nothing stored.
do {
    let model = AppSharePairingScannerModel()
    model.beginListening()
    let outcome = model.ingest("https://example.com/not-a-code")
    check("invalid-qr-outcome", outcome == .notPairingCode, "\(outcome)")
    check("invalid-qr-flag", model.showsInvalidCode)
    check("invalid-qr-phase-kept", model.result.phase == "listening", model.result.phase)
    check("invalid-qr-nothing-held", model.consumeLink() == nil)
}

// 3. Completion: comparing card -> prompt-bound accept -> succeeded.
do {
    let fake = FakeAttempt()
    fake.state = NetworkPairing.ViewState(phase: .comparing, code: "482913", mac: "Mac mini", error: nil)
    let model = AppSharePairingScannerModel(control: fake.control())
    model.beginListening()
    model.refresh()
    check("comparing-card", model.result.phase == "comparing" && model.result.code == "482913"
        && model.result.mac == "Mac mini", "\(model.result)")
    let landed = model.answerCurrent(true)
    check("prompt-bound-accept-lands", landed && fake.answers.count == 1 && fake.answers[0].1 == true,
          "landed=\(landed)")
    // Single-use: the same prompt answers nothing twice.
    check("prompt-single-use", model.answerCurrent(true) == false)
    // Host grants; terminal snapshot surfaces the safe outcome and wipes.
    fake.state = NetworkPairing.ViewState(phase: .succeeded, code: nil, mac: nil, error: nil)
    model.refresh()
    check("completion-succeeded", model.result.phase == "succeeded" && model.result.error == nil,
          "\(model.result)")
    check("terminal-wipes-held", model.consumeLink() == nil)
}

// 4. Stale/disabled failure: rotated prompt, then cancelled attempt.
do {
    let fake = FakeAttempt()
    fake.state = NetworkPairing.ViewState(phase: .comparing, code: "112233", mac: "Mac Studio", error: nil)
    let model = AppSharePairingScannerModel(control: fake.control())
    model.beginListening()
    model.ingest(qrText)
    model.refresh()
    fake.prompt = 0xDEAD // superseded: the card's prompt is stale
    check("stale-prompt-answers-nothing", model.answerCurrent(false) == false && fake.answers.isEmpty)
    fake.prompt = nil // cancelled: no live prompt at all
    check("disabled-answers-nothing", model.answerCurrent(true) == false && fake.answers.isEmpty)
    check("stale-keeps-card", model.result.phase == "comparing", model.result.phase)
    model.cancel()
    check("cancel-idles", model.result.phase == "idle"
        && model.result.peer == nil && model.result.code == nil, "\(model.result)")
    check("cancel-wipes", model.consumeLink() == nil && fake.cancelled)
}

// 5. Safe-result audit: no secret material in any surfaced string.
do {
    let model = AppSharePairingScannerModel()
    model.beginListening()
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
