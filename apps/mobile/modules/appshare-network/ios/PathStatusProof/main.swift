import Foundation

// Offline proof for the Home Mirror path projection.
//
// Build + run (from the repo root):
//   swiftc -o /tmp/path-proof \
//     apps/mobile/modules/appshare-network/ios/HomePathStatus.swift \
//     apps/mobile/modules/appshare-network/ios/PathStatusProof/main.swift \
//   && /tmp/path-proof

var failures = 0
func check(_ name: String, _ condition: @autoclosure () -> Bool, _ detail: String = "") {
    if condition() {
        print("PASS \(name)")
    } else {
        failures += 1
        print("FAIL \(name) \(detail)")
    }
}

HomePathStatus.resetForProof()
check("no-record-is-unknown", HomePathStatus.payload(currentGeneration: 1) == nil)

let local = HomePathObservation(
    kind: .local, interface: "wifi", localAddress: "192.168.1.5",
    peerAddress: "192.168.1.20", generation: 7)
let token = HomePathStatus.begin(local)
let current = HomePathStatus.payload(currentGeneration: 7)
check("local-kind", current?["kind"] as? String == "local")
check("local-interface", current?["interface"] as? String == "wifi")
check("local-address", current?["localAddress"] as? String == "192.168.1.5")
check("local-peer", current?["peerAddress"] as? String == "192.168.1.20")
check("local-fresh", current?["stale"] as? Bool == false)

// A retired generation owns no record anymore: the previous attempt is
// dropped whole and Settings reads Unknown, never its kind or interface.
let retired = HomePathStatus.payload(currentGeneration: 8)
check("retired-generation-is-unknown", retired == nil)

// A second attempt replaces the first whole: Settings reads the new record,
// and none of the previous addresses or sample survives into it.
let first = HomePathStatus.begin(HomePathObservation(
    kind: .local, interface: "wifi", localAddress: "192.168.1.5",
    peerAddress: "192.168.1.20", generation: 9))
HomePathStatus.noteSample(token: first, rttMs: 24, transport: "tcp", sampledAtNanos: 1_000_000_000)
let second = HomePathStatus.begin(HomePathObservation(
    kind: .overlay, interface: "cellular", localAddress: "10.0.0.9",
    peerAddress: "10.0.0.10", generation: 9))
let replaced = HomePathStatus.payload(currentGeneration: 9)
check("replacement-reads-new-kind", replaced?["kind"] as? String == "overlay")
check("replacement-reads-new-interface", replaced?["interface"] as? String == "cellular")
check("replacement-drops-old-addresses", replaced?["localAddress"] == nil && replaced?["peerAddress"] == nil)
check("replacement-drops-old-sample", replaced?["rttMs"] == nil && replaced?["sampleAgeMs"] == nil && replaced?["transport"] == nil)
check("replacement-fresh", replaced?["stale"] as? Bool == false)
// The retired attempt's generation reads Unknown too: nothing of the first
// attempt is visible under any generation once replaced.
check("replaced-old-generation-unknown", HomePathStatus.payload(currentGeneration: 7) == nil)

// A late close or sample from a retired token can neither clear nor feed
// the new record; the new owner's own sample still lands.
HomePathStatus.clear(first)
check("old-token-cannot-clear-new", HomePathStatus.payload(currentGeneration: 9) != nil)
HomePathStatus.noteSample(token: first, rttMs: 99, transport: "tcp", sampledAtNanos: 2_000_000_000)
check("old-token-cannot-feed-new",
      HomePathStatus.payload(currentGeneration: 9, nowNanos: 3_000_000_000)?["rttMs"] == nil)
HomePathStatus.noteSample(token: second, rttMs: 31, transport: "udp", sampledAtNanos: 2_500_000_000)
let fed = HomePathStatus.payload(currentGeneration: 9, nowNanos: 3_000_000_000)
check("owner-sample-feeds-new", fed?["rttMs"] as? Int == 31 && fed?["transport"] as? String == "udp")
HomePathStatus.clear(second)
check("owner-clears", HomePathStatus.payload(currentGeneration: 9) == nil)

// Address formatting is numeric only.
check("ipv4-format", HomePathAddress.format(Data([192, 168, 1, 20])) == "192.168.1.20")
check("ipv6-format", HomePathAddress.format(Data(repeating: 0, count: 15) + Data([1])) == "::1")
check("bad-length", HomePathAddress.format(Data([1, 2, 3])) == nil)

