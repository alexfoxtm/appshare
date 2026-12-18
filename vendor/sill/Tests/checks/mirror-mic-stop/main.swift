import Foundation

// A Mirror's microphone is the phone's session mic now, so every Mirror mic stop - the phone's
// button off, Use device microphones off (the receiver advertises 0), or the driver going away -
// must end that session and its route, tell the phone, and leave the 350 ms watch nothing to
// repeat. Runs the functions harness.py copied from StreamCoordinator.swift.

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FAIL line \(line): \(what)") }
}

let phone = NSObject()
let recipient = ObjectIdentifier(phone)
let capture = MirrorCapture(recipient: recipient, generation: UUID(), epoch: UUID())

let h = MirrorMicHarness()
h.mirrorCapture = capture
h.mirrorAudio = MirrorAudioState()
h.phoneMicrophoneControl = { control, session in
    h.controls.append(session == recipient ? control : "\(control):other")
}

func arm() {
    h.phoneMicrophoneSession = recipient
    h.mirrorAudio?.mic = .on
    h.controls.removeAll()
    h.routeEnds = 0
    h.publication.last = nil
}

check(h.mirrorMicApp == nil, "nothing arms mirrorMicApp, so the stop cannot wait for it")

// MARK: Use device microphones off: the receiver advertises 0

arm()
h.micAdvertised = 1
h.micAdvertisedChanged(0)
check(h.phoneMicrophoneSession == nil, "advertised 0 disarms the phone session")
check(h.routeEnds == 1, "advertised 0 ends the route")
check(h.controls == ["microphone.stopped"], "advertised 0 tells the phone once: \(h.controls)")
check(h.mirrorAudio?.mic == .off, "advertised 0 leaves the Mirror microphone off")
check(h.publication.last?.mic == true && h.publication.last?.request == nil,
      "advertised 0 withdraws the approved microphone request")
let endsAfterAdvertised = h.routeEnds, controlsAfterAdvertised = h.controls.count
h.watchTick(picture: capture)
h.watchTick(picture: capture)
check(h.routeEnds == endsAfterAdvertised && h.controls.count == controlsAfterAdvertised,
      "the 350 ms watch has nothing left to stop")

// MARK: The driver goes away while the watch runs

arm()
h.scopedMicrophoneAvailable = false
h.watchTick(picture: capture)
check(h.phoneMicrophoneSession == nil, "a missing driver disarms the phone session")
check(h.routeEnds == 1, "a missing driver ends the route")
check(h.controls == ["microphone.stopped"], "a missing driver tells the phone once: \(h.controls)")
let endsAfterDriver = h.routeEnds, controlsAfterDriver = h.controls.count
h.watchTick(picture: capture)
h.watchTick(picture: capture)
check(h.routeEnds == endsAfterDriver && h.controls.count == controlsAfterDriver,
      "the watch stops republishing once the session is gone")

if failures == 0 {
    print("mirror-mic-stop: a Mirror mic stop ends the phone session, its route and the watch.")
} else {
    exit(1)
}
