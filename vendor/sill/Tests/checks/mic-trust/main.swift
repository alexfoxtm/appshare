// mic-trust: MicrophoneGrant against an IdentityStore fake. One grant per pairing identity, kept in
// the trust list; the first arm asks, later ones do not; revoke keeps the pairing; old lists decode
// and re-encode unchanged.
import Foundation
import Security

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FAIL line \(line): \(what)") }
}

func device(_ name: String, _ byte: UInt8, grant: Bool? = nil) -> PairedDevice {
    var d = PairedDevice(fingerprint: Base64URL.encode(Data(repeating: byte, count: 32)), name: name,
                         model: nil, pairedAt: 1, method: "qr")
    d.microphoneGrant = grant
    return d
}

// MARK: The trust list before the grant: decodes, and re-encodes byte for byte

struct BeforeGrant: Codable, Equatable {
    var fingerprint: String; var name: String; var model: String?; var pairedAt: Double; var method: String
    var cableDevice: String?; var allowFileReceive: Bool?
}
func sorted<T: Encodable>(_ v: T) -> String {
    let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
    return String(data: try! e.encode(v), encoding: .utf8)!
}

let oldList = [BeforeGrant(fingerprint: Base64URL.encode(Data(repeating: 0xA1, count: 32)), name: "iPad",
                           model: "iPad14,1", pairedAt: 1_790_000_000, method: "qr", cableDevice: nil,
                           allowFileReceive: true),
               BeforeGrant(fingerprint: Base64URL.encode(Data(repeating: 0xB2, count: 32)), name: "iPhone",
                           model: nil, pairedAt: 1_790_000_100.5, method: "code", cableDevice: "cabledevice",
                           allowFileReceive: nil)]
let oldJSON = sorted(oldList)
let decoded = try? JSONDecoder().decode([PairedDevice].self, from: Data(oldJSON.utf8))
check(decoded?.count == 2 && decoded?.allSatisfy { $0.microphoneGrant == nil } == true,
      "a trust list from before the grant decodes, with no grant")
check(decoded.map { sorted($0) } == oldJSON, "and re-encodes byte for byte the same")
var grantedRecord = device("iPad", 0xA1, grant: true)
let newJSON = sorted([grantedRecord])
check((try? JSONDecoder().decode([BeforeGrant].self, from: Data(newJSON.utf8)))?.first?.name == "iPad",
      "an older reader ignores the grant key instead of calling the list damaged")

// MARK: The protected store the pairing already uses

final class TrustStore: IdentityStore {
    var paired: [PairedDevice]?
    var refuse = false
    var creates: [Bool] = []
    var summary: String { "microphone trust fake" }
    var testDirectory: URL? { nil }
    func loadOrCreateKey() throws -> SecKey { throw IdentityStoreError("unused") }
    func loadOrCreateRecognitionKey() throws -> Data { throw IdentityStoreError("unused") }
    func loadFileFolder() throws -> String? { nil }
    func saveFileFolder(_ path: String) throws {}
    func loadPaired() throws -> [PairedDevice] { paired ?? [] }
    func readPaired() throws -> [PairedDevice]? { paired }
    func savePaired(_ devices: [PairedDevice], createIfMissing: Bool) throws {
        creates.append(createIfMissing)
        if refuse { throw IdentityStoreError("the keychain is locked") }
        if !createIfMissing, paired == nil { throw IdentityStoreError("the record is gone") }
        paired = devices
    }
    func loadRequirePairing() throws -> Data? { nil }
    func saveRequirePairing(_ record: Data) throws {}
}

var devices = [device("iPad", 0xA1), device("iPhone", 0xB2)]
let fpA = devices[0].fingerprint, fpB = devices[1].fingerprint
let store = TrustStore()
store.paired = devices

// Pairing is the permission (#488): a device on the list is granted, with no stored grant and
// no question; a key that is not on it gets nothing.
check(MicrophoneGrant.trust(of: fpA, in: devices) == .granted, "a paired device is granted by pairing alone")
check(MicrophoneGrant.trust(of: "NOTPAIRED", in: devices) == .notPaired, "an unpaired key has nothing to grant")
check(MicrophoneGrant.trust(of: devices[0].fingerprintData!, in: devices) == .granted,
      "the same by the session's key")
