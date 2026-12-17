import AppKit
import SwiftUI
import SillHostCore
import StreamProtocol

/// One line of the status menu, as data. `MenuBuilder` makes the list, the status item turns it
/// into NSMenuItems, and the previews hook prints it to menu.txt, so the three cannot disagree.
struct MenuEntry: Equatable {
    /// `status`: the menu's first item while the header is all there is to say (StatusMenuTop).
    enum Kind: Equatable { case card, status, item, separator }
    enum Action: Equatable {
        case none
        case allowScreenRecording, allowAccessibility, openPrivacy, checkCaptureAccess
        /// The exact Privacy & Security pane for a Terminal refusal (Files & Folders or Full Disk Access).
        case openPrivacyPane(PermissionStep)
        /// These two are absolute, like the radio items: each sets what the item offered when the
        /// menu was built (on when it showed unchecked). A device can change the setting while the
        /// menu is open, which does not rebuild it, and a toggle would then do the opposite of what
        /// the item shows.
        case setVirtualDisplay(Bool)
        case setDirectWireless(Bool)
        case setSendAudio(Bool)
        case setBitrate(Int)
        case toggleLaunchAtLogin
        case showLog, showSettings, quit
        case shareOneWindow, stopWindowShare
        /// Cancelling the Mac's own window chooser closes only that window: its close already
        /// cancels its approval, so no global share shutdown runs (no viewer-mode reset, no
        /// terminal detach, no screen sign-in end).
        case cancelWindowChoice
        /// Ends the Mac's approved Mirror control (input and consent); the display keeps sharing.
        case stopMirrorControl(StreamCoordinator.MirrorStopTarget)
        /// Gives that device control again after Stop Control at the Mac.
        case allowMirrorControl(StreamCoordinator.MirrorStopTarget)
        case stopTerminal(StreamCoordinator.TerminalStopTarget)
        case setDesktopMode(Bool)
        case sendFile, stopMacTerminals
        /// The outgoing transfer's own identity, carried so a click can only act on the transfer
        /// the item was built for: never a newer one, even when it shows the same file, device
        /// and phase. Cancel checks it is still running; Dismiss also carries the finished phase
        /// it showed, so a result that changed since is not cleared unseen.
        case cancelFileTransfer(UUID), dismissFileTransfer(UUID, FileTransferStatus.Phase)
        /// An incoming file's own actions: each carries the transfer's token, and the handler
        /// checks it against the live status before acting (the menu may have stayed open).
        case cancelIncomingFile(UUID), revealIncomingFile(UUID), dismissIncomingFile(UUID)
        /// Settings on one tab (Remote Access…); the plain `showSettings` stays for ⌘,. (Swift
        /// allows no second case named `showSettings`.)
        case showSettingsTab(SettingsTab)
        /// Pair Device…: a pairing window, or the open one brought forward.
        case showPairing
        /// "‹device› Wants to Pair": the window that shows its code brought forward, else one
        /// opened on the Mac, asked by that device.
        case showPairingRequest(name: String, showing: Bool)
        /// Sill 0.4 Is Available…: the release's page on GitHub, in the browser (UpdateChecker).
        case openUpdate(URL)
    }

    var kind: Kind
    var title = ""
    var subtitle: String?
    var checked = false
    var enabled = true
    /// A warning symbol in front: something needs the user.
    var attention = false
    /// ⌘ plus this key.
    var key = ""
    var action: Action = .none
    var children: [MenuEntry] = []
    /// The item's help tag (its tooltip, and VoiceOver's help).
    var help: String?

    static let separator = MenuEntry(kind: .separator)
}

/// Launch at login as the menu shows it.
struct LoginState: Equatable {
    var available: Bool
    var on: Bool
    var needsApproval: Bool
    var error: String?
}

/// The status menu, top to bottom. Titles are title case, subtitles sentence case. The controls
/// mirror the Settings window and only ever set the app's settings.
enum MenuBuilder {
    /// Update Now as the menu's update item needs it (AppUpdater.menu). `.none`: not in this build, and
    /// the item is what it was before Update Now.
    struct UpdateMenuState: Equatable {
        var phase: UpdateInstallPolicy.Phase = .idle
        var available = false
        var refusal: UpdateInstallPolicy.Refusal?
        /// This Sill is a nightly: its build, for the item's "You have nightly 0.6.2 (1597)".
        var runningBuild: Int?

        static let none = UpdateMenuState()
    }

