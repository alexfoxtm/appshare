import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Observation
import SwiftUI
import SillHostCore
import StreamProtocol

/// A window whose Escape closes it when nothing in it takes Escape first (a Cancel button, a
/// field being edited): the paired state's Done and the cable notice's OK are Return only.
final class EscapeClosesWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { close() }
}

/// The offer the pairing window shows: set by the controller, read by its view.
@MainActor @Observable
final class PairingWindowState {
    var offer: RemoteAccess.PairingOffer?
}

/// "Pair Device" (docs/remote-access-plan.md §6.2, docs/home-pairing-plan.md §6.3): a
/// standalone window, not a sheet, because a device near the Mac can open it (its ask, or Pair This
/// iPad…) while Settings is closed. One instance: opening it again brings it forward with the same
/// code. Closing it cancels the pairing window, and the code dies with it.
///
/// A window the Mac's user opened (the menu, a pane, New Code) comes forward as any window they ask
/// for, activating Sill. One a device opened by asking comes to the front without activating Sill or
/// taking the keyboard (`WindowPlacement.showInFront`), over a full-screen app too, so a request
/// can never swallow a password being typed in another app.
///
/// Screen sharing (Screen Sharing, Apple Remote Desktop, VNC apps) leaves it out (`sharingType =
/// .none`) unless Settings › Devices' "Show the pairing window to screen sharing" is on, whoever
/// opened it (PairingWindowSharing, issue #108); a change applies at once to a window already open
/// (`applySharing`, from the app delegate). `.none` is a best effort only (ScreenCaptureKit is
/// reported to ignore it from macOS 15); what keeps the code off every device, whatever the switch
/// says, is the Desktop stream leaving Sill's own windows out, and the window catalog skipping them.
@MainActor
final class PairDeviceWindowController: NSWindowController, NSWindowDelegate {
    private let model: AppModel
    private let state = PairingWindowState()

    init(model: AppModel) {
        self.model = model
        let window = EscapeClosesWindow(contentRect: NSRect(x: 0, y: 0, width: 444, height: 528), styleMask: [.titled, .closable],
                                        backing: .buffered, defer: true)
        window.title = "Pair Device"
        AppShareAppearance.apply(to: window)
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert([.moveToActiveSpace, .fullScreenAuxiliary])
        // Before the window is ever on screen (`show` sets it again with its offer).
        window.sharingType = PairingWindowSharing.pairingWindow(switchOn: model.settings.showPairingWindowToScreenSharing,
                                                                byDevice: false).windowSharingType
        super.init(window: window)
        let host = NSHostingController(rootView: LivePairDeviceView(model: model, state: state, close: { [weak self] in self?.close() },
                                                                   mayClose: { [weak self] in self?.mayAutoClose ?? true }))
        host.sizingOptions = [.preferredContentSize]
        window.contentViewController = host
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// Shows `offer`, centred the first time: forward and key for a window the Mac's user opened,
    /// in front without the keyboard for one a device opened (a device's request arrives on a
    /// main-actor hop: this shows a window and runs no modal loop).
    func show(_ offer: RemoteAccess.PairingOffer) {
        guard let window else { return }
        let wasVisible = window.isVisible
        state.offer = offer
        applySharing()
        if !wasVisible { window.center() }
        if offer.byDevice {
            WindowPlacement.showInFront(window)
            // It comes up without the keyboard and without focus, so VoiceOver would say nothing:
            // its first line is announced, as the cable notice's is (once per window, not again
            // for the same window's offer made again).
            if !wasVisible || !offer.again {
                NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                     userInfo: [.announcement: PairDeviceView.askedLine(offer),
                                                .priority: NSAccessibilityPriorityLevel.high.rawValue])
            }
        } else {
            WindowPlacement.bringForward(window)
        }
    }

    /// The window shows a code or a pairing's outcome.
    var isShowing: Bool { window?.isVisible == true && state.offer != nil }

    /// Whether the window may close by itself now: never while VoiceOver is on, it has the
    /// keyboard, or the pointer is over it (PromptAutoClose).
    private var mayAutoClose: Bool {
        guard let window else { return true }
        return PromptAutoClose.mayClose(voiceOver: NSWorkspace.shared.isVoiceOverEnabled,
                                        keyWindow: window.isKeyWindow,
                                        pointerInside: window.frame.contains(NSEvent.mouseLocation))
    }

