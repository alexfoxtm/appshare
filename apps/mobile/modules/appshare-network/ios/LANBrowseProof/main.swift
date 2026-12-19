import CryptoKit
import Foundation

// Offline fixture for the native LAN browse/resolve seam (R2/3).
//
// Compiles the exact module sources (no stubs, no Bonjour, no sockets, no
// Keychain, no devices) and drives LANBrowseSeam + LANTxtWire + the hardened
// LANDiscoverySeam through synthetic resolve events with per-service/
// interface keys and resolve IDs, tombstoned late-resolve rejection, ingress
// bounding, active-generation fencing, network-loss cancel, raw-TXT
// null-vs-empty provenance, dotted IPv6 tails, canonical dedup,
// match-before-cap paired candidates with deterministic order, and the
// service-name unescape. The adapter (LANBrowseAdapter) and the session
// opener are compiled with the Home closure; nothing browses on this machine.
//
// Build + run (from the repo root):
//   I=apps/mobile/modules/appshare-network/ios
//   swiftc -o /tmp/lan-browse-proof \
//     $I/RemoteIdentity.swift $I/PairedMacs.swift $I/DeviceIdentity.swift \
//     $I/AppShareNetworkPolicy.swift $I/EmbeddedPairLink.swift $I/PairingWire.swift \
//     $I/PairingProof.swift $I/PairingPAKE.swift $I/HomePathStatus.swift $I/NetworkEngine.swift \
//     $I/SessionDialer.swift $I/NetworkPairing.swift $I/LANDiscoverySeam.swift \
//     $I/LANRoute.swift $I/LANBrowseSeam.swift $I/LANBrowseAdapter.swift $I/LANKeepalive.swift \
//     $I/LANAuthenticatedSession.swift $I/LANPairLink.swift $I/HomeMirrorRoute.swift \
//     $I/LANPairing.swift $I/HomePairingStore.swift $I/LANBrowseProof/main.swift \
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
              entries: [LANTXTEntry]? = [LANTXTEntry(key: "r", value: tagA), LANTXTEntry(key: "p", value: "1")],
              map: [String: String] = [:],
              name: String = "Studio", type: String = "_appshare._tcp", domain: String = "local.",
              ifaceName: String = "en0", kind: String = "wifi", resolveId: Int64 = 0) -> LANResolvedEndpoint {
    LANResolvedEndpoint(serviceName: name, serviceType: type, domain: domain,
                        hostLiteral: host, port: port,
                        iface: iface(ifaceName, kind),
                        txtEntries: entries, txtMap: map, resolveId: resolveId)
}
func resolved(name: String = "Studio", host: String = "192.168.1.20",
              ifaceName: String = "en0", resolveId: Int64 = 1) -> LANResolvedEndpoint {
    endpoint(host: host, name: name, ifaceName: ifaceName, resolveId: resolveId)
}

// Valid endpoint normalizes.
let hit = LANBrowseSeam.normalizeEndpoint(endpoint())
check("valid-endpoint-normalizes", hit?.hostHint == "192.168.1.20" && hit?.door == .pairingRequired && hit?.tag == tagA)

// Observed service/domain are checked verbatim.
check("observed-service-rejected", LANBrowseSeam.normalizeEndpoint(endpoint(type: "_sill._tcp")) == nil)
check("observed-domain-rejected", LANBrowseSeam.normalizeEndpoint(endpoint(domain: "example.com.")) == nil)
check("bad-port-rejected", LANBrowseSeam.normalizeEndpoint(endpoint(port: 0)) == nil)

// Raw entries win over the lossy Map.
let rawWins = LANBrowseSeam.normalizeEndpoint(endpoint(
    entries: [LANTXTEntry(key: "r", value: tagA), LANTXTEntry(key: "p", value: "1")],
    map: ["r": tagA, "p": "0"]))
check("raw-entries-win-over-lossy-map", rawWins?.door == .pairingRequired)

// Unavailable raw (nil) falls back to the Map.
check("unavailable-raw-falls-back-to-map",
      LANBrowseSeam.normalizeEndpoint(endpoint(entries: nil, map: ["r": tagA, "p": "0"]))?.door == .open)

// Authoritative empty raw ignores a populated Map (plain door, never binds).
check("authoritative-empty-raw-ignores-map",
      LANBrowseSeam.normalizeEndpoint(endpoint(entries: [], map: ["r": tagA, "p": "1"])) == nil)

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

// Stray-colon IPv6 rejected; canonical form passes.
check("leading-colon-rejected", LANBrowseSeam.normalizeEndpoint(endpoint(host: ":fd00::5")) == nil)
check("triple-colon-rejected", LANBrowseSeam.normalizeEndpoint(endpoint(host: "fd00:::5")) == nil)
check("trailing-colon-rejected", LANBrowseSeam.normalizeEndpoint(endpoint(host: "fd00::5:")) == nil)
check("canonical-ula-passes", LANBrowseSeam.normalizeEndpoint(endpoint(host: "fd00::5"))?.hostHint == "fd00::5")

