import AppKit
import Foundation
import SwiftUI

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

// MARK: Idle: the header and its one guidance line

let idle = present(snapshot(.advertising("AppShare on Studio Mac")))
check(idle.header == "No Device Connected", "idle says no device is connected")
check(idle.subtitle == StatusText.idleGuidance, "idle says what to open on the device")
check(idle.subtitle == "Open AppShare on your iPhone or iPad to connect.", "the guidance names AppShare, not Sill")
check(idle.source == nil && idle.devices.isEmpty && !idle.isStatusLine, "idle is the card, not the status line")
check(idle.advertisedName == "AppShare on Studio Mac", "the name devices find this Mac by stays with the presentation")
check(idle.tooltip == "AppShare — No Device Connected" && idle.accessibilityLabel == "AppShare, No Device Connected",
      "the status item's tooltip and VoiceOver label say the header")
check(idle.glyph == .idle, "idle keeps the idle glyph")

// The card the menu hosts, measured: one header line and one guidance line, not the old tall block.
let idleCardHeight = NSHostingView(rootView: StatusCard(presentation: idle)).fittingSize.height
check(idleCardHeight > 0 && idleCardHeight <= 60, "the idle card stays one compact line (height \(idleCardHeight))")

let registering = present(snapshot(.registering))
check(registering.header == "Starting…" && registering.isStatusLine && registering.subtitle == nil,
      "registering on the network is a status line, without guidance")
check(StatusText.statusLineHelp(registering) == nil, "no help tag before devices can find this Mac")
check(present(snapshot(.starting)).isStatusLine && present(HostStatusSnapshot(), coordinator: false).isStatusLine,
      "starting is a status line")

// Attention wins over the guidance: a warning is never pushed under an idle line.
let noAccessibility = present(snapshot(.advertising("AppShare on Studio Mac")), PermissionState(screenRecording: true, accessibility: false))
check(noAccessibility.isStatusLine && noAccessibility.subtitle == nil && noAccessibility.attention.contains { $0.action == .allowAccessibility },
      "idle without Accessibility keeps the line and its actionable warning, no guidance")
check(StatusText.statusLineHelp(noAccessibility) == "Devices find this Mac as “AppShare on Studio Mac”.",
      "an attention status line keeps the discoverable name on its help tag")

var firewalled = snapshot(.advertising("AppShare on Studio Mac"))
firewalled.firewall = .blocks(executable: "/Applications/AppShare.app/Contents/MacOS/AppShare", bundle: nil)
let blocked = present(firewalled)
check(blocked.subtitle == nil && blocked.attention.contains { $0.action == .showConnection },
      "a firewall that blocks devices keeps its warning, no guidance")

var asked = snapshot(.advertising("AppShare on Studio Mac"))
asked.remote?.pairingRequest = RemoteStatus.PairingRequest(name: "iPad (iPad14,1)", at: Date(), reason: "showing")
let pairing = present(asked)
check(pairing.subtitle == nil && pairing.attention.contains { $0.title == "iPad Wants to Pair" },
      "a device waiting to pair keeps its warning, no guidance")

var busy = snapshot(.advertising("AppShare on Studio Mac"))
busy.softwareEncoder = true
let busyEncoder = present(busy)
check(busyEncoder.subtitle == nil && busyEncoder.attention.contains { $0.title == "Hardware Encoder Busy" },
      "an encoder warning keeps its warning, no guidance")


// MARK: Everything else keeps the card

let connected = present(snapshot(.advertising("AppShare on Studio Mac"), devices: [ipad]))
check(!connected.isStatusLine && connected.header == "iPad Connected", "a connected device gets the card")
check(connected.subtitle == "Pick a window on the device to start streaming.", "the card says what to do next")
check(connected.subtitle != StatusText.idleGuidance, "a connected device hides the idle guidance")
check(connected.devices.first?.title == "iPad (iPad14,1)" && connected.devices.first?.detail?.contains("118 fps") == true,
      "the card keeps the device's row and its numbers")
check(connected.glyph == .connected, "a connected device with no stream keeps the connected glyph")

let restarting = present(snapshot(.starting, devices: [ipad]))
check(restarting.header == "Starting…" && restarting.subtitle == nil && !restarting.isStatusLine
      && restarting.devices.count == 1, "a device still connected while the network starts again keeps its row in the card")

let streaming = present(snapshot(.advertising("AppShare on Studio Mac"), devices: [ipad], stream: window))
check(!streaming.isStatusLine && streaming.header == "Streaming to iPad", "streaming gets the card")
check(streaming.source?.title == "Safari — Apple Developer" && streaming.source?.detail?.contains("3024×1898") == true,
      "the card keeps what streams")
check(streaming.glyph == .streaming, "a stream keeps the streaming glyph")

// A scoped share publishes to one recipient while another device stays connected: the headline
// names the recipient, and the card still lists every connected device.
let iphoneToken = NSObject()
let iphone = HostStatusSnapshot.Device(id: ObjectIdentifier(iphoneToken), endpoint: "192.0.2.44:52345", name: "iPhone (iPhone17,2)",
                                       fps: 60, frameAgeMs: 12, rttMs: 9, route: .wifi)
let broadcast = present(snapshot(.advertising("AppShare on Studio Mac"), devices: [ipad, iphone], stream: window))
check(broadcast.header == "Streaming to 2 Devices", "a stream with no single recipient still counts every device")
var scopedTwo = snapshot(.advertising("AppShare on Studio Mac"), devices: [ipad, iphone], stream: window)
scopedTwo.streamRecipient = ObjectIdentifier(token)
let scoped = present(scopedTwo)
check(scoped.header == "Streaming to iPad", "a scoped stream names its one recipient, not every connected device")
check(scoped.devices.count == 2, "the card still lists every connected device beside the recipient")
check(scoped.source?.title == "Safari — Apple Developer", "the recipient's card keeps what streams")
var recipientGone = snapshot(.advertising("AppShare on Studio Mac"), devices: [iphone], stream: window)
recipientGone.streamRecipient = ObjectIdentifier(token)
check(present(recipientGone).header == "Streaming to Paired device",
      "a scoped stream whose recipient left the list still names one recipient")
let blockedStream = present(snapshot(.advertising("AppShare on Studio Mac"), devices: [ipad], stream: window),
                            PermissionState(screenRecording: false, accessibility: true))
check(blockedStream.glyph == .attention, "attention wins over streaming")

var offConsole = snapshot(.advertising("AppShare on Studio Mac"), devices: [ipad], stream: window)
offConsole.offConsoleView = true
check(present(offConsole).subtitle == StatusText.offConsoleViewSubtitle, "the off-console view keeps its explanation")
check(present(offConsole).glyph == .streaming, "the off-console view keeps the streaming glyph: it is a subtitle, not a state")

var offConsoleConnected = snapshot(.advertising("AppShare on Studio Mac"), devices: [ipad])
offConsoleConnected.offConsoleView = true
check(present(offConsoleConnected).glyph == .connected,
      "the off-console view with a connected device and no stream keeps the connected glyph")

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
