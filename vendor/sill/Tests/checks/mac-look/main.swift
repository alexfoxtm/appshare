import AppKit
import Foundation
import SillHostCore
import StreamProtocol
import SwiftUI
import Vision

// Looks at every Mac window without running the app: each view is hosted in NSHostingView with
// fixture data and drawn into a PNG, light and dark (and, for the main states, increased
// contrast), with long names and the narrow menu. No server, no permissions, no real pairings.
// Alongside the pictures it checks what a look can check: every view keeps the width its window
// gives it, and a long name never widens one.
//
//   Tests/checks/mac-look/run.sh [OUTPUT-FOLDER]

let out = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? ".build/checks/mac-look/looks",
              isDirectory: true)
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

var drawn = 0
var widths: [String: CGFloat] = [:]
var failures: [String] = []
var families: [(name: String, entries: [(label: String, image: NSImage)])] = []
var ocrLog: [String] = []

/// What macOS's text recognition reads in a picture, and what that says about the drawing: text
/// cut off with an ellipsis, a line running into an edge, or two lines on top of each other.
@MainActor
func readText(_ rep: NSBitmapImageRep, _ name: String) {
    guard let cg = rep.cgImage else { return }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    let handler = VNImageRequestHandler(cgImage: cg, options: [:])
    do { try handler.perform([request]) } catch { fail("\(name): text recognition failed: \(error)"); return }
    let size = NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
    var boxes: [(text: String, rect: NSRect)] = []
    for observation in request.results ?? [] {
        guard let candidate = observation.topCandidates(1).first else { continue }
        let bb = observation.boundingBox
        // Vision's origin is bottom left; the picture is read from the top.
        let rect = NSRect(x: bb.minX * size.width, y: (1 - bb.maxY) * size.height,
                          width: bb.width * size.width, height: bb.height * size.height)
        boxes.append((candidate.string, rect))
        ocrLog.append("\(name)\t\(candidate.string)")
        if candidate.string.contains("…") || candidate.string.contains("...") {
            ocrLog.append("TRUNCATED \(name)\t\(candidate.string)")
        }
        if rect.maxX >= size.width - 1 || rect.minX <= 1 {
            ocrLog.append("AT EDGE \(name)\t\(candidate.string)")
        }
    }
    for i in boxes.indices {
        for j in boxes.indices where j > i {
            let overlap = boxes[i].rect.intersection(boxes[j].rect)
            let smaller = min(boxes[i].rect.width * boxes[i].rect.height, boxes[j].rect.width * boxes[j].rect.height)
            if smaller > 0, !overlap.isNull, overlap.width * overlap.height > 0.3 * smaller {
                ocrLog.append("OVERLAP \(name)\t\(boxes[i].text) | \(boxes[j].text)")
            }
        }
    }
}

func fail(_ what: String) { failures.append(what) }

@MainActor
func draw<V: View>(_ view: V, _ family: String, _ label: String,
                  appearance: NSAppearance.Name = .aqua) {
    let name = "\(family)-\(label)"
    let host = NSHostingView(rootView: view)
    host.appearance = NSAppearance(named: appearance)
    host.frame = NSRect(origin: .zero, size: host.fittingSize)
    host.layoutSubtreeIfNeeded()
    let size = host.bounds.size
    guard size.width > 0, size.height > 0,
          let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
        fail("\(name): nothing to draw")
        return
    }
    host.cacheDisplay(in: host.bounds, to: rep)
    readText(rep, name)
    guard let png = rep.representation(using: .png, properties: [:]) else {
        fail("\(name): no PNG")
        return
    }
    do { try png.write(to: out.appendingPathComponent(name + ".png")) } catch { fail("\(name): \(error)") }
    widths[name] = size.width
    let image = NSImage(size: size)
    image.addRepresentation(rep)
    if let index = families.firstIndex(where: { $0.name == family }) {
        families[index].entries.append((label, image))
    } else {
        families.append((family, [(label, image)]))
    }
    drawn += 1
}

@MainActor
func look<V: View>(_ view: V, _ family: String, _ label: String) {
    draw(view, family, label + "-light")
    draw(view, family, label + "-dark", appearance: .darkAqua)
}

@MainActor
func lookWithContrast<V: View>(_ view: V, _ family: String, _ label: String) {
    look(view, family, label)
    draw(view, family, label + "-hclight", appearance: .accessibilityHighContrastAqua)
    draw(view, family, label + "-hcdark", appearance: .accessibilityHighContrastDarkAqua)
}

/// A long name and a short one must take the same width: text truncates or wraps, never widens
/// the window.
func sameWidth(_ a: String, _ b: String) {
    guard let wa = widths[a], let wb = widths[b] else { return }
    if abs(wa - wb) > 0.5 { fail("width: \(a) is \(wa), \(b) is \(wb)") }
}

func exactly(_ name: String, _ want: CGFloat) {
    guard let w = widths[name] else { return }
    if abs(w - want) > 0.5 { fail("width: \(name) is \(w), want \(want)") }
}

/// 64 characters, as a device or window name can be.
func long(_ base: String) -> String {
    base.count >= 64 ? String(base.prefix(64)) : base + String(repeating: "·", count: 64 - base.count)
}

MainActor.assumeIsolated {
    let out = out

    // MARK: The menu card

    let tokens = (0..<6).map { _ in NSObject() }
    let allowed = PermissionState(screenRecording: true, accessibility: true)
    let noScreen = PermissionState(screenRecording: false, accessibility: true)
    func device(_ name: String, index: Int = 0, recording: Bool = false, fps: Int = 60) -> HostStatusSnapshot.Device {
        HostStatusSnapshot.Device(id: ObjectIdentifier(tokens[index]), endpoint: "192.0.2.\(index + 1):52344",
                                  name: name, fps: fps, frameAgeMs: 10, rttMs: 8, route: .wifi, recording: recording)
    }
    func snap(_ network: HostStatusSnapshot.Network, devices: [HostStatusSnapshot.Device] = [],
              stream: HostStatusSnapshot.Stream? = nil) -> HostStatusSnapshot {
        var s = HostStatusSnapshot()
        s.network = network
        s.remote = RemoteStatus()
        s.devices = devices
        s.stream = stream
        s.encodedFPS = stream == nil ? 0 : 118
        return s
    }
    func present(_ s: HostStatusSnapshot, _ p: PermissionState = allowed, error: String? = nil,
                 coordinator: Bool = true, session: SessionSummary? = nil) -> StatusPresentation {
        StatusText.present(snapshot: s, permissions: p, startupError: error, hasCoordinator: coordinator,
                           session: session, now: DebugHooks.previewNow)
    }
    @MainActor func card(_ p: StatusPresentation, _ family: String, _ label: String) {
        look(StatusCard(presentation: p).padding(.vertical, 4).background(Color(nsColor: .windowBackgroundColor)),
             family, label)
    }

    let window = HostStatusSnapshot.Stream(kind: .window, title: "Safari — Apple Developer Documentation: ScreenCaptureKit",
                                           width: 3024, height: 1898, fps: 120, mbps: 30,
                                           onVirtualDisplay: true, softwareEncoder: false)
    let idle = present(snap(.advertising("AppShare on Studio Mac")))
    let connected = present(snap(.advertising("AppShare on Studio Mac"), devices: [device("iPad (iPad14,1)")]))
    let streaming = present(snap(.advertising("AppShare on Studio Mac"), devices: [device("iPad (iPad14,1)")], stream: window))
    let denied = present(snap(.advertising("AppShare on Studio Mac")), noScreen)
    let many = present(snap(.advertising("AppShare on Studio Mac"), devices: [
        device("iPhone (iPhone17,1)", index: 0), device("iPad (iPad14,1)", index: 1),
        device("iPad Pro (iPad16,3)", index: 2, recording: true), device("iPad mini (iPad16,1)", index: 3),
        device("Pixel 9", index: 4),
    ]), session: SessionSummary(mode: .windowShare, recipient: "iPad (iPad14,1)"))
    let mirror = present(snap(.advertising("AppShare on Studio Mac"), devices: [device("iPad (iPad14,1)")]),
                         session: SessionSummary(mode: .mirror, recipient: "iPad (iPad14,1)", authority: .controlling))
    let longDevice = present(snap(.advertising("AppShare on Studio Mac"),
                                  devices: [device(long("iPad Pro 12.9-inch (6th generation)"), index: 0)], stream: window))
    var firewalled = snap(.advertising("AppShare on Studio Mac"))
    firewalled.firewall = .blocks(executable: "/Applications/AppShare.app/Contents/MacOS/AppShare", bundle: nil)
    let blocked = present(firewalled)
    var asked = snap(.advertising("AppShare on Studio Mac"))
    asked.remote?.pairingRequest = RemoteStatus.PairingRequest(name: "iPad (iPad14,1)", at: DebugHooks.previewNow, reason: "showing")
    let pairing = present(asked)
    card(idle, "card", "idle")
    card(connected, "card", "connected")
    card(streaming, "card", "streaming")
    card(denied, "card", "denied")
    card(many, "card", "many")
    card(mirror, "card", "mirror")
    card(longDevice, "card", "longname")
    lookWithContrast(StatusCard(presentation: streaming).padding(.vertical, 4)
        .background(Color(nsColor: .windowBackgroundColor)), "card", "streaming")
    // The narrow menu: a menu narrower than the card's 360 pt.
    look(StatusCard(presentation: streaming).frame(width: 300).clipped()
        .background(Color(nsColor: .windowBackgroundColor)), "card", "narrow")
    for name in ["card-idle-light", "card-longname-light"] { exactly(name, 360) }
    sameWidth("card-streaming-light", "card-longname-light")

    // MARK: The status panel

    @MainActor func panel(_ session: AppShareStatusPanel.Session,
               discovery: PermissionChecklist.Network? = nil,
               readiness: AppShareStatusPanel.Readiness? = nil,
               attention: [StatusPresentation.Attention] = [],
               canPair: Bool = true, networkState: String? = nil,
               recipients: [String] = [], transfer: FileTransferStatus = .init(),
               terminals: Int = 0, endProblem: Bool = false,
               incoming: IncomingFileStatus = .idle) -> AppShareStatusPanel {
        AppShareStatusPanel(session: session, localDiscovery: discovery, readiness: readiness,
                            attention: attention, canPair: canPair, networkState: networkState,
                            fileTransferRecipients: recipients, fileTransfer: transfer,
                            activeTerminalCount: terminals, terminalEndProblem: endProblem,
                            perform: { _ in }, dismiss: {}, showTools: {},
                            incoming: incoming)
    }
    @MainActor func show(_ panel: AppShareStatusPanel, _ label: String) { look(panel, "panel", label) }

    show(panel(.init(access: .pair, title: "No device connected")), "pair")
    show(panel(.init(access: .waiting, title: "No device connected",
                    detail: "Open this Mac in AppShare on a paired device."), readiness: .ready), "waiting")
    show(panel(.init(access: .ready, title: "Review iPad", symbol: "ipad.and.iphone"), readiness: .ready), "ready")
    show(panel(.init(access: .sharing, title: "Safari — Apple Developer", detail: "Sharing with Review iPad",
                    symbol: "macwindow"), readiness: .ready), "sharing")
    show(panel(.init(access: .choosing, title: "Window Request",
                    detail: "Choose a window on this Mac to share it with the device."), readiness: .ready), "choosing")
    show(panel(.init(access: .terminals, title: "2 Terminals",
                    detail: "Paired devices have Terminal sessions on this Mac.", symbol: "terminal"),
              terminals: 2), "terminals")
    show(panel(.init(access: .terminals, title: "Terminal", symbol: "terminal"), terminals: 1, endProblem: true), "terminal-problem")
    show(panel(.init(access: .signedInRemotely, title: "Screen Sharing Connected",
                    detail: "Apple Screen Sharing is connected while your device chooses an app.", symbol: "display")), "signed-in")
    show(panel(.init(access: .starting, title: "Virtual Desktop",
                    detail: "Starting a virtual desktop…", symbol: "display")), "starting")
    show(panel(.init(access: .finishing, title: "Finishing the Share…", symbol: "macwindow")), "finishing")
    show(panel(.init(access: .desktop, title: "Full Desktop Access",
                    detail: "Connected devices can view and control this Mac.", symbol: "display")), "desktop")
    show(panel(.init(access: .unavailable, title: "No Device Connected",
                    detail: "Open AppShare on your device to connect.")), "unavailable")
    show(panel(.init(access: .pair, title: "No device connected"), discovery: .failed, canPair: false), "discovery-failed")
    show(panel(.init(access: .pair, title: "No device connected"), readiness: .denied), "readiness-denied")
    show(panel(.init(access: .pair, title: "No device connected"), readiness: .unverified(.emptyCatalog)), "readiness-empty")
    show(panel(.init(access: .pair, title: "No device connected"), readiness: .checking), "readiness-checking")
    show(panel(.init(access: .pair, title: "No device connected"), attention: denied.attention, canPair: true), "attention")
    show(panel(.init(access: .pair, title: "No device connected"), attention: blocked.attention), "attention-blocked")
    show(panel(.init(access: .pair, title: "No device connected"), attention: pairing.attention), "attention-pairing")
    show(panel(.init(access: .ready, title: "Review iPad"), readiness: .ready,
               networkState: "Signed in · Pair away from home"), "network")
    show(panel(.init(access: .sharing, title: "Safari", detail: "Sharing with Review iPad",
                    notice: "The device can see this window but not control it.", symbol: "macwindow"),
              readiness: .ready), "notice")
    show(panel(.init(access: .ready, title: "Review iPad"), readiness: .ready, recipients: ["Review iPad", "iPad mini"]),
         "send-file")
    show(panel(.init(access: .ready, title: "Review iPad"), readiness: .ready,
               transfer: FileTransferStatus(phase: .sending(fileName: "Design Review.pdf", recipientName: "iPad (iPad14,1)",
                                                            sentBytes: 2_400_000, totalBytes: 5_920_002))), "transfer-sending")
    show(panel(.init(access: .ready, title: "Review iPad"), readiness: .ready,
               transfer: FileTransferStatus(phase: .waitingForAcceptance(fileName: "Design Review.pdf",
                                                                         recipientName: "iPad (iPad14,1)", size: 5_920_002))), "transfer-waiting")
    show(panel(.init(access: .ready, title: "Review iPad"), readiness: .ready,
               transfer: FileTransferStatus(phase: .completed(fileName: "Design Review.pdf", recipientName: "iPad (iPad14,1)"))), "transfer-done")
    show(panel(.init(access: .ready, title: "Review iPad"), readiness: .ready,
               transfer: FileTransferStatus(phase: .failed(fileName: "Design Review.pdf",
                                                           message: "The device stopped accepting data."))), "transfer-failed")
    let token = UUID()
    show(panel(.init(access: .ready, title: "Review iPad"), readiness: .ready,
               incoming: .receiving(token, name: "Design Review.pdf", received: 2_400_000, size: 5_920_002)), "incoming")
    show(panel(.init(access: .ready, title: "Review iPad"), readiness: .ready,
               incoming: .saved(token, URL(fileURLWithPath: "/Users/me/Desktop/Design Review.pdf"))), "incoming-saved")
    show(panel(.init(access: .ready, title: "Review iPad"), readiness: .ready,
               incoming: .failed(token, message: "No space left on device.")), "incoming-failed")
    show(panel(.init(access: .sharing, title: long("Safari — Apple Developer Documentation: ScreenCaptureKit"),
                    detail: long("Sharing with iPad Pro 12.9-inch (6th generation)"), symbol: "macwindow"),
               readiness: .ready), "longname")
    lookWithContrast(panel(.init(access: .ready, title: "Review iPad"), readiness: .ready), "panel", "ready")
    exactly("panel-pair-light", AppShareStatusPanel.width)
    sameWidth("panel-pair-light", "panel-longname-light")

    // MARK: The pairing window

    for sample in DebugHooks.pairingSamples() {
        let view = PairDeviceView(offer: sample.offer, status: sample.status, remoteAccess: sample.remoteAccess,
                                  actions: PairDeviceView.Actions(), macName: sample.macName,
                                  now: DebugHooks.previewNow)
            .environment(\.displayScale, 2)
            .background(Color(nsColor: .windowBackgroundColor))
        draw(view, "pairing", "\(sample.name)-light")
        draw(view, "pairing", "\(sample.name)-dark", appearance: .darkAqua)
    }
    if let sample = DebugHooks.pairingSamples().first(where: { $0.name == "waiting" }) {
        var comparing = sample.status
        comparing.pairing = .comparing(device: "iPad (iPad14,1)", code: "482913",
                                       expiresAt: DebugHooks.previewNow.addingTimeInterval(58),
                                       trusted: false, requestID: UUID())
        draw(PairDeviceView(offer: sample.offer, status: comparing, remoteAccess: true,
                            actions: PairDeviceView.Actions(), macName: sample.macName,
                            now: DebugHooks.previewNow)
            .environment(\.displayScale, 2).background(Color(nsColor: .windowBackgroundColor)),
             "pairing", "comparing-light")
        draw(PairDeviceView(offer: sample.offer, status: comparing, remoteAccess: true,
                            actions: PairDeviceView.Actions(), macName: sample.macName,
                            now: DebugHooks.previewNow)
            .environment(\.displayScale, 2).background(Color(nsColor: .windowBackgroundColor)),
             "pairing", "comparing-dark", appearance: .darkAqua)
        var down = sample.status
        down.listener = .portInUse(7455)
        draw(PairDeviceView(offer: sample.offer, status: down, remoteAccess: true,
                            actions: PairDeviceView.Actions(), macName: sample.macName,
                            now: DebugHooks.previewNow)
            .environment(\.displayScale, 2).background(Color(nsColor: .windowBackgroundColor)),
             "pairing", "door-down-light")
    }
    if let sample = DebugHooks.pairingSamples().first(where: { $0.name == "waiting" }) {
        draw(PairDeviceView(offer: sample.offer, status: sample.status, remoteAccess: sample.remoteAccess,
                            actions: PairDeviceView.Actions(), macName: long("Studio Mac"),
                            now: DebugHooks.previewNow)
            .environment(\.displayScale, 2).background(Color(nsColor: .windowBackgroundColor)),
             "pairing", "macname64-light")
        draw(PairDeviceView(offer: sample.offer, status: sample.status, remoteAccess: sample.remoteAccess,
                            actions: PairDeviceView.Actions(), macName: sample.macName,
                            now: DebugHooks.previewNow)
            .environment(\.displayScale, 2).background(Color(nsColor: .windowBackgroundColor)),
             "pairing", "waiting-hclight", appearance: .accessibilityHighContrastAqua)
        sameWidth("pairing-waiting-light", "pairing-macname64-light")
    }

    // MARK: The cable notice

    look(CableNoticeView(name: "iPad (iPad14,1)", actions: .init(), still: true)
        .background(Color(nsColor: .windowBackgroundColor)), "cable", "normal")
    look(CableNoticeView(name: long("iPad Pro 12.9-inch (6th generation)"),
                         actions: .init(), still: true)
        .background(Color(nsColor: .windowBackgroundColor)), "cable", "longname")
    sameWidth("cable-normal-light", "cable-longname-light")

    // MARK: The window chooser

    for ready in [true, false] {
        for longLabels in [false, true] {
            let state = (ready ? "ready" : "waiting") + (longLabels ? "-long" : "")
            look(ScopedShareWindow.preview(ready: ready, longLabels: longLabels)
                .background(Color(nsColor: .windowBackgroundColor)), "chooser", state)
        }
    }
    exactly("chooser-ready-light", 504)
    sameWidth("chooser-ready-light", "chooser-ready-long-light")

    // MARK: Settings

    let model = AppModel()
    let update = UpdatePolicy.Pane(line: "AppShare 0.7.0 is up to date.", canCheck: true)
    let permissions = PermissionChecklist(screenRecording: true, accessibility: true, network: .discoverable,
                                          clipboardEnabled: true, clipboardAllowed: true,
                                          removableVolumes: .allowed, automation: .allowed)
    for tab in SettingsTab.allCases {
        model.visibleSettingsTab = tab
        let pane = SettingsPane(tab: tab, model: model, previewUpdates: update,
                                previewClipboardAccess: .allowed,
                                previewFirewall: FirewallRule.Verdict.blocks(executable: "/Applications/AppShare.app/Contents/MacOS/AppShare", bundle: nil),
                                previewPermissions: permissions)
            .background(Color(nsColor: .windowBackgroundColor))
        look(pane, "settings", tab.rawValue)
    }
    model.visibleSettingsTab = .permissions
    look(SettingsPane(tab: .permissions, model: model,
                      previewPermissions: PermissionChecklist(network: .unavailable, clipboardEnabled: true,
                                                             removableVolumes: .denied, automation: .denied))
        .background(Color(nsColor: .windowBackgroundColor)), "settings", "permissions-missing")

    // The sections Settings is made of, in their states (the full panes above draw each once).
    for (name, access) in [("allowed", ClipboardPolicy.MacAccess.allowed), ("notasked", .notAsked),
                           ("asks", .asks), ("denied", .denied)] {
        look(Form {
            ClipboardSection(shareClipboard: .constant(true), images: .constant(true), access: access)
        }.formStyle(.grouped).frame(width: 520).background(Color(nsColor: .windowBackgroundColor)),
             "section", "clipboard-\(name)")
    }
    for (name, verdict) in [("blocks", FirewallRule.Verdict.blocks(executable: "/Applications/AppShare.app/Contents/MacOS/AppShare", bundle: nil)),
                            ("blocksall", .blocksAll), ("unknown", .unknown("The firewall’s rules could not be read."))] {
        look(Form { FirewallSection(verdict: verdict) }
            .formStyle(.grouped).frame(width: 520).background(Color(nsColor: .windowBackgroundColor)),
             "section", "firewall-\(name)")
    }
    for sample in DebugHooks.updatePaneSamples().prefix(4) {
        look(Form { UpdatesSection(pane: sample.pane, automatic: .constant(sample.automatic)) }
            .formStyle(.grouped).frame(width: 520).background(Color(nsColor: .windowBackgroundColor)),
             "section", "updates-\(sample.name)")
    }
    look(Form {
        Section {
            Footnote("The caption line under a control, as System Settings sets it.")
            Warning("A problem line, with its triangle.")
        }
    }.formStyle(.grouped).frame(width: 520).background(Color(nsColor: .windowBackgroundColor)),
         "section", "words")

    // MARK: Contact sheets, one per family

    for family in families {
        let width = family.entries.map(\.image.size.width).max() ?? 0
        let caption: CGFloat = 18
        let gap: CGFloat = 10
        let height = family.entries.reduce(CGFloat(0)) { $0 + caption + $1.image.size.height + gap }
        guard width > 0, height > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width + 20),
                                         pixelsHigh: Int(height + 10), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else {
            fail("sheet \(family.name): no bitmap")
            continue
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(calibratedWhite: 0.55, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width + 20, height: height + 10).fill()
        var y = height + 4
        for entry in family.entries {
            y -= caption
            (entry.label as NSString).draw(at: NSPoint(x: 10, y: y + 3),
                                          withAttributes: [.font: NSFont.systemFont(ofSize: 11),
                                                           .foregroundColor: NSColor.white])
            y -= entry.image.size.height
            entry.image.draw(in: NSRect(x: 10, y: y, width: entry.image.size.width, height: entry.image.size.height))
            y -= gap
        }
        NSGraphicsContext.restoreGraphicsState()
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: out.appendingPathComponent("\(family.name)-sheet.png"))
        } else {
            fail("sheet \(family.name): no PNG")
        }
    }
}

try? ocrLog.joined(separator: "\n").write(to: out.appendingPathComponent("ocr.txt"), atomically: true, encoding: .utf8)
for failure in failures { print("FAIL \(failure)") }
print("mac-look: \(drawn) pictures, \(failures.count) failures, in \(out.path)")
exit(failures.isEmpty ? 0 : 1)