// Dotted IPv6 tails: swift inet_pton parity (valid embedded ULA passes).
check("dotted-ula-passes",
      LANBrowseSeam.normalizeEndpoint(endpoint(host: "fd00::192.0.2.1"))?.hostHint == "fd00::c000:201")
check("dotted-triple-colon-rejected",
      LANBrowseSeam.normalizeEndpoint(endpoint(host: "fd00:::192.0.2.1")) == nil)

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

// Address pick: IPv4 first, then IPv6, never names; NUL never wins.
check("pick-prefers-ipv4", LANBrowseSeam.pickNumericHost(["fd00::5", "192.168.1.20"]) == "192.168.1.20")
check("pick-ipv6", LANBrowseSeam.pickNumericHost(["fd00::5"]) == "fd00::5")
check("pick-rejects-name", LANBrowseSeam.pickNumericHost(["mac-mini.local"]) == nil)
check("pick-rejects-bracketed", LANBrowseSeam.pickNumericHost(["[fd00::5]"]) == nil)
check("pick-rejects-nul", LANBrowseSeam.pickNumericHost(["fd00::5\0", "192.168.1.20"]) == "192.168.1.20")

// Eligible pick skips VPN/public literals instead of masking a usable ULA.
let base = endpoint(host: "", port: 7455)
if let (winner, ehit) = LANBrowseSeam.normalizeFirst(["100.64.0.5", "fd00::5"], base: base, isOnLink: { $0.hostHint == "fd00::5" }) {
    check("eligible-pick-skips-vpn", ehit.hostHint == "fd00::5" && winner.hostLiteral == "fd00::5")
} else {
    check("eligible-pick-skips-vpn", false)
}
check("eligible-pick-all-vpn-nil", LANBrowseSeam.normalizeFirst(["100.64.0.5", "8.8.8.8"], base: base, isOnLink: { $0.hostHint == "fd00::5" }) == nil)

let good = "10.8.1.8", off = "10.8.2.8", local6 = "fd12:34::8"
let v4source = LANLinkSource(address: Data([10,8,1,2]), mask: Data([255,255,255,0]))
let v6source = LANLinkSource(address: Data([0xfd,0x12,0,0x34] + Array(repeating: 0, count: 11) + [2]),
                             mask: Data(repeating: 255, count: 8) + Data(repeating: 0, count: 8))
let linkSource = LANLinkSource(address: Data([0xfe,0x80] + Array(repeating: 0, count: 13) + [2]), mask: v6source.mask)
func syntheticReach(_ hit: LANBrowseHit) -> Bool {
    let bare = String(hit.hostHint.prefix { $0 != "%" })
    guard let (_, destination) = LANLinkSource.destination(bare, index: 7) else { return false }
    return [v4source, v6source, linkSource].contains { $0.reaches(destination) }
}
let picks: [([String], String?, Int)] = [
    ([off, local6], local6, 2), ([local6, off], local6, 2),
    ([local6, good], good, 2), ([good, local6], good, 2),
    ([good, off], good, 2), ([off, good], good, 2),
    ([good, "10.8.1.9", local6], good, 3), (["10.8.1.9",good], "10.8.1.9", 2),
    (["fe80::8", local6], local6, 2), ([off, "fe80::8"], "fe80::8%en0", 2),
    ([off, "fd12:35::8"], nil, 2), (["10.8.1.2", "fd12:34::2"], nil, 2),
    (["8.8.8.8", "100.64.0.1", "fd7a:115c:a1e0::1", "fe80::1%en9", "localhost"],nil,0),
    (["fd12:34::8%en0", "10.8.1.8%en0", "10.8.1.8\0"],nil,0), ([],nil,0)
]
for (i, row) in picks.enumerated() {
    var calls = 0
    let chosen = LANBrowseSeam.normalizeFirst(row.0, base: base) { hit in
        calls += 1
        return syntheticReach(hit)
    }
    check("onlink-selection-\(i)", calls == row.2 && chosen?.1.hostHint == row.1 &&
          chosen.map { LANBrowseSeam.normalizeEndpoint($0.0) == $0.1 } ?? (row.1 == nil))
}
let dst4 = Data([10,8,1,8])
check("source-width-self-zero-mask", !v6source.reaches(dst4) && !v4source.reaches(v4source.address)
      && !LANLinkSource(address: v4source.address, mask: Data(repeating: 0, count: 4)).reaches(dst4)
      && !LANLinkSource(address: v4source.address, mask: Data([255])).reaches(dst4))
let narrow = LANLinkSource(address: v4source.address, mask: Data([255,255,255,248]))
check("source-mask-not-fixed", !narrow.reaches(dst4) && narrow.reaches(Data([10,8,1,6])))

// Service-name unescape is display-only; matching keys on the raw name.
check("unescape-display", LANBrowseSeam.unescapeServiceName("Mac\\032Mini") == "Mac Mini" &&
      LANBrowseSeam.unescapeServiceName("Mac") == "Mac")
