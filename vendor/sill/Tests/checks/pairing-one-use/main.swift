import CryptoKit
import Foundation

// A pairing QR, and a six-digit typed code, is one use. The first valid proof is accepted. A second proof of that same
// secret does not pair, including after the window is opened again with it. A different secret
// still pairs. A wrong proof does not spend the secret. Codes Match is separate from the spend:
// trust still needs both people, and one yes is not trust.
//
// The typed code no longer travels as a PBKDF2 key and an HMAC that a transcript can be ground
// against: it runs PairingPAKE, a CPace-style exchange over X25519. The device sends Ya, the Mac
// answers Yb and proof_M, the device answers proof_D. A wrong code is only discovered by that
// last proof, so it costs one of the window's five tries.

var failures = 0
var checks = 0
func check(_ desc: String, _ ok: Bool) {
    checks += 1
    if ok { print("ok: \(desc)"); return }
    failures += 1
    print("FAIL: \(desc)")
}

let fpMac = Data(SHA256.hash(data: Data("mac".utf8)))
let fpDev = Data(SHA256.hash(data: Data("device".utf8)))
let fpDev2 = Data(SHA256.hash(data: Data("device2".utf8)))
let secret = Data(repeating: 0x22, count: 16)
let other = Data(repeating: 0x33, count: 16)
func proof(_ secret: Data) -> Data {
    PairingProof.deviceProof(key: PairingProof.qrKey(secret: secret), deviceFingerprint: fpDev, macFingerprint: fpMac)
}
func accepted(_ verdict: PairingWindow.Verdict) -> Bool {
    if case .accept = verdict { return true }
    return false
}
func challenged(_ start: PairingWindow.CodeStart) -> (message: Data, proofM: Data, code: String)? {
    if case .challenge(let message, let proofM, let code) = start { return (message, proofM, code) }
    return nil
}

var window = PairingWindow()
window.open(secret: secret, code: "482913", now: 100, requestedBy: nil)
check("a wrong QR proof does not spend the code",
      window.tryProof(method: "qr", proof: Data(repeating: 7, count: 32), fpDevice: fpDev, fpMac: fpMac, source: "a", now: 106)
        == .reject(triesLeft: 4))
let first = window.tryProof(method: "qr", proof: proof(secret), fpDevice: fpDev, fpMac: fpMac, source: "b", now: 112)
check("the first valid QR proof is accepted", accepted(first))
check("an accepted QR proof closes the window as used", !window.isOpen && window.closeReason == .used)
check("a second proof while that window is closed does not pair",
      window.tryProof(method: "qr", proof: proof(secret), fpDevice: fpDev, fpMac: fpMac, source: "c", now: 118)
        == .closed(.used))

window.open(secret: secret, code: "482913", now: 200, requestedBy: nil)
check("opening again with the same secret does not let a second scan pair",
      window.tryProof(method: "qr", proof: proof(secret), fpDevice: fpDev, fpMac: fpMac, source: "d", now: 201)
        == .closed(.used) && !accepted(window.tryProof(method: "qr", proof: proof(secret), fpDevice: fpDev, fpMac: fpMac, source: "e", now: 202)))

window.open(secret: other, code: "482913", now: 300, requestedBy: nil)
check("a different QR secret still pairs",
      accepted(window.tryProof(method: "qr", proof: proof(other), fpDevice: fpDev, fpMac: fpMac, source: "f", now: 301)))

// The six-digit typed code: one use, short-lived, and five wrong guesses stop it.
func start(_ code: String, device: Data = fpDev, mac: Data = fpMac) -> PairingPAKE.DeviceStart {
    PairingPAKE.deviceStart(code: code, context: .init(deviceFingerprint: device, macFingerprint: mac))!
}
var typed = PairingWindow()
typed.open(secret: other, code: "271828", now: 0, requestedBy: nil)
let s1 = start("271828")
guard let c1 = challenged(typed.beginCode(s1.message, fpDevice: fpDev, fpMac: fpMac, source: "a", now: 1)) else {
    fatalError("no challenge")
}
let f1 = PairingPAKE.deviceFinish(s1, macMessage: c1.message)!
check("the two sides show the same six digits", f1.compareCode == c1.code)
check("the device checks the Mac's proof", PairingPAKE.isValidDeviceProof(c1.proofM, expected: f1.macProof))
check("the typed code is not spent before it pairs", !typed.wasUsed(code: "271828"))
check("the right second proof pairs",
      accepted(typed.finishCode(f1.deviceProof, fpDevice: fpDev, fpMac: fpMac, source: "a", now: 2)))
