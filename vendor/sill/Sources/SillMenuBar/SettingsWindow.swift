import AppKit
import SwiftUI
import SillHostCore
import StreamProtocol

/// The Settings window's tabs, in the toolbar's order.
enum SettingsTab: String, CaseIterable {
    case general, devices, streaming, virtualDisplay, permissions, remoteAccess, iosDevices

    /// The tabs this app shows: iPhone & iPad (installing AppShare for iPad with this Mac's
    /// developer certificate) only in AppShare.
    static var shown: [SettingsTab] { allCases.filter { $0 != .iosDevices || AppModel.isAppShare } }

    var title: String {
        switch self {
        case .general: "General"
        case .devices: "Devices"
        case .streaming: "Streaming"
        case .virtualDisplay: "Virtual Display"
        case .permissions: "Permissions"
        case .remoteAccess: AppModel.isAppShare ? "AppShare Network" : "Remote Access"
        case .iosDevices: "iPhone & iPad"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .devices: "ipad.and.iphone"
        case .streaming: "play.rectangle"
        case .virtualDisplay: "display"
        case .permissions: "lock.shield"
        case .remoteAccess: "globe"
        case .iosDevices: "apps.ipad"
        }
    }
}

/// Settings, owned by AppKit, with AppShare’s settings directory and native pane controls.
/// Opens from the menu, ⌘,, onboarding or reopening the app, and stays off the shared virtual
/// display. The window is made once and hidden on close.
///
/// Never taller than its screen (issue #59, docs/settings-window-plan.md). AppKit makes the selected
/// pane's view as tall as its whole Form, the hosting controller's preferredContentSize, at priority
/// 501, just over the window's own 500 for keeping its size, and sets the window's frame from that
/// in the layout pass; the window is not resizable, so nothing shortens it to the screen. `heightCap`
/// keeps the content at most `SettingsWindowFit.contentLimit` for the window's screen, at 750, and
/// the Form scrolls. Its constant follows the screen (`refit`); the window is moved back onto the
/// screen when Sill's own changes leave it partly outside (`place`).
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let model: AppModel
    private let tabs: SettingsTabController
    private let heightCap: NSLayoutConstraint
    /// The cap's constant until a screen is known (none at all, or only Sill's virtual display, as a
    /// Mac with no display of its own could have): taller than any display, so no cap, as before.
    private static let noCap: CGFloat = 10_000
    /// A move that waits for the mouse buttons to be released (`placeOnRelease`).
    private var releaseWatch: Timer?

    init(model: AppModel) {
        self.model = model
        tabs = SettingsTabController(model: model)
        let window = NSWindow(contentViewController: tabs.windowContentController)
        window.styleMask = [.titled, .closable, .miniaturizable]
        AppShareAppearance.apply(to: window)
        if AppModel.isAppShare { window.title = "AppShare Settings" }
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.moveToActiveSpace)
        heightCap = tabs.windowContentController.view.heightAnchor.constraint(lessThanOrEqualToConstant: Self.noCap)
        heightCap.priority = .defaultHigh
        heightCap.identifier = "Sill.settingsScreenCap"
        super.init(window: window)
        window.delegate = self
        // Centred the first time; after that where the user left it.
        if !window.setFrameUsingName("SillSettings") { window.center() }
        window.setFrameAutosaveName("SillSettings")
        // The cap for the screen the window will show on, before it is ever laid out there.
        refit()
        heightCap.isActive = true
        // A tab switch makes a new 501 constraint at that pane's whole height; the cap holds it, and
        // the screen (the Dock) may have changed since the last look.
        tabs.onSelect = { [weak self] in self?.refit() }
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged(_:)),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// A deep link opens its pane. A regular AppShare settings launch opens the directory.
    func show(tab: SettingsTab?) {
        if let tab { tabs.select(tab) }
        else if AppModel.isAppShare { tabs.showDirectory() }
        else { tabs.select(model.settings.settingsTab) }
        guard let window else { return }
        refit()
        WindowPlacement.bringForward(window)
        // At the selected pane's height, and on the screen bringForward chose (it moves a window that
        // sat on Sill's virtual display), before it is placed there.
        window.layoutIfNeeded()
        refit()
        model.settingsWindowVisible = true
        model.visibleSettingsTab = tabs.visibleTab
        if let tab = tabs.visibleTab { model.settings.settingsTab = tab }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if model.visibleSettingsTab == .permissions {
            model.permissions.refresh()
            model.settings.dismissedPermissionSteps.formUnion(model.permissions.checklist.missingCoreGrants)
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        model.visibleSettingsTab = nil
        model.settingsWindowVisible = false
    }

    // MARK: The screen (issue #59)

    func windowDidChangeScreen(_ notification: Notification) { refit() }

    /// The layout's resize after a tab switch, a pane that grew or a new cap: back onto the screen if
    /// it now runs off it.
    func windowDidResize(_ notification: Notification) { place() }

    /// A display added, removed or rearranged, its resolution, the Dock.
    @objc private func screensChanged(_ notification: Notification) { refit() }

    /// Sets the cap for the window's screen, then moves the window back inside that screen when it is
    /// partly outside. A new cap resizes a window on screen at once, so the move sees its new height
    /// (a window placed at its old height, then shortened from the bottom, would keep no margin above).
    private func refit() {
        guard let window, let visible = fitVisibleFrame() else { return }
        let chrome = window.frame.height - window.contentRect(forFrameRect: window.frame).height
        let limit = SettingsWindowFit.contentLimit(visible: visible, chrome: chrome)
        if heightCap.constant != limit {
            heightCap.constant = limit
            if window.isVisible { window.layoutIfNeeded() }
        }
        place()
    }

    /// Moves the window back inside its screen's visible frame when it runs off it top or bottom
    /// (SettingsWindowFit.placed), only while it is on screen (a hidden window's frame waits for its
    /// next layout; `show` places it after that), and never while a mouse button is down: a window
    /// the user is dragging (across screens, its cap changing on the way) stays under the pointer and
    /// is placed once every button is up. A window the user leaves partly off the screen stays there
    /// until Sill next changes its size or shows it.
    private func place() {
        guard let window, window.isVisible, let visible = fitVisibleFrame() else { return }
        guard NSEvent.pressedMouseButtons == 0 else { placeOnRelease(); return }
        let placed = SettingsWindowFit.placed(window.frame, in: visible)
        if placed.origin != window.frame.origin { window.setFrameOrigin(placed.origin) }
    }

    /// Places the window once no mouse button is down, looking ten times a second until then. A
    /// run-loop Timer in the common modes, so it also fires while AppKit tracks the mouse.
    private func placeOnRelease() {
        guard releaseWatch == nil else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard NSEvent.pressedMouseButtons == 0 else { return }
                timer.invalidate()
                self?.releaseWatch = nil
                self?.place()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        releaseWatch = timer
    }

    /// The visible frame the window must fit in: its screen's or, when it is on none or on Sill's
    /// virtual display, the first other screen's, where bringForward puts it; TEST ONLY, the top
    /// part of it (-SillTestScreenHeight).
    private func fitVisibleFrame() -> CGRect? {
        let screens = NSScreen.screens
        let ids = screens.map(Self.displayID)
        let list = zip(screens, ids).map { screen, id in
            SettingsWindowFit.Screen(visible: screen.visibleFrame, sillVirtual: id.map(StreamCoordinator.isSillVirtualDisplay) ?? false)
        }
        let on = window?.screen.flatMap(Self.displayID).flatMap { id in ids.firstIndex(of: id) }
        guard let index = SettingsWindowFit.screenIndex(windowOn: on, screens: list) else { return nil }
        return SettingsWindowFit.visible(list[index].visible, testHeight: DebugHooks.testScreenHeight)
    }

    private static func displayID(_ screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    // MARK: TEST ONLY (-SillSettingsAfter, -SillSettingsShot)

    /// The window as it stands, on one line: its frame, content and chrome, the pane's whole height
    /// and how much of it shows (the Form's scroll view), the visible frame it fits in, the cap, and
    /// the room left above and below it.
    func fitReport() -> String {
        guard let window else { return "no window" }
        func n(_ v: CGFloat) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }
        func r(_ rect: CGRect) -> String { "\(n(rect.minX)),\(n(rect.minY)) \(n(rect.width))×\(n(rect.height))" }
        let frame = window.frame
        let content = window.contentRect(forFrameRect: frame).height
        let host = tabs.visibleController
        let pane = host?.preferredContentSize.height ?? 0
        var shows = "no scroll view"
        if let scroll = host.flatMap({ Self.firstScrollView(in: $0.view) }) {
            let clip = scroll.contentView.bounds, document = scroll.documentView?.frame.height ?? 0
            shows = "shows \(n(clip.height)) of \(n(document))" + (document > clip.height + 0.5 ? ", scrolls" : "")
                + (clip.minY > 0.5 ? " (scrolled \(n(clip.minY)))" : "")
        }
        var screen = "no screen"
        if let used = fitVisibleFrame() {
            let real = window.screen?.visibleFrame
            screen = "screen \(window.screen?.localizedName ?? "none") visible \(real.map(r) ?? "none")"
                + (DebugHooks.testScreenHeight != nil ? ", as \(r(used)) (-SillTestScreenHeight)" : "")
                + "; \(n(frame.minY - used.minY)) pt over its bottom, \(n(used.maxY - frame.maxY)) under its top"
        }
        return "\(tabs.visibleTab?.title ?? "Settings"): window \(r(frame)) (content \(n(content)), chrome \(n(frame.height - content))); "
            + "pane \(n(pane)) tall, \(shows); limit \(n(heightCap.constant)); \(screen)\(window.isVisible ? "" : "; not on screen")"
    }

    /// Scrolls the pane's Form to its last row, as a scroll to the end would: what a capped pane hides
    /// below the window can be reached.
    func scrollPaneToEnd() -> Bool {
        guard let host = tabs.visibleController,
              let scroll = Self.firstScrollView(in: host.view), let document = scroll.documentView else { return false }
        let clip = scroll.contentView
        let end = max(0, document.frame.height - clip.bounds.height)
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: document.isFlipped ? end : 0))
        scroll.reflectScrolledClipView(clip)
        return true
    }

    /// Writes the window, its title bar and toolbar included, as cacheDisplay draws them.
    func writeShot(to url: URL) -> Bool {
        guard let frameView = window?.contentView?.superview,
              let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else { return false }
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        return (try? rep.representation(using: .png, properties: [:])?.write(to: url)) != nil
    }

    private static func firstScrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for sub in view.subviews { if let scroll = firstScrollView(in: sub) { return scroll } }
        return nil
    }
}

