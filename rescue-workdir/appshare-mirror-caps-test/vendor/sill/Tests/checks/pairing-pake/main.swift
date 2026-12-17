import CryptoKit
import Foundation

// PairingPAKE, the typed code's CPace-style exchange over X25519: the pieces, and what a relay
// or a wrong code can and cannot make agree.

var failures = 0
var checks = 0
func check(_ desc: String, _ ok: Bool) {
    checks += 1
    if ok { print("ok: \(desc)"); return }
    failures += 1
    print("FAIL: \(desc)")
}
func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
func bytes(_ text: String) -> Data {
    var out = Data(); var i = text.startIndex
    while i < text.endIndex {
        let j = text.index(i, offsetBy: 2)
        out.append(UInt8(text[i..<j], radix: 16)!); i = j
    }
    return out
}

// RFC 7748 §6.1: our X25519 use is the standard one (the private key is clamped as the RFC says).
let alice = try! Curve25519.KeyAgreement.PrivateKey(rawRepresentation: bytes("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a"))
let bob = try! Curve25519.KeyAgreement.PrivateKey(rawRepresentation: bytes("5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb"))
let nine = try! Curve25519.KeyAgreement.PublicKey(rawRepresentation: Data([9] + [UInt8](repeating: 0, count: 31)))
check("RFC 7748: Alice's public key", hex(PairingPAKE.scalarMult(alice, nine)!) == "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a")
let bobPublic = try! Curve25519.KeyAgreement.PublicKey(rawRepresentation: bytes("de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f"))
check("RFC 7748: the shared secret", hex(PairingPAKE.scalarMult(alice, bobPublic)!) == "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742")

let fpMac = Data(SHA256.hash(data: Data("mac".utf8)))
let fpDev = Data(SHA256.hash(data: Data("device".utf8)))
let context = PairingPAKE.Context(deviceFingerprint: fpDev, macFingerprint: fpMac)

let g = PairingPAKE.generator(code: "482913", context: context)!
check("the generator is 32 bytes with the top bit clear", g.count == 32 && g[31] & 0x80 == 0)
check("the generator is deterministic", PairingPAKE.generator(code: "482913", context: context) == g)
check("another code gives another generator", PairingPAKE.generator(code: "482914", context: context) != g)
check("another device key gives another generator",
      PairingPAKE.generator(code: "482913", context: .init(deviceFingerprint: Data(repeating: 1, count: 32), macFingerprint: fpMac)) != g)
check("another Mac key gives another generator",
      PairingPAKE.generator(code: "482913", context: .init(deviceFingerprint: fpDev, macFingerprint: Data(repeating: 1, count: 32))) != g)
check("not six digits: no generator", PairingPAKE.generator(code: "48291", context: context) == nil)
check("not digits: no generator", PairingPAKE.generator(code: "48291x", context: context) == nil)
check("the generator is not a low-order point", !PairingPAKE.isLowOrder(g))
check("the generator is a curve point, never a twist point", PairingPAKE.isOnCurve(g))
// The Mac's answer is a multiple of G, so it is on the same side as G whichever code
// is right; every candidate's generator being on the curve is what keeps the answer
// from narrowing a guess. A sample here; pake.py's --million runs all of them.
check("no code's generator is on the twist", (0..<200).allSatisfy { i in
    let c = PairingPAKE.generator(code: String(format: "%06d", i), context: context)!
    return PairingPAKE.isOnCurve(c)
})
// A vector for the other clients' copies of this exchange (Android's Kotlin, the Python client):
// the generator for "482913" and the two confirmations for a fixed shared secret and transcript.
check("vector: the generator", hex(g) == "b507ddfd96518a6664f74fc586016ed6893df2782a4d76090ce600b18df7c74b")
check("vector: the confirmations", {
    let shared = Data((0..<32).map { UInt8($0) })
    let t = PairingPAKE.transcript(context: context, deviceMessage: Data(repeating: 0x11, count: 32),
                                   macMessage: Data(repeating: 0x22, count: 32))
    let k = PairingPAKE.keys(shared: shared, transcript: t)!
    return hex(k.device) == "59c19b73d581b49276315897ddf4becfb8e036bf3d887eac99082480c897a4e7"
        && hex(k.mac) == "836a58afa80f1b6e939fb1360cc60022f74c10d47329e39a31ce141ce259e979"
        && PairingCompareCode.code(macProof: k.mac) == "590484"
}())

