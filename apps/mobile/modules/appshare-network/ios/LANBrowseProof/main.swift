import CryptoKit
import Foundation

// Offline fixture for the native LAN browse/resolve seam (R1/3).
//
// Compiles the exact module sources (no stubs, no Bonjour, no sockets, no
// Keychain, no devices) and drives LANBrowseSeam + the hardened
// LANDiscoverySeam through synthetic resolve events, cancel/generation
// rotation, duplicate TXT + rename handling, numeric address picks, and the
// R2-N1 hardening (stray-colon IPv6, embedded NUL, canonical dedup).
//
// Build + run (from the repo root):
//   swiftc -o /tmp/lan-browse-proof \
//     apps/mobile/modules/appshare-network/ios/RemoteIdentity.swift \
//     apps/mobile/modules/appshare-network/ios/PairedMacs.swift \
//     apps/mobile/modules/appshare-network/ios/LANDiscoverySeam.swift \
//     apps/mobile/modules/appshare-network/ios/LANBrowseSeam.swift \
//     apps/mobile/modules/appshare-network/ios/LANBrowseProof/main.swift \
//   && /tmp/lan-browse-proof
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

let pinA = Data((1...32).map { UInt8($0) })
let recognitionA = Data(repeating: 0xA5, count: 32)
let macA = PairedMac(peer: "node-a", macID: MacID.make(fingerprint: pinA),
                      fingerprint: Base64URL.encode(pinA), recognitionKey: Base64URL.encode(recognitionA), name: "Studio")
check("fixture-record-valid", PairedMacs.isValid(macA))

let nonce: [UInt8] = [1, 2, 3, 4, 5, 6]
let tagA = tagFor(recognitionKey: recognitionA, nonce: nonce)

func iface(_ name: String = "en0", _ kind: String = "wifi") -> LANInterfaceIdentity {
    LANInterfaceIdentity(name: name, kind: kind)
}
func endpoint(host: String = "192.168.1.20", port: Int = 7455,
              entries: [LANTXTEntry]? = nil, map: [String: String]? = nil,
              name: String = "Studio", ifaceName: String = "en0", kind: String = "wifi") -> LANResolvedEndpoint {
    LANResolvedEndpoint(serviceName: name, hostLiteral: host, port: port,
                        iface: iface(ifaceName, kind),
                        txtEntries: entries ?? [LANTXTEntry(key: "r", value: tagA), LANTXTEntry(key: "p", value: "1")],
                        txtMap: map ?? [:])
}

// Valid endpoint normalizes.
let hit = LANBrowseSeam.normalizeEndpoint(endpoint())
check("valid-endpoint-normalizes", hit?.hostHint == "192.168.1.20" && hit?.door == .pairingRequired && hit?.tag == tagA)

// Raw entries win over the lossy Map.
let rawWins = LANBrowseSeam.normalizeEndpoint(endpoint(
    entries: [LANTXTEntry(key: "r", value: tagA), LANTXTEntry(key: "p", value: "1")],
    map: ["r": tagA, "p": "0"]))
check("raw-entries-win-over-lossy-map", rawWins?.door == .pairingRequired)

// Case-variant duplicates reject where detectable; unrelated keys ignored.
check("ambiguous-raw-r-rejected",
      LANBrowseSeam.normalizeEndpoint(endpoint(entries: [LANTXTEntry(key: "r", value: tagA), LANTXTEntry(key: "R", value: tagA), LANTXTEntry(key: "p", value: "1")])) == nil)
check("ambiguous-raw-p-rejected",
      LANBrowseSeam.normalizeEndpoint(endpoint(entries: [LANTXTEntry(key: "r", value: tagA), LANTXTEntry(key: "p", value: "1"), LANTXTEntry(key: "P", value: "0")])) == nil)
check("unrelated-duplicate-keys-ignored",
      LANBrowseSeam.normalizeEndpoint(endpoint(entries: [LANTXTEntry(key: "r", value: tagA), LANTXTEntry(key: "p", value: "1"), LANTXTEntry(key: "X", value: "1"), LANTXTEntry(key: "x", value: "2")])) != nil)

// Bare p stays pairing-required; plain never binds.
check("bare-p-pairing-required",
      LANBrowseSeam.normalizeEndpoint(endpoint(entries: [LANTXTEntry(key: "r", value: tagA), LANTXTEntry(key: "p", value: "")]))?.door == .pairingRequired)
check("plain-never-binds",
      LANBrowseSeam.normalizeEndpoint(endpoint(entries: [LANTXTEntry(key: "r", value: tagA)])) == nil)

