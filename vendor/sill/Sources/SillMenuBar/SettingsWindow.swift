import AppKit
import Combine
import SwiftUI
import SillHostCore
import StreamProtocol

/// The Settings window's tabs, in the sidebar's order. Each groups settings by what the person is
/// doing, and every tab shows in the same fixed window (SettingsWindowFit).
enum SettingsTab: String, CaseIterable {
    case general, connection, sharing, audio, display, devices, permissions, remoteAccess, iosDevices

    /// The tabs this app shows: iPhone & iPad (installing AppShare for iPad with this Mac's
    /// developer certificate) only in AppShare.
    static var shown: [SettingsTab] { allCases.filter { $0 != .iosDevices || AppModel.isAppShare } }

    var title: String {
        switch self {
        case .general: "General"
        case .connection: "Connection"
        case .sharing: "Sharing"
        case .audio: "Audio"
        case .display: "Display"
        case .devices: "Devices"
        case .permissions: "Permissions"
        case .remoteAccess: AppModel.isAppShare ? "AppShare Network" : "Remote Access"
        case .iosDevices: "iPhone & iPad"
        }
    }

    /// One line at the top of the pane: what this tab is for.
    var purpose: String {
        switch self {
        case .general: "Startup and this Mac."
        case .connection: "How devices find and connect to this Mac."
        case .sharing: "What paired devices can use on this Mac."
        case .audio: "Microphones and sound for devices."
        case .display: "Video quality, virtual display and capture."
        case .devices: "Devices paired with this Mac."
        case .permissions: "What macOS must allow for sharing."
        case .remoteAccess: AppModel.isAppShare ? "AppShare Network and remote access." : "Remote access through a VPN or the internet."
        case .iosDevices: "AppShare on iPhone and iPad."
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .connection: "network"
        case .sharing: "square.and.arrow.up"
        case .audio: "mic"
        case .display: "display"
        case .devices: "ipad.and.iphone"
        case .permissions: "lock.shield"
        case .remoteAccess: "globe"
        case .iosDevices: "apps.ipad"
        }
    }

    /// A tab saved by an earlier build, whose tabs were split differently: Display now holds what
    /// Streaming and Virtual Display had.
    static func restored(_ raw: String?) -> SettingsTab? {
        guard let raw else { return nil }
        if let tab = SettingsTab(rawValue: raw) { return tab }
        switch raw {
        case "streaming", "virtualDisplay": return .display
        default: return nil
        }
    }
}

/// The selected Settings tab, shared by the sidebar and the controller.
@MainActor
final class SettingsSelection: ObservableObject {
    @Published var tab: SettingsTab
    init(_ tab: SettingsTab) { self.tab = tab }
}

/// The Settings sidebar: every destination with its symbol, in a native source list. Nothing here
/// decides a size: the window is fixed (SettingsWindowFit), and the pane takes what is left.
struct SettingsSidebar: View {
    @ObservedObject var selection: SettingsSelection

    var body: some View {
        List(SettingsTab.shown, id: \.self, selection: Binding(
            get: { selection.tab },
            set: { if let tab = $0 { selection.tab = tab } })) { tab in
            Label(tab.title, systemImage: tab.symbol)
                .padding(.vertical, 2)
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(AppShareAppearance.canvas)
        .environment(\.colorScheme, .dark)
    }
}

/// The Settings window's content: the sidebar of destinations beside the selected pane. Every tab
/// shows in the same fixed size (SettingsWindowFit); SettingsWindowController caps the height on a
/// short screen (issue #59).
@MainActor
final class SettingsTabController: NSViewController {
    /// The fixed size every tab shows in.
    static var contentSize: CGSize { SettingsWindowFit.contentSize }
    /// What the pane gets beside the sidebar.
    static var detailWidth: CGFloat { contentSize.width - SettingsWindowFit.sidebarWidth }
    private let model: AppModel
    private let selection: SettingsSelection
    private let sidebar: NSHostingController<SettingsSidebar>
    private let detail: NSHostingController<SettingsPane>
    private var watch: AnyCancellable?
    /// Every selection, the window's own included: SettingsWindowController sets the cap again.
    var onSelect: (() -> Void)?

