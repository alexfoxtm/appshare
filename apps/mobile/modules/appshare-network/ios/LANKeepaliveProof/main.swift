import Foundation
import Network

// Offline fixture for the bounded LAN keepalive (round 5 liveness).
//
// Compiles the exact policy source and checks that an authenticated LAN
// connection is configured so a sleeping Mac cannot leave the Mirror reader
// parked forever, and that the session dialer actually applies it.
//
// Build + run (from the repo root):
//   swiftc -o /tmp/lan-keepalive-proof \
//     apps/mobile/modules/appshare-network/ios/LANKeepalive.swift \
//     apps/mobile/modules/appshare-network/ios/LANKeepaliveProof/main.swift \
//   && /tmp/lan-keepalive-proof

var failures = 0
func check(_ name: String, _ cond: @autoclosure () -> Bool, _ detail: String = "") {
    if cond() {
        print("PASS \(name)")
    } else {
        failures += 1
        print("FAIL \(name) \(detail)")
    }
}

let tcp = NWProtocolTCP.Options()
check("default-keepalive-off", !tcp.enableKeepalive)
LANKeepalive.configure(tcp)
check("keepalive-on", tcp.enableKeepalive)
check("keepalive-idle", tcp.keepaliveIdle == 5, "\(tcp.keepaliveIdle)")
check("keepalive-interval", tcp.keepaliveInterval == 2, "\(tcp.keepaliveInterval)")
check("keepalive-probes", tcp.keepaliveCount == 3, "\(tcp.keepaliveCount)")
check("keepalive-drop", tcp.connectionDropTime == 15, "\(tcp.connectionDropTime)")
check("keepalive-bound", LANKeepalive.boundSeconds == 15, "\(LANKeepalive.boundSeconds)")

// Source audit: the policy only helps while the LAN dialer applies it.
let dialer = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("LANAuthenticatedSession.swift")
var dialerSource = (try? String(contentsOf: dialer, encoding: .utf8)) ?? ""
// Blank comments first so a commented-out call cannot satisfy the audit.
dialerSource = dialerSource.replacingOccurrences(
    of: #"(?s)/\*.*?\*/|//[^\n]*"#,
    with: "",
    options: .regularExpression
)
check("dialer-applies-keepalive", dialerSource.contains("LANKeepalive.configure(tcp)"))

if failures == 0 {
    print("LAN keepalive proof: all checks passed")
} else {
    print("LAN keepalive proof: \(failures) failure(s)")
    exit(1)
}