/// AppShare’s directory and detail panes each use the whole window. Sill keeps its toolbar.
@MainActor
final class SettingsTabController: NSViewController {
    static let compactWidth: CGFloat = 620
    private let model: AppModel
    private let legacy = LegacySettingsTabs()
    private lazy var directory: NSHostingController<SettingsDirectory> = {
        let host = NSHostingController(rootView: SettingsDirectory(open: { [weak self] in self?.select($0) }))
        host.sizingOptions = []
        return host
    }()
    var windowContentController: NSViewController {
        loadViewIfNeeded()
        return AppModel.isAppShare ? self : legacy
    }
    private(set) var showingDirectory = AppModel.isAppShare
    private(set) var tabViewItems: [NSTabViewItem] = []
    private(set) var selectedTabViewItemIndex = 0
    var onSelect: (() -> Void)?

    init(model: AppModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
        for tab in SettingsTab.shown {
            let pane = SettingsPane(tab: tab, model: model)
            let host = NSHostingController(rootView: SettingsPaneContent(tab: tab, pane: pane, back: { [weak self] in
                self?.showDirectory()
            }))
            host.sizingOptions = AppModel.isAppShare ? [] : [.preferredContentSize]
            host.title = tab.title
            let item = NSTabViewItem(viewController: host)
            item.label = tab.title
            item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title)
            item.identifier = tab.rawValue
            tabViewItems.append(item)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func loadView() {
        if !AppModel.isAppShare {
            legacy.tabStyle = .toolbar
            for item in tabViewItems { legacy.addTabViewItem(item) }
            legacy.onSelection = { [weak self] index in
                guard let self else { return }
                self.selectedTabViewItemIndex = index
                self.selectionChanged()
            }
            view = NSView()
            return
        }
        view = NSView()
        let height = view.heightAnchor.constraint(equalToConstant: 496)
        height.priority = NSLayoutConstraint.Priority(501)
        NSLayoutConstraint.activate([view.widthAnchor.constraint(equalToConstant: Self.compactWidth), height])
        mount(directory)
    }

    var current: SettingsTab {
        (tabViewItems[max(0, selectedTabViewItemIndex)].identifier as? String)
            .flatMap(SettingsTab.init(rawValue:)) ?? .general
    }

    var visibleTab: SettingsTab? { showingDirectory ? nil : current }

    var visibleController: NSViewController? {
        showingDirectory ? directory : tabViewItems[max(0, selectedTabViewItemIndex)].viewController
    }

    func showDirectory() {
        guard AppModel.isAppShare else { return }
        loadViewIfNeeded()
        showingDirectory = true
        mount(directory)
        selectionChanged()
    }

    func select(_ tab: SettingsTab) {
        guard let index = tabViewItems.firstIndex(where: { ($0.identifier as? String) == tab.rawValue }) else { return }
        loadViewIfNeeded()
        selectedTabViewItemIndex = index
        showingDirectory = false
        if AppModel.isAppShare {
            if let host = tabViewItems[index].viewController { mount(host) }
        } else {
            legacy.selectedTabViewItemIndex = index
        }
        selectionChanged()
    }

    private func mount(_ host: NSViewController) {
        guard host.parent !== self else { return }
        for child in children {
            child.view.removeFromSuperview()
            child.removeFromParent()
        }
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func selectionChanged() {
        onSelect?()
        guard windowContentController.view.window?.isVisible == true else { return }
        if let tab = visibleTab { model.settings.settingsTab = tab }
        model.visibleSettingsTab = visibleTab
    }
}

@MainActor
private final class LegacySettingsTabs: NSTabViewController {
    var onSelection: ((Int) -> Void)?

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        onSelection?(selectedTabViewItemIndex)
    }
}

private struct SettingsPaneContent: View {
    let tab: SettingsTab
    let pane: SettingsPane
    let back: () -> Void

