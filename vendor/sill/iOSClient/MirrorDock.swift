import Foundation
import StreamProtocol

// The Dock (owner, 2026-12-05): rounded tiles on a translucent bar that floats over the bottom of the
// picture, with a small dot under the current tile. In Full Screen Mirror its tiles switch the shown
// display's desktops, after one tile per display when the Mac has more than one; in windows mode they
// switch the shared app's windows, and the last tile opens the window picker. It replaces the desktop
// pictures. This file is the part with no drawing: which tiles there are, which one is current, and when
// the Dock and its handle show. DockView.swift draws it.
//
// With a Mac that serves its Dock (kind 218, owner, 2026-12-06), the Dock opens on the Mac's own Dock apps,
// in the Mac's order, in both modes: one tap opens or brings up that app (`DockModel.apps`), with the dot under
// a running app as on the Mac. The desktops and displays (Mirror) or the shared app's windows (windows mode)
// move to the Dock's second page, behind its Display or Windows button (`DockPresence.secondary`). An older Mac
// keeps the tiles above.
//
// The floating capsule, the separate handle that fades when idle and comes back on a touch, and keeping
// to the picture's page of a folded screen follow Marionette's ControlStrip
// (github.com/TuringSoftware/Marionette, App/, GPL-3.0): ideas only, none of its code.

struct DockTile: Identifiable, Equatable {
    enum Action: Equatable {
        /// Show this display, as the display picks do.
        case display(String)
        /// Switch the shown display to this desktop (a Space), by its Mission Control id.
        case desktop(display: String, space: String)
        /// Show this window of the shared app, as its header tab does.
        case window(UInt32)
        /// Open the window picker for other apps.
        case otherApps
        /// Open or bring up this app of the Mac's Dock, by its catalog id (kind 218).
        case app(String)
    }

    let action: Action
    /// The face: a desktop's number, "Display 2", a window's short title, "Other Apps".
    let label: String
    /// What VoiceOver reads.
    let accessibilityLabel: String
    /// The app whose icon a window tile shows.
    let bundleID: String?
    let current: Bool
    /// False while the tile cannot act: it is current, or the Mac does not allow the change now.
    let enabled: Bool
    /// An app of the Mac's Dock that is running: the dot under it, as on the Mac.
    var running = false

    var id: String {
        switch action {
        case .display(let id): "display:" + id
        case .desktop(let display, let space): "desktop:" + display + ":" + space
        case .window(let id): "window:\(id)"
        case .otherApps: "otherApps"
        case .app(let id): "app:" + id
        }
    }
}

struct DockItems: Equatable {
    static let none = DockItems(leading: [], trailing: [])

    /// Displays in Mirror (only with more than one), the shared app's windows in windows mode.
    let leading: [DockTile]
    /// The shown display's desktops in Mirror; the tile that opens the picker in windows mode.
    let trailing: [DockTile]

    /// A divider sits between the two groups when both have tiles.
    var divided: Bool { !leading.isEmpty && !trailing.isEmpty }
    var tiles: [DockTile] { leading + trailing }
    var isEmpty: Bool { leading.isEmpty && trailing.isEmpty }
    var current: DockTile? { trailing.first(where: \.current) ?? leading.first(where: \.current) }

    /// Whether the Dock is there to open: it has tiles, or a shortcut after them that can act now. One
    /// display with no Spaces (an older Mac, or a host that cannot read them) still gets the Mirror
    /// toolbar's actions from it.
    func offered(shortcutsEnabled: [Bool]) -> Bool { !isEmpty || shortcutsEnabled.contains(true) }
}

/// The Mirror toolbar's actions after the Dock's tiles, offered as the toolbar offers them now: Fill or
/// Fit, the keyboard, then Settings, with Disconnect beside Settings while a display or mode change is
/// pending, as the toolbar adds it. Settings cannot open while the Mac is locked, as the toolbar disables it.
enum MirrorDockShortcut: Equatable {
    case framing, keyboard, settings, disconnect

    struct Offer: Equatable {
        let shortcut: MirrorDockShortcut
        let enabled: Bool
    }