check("unescape-raw-name-normalizes",
      LANBrowseSeam.normalizeEndpoint(endpoint(name: "Mac\\032Mini"))?.serviceName == "Mac\\032Mini")

// TXT wire parser: length-prefixed, case + order + duplicates preserved.
let wire = Data([3, UInt8(ascii: "r"), UInt8(ascii: "="), UInt8(ascii: "x"),
                 1, UInt8(ascii: "p"),
                 3, UInt8(ascii: "r"), UInt8(ascii: "="), UInt8(ascii: "y")])
if let parsed = LANTxtWire.parse(wire) {
    check("txt-wire-order-and-dups", parsed == [LANTXTEntry(key: "r", value: "x"),
                                                LANTXTEntry(key: "p", value: ""),
                                                LANTXTEntry(key: "r", value: "y")])
} else {
    check("txt-wire-order-and-dups", false)
}
check("txt-wire-empty-record", LANTxtWire.parse(Data()) == [])
check("txt-wire-truncated-nil", LANTxtWire.parse(Data([5, UInt8(ascii: "a")])) == nil)

// Generation zero and stale generations reject; snapshots stay empty.
do {
    let session = LANBrowseSeam.BrowseSession()
    check("gen0-found-rejected", !session.onFound(generation: 0, endpoint: endpoint()))
    check("gen0-resolved-rejected", !session.onResolved(generation: 0, endpoint: resolved()))
    check("gen0-lost-rejected", !session.onLost(generation: 0, serviceName: "Studio", interfaceName: "en0"))
    check("gen0-snapshots-empty", session.snapshotHits().isEmpty && session.snapshotPairedCandidates(saved: [macA]).isEmpty)
    let g1 = session.start()
    check("stale-generation-ignored", !session.onFound(generation: g1 - 1, endpoint: endpoint(host: "192.168.1.99", name: "Stale")) &&
          !session.onLost(generation: g1 - 1, serviceName: "Studio", interfaceName: "en0"))
    check("session-found", session.onFound(generation: g1, endpoint: endpoint(host: "192.168.1.21", name: "Mac 1")) &&
          session.onFound(generation: g1, endpoint: endpoint(host: "192.168.1.22", name: "Mac 2")))
    check("session-resolved", session.onResolved(generation: g1, endpoint: resolved(name: "Mac 2", host: "192.168.1.22", resolveId: 1)))
    check("session-two-pending", session.pendingCount() == 2 && session.snapshotHits().count == 2)
}

// Per-interface keys: same name on Wi-Fi + wired are two rows; one loss
// keeps the survivor.
do {
    let session = LANBrowseSeam.BrowseSession()
    let g = session.start()
    check("per-interface-two-rows",
          session.onFound(generation: g, endpoint: endpoint(host: "192.168.1.21", name: "Mac", ifaceName: "en0", kind: "wifi")) &&
          session.onFound(generation: g, endpoint: endpoint(host: "192.168.1.21", name: "Mac", ifaceName: "eth0", kind: "wiredEthernet")))
    check("per-interface-pending-two", session.pendingCount() == 2)
    check("loss-keeps-survivor",
          session.onLost(generation: g, serviceName: "Mac", interfaceName: "en0") &&
          session.pendingCount() == 1 && session.snapshotHits().count == 1 &&
          session.snapshotHits().first?.interfaceName == "eth0")
}

// Lost-service tombstone: found -> lost -> delayed resolve is rejected;
// re-announce clears it and a newer resolve lands.
do {
    let session = LANBrowseSeam.BrowseSession()
    let g = session.start()
    check("tombstone-found", session.onFound(generation: g, endpoint: endpoint()))
    check("tombstone-lost", session.onLost(generation: g, serviceName: "Studio", interfaceName: "en0"))
    check("tombstone-pending-zero", session.pendingCount() == 0)
    check("late-resolve-rejected", !session.onResolved(generation: g, endpoint: resolved(resolveId: 7)))
    check("late-resolve-no-hit", session.snapshotHits().isEmpty)
    check("reannounce-clears", session.onFound(generation: g, endpoint: endpoint()))
    check("newer-resolve-lands", session.onResolved(generation: g, endpoint: resolved(resolveId: 8)) &&
          session.snapshotHits().count == 1)
}

// Resolve IDs must increase; zero/stale/duplicates reject.
do {
    let session = LANBrowseSeam.BrowseSession()
    let g = session.start()
    check("resolve-needs-id", session.onFound(generation: g, endpoint: endpoint()) &&
          !session.onResolved(generation: g, endpoint: resolved(resolveId: 0)))
    check("resolve-id-2-lands", session.onResolved(generation: g, endpoint: resolved(resolveId: 2)))
    check("stale-id-rejected", !session.onResolved(generation: g, endpoint: resolved(resolveId: 1)))
    check("dup-id-rejected", !session.onResolved(generation: g, endpoint: resolved(resolveId: 2)))
    check("newer-id-lands", session.onResolved(generation: g, endpoint: resolved(resolveId: 3)) &&
          session.snapshotHits().count == 1)
}

