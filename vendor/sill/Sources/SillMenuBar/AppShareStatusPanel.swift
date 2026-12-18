import AppKit
import SillHostCore
import StreamProtocol
import SwiftUI

/// The packaged menu bar panel. Its session and network rows come from independent state.
struct AppShareStatusPanel: View {
    enum Access: Equatable {
        case unavailable
        case pair
        case waiting
        case ready
        case choosing
        /// One or more dedicated Terminal sessions. Each is its own row with its own Stop, so
        /// this summary never carries an ambiguous one.
        case terminals
        case signedInRemotely
        case sharing
        /// A Virtual Desktop start that has claimed the display but not yet armed its capture:
        /// Stop Sharing stays, but nothing has been granted to a viewer.
        case starting
        case finishing
        case desktop

        var checksCapture: Bool { self == .pair || self == .waiting || self == .ready }

        /// The Mac's own chooser is open: cancelling closes only that window, whose close
        /// already cancels its approval. No global share shutdown runs.
        case localChoosing

        var action: MenuEntry.Action? {
            switch self {
            case .pair: .showPairing
            case .ready: .shareOneWindow
            case .localChoosing: .cancelWindowChoice
            case .choosing, .signedInRemotely, .sharing, .starting: .stopWindowShare
            case .unavailable, .waiting, .finishing, .desktop, .terminals: nil
            }
        }

        var buttonTitle: String {
            switch self {
            case .pair: "Pair Device…"
            case .choosing, .localChoosing: "Cancel Window Choice"
            case .terminals: "Stop Terminal"
            case .signedInRemotely: "End Screen Sharing"
            case .sharing, .starting: "Stop Sharing"
            default: "Share Window…"
            }
        }

        var buttonIdentifier: String {
            switch self {
            case .pair: "appshare-menu-pair-device"
            case .choosing, .localChoosing: "appshare-menu-cancel-window-choice"
            case .terminals: "appshare-menu-terminals"
            case .signedInRemotely: "appshare-menu-end-remote-sign-in"
            case .sharing, .starting: "appshare-menu-stop-sharing"
            default: "appshare-menu-share-window"
            }
        }
    }

    struct Session {
        let access: Access
        let title: String
        var detail: String?
        var notice: String?
        var symbol = "ipad.and.iphone"
    }

    enum Readiness: Equatable {
        case unchecked
        case checking
        case denied
        case unverified(CaptureUnavailable)
        case noWindows
        case ready

        init(capture: CaptureReadiness) {
            switch capture {
            case .unchecked: self = .unchecked
            case .checking: self = .checking
            case .denied: self = .denied
            case .unavailable(let reason): self = .unverified(reason)
            case .ready(.some(0)): self = .noWindows
            case .ready: self = .ready
            }
        }

        var title: String {
            switch self {
            case .unchecked: "Check Screen Access"
            case .checking: "Checking Screen Access…"
            case .denied: "Screen Recording Required"
            case .unverified(.emptyCatalog): "No Windows Reported"
            case .unverified(.locked): "Mac Locked"
            case .unverified: "Screen Access Unverified"
            case .noWindows: "No Shareable Window"
            case .ready: "Ready to Share"
            }
        }

        var detail: String? {
            switch self {
            case .unchecked: "Confirm Screen Recording before sharing a window."
            case .checking: "AppShare is checking whether this Mac can capture windows."
            case .denied: "Allow Screen Recording in Permissions to share a window."
            case .unverified(.locked): "Unlock this Mac, then check screen access."
            case .unverified(.emptyCatalog): "Bring a Mac window forward and check access again."
            case .unverified(.timedOut): "macOS didn’t answer in time. Check screen access again."
            case .unverified(.failed): "macOS couldn’t confirm window capture. Check again or review Permissions."
            case .noWindows: "Screen Recording is available. Open or show a window to share."
            case .ready: nil
            }
        }

