import Foundation

// Offline probe for the iOS embedded-network status decoding of the AppShare
// upstream (Sill). EmbeddedStatus.swift is compiled for real; the parts of
// EmbeddedNetwork.swift and TailscaleHost.swift that cannot compile on macOS
// with Foundation only (UIKit, AppShareNetwork, StreamProtocol, AppKit,
// Observation, SillHostCore) are audited by exact source text.
//
// Build + run (from the repo root):
//   apps/mobile/modules/appshare-network/ios/EmbeddedStatusProof/run.sh \
//     --root <appshare-checkout>
//
// The upstream checkout is read-only: this probe never writes to it.

var checks = 0
var failures = 0

func check(_ name: String, _ condition: @autoclosure () -> Bool, _ detail: @autoclosure () -> String = "") {
    checks += 1
    if condition() {
        print("PASS \(name)")
    } else {
        failures += 1
        let extra = detail()
        print("FAIL \(name)\(extra.isEmpty ? "" : ": \(extra)")")
    }
}

func decode<T: Decodable>(_ type: T.Type, _ json: String) -> T? {
    try? JSONDecoder().decode(type, from: Data(json.utf8))
}

// MARK: - Upstream sources

let arguments = CommandLine.arguments
let rootPath = arguments.count > 1 ? arguments[1] : (ProcessInfo.processInfo.environment["APPSHARE_UPSTREAM_ROOT"] ?? "")
let root = URL(fileURLWithPath: rootPath)
print("embedded-status: upstream \(root.path.isEmpty ? "<none>" : root.path)")

