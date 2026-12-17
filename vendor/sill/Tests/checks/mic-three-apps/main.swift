import Foundation

// mic-three-apps: the design's three-app acceptance (design v2.1): three fake readers at once on
// one AppShare Microphone device, through the real temporary default-input route (MicrophoneRoute)
// and a reference model of the pass-through. No audio device is opened and no default is changed.

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FAIL line \(line): \(what)") }
}

let appShare = "net.waypair.appshare.microphone"

// MARK: Fake Core Audio and journal for the real route

final class FakeAudio: MicrophoneRouteSystem {
    let appShareUID = appShare
    var devices: Set<String> = [appShare, "BuiltInMic", "USBMic"]
    var current: String? = "USBMic"
    var events: [String] = []
    func defaultInputUID() -> String? { current }
    func setDefaultInput(_ uid: String) -> Bool {
        guard devices.contains(uid) else { return false }
        current = uid
        events.append("default:\(uid)")
        return true
    }
    func deviceExists(_ uid: String) -> Bool { devices.contains(uid) }
    func isRunningSomewhere(_ uid: String) -> Bool { false }
    func setRoutable(_ on: Bool) -> Bool {
        events.append("routable:\(on)")
        return true
    }
    func fallbackInputUID() -> String? { devices.contains("BuiltInMic") ? "BuiltInMic" : nil }
}

final class FakeJournal: MicrophoneRouteJournal {
    var record: MicrophoneRoute.Record?
    func load() -> MicrophoneRoute.Record? { record }
    func save(_ record: MicrophoneRoute.Record) -> Bool {
        self.record = record
        return true
    }
    func clear() { record = nil }
}

let queue = DispatchQueue(label: "check.mic-three-apps")
let audio = FakeAudio()
let journal = FakeJournal()
let route = MicrophoneRoute(system: audio, journal: journal, queue: queue, clock: { 1000 })
func begin() -> MicrophoneRoute.BeginResult { queue.sync { route.begin() } }
func end() -> MicrophoneRoute.EndResult { queue.sync { route.end() } }

// MARK: Three readers at once

let device = ThreeAppDevice(defaultUID: { audio.current ?? "BuiltInMic" })
let identity = device.identity
var packets: [[String: ReaderHearing]] = []
func render(_ count: Int = 1) { for _ in 0..<count { packets.append(device.render()) } }
func heard(_ reader: String, since: Int) -> [ReaderHearing] {
    packets[since...].compactMap { $0[reader] }
}

// The third reader was already running before the arm, and keeps running.
device.startActive()
render(3)
for reader in ["follower", "pinned", "active"] {
    check(heard(reader, since: 0) == [.mac, .mac, .mac], "before the arm \(reader) hears the Mac")
}

// The arm: the phone streams, and the Mac's default input switches to AppShare Microphone.
let armAt = packets.count
device.arm()
check(begin() == .routed, "the route switches the default input")
render(5)
for reader in ["follower", "pinned", "active"] {
    let heard = heard(reader, since: armAt)
    check(!heard.isEmpty && heard.allSatisfy { $0 == .phone }, "\(reader) hears the arm live")
}

// The restore: the button goes off, the default input comes back, the pass-through returns to the Mac.
let restoreAt = packets.count
device.disarm()
check(end() == .restored("USBMic"), "the route restores the previous input")
render(5)
for reader in ["follower", "pinned", "active"] {
    let heard = heard(reader, since: restoreAt)
    check(!heard.isEmpty && heard.allSatisfy { $0 == .mac }, "\(reader) hears the restore")
}

// No new device identity: the same object, stream and UID, no restart, no device added or removed.
check(device.identity == identity && device.restarts == 0, "the device keeps its identity")
check(audio.appShareUID == identity.uid, "the UID never changes")
check(audio.devices == [appShare, "BuiltInMic", "USBMic"], "no device is added or removed")
check(device.activeStarts == 1 && device.activeStops == 0 && device.activeRunning,
      "the already-running reader is neither stopped nor restarted")

// No dropped gap longer than one 10 ms packet, for any reader, anywhere.
for reader in ["follower", "pinned", "active"] {
    var run = 0, longest = 0
    for hearing in packets.compactMap({ $0[reader] }) {
        run = hearing == .dropped ? run + 1 : 0
        longest = max(longest, run)
    }
    check(longest <= 1, "\(reader): no gap longer than one packet (longest \(longest))")
}

// No feedback loop: the device never carries its own output.
check(device.passthrough != .feedback && packets.allSatisfy { $0.values.allSatisfy { $0 != .feedback } },
      "no reader ever hears the device's own output")

print(failures == 0 ? "mic-three-apps: all checks passed" : "mic-three-apps: \(failures) checks FAILED")
exit(failures == 0 ? 0 : 1)