    /// Settings › Devices' "Show the pairing window to screen sharing" on the window, for its offer:
    /// as each offer shows, and at once when the switch changes (an open window follows it).
    func applySharing() {
        window?.sharingType = PairingWindowSharing.pairingWindow(switchOn: model.settings.showPairingWindowToScreenSharing,
                                                                 byDevice: state.offer?.byDevice ?? false).windowSharingType
    }

    /// The menu's "‹device› Wants to Pair" while its window is up: forward and key (a click in the
    /// menu, so activating Sill is what the user asked for).
    func bringForward() {
        guard let window else { return }
        WindowPlacement.bringForward(window)
    }

    func windowWillClose(_ notification: Notification) {
        model.cancelPairing()      // a no-op once the code was used, expired or stopped
        state.offer = nil
    }
}

/// The window's content, live: the offer, the host's remote status, the Remote Access setting.
private struct LivePairDeviceView: View {
    let model: AppModel
    let state: PairingWindowState
    let close: () -> Void
    let mayClose: () -> Bool

    var body: some View {
        if let offer = state.offer {
            let status = model.coordinator?.status.snapshot.remote ?? RemoteStatus()
            PairDeviceView(offer: offer, status: status, remoteAccess: model.settings.config.remoteAccess,
                           actions: PairDeviceView.Actions(turnOn: { model.turnOnRemoteAccess() },
                                                           newCode: { offer.tailscaleOnly ? model.pairTailscaleDevice() : model.pairDevice() },
                                                           changePort: { model.showSettings?(.remoteAccess) },
                                                           close: close,
                                                           answer: { id, accept in model.answerComparison(id, accept: accept) }),
                           macName: Host.current().localizedName ?? "This Mac",
                           localDesktopMode: model.localDesktopMode,
                           localDiscovery: model.permissions.checklist.network,
                           mayClose: mayClose)
                // Remote Access turned off (or the pane's Cancel) closed the pairing: so does the window.
                .onChange(of: status.pairing) { _, pairing in
                    if pairing == .closed { close() }
                }
        }
    }
}

/// The QR code, the typed path's address and code, and the state of this pairing. Values in,
/// actions out, so the previews can draw every state. A window a device opened (`offer.byDevice`)
/// says who asked and from where, and has no Address row and no Remote Access line: the device
/// pairs at the door it asked on, and the window is the home door's alone.
struct PairDeviceView: View {
    struct Actions {
        var turnOn: () -> Void = {}
        var newCode: () -> Void = {}
        var changePort: () -> Void = {}
        var close: () -> Void = {}
        /// The comparison's answer, for the request it was rendered for: Trust (true) or
        /// Don’t Trust (false). The request's own ID goes with it.
        var answer: (_ requestID: UUID, _ accept: Bool) -> Void = { _, _ in }
    }

    let offer: RemoteAccess.PairingOffer
    let status: RemoteStatus
    let remoteAccess: Bool
    let actions: Actions
    var macName = "This Mac"
    var localDesktopMode = false
    var localDiscovery: PermissionChecklist.Network?
    /// Whether the window may close by itself now (PromptAutoClose); true in the previews.
    var mayClose: @MainActor () -> Bool = { true }
    /// The countdown's clock; fixed in the previews, live (once a second) otherwise.
    var now: Date?

    enum Phase: Equatable {
        case waiting(triesLeft: Int, wrongFrom: String?)
        /// The device proved the code and shows six digits; nothing is trusted until they are
        /// accepted here and on the device. `trusted`: Trust was chosen here already.
        /// `requestID`: this comparison's own, made once, which its answers name.
        case comparing(device: String, code: String, expiresAt: Date, trusted: Bool, requestID: UUID)
        case paired(String)
        case stopped
        case expired
        case closed
        /// The remote door is not listening: the port is taken, or it failed.
        case doorDown(String)
    }

