import CryptoKit
import Foundation

// Offline fixture for the native LAN discovery slice (round 2/3).
//
// Compiles the exact module sources (no stubs, no Bonjour, no sockets, no
// Keychain, no devices) and drives LANDiscoverySeam.select through pure
// synthetic IPv4/IPv6/interface and wrong-proof cases, plus the round-2
// reviewed boundaries: ambiguous case-variant TXT keys, bare p, duplicate
// advertisements vs the 16-slot cap, strict DNS-free literal forms, and
// link-local zone binding.
//
// Build + run (from the repo root):
//   swiftc -o /tmp/lan-proof \
//     apps/mobile/modules/appshare-network/ios/RemoteIdentity.swift \
//     apps/mobile/modules/appshare-network/ios/PairedMacs.swift \
//     apps/mobile/modules/appshare-network/ios/LANDiscoverySeam.swift \
//     apps/mobile/modules/appshare-network/ios/LANRoute.swift \
//     apps/mobile/modules/appshare-network/ios/PairingProof.swift \
//     apps/mobile/modules/appshare-network/ios/PairingPAKE.swift \
//     apps/mobile/modules/appshare-network/ios/LANProof/main.swift \
//   && /tmp/lan-proof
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

func tagFor(recognitionKey: Data, nonce: [UInt8]) -> String {
    var message = Data("appshare-tag-v1".utf8)
    message.append(Data(nonce))
    let digest = Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: recognitionKey)).prefix(6))
    return Base64URL.encode(Data(nonce) + digest)
}

// Fixed fixtures: no randomness, no Keychain.
let pinA = Data((1...32).map { UInt8($0) })
let recognitionA = Data(repeating: 0xA5, count: 32)
let pinB = Data((101...132).map { UInt8($0) })
let recognitionB = Data(repeating: 0x5A, count: 32)
let macA = PairedMac(peer: "node-a", macID: MacID.make(fingerprint: pinA),
                     fingerprint: Base64URL.encode(pinA), recognitionKey: Base64URL.encode(recognitionA), name: "Studio")
let macB = PairedMac(peer: "node-b", macID: MacID.make(fingerprint: pinB),
                     fingerprint: Base64URL.encode(pinB), recognitionKey: Base64URL.encode(recognitionB), name: "Office")
check("fixture-records-valid", PairedMacs.isValid(macA) && PairedMacs.isValid(macB))

let nonce: [UInt8] = [1, 2, 3, 4, 5, 6]
let tagA = tagFor(recognitionKey: recognitionA, nonce: nonce)
check("fixture-tag-matches", LANRecognitionTag.matches(tagA, recognitionKey: recognitionA))
check("fixture-tag-rejects-other-key", !LANRecognitionTag.matches(tagA, recognitionKey: recognitionB))

func advert(host: String = "192.168.1.20", port: Int = 7455, txt: [String: String]? = nil,
            kind: String = "wifi", type: String = "_appshare._tcp", domain: String = "local.",
            name: String = "Studio", iface: String = "en0") -> LANAdvertisement {
    LANAdvertisement(serviceName: name, serviceType: type, domain: domain,
                     txt: txt ?? ["r": tagA, "p": "1"],
                     hostLiteral: host, port: port, interfaceName: iface, interfaceKind: kind)
}

// Valid IPv4 wifi candidate.
let valid = LANDiscoverySeam.select(advertisements: [advert()], saved: [macA, macB])
check("ipv4-wifi-pairing-required-matches", valid.count == 1 && valid[0].peer == "node-a" && valid[0].hostHint == "192.168.1.20")

// Name is never trusted: same tag under a stranger's name still maps to the saved Mac.
let renamed = LANDiscoverySeam.select(advertisements: [advert(name: "Evil Twin")], saved: [macA])
check("name-ignored-tag-wins", renamed.count == 1 && renamed[0].peer == "node-a")

// Uppercase TXT keys read the same (RFC 6763 6.4) when unambiguous.
let upper = LANDiscoverySeam.select(advertisements: [advert(txt: ["R": tagA, "P": "1"])], saved: [macA])
check("txt-keys-case-insensitive", upper.count == 1)

// Ambiguous case-variant keys reject the row without trapping; unrelated
// duplicate-case keys are ignored.
check("ambiguous-r-rejected", LANDiscoverySeam.select(advertisements: [advert(txt: ["r": tagA, "R": tagA, "p": "1"])], saved: [macA]).isEmpty)
check("ambiguous-p-rejected", LANDiscoverySeam.select(advertisements: [advert(txt: ["r": tagA, "p": "1", "P": "0"])], saved: [macA]).isEmpty)
check("unrelated-duplicate-keys-ignored",
      LANDiscoverySeam.select(advertisements: [advert(txt: ["r": tagA, "p": "1", "X": "1", "x": "2"])], saved: [macA]).count == 1)

