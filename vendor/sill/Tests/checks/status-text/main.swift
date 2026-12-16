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
             coordinator: Bool = true, session: SessionSummary? = nil) -> StatusPresentation {
    StatusText.present(snapshot: s, permissions: p, startupError: error, hasCoordinator: coordinator, session: session)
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
check(idle.subtitle == "Open AppShare on your device to connect.", "the guidance names AppShare, not Sill")
check(!StatusText.idleGuidance.contains("iPhone") && !StatusText.idleGuidance.contains("iPad"),
      "the guidance names no device: any device that runs AppShare can connect")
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

// MARK: The session, the device rows, and what stays whole

let deviceTokens = (0..<5).map { _ in NSObject() }
func device(_ name: String, recording: Bool = false, index: Int = 0) -> HostStatusSnapshot.Device {
    HostStatusSnapshot.Device(id: ObjectIdentifier(deviceTokens[index]), endpoint: "192.0.2.\(index + 1):52344",
                              name: name, fps: 60, frameAgeMs: 10, rttMs: 8, route: .wifi, recording: recording)
}
let mirror = present(snapshot(.advertising("AppShare on Studio Mac"), devices: [device("iPad (iPad14,1)")]),
                     session: SessionSummary(mode: .mirror, recipient: "iPad (iPad14,1)", authority: .controlling))
check(mirror.session?.title == "Full Screen Mirror", "the card names the session's mode")
check(mirror.session?.detail.contains("iPad") == true && mirror.session?.detail.contains("control") == true,
      "the card names the recipient and that it holds control")
check(!mirror.isStatusLine && NSHostingView(rootView: StatusCard(presentation: mirror)).fittingSize.height > 0,
      "a session keeps the card")
let sessionOnly = present(snapshot(.registering), session: SessionSummary(mode: .desktop, authority: .desktop))
check(!sessionOnly.isStatusLine && sessionOnly.subtitle == nil && sessionOnly.devices.isEmpty,
      "a session alone keeps the card: it is more than the header")
let viewOnly = present(snapshot(.advertising("AppShare on Studio Mac"), devices: [device("iPad (iPad14,1)")]),
                       session: SessionSummary(mode: .mirror, recipient: "iPad (iPad14,1)"))
check(viewOnly.session?.detail.contains("view") == true && viewOnly.session?.detail.contains("control") == false,
      "view-only says view, never control")
let sessionIdle = present(snapshot(.advertising("AppShare on Studio Mac")),
                          session: SessionSummary(mode: .mirror, recipient: "iPad (iPad14,1)"))
check(sessionIdle.subtitle != StatusText.idleGuidance, "a session hides the idle guidance: it is not idle")

// The authority is the grant's, never the mode's: a pending Terminal request has granted
// nothing, while an open Terminal does act on the Mac.
let terminalPending = present(snapshot(.advertising("AppShare on Studio Mac")),
                              session: SessionSummary(mode: .terminal, authority: .pending))
check(terminalPending.session?.title == "Opening Terminal", "a pending Terminal request says it is opening")
check(terminalPending.session?.detail.contains("access") == false,
      "a pending Terminal request claims no access")
let terminalOpen = present(snapshot(.advertising("AppShare on Studio Mac"), devices: [device("iPad (iPad14,1)")]),
                           session: SessionSummary(mode: .terminal, recipient: "iPad (iPad14,1)", authority: .terminalAccess))
check(terminalOpen.session?.detail.contains("Terminal access") == true, "an open Terminal says it has access")

// The generic pick hint belongs to a missing session: Terminal keeps its own row, and a recording
// warning keeps its line.
let terminalViewer = snapshot(.advertising("AppShare on Studio Mac"), devices: [device("iPad (iPad14,1)")])
let terminalPendingConnected = present(terminalViewer, session: SessionSummary(mode: .terminal, authority: .pending))
check(terminalPendingConnected.subtitle == nil && terminalOpen.subtitle == nil
      && present(snapshot(.advertising("AppShare on Studio Mac"), devices: [device("iPad (iPad14,1)", recording: true)])).subtitle
         == "iPad is recording the stream.",
      "pending and open Terminal do not ask to pick a window, and a recording keeps its line")

// The Mac's own approval says the Mac chooses; the device's picker says the viewer does.
let macChooser = present(terminalViewer, session: SessionSummary(mode: .choosing, authority: .pending))
let devicePicker = present(terminalViewer, session: SessionSummary(mode: .choosing))
check(macChooser.session?.detail == "Choose a window on this Mac to share it with the device."
      && devicePicker.session?.detail.contains("selecting what to share") == true,
      "a Mac-requested chooser and a device picker say who chooses")

// A window's grant says whether it carries control; the mode assumes nothing.
let windowViewing = present(snapshot(.advertising("AppShare on Studio Mac")),
                            session: SessionSummary(mode: .windowShare, recipient: "iPad (iPad14,1)"))
check(windowViewing.session?.detail.contains("view") == true && windowViewing.session?.detail.contains("control") == false,
      "a window grant without control is view-only")
let windowControlling = present(snapshot(.advertising("AppShare on Studio Mac")),
                                session: SessionSummary(mode: .windowShare, recipient: "iPad (iPad14,1)", authority: .controlling))
check(windowControlling.session?.detail.contains("view and control") == true,
      "a window grant with control says so")

// A virtual desktop is its own session, named as such, with its grant's authority.
let virtualViewing = present(snapshot(.advertising("AppShare on Studio Mac")),
                             session: SessionSummary(mode: .virtualDesktop, recipient: "iPad (iPad14,1)"))
check(virtualViewing.session?.title == "Virtual Desktop", "a virtual desktop is not called a window share")
check(virtualViewing.session?.detail.contains("view the virtual desktop") == true,
      "a virtual desktop without control is view-only")
let virtualControlling = present(snapshot(.advertising("AppShare on Studio Mac")),
                                 session: SessionSummary(mode: .virtualDesktop, recipient: "iPad (iPad14,1)", authority: .controlling))
check(virtualControlling.session?.detail.contains("view and control the virtual desktop") == true,
      "a virtual desktop grant with control says so")
let virtualStarting = present(snapshot(.advertising("AppShare on Studio Mac")),
                              session: SessionSummary(mode: .virtualDesktop, authority: .pending))
check(virtualStarting.session?.detail.contains("starting") == true, "a starting virtual desktop claims no viewer")

// The menu panel's own Virtual Desktop detail: the same pending/granted split, so a start in
// flight never reads as a verified display (Stop stays the panel's .sharing action).
check(VirtualDesktopPanelText.detail(recipient: nil) == "Starting a virtual desktop…",
      "a pending virtual desktop claims no verified display")
check(VirtualDesktopPanelText.detail(recipient: "iPad") == "Sharing a verified display with iPad",
      "a live virtual desktop grant names its recipient")
check(VirtualDesktopPanelText.isStarting(recipient: nil)
      && VirtualDesktopPanelText.detail(recipient: nil).hasPrefix("Starting")
      && !VirtualDesktopPanelText.isStarting(recipient: "iPad")
      && VirtualDesktopPanelText.detail(recipient: "iPad").hasPrefix("Sharing"),
      "a virtual desktop is starting until its grant names a viewer, then sharing")

// At most three device rows, the ones that matter first, then a count.
let many = snapshot(.advertising("AppShare on Studio Mac"), devices: [
    device("iPhone (iPhone17,1)", index: 0),
    device("iPad (iPad14,1)", index: 1),
    device("iPad Pro (iPad16,3)", recording: true, index: 2),
    device("iPad mini (iPad16,1)", index: 3),
    device("Pixel 9", index: 4),
])
let capped = present(many, session: SessionSummary(mode: .windowShare, recipient: "iPad (iPad14,1)"))
check(capped.devices.count == StatusText.maxDeviceRows && capped.moreDevices == 2, "three rows at most, the rest counted")
check(capped.devices[0].title == "iPad Pro (iPad16,3)", "a recording device leads")
check(capped.devices[1].title == "iPad (iPad14,1)", "then the session's own recipient")
check(capped.devices[2].title == "iPhone (iPhone17,1)", "then connection order")
let cappedCardHeight = NSHostingView(rootView: StatusCard(presentation: capped)).fittingSize.height
check(cappedCardHeight > 0 && cappedCardHeight < 260, "the capped card stays bounded (height \(cappedCardHeight))")

check(StatusText.deviceSymbol("iPad (iPad14,1)") == "ipad" && StatusText.deviceSymbol("iPhone (iPhone17,1)") == "iphone"
      && StatusText.deviceSymbol("MacBook Pro") == "macbook" && StatusText.deviceSymbol("Pixel 9") == "rectangle.on.rectangle",
      "the device symbol is the known one, else neutral")

// The full window title stays in the data; only the row's line truncates it.
var longStream = window
longStream.title = "Safari — Apple Developer Documentation: ScreenCaptureKit and a very long article title that keeps going"
let longSharing = present(snapshot(.advertising("AppShare on Studio Mac"), devices: [ipad], stream: longStream))
check(longSharing.source?.title == longStream.title, "a long window title stays whole for help and VoiceOver")
let longCard = NSHostingView(rootView: StatusCard(presentation: longSharing)).fittingSize
check(longCard.height > 0 && longCard.height <= 140, "a long title still fits the card's lines (height \(longCard.height))")
check(longCard.width <= StatusMenuMetrics.cardWidth, "the row truncates at layout instead of widening the card")

// VoiceOver's value adds the states worth hearing without opening the menu.
check(idle.accessibilityValue == nil, "nothing to add on an idle host")
check(present(snapshot(.advertising("AppShare on Studio Mac")), PermissionState(screenRecording: false, accessibility: true)).accessibilityValue == "Needs attention",
      "attention reaches the status item's value")
check(mirror.accessibilityValue == "Control active", "control reaches the status item's value")
check(present(snapshot(.advertising("AppShare on Studio Mac"), devices: [device("iPad (iPad14,1)", recording: true)])).accessibilityValue == "Recording",
      "recording reaches the status item's value")
check(terminalPending.accessibilityValue == nil, "a pending Terminal request is not control")
check(terminalOpen.accessibilityValue == "Control active", "an open Terminal is control")
check(virtualViewing.accessibilityValue == nil && windowViewing.accessibilityValue == nil,
      "view-only windows and virtual desktops are not control")
check(windowControlling.accessibilityValue == "Control active"
      && virtualControlling.accessibilityValue == "Control active",
      "a controlling window or virtual desktop is control")
let controlledRecording = present(snapshot(.advertising("AppShare on Studio Mac"), devices: [device("iPad (iPad14,1)", recording: true)]),
                                  session: SessionSummary(mode: .windowShare, recipient: "iPad (iPad14,1)", authority: .controlling))
check(controlledRecording.accessibilityValue == "Control active, Recording",
      "control and recording keep their order")

// An incoming file's line, which the open menu updates, and the token every action carries.
let receiving = IncomingFileSummary(phase: .receiving, token: UUID(), name: "Design Review.pdf",
                                    received: 2_500_000, size: 5_000_000)
check(receiving.percent == 50 && receiving.progress.contains("50%"), "receiving shows how much of how much")
check(receiving.progress.hasPrefix(IncomingFileSummary.bytes(2_500_000)), "receiving names the bytes received")
let saved = IncomingFileSummary(phase: .saved, token: receiving.token, name: "Design Review.pdf", folder: "/Users/me/Desktop")
check(saved.percent == nil && saved.token == receiving.token, "a saved receipt keeps the transfer token for Reveal and Dismiss")
check(IncomingFileSummary(phase: .receiving, token: UUID(), size: 0).percent == nil, "no size: no percentage")
let failedReceipt = IncomingFileSummary(phase: .failed, token: UUID(), message: "No space left on device.")
check(failedReceipt.percent == nil && failedReceipt.message == "No space left on device.", "a failure keeps its reason")

// Discovery's quiet checking row, and a recovery for each problem.
let checking = DiscoveryStatus(phase: .checking)
check(checking.title == "Checking Discovery…" && checking.checking && !checking.attention,
      "checking is a quiet disabled row")
check(DiscoveryStatus(phase: .discoverable).title == nil, "discoverable has no row")
for phase in [DiscoveryStatus.Phase.unavailable, .failed, .hostUnavailable, .firewall] {
    let row = DiscoveryStatus(phase: phase)
    check(row.title != nil && row.detail != nil && row.attention, "a discovery problem has a recovery: \(phase)")
}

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

// MARK: A capture start that failed: its own plain line, whatever the virtual display says

let startNote = "Screen capture didn’t start. Restart this Mac if it keeps happening."
var stalled = snapshot(.advertising("AppShare on Studio Mac"), devices: [ipad])
stalled.captureStartFailure = startNote
let stalledPresentation = present(stalled)
check(stalledPresentation.captureStartNote == startNote, "a failed capture start is its own line in the card")
check(stalledPresentation.subtitle?.contains("Screen capture") != true,
      "the capture start failure is not folded into the header's explanation")
check(!stalledPresentation.isStatusLine, "a capture start failure alone keeps the card")
let plainCard = NSHostingView(rootView: StatusCard(presentation: present(snapshot(.advertising("AppShare on Studio Mac"), devices: [ipad])))).fittingSize
let stalledCard = NSHostingView(rootView: StatusCard(presentation: stalledPresentation)).fittingSize
check(stalledCard.height > plainCard.height,
      "the card draws the capture start line (height \(stalledCard.height) over \(plainCard.height))")

var noDeviceStalled = HostStatusSnapshot()
noDeviceStalled.captureStartFailure = startNote
check(!present(noDeviceStalled, coordinator: false).isStatusLine,
      "a capture start failure is more than the header, with no device there")

// It is not the virtual display's: that line keeps its own field, and the source row never reads
// a capture start failure as "streamed where it is".
var staged = snapshot(.advertising("AppShare on Studio Mac"), devices: [ipad], stream: window)
staged.virtualDisplayOn = true
staged.lastStageFailure = "capture on the display failed"
check(present(staged).captureStartNote == nil, "a virtual display fallback is not a capture start failure")
var startOnly = staged
startOnly.lastStageFailure = nil
startOnly.captureStartFailure = startNote
check(present(startOnly).source?.detail?.contains("real window") == true
      && present(startOnly).source?.detail?.contains("Screen capture") == false,
      "the source row keeps the virtual display's own words, not the capture start's")
check(present(staged).source?.detail?.contains("capture on the display failed") == true,
      "the source row still says why the last window streamed where it is")

print("status-text: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