check("the typed code is spent once it paired", typed.wasUsed(code: "271828"))
typed.open(secret: other, code: "271828", now: 30, requestedBy: nil)
let s2 = start("271828")
let c2 = challenged(typed.beginCode(s2.message, fpDevice: fpDev, fpMac: fpMac, source: "d", now: 31))!
let f2 = PairingPAKE.deviceFinish(s2, macMessage: c2.message)!
check("a window opened again with a spent code does not pair",
      typed.finishCode(f2.deviceProof, fpDevice: fpDev, fpMac: fpMac, source: "d", now: 32) == .closed(.used))

// A wrong code is not rejected until the second proof: the first message is no guess oracle.
typed.open(secret: other, code: "314159", now: 100, requestedBy: nil)
let wrongStart = start("314160")
let wrongChallenge = challenged(typed.beginCode(wrongStart.message, fpDevice: fpDev, fpMac: fpMac, source: "a", now: 101))!
let wrongFinish = PairingPAKE.deviceFinish(wrongStart, macMessage: wrongChallenge.message)!
check("a wrong code's first message still gets a challenge (nothing to verify offline)",
      wrongFinish.compareCode != wrongChallenge.code)
check("the wrong code costs one try", typed.finishCode(wrongFinish.deviceProof, fpDevice: fpDev, fpMac: fpMac, source: "a", now: 102)
        == .reject(triesLeft: 4))
let tooSoon = start("314159")
check("the next attempt within the spacing is busy",
      { if case .busy = typed.beginCode(tooSoon.message, fpDevice: fpDev, fpMac: fpMac, source: "b", now: 102.5) { return true }; return false }())

// A start spends a try: dropping the exchange does not make it free.
typed.open(secret: other, code: "271828", now: 200, requestedBy: nil)
_ = challenged(typed.beginCode(start("271828").message, fpDevice: fpDev, fpMac: fpMac, source: "x", now: 201))!
check("a challenge spends a try", typed.triesLeft == 4)
typed.abandonCode()
check("dropping the exchange keeps the try spent", typed.triesLeft == 4)

// A bare first message from another device does not push aside a live exchange.
_ = challenged(typed.beginCode(start("271828").message, fpDevice: fpDev, fpMac: fpMac, source: "y", now: 210))!
check("another device's first message does not replace a live exchange",
      { if case .busy = typed.beginCode(start("271828", device: fpDev2).message, fpDevice: fpDev2, fpMac: fpMac, source: "z", now: 213) { return true }; return false }())

// Five starts with no valid completion close the window, as five wrong proofs do.
typed.open(secret: other, code: "161803", now: 400, requestedBy: nil)
for i in 0..<5 {
    _ = challenged(typed.beginCode(start("161803").message, fpDevice: fpDev, fpMac: fpMac, source: "m\(i)", now: 401 + Double(i) * 20))!
}
check("a sixth start after five tries is stopped",
      { if case .closed(.stopped) = typed.beginCode(start("161803").message, fpDevice: fpDev, fpMac: fpMac, source: "sixth", now: 500) { return true }; return false }())
typed.abandonCode()
check("five starts without a completion stop the window", typed.closeReason == .stopped)

var unanswered = PairingWindow()
unanswered.open(secret: other, code: "161803", now: 400, requestedBy: nil)
for i in 0..<5 {
    _ = challenged(unanswered.beginCode(start("161803").message, fpDevice: fpDev, fpMac: fpMac, source: "u\(i)", now: 401 + Double(i) * 20))!
}
unanswered.abandonCode()
check("abandoning the fifth unanswered start stops the window", unanswered.closeReason == .stopped)