// A bare p (empty value) stays present: pairing-required, still matches.
let bareP = LANDiscoverySeam.select(advertisements: [advert(txt: ["r": tagA, "p": ""])], saved: [macA])
check("bare-p-stays-pairing-required", bareP.count == 1 && bareP[0].door == .pairingRequired)

// Open door also yields a paired candidate when the tag matches.
let open = LANDiscoverySeam.select(advertisements: [advert(txt: ["r": tagA, "p": "0"])], saved: [macA])
check("open-door-matches", open.count == 1 && open[0].door == .open)

// Plain door never yields a paired candidate, even with a good tag.
let plain = LANDiscoverySeam.select(advertisements: [advert(txt: ["r": tagA])], saved: [macA])
check("plain-door-rejected", plain.isEmpty)
let plainP = LANDiscoverySeam.select(advertisements: [advert(txt: ["r": tagA, "p": "weird"])], saved: [macA])
check("unknown-p-reads-pairing-required", plainP.count == 1 && plainP[0].door == .pairingRequired)

// Wrong proof: flipped tag, unknown tag, missing tag.
var badTag = tagA
badTag = String(badTag.dropLast()) + (badTag.hasSuffix("A") ? "B" : "A")
check("wrong-tag-rejected", LANDiscoverySeam.select(advertisements: [advert(txt: ["r": badTag, "p": "1"])], saved: [macA]).isEmpty)
let unknownTag = tagFor(recognitionKey: Data(repeating: 0x77, count: 32), nonce: nonce)
check("unknown-tag-rejected", LANDiscoverySeam.select(advertisements: [advert(txt: ["r": unknownTag, "p": "1"])], saved: [macA]).isEmpty)
check("missing-tag-rejected", LANDiscoverySeam.select(advertisements: [advert(txt: ["p": "1"])], saved: [macA]).isEmpty)
check("malformed-tag-rejected", LANDiscoverySeam.select(advertisements: [advert(txt: ["r": "!!!", "p": "1"])], saved: [macA]).isEmpty)

// Ambiguous tag (same recognition key on two records) never dials.
let macA2 = PairedMac(peer: "node-a2", macID: MacID.make(fingerprint: pinA),
                       fingerprint: Base64URL.encode(pinA), recognitionKey: Base64URL.encode(recognitionA), name: "Studio 2")
check("ambiguous-tag-rejected", LANDiscoverySeam.select(advertisements: [advert()], saved: [macA, macA2]).isEmpty)

// Damaged saved records are dropped, never pinned; a blank name is not a record.
let damagedKey = PairedMac(peer: "node-a", macID: macA.macID, fingerprint: macA.fingerprint,
                            recognitionKey: Base64URL.encode(Data(repeating: 1, count: 8)), name: "Studio")
check("damaged-record-rejected", LANDiscoverySeam.select(advertisements: [advert()], saved: [damagedKey]).isEmpty)
let forgedID = PairedMac(peer: "node-a", macID: macB.macID, fingerprint: macA.fingerprint,
                          recognitionKey: macA.recognitionKey, name: "Studio")
check("forged-macid-rejected", LANDiscoverySeam.select(advertisements: [advert()], saved: [forgedID]).isEmpty)
let blankName = PairedMac(peer: "node-a", macID: macA.macID, fingerprint: macA.fingerprint,
                           recognitionKey: macA.recognitionKey, name: "   ")
check("blank-name-rejected", LANDiscoverySeam.select(advertisements: [advert()], saved: [blankName]).isEmpty)

// Host policy: VPN / public / bad port / wrong interface / service / domain.
check("vpn-ipv4-rejected", LANDiscoverySeam.select(advertisements: [advert(host: "100.64.0.5")], saved: [macA]).isEmpty)
check("vpn-ipv6-rejected", LANDiscoverySeam.select(advertisements: [advert(host: "fd7a:115c:a1e0::1")], saved: [macA]).isEmpty)
check("public-ipv4-rejected", LANDiscoverySeam.select(advertisements: [advert(host: "8.8.8.8")], saved: [macA]).isEmpty)
check("public-ipv6-rejected", LANDiscoverySeam.select(advertisements: [advert(host: "2001:db8::1")], saved: [macA]).isEmpty)
check("bad-port-zero-rejected", LANDiscoverySeam.select(advertisements: [advert(port: 0)], saved: [macA]).isEmpty)
check("bad-port-huge-rejected", LANDiscoverySeam.select(advertisements: [advert(port: 99999)], saved: [macA]).isEmpty)
check("cellular-rejected", LANDiscoverySeam.select(advertisements: [advert(kind: "cellular")], saved: [macA]).isEmpty)
check("other-interface-rejected", LANDiscoverySeam.select(advertisements: [advert(kind: "other")], saved: [macA]).isEmpty)
check("empty-interface-name-rejected", LANDiscoverySeam.select(advertisements: [advert(iface: "")], saved: [macA]).isEmpty)
check("wrong-service-rejected", LANDiscoverySeam.select(advertisements: [advert(type: "_sill._tcp")], saved: [macA]).isEmpty)
check("wrong-domain-rejected", LANDiscoverySeam.select(advertisements: [advert(domain: "example.com.")], saved: [macA]).isEmpty)