// Stop and network loss cancel all pending.
do {
    let session = LANBrowseSeam.BrowseSession()
    let g = session.start()
    check("close-setup", session.onFound(generation: g, endpoint: endpoint(name: "Mac 1")) &&
          session.onResolved(generation: g, endpoint: resolved(name: "Mac 1", resolveId: 1)))
    session.close()
    check("close-drops", session.closed && !session.onFound(generation: g, endpoint: endpoint(host: "192.168.1.97", name: "Late")) &&
          !session.onResolved(generation: g, endpoint: resolved(name: "Late", resolveId: 9)) &&
          session.snapshotHits().isEmpty && session.snapshotPairedCandidates(saved: [macA]).isEmpty)
    let g2 = session.restart()
    check("restart-found", session.onFound(generation: g2, endpoint: endpoint()))
    session.onNetworkLoss()
    check("network-loss-cancels", session.closed && !session.onFound(generation: g2, endpoint: endpoint(host: "192.168.1.96", name: "Later")) &&
          session.pendingCount() == 0)
}

// Ingress bound: oldest keys evicted first.
do {
    let session = LANBrowseSeam.BrowseSession(maxEndpoints: 1024)
    let g = session.start()
    for i in 1...(LANBrowseSeam.maxPending + 5) {
        _ = session.onFound(generation: g, endpoint: endpoint(host: "192.168.2.\(i % 250 + 1)", name: "Mac \(i)"))
    }
    check("ingress-bound", session.pendingCount() == LANBrowseSeam.maxPending)
}

// Paired candidates match before the cap, in insertion order: 16 junk tags
// first, then the valid Mac — the valid Mac survives.
do {
    let session = LANBrowseSeam.BrowseSession()
    let g = session.start()
    for i in 1...16 {
        let junk = endpoint(host: "192.168.1.\(i)",
                            entries: [LANTXTEntry(key: "r", value: "AAAAAAAAAAAAAAAA"), LANTXTEntry(key: "p", value: "1")],
                            name: "Junk \(i)", resolveId: Int64(i))
        _ = session.onFound(generation: g, endpoint: junk)
        check("junk-\(i)-lands", session.onResolved(generation: g, endpoint: junk))
    }
    check("valid-found", session.onFound(generation: g, endpoint: endpoint(host: "192.168.1.99", name: "Studio")))
    check("valid-lands", session.onResolved(generation: g, endpoint: resolved(name: "Studio", host: "192.168.1.99", resolveId: 17)))
    check("hits-cap-sixteen", session.snapshotHits().count == 16)
    let paired = session.snapshotPairedCandidates(saved: [macA])
    check("paired-match-before-cap", paired.count == 1 && paired.first?.macID == macA.macID &&
          paired.first?.hostHint == "192.168.1.99")
    check("paired-deterministic", session.snapshotPairedCandidates(saved: [macA]) == paired)
}

// Paired cap at sixteen after match; renames share one slot.
do {
    let capped = LANBrowseSeam.BrowseSession()
    let gc = capped.start()
    for i in 1...20 {
        _ = capped.onFound(generation: gc, endpoint: endpoint(host: "192.168.1.\(i)", name: "Mac \(i)"))
        _ = capped.onResolved(generation: gc, endpoint: resolved(name: "Mac \(i)", host: "192.168.1.\(i)", resolveId: Int64(i)))
    }
    check("paired-cap-sixteen", capped.snapshotPairedCandidates(saved: [macA]).count == 16)
    let renames = LANBrowseSeam.BrowseSession()
    let gr = renames.start()
    _ = renames.onFound(generation: gr, endpoint: endpoint(host: "192.168.1.9", name: "Mac"))
    _ = renames.onResolved(generation: gr, endpoint: resolved(name: "Mac", host: "192.168.1.9", resolveId: 1))
    _ = renames.onFound(generation: gr, endpoint: endpoint(host: "192.168.1.9", name: "Mac (2)"))
    _ = renames.onResolved(generation: gr, endpoint: resolved(name: "Mac (2)", host: "192.168.1.9", resolveId: 2))
    check("rename-no-extra-slot", renames.snapshotPairedCandidates(saved: [macA]).count == 1)
}

// Paired candidates need exactly one usable saved record.
do {
    let session = LANBrowseSeam.BrowseSession()
    let g = session.start()
    _ = session.onFound(generation: g, endpoint: endpoint())
    _ = session.onResolved(generation: g, endpoint: resolved(resolveId: 1))
    check("paired-one-record", session.snapshotPairedCandidates(saved: [macA]).count == 1)
    check("paired-empty-records", session.snapshotPairedCandidates(saved: []).isEmpty)
    let macA2 = PairedMac(peer: "node-a2", macID: macA.macID, fingerprint: macA.fingerprint,
                           recognitionKey: macA.recognitionKey, name: "Studio 2")
    check("paired-ambiguous-records", session.snapshotPairedCandidates(saved: [macA, macA2]).isEmpty)
}