    var phase: Phase {
        switch status.pairing {
        case .open(_, _, let triesLeft, let wrongFrom, _):
            if !showsAddress { return .waiting(triesLeft: triesLeft, wrongFrom: wrongFrom) }
            switch status.listener {
            case .portInUse(let p): return .doorDown("Can’t pair while port \(p) is in use.")
            case .failed: return .doorDown("Can’t pair: remote access couldn’t start. AppShare tries again every 30 seconds.")
            case .off, .listening: return .waiting(triesLeft: triesLeft, wrongFrom: wrongFrom)
            }
        case .comparing(let device, let code, let expiresAt, let trusted, let requestID):
            return .comparing(device: device, code: code, expiresAt: expiresAt, trusted: trusted, requestID: requestID)
        case .paired(let name): return .paired(name)
        case .stopped: return .stopped
        case .expired: return .expired
        case .closed: return .closed
        }
    }

    private var isWaiting: Bool { if case .waiting = phase { return true }; return false }
    private var isComparing: Bool { if case .comparing = phase { return true }; return false }
    private var showsAddress: Bool { !offer.byDevice && !offer.tailscaleOnly && !offer.localNetworkOnly }
    /// The code no longer works (used, expired, stopped, cancelled). A device's scanner would
    /// still read it, dimmed, and the door turns every try away: five in a minute keep that
    /// device's address out for five minutes, a new code included. The port in use only dims it:
    /// the code works again once the door is back.
    private var isSpent: Bool {
        switch phase {
        case .comparing, .paired, .stopped, .expired, .closed: return true
        case .waiting, .doorDown: return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.lg) {
            header
            if !offer.url.isEmpty, !isComparing, !offer.tailscaleOnly || isWaiting {
                QRCodeView(text: offer.url, spent: isSpent, cache: !offer.tailscaleOnly)
                    .opacity(isWaiting || isSpent ? 1 : 0.2)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, AppShareDesign.Space.md)
                    .background(AppShareAppearance.surface, in: RoundedRectangle(cornerRadius: AppShareDesign.Layout.cardRadius))
            }
            lower
            if AppModel.isAppShare, isWaiting || isComparing || offer.requestedBy != nil {
                Text(localDesktopMode
                     ? "In Full Desktop Mode, paired devices on your local network can see and control the whole Mac. Remove this device in Settings › Devices to revoke access."
                     : "Pairing grants ongoing access. Older viewers can choose an open app window without asking again. Remove the device in Settings › Devices to revoke access.")
                    .font(.callout)
                    .foregroundStyle(AppShareAppearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !localDesktopMode, !remoteAccess, showsAddress {
                Text("Turn on Remote Access to connect when you’re away.")
                    .font(.callout)
                    .foregroundStyle(AppShareAppearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            AppShareAppearance.divider
            buttons
        }
        .padding(AppShareDesign.Layout.windowPadding)
        .frame(width: 444)
        .foregroundStyle(AppShareAppearance.ink)
        .tint(AppShareAppearance.control)
        .background(AppShareAppearance.canvas)
        .environment(\.colorScheme, .dark)
        .task(id: phase) {
            // Paired: closes itself after 3 s, unless the Turn On line still has something to say
            // (never on a window a device opened, which has no such line), and never while the
            // person may still be reading or using it (PromptAutoClose).
            guard case .paired = phase, remoteAccess || !showsAddress, now == nil else { return }
            await PromptAutoClose.wait(delay: .seconds(3), mayClose: mayClose)
            if !Task.isCancelled { actions.close() }
        }
        .onChange(of: phase) { _, phase in
            // A window a device opened has neither focus nor the keyboard, and a comparison or an
            // outcome can appear while the person is elsewhere: say it. The countdown is not a
            // phase change, so it is never announced.
            if let line = Self.announcement(for: phase) { Self.announce(line) }
        }
    }

    /// VoiceOver's announcement, as the controller's for a device-opened window.
    static func announce(_ line: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: line, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// What VoiceOver hears when the window's state changes under the person: a comparison to
    /// check (an action is needed), a wrong code, and an outcome. Nil where the screen says
    /// nothing new (the countdown, a close).
    static func announcement(for phase: Phase) -> String? {
        switch phase {
        case .waiting(let triesLeft, let wrongFrom):
            wrongFrom.map { wrongCodeLine(wrongFrom: $0, triesLeft: triesLeft) }
        case .comparing(let device, _, _, let trusted, _):
            trusted ? "Waiting for \(device) to confirm the code." : "Compare the six digits with \(device)."
        case .paired(let name):
            pairedLine(name)
        case .stopped:
            stoppedLine
        case .expired:
            expiredLine
        case .doorDown(let text):
            text
        case .closed:
            nil
        }
    }

    /// "A wrong code came from 203.0.113.9. 4 tries left.": the waiting window's warning, and
    /// what VoiceOver hears when it appears.
    static func wrongCodeLine(wrongFrom: String, triesLeft: Int) -> String {
        "A wrong code came from \(wrongFrom). \(triesLeft) tr\(triesLeft == 1 ? "y" : "ies") left."
    }

    static let stoppedLine = "Pairing stopped after 5 wrong codes."
    static let expiredLine = "This code expired."
    static func pairedLine(_ name: String) -> String { "Paired with \(name)." }

    private var header: some View {
        HStack(alignment: .top, spacing: AppShareDesign.Layout.iconGap) {
            Image(nsImage: StatusGlyph.brandMark)
                .resizable()
                .renderingMode(.template)
                .aspectRatio(contentMode: .fit)
                .frame(width: AppShareDesign.Layout.iconSlot, height: AppShareDesign.Layout.iconSlot)
                .foregroundStyle(AppShareAppearance.ink)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: AppShareDesign.Layout.lineGap) {
                Text(offer.tailscaleDeviceName.flatMap { $0.isEmpty ? nil : $0 } ?? macName)
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .fixedSize(horizontal: false, vertical: true)
                if case .comparing(let device, _, _, _, _) = phase {
                    Text("Compare the six digits with \(device). Confirm on both screens only if they match.")
                } else if offer.byDevice {
                    Text(Self.askedLine(offer))
                } else if let who = offer.requestedBy {
                    Text("\(who) asked to pair.")
                } else if isWaiting {
                    Text(pairingInstruction)
                }
            }
            .font(.callout)
            .foregroundStyle(Color.primary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var pairingInstruction: String {
        if offer.tailscaleOnly && offer.url.isEmpty { return "Select this Mac in AppShare Network on your device." }
        if offer.tailscaleOnly { return "Select this Mac in AppShare Network to scan or enter the code." }
        if offer.localNetworkOnly {
            if let localDiscovery, localDiscovery != .discoverable {
                return localDiscovery.guidance + " See AppShare Settings › Permissions."
            }
            return "Open AppShare on your device. Select this Mac from the list under Your Macs or use Add Mac → Find nearby Macs. If asked, allow Local Network or Nearby devices. Scan the QR code or enter the pairing code as prompted. Confirm on both devices only if the six digits match."
        }
        return "In AppShare, select this Mac or choose Add a Mac… to scan the QR code."
    }

    @ViewBuilder private var lower: some View {
        switch phase {
        case .waiting(let triesLeft, let wrongFrom):
            VStack(alignment: .leading, spacing: AppShareDesign.Space.sm) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: AppShareDesign.Space.md) {
                        codeHeading
                        Spacer(minLength: 0)
                        codeLifetime
                    }
                    VStack(alignment: .leading, spacing: AppShareDesign.Layout.lineGap) {
                        codeHeading
                        codeLifetime
                    }
                }
                // The typed code: six boxes, 3 + 3, as the device's entry draws them.
                ComparisonDigits(code: offer.code)
                if showsAddress {
                    let shown = address
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: AppShareDesign.Space.sm,
                         verticalSpacing: AppShareDesign.Layout.lineGap) {
                        GridRow {
                            Text("Address").foregroundStyle(AppShareAppearance.secondary)
                            Text(shown.primary).textSelection(.enabled)
                        }
                        if let other = shown.secondary {
                            GridRow {
                                Text("or").foregroundStyle(AppShareAppearance.secondary)
                                Text(other).textSelection(.enabled)
                            }
                        }
                    }
                }
                if let wrongFrom {
                    Warning(Self.wrongCodeLine(wrongFrom: wrongFrom, triesLeft: triesLeft))
                }
                if !localDesktopMode {
                    Text("Pair only devices you trust. A paired device can control this Mac and use Terminal when enabled.")
                        .font(.callout)
                        .foregroundStyle(AppShareAppearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .comparing(let device, let code, let expiresAt, let trusted, _):
            VStack(alignment: .leading, spacing: AppShareDesign.Space.md) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: AppShareDesign.Space.md) {
                        Text("Does \(device) show this code?").font(.callout.weight(.semibold))
                        Spacer(minLength: 0)
                        comparisonLifetime(expiresAt)
                    }
                    VStack(alignment: .leading, spacing: AppShareDesign.Layout.lineGap) {
                        Text("Does \(device) show this code?").font(.callout.weight(.semibold))
                        comparisonLifetime(expiresAt)
                    }
                }
                ComparisonDigits(code: code)
                    .frame(maxWidth: .infinity)
                Text("Trust only if both screens show the same six digits. A trusted device can control this Mac and use Terminal when enabled. If the digits differ, choose Don’t Trust.")
                    .font(.callout)
                    .foregroundStyle(AppShareAppearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if trusted {
                    Label("Waiting for \(device) to confirm the same code…", systemImage: "hourglass")
                        .font(.callout)
                        .foregroundStyle(AppShareAppearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .paired(let name):
            Label(Self.pairedLine(name), systemImage: "checkmark.circle.fill")
        case .stopped:
            Text(Self.stoppedLine)
        case .expired:
            Text(Self.expiredLine)
        case .closed:
            Text("This code no longer works.")
        case .doorDown(let text):
            Warning(text)
        }
    }

    private var codeHeading: some View {
        Text(offer.url.isEmpty ? "Pairing code" : "Or enter this code")
            .font(.callout.weight(.semibold))
    }

    private var codeLifetime: some View {
        countdown
            .font(.callout.monospacedDigit())
            .foregroundStyle(AppShareAppearance.secondary)
    }

    /// "Works once, for the next 4:58.", once a second. VoiceOver reads it when it gets there and
    /// does not announce every tick.
    @ViewBuilder private var countdown: some View {
        if let now {
            Text(Self.countdown(until: offer.expiresAt, now: now))
        } else {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(Self.countdown(until: offer.expiresAt, now: context.date))
            }
        }
    }

    /// "0:58 left", once a second, for the comparison.
    @ViewBuilder private func comparisonLifetime(_ end: Date) -> some View {
        Group {
            if let now {
                Text(Self.comparisonLeft(until: end, now: now))
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(Self.comparisonLeft(until: end, now: context.date))
                }
            }
        }
        .font(.callout.monospacedDigit())
        .foregroundStyle(AppShareAppearance.secondary)
    }

    static func comparisonLeft(until end: Date, now: Date) -> String {
        let left = max(0, Int(end.timeIntervalSince(now).rounded(.up)))
        return "\(left / 60):\(String(format: "%02d", left % 60)) left"
    }

    /// A window a device opened: its first line, "iPad (iPad14,1) on this network asked to pair.",
    /// which VoiceOver also announces as it comes up (PairDeviceWindowController.show).
    static func askedLine(_ offer: RemoteAccess.PairingOffer) -> String {
        "\(offer.requestedBy ?? "A device") \(offer.askedFrom ?? "on this network") asked to pair."
    }

    static func countdown(until end: Date, now: Date) -> String {
        let left = max(0, Int(end.timeIntervalSince(now).rounded(.up)))
        return "Works once, for the next \(left / 60):\(String(format: "%02d", left % 60))."
    }

    /// What to type on the device: Tailscale's name with its IPv4 under it, else a Tailscale IP,
    /// else this network's address with another VPN's IP under it, with the port when it is not
    /// the usual one (`PairingWindowAddress`).
    private var address: PairingWindowAddress.Choice {
        PairingWindowAddress.choose(from: status.addresses, lan: status.lanAddress, port: offer.port,
                                    defaultPort: HostConfig.defaultRemotePort)
    }

    // MARK: Buttons

    private var buttons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: AppShareDesign.Space.sm) {
                Spacer(minLength: 0)
                footerActions
            }
            VStack(alignment: .trailing, spacing: AppShareDesign.Space.sm) {
                footerActions
            }
        }
        .controlSize(.large)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    @ViewBuilder private var footerActions: some View {
        if !localDesktopMode, !remoteAccess, showsAddress {
            Button("Turn On Remote Access", action: actions.turnOn)
                .appShareSecondaryAction()
        }
        switch phase {
        case .comparing(_, _, let expiresAt, let trusted, let requestID):
            comparisonActions(requestID: requestID, expiresAt: expiresAt, trusted: trusted)
        case .waiting, .closed:
            Button("Cancel", action: actions.close)
                .appShareSecondaryAction()
                .keyboardShortcut(.cancelAction)
        case .paired:
            Button("Done", action: actions.close)
                .appSharePrimaryAction()
                .keyboardShortcut(.defaultAction)
        case .stopped, .expired:
            Button("Cancel", action: actions.close)
                .appShareSecondaryAction()
                .keyboardShortcut(.cancelAction)
            Button("New Code", action: actions.newCode)
                .appSharePrimaryAction()
                .keyboardShortcut(.defaultAction)
        case .doorDown:
            Button("Cancel", action: actions.close)
                .appShareSecondaryAction()
                .keyboardShortcut(.cancelAction)
            Button("Change Port…", action: actions.changePort)
                .appShareSecondaryAction()
        }
    }

    /// The comparison's two answers, bound to this request: each names the ID the row was
    /// rendered with, and both are off once its original deadline has passed. The deadline is
    /// re-read once a second (the countdown above it uses the same clock); the previews pass a
    /// fixed one.
    @ViewBuilder private func comparisonActions(requestID: UUID, expiresAt: Date, trusted: Bool) -> some View {
        if let now {
            comparisonButtons(requestID: requestID, live: expiresAt > now, trusted: trusted)
        } else {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                comparisonButtons(requestID: requestID, live: expiresAt > context.date, trusted: trusted)
            }
        }
    }

    @ViewBuilder private func comparisonButtons(requestID: UUID, live: Bool, trusted: Bool) -> some View {
        Button("Don’t Trust") { answer(requestID, false) }
            .appShareSecondaryAction()
            .keyboardShortcut(.cancelAction)
            .disabled(!live)
        if !trusted {
            Button("Trust") { answer(requestID, true) }
                .appSharePrimaryAction()
                .disabled(!live)
        }
    }

    /// Hands one answer over for this request. The host checks the ID and the deadline again; a
    /// comparison replaced since this row was drawn takes nothing. The vote is one main-actor
    /// call, so there is no submission interval for a busy state to cover: the row's own
    /// `trusted` and `live` are what disable the buttons meanwhile.
    private func answer(_ requestID: UUID, _ accept: Bool) {
        actions.answer(requestID, accept)
    }
}

/// Six digits as two groups of three tiles with a clear gap, large enough to read across a desk:
/// the typed code while the window waits, then the comparison's. VoiceOver reads them one digit at
/// a time.
struct ComparisonDigits: View {
    let code: String