// Strict DNS-free literal forms: signed, hex, leading-zero, truncated and
// overlong IPv4 rejected; malformed/bracketed IPv6 rejected; no names.
check("signed-ipv4-rejected", LANDiscoverySeam.select(advertisements: [advert(host: "+192.168.1.20")], saved: [macA]).isEmpty)
check("negative-ipv4-rejected", LANDiscoverySeam.select(advertisements: [advert(host: "192.168.1.-20")], saved: [macA]).isEmpty)
check("hex-ipv4-rejected", LANDiscoverySeam.select(advertisements: [advert(host: "0xC0.168.1.20")], saved: [macA]).isEmpty)
check("leading-zero-ipv4-rejected", LANDiscoverySeam.select(advertisements: [advert(host: "01.2.3.4")], saved: [macA]).isEmpty)
check("truncated-ipv4-rejected", LANDiscoverySeam.select(advertisements: [advert(host: "192.168.1")], saved: [macA]).isEmpty)
check("overlong-ipv4-rejected", LANDiscoverySeam.select(advertisements: [advert(host: "192.168.1.20.5")], saved: [macA]).isEmpty)
check("malformed-ipv6-rejected", LANDiscoverySeam.select(advertisements: [advert(host: "fd::xyz")], saved: [macA]).isEmpty)
check("short-group-ipv6-rejected", LANDiscoverySeam.select(advertisements: [advert(host: "fc::1")], saved: [macA]).isEmpty)
check("short-group-linklocal-lookalike-rejected", LANDiscoverySeam.select(advertisements: [advert(host: "fe8::1")], saved: [macA]).isEmpty)
check("truncated-ula-rejected", LANDiscoverySeam.select(advertisements: [advert(host: "fd::1")], saved: [macA]).isEmpty)
check("ipv4-mapped-ipv6-rejected", LANDiscoverySeam.select(advertisements: [advert(host: "::ffff:192.168.1.20")], saved: [macA]).isEmpty)
check("empty-tag-rejected", LANDiscoverySeam.select(advertisements: [advert(txt: ["r": "", "p": "1"])], saved: [macA]).isEmpty)
check("bracketed-ipv6-rejected", LANDiscoverySeam.select(advertisements: [advert(host: "[fd00::5]")], saved: [macA]).isEmpty)
check("hostname-rejected", LANDiscoverySeam.select(advertisements: [advert(host: "mac-mini.local")], saved: [macA]).isEmpty)
check("localhost-name-rejected", LANDiscoverySeam.select(advertisements: [advert(host: "localhost")], saved: [macA], allowLoopback: true).isEmpty)

// Zones: rejected on IPv4 and non-link-local IPv6; link-local must match.
check("zone-on-ipv4-rejected", LANDiscoverySeam.select(advertisements: [advert(host: "192.168.1.20%en0")], saved: [macA]).isEmpty)
check("zone-on-ula-rejected", LANDiscoverySeam.select(advertisements: [advert(host: "fd00::5%en0")], saved: [macA]).isEmpty)
check("wrong-zone-rejected", LANDiscoverySeam.select(advertisements: [advert(host: "fe80::1%en1", iface: "en0")], saved: [macA]).isEmpty)
let scoped = LANDiscoverySeam.select(advertisements: [advert(host: "fe80::1", iface: "en0")], saved: [macA])
check("missing-zone-materialized", scoped.count == 1 && scoped[0].hostHint == "fe80::1%en0" && scoped[0].interfaceName == "en0")

// IPv6: ULA + link-local pass on wifi; loopback only when allowed.
check("ipv6-ula-matches", LANDiscoverySeam.select(advertisements: [advert(host: "fd00::5")], saved: [macA]).count == 1)
check("ipv6-ula-normalized-lowercase",
      LANDiscoverySeam.select(advertisements: [advert(host: "FD00::5")], saved: [macA]).first?.hostHint == "fd00::5")
check("ipv6-linklocal-matches", LANDiscoverySeam.select(advertisements: [advert(host: "fe80::1%en0")], saved: [macA]).count == 1)
check("loopback-refused-by-default", LANDiscoverySeam.select(advertisements: [advert(host: "127.0.0.1")], saved: [macA]).isEmpty)
let loopAllowed = LANDiscoverySeam.select(advertisements: [advert(host: "127.0.0.1")], saved: [macA], allowLoopback: true)
check("loopback-allowed-in-debug", loopAllowed.count == 1)