// R3: platform service-type presentation is normalized (case/dots),
// but the observed string stays on the row.
check("service-type-presentation-normalized",
      LANBrowseSeam.isOurServiceType("_appshare._tcp") &&
      LANBrowseSeam.isOurServiceType("_APPSHARE._TCP") &&
      LANBrowseSeam.isOurServiceType("_appshare._tcp.") &&
      LANBrowseSeam.isOurServiceType("._appshare._tcp.") &&
      !LANBrowseSeam.isOurServiceType("_sill._tcp") &&
      !LANBrowseSeam.isOurServiceType("") &&
      !LANBrowseSeam.isOurServiceType("_appshare._tcp\0"))
check("service-type-presentation-endpoint",
      LANBrowseSeam.normalizeEndpoint(endpoint(type: "_appshare._tcp."))?.hostHint == "192.168.1.20")

// R3: repeated deliveries for one registration update the row in place
// (API-34 multi-update analog: fresh stamp per delivery, same key).
do {
    let session = LANBrowseSeam.BrowseSession()
    let g = session.start()
    check("update-setup", session.onFound(generation: g, endpoint: endpoint(host: "192.168.1.20", name: "Mac")) &&
          session.onResolved(generation: g, endpoint: resolved(name: "Mac", host: "192.168.1.20", resolveId: 1)))
    check("update-replaces-in-place",
          session.onResolved(generation: g, endpoint: resolved(name: "Mac", host: "192.168.1.21", resolveId: 2)) &&
          session.pendingCount() == 1 &&
          session.snapshotHits().first?.hostHint == "192.168.1.21")
    check("update-flows-to-paired",
          session.snapshotPairedCandidates(saved: [macA]).first?.hostHint == "192.168.1.21")
}

// R3: candidates carry the observed OS index; the owner rechecks it.
do {
    let session = LANBrowseSeam.BrowseSession()
    let g = session.start()
    _ = session.onFound(generation: g, endpoint: endpoint(host: "192.168.1.20", name: "Mac"))
    _ = session.onResolved(generation: g, endpoint: resolved(name: "Mac", host: "192.168.1.20", resolveId: 1))
    let pairedNone = session.snapshotPairedCandidates(saved: [macA]).first
    check("candidate-index-absent-by-default", pairedNone?.interfaceIndex == nil)
    var indexed = pairedNone!
    indexed.interfaceIndex = 7
    check("owner-index-match", LANBrowseSeam.ownerMatches(candidate: indexed, tag: tagA, saved: macA, interfaceName: "en0", interfaceIndex: 7))
    check("owner-index-mismatch", !LANBrowseSeam.ownerMatches(candidate: indexed, tag: tagA, saved: macA, interfaceName: "en0", interfaceIndex: 8))
    check("owner-index-absent-ok", LANBrowseSeam.ownerMatches(candidate: pairedNone!, tag: tagA, saved: macA, interfaceName: "en0", interfaceIndex: nil))
}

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

// R3: transport-kind truth table is unit-testable off device.
check("interface-kind-truth-table",
      LANBrowseSeam.interfaceKindOf(wifi: true, ethernet: false, vpn: false, cellular: false, notVPN: true) == "wifi" &&
      LANBrowseSeam.interfaceKindOf(wifi: false, ethernet: true, vpn: false, cellular: false, notVPN: true) == "wiredEthernet" &&
      LANBrowseSeam.interfaceKindOf(wifi: true, ethernet: true, vpn: false, cellular: false, notVPN: true) == nil &&
      LANBrowseSeam.interfaceKindOf(wifi: false, ethernet: false, vpn: false, cellular: false, notVPN: true) == nil &&
      LANBrowseSeam.interfaceKindOf(wifi: true, ethernet: false, vpn: true, cellular: false, notVPN: true) == nil &&
      LANBrowseSeam.interfaceKindOf(wifi: true, ethernet: false, vpn: false, cellular: true, notVPN: true) == nil &&
      LANBrowseSeam.interfaceKindOf(wifi: true, ethernet: false, vpn: false, cellular: false, notVPN: false) == nil)

// Pairing interface policy (828): wired is refused for enrollment on a device
// build and accepted on a Simulator build (the Simulator has no Wi-Fi radio;
// its host reaches the Mac over wired Ethernet).
check("pairing-wifi-accepted",
      LANRoute.isPairingInterface(.wifi, simulator: false) && LANRoute.isPairingInterface(.wifi, simulator: true))
check("pairing-wired-device-refused", !LANRoute.isPairingInterface(.wiredEthernet, simulator: false))
check("pairing-wired-simulator-accepted", LANRoute.isPairingInterface(.wiredEthernet, simulator: true))

// Enrollment path policy (828): the Mac Studio host is wired (en0) with Wi-Fi
// off. The Simulator's host path satisfies enrollment; a physical device keeps
// its Wi-Fi-only monitor and rejects wired as "no-wifi".
check("pairing-path-wired-simulator-satisfied",
      LANRoute.isPairingPath(satisfied: true, usesWifi: false, usesWiredEthernet: true, simulator: true))
