import SwiftUI
import StreamProtocol

/// Pair This iPad… (docs/remote-access-plan.md §7.7, §7.10): over the stream while this device is
/// connected at home, in the view hierarchy (never a presentation, which the Duo harness could not
/// hold and which could cross the crease). Opening it asks the Mac to show its code (kind 21); the
/// scanner reads it, or the code is typed (the address comes from this connection's kind 18). A
/// pairing here never moves the session: the pairing connection closes and the home session goes
/// on. Also where an outside sill://pair link is confirmed while connected, and its pairing then
/// runs to its end.
struct PairingOverlay: View {
    @ObservedObject var client: StreamClient
    let scannerMode: CodeScanner.Mode
    let close: () -> Void
    @State private var typed: Bool
    @State private var code = ""
    @State private var asked = false
    /// An outside link confirmed here: the name of its Mac, whose pairing this overlay now shows.
    @State private var linkName: String?
    @FocusState private var codeFocused: Bool
    @AccessibilityFocusState private var titleFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The Duo's fold across the stream screen (StreamScreen, iOS 27.1): the overlay keeps off it.
    @Environment(\.duoFold) private var duoFold

    init(client: StreamClient, scannerMode: CodeScanner.Mode, typed: Bool = false, close: @escaping () -> Void) {
        self.client = client
        self.scannerMode = scannerMode
        self.close = close
        _typed = State(initialValue: typed || (scannerMode == .live && !CodeScanner.isSupported))
    }

    private var mac: String { client.macName.isEmpty ? "your Mac" : client.macName }
    private var working: Bool { if case .working = client.pairing { return true }; return false }

