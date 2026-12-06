import Foundation

var passed = 0
var failed = 0
func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    if condition() { passed += 1 } else { failed += 1; print("FAIL \(label)") }
}

let revision = "6f1d2c3b-4a5e-4f60-8172-93a4b5c6d7e8"
let later = "0a1b2c3d-4e5f-4061-8273-94a5b6c7d8e9"
let main = "1d7c3a5e-2b4f-4c6d-8e9f-0a1b2c3d4e5f"
let side = "2e8d4b6f-3c5a-4d7e-9f0a-1b2c3d4e5f60"

func spaces(_ count: Int, current: Int = 1, revision: String = revision) -> ViewerMirrorState.Spaces {
    ViewerMirrorState.Spaces(revision: revision, current: String(100 + current), ids: (1...count).map { String(100 + $0) })
}

func mirror(displays: [String] = [main], shown: String = main, spaces: ViewerMirrorState.Spaces? = nil,
            workspaces: ViewerMirrorState.Workspaces? = nil) -> ViewerMirrorState {
    ViewerMirrorState(displays: displays.enumerated().map { .init(id: $1, name: "Panel \($0 + 1)") }, display: shown,
                      canControl: true, spaces: spaces, workspaces: workspaces)
}

func desktops(_ items: DockItems) -> [String] {
    items.trailing.compactMap { if case .desktop(_, let space) = $0.action { space } else { nil } }
}

// MARK: Full Screen Mirror

for count in [1, 16, 32] {
    let items = DockModel.mirror(mirror(spaces: spaces(count, current: count)), canPickDisplay: true, canSwitchDesktop: true)
    check(items.leading.isEmpty, "\(count) desktops on one display: no display tiles")
    check(!items.divided, "\(count) desktops on one display: no divider")
    check(items.trailing.count == count, "\(count) desktops: one tile each")
    check(items.trailing.map(\.label) == (1...count).map(String.init), "\(count) desktops: numbered from 1 in Mission Control order")
    check(desktops(items) == (1...count).map { String(100 + $0) }, "\(count) desktops: in the host's order")
    check(items.trailing.filter(\.current).count == 1 && items.trailing.last?.current == true, "\(count) desktops: the current one, alone, is marked")
    check(items.current?.label == String(count), "\(count) desktops: the current tile is found")
    check(items.trailing.allSatisfy { $0.enabled == !$0.current }, "\(count) desktops: every other desktop can be picked")
    check(items.trailing.allSatisfy { $0.accessibilityLabel.hasPrefix("Desktop ") }, "\(count) desktops: read as desktops")
}

// A full-screen app's Space is one more Space in Mission Control's list; the host sends no app for it.
let fullScreenApp = DockModel.mirror(mirror(spaces: spaces(3, current: 3)), canPickDisplay: true, canSwitchDesktop: true)
check(fullScreenApp.trailing[2].label == "3" && fullScreenApp.trailing[2].bundleID == nil,
      "a full-screen app's Space is a numbered desktop with no icon")

// Without Control, desktops show but cannot act; the current one is still marked.
let viewOnly = DockModel.mirror(mirror(spaces: spaces(4, current: 2)), canPickDisplay: true, canSwitchDesktop: false)
check(viewOnly.trailing.count == 4 && viewOnly.trailing.allSatisfy { !$0.enabled }, "view-only: desktops are inert")
check(viewOnly.trailing[1].current, "view-only: the current desktop is marked")

// Two displays: display tiles first, a divider, then the shown display's desktops only.
let catalog = ViewerMirrorState.Workspaces(revision: revision, displays: [
    .init(display: main, current: "102", ids: ["101", "102", "103"]),
    .init(display: side, current: "201", ids: ["201", "202"]),
])
let two = DockModel.mirror(mirror(displays: [main, side], shown: main, spaces: spaces(3, current: 2), workspaces: catalog),
                           canPickDisplay: true, canSwitchDesktop: true)