    /// `busy`: a display or mode change is pending, or the Mac is locked (a lock is always busy);
    /// `locked`: the Mac is locked, so Settings cannot open.
    static func offers(busy: Bool, keyboard: Bool, locked: Bool) -> [Offer] {
        if busy {
            return [Offer(shortcut: .framing, enabled: false),
                    Offer(shortcut: .keyboard, enabled: false),
                    Offer(shortcut: .settings, enabled: !locked),
                    Offer(shortcut: .disconnect, enabled: true)]
        }
        return [Offer(shortcut: .framing, enabled: true),
                Offer(shortcut: .keyboard, enabled: keyboard),
                Offer(shortcut: .settings, enabled: true)]
    }
}

/// Whether the client glass dock renders: the bar, the grip, and the outside catcher.
/// Full Screen Mirror is full-screen. Chrome hidden is full-screen and full-window: the picture is alone,
/// so this leaves no hit area, no grip, and no reserved inset. An app-window share with chrome shown keeps it.
/// Callers mount nothing when this is false. The picture keeps the space.
enum GlassDock {
    static func renders(fullScreenMirror: Bool, chromeHidden: Bool, appWindow: Bool) -> Bool {
        if fullScreenMirror || chromeHidden { return false }
        return appWindow
    }
}

/// Where Full Screen Mirror's Dock can show: over a live Mirror picture only. The same test mounts the
/// Dock and enables the toolbar's Display control, so Display never claims a Dock that is not on screen:
/// not over "Mirroring has stopped" (the Mac's capture ended while the viewer stays in Mirror), the opening
/// display, the lock screen, a sheet over the picture, or a scene that is not active. An older Mac's
/// picture with no display metadata is live too: the test reads none. `GlassDock.renders` still decides
/// whether that Dock is drawn.
enum MirrorDockSurface {
    /// `picture`: Mirror is picked, the Mac's active mode is Mirror and its desktop is shown.
    static func live(picture: Bool, opening: Bool, locked: Bool, sceneActive: Bool, covered: Bool) -> Bool {
        picture && !opening && !locked && sceneActive && !covered
    }

    /// The Dock is there to open (its handle, the toolbar's Display control) on a live surface, with tiles
    /// or a shortcut that can act.
    static func offered(live: Bool, items: DockItems, shortcutsEnabled: [Bool]) -> Bool {
        live && items.offered(shortcutsEnabled: shortcutsEnabled)
    }
}

enum DockModel {
    /// A window tile's title is cut to this many characters; VoiceOver reads all of it.
    static let shortTitle = 24

    /// Full Screen Mirror: with more than one display, one tile per display (the shown one current), then
    /// one tile per desktop of the shown display in Mission Control order, numbered from 1. The host's
    /// per-display catalog wins over the single-display list, as it does on the Mac's side. A full-screen
    /// app's Space is a numbered desktop too: the host sends no app icon or name for it.
    static func mirror(_ mirror: ViewerMirrorState?, canPickDisplay: Bool, canSwitchDesktop: Bool) -> DockItems {
        guard let mirror, mirror.displays.contains(where: { $0.id == mirror.display }) else { return .none }
        let displays: [DockTile] = mirror.displays.count < 2 ? [] : mirror.displays.enumerated().map { index, display in
            let current = display.id == mirror.display
            let name = SafeText.label(display.name, limit: 64)
            return DockTile(action: .display(display.id), label: "Display \(index + 1)",
                            accessibilityLabel: name.isEmpty ? "Display \(index + 1)" : "Display \(index + 1), \(name)",
                            bundleID: nil, current: current, enabled: canPickDisplay && !current)
        }
        let desktops: (current: String, ids: [String])? = {
            if let topology = mirror.workspaces, topology.valid,
               let group = topology.displays.first(where: { $0.display == mirror.display }) {
                return (group.current, group.ids)
            }
            if let spaces = mirror.spaces, spaces.valid { return (spaces.current, spaces.ids) }
            return nil
        }()
        let spaces: [DockTile] = (desktops?.ids ?? []).enumerated().map { index, id in
            let current = id == desktops?.current
            return DockTile(action: .desktop(display: mirror.display, space: id), label: "\(index + 1)",
                            accessibilityLabel: "Desktop \(index + 1)", bundleID: nil,
                            current: current, enabled: canSwitchDesktop && !current)
        }
        return DockItems(leading: displays, trailing: spaces)
    }

