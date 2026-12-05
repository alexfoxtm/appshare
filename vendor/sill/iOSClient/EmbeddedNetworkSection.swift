import SwiftUI
import StreamProtocol

/// The viewer's native wrapper for StreamProtocol's `AppShareDesign` tokens (design/tokens.json), for
/// discovery, pairing and settings. Colours come only from here; lengths are `AppShareDesign.Space` and
/// `AppShareDesign.Layout` read directly. The live viewer's `Palette` reads the same neutrals.
enum WorkspacePalette {
    static let canvas = Color(hex: AppShareDesign.Neutral.canvas)
    static let surface = Color(hex: AppShareDesign.Neutral.surface)
    static let control = Color(hex: AppShareDesign.Neutral.control)
    static let divider = Color(hex: AppShareDesign.Neutral.divider)
    static let supporting = Color(hex: AppShareDesign.Neutral.supporting)
    static let text = Color(hex: AppShareDesign.Neutral.text)
    static let action = Color(hex: AppShareDesign.Neutral.action)
    static let onAction = Color(hex: AppShareDesign.Neutral.onAction)

    // Earlier names, kept so existing screens read the tokens unchanged.
    static let accent = action
    static let actionInk = onAction
    static let rule = divider
    static let muted = supporting

    /// One device pixel in the divider neutral. Callers inset it to `AppShareDesign.Layout.textRail`.
    static var rowSeparator: some View { WorkspaceHairline() }
}

private struct WorkspaceHairline: View {
    @Environment(\.displayScale) private var scale

    var body: some View {
        Rectangle().fill(WorkspacePalette.divider)
            .frame(height: AppShareDesign.Layout.hairline / max(scale, 1))
            .accessibilityHidden(true)
    }
}

/// A Mac in a device list: a fixed leading icon slot, text on `Layout.textRail`, and a fixed trailing
/// accessory slot kept even without a chevron, so titles, details and accessories line up row to row.
struct MacWorkspaceRow: View {
    let title: String
    let detail: String
    var action: String?
    var available = true

    var body: some View {
        HStack(spacing: AppShareDesign.Layout.iconGap) {
            Image(systemName: "desktopcomputer")
                .font(.title3)
                .foregroundStyle(available ? WorkspacePalette.text : WorkspacePalette.supporting)
                .frame(width: AppShareDesign.Layout.iconSlot)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: AppShareDesign.Layout.lineGap) {
                Text(title).font(.body.weight(.semibold))
                Text(detail).font(.subheadline).foregroundStyle(WorkspacePalette.supporting)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ZStack {
                if let action {
                    Image(systemName: action)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(WorkspacePalette.action)
                }
            }
            .frame(width: AppShareDesign.Layout.accessorySlot)
            .accessibilityHidden(true)
        }
        .padding(.horizontal, AppShareDesign.Layout.gutter)
        .padding(.vertical, AppShareDesign.Space.md)
        .frame(minHeight: AppShareDesign.Layout.rowMinHeight)
        .contentShape(Rectangle())
    }
}