    /// `update`: a newer release the update check found, and this Sill's version: one item right
    /// after the card and anything needing attention. The glyph never changes for it: the attention
    /// glyph means Sill needs the person before it can work, and an update needs nothing. With Update
    /// Now available (`install`) the item opens Settings › General, where its button is, and says how
    /// an update under way goes; otherwise it opens the release's page, as before.
    static func entries(presentation p: StatusPresentation, config: HostConfig, login: LoginState,
                        permissions: PermissionState,
                        update: (offer: UpdatePolicy.Offer, running: SillVersion)? = nil,
                        install: UpdateMenuState = .none,
                        discovery: DiscoveryStatus? = nil,
                        incoming: IncomingFileSummary? = nil,
                        appName: String = AppModel.displayName) -> [MenuEntry] {
        var menu: [MenuEntry] = [statusEntry(p)]
        for a in p.attention {
            let action: MenuEntry.Action = switch a.action {
            case .allowScreenRecording: .allowScreenRecording
            case .allowAccessibility: .allowAccessibility
            case .showRemoteAccess: .showSettingsTab(.remoteAccess)
            case .showDevices: .showSettingsTab(.devices)
            case .showConnection: .showSettingsTab(.connection)
            case .pairingRequest(let name, let showing): .showPairingRequest(name: name, showing: showing)
            case .none: .none
            }
            menu.append(MenuEntry(kind: .item, title: a.title, subtitle: a.subtitle, enabled: action != .none,
                                  attention: true, action: action))
        }
        if let update {
            if install.available {
                let item = UpdateInstallPolicy.menuItem(install.phase, offered: update.offer.version, running: update.running,
                                                        available: true, refusal: install.refusal, offeredBuild: update.offer.build,
                                                        runningBuild: install.runningBuild)
                menu.append(MenuEntry(kind: .item, title: item.title, subtitle: item.subtitle,
                                      action: item.opensSettings ? .showSettingsTab(.general) : .openUpdate(update.offer.url)))
            } else {
                menu.append(MenuEntry(kind: .item, title: UpdatePolicy.menuTitle(update.offer),
                                      subtitle: UpdatePolicy.menuSubtitle(running: update.running), action: .openUpdate(update.offer.url)))
            }
        }
        // Not beside a warning: an attention item already names its problem and opens its pane.
        if p.attention.isEmpty, let discovery = discoveryEntry(discovery) { menu.append(discovery) }
        if let incoming { menu.append(contentsOf: incomingEntries(incoming)) }
        menu.append(.separator)

        // What is connected, and what to do about it, comes before tuning: the
        // first screen answers "what is connected, what is shared, what next".
        if p.remoteAccessNote != nil {
            menu.append(MenuEntry(kind: .item, title: "Pair Device…", enabled: p.canPair, action: .showPairing))
        }
        menu.append(MenuEntry(kind: .item, title: "Devices…", action: .showSettingsTab(.devices)))
        menu.append(MenuEntry(kind: .item, title: "Permissions", children: [
            permissions.screenRecording
                ? MenuEntry(kind: .item, title: "Screen Recording: Allowed", enabled: false)
                : MenuEntry(kind: .item, title: "Screen Recording: Not Allowed…", action: .allowScreenRecording),
            permissions.accessibility
                ? MenuEntry(kind: .item, title: "Accessibility: Allowed", enabled: false)
                : MenuEntry(kind: .item, title: "Accessibility: Not Allowed…", action: .allowAccessibility),
            .separator,
            MenuEntry(kind: .item, title: "Open Privacy & Security…", action: .openPrivacy),
        ]))
        menu.append(.separator)

        var quality = QualityPreset.allCases.map { preset in
            MenuEntry(kind: .item, title: preset.title, checked: config.bitrate == preset.rawValue, action: .setBitrate(preset.rawValue))
        }
        if QualityPreset(rawValue: config.bitrate) == nil {
            quality.append(MenuEntry(kind: .item, title: QualityPreset.title(forBitrate: config.bitrate), checked: true, enabled: false))
        }
        // The home quality, as ever; while every connected device is away, the subtitle says which
        // quality runs instead (the away one is set in Settings › Streaming, never here).
        let qualityNote = p.away
            ? "Away from home now: \(QualityPreset.shortTitle(bitrate: config.awayBitrate, captureScale: Double(config.awayCaptureScale)))"
            : "Per 60 fps; a 120 fps stream gets twice as much"
        // The picture's own controls, together: one submenu, opened only when tuning. Frame rate and
        // resolution are not quick toggles: they live in Settings › Display, one step away, rather
        // than doubling this submenu's length.
        menu.append(MenuEntry(kind: .item, title: "Streaming Options", children: [
            MenuEntry(kind: .item, title: "Virtual Display", subtitle: p.virtualDisplayNote,
                      checked: config.virtualDisplay, action: .setVirtualDisplay(!config.virtualDisplay)),
            MenuEntry(kind: .item, title: "Quality", subtitle: qualityNote, children: quality),
            // The last of what streams: the sound of it (docs/audio-plan.md §6), a beta, which its title
            // says (in the title, so menu.txt and VoiceOver have it too). Absolute, like Virtual Display:
            // it sets the value it showed.
            MenuEntry(kind: .item, title: "Send Audio (Beta)", subtitle: "The Mac keeps playing it too",
                      checked: config.sendAudio, action: .setSendAudio(!config.sendAudio)),
            .separator,
            MenuEntry(kind: .item, title: "Display Settings…", action: .showSettingsTab(.display)),
        ]))

        var loginNote: String?
        if !login.available { loginNote = "Available when \(appName) runs from its app bundle" }
        else if let error = login.error { loginNote = error }
        else if login.needsApproval { loginNote = "Approve \(appName) in System Settings › Login Items" }
        // How Sill runs on this Mac, not the picture: devices reach it over peer-to-peer Wi-Fi too.
        // Here as well as in Settings because it is situational (on in a café, off at home).
        var more: [MenuEntry] = [
            MenuEntry(kind: .item, title: "Direct Wireless Connection",
                      subtitle: "No shared network needed; Wi\u{2011}Fi streams can stutter",
                      checked: config.directWireless, action: .setDirectWireless(!config.directWireless)),
        ]
        // Opens the pane rather than toggling: turning it on is worth reading what it does, and the
        // internet switch stays one deliberate step deeper, never in the menu.
        if let note = p.remoteAccessNote {
            more.append(MenuEntry(kind: .item, title: "Remote Access…", subtitle: note, action: .showSettingsTab(.remoteAccess)))
        }
        more.append(MenuEntry(kind: .item, title: "Launch at Login", subtitle: loginNote, checked: login.on,
                              enabled: login.available, action: .toggleLaunchAtLogin))
        more.append(MenuEntry(kind: .item, title: "Show Log…", action: .showLog))
        menu.append(MenuEntry(kind: .item, title: "More", children: more))
        menu.append(MenuEntry(kind: .item, title: "Settings…", key: ",", action: .showSettings))
        menu.append(.separator)
        menu.append(MenuEntry(kind: .item, title: "Quit \(appName)", key: "q", action: .quit))
        return menu
    }