    /// Windows mode: one tile per window of the shared app, in the header tabs' order, the shown one
    /// current, then the tile that opens the picker for other apps. A Mac too old to switch windows in place
    /// still lists them, without letting a tap act, and still offers the picker.
    static func windows(_ windows: [WindowInfo], active: StreamSource, shared: Bool, canSwitch: Bool,
                        canPick: Bool) -> DockItems {
        let tabs = ScopedWindowTabs(windows: windows, active: active, available: shared).tabs
        guard !tabs.isEmpty else { return .none }
        let leading = tabs.map { tab in
            let window = windows.first { $0.id == tab.id }
            let app = window.map { SafeText.label($0.appName, limit: 64) } ?? ""
            return DockTile(action: .window(tab.id), label: short(tab.title),
                            accessibilityLabel: app.isEmpty ? tab.title : "\(app), \(tab.title)",
                            bundleID: window?.bundleID, current: tab.selected,
                            enabled: canSwitch && !tab.selected)
        }
        return DockItems(leading: leading, trailing: [otherApps(canPick: canPick)])
    }

    /// The tile that opens the window picker, the last of the windows-mode Dock.
    static func otherApps(canPick: Bool) -> DockTile {
        DockTile(action: .otherApps, label: "Other Apps", accessibilityLabel: "Choose another app or window",
                 bundleID: nil, current: false, enabled: canPick)
    }

    /// The Mac's Dock (kind 218) in the Mac's own order: one tile per app with its name and icon, the dot under a
    /// running one, none current. `enabled`: whether a tap can act now (Mirror: its live control grant; windows
    /// mode: no other choice under way).
    static func apps(_ catalog: MacDockCatalog?, enabled: Bool) -> [DockTile] {
        (catalog?.apps ?? []).map { app in
            DockTile(action: .app(app.id), label: app.name,
                     accessibilityLabel: app.running ? "\(app.name), open" : app.name,
                     bundleID: nil, current: false, enabled: enabled, running: app.running)
        }
    }

    /// The Dock's first page with the Mac's apps: the apps, then in windows mode the tile that opens the picker.
    static func appsPage(_ apps: [DockTile], picker: DockTile?) -> DockItems {
        DockItems(leading: apps, trailing: picker.map { [$0] } ?? [])
    }

    /// Whether the Dock has a second page for this mode: Mirror's displays and desktops, or more than one window
    /// of the shared app in windows mode.
    static func hasSecondPage(_ navigation: DockItems, windows: Bool) -> Bool {
        windows ? navigation.leading.count > 1 : !navigation.isEmpty
    }

    /// The page a Dock shows with a Mac that serves its Dock: the second page only while it was asked for and
    /// still has tiles (a page that empties falls back to the apps, with its button gone); an older Mac's Dock
    /// is its navigation alone. Windows mode's second page holds the shared app's windows without the picker
    /// tile; `picker` ends the apps page, also before any window is shared.
    static func page(apps: [DockTile], navigation: DockItems, picker: DockTile? = nil, served: Bool, secondary: Bool,
                     windows: Bool) -> DockItems {
        guard served else { return navigation }
        if secondary, hasSecondPage(navigation, windows: windows) {
            return windows ? DockItems(leading: navigation.leading, trailing: []) : navigation
        }
        return appsPage(apps, picker: picker)
    }