    var body: some View {
        if AppModel.isAppShare {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: AppShareDesign.Space.xs) {
                    Button(action: back) {
                        Label("All Settings", systemImage: "chevron.left")
                            .font(.callout)
                            .foregroundStyle(AppShareAppearance.secondary)
                            .frame(minHeight: AppShareDesign.MinTarget.mac, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.leftArrow, modifiers: .command)
                    .accessibilityIdentifier("settings-all-sections")
                    Text(tab.title)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(AppShareAppearance.ink)
                        .accessibilityAddTraits(.isHeader)
                }
                .padding(.horizontal, AppShareDesign.Layout.windowPadding)
                .padding(.top, AppShareDesign.Space.md)
                .padding(.bottom, AppShareDesign.Space.sm)

                pane.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(AppShareAppearance.canvas)
            .environment(\.colorScheme, .dark)
        } else {
            pane.frame(width: 520)
        }
    }
}

private struct SettingsDirectory: View {
    let open: (SettingsTab) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppShareDesign.Space.md) {
                Text("Settings")
                    .font(.system(size: 22, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                group("This Mac", tabs: [.general, .permissions])
                group("Sharing", tabs: [.streaming, .virtualDisplay])
                group("Connections", tabs: [.devices, .remoteAccess, .iosDevices])
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(AppShareDesign.Layout.windowPadding)
        }
        .foregroundStyle(AppShareAppearance.ink)
        .background(AppShareAppearance.canvas)
        .environment(\.colorScheme, .dark)
    }

    private func group(_ title: String, tabs: [SettingsTab]) -> some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.xs) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppShareAppearance.secondary)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(tabs, id: \.rawValue) { tab in
                    if tab != tabs.first { Divider() }
                    SettingsDirectoryRow(tab: tab, open: open)
                }
            }
            .background(AppShareAppearance.surface, in: RoundedRectangle(cornerRadius: AppShareDesign.Layout.controlRadius))
        }
    }
}