check(two.leading.map(\.label) == ["Display 1", "Display 2"], "two displays: a tile each, numbered")
check(two.leading.map(\.current) == [true, false], "two displays: the shown one is marked")
check(two.leading.map(\.enabled) == [false, true], "two displays: the other one can be picked")
check(two.leading[1].action == .display(side), "two displays: a display tile shows that display")
check(two.divided, "two displays: a divider between displays and desktops")
check(desktops(two) == ["101", "102", "103"], "two displays: only the shown display's desktops")
check(two.trailing.allSatisfy { if case .desktop(let display, _) = $0.action { display == main } else { false } },
      "two displays: desktops switch the shown display")
check(two.leading[0].accessibilityLabel == "Display 1, Panel 1", "a display tile reads its name")
let otherShown = DockModel.mirror(mirror(displays: [main, side], shown: side, workspaces: catalog),
                                  canPickDisplay: true, canSwitchDesktop: true)
check(desktops(otherShown) == ["201", "202"] && otherShown.trailing[0].current, "the other display shown: its desktops")
let noPick = DockModel.mirror(mirror(displays: [main, side], spaces: spaces(2)), canPickDisplay: false, canSwitchDesktop: true)
check(noPick.leading.allSatisfy { !$0.enabled }, "while a display change is pending, display tiles are inert")

// The per-display catalog wins over the single-display list; an invalid one falls back to it.
let disagree = ViewerMirrorState.Workspaces(revision: revision, displays: [.init(display: main, current: "105", ids: ["104", "105"])])
let catalogWins = DockModel.mirror(mirror(spaces: spaces(3), workspaces: disagree), canPickDisplay: true, canSwitchDesktop: true)
check(desktops(catalogWins) == ["104", "105"] && catalogWins.trailing[1].current, "the catalog wins over the Spaces list")
let broken = ViewerMirrorState.Workspaces(revision: "not-a-uuid", displays: [.init(display: main, current: "105", ids: ["105"])])
let fallBack = DockModel.mirror(mirror(spaces: spaces(3), workspaces: broken), canPickDisplay: true, canSwitchDesktop: true)
check(desktops(fallBack) == ["101", "102", "103"], "an invalid catalog falls back to the Spaces list")
let invalidSpaces = ViewerMirrorState.Spaces(revision: revision, current: "999", ids: ["101"])
check(DockModel.mirror(mirror(spaces: invalidSpaces), canPickDisplay: true, canSwitchDesktop: true).isEmpty,
      "an invalid Spaces list on one display leaves the Dock empty")

// An older Mac that sends no Spaces: one display gives no tiles, two give display tiles only.
let bare = DockModel.mirror(mirror(), canPickDisplay: true, canSwitchDesktop: true)
check(bare.isEmpty, "older Mac, one display: no tiles")
let olderTwo = DockModel.mirror(mirror(displays: [main, side]), canPickDisplay: true, canSwitchDesktop: true)
check(olderTwo.leading.count == 2 && olderTwo.trailing.isEmpty && !olderTwo.divided, "older Mac, two displays: displays only")
check(DockModel.mirror(nil, canPickDisplay: true, canSwitchDesktop: true) == .none, "no Mirror: no Dock")
check(DockModel.mirror(mirror(shown: side), canPickDisplay: true, canSwitchDesktop: true) == .none,
      "a shown display missing from the list: no Dock")

// The Dock is there to open with tiles or a shortcut that can act: one display with no Spaces (an older
// Mac, or a host that cannot read them) still has it for the Mirror toolbar's actions.
let idle = MirrorDockShortcut.offers(busy: false, keyboard: false)
check(bare.offered(shortcutsEnabled: idle.map(\.enabled)), "one display with no Spaces: the Dock is offered for its shortcuts")
check(!bare.offered(shortcutsEnabled: []), "no tiles and no shortcuts: no Dock")
check(!bare.offered(shortcutsEnabled: [false, false]), "no tiles and no shortcut that can act: no Dock")
check(olderTwo.offered(shortcutsEnabled: []), "tiles alone offer the Dock (windows mode has no shortcuts)")
check(idle.map(\.shortcut) == [.framing, .keyboard, .settings], "the toolbar's actions in its order: Fill/Fit, Keyboard, Settings")
check(idle.map(\.enabled) == [true, false, true], "without input the keyboard cannot act; Fill/Fit and Settings can")
let typing = MirrorDockShortcut.offers(busy: false, keyboard: true)
check(typing.map(\.enabled) == [true, true, true], "with input every shortcut can act")
// While a display or mode change is pending the toolbar offers Disconnect in Settings' place, and so does the Dock.
let busy = MirrorDockShortcut.offers(busy: true, keyboard: true)
check(busy.map(\.shortcut) == [.framing, .keyboard, .disconnect], "busy: Disconnect in Settings' place, as on the toolbar")
check(busy.map(\.enabled) == [false, false, true], "busy: only Disconnect can act, as on the toolbar")
check(bare.offered(shortcutsEnabled: busy.map(\.enabled)), "busy with no tiles: the Dock still offers Disconnect")