    static func short(_ title: String) -> String {
        title.count <= shortTitle ? title : String(title.prefix(shortTitle - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// When the Dock and its handle show. Times are seconds on one monotonic clock.
///
/// The Dock is hidden at first. The handle, or the toolbar's desktop control, shows it; it hides 3 s after
/// the last touch on it, right after a pick, or on a tap outside it. The handle fades a few seconds after
/// the last touch anywhere on the picture and comes back on the next one; with VoiceOver or TalkBack on it
/// never fades.
struct DockPresence: Equatable {
    static let hideAfter: TimeInterval = 3
    static let handleFadesAfter: TimeInterval = 4

    private(set) var shown = false
    private(set) var hideAt: TimeInterval?
    private(set) var handleUntil: TimeInterval = 0
    /// The Dock shows its second page (desktops and displays, or the shared app's windows) instead of the Mac's
    /// apps. Hiding turns back to the apps, so every reveal starts on them.
    private(set) var secondary = false

    mutating func reveal(at now: TimeInterval) {
        shown = true
        hideAt = now + Self.hideAfter
    }

    /// The Display or Windows button, and Apps to come back: a touch on the Dock, so its 3 s restart.
    mutating func flipPage(at now: TimeInterval) {
        guard shown else { return }
        secondary.toggle()
        hideAt = now + Self.hideAfter
    }

    /// The toolbar's desktop control.
    mutating func toggle(at now: TimeInterval) {
        if shown { hide(at: now) } else { reveal(at: now) }
    }

    /// A finger on the Dock, its scroll included, restarts its 3 s; the Dock's own scroll to its current tile
    /// does not (DockScrollTouch).
    mutating func touchedDock(at now: TimeInterval) {
        if shown { hideAt = now + Self.hideAfter }
    }

    /// Whether a touch on the Dock must be recorded now: a scroll reports every frame, a quarter second is enough.
    func wantsDockTouch(at now: TimeInterval) -> Bool {
        shown && (hideAt ?? 0) - now < Self.hideAfter - 0.25
    }

    mutating func picked(at now: TimeInterval) { hide(at: now) }
    mutating func tappedOutside(at now: TimeInterval) { hide(at: now) }

    /// Any touch on the picture brings the handle back.
    mutating func touchedScreen(at now: TimeInterval) {
        handleUntil = max(handleUntil, now + Self.handleFadesAfter)
    }

    /// Nothing left to show (the Mac stopped offering desktops, the session ended).
    mutating func emptied(at now: TimeInterval) {
        if shown { hide(at: now) }
    }

    mutating func tick(at now: TimeInterval) {
        if shown, let hideAt, now >= hideAt { hide(at: now) }
    }

    mutating func hide(at now: TimeInterval) {
        shown = false
        secondary = false
        hideAt = nil
        handleUntil = now + Self.handleFadesAfter
    }

    func handleVisible(at now: TimeInterval, assistive: Bool) -> Bool {
        !shown && (assistive || now < handleUntil)
    }

    /// The next deadline that matters to what is visible, if any: the shown Dock's 3 s, or the shown
    /// handle's fade. A handle the Dock covers has none, so its old deadline never stands in for the Dock's.
    func nextChange(after now: TimeInterval) -> TimeInterval? {
        shown ? hideAt : (handleUntil > now ? handleUntil : nil)
    }

    /// Whether a touch on the picture must be recorded now: once a second is enough for a 4 s fade.
    func wantsScreenTouch(at now: TimeInterval) -> Bool {
        handleUntil - now < Self.handleFadesAfter - 1
    }
}

/// Which scrolls of the Dock are touches on it: only a finger's. The Dock scrolls by itself to keep its
/// current tile in view, when it opens or the Mac changes the current desktop, and that must not restart
/// its 3 s. `finger`: whether a finger is on the Dock's scroll view, where the system tells (iOS 18 and
/// later); nil where it cannot (iOS 17), and then a scroll soon after the Dock's own (`revealedAt`) is taken
/// as that one.
enum DockScrollTouch {
    /// How long the Dock's own scroll to its current tile takes to land.
    static let ownScrollLands: TimeInterval = 0.5

    static func counts(finger: Bool?, revealedAt: TimeInterval?, now: TimeInterval) -> Bool {
        if let finger { return finger }
        guard let revealedAt else { return true }
        return now - revealedAt >= ownScrollLands
    }
}

/// A finger on the Dock's scroll view, from the scroll view's own pan (iOS 17, which has no scroll phases; iOS 18
/// reports the same through its phases). The finger going down and lifting restart the 3 s, the lift always, so the
/// Dock hides 3 s after the last finger; a scroll counts only while the finger is down, so neither the Dock's own
/// scroll to its current tile nor a fling's coasting after the lift keeps it up.
struct DockScrollFinger: Equatable {
    enum Event { case began, moved, ended, offset }
    /// `restart`: restart the 3 s now; `touch`: a touch on the Dock (recorded when due, `wantsDockTouch`).
    enum Effect: Equatable { case none, touch, restart }

    private(set) var down = false

    mutating func handle(_ event: Event) -> Effect {
        switch event {
        case .began:
            down = true
            return .restart
        case .ended:
            guard down else { return .none }
            down = false
            return .restart
        case .moved, .offset:
            return down ? .touch : .none
        }
    }
}

/// The handle shows the Dock on a tap or on a swipe upward that starts on it. The screen's own edge is
/// left to the system's Home gesture: the handle sits above it.
enum DockHandle {
    static let slop: Double = 10

    static func reveals(dx: Double, dy: Double, slop: Double = DockHandle.slop) -> Bool {
        let tap = abs(dx) <= slop && abs(dy) <= slop
        let upward = -dy >= slop && -dy > abs(dx)
        return tap || upward
    }
}