    /// The menu's first item: the status line while the header is all there is to say, which AppKit
    /// draws as any disabled item, else the card with the explanation, what streams and the devices.
    static func statusEntry(_ p: StatusPresentation) -> MenuEntry {
        guard p.isStatusLine else { return MenuEntry(kind: .card, title: p.header) }
        return MenuEntry(kind: .status, title: p.header, enabled: false, help: StatusText.statusLineHelp(p))
    }

    /// The live menu for `model` as it would open now (the status item's rebuild, and
    /// -SillPrintMenuAfter): its presentation, settings, login item, permissions and any update the
    /// check found. `live`: called again while the menu stays open, so it only reads state (the
    /// update check's refresh runs once, when the menu opens).
    @MainActor
    static func entries(for model: AppModel, chooserOpen: Bool = false, live: Bool = false) -> [MenuEntry] {
        let login = LoginState(available: model.loginItem.available, on: model.loginItem.isOn,
                               needsApproval: model.loginItem.needsApproval, error: model.loginItem.error)
        let permissions = PermissionState(screenRecording: model.permissions.screenRecording,
                                          accessibility: model.permissions.accessibility)
        // Update Now's own choice where it has one (a nightly), else the check's.
        let update = AppModel.isAppShare ? nil : (model.updater.offered ?? model.updates.offer).flatMap {
            offer in model.updates.runningVersion.map { (offer: offer, running: $0) }
        }
        if update != nil, !live { model.updater.refresh() }
        var menu = entries(presentation: model.presentation, config: model.settings.config, login: login, permissions: permissions,
                           update: update, install: model.updater.menu,
                           discovery: model.synthetic || model.coordinator == nil
                               ? nil : DiscoveryStatus(network: model.permissions.checklist.network),
                           incoming: model.coordinator.flatMap { incomingSummary($0.incomingFileStatus) },
                           appName: AppModel.displayName)
        if let coordinator = model.coordinator, !model.synthetic {
            if coordinator.scopedWindowMode {
                let sharing = coordinator.sharingOneWindow
                MenuBuilder.remove(from: &menu) { entry in
                    switch entry.action {
                    case .setVirtualDisplay, .setSendAudio: true
                    default: false
                    }
                }
                // Use the same live session and capture state as the SwiftUI panel.
                var primary: [MenuEntry]
                if AppModel.isAppShare {
                    let session = LiveAppShareStatusPanel.session(for: model, chooserOpen: chooserOpen)
                    primary = compactShareActions(access: session.access,
                                                  readiness: LiveAppShareStatusPanel.readiness(for: model))
                    // Beside Stop, never in its place: the live share's own warning, which the
                    // panel already carries, and which an open menu re-reads with the rest.
                    if let notice = ShareNotice.active(coordinator.scopedWindowNoteRecord,
                                                       owner: coordinator.liveShareNoteOwner,
                                                       sharing: session.access == .sharing,
                                                       mirror: coordinator.mirrorRecipientName != nil) {
                        primary.append(MenuEntry(kind: .item, title: "Sharing Warning", subtitle: notice,
                                                 enabled: false, attention: true, help: notice))
                    }
                    if primary.contains(where: { $0.action == .showSettingsTab(.permissions) }) {
                        // Top level only: the Permissions submenu row is the
                        // only recovery for a denied grant and must survive
                        // while its duplicate shortcut is removed.
                        menu.removeAll { $0.action == .allowScreenRecording }
                    }
                } else {
                    let choosing = !sharing && coordinator.windowChoiceInProgress
                    // The Mac's own chooser cancels itself on close: its approval task is
                    // cancelled in windowWillClose/onDisappear. Cancelling it must not run
                    // the global shutdown (viewer-mode reset, terminal detach, screen
                    // sign-in end) that stopScopedShareAtMac performs.
                    let localCancel = chooserOpen && !sharing && !coordinator.screenSignInHandoffHeld
                    let title: String
                    let action: MenuEntry.Action
                    if sharing { title = "Stop Sharing"; action = .stopWindowShare }
                    else if coordinator.screenSignInHandoffHeld { title = "End Screen Sharing"; action = .stopWindowShare }
                    else if localCancel { title = "Cancel Window Choice"; action = .cancelWindowChoice }
                    else if choosing { title = "Cancel Window Choice"; action = .stopWindowShare }
                    else { title = "Share One Window…"; action = .shareOneWindow }
                    primary = [MenuEntry(kind: .item, title: title, subtitle: coordinator.liveScopedWindowNote,
                                         action: action)]
                }
                menu.insert(contentsOf: primary, at: 1)
                var next = 1 + primary.count
                // The Mac's visible authority over each independent session: Mirror's input
                // control and every dedicated Terminal, separate items from Stop Sharing, which
                // keeps the picture. Read live at each open, so a grant and a withdrawal both
                // show on the next open, and acting rebuilds immediately.
                for row in LiveIndependentSessions(coordinator: coordinator).rows {
                    switch row {
                    case let .mirror(mirror):
                        if mirror.stopped {
                            menu.insert(MenuEntry(kind: .item, title: "Allow Control",
                                                  subtitle: "Give \(mirror.recipient ?? "this device") control again",
                                                  action: .allowMirrorControl(mirror.target)), at: next)
                        } else {
                            menu.insert(MenuEntry(kind: .item, title: "Stop Control",
                                                  subtitle: "Control stays off for \(mirror.recipient ?? "this device") until you allow it",
                                                  attention: true, action: .stopMirrorControl(mirror.target)), at: next)
                        }
                    case let .terminal(terminal):
                        menu.insert(MenuEntry(kind: .item, title: terminal.menuTitle,
                                              subtitle: terminal.menuSubtitle, attention: terminal.pending,
                                              action: .stopTerminal(terminal.target)), at: next)
                    }
                    next += 1
                }
                let fileRows = outgoingEntries(coordinator.fileTransferStatus,
                                               canSend: !coordinator.fileTransferRecipients.isEmpty,
                                               locked: coordinator.isLocked)
                menu.insert(contentsOf: fileRows, at: next)
                next += fileRows.count
                if coordinator.status.snapshot.activeTerminalCount > 0 || model.terminalEndProblem {
                    menu.insert(MenuEntry(kind: .item, title: "End Terminal Sessions", action: .stopMacTerminals), at: next)
                    next += 1
                }
                if let hint = coordinator.status.snapshot.terminalAccessHint {
                    // One tap: the pane that grants the refused folder, never a generic privacy page.
                    menu.insert(MenuEntry(kind: .item, title: hint.menuTitle, subtitle: hint.menuSubtitle,
                                          attention: true, action: .openPrivacyPane(hint.step)), at: next)
                    next += 1
                }
                if model.terminalEndProblem {
                    menu.insert(MenuEntry(kind: .item, title: "Terminal End Unconfirmed",
                                          subtitle: "Try End Terminal Sessions again.", enabled: false, attention: true), at: next)
                }
            } else {
                menu.insert(MenuEntry(kind: .item, title: "Full Desktop Access Enabled",
                                      subtitle: "Connected devices can view and control this Mac",
                                      enabled: false, attention: AppModel.isAppShare), at: 1)
            }
        }
        if AppModel.isAppShare {
            if model.localDesktopMode {
                MenuBuilder.remove(from: &menu) { if case .setDirectWireless = $0.action { return true }; return false }
            }
            if AppModel.bundled, model.coordinator != nil, !model.synthetic {
                // Never inside the "More" submenu: an active desktop mode and its exit must stay one
                // obvious step away. While desktop access is on, the exit sits directly under the
                // warning that says so; otherwise the way in sits above More.
                let position = model.localDesktopMode
                    ? (menu.firstIndex(where: { $0.title == "Full Desktop Access Enabled" }).map { $0 + 1 }
                       ?? menu.firstIndex(where: { $0.title == "More" }) ?? menu.endIndex)
                    : (menu.firstIndex(where: { $0.title == "More" }) ?? menu.endIndex)
                menu.insert(MenuEntry(kind: .item, title: model.localDesktopMode ? "Return to Window Sharing" : "Start Full Desktop Mode…",
                                      action: .setDesktopMode(!model.localDesktopMode)), at: position)
            }
            MenuBuilder.remove(from: &menu) { $0.action == .showSettingsTab(.remoteAccess) }
        }
        if model.showsTailscale, let index = menu.firstIndex(where: { $0.title == "Permissions" }) {
            menu.insert(MenuEntry(kind: .item, title: "AppShare Network…", subtitle: model.tailscale.state.title,
                                  action: .showSettingsTab(.remoteAccess)), at: index + 1)
        }
        return menu
    }