// The Dock shows only over a live Mirror picture, and the toolbar's Display control offers it only there.
// The Mac's capture ending leaves the viewer in Mirror over "Mirroring has stopped", where Settings could
// still act: Display must not toggle a Dock that is not on screen.
func live(picture: Bool = true, opening: Bool = false, locked: Bool = false, sceneActive: Bool = true,
          covered: Bool = false) -> Bool {
    MirrorDockSurface.live(picture: picture, opening: opening, locked: locked, sceneActive: sceneActive, covered: covered)
}
check(live(), "a live Mirror picture shows the Dock")
check(!live(picture: false), "the Mac's capture ended (Mirroring has stopped): no Dock")
check(!live(opening: true), "the display still opening: no Dock")
check(!live(locked: true), "the lock screen: no Dock")
check(!live(sceneActive: false), "a scene that is not active: no Dock")
check(!live(covered: true), "a sheet over the picture: no Dock")
check(!MirrorDockSurface.offered(live: live(picture: false), items: bare, shortcutsEnabled: idle.map(\.enabled)),
      "capture ended: Display offers no Dock, though Settings could act")
check(!MirrorDockSurface.offered(live: false, items: olderTwo, shortcutsEnabled: idle.map(\.enabled)),
      "capture ended: no Dock with tiles either")
check(MirrorDockSurface.offered(live: live(), items: bare, shortcutsEnabled: idle.map(\.enabled)),
      "a live session with shortcuts only keeps its Dock")
check(MirrorDockSurface.offered(live: live(), items: olderTwo, shortcutsEnabled: []), "a live session with tiles has its Dock")
check(!MirrorDockSurface.offered(live: live(), items: bare, shortcutsEnabled: [false, false, false]),
      "live, but nothing can act: no Dock")
// An older Mac's view-only Mirror offer has no display metadata: no tiles, a live picture, the shortcuts.
let olderOffer = DockModel.mirror(nil, canPickDisplay: true, canSwitchDesktop: true)
check(MirrorDockSurface.offered(live: live(), items: olderOffer, shortcutsEnabled: idle.map(\.enabled)),
      "an older Mac's picture with no display metadata: the Dock is offered for its shortcuts")

// A Space changed on the Mac while the Dock is open: the same tiles, the mark moved.
let before = DockModel.mirror(mirror(spaces: spaces(4, current: 1)), canPickDisplay: true, canSwitchDesktop: true)
let after = DockModel.mirror(mirror(spaces: spaces(4, current: 3, revision: later)), canPickDisplay: true, canSwitchDesktop: true)
check(before.tiles.map(\.id) == after.tiles.map(\.id), "a Space change keeps the tiles")
check(before.current?.label == "1" && after.current?.label == "3", "a Space change moves the mark")

// MARK: Windows mode

func window(_ id: UInt32, _ title: String) -> WindowInfo {
    WindowInfo(id: id, title: title, appName: "Notes", bundleID: "com.apple.Notes", width: 800, height: 600)
}

let many = [window(9, "Groceries"), window(3, "A very long window title that keeps going"), window(5, "  ")]
let windows = DockModel.windows(many, active: .window(5), shared: true, canSwitch: true, canPick: true)
check(windows.leading.map(\.action) == [.window(3), .window(5), .window(9)], "windows: one tile each, in the tabs' order")
check(windows.leading.map(\.current) == [false, true, false], "windows: the shown window is marked")
check(windows.leading.map(\.enabled) == [true, false, true], "windows: the others can be picked")
check(windows.leading.allSatisfy { $0.bundleID == "com.apple.Notes" }, "windows: each shows the app's icon")
check(windows.leading[0].label.count == DockModel.shortTitle && windows.leading[0].label.hasSuffix("…"),
      "windows: a long title is shortened")
