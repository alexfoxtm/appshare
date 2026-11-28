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
        case signedInRemotely
        case sharing
        case finishing
        case desktop

        var action: MenuEntry.Action? {
            switch self {
            case .pair: .showPairing
            case .ready: .shareOneWindow
            case .choosing, .signedInRemotely, .sharing: .stopWindowShare
            case .unavailable, .waiting, .finishing, .desktop: nil
            }
        }

        var buttonTitle: String {
            switch self {
            case .pair: "Pair Device…"
            case .choosing: "Cancel Window Choice"
            case .signedInRemotely: "End Screen Sharing"
            case .sharing: "Stop Sharing"
            default: "Share Window…"
            }
        }

        var buttonIdentifier: String {
            switch self {
            case .pair: "appshare-menu-pair-device"
            case .choosing: "appshare-menu-cancel-window-choice"
            case .signedInRemotely: "appshare-menu-end-remote-sign-in"
            case .sharing: "appshare-menu-stop-sharing"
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
        case viewOnly
        case ready

        init(capture: CaptureReadiness, accessibility: Bool) {
            switch capture {
            case .unchecked: self = .unchecked
            case .checking: self = .checking
            case .denied: self = .denied
            case .unavailable(let reason): self = .unverified(reason)
            case .ready(0): self = .noWindows
            case .ready: self = accessibility ? .ready : .viewOnly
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
            case .viewOnly: "View Only"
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
            case .viewOnly: "Enable Accessibility for keyboard and pointer control."
            case .ready: nil
            }
        }

        var symbol: String {
            switch self {
            case .checking, .unchecked, .noWindows: "macwindow"
            case .unverified(.locked): "lock"
            case .denied, .unverified: "exclamationmark.triangle"
            case .viewOnly: "eye"
            case .ready: "checkmark.circle"
            }
        }

        var canCapture: Bool { self == .ready || self == .viewOnly || self == .noWindows }
    }

    static let width: CGFloat = 356
    private static let networkImage = Bundle.main.url(forResource: "AppShareNetwork", withExtension: "svg")
        .flatMap { NSImage(contentsOf: $0) }
    static var hasCanonicalNetworkIcon: Bool { networkImage != nil }
    let session: Session
    var readiness: Readiness? = nil
    let attention: [StatusPresentation.Attention]
    let canPair: Bool
    let networkState: String?
    var fileTransferRecipients: [String] = []
    var fileTransfer = FileTransferStatus()
    var activeTerminalCount = 0
    let perform: (MenuEntry.Action) -> Void
    let dismiss: () -> Void
    let showTools: () -> Void
    var checkAccess: () -> Void = {}
    var dismissFileTransfer: () -> Void = {}

    private var idleReadiness: Readiness? {
        switch session.access {
        case .pair, .waiting, .ready: readiness
        case .unavailable, .choosing, .signedInRemotely, .sharing, .finishing, .desktop: nil
        }
    }

    private var noticesOutsideReadiness: [StatusPresentation.Attention] {
        guard idleReadiness != nil else { return attention }
        return attention.filter {
            switch $0.action {
            case .allowScreenRecording, .allowAccessibility: false
            default: true
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.lg) {
            header
            shareSection
            if activeTerminalCount > 0 {
                HStack {
                    Label(activeTerminalCount == 1 ? "Terminal active" : "\(activeTerminalCount) terminals active",
                          systemImage: "terminal")
                        .font(.callout)
                    Spacer()
                    Button("End Sessions") { perform(.stopMacTerminals) }
                        .appShareSecondaryAction()
                }
            }
            if !fileTransferRecipients.isEmpty || fileTransfer.phase != .idle {
                fileTransferSection
            }
            if !noticesOutsideReadiness.isEmpty { notices(noticesOutsideReadiness) }
            if let networkState {
                AppShareAppearance.divider
                Button {
                    perform(.showSettingsTab(.remoteAccess))
                } label: {
                    HStack(spacing: AppShareDesign.Layout.iconGap) {
                        networkIcon
                            .frame(width: AppShareDesign.Layout.iconSlot)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: AppShareDesign.Layout.lineGap) {
                            Text("AppShare Network").font(.callout.weight(.semibold))
                            Text(networkState).font(.caption).foregroundStyle(AppShareAppearance.secondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppShareAppearance.secondary)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: AppShareDesign.MinTarget.mac)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("appshare-menu-network")
            }
            AppShareAppearance.divider
            HStack(spacing: AppShareDesign.Space.sm) {
                if session.access != .pair || (idleReadiness != nil && idleReadiness != .ready) {
                    Button(session.access == .waiting ? "Pair Another…" : "Pair Device…") { perform(.showPairing) }
                        .appShareSecondaryAction()
                        .disabled(!canPair)
                        .help("Pair a device on the local network")
                        .accessibilityIdentifier("appshare-menu-pair-device")
                }
                Spacer(minLength: 0)
                Button("Settings…") { perform(.showSettings) }
                    .appShareSecondaryAction()
                    .keyboardShortcut(",", modifiers: .command)
                    .accessibilityIdentifier("appshare-menu-settings")
                iconButton("ellipsis", label: "More Actions", action: showTools)
                    .accessibilityIdentifier("appshare-menu-more")
            }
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
            .frame(width: 20, height: 20)
    }

    private var header: some View {
        HStack(spacing: AppShareDesign.Layout.iconGap) {
            Image(nsImage: StatusGlyph.image(.streaming))
                .resizable()
                .renderingMode(.template)
                .aspectRatio(contentMode: .fit)
                .frame(width: AppShareDesign.Layout.iconSlot, height: AppShareDesign.Layout.iconSlot)
                .accessibilityHidden(true)
            Text("AppShare")
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            iconButton("xmark", label: "Close AppShare Menu", action: dismiss)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("appshare-menu-close")
        }
    }

    private var shareSection: some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.md) {
            HStack(alignment: .top, spacing: AppShareDesign.Layout.iconGap) {
                Image(systemName: idleReadiness?.symbol ?? session.symbol)
                    .font(.system(size: AppShareDesign.Space.lg, weight: .semibold))
                    .frame(width: AppShareDesign.Layout.iconSlot, height: AppShareDesign.Layout.iconSlot)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: AppShareDesign.Layout.lineGap) {
                    Text(idleReadiness?.title ?? session.title)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    if let readiness = idleReadiness {
                        if readiness.canCapture {
                            Text(session.title).foregroundStyle(AppShareAppearance.secondary)
                        }
                        if let detail = readiness.detail ?? (session.access == .waiting ? session.detail : nil) {
                            Text(detail).foregroundStyle(AppShareAppearance.secondary)
                        }
                    } else if let detail = session.detail {
                        Text(detail)
                            .foregroundStyle(AppShareAppearance.secondary)
                    }
                }
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            if let notice = session.notice { Warning(notice).font(.callout) }
            shareActions
                .padding(.leading, AppShareDesign.Layout.iconSlot + AppShareDesign.Layout.iconGap)
        }
        .padding(AppShareDesign.Layout.gutter)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppShareAppearance.surface, in: RoundedRectangle(cornerRadius: AppShareDesign.Layout.cardRadius))
    }

    @ViewBuilder private var shareActions: some View {
        switch idleReadiness {
        case .unchecked, .unverified:
            Button("Check Access", action: checkAccess)
                .appSharePrimaryAction()
                .accessibilityIdentifier("appshare-menu-check-access")
        case .noWindows:
            Button("Refresh Windows", action: checkAccess)
                .appSharePrimaryAction()
                .accessibilityIdentifier("appshare-menu-check-access")
        case .checking:
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Checking screen access")
        case .denied:
            Button("Open Permissions…") { perform(.showSettingsTab(.permissions)) }
                .appSharePrimaryAction()
                .accessibilityIdentifier("appshare-menu-open-permissions")
        case .viewOnly:
            VStack(alignment: .leading, spacing: AppShareDesign.Space.sm) {
                Button("Enable Control…") { perform(.allowAccessibility) }
                    .appSharePrimaryAction()
                    .accessibilityIdentifier("appshare-menu-enable-control")
                if session.access == .ready {
                    Button("Share Window…") { perform(.shareOneWindow) }
                        .appShareSecondaryAction()
                        .accessibilityIdentifier("appshare-menu-share-window")
                }
            }
        case .ready, nil:
            if let action = session.access.action {
                Button(session.access.buttonTitle) { perform(action) }
                    .appSharePrimaryAction()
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
                case .showGeneral:
                    noticeButton(row, action: .showSettingsTab(.general), identifier: "appshare-menu-general-alert")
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
        .appShareSecondaryAction()
        .frame(minWidth: AppShareDesign.MinTarget.mac, minHeight: AppShareDesign.MinTarget.mac)
        .help(label)
        .accessibilityLabel(label)
    }

    @ViewBuilder private var fileTransferSection: some View {
        switch fileTransfer.phase {
        case .idle:
            Button { perform(.sendFile) } label: {
                HStack(spacing: AppShareDesign.Layout.iconGap) {
                    Image(systemName: "doc.badge.arrow.up")
                        .font(.system(size: AppShareDesign.Space.lg, weight: .semibold))
                        .frame(width: AppShareDesign.Layout.iconSlot, height: AppShareDesign.Layout.iconSlot)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: AppShareDesign.Layout.lineGap) {
                        Text("Send File…").font(.callout.weight(.semibold))
                        Text(fileTransferRecipients.count == 1
                             ? "To \(fileTransferRecipients[0])"
                             : "\(fileTransferRecipients.count) devices available")
                            .font(.caption)
                            .foregroundStyle(AppShareAppearance.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppShareAppearance.secondary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, AppShareDesign.Layout.gutter)
                .padding(.vertical, AppShareDesign.Space.md)
                .frame(maxWidth: .infinity, minHeight: AppShareDesign.MinTarget.mac, alignment: .leading)
                .background(AppShareAppearance.surface, in: RoundedRectangle(cornerRadius: AppShareDesign.Layout.cardRadius))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("appshare-menu-send-file")
        case .preparing(let fileName, let recipientName):
            fileTransferCard(symbol: "doc.badge.arrow.up", title: "Preparing file…",
                             detail: "\(fileName) · \(StatusText.shortName(recipientName))") {
                HStack(spacing: AppShareDesign.Space.sm) {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { perform(.cancelFileTransfer) }
                        .appShareSecondaryAction()
                        .accessibilityIdentifier("appshare-menu-cancel-file")
                }
            }
        case .waitingForAcceptance(let fileName, let recipientName, let size):
            fileTransferCard(symbol: "doc.badge.arrow.up",
                             title: "Waiting for \(StatusText.shortName(recipientName))…",
                             detail: "\(fileName) · \(Self.formatBytes(size))") {
                Button("Cancel") { perform(.cancelFileTransfer) }
                    .appShareSecondaryAction()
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
                    Button("Cancel") { perform(.cancelFileTransfer) }
                        .appShareSecondaryAction()
                        .accessibilityIdentifier("appshare-menu-cancel-file")
                }
            }
        case .completed(let fileName, let recipientName):
            fileTransferCard(symbol: "checkmark.circle", title: "File delivered",
                             detail: "\(fileName) sent to \(StatusText.shortName(recipientName)). Choose Save on the device.") {
                HStack(spacing: AppShareDesign.Space.sm) {
                    if !fileTransferRecipients.isEmpty {
                        Button("Send Another…") {
                            dismissFileTransfer()
                            perform(.sendFile)
                        }
                        .appShareSecondaryAction()
                        .accessibilityIdentifier("appshare-menu-send-file")
                    }
                    Button("Dismiss", action: dismissFileTransfer)
                        .appShareSecondaryAction()
                }
            }
        case .failed(let fileName, let message):
            fileTransferCard(symbol: "exclamationmark.triangle",
                             title: fileName.map { "Couldn’t send \($0)" } ?? "File transfer stopped",
                             detail: message) {
                HStack(spacing: AppShareDesign.Space.sm) {
                    if !fileTransferRecipients.isEmpty {
                        Button("Send File…") {
                            dismissFileTransfer()
                            perform(.sendFile)
                        }
                        .appShareSecondaryAction()
                        .accessibilityIdentifier("appshare-menu-send-file")
                    }
                    Button("Dismiss", action: dismissFileTransfer)
                        .appShareSecondaryAction()
                }
            }
        }
    }

    private func fileTransferCard<Actions: View>(symbol: String, title: String, detail: String,
                                                 @ViewBuilder actions: () -> Actions) -> some View {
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
                        .lineLimit(3)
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
            AppShareStatusPanel(session: session, readiness: readiness, attention: model.presentation.attention,
                                canPair: model.presentation.canPair, networkState: networkState,
                                fileTransferRecipients: recipients,
                                fileTransfer: model.coordinator?.fileTransferStatus ?? .init(),
                                activeTerminalCount: model.coordinator?.status.snapshot.activeTerminalCount ?? 0,
                                perform: perform, dismiss: dismiss, showTools: showTools,
                                checkAccess: model.permissions.checkCaptureAccess,
                                dismissFileTransfer: { model.coordinator?.dismissFileTransferStatus() })
        }
    }

    private var readiness: AppShareStatusPanel.Readiness {
        // The observable permission model keeps checking visible through the whole explicit
        // request. Sample the coordinator directly otherwise so a verdict aging out also renders.
        let capture = model.permissions.captureReadiness == .checking
            ? .checking : model.coordinator?.captureReadiness ?? .unchecked
        return .init(capture: capture, accessibility: model.permissions.accessibility)
    }

    private var networkState: String? {
        guard model.showsTailscale else { return nil }
        switch model.tailscale.state {
        case .connected: return "Signed in · Pair away from home"
        case .signedOut: return "Signed out · Sign in for remote pairing"
        default: return model.tailscale.state.title
        }
    }

    private var session: AppShareStatusPanel.Session {
        let status = model.presentation
        guard let coordinator = model.coordinator else {
            return .init(access: .unavailable, title: status.header, detail: status.subtitle)
        }
        guard coordinator.scopedWindowMode else {
            return .init(access: .desktop, title: "Full Desktop Access",
                         detail: "Connected devices can view and control this Mac.", symbol: "display")
        }
        if let viewer = coordinator.publishedWindowRecipientName {
            return .init(access: .sharing, title: status.source?.title ?? "Shared window",
                         detail: "Sharing with \(StatusText.shortName(viewer))",
                         notice: coordinator.scopedWindowNote, symbol: "macwindow")
        }
        if coordinator.screenSignInHandoffHeld {
            return .init(access: .signedInRemotely, title: "Remote sign-in connected",
                         detail: "Apple Screen Sharing is connected while your device chooses an app.",
                         symbol: "display")
        }
        if chooserIsShowing() || coordinator.windowChoiceInProgress {
            return .init(access: .choosing, title: "Choosing an App", detail: "The viewer is selecting what to share.",
                         notice: coordinator.scopedWindowNote, symbol: "macwindow")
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
            return .init(access: paired ? .waiting : .pair, title: "No viewer connected",
                         detail: paired ? "Open this Mac in AppShare on a paired device." : nil,
                         notice: coordinator.scopedWindowNote)
        }
        let viewerName = viewerName(for: viewers[0].id, coordinator: coordinator)
        return .init(access: .ready, title: viewers.count == 1 ? "\(viewerName) connected" : "\(viewers.count) viewers connected",
                     notice: coordinator.scopedWindowNote)
    }

    private func viewerName(for id: ObjectIdentifier, coordinator: StreamCoordinator) -> String {
        coordinator.status.snapshot.devices.first(where: { $0.id == id })?.name.map(StatusText.shortName) ?? "Viewer"
    }
}