    var body: some View {
        GeometryReader { geo in
            let layout = ConnectLayout(size: geo.size, fold: duoFold)
            let pageWidth = layout.leadingPage ?? geo.size.width
            let height = layout.topRoom ?? geo.size.height
            let width = max(0, min(layout.short ? 640 : 420, pageWidth - 2 * AppShareDesign.Layout.gutter))
            // The code field has the keyboard: the content goes to the top, so Pair stays above it
            // (the stream screen ignores the keyboard's safe area, so nothing moves by itself), as
            // on the connect screen. The half-folded Duo's is in the top half already.
            let toTop = codeFocused && !layout.topHalf
            ZStack(alignment: .top) {
                // No tap gesture here: one on this backdrop took the taps meant for the buttons in
                // front of it (measured on the simulator). What is under the overlay is not
                // hit-testable anyway (StreamScreen), so a touch on the backdrop does nothing.
                Color.black.opacity(0.85)
                    .accessibilityHidden(true)
                ScrollView {
                    Group {
                        if let link = client.pendingLink {
                            LinkConfirmation(link: link, pair: {
                                // The overlay stays, now for this link's pairing (StreamScreen holds it open).
                                linkName = link.name
                                client.confirmPendingLink()
                            }, cancel: cancel)
                        } else if let linkName {
                            linkProgress(linkName)
                        } else {
                            content(layout, width: width)
                        }
                    }
                    .frame(width: width, alignment: .leading)
                    .padding(.vertical, AppShareDesign.Layout.gutter)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: height, alignment: toTop ? .top : .center)
                }
                // Extra text can scroll while the overlay still stays within the usable fold page.
                .scrollBounceBehavior(.basedOnSize)
                .frame(width: pageWidth, height: height)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .transition(.opacity)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, cancel)
        .background(EscapeKey(action: cancel))
        .onAppear {
            titleFocused = true
            // "Show your pairing code": the Mac opens its pairing window by itself (a plain door), or
            // its ask rule says whether it does (a door that speaks TLS: the line under the title).
            if !asked, client.pendingLink == nil, client.connected { asked = true; client.requestPairingCode(mac: mac) }
        }
        // The Mac's answer to that ask, spoken: VoiceOver's focus is on the title, and a line that
        // says no code is showing, or why, must be heard.
        .onChange(of: client.overlayAskLine) { _, line in
            if let line, line != DiscoveryPolicy.HomeCopy.overlayAsking(mac: mac) { AccessibilityNotification.Announcement(line).post() }
        }
        .task(id: client.pairing) {
            // Paired: says so, then fades after a second; the stream never stopped.
            guard case .paired = client.pairing else { return }
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { close() }
                client.pairing = .idle
                client.endOverlayAsk(withdraw: false)      // its window closed as used
            }
        }
    }

    /// Cancel, Esc and the escape gesture: a pairing still dialing stops (as the connect screen's
    /// card does), an outside link waiting here is dropped rather than shown again later, and a code
    /// the Mac showed for this overlay's ask is withdrawn rather than left up for its 5 minutes.
    private func cancel() {
        client.cancelPendingLink()
        client.cancelPairing()
        client.endOverlayAsk(withdraw: true)
        close()
    }

    @ViewBuilder private func content(_ layout: ConnectLayout, width: CGFloat) -> some View {
        if layout.short && width >= 500 && !typed && !typeSize.isAccessibilitySize {
            HStack(alignment: .top, spacing: 16) {
                CodeScanner(mode: scannerMode, onLink: { client.scanned($0, tapped: $1, overlay: true) },
                            retryNeedsTap: client.scanRetryNeedsTap)
                    .frame(width: 260, height: 200)
                VStack(alignment: .leading, spacing: 8) {
                    title
                    status()
                    links
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                title
                if typed {
                    codeField
                } else {
                    CodeScanner(mode: scannerMode, onLink: { client.scanned($0, tapped: $1, overlay: true) },
                                retryNeedsTap: client.scanRetryNeedsTap)
                        .frame(maxWidth: 420, maxHeight: 300)
                        .frame(height: layout.short ? 200 : 300)
                }
                status(showCodeError: !typed)
                links
            }
        }
    }

    /// An outside link's pairing, once confirmed: its progress, its error or "Paired with…" (which
    /// fades the overlay after a second), and Cancel. No scanner: the link may name another Mac
    /// than the one this session streams.
    private func linkProgress(_ name: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pair with \(name)")
                .font(.headline)
                .foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($titleFocused)
            status()
            cancelButton
                .buttonStyle(.plain)
        }
        .onAppear { titleFocused = true }
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.sm) {
            AppShareFeaturedIcon(typed ? "keyboard" : "qrcode.viewfinder", size: .md, emphasis: .brand)
            // The typed path is all a device without the scanner gets: it says what to do there.
            Text(typed ? "Enter the Code from \(mac)" : "Scan the Code on \(mac)")
                .font(.headline)
                .foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($titleFocused)
            // Over a door that speaks TLS, what the Mac answered this overlay's ask; over a plain
            // one, which always opens a window for kind 21, that a code is showing.
            Text(client.overlayAskLine ?? DiscoveryPolicy.HomeCopy.overlayShowing(mac: mac))
                .font(.footnote)
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var codeField: some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.xs) {
            Text("Pairing code")
                .font(.appShare(.callout))
                .foregroundStyle(Palette.textSecondary)
                .accessibilityHidden(true)
            AppSharePairingCodeField(text: $code, focus: $codeFocused, focusValue: true,
                                     error: codeError, working: working)
                .onSubmit(pairTyped)
        }
    }

    /// The typed path here needs only the code: over a session at home that speaks TLS it goes to
    /// the session's own row, pinned to the key the session saw (docs/home-pairing-plan.md §7.5);
    /// over any other, to the address from this connection's kind 18 (StreamClient.pairOverlayTyped).
    private func pairTyped() {
        guard !working else { return }
        codeFocused = false
        client.pairOverlayTyped(code: code, mac: mac)
    }

    private var codeError: String? {
        guard case .failed(let problem) = client.pairing, problem.field == .code else { return nil }
        return problem.text
    }

    @ViewBuilder private func status(showCodeError: Bool = true) -> some View {
        switch client.pairing {
        case .working where client.pairingCompare != nil:
            if let comparison = client.pairingCompare {
                PairingCompareView(comparison: comparison, accept: client.acceptComparison, decline: client.declineComparison)
            }
        case .working(let text):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).tint(Palette.muted)
                Text(text)
            }
            .font(.footnote)
            .foregroundStyle(Palette.muted)
            .accessibilityElement(children: .combine)
        case .paired(let name):
            Label("Paired with \(name).", systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.text)
                .onAppear { AccessibilityNotification.Announcement("Paired with \(name).").post() }
        case .failed(let p) where showCodeError || p.field != .code:
            ProblemLine(text: p.text)
        case .failed, .idle:
            EmptyView()
        }
    }

    private var links: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppShareDesign.Space.sm) { linkActions }
            VStack(spacing: AppShareDesign.Space.sm) { linkActions }
        }
    }

    @ViewBuilder private var linkActions: some View {
        if CodeScanner.isSupported || scannerMode != .live {
            Button(typed ? "Scan Code Instead" : "Enter Code Instead") {
                client.pairing = .idle
                codeFocused = false
                typed.toggle()
            }
            .buttonStyle(AppShareButtonStyle(.secondary, fullWidth: true))
            .disabled(working)
        }
        cancelButton
        if typed {
            Button("Pair", action: pairTyped)
                .buttonStyle(AppShareButtonStyle(.primary, size: .lg, fullWidth: true))
                .disabled(working)
        }
    }

    private var cancelButton: some View {
        Button("Cancel", action: cancel)
            .buttonStyle(AppShareButtonStyle(.secondary, fullWidth: true))
            .keyboardShortcut(.cancelAction)
    }
}