    /// Removes matching items anywhere in the menu, submenus included: a
    /// setting that is no longer applicable must disappear wherever it moved.
    static func remove(from menu: inout [MenuEntry], where matches: (MenuEntry) -> Bool) {
        menu.removeAll(where: matches)
        for index in menu.indices where !menu[index].children.isEmpty {
            remove(from: &menu[index].children, where: matches)
        }
    }

    /// The live share's warning in the native menu: the current share's own note, and only while
    /// that exact share is live. Mirror, Terminal and idle have their own state, so a note left
    /// from an earlier session is never shown there.
    enum ShareNotice {
        static func active(_ note: LiveShareNote?, owner live: LiveShareNoteOwner?,
                           sharing: Bool, mirror: Bool) -> String? {
            LiveShareNote.shown(note, owner: live, sharing: sharing, mirror: mirror)
        }
    }

    static func compactShareActions(access: AppShareStatusPanel.Access, readiness: AppShareStatusPanel.Readiness) -> [MenuEntry] {
        if access.checksCapture {
            switch readiness {
            case .denied:
                return [MenuEntry(kind: .item, title: "Open Permissions…", action: .showSettingsTab(.permissions))]
            case .unchecked, .unverified:
                return [MenuEntry(kind: .item, title: "Check Access", action: .checkCaptureAccess)]
            case .noWindows:
                return [MenuEntry(kind: .item, title: "Refresh Windows", action: .checkCaptureAccess)]
            case .checking:
                return []
            case .ready:
                break
            }
        }
        // Pair Device remains reachable from the context menu’s regular device action.
        guard let action = access.action, action != .showPairing else { return [] }
        return [MenuEntry(kind: .item, title: access.buttonTitle, action: action)]
    }

    /// Discovery's row: quietly that it is checking, or the one step that helps when devices
    /// can't find this Mac. Nil while it is discoverable.
    static func discoveryEntry(_ discovery: DiscoveryStatus?) -> MenuEntry? {
        guard let discovery, let title = discovery.title else { return nil }
        let action: MenuEntry.Action = switch discovery.phase {
        case .unavailable: .openPrivacyPane(.localNetwork)
        case .failed, .hostUnavailable, .firewall: .showSettingsTab(.connection)
        case .checking, .discoverable: .none
        }
        return MenuEntry(kind: .item, title: title, subtitle: discovery.detail,
                         enabled: !discovery.checking, attention: discovery.attention, action: action)
    }

    /// An incoming file's status and native actions, each carrying its exact transfer token.
    static func incomingEntries(_ incoming: IncomingFileSummary) -> [MenuEntry] {
        switch incoming.phase {
        case .receiving:
            return [MenuEntry(kind: .item, title: "Receiving \(incoming.name)", subtitle: incoming.progress, enabled: false),
                    MenuEntry(kind: .item, title: "Cancel Receiving", action: .cancelIncomingFile(incoming.token))]
        case .saved:
            return [MenuEntry(kind: .item, title: "Saved \(incoming.name)", subtitle: incoming.folder, enabled: false),
                    MenuEntry(kind: .item, title: "Reveal in Finder", action: .revealIncomingFile(incoming.token)),
                    MenuEntry(kind: .item, title: "Dismiss", action: .dismissIncomingFile(incoming.token))]
        case .failed:
            return [MenuEntry(kind: .item, title: "Couldn’t Save the File", subtitle: incoming.message,
                              enabled: false, attention: true),
                    MenuEntry(kind: .item, title: "Dismiss", action: .dismissIncomingFile(incoming.token))]
        }
    }

