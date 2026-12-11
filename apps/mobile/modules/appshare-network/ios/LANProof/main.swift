import CryptoKit
import Foundation

// Offline fixture for the native LAN discovery slice (round 1/3).
//
// Compiles the exact module sources (no stubs, no Bonjour, no sockets, no
// Keychain, no devices) and drives LANDiscoverySeam.select through pure
// synthetic IPv4/IPv6/interface and wrong-proof cases.
//
// Build + run (from the repo root):
//   swiftc -o /tmp/lan-proof \
//     apps/mobile/modules/appshare-network/ios/RemoteIdentity.swift \
//     apps/mobile/modules/appshare-network/ios/PairedMacs.swift \
//     apps/mobile/modules/appshare-network/ios/LANDiscoverySeam.swift \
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
            name: String = "Studio") -> LANAdvertisement {
    LANAdvertisement(serviceName: name, serviceType: type, domain: domain,
                     txt: txt ?? ["r": tagA, "p": "1"],
                     hostLiteral: host, port: port, interfaceName: "en0", interfaceKind: kind)
}

// Valid IPv4 wifi candidate.
let valid = LANDiscoverySeam.select(advertisements: [advert()], saved: [macA, macB])
check("ipv4-wifi-pairing-required-matches", valid.count == 1 && valid[0].peer == "node-a" && valid[0].hostHint == "192.168.1.20")

// Name is never trusted: same tag under a stranger's name still maps to the saved Mac.
let renamed = LANDiscoverySeam.select(advertisements: [advert(name: "Evil Twin")], saved: [macA])
check("name-ignored-tag-wins", renamed.count == 1 && renamed[0].peer == "node-a")

// Uppercase TXT keys read the same (RFC 6763 6.4).
let upper = LANDiscoverySeam.select(advertisements: [advert(txt: ["R": tagA, "P": "1"])], saved: [macA])
check("txt-keys-case-insensitive", upper.count == 1)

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

// Damaged saved records are dropped, never pinned.
let damagedKey = PairedMac(peer: "node-a", macID: macA.macID, fingerprint: macA.fingerprint,
                            recognitionKey: Base64URL.encode(Data(repeating: 1, count: 8)), name: "Studio")
check("damaged-record-rejected", LANDiscoverySeam.select(advertisements: [advert()], saved: [damagedKey]).isEmpty)
let forgedID = PairedMac(peer: "node-a", macID: macB.macID, fingerprint: macA.fingerprint,
                          recognitionKey: macA.recognitionKey, name: "Studio")
check("forged-macid-rejected", LANDiscoverySeam.select(advertisements: [advert()], saved: [forgedID]).isEmpty)

// Host policy: VPN / public / bad port / wrong interface / service / domain.
check("vpn-ipv4-rejected", LANDiscoverySeam.select(advertisements: [advert(host: "100.64.0.5")], saved: [macA]).isEmpty)
check("vpn-ipv6-rejected", LANDiscoverySeam.select(advertisements: [advert(host: "fd7a:115c:a1e0::1")], saved: [macA]).isEmpty)
check("public-ipv4-rejected", LANDiscoverySeam.select(advertisements: [advert(host: "8.8.8.8")], saved: [macA]).isEmpty)
check("public-ipv6-rejected", LANDiscoverySeam.select(advertisements: [advert(host: "2001:db8::1")], saved: [macA]).isEmpty)
check("bad-port-zero-rejected", LANDiscoverySeam.select(advertisements: [advert(port: 0)], saved: [macA]).isEmpty)
check("cellular-rejected", LANDiscoverySeam.select(advertisements: [advert(kind: "cellular")], saved: [macA]).isEmpty)
check("other-interface-rejected", LANDiscoverySeam.select(advertisements: [advert(kind: "other")], saved: [macA]).isEmpty)
check("wrong-service-rejected", LANDiscoverySeam.select(advertisements: [advert(type: "_sill._tcp")], saved: [macA]).isEmpty)
check("wrong-domain-rejected", LANDiscoverySeam.select(advertisements: [advert(domain: "example.com.")], saved: [macA]).isEmpty)

// IPv6: ULA + link-local pass on wifi; loopback only when allowed.
check("ipv6-ula-matches", LANDiscoverySeam.select(advertisements: [advert(host: "fd00::5")], saved: [macA]).count == 1)
check("ipv6-linklocal-matches", LANDiscoverySeam.select(advertisements: [advert(host: "fe80::1%en0")], saved: [macA]).count == 1)
check("loopback-refused-by-default", LANDiscoverySeam.select(advertisements: [advert(host: "127.0.0.1")], saved: [macA]).isEmpty)
let loopAllowed = LANDiscoverySeam.select(advertisements: [advert(host: "127.0.0.1")], saved: [macA], allowLoopback: true)
check("loopback-allowed-in-debug", loopAllowed.count == 1)

// Wired works like wifi; bound is enforced.
check("wired-matches", LANDiscoverySeam.select(advertisements: [advert(kind: "wiredEthernet")], saved: [macA]).count == 1)

if failures == 0 {
    print("LAN proof: all checks passed")
} else {
    print("LAN proof: \(failures) failure(s)")
    exit(1)
}