check("pairing-path-wired-device-no-wifi",
      !LANRoute.isPairingPath(satisfied: true, usesWifi: false, usesWiredEthernet: true, simulator: false))
check("pairing-path-wifi-accepted-both",
      LANRoute.isPairingPath(satisfied: true, usesWifi: true, usesWiredEthernet: false, simulator: false) &&
      LANRoute.isPairingPath(satisfied: true, usesWifi: true, usesWiredEthernet: false, simulator: true))
check("pairing-path-unsatisfied-rejected",
      !LANRoute.isPairingPath(satisfied: false, usesWifi: true, usesWiredEthernet: true, simulator: true) &&
      !LANRoute.isPairingPath(satisfied: false, usesWifi: true, usesWiredEthernet: true, simulator: false))
check("pairing-path-other-interface-rejected",
      !LANRoute.isPairingPath(satisfied: true, usesWifi: false, usesWiredEthernet: false, simulator: true))
check("pairing-path-default-follows-build",
      LANRoute.isPairingPath(satisfied: true, usesWifi: false, usesWiredEthernet: true) == LANRoute.isSimulator)

// Source audit: every pairing/session gate routes through the one helper, so
// a device build stays exactly Wi-Fi-only.
let moduleRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
func moduleSource(_ name: String) -> String {
    (try? String(contentsOf: moduleRoot.appendingPathComponent(name), encoding: .utf8)) ?? ""
}
let adapterSource = moduleSource("LANBrowseAdapter.swift")
check("adapter-gates-use-helper",
      ["LANRoute.isPairingInterface($0.interface.type)",
       "LANRoute.isPairingInterface(row.interface.type)",
       "LANRoute.isPairingInterface(resolved.interface.type)",
       "LANRoute.makePairingMonitor()",
       "LANRoute.isPairingPath(path)"].allSatisfy { adapterSource.contains($0) })
check("exchange-pairing-uses-helper",
      moduleSource("HomeExchange.swift").contains("LANRoute.isPairingInterface(lease.interface.type)"))
let sessionSource = moduleSource("LANAuthenticatedSession.swift")
check("session-gates-use-helper",
      ["LANRoute.isPairingInterface(lease.observation.interface.type)",
       "LANRoute.isPairingInterface(lease.interface.type)",
       "LANRoute.isPairingInterface(route.interface.type)"].allSatisfy { sessionSource.contains($0) })

// R3: owner predicate binds the exact saved identity on the observed interface.
do {
    let paired = LANDiscoverySeam.select(
        advertisements: [advert(host: "192.168.1.20")], saved: [macA]).first!
    check("owner-matches-exact", LANBrowseSeam.ownerMatches(candidate: paired, tag: tagA, saved: macA, interfaceName: "en0"))
    check("owner-rejects-interface", !LANBrowseSeam.ownerMatches(candidate: paired, tag: tagA, saved: macA, interfaceName: "eth0"))
    let forged = PairedMac(peer: macA.peer, macID: "AAAAAAAAAAAAAAAA", fingerprint: macA.fingerprint,
                            recognitionKey: macA.recognitionKey, name: macA.name)
    check("owner-rejects-forged", !LANBrowseSeam.ownerMatches(candidate: paired, tag: tagA, saved: forged, interfaceName: "en0"))
    var badTag = tagA
    badTag = String(badTag.dropLast()) + (badTag.hasSuffix("A") ? "B" : "A")
    check("owner-rejects-tampered-tag", !LANBrowseSeam.ownerMatches(candidate: paired, tag: badTag, saved: macA, interfaceName: "en0"))
    check("owner-rejects-blank-tag", !LANBrowseSeam.ownerMatches(candidate: paired, tag: "", saved: macA, interfaceName: "en0"))
    var plain = paired
    plain.door = .plain
    check("owner-rejects-plain", !LANBrowseSeam.ownerMatches(candidate: plain, tag: tagA, saved: macA, interfaceName: "en0"))
}

// R3: present-but-rejected raw TXT never falls back to the lossy Map.
do {
    let ambiguousRaw = endpoint(entries: [LANTXTEntry(key: "r", value: tagA), LANTXTEntry(key: "R", value: tagA),
                                          LANTXTEntry(key: "p", value: "1")],
                               map: ["r": tagA, "p": "1"])
    // Per-key occurrence counting is independent: the unambiguous p still
    // reads pairing-required, but the ambiguous r kills the tag and the row.
    check("raw-p-door-independent", LANBrowseSeam.door(for: ambiguousRaw) == .pairingRequired)
    check("raw-rejection-no-tag-fallback", LANBrowseSeam.tag(for: ambiguousRaw) == nil)
    check("raw-rejection-no-normalize-fallback", LANBrowseSeam.normalizeEndpoint(ambiguousRaw) == nil)
    let ambiguousP = endpoint(entries: [LANTXTEntry(key: "r", value: tagA), LANTXTEntry(key: "p", value: "1"),
                                        LANTXTEntry(key: "P", value: "1")],
                              map: ["r": tagA, "p": "1"])
    check("raw-p-rejection-no-fallback", LANBrowseSeam.normalizeEndpoint(ambiguousP) == nil)
}