check(store.creates.isEmpty, "reading a grant never writes")

check(MicrophoneGrant.allow(fpA, devices: &devices, store: store) == nil, "Allow saves")
check(devices[0].microphoneGrant == true && store.paired?[0].microphoneGrant == true,
      "the grant is in the trust list")
check(store.creates == [false], "an Allow updates the existing list, never creates one")
check(MicrophoneGrant.trust(of: fpA, in: devices) == .granted, "a later arm does not ask again")
check(MicrophoneGrant.trust(of: fpB, in: devices) == .granted, "the other pairing is granted too, without its own grant")
check(MicrophoneGrant.allow(fpA, devices: &devices, store: store) == nil && store.creates == [false],
      "allowing an already granted device writes nothing")

let reloaded = try! JSONDecoder().decode([PairedDevice].self, from: JSONEncoder().encode(devices))
check(MicrophoneGrant.trust(of: fpA, in: reloaded) == .granted, "the grant survives a reload")

// No question is asked, so an unanswered pairing is trusted anyway; nothing was written.
let afterDeny = devices
check(MicrophoneGrant.trust(of: fpB, in: devices) == .granted && store.paired == afterDeny,
      "an unanswered pairing is still trusted")

// Revoke: asks again, but the device stays paired with everything else it had.
let other = devices[1]
check(MicrophoneGrant.revoke(fpA, devices: &devices, store: store) == nil, "Revoke saves")
check(devices.count == 2 && devices[0].fingerprint == fpA && devices[1] == other,
      "Revoke does not unpair the device")
check(store.paired?.count == 2 && store.paired?[0].microphoneGrant == nil, "the store keeps the pairing")
check(MicrophoneGrant.trust(of: fpA, in: devices) == .granted, "Revoke no longer withholds a paired device's microphone")
check(MicrophoneGrant.revoke(fpA, devices: &devices, store: store) == nil,
      "revoking an ungranted device is a no-op")

// A failed save grants nothing, in memory or in the store.
store.refuse = true
let kept = devices
check(MicrophoneGrant.allow(fpA, devices: &devices, store: store) != nil && devices == kept,
      "a refused save leaves the grant as it was")

// A stale list is never written back.
store.refuse = false
let changed = [device("Someone else", 0xC3)]
store.paired = changed
check(MicrophoneGrant.allow(fpA, devices: &devices, store: store) != nil && devices == kept
      && store.paired == changed, "a stale list is refused")

// No store, or an identity that is gone.
store.paired = devices
var noStore = devices
check(MicrophoneGrant.allow(fpA, devices: &noStore, store: nil) != nil, "no store: no grant")
let beforeMissing = devices
check(MicrophoneGrant.allow("NOTPAIRED", devices: &devices, store: store) != nil && devices == beforeMissing,
      "an identity that is not paired gets no grant")

// A replacement pairing starts untrusted, as file receive does.
store.paired = devices
let replacement = PairedDevice(fingerprint: fpA, name: "iPad", model: nil, pairedAt: 2, method: "qr")
let replaced = try! PairedDevice.savingReplacement(replacement, in: devices, store: store)
check(replaced.first { $0.fingerprint == fpA }?.microphoneGrant == nil,
      "a replacement pairing inherits no grant")

// A copied record that still carries the grant does not keep it.
store.paired = devices
var copied = devices[0]
copied.microphoneGrant = true
copied.allowFileReceive = true
copied.pairedAt = 3
let cleared = try! PairedDevice.savingReplacement(copied, in: devices, store: store)
let savedCopy = cleared.first { $0.fingerprint == fpA }
check(savedCopy?.microphoneGrant == nil && savedCopy?.allowFileReceive == nil && savedCopy?.pairedAt == 3,
      "a copied grant does not survive replacement")

if failures == 0 { print("mic-trust: pairing is the microphone permission; the stored grant is kept but never asked.") } else { exit(1) }