// No stand-in interface.
check("empty-interface-rejected", LANBrowseSeam.normalizeEndpoint(endpoint(ifaceName: "", kind: "wifi")) == nil)
check("cellular-rejected", LANBrowseSeam.normalizeEndpoint(endpoint(ifaceName: "en0", kind: "cellular")) == nil)
check("unknown-kind-rejected", LANBrowseSeam.normalizeEndpoint(endpoint(ifaceName: "en0", kind: "")) == nil)
check("interface-kind-mapping", LANBrowseSeam.interfaceKind(forNWType: "wifi") == "wifi" &&
      LANBrowseSeam.interfaceKind(forNWType: "wiredEthernet") == "wiredEthernet" &&
      LANBrowseSeam.interfaceKind(forNWType: "cellular") == nil &&
      LANBrowseSeam.interfaceKind(forNWType: "other") == nil)

// Service/domain/port strictness.
check("wrong-service-rejected", LANBrowseSeam.normalizeEndpoint(endpoint(), expectedServiceType: "_sill._tcp") == nil)
check("wrong-domain-rejected", LANBrowseSeam.normalizeEndpoint(endpoint(), domain: "example.com.") == nil)
check("bad-port-rejected", LANBrowseSeam.normalizeEndpoint(endpoint(port: 0)) == nil)

// Stray-colon IPv6 rejected (R2 N1); canonical form passes.
check("leading-colon-rejected", LANBrowseSeam.normalizeEndpoint(endpoint(host: ":fd00::5")) == nil)
check("triple-colon-rejected", LANBrowseSeam.normalizeEndpoint(endpoint(host: "fd00:::5")) == nil)
check("trailing-colon-rejected", LANBrowseSeam.normalizeEndpoint(endpoint(host: "fd00::5:")) == nil)
check("canonical-ula-passes", LANBrowseSeam.normalizeEndpoint(endpoint(host: "fd00::5"))?.hostHint == "fd00::5")

// Embedded NUL rejects everywhere.
check("nul-host-rejected", LANBrowseSeam.normalizeEndpoint(endpoint(host: "192.168.1.20\0")) == nil)
check("nul-name-rejected", LANBrowseSeam.normalizeEndpoint(endpoint(host: "192.168.1.20", name: "Stu\0dio")) == nil)
check("nul-tag-rejected",
      LANBrowseSeam.normalizeEndpoint(endpoint(entries: [LANTXTEntry(key: "r", value: tagA + "\0"), LANTXTEntry(key: "p", value: "1")])) == nil)
check("nul-key-rejected",
      LANBrowseSeam.normalizeEndpoint(endpoint(entries: [LANTXTEntry(key: "r\0", value: tagA), LANTXTEntry(key: "p", value: "1")])) == nil)

// Numeric parser never resolves: names, brackets, zones on v4/ULA, tailnet, mapped.
check("hostname-rejected", LANBrowseSeam.normalizeEndpoint(endpoint(host: "mac-mini.local")) == nil)
check("bracketed-rejected", LANBrowseSeam.normalizeEndpoint(endpoint(host: "[fd00::5]")) == nil)
check("zone-on-ipv4-rejected", LANBrowseSeam.normalizeEndpoint(endpoint(host: "192.168.1.20%en0")) == nil)
check("zone-on-ula-rejected", LANBrowseSeam.normalizeEndpoint(endpoint(host: "fd00::5%en0")) == nil)
check("vpn-ipv4-rejected", LANBrowseSeam.normalizeEndpoint(endpoint(host: "100.64.0.5")) == nil)
check("vpn-ipv6-rejected", LANBrowseSeam.normalizeEndpoint(endpoint(host: "fd7a:115c:a1e0::1")) == nil)
check("mapped-rejected", LANBrowseSeam.normalizeEndpoint(endpoint(host: "::ffff:192.168.1.20")) == nil)

// Canonical dedup: alternate spellings collapse; rename does not add a slot.
let longHit = LANBrowseSeam.normalizeEndpoint(endpoint(host: "fd00:0:0:0:0:0:0:5"))
let shortHit = LANBrowseSeam.normalizeEndpoint(endpoint(host: "fd00::5"))
check("canonical-spellings-collapse", longHit?.hostHint == shortHit?.hostHint && shortHit?.hostHint == "fd00::5")

// Link-local zone binds to the observed interface.
check("missing-zone-materialized",
      LANBrowseSeam.normalizeEndpoint(endpoint(host: "fe80::1", ifaceName: "en0"))?.hostHint == "fe80::1%en0")
check("wrong-zone-rejected",
      LANBrowseSeam.normalizeEndpoint(endpoint(host: "fe80::1%en1", ifaceName: "en0")) == nil)

// Address pick: IPv4 first, then IPv6, never names.
check("pick-prefers-ipv4", LANBrowseSeam.pickNumericHost(["fd00::5", "192.168.1.20"]) == "192.168.1.20")
check("pick-ipv6", LANBrowseSeam.pickNumericHost(["fd00::5"]) == "fd00::5")
check("pick-rejects-name", LANBrowseSeam.pickNumericHost(["mac-mini.local"]) == nil)
check("pick-rejects-bracketed", LANBrowseSeam.pickNumericHost(["[fd00::5]"]) == nil)