// Address text is held to the JS bound: a dotted quad with no leading zero,
// hex groups with at most one `::`, and no zone or embedded IPv4 shorthand.
// Forms the old inet_pton check took (leading-zero octets, `::ffff:1.2.3.4`)
// are refused like the JS projection refuses them.
check("address-ipv4", EnginePathFacts.numericAddress("192.168.1.20") == "192.168.1.20")
check("address-ipv4-zero-octet", EnginePathFacts.numericAddress("0.0.0.0") == "0.0.0.0")
check("address-ipv4-leading-zero", EnginePathFacts.numericAddress("01.2.3.4") == nil)
check("address-ipv4-octet-over", EnginePathFacts.numericAddress("256.1.1.1") == nil)
check("address-ipv6", EnginePathFacts.numericAddress("fd00::1") == "fd00::1")
check("address-ipv6-any", EnginePathFacts.numericAddress("::") == "::")
check("address-ipv6-full", EnginePathFacts.numericAddress("1:2:3:4:5:6:7:8") != nil)
check("address-ipv6-too-many", EnginePathFacts.numericAddress("1:2:3:4:5:6:7:8:9") == nil)
check("address-ipv6-double-compression", EnginePathFacts.numericAddress("1::2::3") == nil)
check("address-ipv6-embedded-ipv4", EnginePathFacts.numericAddress("::ffff:192.168.0.1") == nil)
check("address-ipv6-zone", EnginePathFacts.numericAddress("fe80::1%en0") == nil)
check("address-name", EnginePathFacts.numericAddress("mac.local") == nil)
check("endpoint-ipv4-port", EnginePathFacts.numericEndpoint("100.64.0.9:41641") == "100.64.0.9:41641")
check("endpoint-ipv6-bracketed", EnginePathFacts.numericEndpoint("[fd00::1]:41641") == "[fd00::1]:41641")
check("endpoint-ipv6-bare", EnginePathFacts.numericEndpoint("2001:db8::1:2") == "2001:db8::1:2")
check("endpoint-embedded-ipv4", EnginePathFacts.numericEndpoint("[::ffff:192.168.0.1]:80") == nil)
check("endpoint-leading-zero-host", EnginePathFacts.numericEndpoint("01.2.3.4:80") == nil)
check("endpoint-port-zero", EnginePathFacts.numericEndpoint("100.64.0.9:0") == nil)
check("endpoint-port-over", EnginePathFacts.numericEndpoint("100.64.0.9:65536") == nil)
check("endpoint-host-needs-dot", EnginePathFacts.numericEndpoint("100:41641") == nil)
check("region", EnginePathFacts.region("fra") == "fra")
check("region-trailing-newline", EnginePathFacts.region("fra\n") == nil)

// The description stays redacted even through string interpolation.
let redacted = "\(local)"
check("description-redacts", !redacted.contains("192.168.1.5") && redacted.contains("present"))

// Interface names are bounded to the observed LAN kinds.
check("lan-wifi", HomePathObservation.interfaceKind("wifi") == "wifi")
check("lan-wired", HomePathObservation.interfaceKind("wiredEthernet") == "ethernet")
check("lan-ethernet", HomePathObservation.interfaceKind("ethernet") == "ethernet")
check("lan-other", HomePathObservation.interfaceKind("cellular") == "unknown")

// A measured sample is projected with its age; the age never regresses.
HomePathStatus.resetForProof()
let sampleToken = HomePathStatus.begin(HomePathObservation(
    kind: .local, interface: "wifi", localAddress: "192.168.1.5",
    peerAddress: "192.168.1.20", generation: 11))
HomePathStatus.noteSample(token: sampleToken, rttMs: 24, transport: "tcp", sampledAtNanos: 1_000_000_000)
let measured = HomePathStatus.payload(currentGeneration: 11, nowNanos: 1_800_000_000)
check("sample-rtt", measured?["rttMs"] as? Int == 24)
check("sample-age", measured?["sampleAgeMs"] as? UInt64 == 800)
check("sample-transport", measured?["transport"] as? String == "tcp")
check("sample-age-monotonic",
      HomePathStatus.payload(currentGeneration: 11, nowNanos: 1_500_000_000)?["sampleAgeMs"] as? UInt64 == 800)
