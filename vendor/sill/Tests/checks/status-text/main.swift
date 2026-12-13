import Foundation

/// StatusGlyph names its image after the app; the menu bar app's model is not compiled here.
enum AppModel { static let displayName = "AppShare" }

var passed = 0
var failed = 0
func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    if condition() { passed += 1 } else { failed += 1; print("FAIL \(label)") }
}

let allowed = PermissionState(screenRecording: true, accessibility: true)
let token = NSObject()
let ipad = HostStatusSnapshot.Device(id: ObjectIdentifier(token), endpoint: "192.0.2.23:52344", name: "iPad (iPad14,1)",
                                     fps: 118, frameAgeMs: 9, rttMs: 7, route: .wifi)
let window = HostStatusSnapshot.Stream(kind: .window, title: "Safari — Apple Developer", width: 3024, height: 1898, fps: 120,
                                       mbps: 30, onVirtualDisplay: false, softwareEncoder: false)
func present(_ s: HostStatusSnapshot, _ p: PermissionState = allowed, error: String? = nil,
             coordinator: Bool = true) -> StatusPresentation {
    StatusText.present(snapshot: s, permissions: p, startupError: error, hasCoordinator: coordinator)
}
func snapshot(_ network: HostStatusSnapshot.Network, devices: [HostStatusSnapshot.Device] = [],
              stream: HostStatusSnapshot.Stream? = nil) -> HostStatusSnapshot {
    var s = HostStatusSnapshot()
    s.network = network
    s.remote = RemoteStatus()
    s.devices = devices
    s.stream = stream
    s.encodedFPS = stream == nil ? 0 : 118
    return s
}

// MARK: Idle: one status line

let idle = present(snapshot(.advertising("AppShare on Studio Mac")))
check(idle.header == "No Device Connected", "idle says no device is connected")
check(idle.subtitle == nil, "idle has no paragraph under its line")
check(idle.source == nil && idle.devices.isEmpty && idle.isStatusLine, "idle is the menu's status line, not the card")
check(StatusText.statusLineHelp(idle) == "Devices find this Mac as “AppShare on Studio Mac”.",
      "the name devices find this Mac by is on the line's help tag")
check(idle.tooltip == "AppShare — No Device Connected" && idle.accessibilityLabel == "AppShare, No Device Connected",
      "the status item's tooltip and VoiceOver label say the line")
check(idle.glyph == .idle, "idle keeps the idle glyph")

let registering = present(snapshot(.registering))
check(registering.header == "Starting…" && registering.isStatusLine, "registering on the network is a status line too")
check(StatusText.statusLineHelp(registering) == nil, "no help tag before devices can find this Mac")
check(present(snapshot(.starting)).isStatusLine && present(HostStatusSnapshot(), coordinator: false).isStatusLine,
      "starting is a status line")

let viewOnly = present(snapshot(.advertising("AppShare on Studio Mac")), PermissionState(screenRecording: true, accessibility: false))
check(viewOnly.isStatusLine && viewOnly.attention.contains { $0.action == .allowAccessibility },
      "idle without Accessibility keeps the line and its actionable warning")

// MARK: Everything else keeps the card

let connected = present(snapshot(.advertising("AppShare on Studio Mac"), devices: [ipad]))
check(!connected.isStatusLine && connected.header == "iPad Connected", "a connected device gets the card")
check(connected.subtitle == "Pick a window on the device to start streaming.", "the card says what to do next")
check(connected.devices.first?.title == "iPad (iPad14,1)" && connected.devices.first?.detail?.contains("118 fps") == true,
      "the card keeps the device's row and its numbers")

let restarting = present(snapshot(.starting, devices: [ipad]))
check(restarting.header == "Starting…" && restarting.subtitle == nil && !restarting.isStatusLine
      && restarting.devices.count == 1, "a device still connected while the network starts again keeps its row in the card")

let streaming = present(snapshot(.advertising("AppShare on Studio Mac"), devices: [ipad], stream: window))
check(!streaming.isStatusLine && streaming.header == "Streaming to iPad", "streaming gets the card")
check(streaming.source?.title == "Safari — Apple Developer" && streaming.source?.detail?.contains("3024×1898") == true,
      "the card keeps what streams")

var offConsole = snapshot(.advertising("AppShare on Studio Mac"), devices: [ipad], stream: window)
offConsole.offConsoleView = true
check(present(offConsole).subtitle == StatusText.offConsoleViewSubtitle, "the off-console view keeps its explanation")

let noScreen = present(snapshot(.advertising("AppShare on Studio Mac")), PermissionState(screenRecording: false, accessibility: true))
check(!noScreen.isStatusLine && noScreen.header == "Screen Recording Is Off" && noScreen.subtitle != nil,
      "Screen Recording off keeps the card and its explanation")
check(noScreen.attention.first?.action == .allowScreenRecording, "and its actionable warning")

let failedNetwork = present(snapshot(.failed("Bonjour refused the name")))
check(!failedNetwork.isStatusLine && failedNetwork.subtitle?.contains("Bonjour refused the name") == true,
      "a network failure keeps the card and its reason")
check(!present(snapshot(.waiting("No network"))).isStatusLine, "waiting for the network keeps its explanation")
check(!present(snapshot(.notAdvertised(port: 5900))).isStatusLine, "the test pattern keeps its port")
let broken = present(snapshot(.advertising("AppShare on Studio Mac")), error: "Port 7455 is in use.")
check(!broken.isStatusLine && broken.header == "AppShare Couldn’t Start" && broken.glyph == .attention,
      "a startup error keeps the card")

print("status-text: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
