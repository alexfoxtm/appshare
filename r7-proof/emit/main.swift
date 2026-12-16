import Foundation

// Offline emitter for the exact JSON the Home Mirror path projection hands to
// JavaScript. It drives the real HomePathStatus projection with synthetic
// engine replies and prints one JSON line per case: {"case": name, "path": ...}.
// The JS proof (r7-proof/js-proof.mts) feeds those lines through the real
// appshareNetworkManagement parser and presentation.
//
// Build + run (from this worktree):
//   swiftc -o r7-proof/emit-path \
//     apps/mobile/modules/appshare-network/ios/HomePathStatus.swift \
//     r7-proof/EmitPathPayload.swift
//   && ./r7-proof/emit-path

func emit(_ name: String, _ path: [String: Any]?) {
    var line: [String: Any] = ["case": name]
    if let path { line["path"] = path } else { line["path"] = NSNull() }
    let data = try! JSONSerialization.data(withJSONObject: line)
    print(String(data: data, encoding: .utf8)!)
}

func projected(peer: String, generation: UInt64, reply: [String: Any],
               sample: (rttMs: Int, transport: String?)? = nil) -> [String: Any]? {
    HomePathStatus.resetForProof()
    let token = HomePathStatus.begin(HomePathObservation(
        kind: .overlay, interface: "unknown", localAddress: nil, peerAddress: nil,
        generation: generation, peer: peer))
    if let sample {
        HomePathStatus.noteSample(token: token, rttMs: sample.rttMs, transport: sample.transport,
                                  sampledAtNanos: 1_000_000_000)
    }
    guard let owner = HomePathStatus.enginePeer() else { return nil }
    return HomePathStatus.payload(
        currentGeneration: generation, nowNanos: 2_000_000_000,
        engine: EnginePathReport(status: reply, owner: owner))
}

let peer = "peer-r7"

// Direct IPv4 route: endpoint with port, tailnet IPv4.
emit("direct-ipv4", projected(peer: peer, generation: 40, reply: [
    "ok": true,
    "interface": ["tailscaleIPs": ["100.64.0.2"]],
    "peerStatus": ["id": peer, "path": "direct", "endpoint": "100.64.0.9:41641"],
]))

// Relay route: DERP region only.
emit("relay-region", projected(peer: peer, generation: 41, reply: [
    "ok": true,
    "peerStatus": ["id": peer, "path": "relay", "relay": "fra"],
]))

// IPv6 forms the JS parser documents: bracketed with port, bare literal.
emit("direct-ipv6-bracketed-port", projected(peer: peer, generation: 42, reply: [
    "ok": true,
    "interface": ["tailscaleIPs": ["fd00::2"]],
    "peerStatus": ["id": peer, "path": "direct", "endpoint": "[fd00::20]:41641"],
]))
emit("direct-ipv6-bare", projected(peer: peer, generation: 43, reply: [
    "ok": true,
    "peerStatus": ["id": peer, "path": "direct", "endpoint": "fd00::20"],
]))

// A measured sample rides the same record.
emit("direct-with-sample", projected(
    peer: peer, generation: 44,
    reply: ["ok": true, "peerStatus": ["id": peer, "path": "direct",
                                      "endpoint": "100.64.0.9:41641"]],
    sample: (rttMs: 31, transport: "udp")))

// A stale engine read contributes no route facts at all.
emit("stale-reply", projected(peer: peer, generation: 45, reply: [
    "ok": true, "stale": true,
    "interface": ["tailscaleIPs": ["100.64.0.2"]],
    "peerStatus": ["id": peer, "path": "direct", "endpoint": "100.64.0.9:41641"],
]))

// Edge spellings: inet_pton accepts these but the Settings parser refuses
// them. They are emitted here so the JS proof can show where the value stops.
emit("tailnet-ipv4-mapped", projected(peer: peer, generation: 46, reply: [
    "ok": true,
    "interface": ["tailscaleIPs": ["::ffff:100.64.0.9"]],
    "peerStatus": ["id": peer, "path": "direct", "endpoint": "100.64.0.9:41641"],
]))
emit("endpoint-ipv4-leading-zero", projected(peer: peer, generation: 47, reply: [
    "ok": true,
    "peerStatus": ["id": peer, "path": "direct", "endpoint": "010.0.0.1:41641"],
]))
emit("tailnet-ipv4-leading-zero", projected(peer: peer, generation: 48, reply: [
    "ok": true,
    "interface": ["tailscaleIPs": ["010.0.0.1"]],
    "peerStatus": ["id": peer, "path": "direct", "endpoint": "100.64.0.9:41641"],
]))
