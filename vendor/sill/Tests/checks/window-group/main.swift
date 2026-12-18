// WindowGroup (Sources/SillHost/WindowGroup.swift): what belongs to one shared window (issue #340).
//
//   swiftc -O Sources/SillHost/WindowGroup.swift Tests/checks/window-group/main.swift \
//       -o .build/checks/window-group/check && .build/checks/window-group/check
import Foundation

var failures = 0
var cases = 0
func check(_ ok: Bool, _ what: String) {
    cases += 1
    print((ok ? "ok   " : "FAIL ") + what)
    if !ok { failures += 1 }
}

typealias G = WindowGroup
let sharedFrame = CGRect(x: 100, y: 100, width: 800, height: 600)
let display = CGRect(x: 0, y: 0, width: 1440, height: 900)

func row(_ id: UInt32, pid: Int32 = 700, layer: Int = 0, _ frame: CGRect, alpha: Double = 1,
         bundle: String? = "test.app", onScreen: Bool = true) -> G.Row {
    G.Row(id: id, pid: pid, layer: layer, bounds: frame, alpha: alpha, bundleID: bundle, onScreen: onScreen)
}

func ax(_ id: UInt32?, role: String? = "AXWindow", subrole: String? = nil, parent: UInt32? = nil,
        key: Bool = false, modal: Bool = false, frame: CGRect? = nil, pid: Int32 = 700) -> G.AXWindow {
    G.AXWindow(id: id, pid: pid, role: role, subrole: subrole, modal: modal, parentID: parent,
               parentRole: parent == nil ? nil : "AXWindow", key: key, frame: frame)
}

func snapshot(above: [G.Row] = [], axWindows: [G.AXWindow] = [ax(10)], focused: G.AXWindow? = ax(10, key: true),
              appActive: Bool = true, wasSharedKey: Bool = true, latched: UInt32? = nil,
              panelPIDs: Set<Int32> = [], shared: G.Row = row(10, sharedFrame),
              displayBounds: CGRect? = display, sharedAX: G.AXWindow = ax(10, key: true),
              ownPID: Int32 = ProcessInfo.processInfo.processIdentifier) -> G.Snapshot {
    G.Snapshot(shared: shared, sharedAX: sharedAX, above: above, axWindows: axWindows, focusedAX: focused,
               appActive: appActive, wasSharedKey: wasSharedKey, latchedModal: latched,
               panelServicePIDs: panelPIDs, displayBounds: displayBounds, ownPID: ownPID)
}

// MARK: W alone

let alone = G.resolve(snapshot())
check(alone.members.isEmpty, "W alone has no companions")
check(alone.canvas == G.rounded(sharedFrame), "W alone shows W, rounded to the 16-point grid")
check(alone.latchedModal == nil && alone.focusedID == 10, "W alone keeps no latch and W is focused")

// MARK: Sheets

let sheetAX = ax(20, role: "AXSheet", parent: 10, frame: CGRect(x: 120, y: 300, width: 500, height: 200))
let sheet = G.resolve(snapshot(above: [row(20, CGRect(x: 120, y: 300, width: 500, height: 200))],
                               axWindows: [ax(10), sheetAX], focused: sheetAX))
check(sheet.members == [G.Member(id: 20, kind: .sheet, frame: sheetAX.frame!)], "a sheet whose parent is W joins")
check(sheet.focusedID == 20, "the sheet is the focused member")

let otherSheet = G.resolve(snapshot(above: [row(20, CGRect(x: 120, y: 300, width: 500, height: 200))],
                                    axWindows: [ax(10), ax(20, role: "AXSheet", parent: 99, frame: sheetAX.frame)],
                                    focused: ax(10, key: true)))
check(otherSheet.members.isEmpty, "a sheet of another window does not join")
let foreignSheet = G.resolve(snapshot(above: [row(20, pid: 701, CGRect(x: 120, y: 300, width: 500, height: 200))],
                                      axWindows: [ax(10), ax(20, role: "AXSheet", parent: 10, frame: sheetAX.frame, pid: 701)]))