// R3: resolve requires a tracked row (found first).
do {
    let session = LANBrowseSeam.BrowseSession()
    let g = session.start()
    check("resolve-requires-tracked-row", !session.onResolved(generation: g, endpoint: resolved(resolveId: 1)) &&
          session.snapshotHits().isEmpty &&
          !session.isTracked(serviceName: "Studio", interfaceName: "en0"))
    check("found-tracks-row", session.onFound(generation: g, endpoint: endpoint()) &&
          session.isTracked(serviceName: "Studio", interfaceName: "en0"))
}

// R3: eviction clears resolve state (old IDs become valid again after re-add).
do {
    let session = LANBrowseSeam.BrowseSession(maxEndpoints: 1024)
    let g = session.start()
    check("evict-setup", session.onFound(generation: g, endpoint: endpoint(host: "192.168.1.101", name: "Mac 1")) &&
          session.onResolved(generation: g, endpoint: resolved(name: "Mac 1", host: "192.168.1.101", resolveId: 5)))
    for i in 2...(LANBrowseSeam.maxPending + 1) {
        _ = session.onFound(generation: g, endpoint: endpoint(host: "192.168.2.\(i % 250 + 1)", name: "Mac \(i)"))
    }
    check("evicted-not-tracked", !session.isTracked(serviceName: "Mac 1", interfaceName: "en0"))
    check("evicted-clock-cleared",
          session.onFound(generation: g, endpoint: endpoint(host: "192.168.1.101", name: "Mac 1")) &&
          session.onResolved(generation: g, endpoint: resolved(name: "Mac 1", host: "192.168.1.101", resolveId: 1)))
}

// R3: tombstones are capped oldest-first (bounded retained state).
do {
    let session = LANBrowseSeam.BrowseSession()
    let g = session.start()
    for i in 1...(LANBrowseSeam.maxTombstones + 5) {
        _ = session.onLost(generation: g, serviceName: "Gone \(i)", interfaceName: "en0")
    }
    // The oldest tombstone was evicted: found + resolve lands.
    check("tombstone-cap-evicts-oldest",
          session.onFound(generation: g, endpoint: endpoint(host: "192.168.1.50", name: "Gone 1")) &&
          session.onResolved(generation: g, endpoint: resolved(name: "Gone 1", host: "192.168.1.50", resolveId: 1)))
    // A retained recent tombstone still fences a late resolve.
    check("tombstone-cap-keeps-recent",
          !session.onResolved(generation: g, endpoint: resolved(name: "Gone \(LANBrowseSeam.maxTombstones + 5)", host: "192.168.1.51", resolveId: 2)))
}

// R3: paired candidates under ingress saturation (deterministic first-16).
do {
    let session = LANBrowseSeam.BrowseSession()
    let g = session.start()
    for i in 1...LANBrowseSeam.maxPending {
        _ = session.onFound(generation: g, endpoint: endpoint(host: "10.0.0.\(i % 250 + 1)", name: "Mac \(i)"))
        _ = session.onResolved(generation: g, endpoint: resolved(name: "Mac \(i)", host: "10.0.0.\(i % 250 + 1)", resolveId: Int64(i)))
    }
    let first = session.snapshotPairedCandidates(saved: [macA])
    check("saturation-paired-cap", first.count == 16 && first.first?.serviceName == "Mac 1" && first.last?.serviceName == "Mac 16")
    check("saturation-deterministic", session.snapshotPairedCandidates(saved: [macA]) == first)
}

// R3: an old resolve cannot win after re-announce (clock persists across loss).
do {
    let session = LANBrowseSeam.BrowseSession()
    let g = session.start()
    check("reannounce-setup", session.onFound(generation: g, endpoint: endpoint()) &&
          session.onResolved(generation: g, endpoint: resolved(resolveId: 4)) &&
          session.onLost(generation: g, serviceName: "Studio", interfaceName: "en0") &&
          session.onFound(generation: g, endpoint: endpoint()))
    check("old-resolve-rejected", !session.onResolved(generation: g, endpoint: resolved(resolveId: 4)))
    check("newer-resolve-lands", session.onResolved(generation: g, endpoint: resolved(resolveId: 5)))
}

// R3: TXT wire parse preserves occurrence through invalid UTF-8 (never drops
// a duplicate reserved key), and still truncates to nil on short reads.
do {
    let dupInvalid = Data([3, 0x72, 0x3D, 0x78, 3, 0x72, 0x3D, 0xFF])
    if let parsed = LANTxtWire.parse(dupInvalid) {
        check("txt-wire-invalid-utf8-keeps-occurrence",
              parsed.count == 2 && parsed[0].key == "r" && parsed[1].key == "r")
    } else {
        check("txt-wire-invalid-utf8-keeps-occurrence", false)
    }
}