check(windows.leading[0].accessibilityLabel == "Notes, A very long window title that keeps going",
      "windows: VoiceOver reads the app and the whole title")
check(windows.leading[1].label == "Untitled Window", "windows: a blank title reads Untitled Window")
check(windows.trailing.map(\.action) == [.otherApps] && windows.trailing.first?.enabled == true, "windows: the picker tile comes last")
check(windows.divided, "windows: a divider before the picker tile")
check(windows.current?.action == .window(5), "windows: the current tile is the shown window")

let one = DockModel.windows([window(4, "Only")], active: .window(4), shared: true, canSwitch: true, canPick: true)
check(one.leading.count == 1 && one.leading[0].current && !one.leading[0].enabled, "one window: its tile, marked")
check(one.trailing.count == 1, "one window: the picker tile still offers other apps")

let older = DockModel.windows(many, active: .window(3), shared: true, canSwitch: false, canPick: true)
check(older.leading.count == 3 && older.leading.allSatisfy { !$0.enabled }, "an older Mac: windows listed, none can be picked")
check(older.trailing.first?.enabled == true, "an older Mac: the picker still opens")
let noPicker = DockModel.windows(many, active: .window(3), shared: true, canSwitch: true, canPick: false)
check(noPicker.trailing.first?.enabled == false, "no picker offered: its tile is inert")

let closed = DockModel.windows([window(9, "Groceries")], active: .window(5), shared: true, canSwitch: true, canPick: true)
check(closed == .none, "the shown window closed: no Dock until the next list")
check(DockModel.windows(many, active: .window(5), shared: false, canSwitch: true, canPick: true) == .none,
      "not a scoped share: no Dock")
check(DockModel.windows(many, active: .desktop, shared: true, canSwitch: true, canPick: true) == .none,
      "the desktop shown: no windows Dock")
check(DockModel.short("Short") == "Short", "a short title stays")

// MARK: When the Dock and its handle show

var dock = DockPresence()
check(!dock.shown, "hidden at first")
check(!dock.handleVisible(at: 0, assistive: false), "the handle waits for a touch")
dock.touchedScreen(at: 0)
check(dock.handleVisible(at: 3.9, assistive: false), "a touch shows the handle")
check(!dock.handleVisible(at: 4.1, assistive: false), "the handle fades 4 s after the last touch")
check(dock.handleVisible(at: 100, assistive: true), "with VoiceOver the handle never fades")
check(!dock.wantsScreenTouch(at: 0.5), "a touch within a second of the last is not recorded again")
check(dock.wantsScreenTouch(at: 1.5), "a later touch is recorded")
dock.touchedScreen(at: 1.5)
check(dock.handleVisible(at: 5, assistive: false), "a later touch keeps the handle")

dock.reveal(at: 10)
check(dock.shown && !dock.handleVisible(at: 10, assistive: true), "revealed: the Dock replaces the handle")
check(dock.nextChange(after: 10) == 13, "it is due to hide 3 s later")
dock.tick(at: 12.9)
check(dock.shown, "still shown before 3 s")
check(!dock.wantsDockTouch(at: 10.1), "a scroll right after the last touch is not recorded again")
check(dock.wantsDockTouch(at: 10.3), "a later touch on the Dock is recorded")
dock.touchedDock(at: 12)
dock.tick(at: 14.9)
check(dock.shown, "a touch on it restarts the 3 s")
dock.tick(at: 15)
check(!dock.shown, "hidden 3 s after the last touch on it")
check(dock.handleVisible(at: 18.9, assistive: false) && !dock.handleVisible(at: 19.1, assistive: false),
      "hidden: the handle shows, then fades")