private struct SettingsDirectoryRow: View {
    let tab: SettingsTab
    let open: (SettingsTab) -> Void
    @State private var hovering = false

    var body: some View {
        Button { open(tab) } label: {
            HStack(spacing: AppShareDesign.Layout.iconGap) {
                VStack(alignment: .leading, spacing: AppShareDesign.Space.xs) {
                    Text(tab.title).font(.callout.weight(.semibold))
                    Text(detail).font(.caption).foregroundStyle(AppShareAppearance.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppShareAppearance.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, AppShareDesign.Layout.gutter)
            .padding(.vertical, AppShareDesign.Space.xs)
            .frame(minHeight: 44)
            .background(hovering ? AppShareAppearance.control : .clear,
                        in: RoundedRectangle(cornerRadius: AppShareDesign.Layout.controlRadius))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(tab.title)
        .accessibilityHint(detail)
        .accessibilityIdentifier("settings-navigation-\(tab.rawValue)")
    }

    private var detail: String {
        switch tab {
        case .general: "Startup, clipboard and microphone"
        case .permissions: "Screen Recording and Accessibility"
        case .streaming: "Video quality, audio and frame rate"
        case .virtualDisplay: "Shared display size"
        case .devices: "Pair and manage devices"
        case .remoteAccess: "Remote connections"
        case .iosDevices: "Apple app installation and updates"
        }
    }
}

/// Where Sill's windows appear, and how they come forward.
@MainActor
enum WindowPlacement {
    /// Centres `window` on the main display when it has no screen or sits on the Sill virtual
    /// display (a streamed window lives there, off the user's screens), then activates Sill and
    /// makes the window key. An accessory app's activation can be refused when no click led to
    /// it; the window is then ordered front anyway on the next turn, visible if not key.
    static func bringForward(_ window: NSWindow) {
        if onNoUsefulScreen(window), let area = NSScreen.screens.first?.visibleFrame {
            let size = window.frame.size
            window.setFrameOrigin(NSPoint(x: area.midX - size.width / 2, y: area.midY - size.height / 2))
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if !window.isKeyWindow { window.orderFrontRegardless() }
            }
        }
    }

    /// A window a device put up (a pairing window it asked for, the cable notice): in front of every
    /// app's windows (over a full-screen app too, with `.fullScreenAuxiliary` in its collection
    /// behavior), off the virtual display, without activating Sill or taking the keyboard, so a
    /// device's request can never swallow what is being typed in another app. A click makes it key.
    /// (docs/home-pairing-plan.md §6.3)
    static func showInFront(_ window: NSWindow) {
        if onNoUsefulScreen(window), let area = NSScreen.screens.first?.visibleFrame {
            let size = window.frame.size
            window.setFrameOrigin(NSPoint(x: area.midX - size.width / 2, y: area.midY - size.height / 2))
        }
        window.orderFrontRegardless()
    }

    private static func onNoUsefulScreen(_ window: NSWindow) -> Bool {
        guard let screen = window.screen else { return true }
        guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return false }
        return StreamCoordinator.isSillVirtualDisplay(id)
    }
}