func upstream(_ path: String) -> String {
    (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
}

let statusSource = upstream("vendor/sill/Sources/SillMenuBar/EmbeddedStatus.swift")
let networkSource = upstream("vendor/sill/iOSClient/EmbeddedNetwork.swift")
let hostSource = upstream("vendor/sill/Sources/SillMenuBar/TailscaleHost.swift")

check("upstream-embedded-status-readable", !statusSource.isEmpty, "missing \(root.path)/vendor/sill/Sources/SillMenuBar/EmbeddedStatus.swift")
check("upstream-embedded-network-readable", !networkSource.isEmpty, "missing \(root.path)/vendor/sill/iOSClient/EmbeddedNetwork.swift")
check("upstream-tailscale-host-readable", !hostSource.isEmpty, "missing \(root.path)/vendor/sill/Sources/SillMenuBar/TailscaleHost.swift")

// MARK: - Decoding: the full reply

// One running reply with every optional field the engine can send, including
// the peerStatus.lastHandshake the Swift reader does not declare.
let fullReply = """
{"ok":true,"state":"running","name":"appshare-android-galaxy-0123456789abcdef","displayName":"galaxy",
 "selfID":"self-node","account":"ada@example.com","tailnet":"home.example.ts.net","deviceName":"Galaxy S24",
 "interface":{"name":"wlan0","medium":"wifi","tailscaleIPs":["100.64.0.5","fd7a:115c:a1e0::5"]},
 "peerStatus":{"id":"node-a","path":"direct","endpoint":"203.0.113.5:41641","relay":"fra","rttMs":23,"lastHandshake":"2026-12-14T09:00:00Z"},
 "peers":[{"id":"node-a","name":"appshare-mac-fixture","displayName":"Kitchen","online":true}]}
"""

/// The sub-object a reader receives out of the whole reply, re-encoded.
func subobject(_ key: String, from json: String) -> String {
    guard let data = json.data(using: .utf8),
          let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let value = object[key], !(value is NSNull),
          let encoded = try? JSONSerialization.data(withJSONObject: value) else { return "null" }
    return String(data: encoded, encoding: .utf8) ?? "null"
}

let fullInterface = decode(EmbeddedInterface.self, subobject("interface", from: fullReply))
check("full-reply-interface-decodes", fullInterface != nil)
check("full-reply-interface-name", fullInterface?.name == "wlan0", "\(String(describing: fullInterface?.name))")
check("full-reply-interface-medium", fullInterface?.medium == "wifi", "\(String(describing: fullInterface?.medium))")
check("full-reply-interface-tailscaleIPs", fullInterface?.tailscaleIPs == ["100.64.0.5", "fd7a:115c:a1e0::5"],
      "\(String(describing: fullInterface?.tailscaleIPs))")

let fullPeer = decode(EmbeddedPeerStatus.self, subobject("peerStatus", from: fullReply))
check("full-reply-peer-decodes", fullPeer != nil)
check("full-reply-peer-id", fullPeer?.id == "node-a", "\(String(describing: fullPeer?.id))")
check("full-reply-peer-path", fullPeer?.path == "direct", "\(String(describing: fullPeer?.path))")
check("full-reply-peer-endpoint", fullPeer?.endpoint == "203.0.113.5:41641", "\(String(describing: fullPeer?.endpoint))")
check("full-reply-peer-relay", fullPeer?.relay == "fra", "\(String(describing: fullPeer?.relay))")
check("full-reply-peer-rttMs", fullPeer?.rttMs == 23, "\(String(describing: fullPeer?.rttMs))")

// Exactly which keys each reader consumes: a field silently dropped here is
// as visible as a field that stops decoding.
func fieldNames<T>(_ value: T) -> Set<String> {
    Set(Mirror(reflecting: value).children.compactMap(\.label))
}
if let fullInterface { check("interface-decoded-fields", fieldNames(fullInterface) == ["name", "medium", "tailscaleIPs"], "\(fieldNames(fullInterface).sorted())") }
if let fullPeer { check("peer-decoded-fields", fieldNames(fullPeer) == ["id", "path", "endpoint", "relay", "rttMs"], "\(fieldNames(fullPeer).sorted())") }
if !statusSource.contains("lastHandshake") {
    print("NOTE peerStatus.lastHandshake is sent by the engine and documented in network/CONTRACT.md, but EmbeddedStatus.swift does not declare it; iOS ignores it as an additive key.")
}

// MARK: - Decoding: empty and old replies

let emptyInterface = decode(EmbeddedInterface.self, "{}")
check("empty-reply-interface-decodes", emptyInterface != nil)
check("empty-reply-interface-fields-nil",
      emptyInterface?.name == nil && emptyInterface?.medium == nil && emptyInterface?.tailscaleIPs == nil)

let emptyPeer = decode(EmbeddedPeerStatus.self, "{}")
check("empty-reply-peer-decodes", emptyPeer != nil)
check("empty-reply-peer-fields-nil",
      emptyPeer?.id == nil && emptyPeer?.path == nil && emptyPeer?.endpoint == nil && emptyPeer?.relay == nil && emptyPeer?.rttMs == nil)

// An engine from before the fields existed sends only what it always had.
let oldPeer = decode(EmbeddedPeerStatus.self, #"{"id":"node-a"}"#)
check("old-reply-peer-keeps-id-only", oldPeer?.id == "node-a" && oldPeer?.path == nil && oldPeer?.rttMs == nil)

// MARK: - Decoding: a partial running reply

let partialInterface = decode(EmbeddedInterface.self, #"{"name":"wlan0"}"#)
check("partial-interface-keeps-name-only",
      partialInterface?.name == "wlan0" && partialInterface?.medium == nil && partialInterface?.tailscaleIPs == nil)

let partialPeer = decode(EmbeddedPeerStatus.self, #"{"id":"node-a","path":"relay","relay":"fra"}"#)
check("partial-peer-relay-without-endpoint",
      partialPeer?.path == "relay" && partialPeer?.relay == "fra" && partialPeer?.endpoint == nil && partialPeer?.rttMs == nil)

let explicitNull = decode(EmbeddedInterface.self, #"{"name":null,"medium":"wifi"}"#)
check("explicit-null-reads-as-absent", explicitNull?.name == nil && explicitNull?.medium == "wifi")

let emptyIPs = decode(EmbeddedInterface.self, #"{"tailscaleIPs":[]}"#)
check("empty-address-list-is-not-absent", emptyIPs?.tailscaleIPs == [])

let zeroRTT = decode(EmbeddedPeerStatus.self, #"{"rttMs":0}"#)
check("zero-rtt-is-zero-not-absent", zeroRTT?.rttMs == 0)

// MARK: - Decoding: malformed types are rejected

check("malformed-interface-name-number", decode(EmbeddedInterface.self, #"{"name":5}"#) == nil)
check("malformed-interface-medium-array", decode(EmbeddedInterface.self, #"{"medium":[]}"#) == nil)
check("malformed-interface-ips-string", decode(EmbeddedInterface.self, #"{"tailscaleIPs":"100.64.0.5"}"#) == nil)
check("malformed-interface-ips-elements", decode(EmbeddedInterface.self, #"{"tailscaleIPs":[1,2]}"#) == nil)
check("malformed-interface-is-array", decode(EmbeddedInterface.self, "[]") == nil)
check("malformed-interface-is-string", decode(EmbeddedInterface.self, #""wlan0""#) == nil)

check("malformed-peer-id-number", decode(EmbeddedPeerStatus.self, #"{"id":5}"#) == nil)
check("malformed-peer-path-array", decode(EmbeddedPeerStatus.self, #"{"path":[]}"#) == nil)
check("malformed-peer-endpoint-object", decode(EmbeddedPeerStatus.self, #"{"endpoint":{"host":"x"}}"#) == nil)
check("malformed-peer-relay-bool", decode(EmbeddedPeerStatus.self, #"{"relay":true}"#) == nil)
check("malformed-peer-rtt-string", decode(EmbeddedPeerStatus.self, #"{"rttMs":"23"}"#) == nil)
check("malformed-peer-rtt-fraction", decode(EmbeddedPeerStatus.self, #"{"rttMs":23.5}"#) == nil)
check("malformed-peer-rtt-bool", decode(EmbeddedPeerStatus.self, #"{"rttMs":true}"#) == nil)

// MARK: - Source audit helpers

func normalized(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

func contains(_ text: String, _ needle: String) -> Bool {
    !needle.isEmpty && normalized(text).contains(normalized(needle))
}

/// The body between the first `{` after `signature` and its matching `}`.
func memberBody(_ text: String, _ signature: String) -> String? {
    guard let start = text.range(of: signature),
          let open = text[start.upperBound...].firstIndex(of: "{") else { return nil }
    var depth = 1
    var index = text.index(after: open)
    while index < text.endIndex {
        if text[index] == "{" { depth += 1 }
        if text[index] == "}" {
            depth -= 1
            if depth == 0 { return String(text[text.index(after: open)..<index]) }
        }
        index = text.index(after: index)
    }
    return nil
}

func checkContains(_ name: String, _ text: String, _ needle: String) {
    check(name, contains(text, needle), "missing: \(needle)")
}

func checkLacks(_ name: String, _ text: String, _ needle: String) {
    check(name, !contains(text, needle), "unexpected: \(needle)")
}

func fieldCount(_ body: String) -> Int {
    body.components(separatedBy: "var ").count - 1
}

// MARK: - EmbeddedStatus.swift: strict, tolerant declarations

let interfaceBody = memberBody(statusSource, "struct EmbeddedInterface: Decodable, Equatable") ?? ""
let peerBody = memberBody(statusSource, "struct EmbeddedPeerStatus: Decodable, Equatable") ?? ""

checkContains("interface-declares-name", interfaceBody, "var name: String?")
checkContains("interface-declares-medium", interfaceBody, "var medium: String?")
checkContains("interface-declares-tailscaleIPs", interfaceBody, "var tailscaleIPs: [String]?")
check("interface-has-exactly-three-fields", fieldCount(interfaceBody) == 3, "\(fieldCount(interfaceBody)) fields")

checkContains("peer-declares-id", peerBody, "var id: String?")
checkContains("peer-declares-path", peerBody, "var path: String?")
checkContains("peer-declares-endpoint", peerBody, "var endpoint: String?")
checkContains("peer-declares-relay", peerBody, "var relay: String?")
checkContains("peer-declares-rttMs-int", peerBody, "var rttMs: Int?")
check("peer-has-exactly-five-fields", fieldCount(peerBody) == 5, "\(fieldCount(peerBody)) fields")

// Every field optional and no custom decoder: absent keys stay nil and
// unknown keys are ignored, while a wrong type still throws.
checkLacks("embedded-status-uses-synthesized-decoding", statusSource, "init(from decoder")
checkLacks("embedded-status-declares-no-coding-keys", statusSource, "CodingKeys")

// MARK: - EmbeddedNetwork.swift: identity merge

let snapshotBody = memberBody(networkSource, "struct Snapshot: Equatable") ?? ""
let replyBody = memberBody(networkSource, "private struct Reply: Decodable") ?? ""
let refreshBody = memberBody(networkSource, "private func refresh(generation: Int)") ?? ""

checkContains("snapshot-carries-deviceName", snapshotBody, "var deviceName: String?")
checkContains("snapshot-carries-interface", snapshotBody, "var interface: EmbeddedInterface?")
checkContains("snapshot-carries-peerStatus", snapshotBody, "var peerStatus: EmbeddedPeerStatus?")

checkContains("reply-decodes-deviceName", replyBody, "var deviceName: String?")
checkContains("reply-decodes-interface", replyBody, "var interface: EmbeddedInterface?")
checkContains("reply-decodes-peerStatus", replyBody, "var peerStatus: EmbeddedPeerStatus?")
checkContains("reply-decodes-selfID", replyBody, "var selfID: String?")
checkContains("reply-decodes-displayName", replyBody, "var displayName: String?")
checkContains("reply-decodes-stale", replyBody, "var stale: Bool?")
checkLacks("reply-uses-synthesized-decoding", networkSource, "init(from decoder")
checkLacks("reply-declares-no-coding-keys", networkSource, "CodingKeys")

// A malformed reply is rejected whole: the default Reply() has ok == false.
checkContains("malformed-reply-fails-closed", networkSource,
              "return (try? JSONDecoder().decode(Reply.self, from: Data(response.utf8))) ?? Reply()")

checkContains("refresh-keeps-previous-snapshot", refreshBody, "let previous = self.snapshot")
checkContains("refresh-defines-running", refreshBody, "let running = state == .running")
checkContains("refresh-kept-prefers-new-nonempty", refreshBody,
              "if let label, !label.isEmpty { return label }")
checkContains("refresh-kept-fallback-needs-both-running", refreshBody,
              "return running && previous.state == .running ? old : nil")
for field in ["name", "account", "tailnet", "deviceName"] {
    checkContains("refresh-merges-\(field)", refreshBody, "\(field): kept(reply.\(field), previous.\(field))")
}
checkContains("refresh-merges-interface-while-running", refreshBody,
              "interface: reply.interface ?? (running ? previous.interface : nil)")
checkContains("refresh-merges-peerStatus-while-running", refreshBody,
              "peerStatus: reply.peerStatus ?? (running ? previous.peerStatus : nil)")
checkContains("link-change-refreshes-status", networkSource,
              "if self.enabled { self.refresh(generation: self.generation) }")

// MARK: - TailscaleHost.swift: identity merge and the drop guard

let updateBody = memberBody(hostSource, "private func update(_ status: Reply, epoch id: UUID) async") ?? ""
let dropBody = memberBody(hostSource, "private func dropBackend()") ?? ""

check("host-update-body-found", !updateBody.isEmpty)
checkContains("host-drop-guard-requires-live-selfID", updateBody,
              "if let node = identity?.node, let live = status.selfID, node != live { dropBackend() }")
checkLacks("host-never-compares-an-unwrapped-selfID", updateBody, "node != status.selfID")
checkLacks("host-never-substitutes-an-empty-selfID", updateBody, "selfID ?? \"\"")
checkLacks("host-never-forces-selfID", updateBody, "selfID!")

checkContains("host-keeps-previous-identity", updateBody, "let previous = identity")
checkContains("host-merges-node", updateBody, "node: status.selfID ?? previous?.node")
checkContains("host-merges-device", updateBody, "?? previous?.device")
checkContains("host-merges-account", updateBody, "?? previous?.account")
checkContains("host-merges-tailnet", updateBody, "?? previous?.tailnet")

check("host-drop-backend-body-found", !dropBody.isEmpty)
checkContains("drop-backend-clears-identity", dropBody, "identity = nil")
checkContains("drop-backend-clears-publication", dropBody, "publication = nil")

// MARK: - Summary

if failures == 0 {
    print("embedded-status: \(checks) checks passed")
} else {
    print("embedded-status: \(failures) of \(checks) checks failed")
    exit(1)
}