check(foreignSheet.members.isEmpty, "a sheet in another process does not join")

// MARK: Pop-ups

let menuFrame = CGRect(x: 200, y: 200, width: 180, height: 90)
let shadowed = CGRect(x: 196, y: 194, width: 190, height: 104)
let menuAX = ax(21, role: "AXMenu", frame: menuFrame)
let menu = G.resolve(snapshot(above: [row(21, layer: 101, shadowed)], axWindows: [ax(10), menuAX]))
check(menu.members == [G.Member(id: 21, kind: .popup, frame: menuFrame)], "a pop-up menu joins, tightened inside its shadow")
check(G.resolve(snapshot(above: [row(21, layer: 100, shadowed)], axWindows: [ax(10), menuAX])).members.isEmpty,
      "a row below the pop-up menu level does not join")
check(G.resolve(snapshot(above: [row(21, layer: 101, shadowed, alpha: 0)], axWindows: [ax(10), menuAX])).members.isEmpty,
      "an invisible menu does not join")
check(G.resolve(snapshot(above: [row(21, pid: 701, layer: 101, shadowed)], axWindows: [ax(10), ax(21, role: "AXMenu", frame: menuFrame, pid: 701)])).members.isEmpty,
      "a menu of another process does not join")
check(G.resolve(snapshot(above: [row(21, layer: 24, sharedFrame)], axWindows: [ax(10)])).members.isEmpty,
      "the menu bar never joins")

let edgeMenu = CGRect(x: 1500, y: 120, width: 120, height: 80)
let hanging = G.resolve(snapshot(above: [row(22, layer: 101, edgeMenu)],
                                 axWindows: [ax(10), ax(22, role: "AXMenu", parent: 10, frame: edgeMenu)]))
check(hanging.members.map(\.id) == [22], "a menu that crosses the window joins when W is its AX ancestor")
check(G.resolve(snapshot(above: [row(22, layer: 101, edgeMenu)], axWindows: [ax(10)])).members.isEmpty,
      "a menu that crosses the window without AX evidence does not join")

check(G.resolve(snapshot(above: [row(30, layer: 101, sharedFrame, bundle: "com.apple.dock")])).members.isEmpty,
      "the Dock never joins")
check(G.resolve(snapshot(above: [row(31, pid: ProcessInfo.processInfo.processIdentifier, layer: 101, sharedFrame)],
                         axWindows: [ax(10, pid: ProcessInfo.processInfo.processIdentifier)],
                         focused: ax(10, key: true, pid: ProcessInfo.processInfo.processIdentifier),
                         shared: row(10, pid: ProcessInfo.processInfo.processIdentifier, sharedFrame),
                         sharedAX: ax(10, pid: ProcessInfo.processInfo.processIdentifier))).members.isEmpty,
      "AppShare's own windows never join")

// MARK: Modals and the latch

let dialogFrame = CGRect(x: 300, y: 350, width: 400, height: 160)
let dialog = ax(40, role: "AXDialog", parent: 10, key: true, modal: true, frame: dialogFrame)
let opened = G.resolve(snapshot(above: [row(40, dialogFrame)], axWindows: [ax(10), dialog],
                                focused: dialog, wasSharedKey: true))
check(opened.members == [G.Member(id: 40, kind: .modal, frame: dialogFrame)], "a modal that became key from W joins")
check(opened.latchedModal == 40, "and it is latched")
check(G.resolve(snapshot(above: [row(40, dialogFrame)], axWindows: [ax(10), dialog],
                         focused: dialog, wasSharedKey: false)).members.isEmpty,
      "a modal that did not become key from W does not join")