// The relay: it terminates TLS, so the device sees its key as the Mac's and the Mac sees its key
// as the device's. The two sides derive different groups and keys; neither proof checks.
let relayMac = Data(SHA256.hash(data: Data("relay-to-device".utf8)))
let relayDev = Data(SHA256.hash(data: Data("relay-to-mac".utf8)))
let devSide = start("314159", device: fpDev, mac: relayMac)
let macSide = PairingPAKE.macAnswer(code: "314159", context: .init(deviceFingerprint: relayDev, macFingerprint: fpMac),
                                   deviceMessage: devSide.message)!
let devFinish = PairingPAKE.deviceFinish(devSide, macMessage: macSide.message)!
check("a relay's two legs show different six digits", devFinish.compareCode != macSide.compareCode)
check("a relay's Mac proof does not check on the device", !PairingPAKE.isValidDeviceProof(macSide.macProof, expected: devFinish.macProof))
check("a relay's device proof does not check on the Mac",
      !PairingPAKE.isValidDeviceProof(devFinish.deviceProof, expected: macSide.expectedDeviceProof))

// Five wrong second proofs stop the window.
typed.open(secret: other, code: "161803", now: 1000, requestedBy: nil)
var t = 1000.0, last: PairingWindow.Verdict = .closed(.none)
for i in 0..<5 {
    t += 20
    let s = start(String(format: "%06d", i))
    let c = challenged(typed.beginCode(s.message, fpDevice: fpDev, fpMac: fpMac, source: "s\(i)", now: t))!
    let f = PairingPAKE.deviceFinish(s, macMessage: c.message)!
    last = typed.finishCode(f.deviceProof, fpDevice: fpDev, fpMac: fpMac, source: "s\(i)", now: t + 1)
}
check("the fifth wrong guess stops the window", last == .closed(.stopped))
typed.open(secret: other, code: "161803", now: 2000, requestedBy: nil)
check("the code expires after 5 minutes",
      { if case .closed(.expired) = typed.beginCode(start("161803").message, fpDevice: fpDev, fpMac: fpMac, source: "e", now: 2300) { return true }; return false }())

var votes = PairingComparisonVotes(mac: true, device: nil)
check("Codes Match is still required: the Mac's yes alone does not trust", votes.outcome == .waiting)
votes.device = true
check("trust is saved only once both sides agree", votes.outcome == .trust)
votes.device = false
check("Don't Match still declines with nothing trusted", votes.outcome == .decline)

// An answer names the request its row was drawn for, and a yes is judged by that row's deadline:
// one for a replaced request, or after the deadline, changes no vote.
let requestID = UUID(), replacedID = UUID()
let deadline = Date(timeIntervalSinceReferenceDate: 1_000)
check("the live request's answer is the Mac's vote",
      PairingComparisonVotes.macVote(accept: true, requestID: requestID, currentRequestID: requestID,
                                     expiresAt: deadline, now: deadline.addingTimeInterval(-1)) == true)
check("a replaced request or a yes after its deadline changes no vote",
      PairingComparisonVotes.macVote(accept: true, requestID: requestID, currentRequestID: replacedID,
                                     expiresAt: deadline, now: deadline.addingTimeInterval(-1)) == nil
      && PairingComparisonVotes.macVote(accept: true, requestID: requestID, currentRequestID: requestID,
                                        expiresAt: deadline, now: deadline) == nil)
check("a no after the row's deadline still settles the live request",
      PairingComparisonVotes.macVote(accept: false, requestID: requestID, currentRequestID: requestID,
                                     expiresAt: deadline, now: deadline.addingTimeInterval(1)) == false)

print(failures == 0 ? "ALL PASS (\(checks) checks)" : "\(failures) FAILED of \(checks)")
exit(Int32(min(failures, 100)))
