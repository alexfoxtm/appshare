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

// A record from a retired generation is stale and stops carrying addresses.
let stale = HomePathStatus.payload(currentGeneration: 8)
check("retired-generation-stale", stale?["stale"] as? Bool == true)
check("stale-has-no-local-address", stale?["localAddress"] == nil)
check("stale-has-no-peer-address", stale?["peerAddress"] == nil)

// A late close from an older connection cannot clear a newer record.
let newer = HomePathStatus.begin(HomePathObservation(
    kind: .overlay, interface: "cellular", localAddress: "10.0.0.9",
    peerAddress: "10.0.0.10", generation: 9))
HomePathStatus.clear(token)
check("old-token-cannot-clear", HomePathStatus.payload(currentGeneration: 9) != nil)
let overlay = HomePathStatus.payload(currentGeneration: 9)
check("overlay-kind", overlay?["kind"] as? String == "overlay")
check("overlay-interface", overlay?["interface"] as? String == "cellular")
// Even if native ever attached addresses to an overlay record, they are dropped.
check("overlay-has-no-addresses", overlay?["localAddress"] == nil && overlay?["peerAddress"] == nil)
HomePathStatus.clear(newer)
check("owner-clears", HomePathStatus.payload(currentGeneration: 9) == nil)

// Address formatting is numeric only.
check("ipv4-format", HomePathAddress.format(Data([192, 168, 1, 20])) == "192.168.1.20")
check("ipv6-format", HomePathAddress.format(Data(repeating: 0, count: 15) + Data([1])) == "::1")
check("bad-length", HomePathAddress.format(Data([1, 2, 3])) == nil)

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
check("retired-sample-stale", retiredSample?["stale"] as? Bool == true)
check("retired-sample-dropped",
      retiredSample?["rttMs"] == nil && retiredSample?["sampleAgeMs"] == nil && retiredSample?["transport"] == nil)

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

if failures > 0 {
    print("\(failures) FAILED")
    exit(1)
}
print("all path checks passed")