    init(model: AppModel) {
        self.model = model
        let selection = SettingsSelection(model.settings.settingsTab)
        self.selection = selection
        sidebar = NSHostingController(rootView: SettingsSidebar(selection: selection))
        detail = NSHostingController(rootView: SettingsPane(tab: model.settings.settingsTab, model: model,
                                                           openTab: { tab in selection.tab = tab }))
        super.init(nibName: nil, bundle: nil)
        watch = selection.$tab.dropFirst().sink { [weak self] tab in
            guard let self else { return }
            detail.rootView = SettingsPane(tab: tab, model: model,
                                           openTab: { tab in selection.tab = tab })
            // Only while the window is on screen: it opens on the saved tab, and saving that
            // would reopen Settings on it every launch.
            if view.window?.isVisible == true {
                model.settings.settingsTab = tab
                model.visibleSettingsTab = tab
            }
            onSelect?()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func loadView() {
        let container = NSView()
        for sub in [sidebar.view, detail.view] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(sub)
        }
        NSLayoutConstraint.activate([
            sidebar.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            sidebar.view.topAnchor.constraint(equalTo: container.topAnchor),
            sidebar.view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            sidebar.view.widthAnchor.constraint(equalToConstant: SettingsWindowFit.sidebarWidth),
            detail.view.leadingAnchor.constraint(equalTo: sidebar.view.trailingAnchor),
            detail.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            detail.view.topAnchor.constraint(equalTo: container.topAnchor),
            detail.view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        // The same size for every tab: above a pane's own preferred height (AppKit's 501
        // constraint) and below the window's screen cap (750, SettingsWindowController).
        let fixed = Self.contentSize
        let height = container.heightAnchor.constraint(equalToConstant: fixed.height)
        height.priority = NSLayoutConstraint.Priority(749)
        height.identifier = "Sill.settingsFixedHeight"
        let width = container.widthAnchor.constraint(equalToConstant: fixed.width)
        width.priority = .defaultHigh
        width.identifier = "Sill.settingsFixedWidth"
        NSLayoutConstraint.activate([height, width])
        view = container
    }

    var windowContentController: NSViewController { self }
    var visibleTab: SettingsTab? { current }
    var visibleController: NSViewController? { detail }

    var current: SettingsTab { selection.tab }

    func select(_ tab: SettingsTab) { selection.tab = tab }
}

/// Settings, owned by AppKit: a native sidebar of destinations beside the selected pane.
/// Opens from the menu, ⌘,, onboarding or reopening the app, and stays off the shared virtual
/// display. The window is made once and hidden on close.
///
/// Never taller than its screen (issue #59, docs/settings-window-plan.md). The window is fixed
/// (SettingsTabController: 720×560 content, the same for every tab) and not resizable. A pane's
/// whole Form still asks for its preferredContentSize at priority 501, just over the window's own
/// 500 for keeping its size, so `heightCap` keeps the content at most
/// `SettingsWindowFit.fittedContentHeight` for the window's screen, at 750, and the Form scrolls.
/// Its constant follows the screen (`refit`); the window is moved back onto the screen when Sill's
/// own changes leave it partly outside (`place`).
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

    /// A deep link opens its pane. A regular launch restores the last selected tab.
    func show(tab: SettingsTab?) {
        tabs.select(tab ?? model.settings.settingsTab)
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
        // The fixed height, or all a short screen allows (issue #59): the cap is never taller.
        let height = SettingsWindowFit.fittedContentHeight(limit: limit)
        if heightCap.constant != height {
            heightCap.constant = height
            if window.isVisible { window.layoutIfNeeded() }
        }
        place()
    }

    /// Moves the window back inside its screen's visible frame when it runs off it top or bottom,
    /// or sideways after a display change (SettingsWindowFit.placed), only while it is on screen
    /// (a hidden window's frame waits for its next layout; `show` places it after that), and never
    /// while a mouse button is down: a window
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