dock.reveal(at: 20)
dock.picked(at: 21)
check(!dock.shown, "a pick hides it at once")
dock.reveal(at: 30)
dock.tappedOutside(at: 30.5)
check(!dock.shown, "a tap outside hides it")
dock.toggle(at: 40)
check(dock.shown, "the desktop control shows it")
dock.toggle(at: 41)
check(!dock.shown, "and hides it again")
dock.touchedDock(at: 42)
check(!dock.shown && dock.hideAt == nil, "a touch on a hidden Dock does nothing")
check(!dock.wantsDockTouch(at: 42), "a hidden Dock records no touch")
dock.reveal(at: 50)
dock.emptied(at: 51)
check(!dock.shown, "nothing left to show hides it")
var still = DockPresence()
still.reveal(at: 60)
let opened = still
still.tick(at: 61)
check(still == opened, "rotating or folding with the Dock open changes nothing")

// The handle shows at 0 s, the toolbar's desktop control opens the Dock at 2 s, and nothing else happens:
// the next wake is the Dock's own deadline, so a timer that wakes only when it is due hides it at 5 s.
var quiet = DockPresence()
quiet.touchedScreen(at: 0)
quiet.toggle(at: 2)
check(quiet.shown, "the toolbar opens the Dock at 2 s")
check(quiet.nextChange(after: 2) == 5, "the next wake is the Dock's 3 s, not the handle it covers")
quiet.tick(at: 4.999)
check(quiet.shown, "still shown just before 5 s")
quiet.tick(at: 5)
check(!quiet.shown, "hidden at 5 s with no other event")
check(quiet.nextChange(after: 5) == 9, "then the handle's fade is the next wake")
check(quiet.nextChange(after: 9) == nil, "then nothing more")
var touchedOpen = DockPresence()
touchedOpen.touchedScreen(at: 0)
touchedOpen.reveal(at: 2)
touchedOpen.touchedDock(at: 4)
check(touchedOpen.nextChange(after: 4) == 7, "a touch on the Dock moves the wake with its 3 s")

// Only a finger's scroll restarts the Dock's 3 s. The Dock scrolls by itself to its current tile when it
// opens or the Mac changes the current desktop: where the system reports the finger (iOS 18 and later) that
// decides; where it cannot (iOS 17), a scroll soon after the Dock's own is that one.
check(DockScrollTouch.counts(finger: true, revealedAt: 10, now: 10.1), "a finger's scroll counts, even right after the Dock's own")
check(!DockScrollTouch.counts(finger: false, revealedAt: 10, now: 11.8), "the Dock's own scroll with no finger is no touch")
check(!DockScrollTouch.counts(finger: false, revealedAt: nil, now: 20), "no finger: no touch, whatever the time")
check(!DockScrollTouch.counts(finger: nil, revealedAt: 10, now: 10.1), "unreported: the Dock's own scroll just now is no touch")
check(DockScrollTouch.counts(finger: nil, revealedAt: 10, now: 10.6), "unreported: a later scroll is a finger's")
check(DockScrollTouch.counts(finger: nil, revealedAt: nil, now: 0), "unreported, no scroll of its own yet: a finger's")
// The Mac changes the current desktop at 1.8 s after opening: the Dock still hides 3 s after the last touch.
var hostScroll = DockPresence()
hostScroll.reveal(at: 0)
if DockScrollTouch.counts(finger: false, revealedAt: 1.8, now: 1.85), hostScroll.wantsDockTouch(at: 1.85) {
    hostScroll.touchedDock(at: 1.85)
}
hostScroll.tick(at: 3)
check(!hostScroll.shown, "a Space changed on the Mac while the Dock is open: it still hides 3 s after the last touch")

// MARK: The handle's gestures

check(DockHandle.reveals(dx: 0, dy: 0), "a tap on the handle")
check(DockHandle.reveals(dx: 4, dy: -6), "a tap that moves a little")
check(DockHandle.reveals(dx: 3, dy: -40), "an upward swipe")
check(DockHandle.reveals(dx: 20, dy: -30), "a slanted upward swipe")
check(!DockHandle.reveals(dx: 40, dy: -20), "a mostly sideways swipe")
check(!DockHandle.reveals(dx: 0, dy: 40), "a downward swipe")

print("mirror-dock: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