        var symbol: String {
            switch self {
            case .checking, .unchecked, .noWindows: "macwindow"
            case .unverified(.locked): "lock"
            case .denied, .unverified: "exclamationmark.triangle"
            case .ready: "checkmark.circle"
            }
        }
    }

    static let width: CGFloat = 356
    private static let networkImage = Bundle.main.url(forResource: "AppShareNetwork", withExtension: "svg")
        .flatMap { NSImage(contentsOf: $0) }
    let session: Session
    var localDiscovery: PermissionChecklist.Network? = nil
    var readiness: Readiness? = nil
    let attention: [StatusPresentation.Attention]
    let canPair: Bool
    let networkState: String?
    var fileTransferRecipients: [String] = []
    var fileTransfer = FileTransferStatus()
    var activeTerminalCount = 0
    var terminalEndProblem = false
    let perform: (MenuEntry.Action) -> Void
    let dismiss: () -> Void
    let showTools: () -> Void
    var checkAccess: () -> Void = {}
    var incoming = IncomingFileStatus.idle
    var dismissIncoming: (UUID) -> Void = { _ in }
    var revealIncoming: (UUID) -> Void = { _ in }
    var dismissFileTransfer: (UUID) -> Void = { _ in }
    /// The sessions beside the share that each own their own Stop: every dedicated Terminal
    /// and Mirror's input control, in one list so neither hides the other.
    var sessions = LiveIndependentSessions()

    private var idleReadiness: Readiness? {
        session.access.checksCapture ? readiness : nil
    }