let retiredSample = HomePathStatus.payload(currentGeneration: 12, nowNanos: 2_000_000_000)
check("retired-sample-is-unknown", retiredSample == nil)

// A late sample from an old route, or an older timestamp, never wins.
HomePathStatus.resetForProof()
let oldRoute = HomePathStatus.begin(HomePathObservation(
    kind: .overlay, interface: "unknown", localAddress: nil, peerAddress: nil, generation: 13))
let newRoute = HomePathStatus.begin(HomePathObservation(
    kind: .overlay, interface: "unknown", localAddress: nil, peerAddress: nil, generation: 14))
HomePathStatus.noteSample(token: oldRoute, rttMs: 99, transport: "tcp", sampledAtNanos: 2_000_000_000)
check("old-route-sample-dropped",
      HomePathStatus.payload(currentGeneration: 14, nowNanos: 3_000_000_000)?["rttMs"] == nil)
HomePathStatus.noteSample(token: newRoute, rttMs: 10, transport: "udp", sampledAtNanos: 2_000_000_000)
HomePathStatus.noteSample(token: newRoute, rttMs: 99, transport: "tcp", sampledAtNanos: 1_000_000_000)
let kept = HomePathStatus.payload(currentGeneration: 14, nowNanos: 3_000_000_000)
check("regressed-sample-dropped", kept?["rttMs"] as? Int == 10 && kept?["transport"] as? String == "udp")
// A genuinely newer measurement restarts the age instead of inheriting it.
HomePathStatus.noteSample(token: newRoute, rttMs: 8, transport: nil, sampledAtNanos: 2_500_000_000)
check("new-sample-restarts-age",
      HomePathStatus.payload(currentGeneration: 14, nowNanos: 3_000_000_000)?["sampleAgeMs"] as? UInt64 == 500)
check("unnamed-transport-absent",
      HomePathStatus.payload(currentGeneration: 14, nowNanos: 3_000_000_000)?["transport"] == nil)
HomePathStatus.noteSample(token: newRoute, rttMs: -1, transport: "tcp", sampledAtNanos: 4_000_000_000)
check("malformed-measurement-dropped",
      HomePathStatus.payload(currentGeneration: 14, nowNanos: 5_000_000_000)?["rttMs"] as? Int == 8)

// A sample timestamped after the read clock is age 0, never a wrapped huge
// value, and the age recovers once the clock passes the sample.
HomePathStatus.resetForProof()
let futureToken = HomePathStatus.begin(HomePathObservation(
    kind: .local, interface: "wifi", localAddress: nil, peerAddress: nil, generation: 21))
HomePathStatus.noteSample(token: futureToken, rttMs: 12, transport: "tcp", sampledAtNanos: 5_000_000_000)
check("future-sample-age-zero",
      HomePathStatus.payload(currentGeneration: 21, nowNanos: 1_000_000_000)?["sampleAgeMs"] as? UInt64 == 0)
check("future-sample-age-recovers",
      HomePathStatus.payload(currentGeneration: 21, nowNanos: 6_000_000_000)?["sampleAgeMs"] as? UInt64 == 1_000)
HomePathStatus.resetForProof()

// An engine reply belongs to the exact record it was read for, and that is
// re-checked in the same lock that projects the record. A same-generation
// replacement between the read and the projection must never lend the earlier
// Mac's endpoint, relay or tailnet address to the new record, overlay or LAN.
// Every step here is deterministic: the replacement is made by hand between
// the capture and the projection, exactly where another thread could.
let peerA = "peer-a"
let ownerToken = HomePathStatus.begin(HomePathObservation(
    kind: .overlay, interface: "unknown", localAddress: nil, peerAddress: nil,
    generation: 31, peer: peerA))
let ownerA = HomePathStatus.enginePeer()
check("engine-owner-captured",
      ownerA?.token == ownerToken && ownerA?.generation == 31 && ownerA?.peer == peerA)