// Both sides of one direct connection agree; nothing else does.
let start = PairingPAKE.deviceStart(code: "482913", context: context)!
let mac = PairingPAKE.macAnswer(code: "482913", context: context, deviceMessage: start.message)!
let finish = PairingPAKE.deviceFinish(start, macMessage: mac.message)!
check("both sides compute the same Mac proof", finish.macProof == mac.macProof)
check("both sides compute the same six digits", finish.compareCode == mac.compareCode && mac.compareCode == PairingCompareCode.code(macProof: mac.macProof))
check("the Mac accepts the device's proof", PairingPAKE.isValidDeviceProof(finish.deviceProof, expected: mac.expectedDeviceProof))
check("the device accepts the Mac's proof", PairingPAKE.isValidDeviceProof(mac.macProof, expected: finish.macProof))
check("a wrong code agrees on neither", {
    let wrong = PairingPAKE.macAnswer(code: "482914", context: context, deviceMessage: start.message)!
    let f = PairingPAKE.deviceFinish(start, macMessage: wrong.message)!
    return wrong.macProof != f.macProof && !PairingPAKE.isValidDeviceProof(f.deviceProof, expected: wrong.expectedDeviceProof)
}())
check("a relay agrees on neither", {
    let devSide = PairingPAKE.deviceStart(code: "482913", context: .init(deviceFingerprint: fpDev, macFingerprint: Data(repeating: 2, count: 32)))!
    let macSide = PairingPAKE.macAnswer(code: "482913", context: .init(deviceFingerprint: Data(repeating: 3, count: 32), macFingerprint: fpMac),
                                       deviceMessage: devSide.message)!
    let f = PairingPAKE.deviceFinish(devSide, macMessage: macSide.message)!
    return f.macProof != macSide.macProof && !PairingPAKE.isValidDeviceProof(f.deviceProof, expected: macSide.expectedDeviceProof)
}())
check("a low-order device message is refused", PairingPAKE.macAnswer(code: "482913", context: context, deviceMessage: Data(repeating: 0, count: 32)) == nil)
check("a low-order Mac message is refused", PairingPAKE.deviceFinish(start, macMessage: Data(repeating: 0, count: 32)) == nil)
check("a short message is refused", PairingPAKE.macAnswer(code: "482913", context: context, deviceMessage: Data(repeating: 1, count: 31)) == nil)
check("a proof for another expected value is refused",
      !PairingPAKE.isValidDeviceProof(mac.expectedDeviceProof, expected: PairingPAKE.macAnswer(code: "482914", context: context, deviceMessage: start.message)!.expectedDeviceProof))

// The keys bind the transcript: a confirmation made for one exchange does not check in another.
let otherStart = PairingPAKE.deviceStart(code: "482913", context: context)!
let otherMac = PairingPAKE.macAnswer(code: "482913", context: context, deviceMessage: otherStart.message)!
check("a fresh exchange has a fresh Mac message", otherMac.message != mac.message)
check("a Mac proof from one exchange does not check in another",
      !PairingPAKE.isValidDeviceProof(otherMac.macProof, expected: PairingPAKE.deviceFinish(start, macMessage: mac.message)!.macProof))

print(failures == 0 ? "ALL PASS (\(checks) checks)" : "\(failures) FAILED of \(checks)")
exit(Int32(min(failures, 100)))