    /// The host's incoming status as the menu shows it; nil while nothing is arriving or shown.
    static func incomingSummary(_ status: IncomingFileStatus) -> IncomingFileSummary? {
        switch status {
        case .idle:
            return nil
        case let .receiving(token, name, received, size):
            return IncomingFileSummary(phase: .receiving, token: token, name: name, received: received, size: size)
        case let .saved(token, url):
            return IncomingFileSummary(phase: .saved, token: token, name: url.lastPathComponent,
                                       folder: url.deletingLastPathComponent().path)
        case let .failed(token, message):
            return IncomingFileSummary(phase: .failed, token: token, message: message)
        }
    }

    /// The Mac → device transfer as the native menu shows it: one status row from the phase it is
    /// in, then what can be done with it (Cancel while it runs; Send File and Dismiss once it
    /// ended). Separate from the incoming rows above, whose actions carry their own tokens.
    /// `locked`: the Mac is locked, so the file's and the device's names, and a failure reason that
    /// may name either, are left out; the outcome itself stays.
    static func outgoingEntries(_ status: FileTransferStatus, canSend: Bool, locked: Bool) -> [MenuEntry] {
        var rows: [MenuEntry] = []
        let detail: (String, String) -> String? = { name, recipient in
            locked ? nil : "\(name) · \(StatusText.shortName(recipient))"
        }
        switch status.phase {
        case .idle:
            break
        case let .preparing(fileName, recipientName):
            rows.append(MenuEntry(kind: .item, title: "Preparing file…",
                                  subtitle: detail(fileName, recipientName), enabled: false))
        case let .waitingForAcceptance(fileName, recipientName, _):
            rows.append(MenuEntry(kind: .item, title: "Waiting for acceptance",
                                  subtitle: detail(fileName, recipientName), enabled: false))
        case let .sending(fileName, recipientName, sentBytes, totalBytes):
            // The same fraction the panel's bar fills; the open menu updates it in place.
            let fraction = totalBytes > 0 ? min(1, Double(sentBytes) / Double(totalBytes)) : 1
            rows.append(MenuEntry(kind: .item, title: "Sending · \(Int((fraction * 100).rounded(.down)))%",
                                  subtitle: detail(fileName, recipientName), enabled: false))
        case let .completed(fileName, recipientName):
            // The Mac verified the bytes on the device; the device may still be choosing where to
            // save them, so this is never called Saved.
            rows.append(MenuEntry(kind: .item, title: "Transfer verified",
                                  subtitle: detail(fileName, recipientName), enabled: false))
        case let .failed(_, message):
            rows.append(MenuEntry(kind: .item, title: "Couldn’t Send the File",
                                  subtitle: locked ? nil : message, enabled: false, attention: true))
        }
        if status.isActive {
            rows.append(MenuEntry(kind: .item, title: "Cancel File Transfer",
                                  action: .cancelFileTransfer(status.id)))
        } else if case .idle = status.phase {
            if canSend { rows.append(MenuEntry(kind: .item, title: "Send File…", action: .sendFile)) }
        } else {
            if canSend { rows.append(MenuEntry(kind: .item, title: "Send File…", action: .sendFile)) }
            rows.append(MenuEntry(kind: .item, title: "Dismiss",
                                  action: .dismissFileTransfer(status.id, status.phase)))
        }
        return rows
    }

    /// Whether a Cancel built for transfer `shown` may stop `current`: the same transfer, still
    /// running. A newer transfer is never cancelled by a click meant for the old one.
    static func canCancel(_ shown: UUID, current: FileTransferStatus) -> Bool {
        current.isActive && current.id == shown
    }

    /// Whether a Dismiss built for `shown` may clear `current`: the same transfer and the same
    /// finished result, still finished. A newer transfer, or one whose result changed since, is
    /// never dismissed by a click meant for the old one.
    static func canDismiss(_ shown: UUID, _ phase: FileTransferStatus.Phase,
                           current: FileTransferStatus) -> Bool {
        !current.isActive && current.id == shown && current.phase == phase
    }

    /// The menu as text, for the previews: "✓" checked, "⚠" attention, "(off)" disabled.
    static func dump(_ entries: [MenuEntry], card: StatusPresentation? = nil, indent: String = "") -> String {
        var out = ""
        for e in entries {
            switch e.kind {
            case .separator:
                out += indent + "────────\n"
            case .status:
                out += indent + "[status] \(e.title)\(e.help.map { "  (help: \($0))" } ?? "")\n"
            case .card:
                guard let p = card else { out += indent + "[card]\n"; continue }
                out += indent + "[card] \(p.header)\n"
                if let s = p.subtitle { out += indent + "       \(s)\n" }
                if let note = p.captureStartNote { out += indent + "       ⚠ \(note)\n" }
                if let session = p.session { out += indent + "       · \(session.title) — \(session.detail)\n" }
                for row in [p.source].compactMap({ $0 }) + p.devices {
                    out += indent + "       · \(row.title)\(row.detail.map { " — \($0)" } ?? "")\n"
                }
                if p.moreDevices > 0 { out += indent + "       · \(p.moreDevices) More Devices\n" }
            case .item:
                let mark = e.attention ? "⚠ " : (e.checked ? "✓ " : "  ")
                var line = indent + mark + e.title
                if !e.key.isEmpty { line += "  ⌘" + e.key.uppercased() }
                if !e.enabled { line += "  (off)" }
                if let s = e.subtitle { line += "  — \(s)" }
                out += line + (e.children.isEmpty ? "\n" : " ▸\n")
                if !e.children.isEmpty { out += dump(e.children, indent: indent + "    ") }
            }
        }
        return out
    }
}