let elsewhere = ax(41, role: "AXWindow", key: true, frame: CGRect(x: 20, y: 20, width: 300, height: 300))
let kept = G.resolve(snapshot(above: [row(40, dialogFrame)], axWindows: [ax(10), ax(40, role: "AXDialog", modal: true)],
                              focused: elsewhere, latched: 40))
check(kept.members.map(\.id) == [40] && kept.latchedModal == 40, "a latched modal stays while focus is elsewhere")
let back = G.resolve(snapshot(above: [row(40, dialogFrame)], axWindows: [ax(10), ax(40, role: "AXDialog", modal: true)],
                              focused: ax(10, key: true), latched: 40))
check(back.members.isEmpty && back.latchedModal == nil, "focus back on W clears the latch")
let closed = G.resolve(snapshot(above: [], axWindows: [ax(10)], focused: ax(10, key: true), latched: 40))
check(closed.members.isEmpty && closed.latchedModal == nil, "a closed modal clears the latch")

// MARK: The panel service

let panelFrame = CGRect(x: 260, y: 260, width: 520, height: 400)
let saveSheet = ax(50, role: "AXSheet", parent: 10, key: true, frame: panelFrame)
let serviceRow = row(60, pid: 900, layer: 8, panelFrame, bundle: "com.apple.appkit.xpc.openAndSavePanelService")
check(G.resolve(snapshot(above: [serviceRow], axWindows: [ax(10), saveSheet], focused: saveSheet,
                         panelPIDs: [900])).members.contains { $0.id == 60 && $0.kind == .sheet },
      "a panel service window joins when AX shows W's focused sheet at its frame")
check(G.resolve(snapshot(above: [serviceRow], axWindows: [ax(10), saveSheet], focused: saveSheet,
                         panelPIDs: [900])).members.first?.kind == .sheet, "it keeps the sheet's kind")
check(G.resolve(snapshot(above: [serviceRow], axWindows: [ax(10), ax(50, role: "AXSheet", parent: 10, key: true,
                                                                  frame: panelFrame.offsetBy(dx: 40, dy: 0))],
                         focused: ax(50, role: "AXSheet", parent: 10, key: true, frame: panelFrame.offsetBy(dx: 40, dy: 0)),
                         panelPIDs: [900])).members.contains { $0.id == 60 } == false,
      "a panel service window at another frame does not join")
check(G.resolve(snapshot(above: [serviceRow], axWindows: [ax(10)], focused: ax(10, key: true),
                         panelPIDs: [900])).members.isEmpty,
      "a panel service window with no focused sheet or modal does not join")
check(G.resolve(snapshot(above: [row(61, pid: 901, layer: 8, panelFrame)],
                         axWindows: [ax(10), saveSheet], focused: saveSheet, panelPIDs: [900])).members.contains { $0.id == 61 } == false,
      "no other process's window joins")

// MARK: Inactive app, canvas

check(G.resolve(snapshot(above: [row(21, layer: 101, shadowed)], axWindows: [ax(10), menuAX],
                         appActive: false)).members.isEmpty, "an inactive app's group is W alone")

let atEdge = G.resolve(snapshot(above: [row(21, layer: 101, CGRect(x: 1200, y: 700, width: 400, height: 300))],
                               axWindows: [ax(10)]))
check(atEdge.canvas.maxX <= display.maxX && atEdge.canvas.maxY <= display.maxY,
      "the canvas is clamped to W's display")
check(atEdge.canvas.width.truncatingRemainder(dividingBy: 16) == 0
      && atEdge.canvas.minX.truncatingRemainder(dividingBy: 16) == 0, "the canvas is rounded to 16 points")
let second = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
check(G.display(holding: sharedFrame, displays: [display, second]) == display,
      "the display holding most of W is chosen")
check(G.display(holding: CGRect(x: 1500, y: 100, width: 400, height: 300), displays: [display, second]) == second,
      "a window mostly on the second display follows it")

// MARK: Hysteresis