    private var noticesOutsideReadiness: [StatusPresentation.Attention] {
        guard idleReadiness != nil else { return attention }
        return attention.filter {
            switch $0.action {
            case .allowScreenRecording: false
            default: true
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.md) {
            header
            shareSection
            secondaryActions
            if activeTerminalCount > 0 || terminalEndProblem {
                HStack {
                    Label(activeTerminalCount == 0 ? "Terminal" :
                          activeTerminalCount == 1 ? "Terminal active" : "\(activeTerminalCount) terminals active",
                          systemImage: "terminal")
                        .font(.callout)
                    Spacer()
                    Button("End Sessions") { perform(.stopMacTerminals) }
                        .buttonStyle(CompactPanelAction(primary: false))
                        .help("End all Terminal sessions and their running commands")
                        .accessibilityLabel("End all Terminal sessions")
                }
            }
            if terminalEndProblem {
                Text("AppShare couldn’t confirm the Terminal sessions ended. Try End Sessions again.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Independent of Stop Sharing: Mirror's input control and every dedicated Terminal,
            // one row each. A row's button carries the exact target it showed
            // (StreamCoordinator.stopMirrorControl / stopTerminal).
            independentSessionRows
            if fileTransfer.phase != .idle { fileTransferSection }
            incomingFileSection
            if !noticesOutsideReadiness.isEmpty { notices(noticesOutsideReadiness) }
            AppShareAppearance.divider
            HStack(spacing: AppShareDesign.Space.sm) {
                if let networkState {
                    Button {
                        perform(.showSettingsTab(.remoteAccess))
                    } label: {
                        HStack(spacing: AppShareDesign.Space.xs) {
                            networkIcon
                            Text("AppShare Network")
                                .font(.caption)
                                .lineLimit(1)
                        }
                        .frame(minWidth: AppShareDesign.MinTarget.mac, minHeight: AppShareDesign.MinTarget.mac)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(AppShareAppearance.secondary)
                    .help(networkState)
                    .accessibilityLabel("AppShare Network, " + networkState)
                    .accessibilityIdentifier("appshare-menu-network")
                }
                Spacer(minLength: 0)
                Button { perform(.showSettings) } label: {
                    Text("Settings…")
                        .font(.caption)
                        .frame(minWidth: AppShareDesign.MinTarget.mac, minHeight: AppShareDesign.MinTarget.mac)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(",", modifiers: .command)
                .accessibilityIdentifier("appshare-menu-settings")
                iconButton("ellipsis", label: "More Actions", action: showTools)
                    .accessibilityIdentifier("appshare-menu-more")
            }
            .frame(minHeight: AppShareDesign.MinTarget.mac)
        }
        .padding(AppShareDesign.Layout.gutter)
        .frame(width: Self.width)
        .foregroundStyle(AppShareAppearance.ink)
        .tint(AppShareAppearance.control)
        .background(AppShareAppearance.canvas)
        .environment(\.colorScheme, .dark)
    }

    private var networkIcon: some View {
        let image = Self.networkImage.map(Image.init(nsImage:)) ?? Image(systemName: "globe")
        return image.resizable()
            .renderingMode(.template)
            .aspectRatio(contentMode: .fit)
            .frame(width: 14, height: 14)
            .accessibilityHidden(true)
    }

    private var needsDiscoveryHelp: Bool {
        guard let localDiscovery, localDiscovery != .discoverable else { return false }
        return session.access == .pair || session.access == .waiting ||
            (session.access == .unavailable && localDiscovery == .failed)
    }

    private var stateTitle: String {
        if needsDiscoveryHelp { return "Local discovery" }
        if let readiness = idleReadiness, readiness != .ready { return readiness.title }
        switch session.access {
        case .sharing: return "Sharing"
        case .starting: return "Starting"
        case .ready: return "Connected"
        case .pair, .waiting: return "Ready to connect"
        // The title under the header already names the window, the sessions or the
        // sign-in; the header says which state it is in, never the same words again.
        case .choosing, .localChoosing: return "Choosing a Window"
        case .terminals: return "Terminal"
        case .signedInRemotely: return "Remote Sign-In"
        case .finishing: return "Finishing"
        case .desktop: return "Desktop"
        case .unavailable: return "AppShare"
        default: return session.title
        }
    }

    private var header: some View {
        HStack(spacing: AppShareDesign.Space.xs) {
            Image(systemName: idleReadiness?.symbol ?? session.symbol)
                .font(.caption)
                .accessibilityHidden(true)
            Text(stateTitle)
                .font(.caption.weight(.medium))
            Spacer(minLength: 0)
            iconButton("xmark", label: "Close AppShare Menu", action: dismiss)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("appshare-menu-close")
        }
        .foregroundStyle(AppShareAppearance.secondary)
    }

    private var shareSection: some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.md) {
            VStack(alignment: .leading, spacing: AppShareDesign.Layout.lineGap) {
                Text(session.title)
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                if needsDiscoveryHelp, let localDiscovery {
                    Text(localDiscovery.guidance)
                        .font(.callout)
                        .foregroundStyle(AppShareAppearance.secondary)
                        .lineLimit(nil)
                } else if let detail = idleReadiness?.detail ?? session.detail {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(AppShareAppearance.secondary)
                }
            }
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            if let notice = session.notice { Warning(notice).font(.callout) }
            shareActions
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var secondaryActions: some View {
        let primaryPairs = !needsDiscoveryHelp && session.access == .pair &&
            (idleReadiness == nil || idleReadiness == .ready)
        if !primaryPairs || !fileTransferRecipients.isEmpty {
            HStack(spacing: AppShareDesign.Space.sm) {
                if !primaryPairs {
                    Button { perform(.showPairing) } label: {
                        Text("Pair Device…").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(CompactPanelAction(primary: false))
                    .disabled(!canPair)
                    .help("Pair a device on the local network")
                    .accessibilityIdentifier("appshare-menu-pair-device")
                }
                if !fileTransferRecipients.isEmpty, fileTransfer.phase == .idle || fileTransfer.isActive {
                    Button { perform(.sendFile) } label: {
                        Text("Send File…").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(CompactPanelAction(primary: false))
                    .disabled(fileTransfer.isActive)
                    .accessibilityIdentifier("appshare-menu-send-file")
                }
            }
        }
    }

    /// Mirror's input control and every dedicated Terminal, one row each. Each button carries
    /// the exact target of the row it was drawn from, never a name or the first session.
    @ViewBuilder private var independentSessionRows: some View {
        ForEach(Array(sessions.rows.enumerated()), id: \.offset) { index, row in
            switch row {
            case let .mirror(mirror):
                HStack {
                    Label(mirror.stopped ? "Control off" : "Control active",
                          systemImage: mirror.stopped ? "hand.raised" : "cursorarrow.click")
                        .font(.callout)
                    if let recipient = mirror.recipient {
                        Text(recipient)
                            .font(.callout)
                            .foregroundStyle(AppShareAppearance.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    if mirror.stopped {
                        Button("Allow Control") { perform(.allowMirrorControl(mirror.target)) }
                            .buttonStyle(CompactPanelAction(primary: false))
                            .help("Give this device’s mouse and keyboard access again.")
                            .accessibilityIdentifier("appshare-menu-allow-control")
                    } else {
                        Button("Stop Control") { perform(.stopMirrorControl(mirror.target)) }
                            .buttonStyle(CompactPanelAction(primary: false))
                            .help("Stop this device’s mouse and keyboard access until you choose Allow Control. The display keeps sharing.")
                            .accessibilityIdentifier("appshare-menu-stop-control")
                    }
                }
            case let .terminal(terminal):
                HStack {
                    Label(terminal.pending ? "Opening Terminal" : "Terminal", systemImage: "terminal")
                        .font(.callout)
                    if !terminal.pending {
                        Text(terminal.recipient)
                            .font(.callout)
                            .foregroundStyle(AppShareAppearance.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: AppShareDesign.Space.sm)
                    Button(terminal.pending ? "Stop Request" : "Stop") {
                        perform(.stopTerminal(terminal.target))
                    }
                    .buttonStyle(CompactPanelAction(primary: false))
                    .help(terminal.panelDetail)
                    .accessibilityLabel(terminal.panelDetail)
                    .accessibilityIdentifier("appshare-menu-stop-terminal-\(index)")
                }
            }
        }
    }

    private var openPermissions: some View {
        Button { perform(.showSettingsTab(.permissions)) } label: {
            Text("Open Permissions…").frame(maxWidth: .infinity)
        }
        .buttonStyle(CompactPanelAction(primary: true))
        .accessibilityIdentifier("appshare-menu-open-permissions")
    }

    @ViewBuilder private var shareActions: some View {
        if needsDiscoveryHelp { openPermissions } else { captureActions }
    }

    @ViewBuilder private var captureActions: some View {
        switch idleReadiness {
        case .unchecked, .unverified:
            Button(action: checkAccess) { Text("Check Access").frame(maxWidth: .infinity) }
                .buttonStyle(CompactPanelAction(primary: true))
                .accessibilityIdentifier("appshare-menu-check-access")
        case .noWindows:
            Button(action: checkAccess) { Text("Refresh Windows").frame(maxWidth: .infinity) }
                .buttonStyle(CompactPanelAction(primary: true))
                .accessibilityIdentifier("appshare-menu-check-access")
        case .checking:
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Checking screen access")
        case .denied:
            openPermissions
        case .ready, nil:
            if let action = session.access.action {
                Button { perform(action) } label: {
                    Text(session.access.buttonTitle).frame(maxWidth: .infinity)
                }
                    .buttonStyle(CompactPanelAction(primary: true))
                    .disabled(action == .showPairing && !canPair)
                    .accessibilityIdentifier(session.access.buttonIdentifier)
            }
        }
    }

    private func notices(_ attention: [StatusPresentation.Attention]) -> some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.sm) {
            ForEach(attention.indices, id: \.self) { index in
                let row = attention[index]
                switch row.action {
                case .none:
                    Warning(row.title + ". " + row.subtitle).font(.callout)
                case .allowScreenRecording:
                    noticeButton(row, action: .allowScreenRecording, identifier: "appshare-menu-allow-screen-recording")
                case .allowAccessibility:
                    noticeButton(row, action: .allowAccessibility, identifier: "appshare-menu-allow-accessibility")
                case .showRemoteAccess:
                    noticeButton(row, action: .showSettingsTab(.remoteAccess), identifier: "appshare-menu-remote-alert")
                case .showDevices:
                    noticeButton(row, action: .showSettingsTab(.devices), identifier: "appshare-menu-devices-alert")
                case .showConnection:
                    noticeButton(row, action: .showSettingsTab(.connection), identifier: "appshare-menu-connection-alert")
                case .pairingRequest(let name, let showing):
                    noticeButton(row, action: .showPairingRequest(name: name, showing: showing),
                                 identifier: "appshare-menu-pairing-request")
                }
            }
        }
    }

    private func noticeButton(_ row: StatusPresentation.Attention, action: MenuEntry.Action,
                              identifier: String) -> some View {
        Button { perform(action) } label: {
            HStack(alignment: .top, spacing: AppShareDesign.Layout.iconGap) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .frame(width: AppShareDesign.Layout.iconSlot)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: AppShareDesign.Layout.lineGap) {
                    Text(row.title).font(.callout.weight(.semibold))
                    Text(row.subtitle).font(.caption).foregroundStyle(AppShareAppearance.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .frame(minHeight: AppShareDesign.MinTarget.mac)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }

    private func iconButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: AppShareDesign.Space.md, weight: .semibold))
                .frame(width: AppShareDesign.Space.lg, height: AppShareDesign.Space.lg)
                .contentShape(Rectangle())
        }
        .buttonStyle(CompactPanelAction(primary: false))
        .frame(minWidth: AppShareDesign.MinTarget.mac, minHeight: AppShareDesign.MinTarget.mac)
        .help(label)
        .accessibilityLabel(label)
    }

    @ViewBuilder private var incomingFileSection: some View {
        switch incoming {
        case .idle: EmptyView()
        case let .receiving(token, name, received, size):
            fileTransferCard(symbol: "arrow.down.doc", title: "Receiving " + name,
                             detail: "\(Self.formatBytes(received)) of \(Self.formatBytes(size))") {
                Button("Cancel") { dismissIncoming(token) }.buttonStyle(CompactPanelAction(primary: false))
            }
        case .saved(let token, let url):
            fileTransferCard(symbol: "doc.badge.checkmark", title: "Saved " + url.lastPathComponent,
                             detail: url.deletingLastPathComponent().path) {
                HStack {
                    Button("Reveal") { revealIncoming(token) }.buttonStyle(CompactPanelAction(primary: true))
                    Button("Dismiss") { dismissIncoming(token) }.buttonStyle(CompactPanelAction(primary: false))
                }
            }
        case .failed(let token, let message):
            fileTransferCard(symbol: "exclamationmark.triangle", title: "Couldn’t save the file",
                             detail: message, detailLines: 5) {
                Button("Dismiss") { dismissIncoming(token) }.buttonStyle(CompactPanelAction(primary: false))
            }
        }
    }

    @ViewBuilder private var fileTransferSection: some View {
        switch fileTransfer.phase {
        case .idle:
            EmptyView()
        case .preparing(let fileName, let recipientName):
            fileTransferCard(symbol: "doc.badge.arrow.up", title: "Preparing file…",
                             detail: "\(fileName) · \(StatusText.shortName(recipientName))") {
                HStack(spacing: AppShareDesign.Space.sm) {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { perform(.cancelFileTransfer(fileTransfer.id)) }
                        .buttonStyle(CompactPanelAction(primary: false))
                        .accessibilityIdentifier("appshare-menu-cancel-file")
                }
            }
        case .waitingForAcceptance(let fileName, let recipientName, let size):
            fileTransferCard(symbol: "doc.badge.arrow.up",
                             title: "Waiting for \(StatusText.shortName(recipientName))…",
                             detail: "\(fileName) · \(Self.formatBytes(size))") {
                Button("Cancel") { perform(.cancelFileTransfer(fileTransfer.id)) }
                    .buttonStyle(CompactPanelAction(primary: false))
                    .accessibilityIdentifier("appshare-menu-cancel-file")
            }
        case .sending(let fileName, let recipientName, let sentBytes, let totalBytes):
            let fraction = totalBytes > 0 ? min(1, Double(sentBytes) / Double(totalBytes)) : 1
            fileTransferCard(symbol: "doc.badge.arrow.up",
                             title: "Sending to \(StatusText.shortName(recipientName))…",
                             detail: "\(fileName) · \(Self.formatBytes(sentBytes)) of \(Self.formatBytes(totalBytes))") {
                VStack(alignment: .leading, spacing: AppShareDesign.Space.sm) {
                    ProgressView(value: fraction)
                        .progressViewStyle(.linear)
                        .tint(AppShareAppearance.action)
                        .accessibilityLabel("File transfer progress")
                    Button("Cancel") { perform(.cancelFileTransfer(fileTransfer.id)) }
                        .buttonStyle(CompactPanelAction(primary: false))
                        .accessibilityIdentifier("appshare-menu-cancel-file")
                }
            }
        case .completed(let fileName, let recipientName):
            fileTransferCard(symbol: "checkmark.circle", title: "File delivered",
                             detail: "\(fileName) sent to \(StatusText.shortName(recipientName)). Choose Save on the device.") {
                HStack(spacing: AppShareDesign.Space.sm) {
                    if !fileTransferRecipients.isEmpty {
                        Button("Send Another…") {
                            dismissFileTransfer(fileTransfer.id)
                            perform(.sendFile)
                        }
                        .buttonStyle(CompactPanelAction(primary: false))
                        .accessibilityIdentifier("appshare-menu-send-file")
                    }
                    Button("Dismiss") { dismissFileTransfer(fileTransfer.id) }
                        .buttonStyle(CompactPanelAction(primary: false))
                }
            }
        case .failed(let fileName, let message):
            fileTransferCard(symbol: "exclamationmark.triangle",
                             title: fileName.map { "Couldn’t send \($0)" } ?? "File transfer stopped",
                             detail: message) {
                HStack(spacing: AppShareDesign.Space.sm) {
                    if !fileTransferRecipients.isEmpty {
                        Button("Send File…") {
                            dismissFileTransfer(fileTransfer.id)
                            perform(.sendFile)
                        }
                        .buttonStyle(CompactPanelAction(primary: false))
                        .accessibilityIdentifier("appshare-menu-send-file")
                    }
                    Button("Dismiss") { dismissFileTransfer(fileTransfer.id) }
                        .buttonStyle(CompactPanelAction(primary: false))
                }
            }
        }
    }

    private func fileTransferCard<Actions: View>(symbol: String, title: String, detail: String,
                                                 detailLines: Int = 3, @ViewBuilder actions: () -> Actions) -> some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.md) {
            HStack(alignment: .top, spacing: AppShareDesign.Layout.iconGap) {
                Image(systemName: symbol)
                    .font(.system(size: AppShareDesign.Space.lg, weight: .semibold))
                    .frame(width: AppShareDesign.Layout.iconSlot, height: AppShareDesign.Layout.iconSlot)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: AppShareDesign.Layout.lineGap) {
                    Text(title).font(.callout.weight(.semibold))
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(AppShareAppearance.secondary)
                        .lineLimit(detailLines)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            actions()
                .padding(.leading, AppShareDesign.Layout.iconSlot + AppShareDesign.Layout.iconGap)
        }
        .padding(AppShareDesign.Layout.gutter)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppShareAppearance.surface, in: RoundedRectangle(cornerRadius: AppShareDesign.Layout.cardRadius))
    }

    private static func formatBytes(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))), countStyle: .file)
    }
}