/// The first item of the status menu: the status line, one ordinary disabled item that AppKit
/// draws in the menu's own font, inset and colours, or, with more to say, the card. A new
/// presentation is kept, not drawn: the card is rebuilt when the menu shows it (`makeItem`,
/// `refresh`), so a device's once-a-second stats cost nothing while the menu is closed. While the
/// menu is open the item follows too (`refresh`): the line's words change, the card's height does,
/// and a change between the line and the card replaces the item.
@MainActor
final class StatusMenuTop {
    private(set) var presentation: StatusPresentation
    let card: NSHostingView<StatusCard>
    /// What `card` shows: `presentation` once the menu has been given it. The newest presentation
    /// waits while the menu is closed, where nobody sees the card.
    private var cardShows: StatusPresentation?

    init(_ presentation: StatusPresentation) {
        self.presentation = presentation
        card = NSHostingView(rootView: StatusCard(presentation: presentation))
        cardShows = presentation
        card.autoresizingMask = [.width]
    }

    func show(_ p: StatusPresentation) {
        guard p != presentation else { return }
        presentation = p
    }

    /// `entry` is `MenuBuilder.statusEntry`'s.
    func makeItem(_ entry: MenuEntry) -> NSMenuItem {
        if entry.kind == .card {
            let item = NSMenuItem()
            showCard()
            card.frame = NSRect(origin: .zero, size: card.fittingSize)
            item.view = card
            return item
        }
        let item = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.toolTip = entry.help
        return item
    }

    /// Whether `item` is the status line or the card.
    func holds(_ item: NSMenuItem) -> Bool {
        item.view === card || (item.view == nil && item.action == nil && !item.isEnabled && !item.isSeparatorItem)
    }

    /// The open menu's first item, after `show`.
    func refresh(in menu: NSMenu) {
        guard let first = menu.items.first, holds(first) else { return }
        let entry = MenuBuilder.statusEntry(presentation)
        switch (entry.kind, first.view === card) {
        case (.card, true):
            showCard()
            // A device joining makes the card taller; the menu keeps the width it gave the view.
            card.frame.size.height = card.fittingSize.height
        case (.status, false):
            first.title = entry.title
            first.toolTip = entry.help
        default:
            first.view = nil
            menu.removeItem(at: 0)
            menu.insertItem(makeItem(entry), at: 0)
        }
    }

    /// Gives the card the newest presentation, if it does not show it yet. Only where the menu is
    /// about to show the card: a closed menu's card is nobody's to redraw.
    private func showCard() {
        guard cardShows != presentation else { return }
        cardShows = presentation
        card.rootView = StatusCard(presentation: presentation)
    }
}

