import AppKit
import SwiftUI
import SillHostCore
import StreamProtocol

/// One line of the status menu, as data. `MenuBuilder` makes the list, the status item turns it
/// into NSMenuItems, and the previews hook prints it to menu.txt, so the three cannot disagree.
struct MenuEntry: Equatable {
    enum Kind: Equatable { case card, item, separator }
    enum Action: Equatable {
        case none
        case allowScreenRecording, allowAccessibility, openPrivacy, checkCaptureAccess
        /// These two are absolute, like the radio items: each sets what the item offered when the
        /// menu was built (on when it showed unchecked). A device can change the setting while the
        /// menu is open, which does not rebuild it, and a toggle would then do the opposite of what
        /// the item shows.
        case setVirtualDisplay(Bool)
        case setDirectWireless(Bool)
        case setSendAudio(Bool)
        case setMaxFPS(Int), setBitrate(Int), setCaptureScale(CGFloat)
        case toggleLaunchAtLogin
        case showLog, showSettings, quit
        case shareOneWindow, stopWindowShare
        case approveSiblingPreviews(UUID)
        case setDesktopMode(Bool)
        case sendFile, cancelFileTransfer, stopMacTerminals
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
                        install: UpdateMenuState = .none, appName: String = AppModel.displayName) -> [MenuEntry] {
        var menu: [MenuEntry] = [MenuEntry(kind: .card, title: p.header)]
        for a in p.attention {
            let action: MenuEntry.Action = switch a.action {
            case .allowScreenRecording: .allowScreenRecording
            case .allowAccessibility: .allowAccessibility
            case .showRemoteAccess: .showSettingsTab(.remoteAccess)
            case .showDevices: .showSettingsTab(.devices)
            case .showGeneral: .showSettingsTab(.general)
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
        menu.append(.separator)

        menu.append(MenuEntry(kind: .item, title: "Virtual Display", subtitle: p.virtualDisplayNote,
                              checked: config.virtualDisplay, action: .setVirtualDisplay(!config.virtualDisplay)))
        menu.append(MenuEntry(kind: .item, title: "Frame Rate", children: [60, 120].map { fps in
            MenuEntry(kind: .item, title: "Up to \(fps) fps", checked: config.maxFPS == fps, action: .setMaxFPS(fps))
        }))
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
        menu.append(MenuEntry(kind: .item, title: "Quality", subtitle: qualityNote, children: quality))
        // Standard is one pixel a point: a quarter of a Retina display's pixels, and on a 1x display
        // the same capture as Retina (CaptureScale holds the knob to the display's own scale).
        menu.append(MenuEntry(kind: .item, title: "Resolution", children: [
            MenuEntry(kind: .item, title: "Retina", checked: config.captureScale >= 1.5, action: .setCaptureScale(2)),
            MenuEntry(kind: .item, title: "Standard", subtitle: "On a Retina display, a quarter of the pixels to encode",
                      checked: config.captureScale < 1.5, action: .setCaptureScale(1)),
        ]))
        // The last of what streams: the sound of it (docs/audio-plan.md §6), a beta, which its title
        // says (in the title, so menu.txt and VoiceOver have it too). Absolute, like Virtual Display:
        // it sets the value it showed.
        menu.append(MenuEntry(kind: .item, title: "Send Audio (Beta)", subtitle: "The Mac keeps playing it too",
                              checked: config.sendAudio, action: .setSendAudio(!config.sendAudio)))
        menu.append(.separator)

        // How Sill runs on this Mac, not the picture: devices reach it over peer-to-peer Wi-Fi too.
        // Here as well as in Settings because it is situational (on in a café, off at home).
        menu.append(MenuEntry(kind: .item, title: "Direct Wireless Connection",
                              subtitle: "No shared network needed; Wi\u{2011}Fi streams can stutter",
                              checked: config.directWireless, action: .setDirectWireless(!config.directWireless)))
        // Opens the pane rather than toggling: turning it on is worth reading what it does, and the
        // internet switch stays one deliberate step deeper, never in the menu.
        if let note = p.remoteAccessNote {
            menu.append(MenuEntry(kind: .item, title: "Remote Access…", subtitle: note, action: .showSettingsTab(.remoteAccess)))
        }
        var loginNote: String?
        if !login.available { loginNote = "Available when \(appName) runs from its app bundle" }
        else if let error = login.error { loginNote = error }
        else if login.needsApproval { loginNote = "Approve \(appName) in System Settings › Login Items" }
        menu.append(MenuEntry(kind: .item, title: "Launch at Login", subtitle: loginNote, checked: login.on,
                              enabled: login.available, action: .toggleLaunchAtLogin))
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

        if p.remoteAccessNote != nil {
            menu.append(MenuEntry(kind: .item, title: "Pair Device…", enabled: p.canPair, action: .showPairing))
        }
        menu.append(MenuEntry(kind: .item, title: "Show Log…", action: .showLog))
        menu.append(MenuEntry(kind: .item, title: "Settings…", key: ",", action: .showSettings))
        menu.append(.separator)
        menu.append(MenuEntry(kind: .item, title: "Quit \(appName)", key: "q", action: .quit))
        return menu
    }

    /// The live menu for `model` as it would open now (the status item's rebuild, and
    /// -SillPrintMenuAfter): its presentation, settings, login item, permissions and any update the
    /// check found.
    @MainActor
    static func entries(for model: AppModel, chooserOpen: Bool = false) -> [MenuEntry] {
        let login = LoginState(available: model.loginItem.available, on: model.loginItem.isOn,
                               needsApproval: model.loginItem.needsApproval, error: model.loginItem.error)
        let permissions = PermissionState(screenRecording: model.permissions.screenRecording,
                                          accessibility: model.permissions.accessibility)
        // Update Now's own choice where it has one (a nightly), else the check's.
        let update = AppModel.isAppShare ? nil : (model.updater.offered ?? model.updates.offer).flatMap {
            offer in model.updates.runningVersion.map { (offer: offer, running: $0) }
        }
        if update != nil { model.updater.refresh() }
        var menu = entries(presentation: model.presentation, config: model.settings.config, login: login, permissions: permissions,
                           update: update, install: model.updater.menu, appName: AppModel.displayName)
        if let coordinator = model.coordinator, !model.synthetic {
            if coordinator.scopedWindowMode {
                let sharing = coordinator.sharingOneWindow
                menu.removeAll { entry in
                    switch entry.action {
                    case .setVirtualDisplay, .setSendAudio: true
                    default: false
                    }
                }
                // Use the same live session and capture state as the SwiftUI panel.
                let primary: [MenuEntry]
                if AppModel.isAppShare {
                    let session = LiveAppShareStatusPanel.session(for: model, chooserOpen: chooserOpen)
                    primary = compactShareActions(access: session.access,
                                                  readiness: LiveAppShareStatusPanel.readiness(for: model))
                    if primary.contains(where: { $0.action == .showSettingsTab(.permissions) }) {
                        menu.removeAll { $0.action == .allowScreenRecording }
                    }
                } else {
                    let choosing = !sharing && coordinator.windowChoiceInProgress
                    let title: String
                    if sharing { title = "Stop Sharing" }
                    else if coordinator.screenSignInHandoffHeld { title = "End Screen Sharing" }
                    else { title = choosing ? "Cancel Window Choice" : "Share One Window…" }
                    primary = [MenuEntry(kind: .item, title: title, subtitle: coordinator.scopedWindowNote,
                                         action: sharing || choosing || coordinator.screenSignInHandoffHeld
                                             ? .stopWindowShare : .shareOneWindow)]
                }
                menu.insert(contentsOf: primary, at: 1)
                let next = 1 + primary.count
                if let grant = coordinator.siblingPreviewOffer {
                    menu.insert(MenuEntry(kind: .item, title: "Show More Window Previews…",
                                          action: .approveSiblingPreviews(grant)), at: next)
                }
                if coordinator.fileTransferStatus.isActive {
                    menu.insert(MenuEntry(kind: .item, title: "Cancel File Transfer", action: .cancelFileTransfer), at: next)
                } else if !coordinator.fileTransferRecipients.isEmpty {
                    menu.insert(MenuEntry(kind: .item, title: "Send File…", action: .sendFile), at: next)
                }
                if coordinator.status.snapshot.activeTerminalCount > 0 || model.terminalEndProblem {
                    menu.insert(MenuEntry(kind: .item, title: "End Terminal Sessions", action: .stopMacTerminals), at: next)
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
                menu.removeAll { if case .setDirectWireless = $0.action { return true }; return false }
            }
            if AppModel.bundled, model.coordinator != nil, !model.synthetic {
                menu.append(MenuEntry(kind: .item, title: model.localDesktopMode ? "Return to Window Sharing" : "Start Full Desktop Mode…",
                                      action: .setDesktopMode(!model.localDesktopMode)))
            }
            menu.removeAll { $0.action == .showSettingsTab(.remoteAccess) }
            if let index = menu.firstIndex(where: { $0.action == .showPairing }) {
                menu[index].title = "Pair on Local Network…"
            }
        }
        if model.showsTailscale, let index = menu.firstIndex(where: { $0.action == .toggleLaunchAtLogin }) {
            menu.insert(MenuEntry(kind: .item, title: "AppShare Network…", subtitle: model.tailscale.state.title,
                                  action: .showSettingsTab(.remoteAccess)), at: index)
        }
        return AppModel.isAppShare ? compactEntries(menu, canPair: model.presentation.canPair) : menu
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
            case .viewOnly, .ready:
                break
            }
        }
        // Pair Device remains reachable from the context menu’s regular device action.
        guard let action = access.action, action != .showPairing else { return [] }
        return [MenuEntry(kind: .item, title: access.buttonTitle, action: action)]
    }

    /// AppShare's context menu follows the same tasks as its panel. Detailed preferences live in
    /// Settings so a right click does not expose a second, competing hierarchy.
    static func compactEntries(_ entries: [MenuEntry], canPair: Bool) -> [MenuEntry] {
        var menu: [MenuEntry] = []
        if let heading = entries.first(where: { $0.kind == .card }) {
            menu.append(MenuEntry(kind: .item, title: heading.title, enabled: false))
            menu.append(.separator)
        }
        menu += entries.filter { entry in
            guard entry.kind == .item else { return false }
            if entry.attention { return true }
            switch entry.action {
            case .shareOneWindow, .stopWindowShare, .approveSiblingPreviews, .setDesktopMode, .sendFile, .cancelFileTransfer, .stopMacTerminals,
                 .showPairing, .showPairingRequest, .checkCaptureAccess, .showSettingsTab(.permissions):
                return true
            default:
                return false
            }
        }
        if let pair = menu.firstIndex(where: { $0.action == .showPairing }) {
            menu[pair].title = "Pair Device…"
        } else {
            menu.append(MenuEntry(kind: .item, title: "Pair Device…", enabled: canPair, action: .showPairing))
        }
        if menu.last?.kind != .separator { menu.append(.separator) }
        if let network = entries.first(where: { $0.action == .showSettingsTab(.remoteAccess) }) {
            menu.append(network)
        }
        menu.append(MenuEntry(kind: .item, title: "Streaming Settings…", action: .showSettingsTab(.streaming)))
        if !menu.contains(where: { $0.action == .showSettingsTab(.permissions) }) {
            menu.append(MenuEntry(kind: .item, title: "Permissions…", action: .showSettingsTab(.permissions)))
        }
        menu.append(MenuEntry(kind: .item, title: "Settings…", key: ",", action: .showSettings))
        menu.append(MenuEntry(kind: .item, title: "Show Log…", action: .showLog))
        menu.append(.separator)
        menu.append(MenuEntry(kind: .item, title: "Quit AppShare", key: "q", action: .quit))
        return menu
    }

    /// The menu as text, for the previews: "✓" checked, "⚠" attention, "(off)" disabled.
    static func dump(_ entries: [MenuEntry], card: StatusPresentation? = nil, indent: String = "") -> String {
        var out = ""
        for e in entries {
            switch e.kind {
            case .separator:
                out += indent + "────────\n"
            case .card:
                guard let p = card else { out += indent + "[card]\n"; continue }
                out += indent + "[card] \(p.header)\n"
                if let s = p.subtitle { out += indent + "       \(s)\n" }
                for row in [p.source].compactMap({ $0 }) + p.devices {
                    out += indent + "       · \(row.title)\(row.detail.map { " — \($0)" } ?? "")\n"
                }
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

/// The menu bar item. AppShare opens a native popover and offers its advanced controls on
/// secondary click or More Actions. The upstream build keeps the existing menu.
///
/// Its actions are AppKit target/action, the one safe place to start what may run a modal loop
/// (NSApp.terminate): see AppDelegate.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private let item: NSStatusItem
    private let menu = NSMenu()
    private let model: AppModel
    private let card: NSHostingView<LiveStatusCard>
    private var popover: NSPopover?
    private var glyph: StatusGlyph.State?
    private var menuOpen = false
    private var shareWindow: ScopedShareWindow?
    private let sendFileController = SendFileController()

    private static let attentionImage: NSImage? = {
        let image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Needs attention")
        image?.isTemplate = true
        return image
    }()

    init(model: AppModel) {
        self.model = model
        card = NSHostingView(rootView: LiveStatusCard(model: model))
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        if !model.synthetic { item.autosaveName = "\(AppModel.displayName)StatusItem" }
        menu.delegate = self
        menu.autoenablesItems = false
        if AppModel.isAppShare {
            let panel = NSPopover()
            panel.behavior = .transient
            panel.appearance = NSAppearance(named: .darkAqua)
            panel.animates = false
            let host = NSHostingController(rootView: LiveAppShareStatusPanel(
                model: model, chooserIsShowing: { [weak self] in self?.shareWindow?.isShowing == true },
                perform: { [weak self] in self?.performPanelAction($0) },
                dismiss: { [weak self] in self?.popover?.performClose(nil) },
                showTools: { [weak self] in self?.showTools() }
            ))
            host.sizingOptions = [.preferredContentSize]
            host.view.setAccessibilityIdentifier("appshare-menu-panel")
            panel.contentViewController = host
            popover = panel
            item.button?.target = self
            item.button?.action = #selector(statusAction(_:))
            _ = item.button?.sendAction(on: [.leftMouseDown, .rightMouseUp])
            item.button?.setAccessibilityIdentifier("appshare-status-item")
        } else {
            item.menu = menu
        }
        show(model.presentation)
    }

    @objc private func statusAction(_ button: NSStatusBarButton) {
        if let event = NSApp.currentEvent,
           event.type == .rightMouseUp || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) {
            showTools()
        } else {
            togglePanel(relativeTo: button)
        }
    }

    private func togglePanel(relativeTo button: NSStatusBarButton) {
        guard let popover else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            refreshStatus()
            if !model.synthetic { model.permissions.checkIdleReadiness() }
            if let host = popover.contentViewController {
                popover.contentSize = host.view.fittingSize
            }
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func showTools() {
        popover?.performClose(nil)
        guard let button = item.button else { return }
        let bottom = button.isFlipped ? button.bounds.maxY : button.bounds.minY
        menu.popUp(positioning: nil, at: .init(x: button.bounds.minX, y: bottom), in: button)
    }

    private func performPanelAction(_ action: MenuEntry.Action) {
        popover?.performClose(nil)
        perform(action)
    }

    private func showPanelIfClosed() {
        guard let popover, !popover.isShown, let button = item.button, button.window != nil else { return }
        if let host = popover.contentViewController {
            popover.contentSize = host.view.fittingSize
        }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    /// Used only by the pre-host synthetic preview hook. Exercises the real status item and keys.
    func checkPopoverInteraction() -> Bool {
        guard let button = item.button, let popover, let action = button.action else { return false }
        // The status bar registers an item asynchronously, after the launch callback that runs the
        // preview. Let it attach the real status button before exercising its target/action.
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        guard button.sendAction(action, to: button.target) else { return false }
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        guard popover.isShown else {
            print("AppShare status popover did not open from the status item (anchor visible: \(button.window?.isVisible == true))")
            return false
        }
        guard button.sendAction(action, to: button.target) else { return false }
        RunLoop.current.run(until: Date().addingTimeInterval(0.10))
        guard !popover.isShown, button.sendAction(action, to: button.target) else { return false }
        RunLoop.current.run(until: Date().addingTimeInterval(0.10))
        guard popover.isShown, let window = popover.contentViewController?.view.window,
              let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil,
                                            characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
                                            isARepeat: false, keyCode: 53) else { return false }
        NSApp.sendEvent(escape)
        RunLoop.current.run(until: Date().addingTimeInterval(0.10))
        let closedWithEscape = !popover.isShown
        if !closedWithEscape { print("AppShare status popover did not close on Escape (key window: \(window.isKeyWindow))") }
        popover.performClose(nil)
        return closedWithEscape
    }

    /// The glyph, tooltip and accessibility label for a new presentation.
    func show(_ p: StatusPresentation) {
        guard let button = item.button else { return }
        if glyph != p.glyph {
            glyph = p.glyph
            button.image = StatusGlyph.image(p.glyph)
        }
        button.toolTip = p.tooltip
        button.setAccessibilityLabel(p.accessibilityLabel)
        // A device joining while the menu is open makes the card taller.
        if menuOpen { card.frame.size = card.fittingSize }
    }

    // MARK: NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        refreshStatus()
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

    func menuWillOpen(_ menu: NSMenu) { menuOpen = true }
    func menuDidClose(_ menu: NSMenu) { menuOpen = false }

    private func rebuild() {
        menu.removeAllItems()
        let entries = MenuBuilder.entries(for: model, chooserOpen: shareWindow?.isShowing == true)
        for entry in entries where !AppModel.isAppShare || entry.kind != .card {
            menu.addItem(makeItem(entry))
        }
    }

    private func makeItem(_ e: MenuEntry) -> NSMenuItem {
        switch e.kind {
        case .separator:
            return .separator()
        case .card:
            let cardItem = NSMenuItem()
            card.frame = NSRect(origin: .zero, size: card.fittingSize)
            cardItem.view = card
            return cardItem
        case .item:
            let menuItem = NSMenuItem(title: e.title, action: e.action == .none ? nil : #selector(menuAction(_:)), keyEquivalent: e.key)
            menuItem.target = self
            menuItem.representedObject = e.action
            menuItem.state = e.checked ? NSControl.StateValue.on : .off
            menuItem.isEnabled = e.enabled
            if let subtitle = e.subtitle {
                if #available(macOS 14.4, *) { menuItem.subtitle = subtitle } else { menuItem.toolTip = subtitle }
            }
            if e.attention { menuItem.image = Self.attentionImage }
            if !e.children.isEmpty {
                let submenu = NSMenu(title: e.title)
                submenu.autoenablesItems = false
                for child in e.children { submenu.addItem(makeItem(child)) }
                menuItem.submenu = submenu
            }
            return menuItem
        }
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
        case .checkCaptureAccess:
            model.permissions.checkCaptureAccess()
            showPanelIfClosed()
        case .setVirtualDisplay(let on): model.settings.config.virtualDisplay = on
        case .setDirectWireless(let on):
            if !model.localDesktopMode { model.settings.config.directWireless = on }
        case .setSendAudio(let on): model.settings.config.sendAudio = on
        case .setMaxFPS(let fps): model.settings.config.maxFPS = fps
        case .setBitrate(let bitrate): model.settings.config.bitrate = bitrate
        case .setCaptureScale(let scale): model.settings.config.captureScale = scale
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
                let alert = NSAlert()
                alert.messageText = "Start Full Desktop Mode?"
                alert.informativeText = "AppShare will restart. Devices paired on your local network can see and control the whole Mac until you return to Window Sharing."
                alert.addButton(withTitle: "Start Desktop Mode")
                alert.addButton(withTitle: "Cancel")
                guard alert.runModal() == .alertFirstButtonReturn else { return }
            }
            model.relaunchDesktopMode(enabled)
        case .approveSiblingPreviews(let grant):
            guard let coordinator = model.coordinator, coordinator.siblingPreviewOffer == grant else { return }
            let alert = NSAlert()
            alert.messageText = "Show more window previews?"
            alert.informativeText = "The paired device will see thumbnail images of switchable windows from the shared app until you stop sharing or choose another app."
            alert.addButton(withTitle: "Show Previews")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn, model.coordinator === coordinator {
                coordinator.approveSiblingPreviews(for: grant)
            }
        case .stopWindowShare:
            shareWindow?.close()
            model.coordinator?.stopScopedShareAtMac()
        case .stopMacTerminals:
            model.terminalEndProblem = false
            model.coordinator?.stopMacTerminals { [weak self] confirmed in
                guard let self else { return }
                model.terminalEndProblem = !confirmed
                if !confirmed { showPanelIfClosed() }
            }
        case .sendFile:
            guard let coordinator = model.coordinator else { return }
            sendFileController.present(coordinator: coordinator) { [weak self] in
                self?.showPanelIfClosed()
            }
        case .cancelFileTransfer:
            sendFileController.close()
            model.coordinator?.cancelFileTransfer()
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