var hold = G.CanvasHold(shared: sharedFrame)
let grown = hold.update(shared: sharedFrame,
                        members: [G.Member(id: 21, kind: .popup, frame: CGRect(x: 850, y: 150, width: 120, height: 100))],
                        display: display, now: 10)
check(grown.width > sharedFrame.width, "the canvas grows at once")
check(hold.shrinksAt == nil, "no shrink is pending while a companion is open")
_ = hold.update(shared: sharedFrame, members: [], display: display, now: 10.2)
check(hold.canvas == grown, "it holds after the last companion closes")
_ = hold.update(shared: sharedFrame, members: [], display: display, now: 11.3)
check(hold.canvas == sharedFrame, "it shrinks back to W one second later")
var again = G.CanvasHold(shared: sharedFrame)
_ = again.update(shared: sharedFrame, members: [G.Member(id: 21, kind: .popup, frame: grown)], display: display, now: 0)
_ = again.update(shared: sharedFrame, members: [], display: display, now: 0.9)
_ = again.update(shared: sharedFrame, members: [G.Member(id: 21, kind: .popup, frame: grown)], display: display, now: 0.95)
_ = again.update(shared: sharedFrame, members: [], display: display, now: 1.5)
check(again.canvas != sharedFrame, "a menu that opens again restarts the hold")

// MARK: Input and focus

let members: Set<UInt32> = [20, 40]
check(G.acceptsHit(window: 10, shared: 10, members: members, role: "AXButton", ownerMatches: true),
      "a hit in W belongs")
check(G.acceptsHit(window: 20, shared: 10, members: members, role: "AXButton", ownerMatches: true),
      "a hit in a sheet belongs")
check(G.acceptsHit(window: 99, shared: 10, members: members, role: "AXMenu", ownerMatches: true),
      "a menu owned by W's process belongs even as its own window")
check(G.acceptsHit(window: 99, shared: 10, members: members, role: "AXMenuItem", ownerMatches: true),
      "a menu item owned by W's process belongs")
check(!G.acceptsHit(window: 99, shared: 10, members: members, role: "AXMenu", ownerMatches: false),
      "another process's menu does not")
check(!G.acceptsHit(window: 99, shared: 10, members: members, role: "AXButton", ownerMatches: true),
      "a foreign button does not")
check(G.deliversKeys(focused: 10, shared: 10, members: [G.Member(id: 20, kind: .sheet, frame: .zero)]),
      "keys go to W")
check(G.deliversKeys(focused: 20, shared: 10, members: [G.Member(id: 20, kind: .sheet, frame: .zero)]),
      "keys go to a sheet")
check(!G.deliversKeys(focused: 21, shared: 10, members: [G.Member(id: 21, kind: .popup, frame: .zero)]),
      "keys do not go to a pop-up")
check(G.announcement(for: .popup) == nil && G.announcement(for: .modal) != nil,
      "a modal is announced and a menu is not")

// MARK: Random windows against the canvas rule

var seed: UInt64 = 0x5eed
func next() -> UInt64 { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return seed >> 33 }
for _ in 0..<2000 {
    let w = CGRect(x: CGFloat(next() % 1200), y: CGFloat(next() % 700),
                   width: CGFloat(50 + next() % 500), height: CGFloat(50 + next() % 400))
    let m = G.Member(id: 1, kind: .popup,
                     frame: CGRect(x: CGFloat(next() % 1600), y: CGFloat(next() % 1000),
                                   width: CGFloat(20 + next() % 300), height: CGFloat(20 + next() % 200)))
    let c = G.canvas(shared: w, members: [m], display: display)
    let inside = display.contains(c)
    let holds = c.contains(w) || !display.contains(w)
    if !(inside && holds) { check(false, "random canvas \(c) for W \(w) and menu \(m.frame)"); break }
}

print(failures == 0 ? "all \(cases) cases passed" : "\(failures) of \(cases) cases failed")
exit(failures == 0 ? 0 : 1)