struct EmbeddedNetworkSection: View {
    @ObservedObject var client: StreamClient
    @ObservedObject private var network = EmbeddedNetwork.shared
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var pairingPeer: EmbeddedNetwork.Peer?
    @State private var pairingCompleted = false
    @Environment(\.dynamicTypeSize) private var typeSize
    // Same inset, device slot and label gap as the rows in this group.
    private let rowInset = CGFloat(AppShareDesign.Layout.gutter)
    private let glyphWidth = CGFloat(AppShareDesign.Layout.iconSlot)
    private let labelGap = CGFloat(AppShareDesign.Layout.iconGap)
    private let labelOffset = CGFloat(AppShareDesign.Layout.textRail - AppShareDesign.Layout.gutter)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 14) {
                    accountSummary
                    Spacer(minLength: 8)
                    actions
                }
                VStack(alignment: .leading, spacing: 10) {
                    accountSummary
                    actions.padding(.leading, labelOffset)
                }
            }
            .padding(rowInset)

            if network.snapshot.state == .running && network.snapshot.peers.isEmpty {
                Text("Open AppShare on your Mac and sign in to the same Tailscale account.")
                    .font(.subheadline)
                    .foregroundStyle(WorkspacePalette.muted)
                    .padding(.leading, rowInset + labelOffset)
                    .padding([.trailing, .bottom], rowInset)
            }

            ForEach(network.snapshot.peers) { peer in
                WorkspacePalette.rowSeparator.padding(.leading, rowInset + labelOffset)
                peerRow(peer)
            }
            ForEach(unlistedSavedMacs) { mac in
                WorkspacePalette.rowSeparator.padding(.leading, rowInset + labelOffset)
                MacWorkspaceRow(title: client.displayName(mac.macID), detail: "Offline", available: false)
                    .accessibilityElement(children: .combine)
                    .contextMenu { Button("Forget Mac", role: .destructive) { client.forget(mac.macID) } }
            }
            if client.embeddedConnecting {
                networkButton("Cancel Connection") { client.cancelEmbeddedConnection() }
                    .padding(.leading, rowInset + labelOffset)
                    .padding(.trailing, rowInset)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WorkspacePalette.surface, in: .rect(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16).strokeBorder(WorkspacePalette.rule.opacity(0.35))
                .allowsHitTesting(false)
        }
        .sheet(item: $pairingPeer, onDismiss: {
            if !pairingCompleted { client.cancelPairing() }
            pairingCompleted = false
        }) { peer in
            EmbeddedPairingForm(client: client, peer: peer) {
                pairingCompleted = true
                pairingPeer = nil
            }
        }
        .onChange(of: network.disconnectRevision) { _, _ in pairingPeer = nil }
        .onChange(of: network.snapshot.peers) { _, _ in
            if client.reconnect?.embeddedPeerID != nil { client.reconnectIfListed() }
        }
        .task(id: automaticPeer) {
            guard let peer = automaticPeer else { return }
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled, automaticPeer == peer else { return }
            client.connectEmbeddedAutomatically(peer)
        }
    }

    private var accountSummary: some View {
        HStack(spacing: labelGap) {
            Image("AppShareNetworkGlyph")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 20, height: 20)
                .foregroundStyle(WorkspacePalette.accent)
                .frame(width: glyphWidth)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("AppShare Network")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text(status)
                    .font(.subheadline)
                    .foregroundStyle(WorkspacePalette.muted)
                if network.snapshot.state == .running {
                    let details = [network.snapshot.account, network.snapshot.tailnet]
                        .compactMap { $0 }.filter { !$0.isEmpty }
                    if !details.isEmpty {
                        Text(details.joined(separator: " · "))
                            .font(.footnote)
                            .foregroundStyle(WorkspacePalette.muted)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var isSignedInStandby: Bool {
        network.snapshot.state == .stopped && network.hasSavedAccount && !network.closing
            && !network.authorizing && !network.signOutWarning && !network.signOutFailed
    }

    @ViewBuilder private var actions: some View {
        if network.authorizing {
            networkButton("Cancel") { network.stop() }
        } else if network.snapshot.state == .running || network.snapshot.state == .needsApproval || network.signOutFailed {
            networkButton("Sign Out") { network.signOut() }
        } else if network.snapshot.state != .starting, !network.closing {
            if isSignedInStandby {
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                    : AnyLayout(HStackLayout(spacing: 12))
                layout {
                    networkButton("Connect") { network.connectStandby() }
                    networkButton("Sign Out") { network.signOut() }
                }
            } else if network.enabled {
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                    : AnyLayout(HStackLayout(spacing: 12))
                layout {
                    signInButton
                    networkButton("Sign Out") { network.signOut() }
                }
            } else {
                signInButton
            }
        }
    }

    private var signInButton: some View {
        Button {
            network.signIn { openURL($0) }
        } label: {
            Text("Sign In")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WorkspacePalette.actionInk)
                .padding(.horizontal, 11)
                .frame(minWidth: AppShareDesign.MinTarget.ios, minHeight: AppShareDesign.MinTarget.ios)
        }
        .buttonStyle(.borderedProminent)
        .tint(WorkspacePalette.accent)
        .accessibilityHint("Sign in with Tailscale.")
    }

    private var status: String {
        if network.closing { return "Disconnecting…" }
        if network.signOutFailed { return "Sign-out didn’t finish. Try again." }
        if network.signOutWarning { return "Signed out here. Remove this device in Tailscale to finish revoking access." }
        if network.authorizing { return "Finish signing in in your browser." }
        if network.snapshot.state == .needsApproval, let name = network.snapshot.name {
            return "Approve \(name) in Tailscale."
        }
        if isSignedInStandby { return "Standby · Using direct Wi-Fi" }
        return network.snapshot.state == .running ? "Connected through Tailscale" : network.snapshot.state.title
    }

    private var unlistedSavedMacs: [SavedMac] {
        let listed = Set(network.snapshot.peers.map(\.id))
        return client.savedMacs.filter { $0.embeddedPeerID.map { !listed.contains($0) } ?? false }
    }

    private var automaticPeer: EmbeddedNetwork.Peer? {
        guard scenePhase == .active, pairingPeer == nil, network.snapshot.state == .running,
              !client.hasNearbyPairedMac else { return nil }
        let online = network.snapshot.peers.filter(\.online)
        let id = SavedMacs.embeddedAutomaticPeer(onlineIDs: Set(online.map(\.id)), preferred: network.preferredPeer, in: client.savedMacs)
        return online.first { $0.id == id }
    }

    private func networkButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WorkspacePalette.accent)
                .frame(minWidth: AppShareDesign.MinTarget.ios, minHeight: AppShareDesign.MinTarget.ios, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func peerRow(_ peer: EmbeddedNetwork.Peer) -> some View {
        let saved = client.embeddedSavedMac(peer.id)
        let reconnects = saved.map { $0.revoked != true && $0.newKey != true } ?? false
        let label = peer.label
        let title = saved.map { client.displayName($0.macID) } ?? label
        let duplicateLabel = network.snapshot.peers.contains { $0.id != peer.id && $0.label == label }
        return Button {
            if reconnects, let saved {
                client.connectEmbedded(peer, macID: saved.macID)
            } else {
                network.skipAutomaticSelection()
                client.cancelPairing()
                pairingPeer = peer
            }
        } label: {
            let state = reconnects ? "Paired · Available" : "Pair this Mac"
            let detail = duplicateLabel ? "\(state) · \(peer.name)" : state
            MacWorkspaceRow(title: title, detail: detail, action: reconnects ? "chevron.right" : "link.badge.plus")
        }
        .buttonStyle(.plain)
        .accessibilityLabel(reconnects ? "\(title), paired and available" : "\(title), pair this Mac")
        .accessibilityHint(reconnects ? "Connects through Tailscale." : "Opens the pairing code form.")
        .contextMenu {
            if let saved {
                Button("Pair Again") {
                    network.skipAutomaticSelection()
                    client.cancelPairing()
                    pairingPeer = peer
                }
                Button("Forget Mac", role: .destructive) { client.forget(saved.macID) }
            }
        }
    }
}

private struct EmbeddedPairingForm: View {
    @ObservedObject var client: StreamClient
    let peer: EmbeddedNetwork.Peer
    let paired: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var scanning = false
    @State private var scannedLink: EmbeddedPairLink?
    @FocusState private var codeFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if scannedLink != nil {
                        Label("QR code ready", systemImage: "checkmark.circle")
                        formAction("Scan Again") { resetScanner(scanning: true) }
                    } else if scanning {
                        CodeScanner(mode: .live, onLink: { _, _ in }, mac: peer.label,
                                    onEmbeddedLink: received)
                            .frame(minHeight: 220)
                        formAction("Enter Code") { resetScanner(scanning: false) }
                    } else {
                        TextField("Pairing code", text: $code, prompt: Text("12-digit code").foregroundStyle(WorkspacePalette.muted))
                            .keyboardType(PairingField.codeKeyboard)
                            .textContentType(.oneTimeCode)
                            .submitLabel(.go)
                            .onSubmit(pair)
                            .disabled(working)
                            .accessibilityLabel("Pairing code")
                            .focused($codeFocused)
                            .frame(minHeight: AppShareDesign.MinTarget.ios)
                            .background {
                                Rectangle().fill(.clear).contentShape(Rectangle())
                                    .onTapGesture { if !working { codeFocused = true } }
                                    .accessibilityHidden(true)
                            }
                        if CodeScanner.isSupported {
                            formAction("Scan QR Code") { resetScanner(scanning: true) }
                        }
                    }
                } header: {
                    Label(peer.label, systemImage: "desktopcomputer")
                        .font(.headline)
                        .textCase(nil)
                } footer: {
                    Text(CodeScanner.isSupported ? "On your Mac, choose Pair Device in AppShare Network. Scan the QR code or enter the 12-digit code." : "On your Mac, choose Pair Device in AppShare Network and enter the 12-digit code.")
                        .foregroundStyle(WorkspacePalette.muted)
                }
                .listRowBackground(WorkspacePalette.surface)
                switch client.pairing {
                case .working(let text):
                    ProgressView(text)
                case .failed(let problem):
                    Label(problem.text, systemImage: "exclamationmark.circle")
                default:
                    EmptyView()
                }
            }
            .scrollContentBackground(.hidden)
            .background(WorkspacePalette.canvas.ignoresSafeArea())
            .tint(WorkspacePalette.accent)
            .navigationTitle("Pair over Tailscale")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") {
                        client.cancelPairing()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Pair", systemImage: "link", action: pair)
                        .disabled(working || (scannedLink == nil && (scanning || code.isEmpty)))
                }
            }
            .onChange(of: client.pairing) { _, phase in
                if case .paired = phase { paired() }
            }
        }
        .preferredColorScheme(.dark)
        .presentationBackground(WorkspacePalette.canvas)
    }

    private var working: Bool {
        if case .working = client.pairing { return true }
        return false
    }

    private func formAction(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .frame(maxWidth: .infinity, minHeight: AppShareDesign.MinTarget.ios, alignment: .leading)
                .contentShape(Rectangle())
        }
        .disabled(working)
    }

    private func pair() {
        guard !working else { return }
        if let scannedLink {
            client.pairEmbedded(peer, link: scannedLink)
        } else if !scanning, !code.isEmpty {
            client.pairEmbedded(peer, code: code)
        }
    }

    private func received(_ link: EmbeddedPairLink) {
        guard scanning, scannedLink == nil, !working else { return }
        guard link.node == peer.id else {
            client.pairing = .failed(.macSaid("This QR code belongs to a different Mac. Scan the code for \(peer.label)."))
            return
        }
        if client.pairing != .idle { client.pairing = .idle }
        scannedLink = link
        scanning = false
    }

    private func resetScanner(scanning: Bool) {
        guard !working else { return }
        self.scanning = scanning
        scannedLink = nil
        if client.pairing != .idle { client.pairing = .idle }
    }
}