    var body: some View {
        HStack(spacing: AppShareDesign.Space.md) {
            ForEach(Array(PairingCompareCode.runs(code).enumerated()), id: \.offset) { _, run in
                group(run)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Code \(code.map(String.init).joined(separator: " "))")
    }

    private func group(_ digits: String) -> some View {
        HStack(spacing: AppShareDesign.Space.xs) {
            ForEach(Array(digits.enumerated()), id: \.offset) { _, digit in
                Text(String(digit))
                    .font(.system(size: 30, weight: .semibold, design: .monospaced))
                    .foregroundStyle(AppShareAppearance.ink)
                    .frame(width: 40, height: 52)
                    .background(AppShareAppearance.surface, in: RoundedRectangle(cornerRadius: AppShareDesign.Layout.controlRadius))
                    .overlay(RoundedRectangle(cornerRadius: AppShareDesign.Layout.controlRadius)
                        .strokeBorder(AppShareAppearance.outline, lineWidth: 1))
            }
        }
    }
}

// MARK: The cable notice

/// One device that paired by itself over the USB cable, for the notice.
struct CableNotice: Equatable {
    /// Its paired name: "iPad (iPad14,1)".
    var name: String
    /// Its key's fingerprint (base64url): what Remove names.
    var fingerprint: String
    /// A notice of its own: the auto-close starts again for each one.
    var id = UUID()
}

@MainActor @Observable
final class CableNoticeState {
    var notice: CableNotice?
}

/// "Paired over the USB Cable" (docs/home-pairing-plan.md §6.3): after a device paired by itself
/// over the cable, once per pairing (never per connection). Shown like a window a device opened,
/// in front without activating Sill or taking the keyboard, and closes by itself after 10 s.
/// Remove is the Devices pane's Remove, with its keychain rule. VoiceOver announces its first line.
///
/// A window of its own beside the pairing window, not the pairing window in a new phase: a
/// pairing over the cable can happen while that window shows a code (the ask rule pairs a cable
/// ask before it looks at an open window), and the notice must not take that code off the screen.
@MainActor
final class CableNoticeWindowController: NSWindowController, NSWindowDelegate {
    private let model: AppModel
    private let state = CableNoticeState()

    init(model: AppModel) {
        self.model = model
        let window = EscapeClosesWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 160), styleMask: [.titled, .closable],
                                        backing: .buffered, defer: true)
        window.title = "Paired over the USB Cable"
        AppShareAppearance.apply(to: window)
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert([.moveToActiveSpace, .fullScreenAuxiliary])
        super.init(window: window)
        let host = NSHostingController(rootView: LiveCableNoticeView(model: model, state: state, close: { [weak self] in self?.close() },
                                                                     mayClose: { [weak self] in self?.mayAutoClose ?? true }))
        host.sizingOptions = [.preferredContentSize]
        window.contentViewController = host
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// Whether the notice may close by itself now: never while VoiceOver is on, it has the
    /// keyboard, or the pointer is over it (PromptAutoClose).
    private var mayAutoClose: Bool {
        guard let window else { return true }
        return PromptAutoClose.mayClose(voiceOver: NSWorkspace.shared.isVoiceOverEnabled,
                                        keyWindow: window.isKeyWindow,
                                        pointerInside: window.frame.contains(NSEvent.mouseLocation))
    }

    /// Shows the notice for this device (a second pairing while one shows takes its place).
    func show(_ notice: CableNotice) {
        guard let window else { return }
        let wasVisible = window.isVisible
        state.notice = notice
        if !wasVisible { window.center() }
        WindowPlacement.showInFront(window)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: CableNoticeView.firstLine(notice.name),
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    func windowWillClose(_ notification: Notification) {
        state.notice = nil
    }
}

private struct LiveCableNoticeView: View {
    let model: AppModel
    let state: CableNoticeState
    let close: () -> Void
    let mayClose: () -> Bool

    var body: some View {
        if let notice = state.notice {
            CableNoticeView(name: notice.name,
                            actions: CableNoticeView.Actions(remove: { model.removeDevice(notice.fingerprint) }, close: close),
                            mayClose: mayClose)
                .id(notice.id)          // a new notice starts afresh: its own state and its own 10 s
        }
    }
}

/// The notice's content. Values in, actions out, so the previews can draw it.
struct CableNoticeView: View {
    struct Actions {
        /// Nil when the device was removed; otherwise why it is still paired.
        var remove: () -> String? = { nil }
        var close: () -> Void = {}
    }

    let name: String
    let actions: Actions
    /// Whether the notice may close by itself now (PromptAutoClose); true in the previews.
    var mayClose: @MainActor () -> Bool = { true }
    /// The previews: no closing by itself.
    var still = false

    @State private var removed = false
    @State private var removeProblem: String?
    /// Remove clicks so far: each starts the 10 s again, so what it says stays long enough to read.
    @State private var clicks = 0

    static let showsFor: Duration = .seconds(10)

    static func firstLine(_ name: String) -> String { "\(name) is paired with this Mac." }

    var body: some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.lg) {
            if removed {
                Label("\(name) can no longer connect.", systemImage: "minus.circle.fill")
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Plugged in, it pairs again by itself when it asks. Unplug it to keep it out.")
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Label(Self.firstLine(name), systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Text("It paired by itself over the USB cable, and can connect over Wi\u{2011}Fi and nearby from now on too.")
                    .fixedSize(horizontal: false, vertical: true)
                if let removeProblem {
                    Warning("\(name) is still paired: AppShare couldn’t update the keychain (\(withoutFullStop(removeProblem))). Try again.")
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: AppShareDesign.Space.sm) {
                Spacer()
                if !removed {
                    Button("Remove") {
                        // Said only once the keychain kept it, as in the Devices pane.
                        if let reason = actions.remove() { removeProblem = reason } else { removed = true; removeProblem = nil }
                        clicks += 1
                    }
                    .appShareSecondaryAction()
                }
                Button("OK", action: actions.close)
                    .appSharePrimaryAction()
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(AppShareDesign.Layout.windowPadding)
        .frame(width: 440)
        .foregroundStyle(AppShareAppearance.ink)
        .tint(AppShareAppearance.control)
        .background(AppShareAppearance.canvas)
        .environment(\.colorScheme, .dark)
        .task(id: clicks) {
            // 10 s from when it appeared, and again from each Remove, and never while the person
            // may still be reading or using it (PromptAutoClose).
            guard !still else { return }
            await PromptAutoClose.wait(delay: Self.showsFor, mayClose: mayClose)
            if !Task.isCancelled { actions.close() }
        }
    }
}

/// A QR code, always dark on white with a 4-module quiet zone, each module a whole number of
/// pixels: about 220 pt for the symbol. The bitmap is made at the screen's own pixel size and
/// shown 1:1, because a scaled image is smoothed on some drawing paths (`.interpolation(.none)`
/// was ignored when the previews rendered it), and a camera reads crisp edges best.
struct QRCodeView: View {
    let text: String
    /// The code no longer works: its place stays, empty, so nothing moves and no camera reads it.
    var spent = false
    var cache = true
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        if let image = QRCode.screenImage(for: text, displayScale: displayScale, cache: cache) {
            // A whole number of points, so centring never lands the bitmap on half a pixel (which
            // smooths every module's edge); the spare pixel is more white quiet zone.
            let side = (CGFloat(image.width) / displayScale).rounded(.up)
            if spent {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.secondary.opacity(0.12))
                    .overlay(Image(systemName: "qrcode").font(.system(size: 44, weight: .light)).foregroundStyle(.tertiary))
                    .frame(width: side, height: side)
                    .accessibilityHidden(true)
            } else {
                Image(decorative: image, scale: displayScale)
                    .frame(width: side, height: side, alignment: .topLeading)
                    .background(Color.white)
                    .accessibilityElement()
                    .accessibilityLabel("Pairing code image")
                    .accessibilityAddTraits(.isImage)
            }
        }
    }
}

/// The QR code's bitmaps.
@MainActor
enum QRCode {
    static let quietZone = 4
    /// The symbol's size on screen, before rounding down to whole pixels per module.
    static let symbolPoints: CGFloat = 220
    private static var cached: (text: String, scale: CGFloat, image: CGImage)?

    /// The code for `text` at `displayScale`, each module a whole number of pixels. The last one is
    /// kept: the window's view is drawn again every second while its countdown runs.
    static func screenImage(for text: String, displayScale: CGFloat, cache: Bool) -> CGImage? {
        if cache, let c = cached, c.text == text, c.scale == displayScale { return c.image }
        guard let base = image(for: text) else { return nil }
        let symbol = CGFloat(base.width - 2 * quietZone)
        let perModule = max(1, Int((symbolPoints * displayScale / symbol).rounded(.down)))
        let size = base.width * perModule
        guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.interpolationQuality = .none
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: size, height: size))
        guard let scaled = ctx.makeImage() else { return nil }
        if cache { cached = (text, displayScale, scaled) }
        return scaled
    }

    /// CIQRCodeGenerator at level M. Its output has a 1-module margin; the symbol is cropped to
    /// its dark modules (the finder patterns reach three corners) and given the 4 the standard asks.
    static func image(for text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let raw = CIContext(options: [.useSoftwareRenderer: true]).createCGImage(output, from: output.extent),
              let bounds = darkBounds(raw) else { return nil }
        let size = Int(bounds.width) + 2 * quietZone
        guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.interpolationQuality = .none
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        guard let symbol = raw.cropping(to: bounds) else { return nil }
        let zone = CGFloat(quietZone)
        ctx.draw(symbol, in: CGRect(x: zone, y: zone, width: bounds.width, height: bounds.height))
        return ctx.makeImage()
    }

    /// The smallest rectangle holding every dark pixel, in the image's own (top-left) pixel space.
    private static func darkBounds(_ image: CGImage) -> CGRect? {
        let w = image.width, h = image.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            for x in 0..<w where data[y * w + x] < 128 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }
}