// Bind to saved: exactly one complete record; no pin in the target.
if let h = LANBrowseSeam.normalizeEndpoint(endpoint()) {
    let bound = LANBrowseSeam.bindToSaved(h, saved: [macA])
    check("bind-carries-ids-and-route", bound?.macID == macA.macID && bound?.route == "local" && bound?.interfaceName == "en0")
    let macA2 = PairedMac(peer: "node-a2", macID: macA.macID, fingerprint: macA.fingerprint,
                           recognitionKey: macA.recognitionKey, name: "Studio 2")
    check("ambiguous-bind-rejected", LANBrowseSeam.bindToSaved(h, saved: [macA, macA2]) == nil)
    check("empty-bind-rejected", LANBrowseSeam.bindToSaved(h, saved: []) == nil)
} else {
    check("bind-carries-ids-and-route", false)
}

// Session: bounded, cancelable, generation-retired.
let session = LANBrowseSeam.BrowseSession()
let g1 = session.start()
check("session-found", session.onFound(generation: g1, endpoint: endpoint(host: "192.168.1.21", name: "Mac 1")))
check("session-resolved", session.onResolved(generation: g1, endpoint: endpoint(host: "192.168.1.22", name: "Mac 2")))
check("session-two-pending", session.pendingCount() == 2 && session.snapshotHits().count == 2)
check("stale-generation-ignored", !session.onFound(generation: g1 - 1, endpoint: endpoint(host: "192.168.1.99", name: "Stale")) &&
      !session.onLost(generation: g1 - 1, serviceName: "Mac 1"))
check("lost-removes", session.onLost(generation: g1, serviceName: "Mac 1") && session.snapshotHits().count == 1)
let g2 = session.restart()
check("restart-retires-old", !session.onFound(generation: g1, endpoint: endpoint(host: "192.168.1.98", name: "Old")) &&
      session.onFound(generation: g2, endpoint: endpoint()))
check("restart-one-hit", session.snapshotHits().count == 1)
session.close()
check("close-drops", session.closed && !session.onFound(generation: g2, endpoint: endpoint(host: "192.168.1.97", name: "Late")) && session.snapshotHits().isEmpty)

// Cap at sixteen canonical targets; renames do not add slots.
let capped = LANBrowseSeam.BrowseSession()
let gc = capped.start()
for i in 1...20 {
    _ = capped.onFound(generation: gc, endpoint: endpoint(host: "192.168.1.\(i)", name: "Mac \(i)"))
}
check("cap-sixteen", capped.snapshotHits().count == 16)
let renames = LANBrowseSeam.BrowseSession()
let gr = renames.start()
_ = renames.onFound(generation: gr, endpoint: endpoint(host: "192.168.1.9", name: "Mac"))
_ = renames.onFound(generation: gr, endpoint: endpoint(host: "192.168.1.9", name: "Mac (2)"))
check("rename-no-extra-slot", renames.snapshotHits().count == 1)

// Selector hardening (NUL / stray colon / canonical) still holds end to end.
func advert(host: String, txt: [String: String]? = nil, name: String = "Studio") -> LANAdvertisement {
    LANAdvertisement(serviceName: name, txt: txt ?? ["r": tagA, "p": "1"],
                     hostLiteral: host, port: 7455, interfaceName: "en0", interfaceKind: "wifi")
}
check("selector-stray-colons-rejected",
      LANDiscoverySeam.select(advertisements: [advert(host: ":fd00::5")], saved: [macA]).isEmpty &&
      LANDiscoverySeam.select(advertisements: [advert(host: "fd00:::5")], saved: [macA]).isEmpty &&
      LANDiscoverySeam.select(advertisements: [advert(host: "fd00::5:")], saved: [macA]).isEmpty)
check("selector-nul-rejected",
      LANDiscoverySeam.select(advertisements: [advert(host: "192.168.1.20\0")], saved: [macA]).isEmpty &&
      LANDiscoverySeam.select(advertisements: [advert(host: "192.168.1.20", txt: ["r": tagA + "\0", "p": "1"])], saved: [macA]).isEmpty)
let selLong = LANDiscoverySeam.select(advertisements: [advert(host: "fd00:0:0:0:0:0:0:5")], saved: [macA])
let selShort = LANDiscoverySeam.select(advertisements: [advert(host: "fd00::5")], saved: [macA])
check("selector-canonical", selLong.first?.hostHint == selShort.first?.hostHint && selShort.first?.hostHint == "fd00::5")
check("selector-rename-dedup",
      LANDiscoverySeam.select(advertisements: [advert(host: "192.168.1.9", name: "Mac"), advert(host: "192.168.1.9", name: "Mac (2)")], saved: [macA]).count == 1)

if failures == 0 {
    print("LAN browse proof: all checks passed")
} else {
    print("LAN browse proof: \(failures) failure(s)")
    exit(1)
}