let directReply: [String: Any] = [
    "ok": true,
    "interface": ["tailscaleIPs": ["100.64.0.2"]],
    "peerStatus": ["id": peerA, "path": "direct", "endpoint": "100.64.0.9:41641"],
]
if let ownerA {
    let reportA = EnginePathReport(status: directReply, owner: ownerA)
    let kept = HomePathStatus.payload(currentGeneration: 31, engine: reportA)
    check("engine-facts-attach-to-owner",
          kept?["via"] as? String == "direct"
            && kept?["peerEndpoint"] as? String == "100.64.0.9:41641"
            && kept?["tailnetAddress"] as? String == "100.64.0.2")

    // Same generation, different overlay peer.
    HomePathStatus.begin(HomePathObservation(
        kind: .overlay, interface: "cellular", localAddress: nil, peerAddress: nil,
        generation: 31, peer: "peer-b"))
    let swappedB = HomePathStatus.payload(currentGeneration: 31, engine: reportA)
    check("replacement-overlay-keeps-own-record",
          swappedB?["kind"] as? String == "overlay"
            && swappedB?["interface"] as? String == "cellular")
    check("replacement-overlay-drops-old-engine-facts",
          swappedB?["via"] == nil && swappedB?["peerEndpoint"] == nil
            && swappedB?["region"] == nil && swappedB?["tailnetAddress"] == nil)

    // Same generation, moved to a LAN record: no overlay fact may describe it.
    HomePathStatus.begin(HomePathObservation(
        kind: .local, interface: "wifi", localAddress: "192.168.1.5",
        peerAddress: "192.168.1.20", generation: 31))
    let movedLan = HomePathStatus.payload(currentGeneration: 31, engine: reportA)
    check("replacement-lan-drops-old-engine-facts",
          movedLan?["via"] == nil && movedLan?["peerEndpoint"] == nil
            && movedLan?["region"] == nil && movedLan?["tailnetAddress"] == nil)
    check("replacement-lan-keeps-own-addresses",
          movedLan?["localAddress"] as? String == "192.168.1.5"
            && movedLan?["peerAddress"] as? String == "192.168.1.20")

    // A relay reply is retired the same way: the next record never shows the
    // earlier Mac's region, even under the same peer name.
    HomePathStatus.begin(HomePathObservation(
        kind: .overlay, interface: "unknown", localAddress: nil, peerAddress: nil,
        generation: 32, peer: peerA))
    let relayOwner = HomePathStatus.enginePeer()
    let relayReply: [String: Any] = [
        "ok": true,
        "peerStatus": ["id": peerA, "path": "relay", "relay": "fra"],
    ]
    if let relayOwner {
        let relayReport = EnginePathReport(status: relayReply, owner: relayOwner)
        HomePathStatus.begin(HomePathObservation(
            kind: .overlay, interface: "unknown", localAddress: nil, peerAddress: nil,
            generation: 32, peer: "peer-b"))
        let swappedRelay = HomePathStatus.payload(currentGeneration: 32, engine: relayReport)
        check("replacement-drops-old-relay-region",
              swappedRelay?["via"] == nil && swappedRelay?["region"] == nil)
    }
}

// A replacement that reuses the same peer text but has a new token is still a
// different owner: the token, not the name, decides.
HomePathStatus.begin(HomePathObservation(
    kind: .overlay, interface: "unknown", localAddress: nil, peerAddress: nil,
    generation: 33, peer: peerA))
let sameNameOwner = HomePathStatus.enginePeer()
if let sameNameOwner {
    let sameNameReport = EnginePathReport(status: directReply, owner: sameNameOwner)
    HomePathStatus.begin(HomePathObservation(
        kind: .overlay, interface: "unknown", localAddress: nil, peerAddress: nil,
        generation: 33, peer: peerA))
    let sameNameNext = HomePathStatus.payload(currentGeneration: 33, engine: sameNameReport)
    check("replacement-same-peer-name-drops-old-engine-facts",
          sameNameNext?["via"] == nil && sameNameNext?["peerEndpoint"] == nil)
}

// A LAN record is never an engine owner, so no status request can be scoped to
// it and no overlay fact can ever describe it.
HomePathStatus.begin(HomePathObservation(
    kind: .local, interface: "wifi", localAddress: "192.168.1.5",
    peerAddress: "192.168.1.20", generation: 34))
check("lan-record-has-no-engine-owner", HomePathStatus.enginePeer() == nil)
HomePathStatus.resetForProof()

if failures > 0 {
    print("\(failures) FAILED")
    exit(1)
}
print("all path checks passed")