/// The comparison's six digits (PairingCompareCode), in place of "Pairing with…" on the Add a Mac
/// card, the home card, the overlay and AppShare Network: the Mac's pairing window shows the same
/// six, and nothing is saved, on either side, until both people accept them. Codes Match and the
/// Mac's Trust (in either order) pair; Don't Match closes the pairing and the Mac saves nothing.
struct PairingCompareView: View {
    let comparison: PairingComparison
    let accept: () -> Void
    let decline: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.md) {
            Text("Does \(comparison.mac) show this code?")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WorkspacePalette.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            digits
            Text(caption)
                .font(.footnote)
                .foregroundStyle(WorkspacePalette.muted)
                .fixedSize(horizontal: false, vertical: true)
            if comparison.accepted {
                HStack(spacing: AppShareDesign.Space.sm) {
                    ProgressView().controlSize(.small).tint(WorkspacePalette.muted)
                    Text("Waiting for your Mac\u{2026}")
                }
                .font(.footnote)
                .foregroundStyle(WorkspacePalette.muted)
                .frame(minHeight: AppShareDesign.MinTarget.ios)
                .accessibilityElement(children: .combine)
            } else {
                ViewThatFits(in: .horizontal) {
                    if !typeSize.isAccessibilitySize {
                        HStack(spacing: AppShareDesign.Space.lg) { buttons }
                    }
                    VStack(alignment: .leading, spacing: AppShareDesign.Space.xs) { buttons }
                }
                .buttonStyle(.plain)
            }
        }
        .onAppear { AccessibilityNotification.Announcement("Compare the code with your Mac.").post() }
    }

    private var caption: String {
        if comparison.accepted { return "Now choose Trust on your Mac if it shows the same six digits." }
        return "Pair only if both screens show the same six digits. Accept here and on your Mac."
    }

    /// Two groups of three tiles, the same as on the Mac; VoiceOver reads one digit at a time.
    private var digits: some View {
        HStack(spacing: AppShareDesign.Space.md) {
            ForEach(Array(PairingCompareCode.runs(comparison.code).enumerated()), id: \.offset) { _, run in
                group(run)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Code \(comparison.code.map(String.init).joined(separator: " "))")
    }

    private func group(_ digits: String) -> some View {
        HStack(spacing: AppShareDesign.Space.xs) {
            ForEach(Array(digits.enumerated()), id: \.offset) { _, digit in
                Text(String(digit))
                    .font(.system(size: 28, weight: .semibold, design: .monospaced))
                    .foregroundStyle(WorkspacePalette.text)
                    .frame(width: 38, height: 50)
                    .background(WorkspacePalette.control, in: .rect(cornerRadius: AppShareDesign.Layout.controlRadius))
                    .overlay(RoundedRectangle(cornerRadius: AppShareDesign.Layout.controlRadius)
                        .strokeBorder(WorkspacePalette.divider, lineWidth: 1))
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        Button(action: accept) {
            Text("Codes Match")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WorkspacePalette.onAction)
                .frame(minWidth: 2 * AppShareDesign.MinTarget.ios, minHeight: AppShareDesign.MinTarget.ios)
                .padding(.horizontal, AppShareDesign.Space.md)
                .background(WorkspacePalette.action, in: .rect(cornerRadius: AppShareDesign.Layout.controlRadius))
                .contentShape(Rectangle())
        }
        Button(action: decline) {
            Text("Don\u{2019}t Match")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WorkspacePalette.action)
                .frame(minWidth: AppShareDesign.MinTarget.ios, minHeight: AppShareDesign.MinTarget.ios, alignment: .leading)
                .contentShape(Rectangle())
        }
    }
}
