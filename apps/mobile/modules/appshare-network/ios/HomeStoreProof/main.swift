import Foundation

// Offline fixture for the Home pairing store's protected file: a damaged file
// is refused (never read as empty) and the write stays atomic (a refused
// admission leaves the old file and no half-written target). Compiles the
// exact module sources (no stubs, no Keychain, no device) and points
// HomeFile.url at a disposable directory.
//
// Build + run (from the repo root):
//   I=apps/mobile/modules/appshare-network/ios
//   swiftc -o /tmp/home-store-proof \
//     $I/RemoteIdentity.swift $I/PairedMacs.swift $I/DeviceIdentity.swift \
//     $I/AppShareNetworkPolicy.swift $I/EmbeddedPairLink.swift $I/PairingWire.swift \
//     $I/PairingProof.swift $I/PairingPAKE.swift $I/HomePathStatus.swift $I/NetworkEngine.swift \
//     $I/SessionDialer.swift $I/NetworkPairing.swift $I/LANDiscoverySeam.swift \
//     $I/LANRoute.swift $I/LANBrowseSeam.swift $I/LANBrowseAdapter.swift $I/LANKeepalive.swift \
//     $I/LANAuthenticatedSession.swift $I/LANPairLink.swift $I/HomeMirrorRoute.swift \
//     $I/LANPairing.swift $I/HomePairingStore.swift $I/HomeStoreProof/main.swift \
//   && /tmp/home-store-proof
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

let pinA = Data((1...32).map { UInt8($0) })
let pinB = Data((101...132).map { UInt8($0) })
func row(_ pin: Data, name: String = "Studio", recognition: UInt8 = 2, digest: UInt8 = 3,
         version: UUID = UUID()) -> HomeFile.Row {
    HomeFile.Row(macID: MacID.make(fingerprint: pin), name: name, pin: pin,
                 recognition: Data(repeating: recognition, count: 32),
                 digest: Data(repeating: digest, count: 32), version: version)
}
let good = HomeFile(rows: [row(pinA)])
let goodBytes = try! good.bytes()

func rejects(_ name: String, _ data: Data) {
    do {
        _ = try HomeFile.decode(data)
        check(name, false, "decoded")
    } catch {
        check(name, true)
    }
}

// MARK: - The keychain group gate stays strict

// The unsigned home release ships the concrete team group; a bare bundle ID
// must still fail closed, as must another bundle or a missing group.
check("policy-accepts-concrete-team-group",
      HomePolicy.accepts(bundleIdentifier: "dev.appshare.ipad", group: "5H4D7574Z4.dev.appshare.ipad"))
check("policy-rejects-bare-bundle-group",
      !HomePolicy.accepts(bundleIdentifier: "dev.appshare.ipad", group: "dev.appshare.ipad"))
check("policy-rejects-other-bundle",
      !HomePolicy.accepts(bundleIdentifier: "dev.appshare.ipad.dev", group: "5H4D7574Z4.dev.appshare.ipad.dev"))
check("policy-rejects-missing-group",
      !HomePolicy.accepts(bundleIdentifier: "dev.appshare.ipad", group: nil))

// MARK: - A damaged file is refused, never read as empty

rejects("damaged-not-json", Data("not json".utf8))
rejects("damaged-empty", Data())
let schemaText = String(decoding: goodBytes, as: UTF8.self)
    .replacingOccurrences(of: "\"schema\":1", with: "\"schema\":2")
rejects("damaged-schema", Data(schemaText.utf8))

func pin(seed: Int) -> Data {
    var bytes = [UInt8]()
    for offset in 0..<32 { bytes.append(UInt8((seed * 32 + offset) % 251 + 1)) }
    return Data(bytes)
}
var seventeen = HomeFile()
seventeen.rows = (0..<17).map { index in
    row(pin(seed: index), recognition: UInt8(index + 1), version: UUID())
}
rejects("damaged-17-rows", try! seventeen.bytes())