// The replacement cannot use a held cancellation's slot, and stale
// completion cannot take delivery ownership away from the replacement.
do {
    let admission = LANResolveAdmission()
    for i in 1...9 { admission.enqueue("row \(i)") }
    let initial = (1...8).compactMap { _ in admission.next(generation: 1) }
    let first = initial[0]
    admission.cancel(first.key)
    admission.enqueue(first.key)
    check("held-resolve-still-uses-slot", first.isCancelled && admission.next(generation: 1) == nil)
    check("cancelled-resolve-cannot-deliver", !admission.finish(first))
    let ninth = admission.next(generation: 1)
    check("failure-releases-slot-to-next-row", ninth?.key == "row 9")
    admission.retire()
    admission.enqueue("row 9")
    for op in initial.dropFirst() { _ = admission.finish(op) }
    let replacement = admission.next(generation: 2)
    check("retired-resolve-cannot-remove-replacement",
          ninth.map { !admission.finish($0) } == true && replacement.map { admission.finish($0) } == true)
}

do {
    let old = LANRouteLifetime()
    let replacement = LANRouteLifetime()
    let closed = AtomicRouteCloseCount()
    let unregister = old.observe { closed.increment(10) }
    unregister?()
    _ = old.observe { closed.increment(1) }
    _ = replacement.observe { closed.increment(100) }
    old.revoke()
    old.revoke()
    check("revoke-only-closes-attached-owner-once",
          closed.value == 1 && !old.isCurrent && replacement.isCurrent && old.observe {} == nil)
}

final class AtomicRouteCloseCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment(_ amount: Int) { lock.withLock { count += amount } }
}

// Identical bytes on reinsert do not revive the removed authorization.
do {
    let publication = PairedMacs.Publication()
    let closed = AtomicRouteCloseCount()
    publication.publish([macA], text: "present")
    let first = publication.capture { "present" }.first!
    _ = first.observeRevocation { closed.increment(1) }
    publication.publish([], text: "absent")
    publication.publish([macA], text: "present")
    check("saved-withdrawal-closes-old-owner-before-identical-reinsert", closed.value == 1 && !first.isCurrent)
    check("saved-owner-waits-for-persisted-bytes", publication.capture { "absent" }.isEmpty)
    let replacement = publication.capture { "present" }.first!
    check("identical-saved-row-has-new-authorization", replacement !== first && replacement.isCurrent)
    check("absent-backing-value-invalidates-current-authorization",
          publication.capture { nil }.isEmpty && !replacement.isCurrent)
}

// A reset must join abort submission even when a capture already claimed it.
do {
    let publication = PairedMacs.Publication()
    publication.publish([macA], text: "present")
    let first = publication.capture { "present" }.first!
    let abortEntered = DispatchSemaphore(value: 0)
    let releaseAbort = DispatchSemaphore(value: 0)
    let resetStarted = DispatchSemaphore(value: 0)
    let resetDone = DispatchSemaphore(value: 0)
    let captureDone = DispatchSemaphore(value: 0)
    let closed = AtomicRouteCloseCount()
    _ = first.observeRevocation {
        abortEntered.signal()
        _ = releaseAbort.wait(timeout: .now() + .seconds(5))
        closed.increment(1)
    }
    DispatchQueue.global().async {
        _ = publication.capture { nil }
        captureDone.signal()
    }
    let claimed = abortEntered.wait(timeout: .now() + .seconds(3)) == .success
    DispatchQueue.global().async {
        resetStarted.signal()
        publication.publish([], text: "reset")
        resetDone.signal()
    }
    let started = resetStarted.wait(timeout: .now() + .seconds(3)) == .success
    let waiting = resetDone.wait(timeout: .now() + .milliseconds(50)) == .timedOut
    check("reset-joins-capture-owned-abort-submission", claimed && started && waiting && !first.isCurrent)
    releaseAbort.signal()
    let completed = !waiting || resetDone.wait(timeout: .now() + .seconds(3)) == .success
    let captured = captureDone.wait(timeout: .now() + .seconds(3)) == .success
    publication.publish([macA], text: "present")
    let replacement = publication.capture { "present" }.first
    check("capture-retirement-settles-once-and-reinsert-survives",
          completed && captured && closed.value == 1 && replacement !== first && replacement?.isCurrent == true)
}

// A closer that reenters publication on its capture thread cannot join itself.
do {
    let publication = PairedMacs.Publication()
    publication.publish([macA], text: "present")
    let first = publication.capture { "present" }.first!
    let done = DispatchSemaphore(value: 0)
    _ = first.observeRevocation { publication.publish([], text: "reset") }
    DispatchQueue.global().async {
        _ = publication.capture { nil }
        done.signal()
    }
    check("capture-closer-does-not-wait-on-itself",
          done.wait(timeout: .now() + .seconds(3)) == .success && !first.isCurrent)
}

if failures == 0 {
    print("LAN browse proof: all checks passed")
} else {
    print("LAN browse proof: \(failures) failure(s)")
    exit(1)
}