/// The menu bar item uses Sill’s native status menu and live status card.
///
/// Its actions are AppKit target/action, the one safe place to start what may run a modal loop
/// (NSApp.terminate): see AppDelegate.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private let item: NSStatusItem
    private let menu = NSMenu()
    private let model: AppModel
    private let top: StatusMenuTop
    private var glyph: StatusGlyph.State?
    private var menuOpen = false
    /// The entries the menu shows now, so a live refresh can tell whether its commands changed.
    private var shownEntries: [MenuEntry] = []
    /// While the menu is open: re-reads the commands (a transfer's progress, a session's owner)
    /// without waiting for it to close and open again.
    private var liveRefresh: Timer?
    private var shareWindow: ScopedShareWindow?
    private let sendFileController = SendFileController()

    private static let attentionImage: NSImage? = {
        let image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Needs attention")
        image?.isTemplate = true
        return image
    }()

    init(model: AppModel) {
        self.model = model
        top = StatusMenuTop(model.presentation)
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        if !model.synthetic { item.autosaveName = "\(AppModel.displayName)StatusItem" }
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        item.button?.setAccessibilityIdentifier("appshare-status-item")
        show(model.presentation)
    }

    /// The pre-host fixture checks the same native menu used by the status item.
    func checkMenuStructure() -> Bool {
        rebuild()
        guard item.menu === menu, let first = menu.items.first, top.holds(first) else { return false }
        return menu.items.contains { $0.action == #selector(menuAction(_:)) && $0.keyEquivalent == "," }
            && menu.items.contains { $0.action == #selector(menuAction(_:)) && $0.keyEquivalent == "q" }
    }

    /// The glyph, tooltip and accessibility label for a new presentation.
    func show(_ p: StatusPresentation) {
        // The menu's first item shows it at once; while the menu is open, the line's words, the card's
        // height, or a change between the two.
        top.show(p)
        if menuOpen {
            top.refresh(in: menu)
            refreshCommandsWhileOpen()
        }
        guard let button = item.button else { return }
        if glyph != p.glyph {
            glyph = p.glyph
            button.image = StatusGlyph.image(p.glyph)
        }
        button.toolTip = p.tooltip
        button.setAccessibilityLabel(p.accessibilityLabel)
        button.setAccessibilityValue(p.accessibilityValue)
    }

    // MARK: NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        refreshStatus()
        if AppModel.isAppShare, !model.synthetic { model.permissions.checkIdleReadiness() }
        rebuild()
    }

    private func refreshStatus() {
        model.permissions.refresh()
        model.loginItem.refresh()
        // The macOS firewall asked again (FirewallCheck: read-only, a few ms, off the main thread), so
        // a block that came after launch (a Deny in the firewall's own prompt, Block all incoming
        // connections turned on) is told where the user looks when devices can't connect: the glyph at
        // once, Devices Can’t Connect from the menu's next opening (it is built before the answer).
        model.coordinator?.checkFirewall()
    }

    func menuWillOpen(_ menu: NSMenu) {
        menuOpen = true
        // The card updates itself from the presentation; the commands are otherwise built once,
        // on opening. Re-read them while the menu shows, so a transfer's progress and a session's
        // owner (control granted or withdrawn, Terminal opened or ended) can't go stale under it.
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshCommandsWhileOpen() }
        }
        RunLoop.main.add(timer, forMode: .common)
        liveRefresh = timer
    }

    func menuDidClose(_ menu: NSMenu) {
        menuOpen = false
        liveRefresh?.invalidate()
        liveRefresh = nil
    }

    private func rebuild() {
        menu.removeAllItems()
        let entries = MenuBuilder.entries(for: model, chooserOpen: shareWindow?.isShowing == true)
        for entry in entries {
            menu.addItem(makeItem(entry))
        }
        shownEntries = entries
    }

    /// The open menu's commands after a live change. The card (the first item) is StatusMenuTop's;
    /// the rest follows MenuLiveRefresh: only what changed is touched, so AppKit keeps its
    /// highlighted item and VoiceOver its place when an unrelated command changes (a transfer's
    /// progress, a session granted or ended).
    private func refreshCommandsWhileOpen() {
        guard menuOpen else { return }
        let entries = MenuBuilder.entries(for: model, chooserOpen: shareWindow?.isShowing == true, live: true)
        guard entries != shownEntries else { return }
        let old = Array(shownEntries.dropFirst())
        let new = Array(entries.dropFirst())
        for step in MenuLiveRefresh.steps(old: old, new: new) {
            switch step {
            case .keep:
                break
            case .update(let index):
                apply(new[index], to: menu.items[index + 1])
            case .insert(let index):
                menu.insertItem(makeItem(new[index]), at: index + 1)
            case .remove(let index):
                menu.removeItem(at: index + 1)
            }
        }
        shownEntries = entries
    }

    /// One item's words and availability, for a command whose identity stayed the same.
    private func apply(_ entry: MenuEntry, to item: NSMenuItem) {
        item.title = entry.title
        item.isEnabled = entry.enabled
        item.state = entry.checked ? .on : .off
        if #available(macOS 14.4, *) {
            item.subtitle = entry.subtitle ?? ""
            item.toolTip = nil
        } else {
            item.toolTip = entry.subtitle
            item.setAccessibilityLabel(Self.spokenTitle(entry.title, subtitle: entry.subtitle))
        }
        if let help = entry.help { item.toolTip = help }
        item.image = entry.attention ? Self.attentionImage : nil
    }

    /// The name VoiceOver reads below macOS 14.4, which has no menu item subtitles: AppKit speaks a
    /// subtitle as part of the item's name ("Title, explanation") and never reads its tooltip, so
    /// the explanation joins the label instead.
    static func spokenTitle(_ title: String, subtitle: String?) -> String? {
        subtitle.map { "\(title), \($0)" }
    }

    private func makeItem(_ e: MenuEntry) -> NSMenuItem {
        Self.makeItem(e, top: top, target: self, action: #selector(menuAction(_:)))
    }

    /// One entry as its NSMenuItem, `action` sent to `target` with the entry's action as the item's
    /// represented object. Static, so the status menu's rendering fixture builds the same items.
    static func makeItem(_ e: MenuEntry, top: StatusMenuTop, target: AnyObject?, action: Selector) -> NSMenuItem {
        switch e.kind {
        case .separator:
            return .separator()
        case .card, .status:
            return top.makeItem(e)
        case .item:
            let menuItem = NSMenuItem(title: e.title, action: e.action == .none ? nil : action, keyEquivalent: e.key)
            menuItem.target = target
            menuItem.representedObject = e.action
            menuItem.state = e.checked ? NSControl.StateValue.on : .off
            menuItem.isEnabled = e.enabled
            if #available(macOS 14.4, *) {
                menuItem.subtitle = e.subtitle ?? ""
            } else {
                menuItem.toolTip = e.subtitle
                menuItem.setAccessibilityLabel(Self.spokenTitle(e.title, subtitle: e.subtitle))
            }
            if let help = e.help { menuItem.toolTip = help }
            if e.attention { menuItem.image = Self.attentionImage }
            if !e.children.isEmpty {
                let submenu = NSMenu(title: e.title)
                submenu.autoenablesItems = false
                for child in e.children { submenu.addItem(makeItem(child, top: top, target: target, action: action)) }
                menuItem.submenu = submenu
            }
            return menuItem
        }
    }

    /// The Full Desktop Mode alert: true to start it. Cancel is the Return default and Escape
    /// cancels too, so a stray key never restarts the Mac with every paired device able to
    /// control it.
    static func confirmDesktopMode() -> Bool {
        let alert = desktopModeAlert()
        // With Cancel as the default, no button is left to take Escape: take it here.
        let escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53 else { return event }
            NSApp.stopModal(withCode: .abort)
            return nil
        }
        defer { if let escape { NSEvent.removeMonitor(escape) } }
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// The alert `confirmDesktopMode` runs: Cancel first (the Return default), the risky choice
    /// second with no key of its own.
    static func desktopModeAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Start Full Desktop Mode?"
        alert.informativeText = "AppShare will restart. Devices paired on your local network can see and control the whole Mac until you return to Window Sharing."
        let cancel = alert.addButton(withTitle: "Cancel")
        let start = alert.addButton(withTitle: "Start Desktop Mode")
        cancel.keyEquivalent = "\r"
        start.keyEquivalent = ""
        return alert
    }

    @objc private func menuAction(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? MenuEntry.Action else { return }
        perform(action)
    }

    private func perform(_ action: MenuEntry.Action) {
        switch action {
        case .none: break
        case .allowScreenRecording: model.permissions.requestScreenRecording()
        case .allowAccessibility: model.permissions.requestAccessibility()
        case .openPrivacy: model.permissions.openPrivacyPane()
        case .openPrivacyPane(let step): model.permissions.openPrivacyPane(step)
        case .checkCaptureAccess:
            model.permissions.checkCaptureAccess()
            rebuild()
        case .setVirtualDisplay(let on): model.settings.config.virtualDisplay = on
        case .setDirectWireless(let on):
            if !model.localDesktopMode { model.settings.config.directWireless = on }
        case .setSendAudio(let on): model.settings.config.sendAudio = on
        case .setBitrate(let bitrate): model.settings.config.bitrate = bitrate
        case .toggleLaunchAtLogin: model.loginItem.set(!model.loginItem.isOn)
        case .shareOneWindow:
            guard let coordinator = model.coordinator, !coordinator.sharingOneWindow,
                  !coordinator.windowChoiceInProgress else { return }
            if let shareWindow, shareWindow.isShowing {
                shareWindow.show()
                return
            }
            let chooser = ScopedShareWindow(coordinator: coordinator)
            shareWindow = chooser
            chooser.show()
        case .setDesktopMode(let enabled):
            if enabled {
                model.coordinator?.beginLocalPrompt(.desktopMode)
                let allowed = Self.confirmDesktopMode()
                model.coordinator?.endLocalPrompt(.desktopMode)
                guard allowed else { return }
            }
            model.relaunchDesktopMode(enabled)
        case let .stopTerminal(target):
            // The menu can stay open across a change: act only on the session the item showed.
            guard let coordinator = model.coordinator,
                  LiveIndependentSessions(coordinator: coordinator).stillLive(target) else {
                refreshCommandsWhileOpen(); return
            }
            coordinator.stopTerminal(target)
            rebuild()
        case .stopWindowShare:
            guard let coordinator = model.coordinator,
                  coordinator.sharingOneWindow || coordinator.windowChoiceInProgress || coordinator.screenSignInHandoffHeld else {
                refreshCommandsWhileOpen()
                return
            }
            shareWindow?.close()
            coordinator.stopScopedShareAtMac(preservingTerminals: true)
        case .cancelWindowChoice:
            // Local only: closing the chooser cancels its own approval (ScopedShareWindow
            // windowWillClose/onDisappear), so no viewer-mode reset, terminal detach or
            // screen sign-in end runs. Act only while that chooser is still up.
            guard shareWindow?.isShowing == true else { refreshCommandsWhileOpen(); return }
            shareWindow?.close()
            rebuild()
        case let .stopMirrorControl(target):
            // As for Terminal: the item's exact grant, never whatever holds the scope now.
            guard let coordinator = model.coordinator,
                  LiveIndependentSessions(coordinator: coordinator).stillLiveMirror(target) else {
                refreshCommandsWhileOpen(); return
            }
            coordinator.stopMirrorControl(target)
            rebuild()
        case let .allowMirrorControl(target):
            // The row's own connection: a rebuilt menu after a reconnect carries another target.
            guard let coordinator = model.coordinator,
                  LiveIndependentSessions(coordinator: coordinator).stillLiveMirror(target) else {
                refreshCommandsWhileOpen(); return
            }
            coordinator.allowMirrorControl(target)
            rebuild()
        case .stopMacTerminals:
            model.terminalEndProblem = false
            model.coordinator?.stopMacTerminals { [weak self] confirmed in
                guard let self else { return }
                model.terminalEndProblem = !confirmed
                if !confirmed { rebuild() }
            }
        case .sendFile:
            guard let coordinator = model.coordinator else { return }
            sendFileController.present(coordinator: coordinator) { [weak self] in
                self?.rebuild()
            }
        case let .cancelFileTransfer(id):
            // The menu can stay open across a change: stop only the transfer the item was built
            // for, never one a newer transfer started.
            guard let current = model.coordinator?.fileTransferStatus,
                  MenuBuilder.canCancel(id, current: current) else {
                refreshCommandsWhileOpen()
                return
            }
            sendFileController.close()
            model.coordinator?.cancelFileTransfer(id)
        case let .dismissFileTransfer(id, phase):
            // Clear only the result the item was built for, never one a newer transfer produced.
            guard let current = model.coordinator?.fileTransferStatus,
                  MenuBuilder.canDismiss(id, phase, current: current) else {
                refreshCommandsWhileOpen()
                return
            }
            model.coordinator?.dismissFileTransferStatus(id)
            rebuild()
        case let .cancelIncomingFile(token):
            guard case .receiving(let current, _, _, _)? = model.coordinator?.incomingFileStatus, current == token else {
                refreshCommandsWhileOpen()
                return
            }
            model.coordinator?.dismissIncomingFile(token)
            rebuild()
        case let .revealIncomingFile(token):
            guard case .saved(let current, _)? = model.coordinator?.incomingFileStatus, current == token else {
                refreshCommandsWhileOpen()
                return
            }
            model.coordinator?.revealIncomingFile(token)
        case let .dismissIncomingFile(token):
            // A saved or failed receipt can be dismissed; a live transfer only cancelled.
            let current: UUID? = switch model.coordinator?.incomingFileStatus {
            case .saved(let t, _)?, .failed(let t, _)?: t
            default: nil
            }
            guard current == token else { refreshCommandsWhileOpen(); return }
            model.coordinator?.dismissIncomingFile(token)
            rebuild()
        case .showLog: model.showLog?()
        case .showSettings: model.showSettings?(nil)
        case .showSettingsTab(let tab): model.showSettings?(tab)
        case .showPairing: model.pairDevice()
        case .showPairingRequest(let name, let showing): model.showPairingRequest(name: name, showing: showing)
        case .openUpdate(let url): NSWorkspace.shared.open(url)   // the browser; no modal loop
        case .quit: NSApp.terminate(nil)
        }
    }
}

extension DiscoveryStatus {
    /// The checklist's discovery state as the menu's row says it (PermissionChecklist.Network).
    init(network: PermissionChecklist.Network) {
        phase = switch network {
        case .checking: .checking
        case .discoverable: .discoverable
        case .unavailable: .unavailable
        case .failed: .failed
        case .hostUnavailable: .hostUnavailable
        case .firewall: .firewall
        }
    }
}