var duplicate = good
duplicate.rows.append(row(pinA, recognition: 9, version: UUID()))
rejects("damaged-duplicate-mac", try! duplicate.bytes())

var forged = good
forged.rows[0] = HomeFile.Row(macID: MacID.make(fingerprint: pinB), name: "Studio", pin: pinA,
                              recognition: Data(repeating: 2, count: 32),
                              digest: Data(repeating: 3, count: 32), version: UUID())
rejects("damaged-mac-not-its-pin", try! forged.bytes())

rejects("damaged-noncanonical-bytes", Data((" " + String(decoding: goodBytes, as: UTF8.self)).utf8))

var unnamed = good
unnamed.rows[0] = row(pinA, name: " ")
rejects("damaged-unnamed", try! unnamed.bytes())

// MARK: - The atomic write

let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("home-store-proof-\(UUID().uuidString)", isDirectory: true)
HomeFile.url = root.appending(path: "appshare-home/paired-macs-v1.json")
defer { try? FileManager.default.removeItem(at: root) }

var written = good
check("write-admit-accepted-writes", (try? written.replace { true }) != nil)
check("write-reads-back", (try? HomeFile.read()) == good)
let target = HomeFile.url
let before = try? Data(contentsOf: target)

// A refused admission is the crash point between the synced stage and the
// rename: the old file must survive and no second target may appear.
var next = good
next.rows.append(row(pinB, recognition: 9, version: UUID()))
do {
    try next.replace { false }
    check("write-admit-refused-throws", false, "did not throw")
} catch {
    check("write-admit-refused-throws", true)
}
check("write-admit-refused-keeps-old", (try? Data(contentsOf: target)) == before)
check("write-admit-refused-reads-old", (try? HomeFile.read()) == good)
let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path)) ?? []
check("write-admit-refused-leaves-no-stage", leftovers == [target.lastPathComponent], "\(leftovers)")

// A stage file from a killed process is ignored: the target is the only
// source, so a partial stage can never be read as the store.
let stale = target.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
try? Data("{\"schema\":1,\"rows\":[".utf8).write(to: stale)
check("killed-stage-ignored", (try? HomeFile.read()) == good)
try? FileManager.default.removeItem(at: stale)

// MARK: - What Network pairing refuses before contacting the Mac

func network(_ pin: Data, peer: String) -> PairedMac {
    PairedMac(peer: peer, macID: MacID.make(fingerprint: pin), fingerprint: Base64URL.encode(pin),
              recognitionKey: Base64URL.encode(Data(repeating: 7, count: 32)), name: "Studio")
}
let digest = Data(repeating: 3, count: 32)
func refusal(_ file: HomeFile = HomeFile(), network: [PairedMac] = [], legacy: [PairedMac] = [],
             digest: Data? = digest) -> HomePairingStore.Fault? {
    HomePairingStore.saved(pin: pinA, peer: "nodeA", file: file, network: network, legacy: legacy, digest: digest)
}
var blocked = HomeFile()
blocked.blocked = [MacID.make(fingerprint: pinA)]
check("preflight-unknown-mac-pairs", refusal() == nil)
check("preflight-wifi-mac-is-duplicate", refusal(good) == .duplicate)
check("preflight-wifi-mac-with-old-key", refusal(good, digest: pinB) == .continuity)
check("preflight-legacy-mac-is-duplicate", refusal(legacy: [network(pinA, peer: "old")]) == .duplicate)
check("preflight-same-network-mac-pairs-again", refusal(network: [network(pinA, peer: "nodeA")]) == nil)
check("preflight-blocked-network-mac-pairs-again", refusal(blocked, network: [network(pinA, peer: "nodeA")]) == nil)
check("preflight-network-mac-on-another-node", refusal(network: [network(pinA, peer: "nodeB")]) == .duplicate)

if failures == 0 {
    print("OK home-store-proof")
} else {
    print("FAIL home-store-proof (\(failures) checks)")
    exit(1)
}