// Wired works like wifi.
check("wired-matches", LANDiscoverySeam.select(advertisements: [advert(kind: "wiredEthernet")], saved: [macA]).count == 1)

// Pairing interface policy: a device pairs over Wi-Fi only; the Simulator
// (no Wi-Fi radio) may use the host's wired LAN. Both builds are pinned here
// because this proof binary runs only one of them.
check("pairing-wifi-accepted",
      LANRoute.isPairingInterface(.wifi, simulator: false) && LANRoute.isPairingInterface(.wifi, simulator: true))
check("pairing-wired-device-refused", !LANRoute.isPairingInterface(.wiredEthernet, simulator: false))
check("pairing-wired-simulator-accepted", LANRoute.isPairingInterface(.wiredEthernet, simulator: true))
check("pairing-other-kinds-refused",
      !LANRoute.isPairingInterface(.cellular, simulator: true) &&
      !LANRoute.isPairingInterface(.loopback, simulator: false) &&
      !LANRoute.isPairingInterface(.other, simulator: true))
check("pairing-default-follows-build", LANRoute.isPairingInterface(.wiredEthernet) == LANRoute.isSimulator)

// Dedup: repeats never crowd the cap; distinct rows still bound at 16.
let repeats = LANDiscoverySeam.select(advertisements: Array(repeating: advert(), count: 20), saved: [macA])
check("repeat-adverts-deduped", repeats.count == 1)
let distinct = LANDiscoverySeam.select(
    advertisements: (1...20).map { advert(host: "192.168.1.\($0)", name: "Mac \($0)") }, saved: [macA])
check("distinct-cap-sixteen", distinct.count == 16)
let mixed = LANDiscoverySeam.select(
    advertisements: Array(repeating: advert(host: "192.168.1.9"), count: 10)
        + (1...5).map { advert(host: "192.168.2.\($0)", name: "Other \($0)") }, saved: [macA])
check("repeats-do-not-crowd-cap", mixed.count == 6)

// The typed code's PAKE. Vectors shared with the Android PairingPAKETest.
func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
let codeFPDev = Data(SHA256.hash(data: Data("device".utf8)))
let codeFPMac = Data(SHA256.hash(data: Data("mac".utf8)))
let codeContext = PairingPAKE.Context(deviceFingerprint: codeFPDev, macFingerprint: codeFPMac)
check("pake-generator-vector",
      PairingPAKE.generator(code: "482913", context: codeContext).map(hex)
        == "b507ddfd96518a6664f74fc586016ed6893df2782a4d76090ce600b18df7c74b")
let pakeTranscript = PairingPAKE.transcript(
    context: codeContext, deviceMessage: Data(repeating: 0x11, count: 32),
    macMessage: Data(repeating: 0x22, count: 32))
let pakeKeys = PairingPAKE.keys(shared: Data((0..<32).map(UInt8.init)), transcript: pakeTranscript)!
check("pake-device-key-vector",
      hex(pakeKeys.device) == "59c19b73d581b49276315897ddf4becfb8e036bf3d887eac99082480c897a4e7")
check("pake-mac-key-vector",
      hex(pakeKeys.mac) == "836a58afa80f1b6e939fb1360cc60022f74c10d47329e39a31ce141ce259e979")
check("pake-compare-vector", PairingCompareCode.code(macProof: pakeKeys.mac) == "590484")
if let start = PairingPAKE.deviceStart(code: "482913", context: codeContext),
   let challenge = PairingPAKE.macAnswer(code: "482913", context: codeContext, deviceMessage: start.message),
   let finish = PairingPAKE.deviceFinish(start, macMessage: challenge.message) {
    check("pake-both-sides-agree", finish.macProof == challenge.macProof)
    check("pake-compare-agrees", finish.compareCode == challenge.compareCode)
    check("pake-device-proof-checks",
          PairingPAKE.isValidDeviceProof(finish.deviceProof, expected: challenge.expectedDeviceProof))
} else {
    check("pake-exchange-runs", false)
}
if let start = PairingPAKE.deviceStart(code: "482913", context: codeContext),
   let wrong = PairingPAKE.macAnswer(code: "482914", context: codeContext, deviceMessage: start.message),
   let finish = PairingPAKE.deviceFinish(start, macMessage: wrong.message) {
    check("pake-wrong-code-never-checks",
          finish.macProof != wrong.macProof &&
            !PairingPAKE.isValidDeviceProof(finish.deviceProof, expected: wrong.expectedDeviceProof))
} else {
    check("pake-wrong-code-refused", false)
}

if failures == 0 {
    print("LAN proof: all checks passed")
} else {
    print("LAN proof: \(failures) failure(s)")
    exit(1)
}
