import Foundation

// Inert check of the Mirror slot handover: who replaces an owner that is still
// present, which Stop Control hold carries, and which waiting device moves up.
// No socket, display, session or person.

var passed = 0
var failed = 0
func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    if condition() { passed += 1 } else { failed += 1; print("FAIL \(label)") }
}

// Identities and pairing keys stay distinct and alive for the whole check.
let objects = (0..<8).map { _ in NSObject() }
let ids = objects.map(ObjectIdentifier.init)
let keyA = Data("device-A".utf8)
let keyB = Data("device-B".utf8)

func viewer(_ connection: ObjectIdentifier, key: Data? = keyA, paired: Bool = true,
            encrypted: Bool = true, local: Bool = true, mirroring: Bool = true,
            consent: Bool = true, automatic: Bool = false, askedAt: Double = 0) -> MirrorHandoverPolicy.Viewer {
    .init(connection: connection, fingerprint: key, paired: paired, encrypted: encrypted, local: local,
          mirroring: mirroring, controlConsent: consent, automaticControl: automatic, askedAt: askedAt)
}

// MARK: The same paired device's newer connection replaces the older owner

check(MirrorHandoverPolicy.replacesOwner(viewer(ids[1]), owner: viewer(ids[0])),
      "the same pairing key on a newer connection replaces")
check(!MirrorHandoverPolicy.replacesOwner(viewer(ids[1], key: keyB), owner: viewer(ids[0])),
      "another device never replaces")
check(!MirrorHandoverPolicy.replacesOwner(viewer(ids[1], key: nil), owner: viewer(ids[0], key: nil)),
      "an unpaired connection never replaces, even keyless against keyless")
check(!MirrorHandoverPolicy.replacesOwner(viewer(ids[0]), owner: viewer(ids[0])),
      "a connection never replaces itself")
check(!MirrorHandoverPolicy.replacesOwner(viewer(ids[1]), owner: viewer(ids[0], mirroring: false)),
      "an owner that is not mirroring is not replaced")
check(!MirrorHandoverPolicy.replacesOwner(viewer(ids[1], mirroring: false), owner: viewer(ids[0])),
      "a newcomer that is not mirroring does not replace")
check(!MirrorHandoverPolicy.replacesOwner(viewer(ids[1], paired: false), owner: viewer(ids[0])),
      "an unpaired newcomer does not replace")
check(!MirrorHandoverPolicy.replacesOwner(viewer(ids[1]), owner: viewer(ids[0], paired: false)),
      "an unpaired owner is not replaced")

// MARK: Stop Control

check(MirrorHandoverPolicy.carriesStopControl(.sameDeviceReplacement),
      "a same-device replacement carries the person's Stop")
check(!MirrorHandoverPolicy.carriesStopControl(.ownerDeparted),
      "a departing owner's Stop never follows the slot to a survivor")

// MARK: Who moves up when the owner leaves

let waiters = [viewer(ids[2], askedAt: 10), viewer(ids[3], askedAt: 30), viewer(ids[4], askedAt: 20)]
check(MirrorHandoverPolicy.promoted(waiters, replacing: ids[0]) == ids[3],
      "the waiting device that asked most recently wins")
check(MirrorHandoverPolicy.promoted([viewer(ids[2]), viewer(ids[3], paired: false, askedAt: 99)], replacing: ids[0]) == ids[2],
      "an unpaired spectator is never promoted")
check(MirrorHandoverPolicy.promoted([viewer(ids[2]), viewer(ids[3], encrypted: false, askedAt: 99)], replacing: ids[0]) == ids[2],
      "a plaintext spectator is never promoted")
check(MirrorHandoverPolicy.promoted([viewer(ids[2]), viewer(ids[3], local: false, askedAt: 99)], replacing: ids[0]) == ids[2],
      "an away spectator is never promoted")
check(MirrorHandoverPolicy.promoted([viewer(ids[2]), viewer(ids[3], consent: false, askedAt: 99)], replacing: ids[0]) == ids[2],
      "a spectator that never negotiated consent is never promoted")
check(MirrorHandoverPolicy.promoted([viewer(ids[2]), viewer(ids[3], automatic: true, askedAt: 99)], replacing: ids[0]) == ids[2],
      "an automatic-control spectator is never promoted")
check(MirrorHandoverPolicy.promoted([viewer(ids[2]), viewer(ids[3], mirroring: false, askedAt: 99)], replacing: ids[0]) == ids[2],
      "a spectator with no running capture is never promoted")
check(MirrorHandoverPolicy.promoted([viewer(ids[2], askedAt: 5), viewer(ids[0], askedAt: 99)], replacing: ids[0]) == ids[2],
      "the departing owner is not a candidate")
check(MirrorHandoverPolicy.promoted([], replacing: ids[0]) == nil, "no waiting device, no promotion")
check(MirrorHandoverPolicy.promoted([viewer(ids[2], local: false)], replacing: ids[0]) == nil,
      "only ineligible waiters, no promotion")

print("Mirror handover: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }
