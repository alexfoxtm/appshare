import Foundation
import SillHostCore
import StreamProtocol

/// The live session as the card names it: what AppShare is doing, with whom, and who holds
/// input authority right now. The menu bar app makes it from the coordinator's live state,
/// which the host's snapshot does not carry; the status-text check builds it directly.
struct SessionSummary: Equatable {
    enum Mode: Equatable { case windowShare, virtualDesktop, mirror, terminal, desktop, choosing, remoteSignIn, finishing }
    /// Who may act on this Mac right now, as far as the Mac knows: a request that is only pending
    /// has granted nothing, a viewer of a shared window is only known to view, and a grant says
    /// whether input control is held.
    enum Authority: Equatable { case pending, viewing, controlling, terminalAccess, desktop }

    var mode: Mode
    var recipient: String?
    var authority: Authority = .viewing

    /// Whether the grant behind this authority lets the device act on this Mac (input control, a
    /// Terminal shell, desktop access). A pending request has not been granted anything yet, so
    /// VoiceOver must not announce control for it.
    var actsOnMac: Bool {
        switch authority {
        case .controlling, .terminalAccess, .desktop: true
        case .pending, .viewing: false
        }
    }

    var title: String {
        switch (mode, authority) {
        case (.terminal, .pending): "Opening Terminal"
        case (.windowShare, _): "Window Share"
        case (.virtualDesktop, _): "Virtual Desktop"
        case (.mirror, _): "Full Screen Mirror"
        case (.terminal, _): "Terminal"
        case (.desktop, _): "Full Desktop Access"
        case (.choosing, _): "Choosing What to Share"
        case (.remoteSignIn, _): "Remote Sign-In"
        case (.finishing, _): "Finishing the Share"
        }
    }

    var symbol: String {
        switch mode {
        case .windowShare, .choosing, .finishing: "macwindow"
        case .virtualDesktop, .mirror, .remoteSignIn: "display"
        case .terminal: "terminal"
        case .desktop: "menubar.dock.rectangle"
        }
    }

    /// The mode's one line: who it is with, and what they can do (the authority).
    var detail: String {
        let who = recipient.map(StatusText.shortName) ?? "A device"
        switch (mode, authority) {
        case (.terminal, .pending): return "\(who) is opening Terminal on this Mac."
        case (.mirror, .controlling): return "\(who) can view and control this display."
        case (.mirror, _): return "\(who) can view this display."
        case (.terminal, _): return "\(who) has Terminal access on this Mac."
        case (.desktop, _): return "Connected devices can view and control this Mac."
        // The single-window approval is the Mac's choice, not the device's: the device asked and
        // has been granted nothing yet.
        case (.choosing, .pending): return "Choose a window on this Mac to share it with the device."
        case (.choosing, _): return "\(who) is selecting what to share."
        case (.remoteSignIn, _): return "Apple Screen Sharing is connected while your device chooses an app."
        case (.finishing, _): return "The share is ending."
        case (.virtualDesktop, .pending): return "\(who) is starting a virtual desktop."
        case (.virtualDesktop, .controlling): return "\(who) can view and control the virtual desktop."
        case (.virtualDesktop, _): return "\(who) can view the virtual desktop."
        case (.windowShare, .controlling): return "\(who) can view and control the shared window."
        case (.windowShare, _): return "\(who) can view the shared window."
        }
    }
}

/// One incoming file as the menu shows it. The menu bar app makes it from the host's
/// IncomingFileStatus; the status-text check builds the same values from plain numbers.
struct IncomingFileSummary: Equatable {
    enum Phase: Equatable { case receiving, saved, failed }
    var phase: Phase
    /// The transfer's own token: every action the menu offers carries it, so a click can only
    /// act on the transfer it was built for.
    var token: UUID
    var name = ""
    /// Where a saved file is, or why it could not be saved.
    var folder: String?
    var message: String?
    var received: UInt64 = 0
    var size: UInt64 = 0

    var percent: Int? {
        guard phase == .receiving, size > 0 else { return nil }
        return Int((Double(min(received, size)) / Double(size) * 100).rounded(.down))
    }

    /// "12 MB of 30 MB (40%)": the receiving row's line, which the open menu updates.
    var progress: String {
        let line = "\(Self.bytes(received)) of \(Self.bytes(size))"
        return percent.map { "\(line) (\($0)%)" } ?? line
    }

    static func bytes(_ count: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(min(count, UInt64(Int64.max))), countStyle: .file)
    }
}

/// Discovery as the menu's recovery row says it: whether devices can find this Mac, and the one
/// step that helps when they can't. Made from PermissionChecklist.Network by the menu bar app.
struct DiscoveryStatus: Equatable {
    enum Phase: Equatable { case checking, discoverable, unavailable, failed, hostUnavailable, firewall }
    var phase: Phase

    var title: String? {
        switch phase {
        case .checking: "Checking Discovery…"
        case .discoverable: nil
        case .unavailable: "Open Local Network Settings…"
        case .failed, .hostUnavailable: "Open Connection Settings…"
        case .firewall: "Open Firewall Settings…"
        }
    }

    var detail: String? {
        switch phase {
        case .checking, .discoverable: nil
        case .unavailable: "Check AppShare’s Local Network access, then try again."
        case .failed: "Discovery stopped. Check the network, then quit and reopen AppShare."
        case .hostUnavailable: "See what keeps devices from finding this Mac."
        case .firewall: "The firewall is blocking connections to AppShare."
        }
    }

    /// The row is a warning only when something is wrong; checking is quiet news.
    var attention: Bool { phase != .checking && phase != .discoverable }
    var checking: Bool { phase == .checking }
}

/// Everything the status item, its card and its menu say, as plain values. Made by
/// `StatusText.present` from the host's snapshot, so the same words appear in the menu, the
/// tooltip, the log's "Status:" lines and the previews.
struct StatusPresentation: Equatable {
    /// A line with a symbol: the stream's source, or one device.
    struct Row: Equatable, Identifiable {
        var id: String
        var symbol: String
        var title: String
        var detail: String?
    }

    /// Something that needs the user, marked with a warning symbol in the menu.
    struct Attention: Equatable, Identifiable {
        enum Action: Equatable {
            case allowScreenRecording, allowAccessibility, showRemoteAccess, showDevices
            /// Settings › Connection, where the macOS firewall's line has the command that unblocks AppShare.
            case showConnection
            /// "‹device› Wants to Pair": its window forward while it shows the code (`showing`), else
            /// a window opened on the Mac, asked by that device (its paired-style name).
            case pairingRequest(name: String, showing: Bool)
            case none
        }
        var title: String
        var subtitle: String
        var action: Action
        var id: String { title }
    }

    var glyph: StatusGlyph.State
    var header: String
    var subtitle: String?
    /// The live session's mode, recipient and authority, when one is under way.
    var session: SessionSummary?
    var source: Row?
    /// The rows the card shows: at most `StatusText.maxDeviceRows`, the most relevant first.
    var devices: [Row]
    /// Devices left out of `devices`; the menu's Devices… has them all.
    var moreDevices = 0
    var attention: [Attention]
    /// Under the menu's Virtual Display item.
    var virtualDisplayNote: String
    /// One plain line under the header when the last capture start failed (the host's
    /// `captureStartFailure`): what happened, and what to do. Gone when a start succeeds.
    var captureStartNote: String?
    var tooltip: String
    var accessibilityLabel: String
    /// What VoiceOver adds to the label: attention, control, recording, when each applies.
    var accessibilityValue: String?
    /// The name devices see this Mac as, once Bonjour has registered it.
    var advertisedName: String?
    /// Under the menu's Remote Access… item: "Off", "On · Tailscale"… Nil on a host without
    /// remote access (no item then).
    var remoteAccessNote: String?
    /// Pair Device… can open a pairing window (the Mac has an identity).
    var canPair = false
    /// Every connected device is away from home, so the away quality is the target: the menu's
    /// Quality subtitle says so (docs/remote-bundle-plan.md §5.7).
    var away = false

    /// Nothing to say beyond the header (starting, or an attention state with only its warning):
    /// the menu shows it as one ordinary disabled item instead of the card.
    var isStatusLine: Bool { subtitle == nil && session == nil && source == nil && devices.isEmpty && moreDevices == 0 && captureStartNote == nil }
}

/// Whether AppShare holds its two permissions, as last read.
struct PermissionState: Equatable {
    var screenRecording: Bool
    var accessibility: Bool
}

/// The status copy. Title case in menus, sentence case in explanations, typographic quotes.
enum StatusText {
    /// How long the menu says a device needs AppShare updated after the home door refused one
    /// of its plain connections (docs/home-pairing-plan.md §6.4).
    static let olderDeviceShownFor: TimeInterval = 600

    /// The idle card's one line: what to open on the device while this Mac waits, visible, with
    /// nothing else to say. Device-neutral (any device that runs AppShare), and short enough for
    /// one line at the card's width.
    static let idleGuidance = "Open AppShare on your device to connect."

    /// The card lists at most this many devices; the rest are a count, and the menu's Devices….
    static let maxDeviceRows = 3

    /// `session`: the live session (mode, recipient, authority), made by the menu bar app.
    /// `now`: the clock the menu's items that last a while are judged by (fixed in the previews).
    static func present(snapshot s: HostStatusSnapshot, permissions: PermissionState,
                        startupError: String?, hasCoordinator: Bool,
                        session: SessionSummary? = nil, now: Date = Date()) -> StatusPresentation {
        let (header, explanation) = headline(s, permissions, startupError, hasCoordinator, session)
        // A device recording the stream (#284) is said first, whatever else the headline says (test
        // pattern mode and Screen Recording off included): the one thing #284 asks the Mac to say.
        let notes = [recordingSubtitle(s), explanation].compactMap { $0 }

        var attention: [StatusPresentation.Attention] = []
        if !permissions.screenRecording {
            attention.append(.init(title: "Allow Screen Recording…", subtitle: "Needed to show your windows on your devices.",
                                   action: .allowScreenRecording))
        }
        if !permissions.accessibility {
            attention.append(.init(title: "Allow Accessibility…", subtitle: "Devices can watch but not click or type.",
                                   action: .allowAccessibility))
        }
        // Kept to one line no wider than the rest of the menu: a menu item's subtitle does not wrap.
        if s.softwareEncoder, s.hardwareEncoderStuck {
            attention.append(.init(title: "Hardware Encoder Stuck",
                                   subtitle: "Streaming with the software encoder, up to 60 fps. Restarting the Mac fixes this.",
                                   action: .none))
        } else if s.softwareEncoder {
            attention.append(.init(title: "Hardware Encoder Busy",
                                   subtitle: "Streaming with the software encoder, up to 60 fps, until it is free again.",
                                   action: .none))
        }
        let remotePortTaken = remotePortInUse(s.remote)
        if let port = remotePortTaken {
            attention.append(.init(title: "Remote Access Can’t Start", subtitle: "Port \(port) is in use by another app.",
                                   action: .showRemoteAccess))
        }
        // Pairing at home (docs/home-pairing-plan.md §6.4).
        let request = pairingRequest(s.remote, now: now)
        if let request { attention.append(request) }
        if let at = s.remote?.olderDeviceAt, now.timeIntervalSince(at) < olderDeviceShownFor {
            attention.append(.init(title: "A Device Needs an AppShare Update", subtitle: "It tried to connect with an older version.",
                                   action: .none))
        }
        let homeDoorClosed = homeDoorUnavailable(s.remote)
        if homeDoorClosed {
            attention.append(.init(title: "Devices Can’t Connect", subtitle: "AppShare couldn’t use its key in your keychain.",
                                   action: .showDevices))
        }
        // The macOS firewall blocks AppShare (FirewallRule): its line and command are in Settings › Connection.
        // Not beside the keychain's: with no home door there is nothing for the firewall to block.
        let firewallBlocks = !homeDoorClosed ? s.firewall.flatMap(FirewallRule.Copy.menuSubtitle) : nil
        if let firewallBlocks {
            attention.append(.init(title: "Devices Can’t Connect", subtitle: firewallBlocks, action: .showConnection))
        }

        // The idle card's one line: what to open on the device. Only while nothing needs attention,
        // so a warning is never pushed under it.
        var subtitle = notes.isEmpty ? nil : notes.joined(separator: " ")
        if notes.isEmpty, attention.isEmpty, session == nil, hasCoordinator, idleAndDiscoverable(s) { subtitle = idleGuidance }

        // The attention glyph means "AppShare needs you". The test pattern needs no permission. A device
        // waiting to pair, a closed home door and a firewall that blocks AppShare need the user too; an
        // older device is only news.
        let glyph: StatusGlyph.State
        if startupError != nil || isFailed(s.network) || remotePortTaken != nil || request != nil || homeDoorClosed
            || firewallBlocks != nil || s.terminalAccessHint != nil
            || (!s.synthetic && !(permissions.screenRecording && permissions.accessibility)) {
            glyph = .attention
        } else if s.stream != nil {
            glyph = .streaming
        } else if !s.devices.isEmpty {
            glyph = .connected
        } else {
            glyph = .idle
        }

        var name: String?
        if case .advertising(let n) = s.network { name = n }

        // The card shows the few that matter (a recording or controlling device first) and a
        // count; the menu's Devices… has every row.
        let ordered = orderedDevices(s.devices, session: session)
        let shown = Array(ordered.prefix(maxDeviceRows))

        return StatusPresentation(glyph: glyph, header: header, subtitle: subtitle,
                                  session: session, source: sourceRow(s),
                                  devices: shown.map(deviceRow), moreDevices: ordered.count - shown.count,
                                  attention: attention,
                                  virtualDisplayNote: virtualDisplayNote(s),
                                  captureStartNote: s.captureStartFailure,
                                  tooltip: "AppShare — \(header)", accessibilityLabel: "AppShare, \(header)",
                                  accessibilityValue: accessibilityValue(glyph: glyph, session: session,
                                                                          recording: s.devices.contains(where: \.recording)),
                                  advertisedName: name, remoteAccessNote: remoteAccessNote(s.remote),
                                  canPair: s.remote.map { $0.identityProblem == nil } ?? false, away: s.away)
    }

    /// What VoiceOver adds to the status item's label: the three states worth hearing without
    /// opening the menu. Control is said only for an authority a real grant carries; a pending
    /// request says nothing it has not been granted.
    static func accessibilityValue(glyph: StatusGlyph.State, session: SessionSummary?, recording: Bool) -> String? {
        var parts: [String] = []
        if glyph == .attention { parts.append("Needs attention") }
        if session?.actsOnMac == true { parts.append("Control active") }
        if recording { parts.append("Recording") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// "‹device› Wants to Pair", for 5 minutes after a device's ask (the host ends it sooner: when the
    /// window showing its code closes, and when that device pairs): "A code is showing." while that
    /// window is up, "Click to show a code." when the ask limits kept one from opening, the unlock
    /// line when this Mac was locked. Sentences with a full stop, as every attention subtitle is.
    /// Never for an ask from this Mac itself (the host sets none).
    private static func pairingRequest(_ r: RemoteStatus?, now: Date) -> StatusPresentation.Attention? {
        guard let request = r?.pairingRequest, now.timeIntervalSince(request.at) < RemoteStatus.PairingRequest.shownFor else { return nil }
        let short = shortName(request.name)
        let subtitle: String
        switch request.reason {
        case "showing": subtitle = "A code is showing."
        case "locked": subtitle = "Unlock this Mac, then tap it on the \(short) again."
        default: subtitle = "Click to show a code."
        }
        return .init(title: "\(short) Wants to Pair", subtitle: subtitle,
                     action: .pairingRequest(name: request.name, showing: request.reason == "showing"))
    }

    /// The home door has no listener: the identity (its key, the trust list) could not be used.
    private static func homeDoorUnavailable(_ r: RemoteStatus?) -> Bool {
        if case .unavailable? = r?.homeDoor { return true }
        return false
    }

    /// The remote door's port while Remote Access is on and another app holds that port.
    private static func remotePortInUse(_ r: RemoteStatus?) -> Int? {
        guard let r, r.remoteAccess, r.identityProblem == nil, case .portInUse(let port) = r.listener else { return nil }
        return port
    }

    /// The Remote Access… item's subtitle: "Off", "On · Tailscale", "On · Tailscale and the
    /// internet", "On · no VPN on this Mac", "Port 7455 is in use" or "Unavailable: the keychain
    /// couldn’t be used".
    static func remoteAccessNote(_ r: RemoteStatus?) -> String? {
        guard let r else { return nil }
        if r.identityProblem != nil { return "Unavailable: the keychain couldn’t be used" }
        guard r.remoteAccess else { return "Off" }
        switch r.listener {
        case .portInUse(let port): return "Port \(port) is in use"
        case .failed: return "Couldn’t start; trying again"
        case .off, .listening: break
        }
        var ways: [String] = []
        for a in r.addresses where a.kind == MacAddress.vpn && !ways.contains(a.via) { ways.append(a.via) }
        if r.internetAccess { ways.append("the internet") }
        guard let last = ways.last else { return "On · no VPN on this Mac" }
        return "On · " + (ways.count == 1 ? last : ways.dropLast().joined(separator: ", ") + " and " + last)
    }

    /// The header and its explanation; the first match wins.
    private static func headline(_ s: HostStatusSnapshot, _ permissions: PermissionState, _ startupError: String?,
                                 _ hasCoordinator: Bool, _ session: SessionSummary?) -> (String, String?) {
        if let startupError { return ("AppShare Couldn’t Start", startupError) }
        if !hasCoordinator { return ("Starting…", nil) }
        // The closed listener admits no devices and has no Bonjour registration.
        if homeDoorUnavailable(s.remote) {
            let reason = s.remote?.identityProblem ?? "AppShare couldn’t use its key in your keychain."
            return ("Not Visible on the Network",
                    "\(reason) If macOS asks, choose Always Allow. To retry after a denial, quit and reopen AppShare.")
        }
        switch s.network {
        case .starting:
            return ("Starting…", nil)
        case .failed(let error):
            return ("Not Visible on the Network", "\(error). Quit and reopen AppShare to try again.")
        case .waiting:
            return ("Waiting for the Network",
                    "Devices can find this Mac in AppShare once it is on Wi-Fi or Ethernet and Local Network access is allowed.")
        case .notAdvertised(let port):
            return ("Test Pattern Mode", "Not advertised; test clients connect to port \(port).")
        case .registering, .advertising:
            break
        }
        if !permissions.screenRecording {
            return ("Screen Recording Is Off", "Devices can connect but can’t see any windows.")
        }
        let count = s.devices.count
        if count > 0 {
            let who = count == 1 ? (s.devices[0].name.map(shortName) ?? "a Device") : "\(count) Devices"
            // The off-console view (docs/off-console-plan.md): what the devices see is not this Mac's screen.
            if s.stream != nil { return ("Streaming to \(who)", s.offConsoleView ? offConsoleViewSubtitle : nil) }
            let connected = count == 1 ? (s.devices[0].name.map(shortName) ?? "Device") : "\(count) Devices"
            // A device recording says so instead of "Pick a window…" (`present` puts it first), and a
            // live session (Terminal, mirror, a Mac-side window choice) has its own row to explain
            // the next step: only a connected viewer with nothing under way is asked to pick.
            let pick = session == nil && recordingSubtitle(s) == nil
                ? "Pick a window on the device to start streaming." : nil
            return ("\(connected) Connected", s.offConsoleView ? offConsoleViewSubtitle : pick)
        }
        // Idle: the header here, and `present` adds the card's guidance line while nothing needs
        // attention. The name devices find this Mac by is in the Pair Device window.
        if case .advertising = s.network { return ("No Device Connected", nil) }
        return ("Starting…", nil)
    }

    /// Nothing connected or streaming, and the network advertising this Mac: the idle card's state,
    /// where the guidance line belongs.
    private static func idleAndDiscoverable(_ s: HostStatusSnapshot) -> Bool {
        guard s.devices.isEmpty, s.stream == nil else { return false }
        if case .advertising = s.network { return true }
        return false
    }

    /// The status line's help tag (its tooltip, and VoiceOver's help) while devices can find this Mac.
    static func statusLineHelp(_ p: StatusPresentation) -> String? {
        p.advertisedName.map { "Devices find this Mac as “\($0)”." }
    }

    /// Under the header while the off-console view applies (HostStatusSnapshot.offConsoleView).
    static let offConsoleViewSubtitle = "Another user is on this Mac’s screen. Devices see this account, and can’t click or type in it."

    /// Under the header while devices record the stream (#284; their reports, `Device.recording`):
    /// "iPad is recording the stream.", "2 devices are recording the stream."; nil while none does.
    /// A courtesy (RecordingNotice): AppShare shows it and forbids nothing.
    static func recordingSubtitle(_ s: HostStatusSnapshot) -> String? {
        let recording = s.devices.filter(\.recording)
        switch recording.count {
        case 0: return nil
        case 1: return "\(recording[0].name.map(shortName) ?? "A device") is recording the stream."
        default: return "\(recording.count) devices are recording the stream."
        }
    }

    private static func isFailed(_ n: HostStatusSnapshot.Network) -> Bool {
        if case .failed = n { return true }
        return false
    }

    /// "iPad" from "iPad (iPad14,1)".
    static func shortName(_ device: String) -> String {
        let name = device.components(separatedBy: " (").first ?? device
        return name.isEmpty ? device : name
    }

    /// What streams: "Safari — Apple Developer" over "3024×1898 · 118 of 120 fps · 30 Mbps" (a still
    /// picture: "120 fps, still"), and with one device, how it is connected: "… · 30 Mbps · Wi-Fi".
    /// With two or more, each device's own row says it. "· sound" ends it while a device gets the
    /// Mac's sound.
    private static func sourceRow(_ s: HostStatusSnapshot) -> StatusPresentation.Row? {
        guard let stream = s.stream else { return nil }
        let title: String, symbol: String
        switch stream.kind {
        // The whole title: the row truncates it visually (middle) to its one line, while its help
        // tag and VoiceOver keep naming the window in full.
        case .window: title = stream.title; symbol = "macwindow"
        case .desktop: title = "Whole Desktop"; symbol = "menubar.dock.rectangle"
        case .testPattern: title = "Test Pattern"; symbol = "checkerboard.rectangle"
        }
        // The encoder only produces a frame when the picture changed (ScreenCaptureKit delivers
        // frames on repaint), so 0 means a still window, not a stalled stream. "120 fps, still" is
        // about as wide as a one-digit count ("5 of 120 fps"), so a row wraps the same still as
        // changing, unless the count's own digits tip it: the open menu resizes the card on every
        // change, and "nothing changing" with the route word made it jump a line each time a
        // window stopped or started changing.
        let rate = s.encodedFPS > 0 ? "\(min(s.encodedFPS, stream.fps)) of \(stream.fps) fps" : "\(stream.fps) fps, still"
        var detail = "\(stream.width)×\(stream.height) · \(rate) · \(stream.mbps) Mbps"
        if s.devices.count == 1, let route = routeWord(s.devices[0]) { detail += " · \(route)" }
        if stream.onVirtualDisplay {
            detail += " · virtual display"
        } else if s.virtualDisplayOn, stream.kind == .window {
            detail += " · real window (virtual display: \(s.lastStageFailure ?? s.virtualDisplayProblem ?? "unavailable"))"
        }
        if stream.softwareEncoder { detail += " · software encoder" }
        if stream.adaptiveFrames { detail += " · adaptive" }
        // The Mac's sound goes out too, while a device gets it (docs/audio-plan.md, Q9).
        if s.audio?.devices ?? 0 > 0 { detail += " · sound" }
        return StatusPresentation.Row(id: "source", symbol: symbol, title: title, detail: detail)
    }

    /// "iPad (iPad14,1)" over "118 fps · frame age 9 ms · RTT 7 ms · Wi-Fi" (from away: "… · through
    /// Tailscale"); the address until the device's first report (within a second; a remote device
    /// shows its paired name), and until then the route alone. A second without a sample reads
    /// "–", as in the host's log line and the device's HUD: a still window sends no frames
    /// (ScreenCaptureKit delivers only repaints), and a second can pass without a pong. While its
    /// link does not keep up (docs/remote-bundle-plan.md §6.6) the numbers give way to it, the frame
    /// age dropping out to keep the row short: "3 fps, the link can’t carry Pro · RTT 531 ms ·
    /// through Tailscale", or "Nothing is getting through · through Tailscale". What the device is
    /// doing comes first: "Recording · 118 fps · …" while it records the stream (#284).
    private static func deviceRow(_ d: HostStatusSnapshot.Device) -> StatusPresentation.Row {
        let name = d.name ?? d.endpoint
        let symbol = deviceSymbol(name)
        var parts: [String] = []
        if d.recording { parts.append("Recording") }
        if let link = d.link {
            parts.append(linkWords(link, fps: d.fps, rttMs: d.rttMs))
        } else if let fps = d.fps, let age = d.frameAgeMs, let rtt = d.rttMs {
            parts.append("\(fps) fps · frame age \(ms(age)) · RTT \(ms(rtt))")
        }
        if let route = routeWord(d) { parts.append(route) }
        return StatusPresentation.Row(id: String(describing: d.id), symbol: symbol, title: name,
                                      detail: parts.isEmpty ? nil : parts.joined(separator: " · "))
    }

    /// A device's link that does not keep up, as its row says it: behind, "3 fps, the link can’t carry
    /// Pro · RTT 531 ms" (the fps and the round trip when its stats have come); stalled, "Nothing is
    /// getting through".
    static func linkWords(_ link: HostStatusSnapshot.LinkStatus, fps: Int?, rttMs: Int?) -> String {
        switch link.state {
        case .stalled:
            return "Nothing is getting through"
        case .behind:
            let quality = QualityPreset.name(forBitrate: link.bitrate).replacingOccurrences(of: " ", with: "\u{00A0}")
            var words = (fps.map { "\($0) fps, " } ?? "") + "the link can’t carry \(quality)"
            if let rtt = rttMs { words += " · RTT \(ms(rtt))" }
            return fps == nil ? words.prefix(1).uppercased() + words.dropFirst() : words
        }
    }

    /// How a device reaches this Mac, the one place the card decides it (the device's row, and the
    /// source row while it is the only device). A remote session says how it came ("through
    /// Tailscale", "over the internet"; RemoteServer's label), which always wins: its link from
    /// this Mac's side would read "Wi-Fi" for a session over the internet. A home device gets its
    /// link from this Mac's side of its connection (ClientLink.route), in the words the device's
    /// connect screen and Settings panel use; nil when neither says (loopback, an interface of no
    /// known kind). Either is kept whole when a detail wraps: a remote label's spaces are no-break
    /// ones (the source row wrapped "through" and "Tailscale" onto two lines), as Wi-Fi's hyphen is.
    private static func routeWord(_ d: HostStatusSnapshot.Device) -> String? {
        if let remote = d.remoteRoute { return remote.replacingOccurrences(of: " ", with: "\u{00A0}") }
        return d.route.map(word)
    }

    /// A home device's link as the card words it. "Wi-Fi" has a non-breaking hyphen, so a wrapped
    /// detail never splits it.
    private static func word(_ route: ClientLink.Route) -> String {
        switch route {
        case .wired: return "Wired"
        case .wifi: return "Wi\u{2011}Fi"
        case .direct: return "Direct"
        }
    }

    /// One of a device's reported times. Negative is the client's "no sample this second" (-1),
    /// never a time.
    private static func ms(_ v: Int) -> String { v < 0 ? "–" : "\(v) ms" }

    /// The device's symbol: what its name says it is, else a neutral one (a device may be anything
    /// that runs AppShare, and an unnamed one is its address).
    static func deviceSymbol(_ name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("iphone") { return "iphone" }
        if lower.contains("ipad") { return "ipad" }
        if lower.contains("mac") { return "macbook" }
        return "rectangle.on.rectangle"
    }

    /// The devices in the order the card shows them: one recording the stream first, then the
    /// session's own recipient, then the rest in connection order (the sort is stable by index).
    static func orderedDevices(_ devices: [HostStatusSnapshot.Device], session: SessionSummary?) -> [HostStatusSnapshot.Device] {
        let recipient = session?.recipient.map(shortName)
        func rank(_ device: HostStatusSnapshot.Device) -> Int {
            if device.recording { return 2 }
            if let name = device.name, let recipient, shortName(name) == recipient { return 1 }
            return 0
        }
        return devices.enumerated()
            .sorted { a, b in
                let (ra, rb) = (rank(a.element), rank(b.element))
                return ra == rb ? a.offset < b.offset : ra > rb
            }
            .map(\.element)
    }

    private static func virtualDisplayNote(_ s: HostStatusSnapshot) -> String {
        if let problem = s.virtualDisplayProblem { return "Unavailable: \(problem)" }
        if s.virtualDisplayOn, s.stream?.onVirtualDisplay == true { return "The streamed window is on the virtual display" }
        return "Picked windows leave this screen while they stream"
    }
}