/// Keeps the Compact panel's action surface stable even when AppKit renders an inactive popover.
private struct CompactPanelAction: ButtonStyle {
    let primary: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .foregroundStyle(isEnabled ? (primary ? AppShareAppearance.onAction : AppShareAppearance.ink)
                                      : AppShareAppearance.secondary)
            .padding(.horizontal, AppShareDesign.Space.sm)
            .frame(minHeight: AppShareDesign.MinTarget.mac)
            .background(isEnabled && primary ? AppShareAppearance.action : AppShareAppearance.control,
                        in: RoundedRectangle(cornerRadius: AppShareDesign.Layout.controlRadius))
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

/// Reads the coordinator only while the panel is visible, including the pre-stream picker transition.
struct LiveAppShareStatusPanel: View {
    let model: AppModel
    let chooserIsShowing: () -> Bool
    let perform: (MenuEntry.Action) -> Void
    let dismiss: () -> Void
    let showTools: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let recipients = (model.coordinator?.fileTransferRecipients ?? []).map { recipient in
                StatusText.shortName(recipient.label.components(separatedBy: " · ").first ?? recipient.label)
            }
            let sessions = model.coordinator.map(LiveIndependentSessions.init(coordinator:)) ?? .init()
            AppShareStatusPanel(session: Self.session(for: model, chooserOpen: chooserIsShowing()),
                                localDiscovery: model.synthetic ? nil : model.permissions.checklist.network,
                                readiness: Self.readiness(for: model), attention: model.presentation.attention,
                                canPair: model.presentation.canPair, networkState: networkState,
                                fileTransferRecipients: recipients,
                                fileTransfer: model.coordinator?.fileTransferStatus ?? .init(),
                                activeTerminalCount: model.coordinator?.status.snapshot.activeTerminalCount ?? 0,
                                terminalEndProblem: model.terminalEndProblem,
                                perform: perform, dismiss: dismiss, showTools: showTools,
                                checkAccess: model.permissions.checkCaptureAccess,
                                incoming: model.coordinator?.incomingFileStatus ?? .idle,
                                dismissIncoming: { model.coordinator?.dismissIncomingFile($0) },
                                revealIncoming: { model.coordinator?.revealIncomingFile($0) },
                                dismissFileTransfer: { model.coordinator?.dismissFileTransferStatus($0) },
                                sessions: sessions)
        }
    }

    @MainActor static func readiness(for model: AppModel) -> AppShareStatusPanel.Readiness {
        // The observable permission model keeps checking visible through the whole explicit
        // request. Sample the coordinator directly otherwise so a verdict aging out also renders.
        let capture = model.permissions.captureReadiness == .checking
            ? .checking : model.coordinator?.captureReadiness ?? .unchecked
        return .init(capture: capture)
    }

    private var networkState: String? {
        guard model.showsTailscale else { return nil }
        switch model.tailscale.state {
        case .connected: return "Signed in · Pair away from home"
        case .signedOut: return "Signed out · Sign in for remote pairing"
        default: return model.tailscale.state.title
        }
    }

    @MainActor static func session(for model: AppModel, chooserOpen: Bool) -> AppShareStatusPanel.Session {
        let status = model.presentation
        guard let coordinator = model.coordinator else {
            return .init(access: .unavailable, title: status.header, detail: status.subtitle)
        }
        guard coordinator.scopedWindowMode else {
            return .init(access: .desktop, title: "Full Desktop Access",
                         detail: "Connected devices can view and control this Mac.", symbol: "display")
        }
        if let viewer = coordinator.mirrorRecipientName {
            let controlling = coordinator.mirrorControlActive
            let owner = StatusText.shortName(viewer)
            let detail = controlling ? "\(owner) can view and control this display." : "\(owner) can view this display."
            let others = coordinator.mirrorViewOnlyNames.map { StatusText.shortName($0) }
            let note = others.isEmpty ? "" : " Also viewing: " + others.joined(separator: ", ") + "."
            return .init(access: .sharing, title: "Full Screen Mirror", detail: detail + note, symbol: "display")
        }
        if coordinator.virtualDesktopActive {
            // A start claims the display before its capture is armed: Stop Sharing stays, but
            // only a live grant reads as sharing, in the header and the detail alike.
            let recipient = coordinator.virtualDesktopRecipientName.map(StatusText.shortName)
            return .init(access: VirtualDesktopPanelText.isStarting(recipient: recipient) ? .starting : .sharing,
                         title: "Virtual Desktop",
                         detail: VirtualDesktopPanelText.detail(recipient: recipient),
                         notice: coordinator.liveScopedWindowNote, symbol: "display")
        }
        if let viewer = coordinator.publishedWindowRecipientName {
            return .init(access: .sharing, title: status.source?.title ?? "Shared window",
                         detail: "Sharing with \(StatusText.shortName(viewer))",
                         notice: coordinator.liveScopedWindowNote, symbol: "macwindow")
        }
        if coordinator.screenSignInHandoffHeld {
            return .init(access: .signedInRemotely, title: "Screen Sharing Connected",
                         detail: "Apple Screen Sharing is connected while your device chooses an app.",
                         symbol: "display")
        }
        if coordinator.singleWindowApprovalPending {
            return .init(access: .choosing, title: "Window Request",
                         detail: "Choose a window on this Mac to share it with the device.", symbol: "macwindow")
        }
        // The Mac's own chooser cancels itself on close: closing only that window is
        // enough (ScopedShareWindow cancels its approval). A remote choice in progress
        // still needs the global stop.
        if chooserOpen {
            return .init(access: .localChoosing, title: "Choosing an App", detail: "The viewer is selecting what to share.",
                         notice: coordinator.liveScopedWindowNote, symbol: "macwindow")
        }
        if coordinator.windowChoiceInProgress {
            return .init(access: .choosing, title: "Choosing an App", detail: "The viewer is selecting what to share.",
                         notice: coordinator.liveScopedWindowNote, symbol: "macwindow")
        }
        let terminals = coordinator.terminalSessions
        if !terminals.isEmpty {
            let pending = terminals.filter(\.pending).count
            if pending == terminals.count {
                return .init(access: .terminals, title: "Opening Terminal",
                             detail: pending == 1
                                 ? "A paired device is opening Terminal on this Mac."
                                 : "\(pending) paired devices are opening Terminal on this Mac.",
                             symbol: "terminal")
            }
            if terminals.count == 1, let only = terminals.first {
                return .init(access: .terminals, title: "Terminal",
                             detail: "\(StatusText.shortName(only.recipientName)) selected Terminal.",
                             symbol: "terminal")
            }
            return .init(access: .terminals, title: "\(terminals.count) Terminals",
                         detail: "Paired devices have Terminal sessions on this Mac.",
                         symbol: "terminal")
        }
        if coordinator.sharingOneWindow {
            return .init(access: .finishing, title: "Finishing the Share…", symbol: "macwindow")
        }
        if case .failed = coordinator.status.snapshot.network {
            return .init(access: .unavailable, title: status.header, detail: status.subtitle)
        }
        let viewers = coordinator.scopedRecipients
        if viewers.isEmpty {
            let paired = coordinator.status.snapshot.remote?.paired.isEmpty == false
            return .init(access: paired ? .waiting : .pair, title: "No device connected",
                         detail: paired ? "Open this Mac in AppShare on a paired device." : nil,
                         notice: coordinator.liveScopedWindowNote)
        }
        let title = viewers.count == 1 ? viewerName(for: viewers[0].id, coordinator: coordinator)
            : "\(viewers.count) devices connected"
        return .init(access: .ready, title: title, notice: coordinator.liveScopedWindowNote)
    }

    private static func viewerName(for id: ObjectIdentifier, coordinator: StreamCoordinator) -> String {
        coordinator.status.snapshot.devices.first(where: { $0.id == id })?.name.map(StatusText.shortName) ?? "Viewer"
    }
}
