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

if failures > 0 {
    print("\(failures) FAILED")
    exit(1)
}
print("all path checks passed")
