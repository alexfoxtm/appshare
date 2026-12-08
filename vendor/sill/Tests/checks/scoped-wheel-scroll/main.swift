import AppKit
import CoreGraphics
import Foundation

var failures = 0
func expect(_ condition: Bool, _ message: String) {
    if condition { return }
    failures += 1
    print("FAIL \(message)")
}

func isIdle(_ session: ScopedWheelSession) -> Bool {
    if case .idle = session.state { return true }
    return false
}

let frame = CGRect(x: 0, y: 31, width: 2560, height: 1314)
let anchor = CGPoint(x: 1280, y: 688)
let home = CGPoint(x: 120, y: 240)
let windowID: UInt32 = 7
let display = CGRect(x: 0, y: 0, width: 2560, height: 1440)
let displays = [display]
let dock = ScopedWheelScroll.ListedWindow(id: 1, layer: 20, alpha: 1,
                                          bounds: display, onScreen: true, owner: "Dock")
let menuBar = ScopedWheelScroll.ListedWindow(id: 2, layer: 24, alpha: 1,
                                             bounds: CGRect(x: 0, y: 0, width: 2560, height: 30),
                                             onScreen: true, owner: "Window Server")
let shared = ScopedWheelScroll.ListedWindow(id: windowID, layer: 0, alpha: 1, bounds: frame,
                                            onScreen: true, owner: "Chrome")

expect(!ScopedWheelScroll.isPopupMenu(dock), "the Dock's full-screen layer-20 window is not a menu")
expect(!ScopedWheelScroll.isPopupMenu(menuBar), "the menu bar is not a menu")
expect(!ScopedWheelScroll.popupMenuOpen([dock, menuBar, shared]), "chrome alone is not an open menu")
let popup = ScopedWheelScroll.ListedWindow(id: 3, layer: 101, alpha: 1,
                                           bounds: CGRect(x: 2188, y: 43, width: 360, height: 124),
                                           onScreen: true, owner: "TwinDesk Fork")
expect(ScopedWheelScroll.isPopupMenu(popup) && ScopedWheelScroll.popupMenuOpen([dock, menuBar, popup, shared]),
       "a layer-101 window is a menu even beside the Dock")
expect(!ScopedWheelScroll.covers(anchor: anchor, windows: [dock, menuBar, shared], sharedID: windowID, displays: displays),
       "the Dock's display-sized window and the menu bar do not cover the content anchor")
expect(ScopedWheelScroll.covers(anchor: anchor, windows: [dock, menuBar, shared], sharedID: windowID),
       "without a display the Dock background fails closed")
let dockPatch = ScopedWheelScroll.ListedWindow(id: 13, layer: 20, alpha: 1,
                                               bounds: CGRect(x: anchor.x - 50, y: anchor.y - 50, width: 100, height: 100),
                                               onScreen: true, owner: "Dock")
expect(ScopedWheelScroll.covers(anchor: anchor, windows: [dockPatch, shared], sharedID: windowID, displays: displays),
       "a Dock-owned 100×100 layer-20 window over the anchor covers")
let snugDock = ScopedWheelScroll.ListedWindow(id: 14, layer: 20, alpha: 1,
                                              bounds: display.insetBy(dx: 1, dy: 1),
                                              onScreen: true, owner: "Dock")
expect(!ScopedWheelScroll.covers(anchor: anchor, windows: [snugDock, shared], sharedID: windowID, displays: displays),
       "a Dock window within 1 pt of the display is still the background")
let shyDock = ScopedWheelScroll.ListedWindow(id: 15, layer: 20, alpha: 1,
                                             bounds: display.insetBy(dx: 2, dy: 2),
                                             onScreen: true, owner: "Dock")
expect(ScopedWheelScroll.covers(anchor: anchor, windows: [shyDock, shared], sharedID: windowID, displays: displays),
       "a Dock window 2 pt inside the display covers")
let panel = ScopedWheelScroll.ListedWindow(id: 4, layer: 3, alpha: 1,
                                           bounds: CGRect(x: 1200, y: 600, width: 200, height: 200),
                                           onScreen: true, owner: "App")
expect(ScopedWheelScroll.covers(anchor: anchor, windows: [panel, dock, shared], sharedID: windowID, displays: displays),
       "a floating panel over the anchor covers it")
let exactCurtain = DarkenFacts.RaisedCurtain(windowID: 42, pid: 7)
let curtainWindow = ScopedWheelScroll.ListedWindow(id: 42, layer: 1501, alpha: 1, bounds: display,
                                                   onScreen: true, owner: "AppShare", pid: 7)
let settingsWindow = ScopedWheelScroll.ListedWindow(id: 43, layer: 0, alpha: 1,
                                                    bounds: CGRect(x: 1200, y: 600, width: 200, height: 200),
                                                    onScreen: true, owner: "AppShare", pid: 7)
let permissionWindow = ScopedWheelScroll.ListedWindow(id: 42, layer: 0, alpha: 1, bounds: display,
                                                      onScreen: true, owner: "UserNotificationCenter", pid: 8)
expect(!ScopedWheelScroll.covers(anchor: anchor, windows: [curtainWindow, shared], sharedID: windowID,
                                 displays: displays, curtains: [exactCurtain]),
       "the exact raised curtain does not cover the anchor")
expect(ScopedWheelScroll.covers(anchor: anchor, windows: [curtainWindow, settingsWindow, shared], sharedID: windowID,
                                displays: displays, curtains: [exactCurtain]),
       "a Settings window under the curtain still covers the anchor")
expect(ScopedWheelScroll.covers(anchor: anchor, windows: [permissionWindow, shared], sharedID: windowID,
                                displays: displays, curtains: [exactCurtain]),
       "a permission window with the curtain's id and another pid still covers the anchor")
let clear = ScopedWheelScroll.ListedWindow(id: 5, layer: 3, alpha: 0,
                                           bounds: display, onScreen: true, owner: "FluidVoice")
expect(!ScopedWheelScroll.covers(anchor: anchor, windows: [clear, dock, shared], sharedID: windowID, displays: displays),
       "a transparent panel does not cover the anchor")
expect(!ScopedWheelScroll.covers(anchor: anchor, windows: [menuBar, shared], sharedID: windowID, displays: displays),
       "the menu-bar strip does not cover an anchor below it")
let stripPoint = CGPoint(x: 200, y: 10)
expect(ScopedWheelScroll.covers(anchor: stripPoint, windows: [menuBar, shared], sharedID: windowID, displays: displays),
       "a point inside the menu-bar strip is covered")
let statusStrip = ScopedWheelScroll.ListedWindow(id: 6, layer: 25, alpha: 1,
                                                 bounds: CGRect(x: 2200, y: 0, width: 360, height: 24),
                                                 onScreen: true, owner: "SystemUIServer")
expect(ScopedWheelScroll.covers(anchor: CGPoint(x: 2300, y: 8), windows: [statusStrip, shared], sharedID: windowID,
                                displays: displays),
       "a status item covers a point in its own bounds")
let tallServer = ScopedWheelScroll.ListedWindow(id: 8, layer: 25, alpha: 1,
                                                bounds: display, onScreen: true, owner: "Window Server")
expect(ScopedWheelScroll.covers(anchor: anchor, windows: [tallServer, shared], sharedID: windowID, displays: displays),
       "a full-screen Window Server window over the anchor covers it")
let thirdParty = ScopedWheelScroll.ListedWindow(id: 9, layer: 25, alpha: 1,
                                                bounds: CGRect(x: 1100, y: 600, width: 400, height: 200),
                                                onScreen: true, owner: "Bartender")
expect(ScopedWheelScroll.covers(anchor: anchor, windows: [thirdParty, dock, menuBar, shared], sharedID: windowID,
                                displays: displays),
       "a layer-25 third-party panel over the anchor covers it")
let ghostMenu = ScopedWheelScroll.ListedWindow(id: 11, layer: 101, alpha: 0,
                                               bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                                               onScreen: true, owner: "X")
expect(ScopedWheelScroll.isPopupMenu(ghostMenu), "a layer-101 window is a menu with no alpha or size filter")
let offMenu = ScopedWheelScroll.ListedWindow(id: 12, layer: 101, alpha: 1,
                                             bounds: CGRect(x: 0, y: 0, width: 400, height: 200),
                                             onScreen: false, owner: "X")
expect(!ScopedWheelScroll.isPopupMenu(offMenu), "an off-screen layer-101 window is not an open menu")

expect(!ScopedWheelScroll.wheelWanted(dx: 0, dy: 1), "a vertical-only delta does not wheel")
expect(!ScopedWheelScroll.wheelWanted(dx: 1, dy: 1), "an equal diagonal does not wheel")
expect(!ScopedWheelScroll.wheelWanted(dx: 1, dy: 2), "a diagonal dominated by vertical does not wheel")
expect(ScopedWheelScroll.wheelWanted(dx: 2, dy: 1), "a horizontal-dominant delta with no bar does wheel")
expect(ScopedWheelScroll.wheelWanted(dx: -2, dy: 1), "a leftward dominant delta wheels")
expect(!ScopedWheelScroll.wheelWanted(dx: 2, dy: 1, search: .unresolved), "an unfinished search does not wheel")
expect(!ScopedWheelScroll.wheelWanted(dx: 2, dy: 1, search: .present), "a horizontal Accessibility target does not wheel")
expect(!ScopedWheelScroll.wheelWanted(dx: 2, dy: 1, search: .indeterminate), "an indeterminate horizontal read does not wheel")
expect(!ScopedWheelScroll.wheelWanted(dx: 2, dy: 1, native: true), "a native stroke does not wheel")
expect(ScopedWheelScroll.searchSkip(dx: 2, dy: 0.2, search: .indeterminate, native: false) == "search",
       "an indeterminate horizontal search is a skip")
expect(ScopedWheelScroll.searchSkip(dx: 2, dy: 0.2, search: .unresolved, native: false) == "search",
       "an unresolved horizontal search is a skip")
expect(ScopedWheelScroll.searchSkip(dx: 2, dy: 0.2, search: .absent, native: false) == nil, "a completed empty search is not a skip")
expect(ScopedWheelScroll.searchSkip(dx: 2, dy: 0.2, search: .present, native: false) == nil, "a found bar is not a skip")
expect(ScopedWheelScroll.searchSkip(dx: 0.2, dy: 2, search: .indeterminate, native: false) == nil,
       "a vertical-dominant packet does not skip the search")
expect(ScopedWheelScroll.searchSkip(dx: 2, dy: 0.2, search: .indeterminate, native: true) == nil,
       "a native stroke does not log a search skip")

var search = ScopedWheelSearch()
search.begin()
expect(search.result == .unresolved && !search.shouldRetry, "a path that failed without a timeout is not retried")
search.timedOut()
expect(search.result == .unresolved && search.shouldRetry, "a search that ran out of time is retried")
search.finishWalk(ScopedWheelSearch.WalkOutcome<String>(), hasTime: true)
expect(search.result == .absent && !search.shouldRetry, "a completed search with no horizontal target may wheel")
search.found()
expect(search.result == .present && !search.shouldRetry, "a found horizontal target is not retried")

var failedBar = ScopedWheelSearch()
failedBar.noteHorizontal(bar: .failed, actions: .missing, budgetLeft: true)
expect(failedBar.result == .indeterminate && !failedBar.shouldRetry, "a failed bar read with budget left is indeterminate")
expect(!ScopedWheelScroll.wheelWanted(dx: 3, dy: 0.2, search: failedBar.result), "a failed bar read does not wheel")
var failedNames = ScopedWheelSearch()
failedNames.noteHorizontal(bar: .missing, actions: .failed, budgetLeft: false)
expect(failedNames.result == .indeterminate && !failedNames.shouldRetry,
       "an action-name timeout is indeterminate even when the budget is spent")
var spent = ScopedWheelSearch()
spent.noteHorizontal(bar: .missing, actions: .missing, budgetLeft: false)
expect(spent.result == .unresolved && spent.shouldRetry, "a spent budget with no failed read stays unresolved")
var empty = ScopedWheelSearch()
empty.noteHorizontal(bar: .missing, actions: .missing, budgetLeft: true)
expect(empty.result == .absent && ScopedWheelScroll.wheelWanted(dx: 3, dy: 0.2, search: empty.result),
       "only a finished search of successful reads is absent")

var drifting = ScopedWheelSearch()
drifting.timedOut()
var verticalMoves = 0
var horizontalRetries = 0
for _ in 0..<12 {
    let dx = 0.02
    let dy = 0.35
    if drifting.takeRetry(dx: dx, dy: dy) {
        horizontalRetries += 1
        drifting.timedOut()
    } else if dy != 0 {
        verticalMoves += 1
    }
}
expect(verticalMoves == 12 && horizontalRetries == 0 && drifting.shouldRetry,
       "twelve vertical-dominant packets under a search timeout do not retry horizontally")
expect(drifting.takeRetry(dx: 0.4, dy: 0.05), "the one horizontal retry is taken by a horizontal-dominant packet")
expect(!drifting.takeRetry(dx: 0.4, dy: 0.05), "a stroke retries the horizontal search once")
drifting.timedOut()
expect(drifting.result == .unresolved && !drifting.shouldRetry, "a retry that times out stays unresolved")
expect(!ScopedWheelScroll.wheelWanted(dx: 0.4, dy: 0.05, search: drifting.result), "a timed-out retry does not wheel")

var skipLines: [String] = []
var skipSession = ScopedWheelSession()
skipSession.noteSkip("search", now: 10) { skipLines.append($0) }
skipSession.noteSkip("search", now: 11.9) { skipLines.append($0) }
skipSession.noteSkip("probe", now: 11.9) { skipLines.append($0) }
expect(skipLines == [ScopedWheelScroll.skipLine("search"), ScopedWheelScroll.skipLine("probe")],
       "a skip is logged once per reason inside 2 s")
skipSession.noteSkip("search", now: 12) { skipLines.append($0) }
expect(skipLines.count == 3, "the same skip is logged again once 2 s have passed")

expect(ScopedWheelScroll.deadlineDue(restoreAt: .nan, now: 0)
       && ScopedWheelScroll.deadlineDue(restoreAt: .infinity, now: 0),
       "a non-finite restore deadline is already due")
expect(!ScopedWheelScroll.deadlineDue(restoreAt: 100, now: .nan), "a non-finite clock does not make a finite deadline due")
let expectedGestures: [NSEvent.EventType] = [
    .gesture, .magnify, .swipe, .rotate, .beginGesture, .endGesture,
]
expect(ScopedWheelScroll.idleEventTypes.allSatisfy { $0.rawValue < 32 },
       "local idle reads no raw type from 32 up: those report the newest input of any kind, own posts included")
expect(ScopedWheelScroll.idleEventTypes.contains(.mouseMoved)
       && ScopedWheelScroll.idleEventTypes.contains(.keyDown)
       && ScopedWheelScroll.idleEventTypes.contains(.leftMouseDown)
       && ScopedWheelScroll.idleEventTypes.contains(.scrollWheel),
       "local idle watches moves, buttons, keys and scroll wheel")
expect(expectedGestures.allSatisfy { ns in
    guard let cg = CGEventType(rawValue: UInt32(ns.rawValue)) else { return false }
    return ScopedWheelScroll.idleEventTypes.contains(cg)
}, "local idle watches all trackpad gesture event types")
expect(ScopedWheelScroll.localIdle { $0 == .mouseMoved ? 0.2 : 9 } == 0.2, "the newest local event wins")
expect(ScopedWheelScroll.localIdle { $0 == .scrollWheel ? 0.2 : 9 } == 0.2, "a recent local scroll counts as local input")

// P1-1: vertical/horizontal target walk (`ScopedWheelSearch.walkTargets` and `finishWalk`).
do {
    var horizontalReads: [String] = []
    let path = ["innerTable", "middleGroup", "outerScroller", "window"]
    let outcome = ScopedWheelSearch.walkTargets(
        path,
        vertical: true,
        hasTime: { true },
        readVertical: { $0 == "outerScroller" ? "outerVBar" : nil },
        readHorizontal: { node in
            horizontalReads.append(node)
            if node == "innerTable" { return .init(target: "innerHBar", bar: .found, actions: .missing) }
            return .init(target: nil, bar: .missing, actions: .missing)
        }
    )
    expect(outcome.vertical == "outerVBar" && outcome.horizontal == "innerHBar",
           "an inner horizontal bar inside an outer vertical scroller finds both targets")
    expect(horizontalReads == ["innerTable"],
           "finding the inner horizontal bar stops horizontal reads while vertical keeps walking")
    var s = ScopedWheelSearch()
    s.finishWalk(outcome, hasTime: true)
    expect(s.result == .present && !s.shouldRetry, "finding a horizontal bar marks the search present")
}
do {
    var horizontalReads: [String] = []
    let path = ["leaf", "middleGroup", "outerScroller", "window"]
    let outcome = ScopedWheelSearch.walkTargets(
        path,
        vertical: true,
        hasTime: { true },
        readVertical: { $0 == "outerScroller" ? "outerVBar" : nil },
        readHorizontal: { node in
            horizontalReads.append(node)
            if node == "leaf" { return .init(target: nil, bar: .failed, actions: .missing) }
            if node == "outerScroller" { return .init(target: "outerHBar", bar: .found, actions: .missing) }
            return .init(target: nil, bar: .missing, actions: .missing)
        }
    )
    expect(outcome.vertical == "outerVBar" && outcome.horizontal == "outerHBar" && outcome.failedBar && !outcome.failedActions,
           "a failed horizontal bar read at the leaf still finds the outer vertical and horizontal bars")
    expect(horizontalReads == ["leaf", "middleGroup", "outerScroller"],
           "a failed horizontal bar read keeps walking outward, as 7a997e2b did")
    var s = ScopedWheelSearch()
    s.finishWalk(outcome, hasTime: true)
    expect(s.result == .present && !s.shouldRetry, "an outer horizontal bar found after a failed read is present")
}
do {
    var horizontalReads: [String] = []
    let path = ["leaf", "middleGroup", "outerScroller", "window"]
    let outcome = ScopedWheelSearch.walkTargets(
        path,
        vertical: true,
        hasTime: { true },
        readVertical: { $0 == "outerScroller" ? "outerVBar" : nil },
        readHorizontal: { node in
            horizontalReads.append(node)
            if node == "leaf" { return .init(target: nil, bar: .failed, actions: .missing) }
            return .init(target: nil, bar: .missing, actions: .missing)
        }
    )
    expect(outcome.vertical == "outerVBar" && outcome.horizontal == nil && outcome.failedBar && !outcome.failedActions,
           "a failed horizontal bar read at the leaf with no outer horizontal target keeps the failure")
    expect(horizontalReads == ["leaf", "middleGroup", "outerScroller"],
           "a failed horizontal bar read reads every outer area before giving up")
    var s = ScopedWheelSearch()
    s.finishWalk(outcome, hasTime: true)
    expect(s.result == .indeterminate && !s.shouldRetry, "a failed horizontal bar read with nothing outward is indeterminate")
    var sSpent = ScopedWheelSearch()
    sSpent.finishWalk(outcome, hasTime: false)
    expect(sSpent.result == .indeterminate && !sSpent.shouldRetry,
           "a failed horizontal read stays indeterminate even if the budget later runs out")
}
do {
    var horizontalReads: [String] = []
    let path = ["leaf", "middleGroup", "outerScroller", "window"]
    let outcome = ScopedWheelSearch.walkTargets(
        path,
        vertical: true,
        hasTime: { true },
        readVertical: { $0 == "outerScroller" ? "outerVBar" : nil },
        readHorizontal: { node in
            horizontalReads.append(node)
            if node == "leaf" { return .init(target: nil, bar: .missing, actions: .failed) }
            return .init(target: nil, bar: .missing, actions: .missing)
        }
    )
    expect(outcome.vertical == "outerVBar" && outcome.horizontal == nil && outcome.failedActions,
           "a failed horizontal action-names read at the leaf still finds the outer vertical target")
    expect(horizontalReads == ["leaf", "middleGroup", "outerScroller"], "a failed action-names read keeps walking outward")
    var s = ScopedWheelSearch()
    s.finishWalk(outcome, hasTime: true)
    expect(s.result == .indeterminate && !s.shouldRetry, "a failed action-names read is indeterminate")
}
// P3-2: the budget runs out inside a horizontal read (`prepare` fails for lack of time). That is the
// search timing out, not a failed read, so the stroke keeps its one horizontal retry.
for failing in ["bar", "actions"] {
    var reads = 0
    let outcome: ScopedWheelSearch.WalkOutcome<String> = ScopedWheelSearch.walkTargets(
        ["leaf", "middleGroup", "outerScroller", "window"],
        vertical: false,
        hasTime: { reads == 0 },
        readVertical: { _ in nil },
        readHorizontal: { _ in
            reads += 1
            return .init(target: nil, bar: failing == "bar" ? .failed : .missing,
                         actions: failing == "actions" ? .failed : .missing)
        }
    )
    expect(reads == 1 && !outcome.failedBar && !outcome.failedActions,
           "a \(failing) read that fails as the budget runs out is not a failed read")
    var s = ScopedWheelSearch()
    s.finishWalk(outcome, hasTime: false)
    expect(s.result == .unresolved && s.shouldRetry,
           "the budget running out inside a \(failing) read leaves the search unresolved, so the stroke retries")
}
do {
    var reads = 0
    let outcome: ScopedWheelSearch.WalkOutcome<String> = ScopedWheelSearch.walkTargets(
        ["leaf", "middleGroup", "outerScroller", "window"],
        vertical: false,
        hasTime: { reads < 2 },
        readVertical: { _ in nil },
        readHorizontal: { _ in
            reads += 1
            return .init(target: nil, bar: .failed, actions: .missing)
        }
    )
    var s = ScopedWheelSearch()
    s.finishWalk(outcome, hasTime: false)
    expect(outcome.failedBar && s.result == .indeterminate && !s.shouldRetry,
           "a read that failed with budget left stays indeterminate when a later read runs the budget out")
}
do {
    var verticalReads = 0
    var horizontalReads: [String] = []
    let path = ["leaf", "middleGroup", "outerScroller", "window"]
    let outcome = ScopedWheelSearch.walkTargets(
        path,
        vertical: false,
        hasTime: { true },
        readVertical: { _ in
            verticalReads += 1
            return "outerVBar"
        },
        readHorizontal: { node in
            horizontalReads.append(node)
            return .init(target: nil, bar: .missing, actions: .missing)
        }
    )
    expect(verticalReads == 0 && outcome.vertical == nil && outcome.horizontal == nil,
           "the horizontal retry reads no vertical attributes")
    expect(horizontalReads == ["leaf", "middleGroup", "outerScroller"],
           "the horizontal retry walks all candidates except the window")
    var s = ScopedWheelSearch()
    s.finishWalk(outcome, hasTime: true)
    expect(s.result == .absent && !s.shouldRetry, "a completed empty retry marks horizontal absent")
}
do {
    var steps = 0
    let path = ["leaf", "middleGroup", "outerScroller", "window"]
    let outcome: ScopedWheelSearch.WalkOutcome<String> = ScopedWheelSearch.walkTargets(
        path,
        vertical: false,
        hasTime: { steps < 1 },
        readVertical: { _ in nil },
        readHorizontal: { _ in
            steps += 1
            return .init(target: nil, bar: .missing, actions: .missing)
        }
    )
    var s = ScopedWheelSearch()
    s.finishWalk(outcome, hasTime: false)
    expect(s.result == .unresolved && s.shouldRetry, "a walk that runs out of time without failure stays unresolved")
}
expect(ScopedWheelScroll.warpSuppression == 0, "the warp suppression interval is zero")
let posted = ScopedWheelScroll.PostedWheel.horizontal(12)
expect(posted.wheel1 == 0 && posted.wheel2 == 12 && posted.scrollPhase == 0 && posted.momentumPhase == 0
       && posted.continuous == 1 && posted.flagsRaw == 0,
       "a horizontal wheel is phase-less, continuous, and vertical-zero")
expect(ScopedWheelScroll.claims(CGPoint(x: anchor.x + 0.9, y: anchor.y), anchor: anchor, live: frame),
       "a readback 0.9 pt from the anchor is claimed")
expect(!ScopedWheelScroll.claims(CGPoint(x: anchor.x + 1.1, y: anchor.y), anchor: anchor, live: frame),
       "a readback 1.1 pt from the anchor is not claimed")
let tinyLive = CGRect(x: 0, y: 0, width: 10, height: 10)
expect(!ScopedWheelScroll.claims(CGPoint(x: 10.4, y: 5), anchor: CGPoint(x: 10, y: 5), live: tinyLive),
       "a readback within 1 pt but outside the live window is not claimed")
expect(ScopedWheelScroll.wholePoint(CGPoint(x: 1280.8, y: 688.8)) == CGPoint(x: 1280, y: 688)
       && ScopedWheelScroll.wholePoint(CGPoint(x: 1280.25, y: 688.99)) == CGPoint(x: 1280, y: 688)
       && ScopedWheelScroll.wholePoint(CGPoint(x: -10.5, y: 3)) == CGPoint(x: -11, y: 3)
       && ScopedWheelScroll.wholePoint(anchor) == anchor,
       "an anchor is floored to the whole point the warp lands on")
expect(!ScopedWheelScroll.claims(CGPoint(x: 1280, y: 688), anchor: CGPoint(x: 1280.8, y: 688.8), live: frame),
       "the warp's floored readback of an unfloored 0.80, 0.80 anchor is 1.13 pt off and not claimed")

final class Rig {
    var now = 100.0
    var pointer = home
    var buttons = false
    var grant = true
    var live = frame
    var granted = frame
    var displays = [display]
    var windows = [dock, menuBar, shared]
    var idle = 10.0
    /// Local idle for the cursor the session passes (nil: the live cursor). Default: `idle`.
    var idleAt: ((CGPoint?) -> Double)?
    var idleCursors: [CGPoint?] = []
    var secure = false
    var postAccess = true
    var hit = ScopedWheelScroll.Hit.web
    var hitAt: ((CGPoint) -> ScopedWheelScroll.Hit)?
    var gateMilliseconds = 1.0
    var warps: [CGPoint] = []
    var posts: [ScopedWheelScroll.PostedWheel] = []
    var postedAt: [CGPoint] = []
    var probedAt: [CGPoint] = []
    var logs: [String] = []
    var snapshots = 0
    var probes = 0
    var measures = 0
    var hidePointer = false
    var warpFails = false
    /// The window server lands a warp on whole points (floored), as measured on macOS 27 with 2x displays.
    var warpFloors = false
    var warpPressesButton = false
    var warpSlop = CGPoint.zero
    var losePointerAfterWarp = false
    var postFails = false
    var probePressesButton = false
    var probeCovers = false
    var probeCoverWindow = panel
    var probeIdle: Double?
    var probeMovesPointer = false
    var probeSecure = false
    var probeRevokesGrant = false
    var probeRevokesPost = false
    var probeShiftsFrame = false
    var probeOpensMenu = false

    func io() -> ScopedWheelIO {
        let io = ScopedWheelIO()
        io.now = { self.now }
        io.pointer = { self.hidePointer ? nil : self.pointer }
        io.buttonsDown = { self.buttons }
        io.snapshot = {
            self.snapshots += 1
            return .init(windows: self.windows, liveFrame: self.live)
        }
        io.displays = { self.displays }
        io.grantedFrame = { self.granted }
        io.grant = { self.grant }
        io.localIdle = { cursor in
            self.idleCursors.append(cursor)
            return self.idleAt?(cursor) ?? self.idle
        }
        io.secureInput = { self.secure }
        io.postAccess = { self.postAccess }
        io.probeHit = { point in
            self.probes += 1
            self.probedAt.append(point)
            if self.probePressesButton { self.buttons = true }
            if self.probeCovers { self.windows.insert(self.probeCoverWindow, at: 0) }
            if let idle = self.probeIdle { self.idle = idle }
            if self.probeMovesPointer { self.pointer.x += 3 }
            if self.probeSecure { self.secure = true }
            if self.probeRevokesGrant { self.grant = false }
            if self.probeRevokesPost { self.postAccess = false }
            if self.probeShiftsFrame { self.live = frame.offsetBy(dx: 2, dy: 0) }
            if self.probeOpensMenu { self.windows.append(popup) }
            return self.hitAt?(point) ?? self.hit
        }
        io.warp = { point in
            if self.warpFails { return false }
            self.warps.append(point)
            if self.warpPressesButton { self.buttons = true }
            if self.losePointerAfterWarp {
                self.hidePointer = true
                return true
            }
            let landed = self.warpFloors ? CGPoint(x: floor(point.x), y: floor(point.y)) : point
            self.pointer = CGPoint(x: landed.x + self.warpSlop.x, y: landed.y + self.warpSlop.y)
            return true
        }
        io.post = { wheel, at in
            if self.postFails { return false }
            self.posts.append(wheel)
            self.postedAt.append(at)
            return true
        }
        io.log = { self.logs.append($0) }
        io.measure = { body in
            self.measures += 1
            body()
            return self.gateMilliseconds
        }
        return io
    }

    @discardableResult
    func post(_ points: Double, session: inout ScopedWheelSession) -> Bool {
        session.horizontal(points: points, anchor: anchor, windowID: windowID, io: io())
    }
}

var rig = Rig()
var session = ScopedWheelSession()
let before = (rig.snapshots, rig.probes, rig.warps.count, rig.posts.count)
session.release(why: "began", io: rig.io())
session.endGesture()
session.service(io: rig.io())
expect(rig.snapshots == before.0 && rig.probes == before.1 && rig.warps.count == before.2 && rig.posts.count == before.3,
       "an idle release, stroke end or service does not read the window list, probe, warp or post")
rig.post(0, session: &session)
expect(rig.measures == 0 && rig.warps.isEmpty && rig.posts.isEmpty, "a zero delta does not gate")

expect(rig.post(40, session: &session), "a posted wheel reports input activity")
expect(rig.posts.count == 1 && rig.posts[0].wheel2 == 40 && rig.posts[0].wheel1 == 0, "the first post is 40 horizontal pixels")
expect(rig.postedAt == [anchor], "the first post is at the anchor")
expect(rig.warps == [anchor], "the first post warps to the anchor")
expect(rig.logs == [ScopedWheelScroll.leaseStartedLine], "the lease logs once, at the start")
expect(rig.probes == 1 && rig.snapshots == 2 && rig.measures == 1, "the first post gates, probes, and rechecks the window list")
if case .leased(let lease) = session.state {
    expect(lease.home == home && lease.parked == anchor && lease.anchor == anchor, "the lease remembers home, the parked point and the anchor")
    expect(abs(lease.restoreAt - (rig.now + ScopedWheelScroll.restoreQuiet)) < 1e-9, "the lease restores 0.4 s after the post")
    if case .sleep(let delay) = session.arm(now: rig.now) {
        expect(abs(delay - ScopedWheelScroll.restoreQuiet) < 1e-6, "a fresh lease schedules a future wake")
    } else {
        expect(false, "a fresh lease schedules a future wake")
    }
} else {
    expect(false, "the first post leases")
}

let probesAfterStart = rig.probes
rig.now += 0.1
rig.gateMilliseconds = 3
rig.post(15, session: &session)
expect(rig.posts.count == 2 && rig.posts[1].wheel2 == 15, "a later post extends the lease")
expect(rig.postedAt.last == anchor, "a continuation posts at the lease anchor")
expect(rig.probes == probesAfterStart, "a hit younger than 250 ms is not probed again")
expect(rig.snapshots == 3 && rig.measures == 2, "a cached post reads the window list once and does not recheck")
expect(rig.warps == [anchor], "a continuation does not warp again")
expect(rig.logs.count == 1, "the start line is not repeated")
if case .leased(let lease) = session.state {
    expect(abs(lease.restoreAt - (rig.now + 0.4)) < 1e-9, "a later post pushes the deadline out")
} else {
    expect(false, "the lease is still open")
}

rig.now += 0.25
rig.post(8, session: &session)
expect(rig.probes == probesAfterStart + 1, "a hit 250 ms old is probed again")
expect(rig.snapshots == 5, "a fresh probe rechecks the window list")
expect(rig.warps == [anchor], "a reprobe does not warp again")

rig.now = 100.4
if case .leased(let lease) = session.state {
    rig.now = lease.restoreAt
    expect(session.arm(now: rig.now) == .due, "a deadline at now is already due")
    let warpsBefore = rig.warps.count
    session.service(io: rig.io())
    expect(session.arm(now: rig.now) == .none, "a restored lease does not schedule")
    expect(rig.warps.count == warpsBefore + 1 && rig.warps.last == home, "an overdue deadline warps home in the call")
    expect(rig.logs.last?.contains("wheel lease ended (quiet)") == true, "the quiet deadline names itself")
    expect(rig.logs.last?.contains("over 3 packets") == true, "each gated packet is counted once")
} else {
    expect(false, "the lease was still open for the deadline")
}
expect(isIdle(session), "the deadline returns to idle")

func leased() {
    rig = Rig()
    session = ScopedWheelSession()
    rig.post(20, session: &session)
}

leased()
rig.pointer = CGPoint(x: anchor.x + 1, y: anchor.y)
let warpsBeforeMove = rig.warps.count
session.service(io: rig.io())
if case .leased(let lease) = session.state {
    rig.now = lease.restoreAt
    session.service(io: rig.io())
}
expect(rig.warps.count == warpsBeforeMove, "a pointer that left the anchor is not warped home")
expect(isIdle(session), "a moved pointer still ends the lease")

leased()
rig.buttons = true
if case .leased(let lease) = session.state { rig.now = lease.restoreAt }
let warpsBeforeButton = rig.warps.count
session.service(io: rig.io())
expect(rig.warps.count == warpsBeforeButton, "a held button is not warped home")
expect(isIdle(session), "a held button still ends the lease")

for why in ["stop", "refit", "disconnect"] {
    leased()
    let beforeWarps = rig.warps.count
    session.release(why: why, io: rig.io())
    expect(rig.warps.count == beforeWarps + 1 && rig.warps.last == home, "\(why) restores")
    expect(rig.logs.last?.contains("wheel lease ended (\(why))") == true, "\(why) names itself")
    expect(isIdle(session), "\(why) leaves the lease idle")
}

leased()
if case .leased(let lease) = session.state {
    let deadline = lease.restoreAt
    let snaps = rig.snapshots
    rig.now += 0.05
    session.endGesture()
    if case .leased(let after) = session.state {
        expect(after.restoreAt == deadline, "ending the stroke does not move the deadline")
        expect(rig.snapshots == snaps, "ending the stroke does not read the window list")
    } else {
        expect(false, "ending the stroke keeps the lease")
    }
} else {
    expect(false, "ending the stroke starts from a lease")
}
rig.post(6, session: &session)
expect(rig.warps == [anchor], "a packet after the stroke ends posts on the same lease")
if case .leased(let lease) = session.state {
    rig.now = lease.restoreAt
    session.service(io: rig.io())
    expect(isIdle(session), "the quiet timer restores")
    expect(rig.logs.last?.contains("wheel lease ended (quiet)") == true, "the quiet timer names itself")
    expect(rig.warps.last == home, "the quiet timer warps home")
} else {
    expect(false, "the packet after the stroke kept the lease")
}

leased()
rig.now = .nan
if case .leased(let lease) = session.state {
    let deadline = lease.restoreAt
    session.service(io: rig.io())
    if case .leased(let after) = session.state {
        expect(after.restoreAt == deadline, "a non-finite clock does not move the deadline")
    } else {
        expect(false, "a non-finite clock leaves the lease")
    }
} else {
    expect(false, "the non-finite clock starts from a lease")
}

func refuse(_ name: String, _ body: (inout Rig) -> Void, reason: String) {
    leased()
    let postsBefore = rig.posts.count
    body(&rig)
    rig.post(9, session: &session)
    expect(rig.posts.count == postsBefore, "\(name) posts nothing")
    expect(rig.logs.contains(ScopedWheelScroll.refusalLine(reason)), "\(name) refuses \(reason)")
    expect(isIdle(session), "\(name) ends the lease")
}

refuse("a missing grant", { $0.grant = false }, reason: "noGrant")
refuse("a frame that moved", { $0.live = frame.offsetBy(dx: 2, dy: 0) }, reason: "frame")
do {
    let edgeRig = Rig()
    var edgeSession = ScopedWheelSession()
    let edge = CGPoint(x: frame.minX + 3, y: anchor.y)
    edgeSession.horizontal(points: 9, anchor: edge, windowID: windowID, io: edgeRig.io())
    expect(edgeRig.logs.contains(ScopedWheelScroll.refusalLine("outside")), "an opening anchor 3 pt inside is outside")
    expect(edgeRig.posts.isEmpty && isIdle(edgeSession), "an outside opening anchor posts nothing and does not lease")

    leased()
    let shifted = CGRect(x: anchor.x - 3, y: frame.minY, width: 1200, height: frame.height)
    rig.granted = shifted
    rig.live = shifted
    let innerB = CGPoint(x: anchor.x + 200, y: anchor.y)
    session.horizontal(points: 9, anchor: innerB, windowID: windowID, io: rig.io())
    expect(rig.logs.contains(ScopedWheelScroll.refusalLine("outside")),
           "a lease anchor 3 pt inside the window refuses outside even when the finger is deeper inside")
    expect(isIdle(session), "an outside lease anchor ends the lease")
}
refuse("a point off the display", { $0.displays = [CGRect(x: 3000, y: 0, width: 800, height: 600)] }, reason: "offDisplay")
refuse("a window over the anchor", { $0.windows.insert(panel, at: 0) }, reason: "covered")
refuse("an open menu", { $0.windows.append(popup) }, reason: "menu")
refuse("a button", { $0.buttons = true }, reason: "button")
refuse("recent local input", { $0.idle = 1.4 }, reason: "localInput")
refuse("secure input", { $0.secure = true }, reason: "secureInput")
refuse("no post access", { $0.postAccess = false }, reason: "noPostAccess")
refuse("a native hit", { $0.hit = .native; $0.now += 0.3 }, reason: "notWeb")

leased()
let postsBeforeNative = rig.posts.count
let warpsBeforeNative = rig.warps.count
rig.hit = .native
rig.now += 0.3
rig.post(9, session: &session)
expect(rig.posts.count == postsBeforeNative, "a native hit never places")
expect(rig.warps.count == warpsBeforeNative + 1 && rig.warps.last == home, "a native refusal restores home")

leased()
rig.hit = .indeterminate
rig.now += 0.3
let postsBeforeSkip = rig.posts.count
let probesBeforeSkip = rig.probes
rig.post(9, session: &session)
expect(rig.posts.count == postsBeforeSkip, "an indeterminate read posts nothing")
expect(rig.logs.contains(ScopedWheelScroll.skipLine("probe")), "an indeterminate read logs a skip")
expect(rig.probes == probesBeforeSkip + 1, "an indeterminate read probes once")
expect(!isIdle(session), "an indeterminate read keeps the lease")
rig.hit = .web
let probesDuringCooldown = rig.probes
let logsDuringCooldown = rig.logs.filter { $0 == ScopedWheelScroll.skipLine("probe") }.count
rig.post(9, session: &session)
expect(rig.posts.count == postsBeforeSkip, "the next packet inside 250 ms does not probe or post")
expect(rig.probes == probesDuringCooldown, "an indeterminate probe is not repeated inside 250 ms")
expect(rig.logs.filter { $0 == ScopedWheelScroll.skipLine("probe") }.count == logsDuringCooldown,
       "the probe skip is not logged again inside 2 s")
rig.now += 0.25
rig.post(9, session: &session)
expect(rig.posts.count == postsBeforeSkip + 1, "a packet after the indeterminate cooldown can post")

var bare = Rig()
var bareSession = ScopedWheelSession()
bare.buttons = true
bare.post(12, session: &bareSession)
expect(bare.posts.isEmpty && bare.warps.isEmpty, "a bare notch with a button down does not place")
expect(bare.logs == [ScopedWheelScroll.refusalLine("button")], "the first bare notch refuses")
bare.buttons = false
bare.now += 0.2
bare.post(12, session: &bareSession)
expect(bare.posts.count == 1 && bare.warps == [anchor], "the next bare notch is gated on its own and places")
bare.now += 1
bare.buttons = true
bare.post(12, session: &bareSession)
expect(bare.logs.filter { $0 == ScopedWheelScroll.refusalLine("button") }.count == 1,
       "the same refusal is not logged again inside 2 s")
expect(isIdle(bareSession), "a refusal does not stick for the notch after it")
bare.now += 2
bare.post(12, session: &bareSession)
expect(bare.posts.isEmpty == false && bare.posts.count == 1, "a refused notch posts nothing")
expect(bare.logs.filter { $0 == ScopedWheelScroll.refusalLine("button") }.count == 2,
       "the same refusal is logged again once 2 s have passed")
bare.buttons = false
bare.post(12, session: &bareSession)
expect(bare.posts.count == 2, "a notch after the quiet refusal places again")

var fresh = Rig()
var freshSession = ScopedWheelSession()
fresh.hit = .indeterminate
fresh.post(10, session: &freshSession)
expect(fresh.posts.isEmpty && fresh.probes == 1, "an indeterminate read before a lease does not post")
expect(fresh.logs == [ScopedWheelScroll.skipLine("probe")], "an indeterminate read before a lease logs a skip")
fresh.hit = .web
let freshProbes = fresh.probes
fresh.post(10, session: &freshSession)
expect(fresh.posts.isEmpty && fresh.probes == freshProbes, "the following packet inside 250 ms does not probe")
fresh.now += 0.25
fresh.post(10, session: &freshSession)
expect(fresh.posts.count == 1 && fresh.probes == freshProbes + 1, "the packet after the cooldown places")

expect(ScopedWheelScroll.inside(CGPoint(x: frame.minX + 4, y: frame.midY), frame, margin: ScopedWheelScroll.inset),
       "4 pt inside the window passes")
expect(!ScopedWheelScroll.inside(CGPoint(x: frame.minX + 3.9, y: frame.midY), frame, margin: ScopedWheelScroll.inset),
       "less than 4 pt inside the window fails")

leased()
let warpsBeforeBegan = rig.warps.count
let snapshotsBeforeBegan = rig.snapshots
session.release(why: "began", io: rig.io())
expect(rig.warps.count == warpsBeforeBegan + 1 && rig.warps.last == home, "began restores the previous gesture")
expect(rig.snapshots == snapshotsBeforeBegan, "began does not read the window list")
expect(rig.logs.last?.contains("wheel lease ended (began)") == true, "began names itself")
expect(isIdle(session), "began leaves the lease idle")

leased()
let warpsBeforeDrop = rig.warps.count
session.drop(why: "foreign", io: rig.io())
expect(rig.warps.count == warpsBeforeDrop, "a foreign pointer is not warped home")
expect(rig.logs.last?.contains("wheel lease ended (foreign)") == true, "a foreign drop names itself")
expect(isIdle(session), "a foreign drop ends the lease")

var tiny = Rig()
var tinySession = ScopedWheelSession()
tiny.post(0.125, session: &tinySession)
tiny.post(0.125, session: &tinySession)
expect(tiny.posts.isEmpty && tiny.measures == 0 && tiny.warps.isEmpty, "sub-point deltas do not gate")

var carry = Rig()
var carrySession = ScopedWheelSession()
carry.post(1.25, session: &carrySession)
expect(carry.posts.count == 1 && carry.posts[0].wheel2 == 1, "a 1.25 pt delta posts one pixel and keeps the quarter")
carry.buttons = true
carry.post(1.5, session: &carrySession)
expect(carry.posts.count == 1, "a refused pixel does not post")
carry.buttons = false
carry.post(0.5, session: &carrySession)
expect(carry.posts.count == 2 && carry.posts[1].wheel2 == 1, "a refusal restores the remainder from before that packet")

var refusedCarry = Rig()
var refusedSession = ScopedWheelSession()
refusedCarry.buttons = true
refusedCarry.post(1.25, session: &refusedSession)
expect(refusedCarry.posts.isEmpty, "a refused first pixel does not post")
refusedCarry.buttons = false
refusedCarry.post(0.25, session: &refusedSession)
expect(refusedCarry.posts.isEmpty && refusedCarry.measures == 1, "a refusal drops that packet's remainder")

var skipped = Rig()
var skippedSession = ScopedWheelSession()
skipped.hit = .indeterminate
skipped.post(1.25, session: &skippedSession)
expect(skipped.posts.isEmpty && skipped.probes == 1, "an indeterminate pixel does not post")
skipped.hit = .web
skipped.now += 0.25
skipped.post(0.4, session: &skippedSession)
expect(skipped.posts.isEmpty && skipped.measures == 1, "a skip restores the remainder from before that packet")

var cleared = Rig()
var clearedSession = ScopedWheelSession()
cleared.post(0.4, session: &clearedSession)
clearedSession.endGesture()
cleared.post(0.4, session: &clearedSession)
expect(cleared.posts.isEmpty, "endGesture clears the fractional remainder")

leased()
let postsBeforeQuietRemainder = rig.posts.count
rig.post(0.4, session: &session)
if case .leased(let lease) = session.state { rig.now = lease.restoreAt }
rig.post(0.4, session: &session)
expect(rig.posts.count == postsBeforeQuietRemainder, "a due lease clears the remainder before the fresh packet")

leased()
rig.hit = .native
rig.now += 0.3
rig.post(9, session: &session)
expect(session.blocksWheel, "a native probe is remembered for the stroke")
let nativeSnaps = rig.snapshots
let nativeProbes = rig.probes
rig.hit = .web
rig.post(12, session: &session)
rig.post(12, session: &session)
expect(rig.snapshots == nativeSnaps && rig.probes == nativeProbes, "a native stroke does not read the window list or probe again")
session.endGesture()
expect(!session.blocksWheel, "ending the stroke forgets the native read")
rig.post(12, session: &session)
expect(rig.probes == nativeProbes + 1, "the next stroke probes again")

var remembered = Rig()
var rememberedSession = ScopedWheelSession()
rememberedSession.rememberNative()
remembered.post(20, session: &rememberedSession)
expect(remembered.snapshots == 0 && remembered.probes == 0 && remembered.posts.isEmpty && remembered.warps.isEmpty,
       "a native hit already seen on the path does not snapshot or probe")
rememberedSession.endGesture()
remembered.post(20, session: &rememberedSession)
expect(remembered.probes == 1 && remembered.posts.count == 1, "forgetting the native read lets the next packet probe")

func duringProbe(_ name: String, _ arm: (inout Rig) -> Void, reason: String) {
    var local = Rig()
    var localSession = ScopedWheelSession()
    arm(&local)
    local.post(20, session: &localSession)
    expect(local.posts.isEmpty && local.warps.isEmpty, "\(name) does not post or warp")
    expect(local.logs.contains(ScopedWheelScroll.refusalLine(reason)), "\(name) refuses \(reason)")
    expect(isIdle(localSession), "\(name) does not lease")
}
duringProbe("a button during the probe", { $0.probePressesButton = true }, reason: "button")
duringProbe("a cover during the probe", { $0.probeCovers = true }, reason: "covered")
duringProbe("local input during the probe", { $0.probeIdle = 0.1 }, reason: "localInput")
duringProbe("secure input during the probe", { $0.probeSecure = true }, reason: "secureInput")
duringProbe("a frame change during the probe", { $0.probeShiftsFrame = true }, reason: "frame")
duringProbe("a menu during the probe", { $0.probeOpensMenu = true }, reason: "menu")
duringProbe("a withdrawn grant during the probe", { $0.probeRevokesGrant = true }, reason: "noGrant")
duringProbe("lost post access during the probe", { $0.probeRevokesPost = true }, reason: "noPostAccess")

leased()
rig.now += 0.3
rig.probePressesButton = true
let postsBeforeRecheck = rig.posts.count
let warpsBeforeRecheck = rig.warps.count
rig.post(8, session: &session)
expect(rig.posts.count == postsBeforeRecheck, "a button after a continuation probe does not post")
expect(rig.logs.contains(ScopedWheelScroll.refusalLine("button")), "a continuation probe rechecks the button")
expect(rig.warps.count == warpsBeforeRecheck, "a button during the continuation probe is not warped home")
expect(isIdle(session), "a continuation button refusal ends the lease")
leased()
rig.now += 0.3
rig.probeOpensMenu = true
let postsBeforeMenu = rig.posts.count
rig.post(8, session: &session)
expect(rig.posts.count == postsBeforeMenu, "a menu after a continuation probe does not post")
expect(rig.logs.contains(ScopedWheelScroll.refusalLine("menu")), "a continuation probe rechecks the menu")
expect(rig.warps.last == home, "a continuation refusal restores home")
expect(isIdle(session), "a continuation refusal ends the lease")

var unread = Rig()
var unreadSession = ScopedWheelSession()
unread.hidePointer = true
unread.post(20, session: &unreadSession)
expect(unread.posts.isEmpty && unread.warps.isEmpty, "a failed pointer read does not lease or post")
expect(isIdle(unreadSession), "a failed pointer read leaves the session idle")
expect(unread.logs == [ScopedWheelScroll.failureLine("pointer")], "a failed pointer read is logged")

var unwarped = Rig()
var unwarpedSession = ScopedWheelSession()
unwarped.warpFails = true
unwarped.post(20, session: &unwarpedSession)
expect(unwarped.posts.isEmpty && unwarped.warps.isEmpty, "a failed warp does not post")
expect(isIdle(unwarpedSession), "a failed warp does not lease")
expect(unwarped.logs == [ScopedWheelScroll.failureLine("warp")], "a failed warp is logged")

var lost = Rig()
var lostSession = ScopedWheelSession()
lost.losePointerAfterWarp = true
lost.post(20, session: &lostSession)
expect(lost.posts.isEmpty && lost.warps == [anchor], "an unreadable parked point does not warp home or post")
expect(isIdle(lostSession), "an unreadable parked point does not lease")
expect(lost.logs == [ScopedWheelScroll.failureLine("claim")], "an unreadable parked point is logged as a failed claim")

var close = Rig()
var closeSession = ScopedWheelSession()
close.warpSlop = CGPoint(x: 0.9, y: 0)
close.post(20, session: &closeSession)
if case .leased(let lease) = closeSession.state {
    expect(lease.parked == CGPoint(x: anchor.x + 0.9, y: anchor.y) && lease.home == home,
           "a readback 0.9 pt off is the parked point")
} else {
    expect(false, "a readback 0.9 pt off leases")
}
let closeWarps = close.warps.count
close.now += 0.05
close.post(8, session: &closeSession)
expect(close.posts.count == 2 && close.postedAt.allSatisfy { $0 == anchor } && close.warps.count == closeWarps,
       "a continuation posts at the lease anchor and does not warp")
close.pointer = anchor
close.post(8, session: &closeSession)
expect(close.posts.count == 2 && close.warps.count == closeWarps, "a pointer that left the parked point drops the lease without warping")
expect(close.logs.last?.contains("wheel lease ended (moved)") == true, "a moved pointer names itself")

var wide = Rig()
var wideSession = ScopedWheelSession()
wide.warpSlop = CGPoint(x: 1.1, y: 0)
wide.post(20, session: &wideSession)
expect(wide.posts.isEmpty && wide.warps == [anchor, home], "a readback 1.1 pt off does not post and goes back home")
expect(isIdle(wideSession), "a readback 1.1 pt off does not lease")
expect(wide.logs == [ScopedWheelScroll.failureLine("claim")], "a missed claim is logged")

// A warp the window server rounded past the claim is the warp's doing: it goes home. A readback
// beyond the warp's rounding moved for someone else and stays; so does a pointer with a button down.
var rounded = Rig()
var roundedSession = ScopedWheelSession()
rounded.warpSlop = CGPoint(x: 1, y: 0.9)
rounded.post(20, session: &roundedSession)
expect(rounded.posts.isEmpty && rounded.warps == [anchor, home] && isIdle(roundedSession),
       "a readback 1.35 pt off, inside the warp's whole-point rounding, goes back home")
var strayed = Rig()
var strayedSession = ScopedWheelSession()
strayed.warpSlop = CGPoint(x: 3, y: 0)
strayed.post(20, session: &strayedSession)
expect(strayed.posts.isEmpty && strayed.warps == [anchor] && strayed.pointer == CGPoint(x: anchor.x + 3, y: anchor.y),
       "a readback 3 pt off was moved by someone else and is not warped home")
expect(strayed.logs == [ScopedWheelScroll.failureLine("claim")] && isIdle(strayedSession), "a strayed readback is logged and not leased")
var heldClaim = Rig()
var heldClaimSession = ScopedWheelSession()
heldClaim.warpSlop = CGPoint(x: 1.2, y: 0)
heldClaim.warpPressesButton = true
heldClaim.post(20, session: &heldClaimSession)
expect(heldClaim.posts.isEmpty && heldClaim.warps == [anchor] && isIdle(heldClaimSession),
       "a missed claim with a button down is not warped home")
var heldPost = Rig()
var heldPostSession = ScopedWheelSession()
heldPost.postFails = true
heldPost.warpPressesButton = true
heldPost.post(20, session: &heldPostSession)
expect(heldPost.posts.isEmpty && heldPost.warps == [anchor] && isIdle(heldPostSession),
       "a failed first post with a button down is not warped home")
var leftPost = Rig()
var leftPostSession = ScopedWheelSession()
leftPost.postFails = true
let leftPostIO = leftPost.io()
let postFailing = leftPostIO.post
leftPostIO.post = { wheel, at in
    leftPost.pointer.x += 1
    return postFailing(wheel, at)
}
leftPostSession.horizontal(points: 20, anchor: anchor, windowID: windowID, io: leftPostIO)
expect(leftPost.posts.isEmpty && leftPost.warps == [anchor] && isIdle(leftPostSession),
       "a failed first post whose pointer left the parked point is not warped home")
expect(leftPost.logs == [ScopedWheelScroll.failureLine("post")], "a failed first post is logged")

// The P2 fix: a fractional anchor is floored before the gate, so a warp that lands on whole points
// lands on the checked anchor. Before it, about one anchor in five failed the claim with no log line,
// parked the pointer in the shared window, posted nothing, and on a Fold became the next lease's home.
for fraction in [CGPoint(x: 0.80, y: 0.80), CGPoint(x: 0.75, y: 0.75), CGPoint(x: 0.99, y: 0.99),
                 CGPoint(x: 0.50, y: 0.90), CGPoint(x: 0.95, y: 0.40)] {
    let fractional = CGPoint(x: anchor.x + fraction.x, y: anchor.y + fraction.y)
    let floored = CGPoint(x: anchor.x, y: anchor.y)
    expect(!ScopedWheelScroll.claims(floored, anchor: fractional, live: frame),
           "a whole-point warp of the raw \(fraction.x), \(fraction.y) anchor would miss the 1 pt claim")
    let flooring = Rig()
    flooring.warpFloors = true
    var flooringSession = ScopedWheelSession()
    flooringSession.horizontal(points: 20, anchor: fractional, windowID: windowID, io: flooring.io())
    flooring.now += 0.05
    flooringSession.horizontal(points: 20, anchor: fractional, windowID: windowID, io: flooring.io())
    expect(flooring.posts.count == 2 && flooring.postedAt == [floored, floored] && flooring.warps == [floored]
           && flooring.probedAt == [floored],
           "a +\(fraction.x), +\(fraction.y) anchor with a flooring warp probes, warps and posts at the floored anchor")
    expect(!flooring.logs.contains { $0.hasPrefix("scoped scroll: wheel failed") },
           "a +\(fraction.x), +\(fraction.y) anchor does not fail")
    if case .leased(let lease) = flooringSession.state {
        expect(lease.home == home && lease.anchor == floored && lease.parked == floored,
               "a +\(fraction.x), +\(fraction.y) anchor leases with the real home and the floored anchor")
        flooring.now = lease.restoreAt
    } else {
        expect(false, "a +\(fraction.x), +\(fraction.y) anchor with a flooring warp leases")
    }
    flooringSession.service(io: flooring.io())
    expect(flooring.warps == [floored, home] && flooring.pointer == home && isIdle(flooringSession),
           "a +\(fraction.x), +\(fraction.y) lease goes back home on the quiet timer")
}
do {
    var failedAnchors = 0
    var unfloored = 0
    for i in 0..<20 {
        for j in 0..<20 {
            let fractional = CGPoint(x: anchor.x + CGFloat(i) * 0.05, y: anchor.y + CGFloat(j) * 0.05)
            if !ScopedWheelScroll.claims(CGPoint(x: anchor.x, y: anchor.y), anchor: fractional, live: frame) { unfloored += 1 }
            let grid = Rig()
            grid.warpFloors = true
            var gridSession = ScopedWheelSession()
            gridSession.horizontal(points: 20, anchor: fractional, windowID: windowID, io: grid.io())
            if grid.posts.count != 1 || grid.postedAt != [anchor] || grid.pointer != anchor { failedAnchors += 1 }
        }
    }
    expect(unfloored > 60, "the grid holds anchors an unfloored claim would miss (\(unfloored) of 400)")
    expect(failedAnchors == 0, "every fractional anchor on a 0.05 pt grid posts with a flooring warp (\(failedAnchors) of 400 failed)")
}

var parkedHome = Rig()
var parkedHomeSession = ScopedWheelSession()
parkedHome.warpSlop = CGPoint(x: 0.9, y: 0)
parkedHome.post(20, session: &parkedHomeSession)
if case .leased(let lease) = parkedHomeSession.state {
    parkedHome.now = lease.restoreAt
} else {
    expect(false, "a claimed readback leases before the quiet restore")
}
parkedHomeSession.service(io: parkedHome.io())
expect(parkedHome.warps.last == home, "restore warps home while the cursor is still at the claimed parked point")
expect(isIdle(parkedHomeSession), "restore from the claimed parked point ends the lease")

leased()
rig.now += 0.3
rig.pointer.x += 3
let probesBeforeMoved = rig.probes
let warpsBeforeMoved = rig.warps.count
rig.post(8, session: &session)
expect(rig.probes == probesBeforeMoved && rig.warps.count == warpsBeforeMoved && rig.posts.count == 1,
       "a pointer already away from the parked point drops the lease before the gate")

leased()
rig.now += 0.3
rig.probeMovesPointer = true
let postsBeforeDrift = rig.posts.count
let warpsBeforeDrift = rig.warps.count
rig.post(8, session: &session)
expect(rig.posts.count == postsBeforeDrift && rig.warps.count == warpsBeforeDrift,
       "a pointer that moves during the probe drops the lease without another warp")

var fold = Rig()
var foldSession = ScopedWheelSession()
let first = anchor
for i in 0..<30 {
    let moved = CGPoint(x: first.x + CGFloat(i) * 3, y: first.y + CGFloat(i % 2))
    foldSession.horizontal(points: 4, anchor: moved, windowID: windowID, io: fold.io())
}
expect(fold.posts.count == 30 && fold.postedAt.allSatisfy { $0 == first },
       "thirty moving anchors post at the first anchor")
expect(fold.warps == [first] && fold.probes == 1 && fold.logs == [ScopedWheelScroll.leaseStartedLine],
       "a moving anchor keeps one lease and warps out once")
expect(fold.pointer == first, "the cursor stays at the first anchor")
if case .leased(let lease) = foldSession.state {
    expect(lease.anchor == first, "the lease keeps the anchor it was placed at")
    fold.now = lease.restoreAt
} else {
    expect(false, "the moving anchor is still leased")
}
foldSession.service(io: fold.io())
expect(fold.warps == [first, home], "the quiet timer is the one warp home")
expect(fold.logs.last?.contains("over 30 packets") == true && fold.logs.last?.contains("ended (quiet)") == true,
       "the lease line counts every post")
expect(isIdle(foldSession), "the quiet timer ends the one lease")

// A Fold stroke from a fractional point on a flooring warp: one lease at the floored first anchor,
// whose home is the real pointer, not a point a failed claim left in the shared window.
do {
    let foldFloor = Rig()
    foldFloor.warpFloors = true
    var foldFloorSession = ScopedWheelSession()
    let start = CGPoint(x: anchor.x + 0.8, y: anchor.y + 0.8)
    let flooredStart = CGPoint(x: anchor.x, y: anchor.y)
    for i in 0..<21 {
        let moved = CGPoint(x: start.x + CGFloat(i) * 3, y: start.y + CGFloat(i % 2))
        foldFloorSession.horizontal(points: 40, anchor: moved, windowID: windowID, io: foldFloor.io())
    }
    expect(foldFloor.posts.count == 21 && foldFloor.postedAt.allSatisfy { $0 == flooredStart } && foldFloor.warps == [flooredStart],
           "a fractional Fold stroke on a flooring warp posts all 21 packets at the floored first anchor")
    if case .leased(let lease) = foldFloorSession.state {
        expect(lease.home == home, "the Fold lease's home is the pointer before the warp")
        foldFloor.now = lease.restoreAt
    } else {
        expect(false, "the fractional Fold stroke is leased")
    }
    foldFloorSession.service(io: foldFloor.io())
    expect(foldFloor.warps == [flooredStart, home] && foldFloor.pointer == home && isIdle(foldFloorSession),
           "the fractional Fold stroke goes back home once")
    expect(!foldFloor.logs.contains { $0.hasPrefix("scoped scroll: wheel failed") || $0.hasPrefix("scoped scroll: wheel refused") },
           "the fractional Fold stroke neither fails nor refuses")
}

// P1-2: Fold moving-finger cases — gate, probe, recheck and post all use the lease anchor A, not the finger B.
do {
    let pointA = CGPoint(x: 2300, y: 120)
    let pointB = CGPoint(x: 1500, y: 120)
    let bannerOverA = ScopedWheelScroll.ListedWindow(id: 90, layer: 3, alpha: 1,
                                                     bounds: CGRect(x: 2250, y: 80, width: 100, height: 80),
                                                     onScreen: true, owner: "Banner")
    let bannerOverB = ScopedWheelScroll.ListedWindow(id: 91, layer: 3, alpha: 1,
                                                     bounds: CGRect(x: 1450, y: 80, width: 100, height: 80),
                                                     onScreen: true, owner: "Banner")

    // 1. Window covers A (not B): refused, nothing posted inside the cover, lease ends and restores home.
    let coverA = Rig()
    var coverASession = ScopedWheelSession()
    coverASession.horizontal(points: 10, anchor: pointA, windowID: windowID, io: coverA.io())
    expect(coverA.posts.count == 1 && coverA.postedAt == [pointA], "Fold lease opens at A")
    coverA.windows.insert(bannerOverA, at: 0)
    coverASession.horizontal(points: 10, anchor: pointB, windowID: windowID, io: coverA.io())
    expect(coverA.posts.count == 1, "a banner covering A refuses even when the finger moved to B")
    expect(coverA.logs.contains(ScopedWheelScroll.refusalLine("covered")), "covering A logs covered")
    expect(isIdle(coverASession) && coverA.warps.last == home, "covering A ends the lease and restores home")

    // 2. Window covers B (not A): posts continue at A.
    let coverB = Rig()
    var coverBSession = ScopedWheelSession()
    coverBSession.horizontal(points: 10, anchor: pointA, windowID: windowID, io: coverB.io())
    coverB.windows.insert(bannerOverB, at: 0)
    coverBSession.horizontal(points: 10, anchor: pointB, windowID: windowID, io: coverB.io())
    expect(coverB.posts.count == 2 && coverB.postedAt == [pointA, pointA],
           "a banner covering B does not block posts at A")
    expect(!isIdle(coverBSession), "covering B keeps the lease open at A")

    // 3. Hit at A turns native/protected while B is still web: packet is refused.
    let nativeA = Rig()
    var nativeASession = ScopedWheelSession()
    nativeA.hitAt = { $0 == pointA || $0 == pointB ? .web : .native }
    nativeASession.horizontal(points: 10, anchor: pointA, windowID: windowID, io: nativeA.io())
    expect(nativeA.probedAt == [pointA], "opening probe checks A")
    nativeA.now += 0.3
    nativeA.hitAt = { $0 == pointA ? .native : .web }
    nativeASession.horizontal(points: 10, anchor: pointB, windowID: windowID, io: nativeA.io())
    expect(nativeA.probedAt == [pointA, pointA], "continuation reprobe checks A, not B")
    expect(nativeA.posts.count == 1, "native hit at A posts nothing even when B is web")
    expect(nativeA.logs.contains(ScopedWheelScroll.refusalLine("notWeb")), "native hit at A refuses notWeb")
    expect(isIdle(nativeASession) && nativeASession.blocksWheel && nativeA.warps.last == home,
           "native hit at A ends the lease, blocks the stroke, and restores home")

    // 4. Hit at B turns native while A is still web: posts continue at A.
    let nativeB = Rig()
    var nativeBSession = ScopedWheelSession()
    nativeB.hitAt = { $0 == pointA ? .web : .native }
    nativeBSession.horizontal(points: 10, anchor: pointA, windowID: windowID, io: nativeB.io())
    nativeB.now += 0.3
    nativeBSession.horizontal(points: 10, anchor: pointB, windowID: windowID, io: nativeB.io())
    expect(nativeB.probedAt == [pointA, pointA] && nativeB.posts.count == 2 && nativeB.postedAt == [pointA, pointA],
           "native hit at B does not block continuation posts at A")

    // 5. Banner covers A (not B) during continuation reprobe: recheck catches it and refuses.
    let recheckA = Rig()
    var recheckASession = ScopedWheelSession()
    recheckASession.horizontal(points: 10, anchor: pointA, windowID: windowID, io: recheckA.io())
    recheckA.now += 0.3
    recheckA.probeCovers = true
    recheckA.probeCoverWindow = bannerOverA
    recheckASession.horizontal(points: 10, anchor: pointB, windowID: windowID, io: recheckA.io())
    expect(recheckA.posts.count == 1 && recheckA.logs.contains(ScopedWheelScroll.refusalLine("covered")),
           "recheck refuses a banner that covers A during a continuation probe while finger is at B")
    expect(isIdle(recheckASession) && recheckA.warps.last == home,
           "recheck refusal at A ends the lease and restores home")

    // 6. Banner covers B (not A) during continuation reprobe: recheck allows post at A.
    let recheckB = Rig()
    var recheckBSession = ScopedWheelSession()
    recheckBSession.horizontal(points: 10, anchor: pointA, windowID: windowID, io: recheckB.io())
    recheckB.now += 0.3
    recheckB.probeCovers = true
    recheckB.probeCoverWindow = bannerOverB
    recheckBSession.horizontal(points: 10, anchor: pointB, windowID: windowID, io: recheckB.io())
    expect(recheckB.posts.count == 2 && recheckB.postedAt == [pointA, pointA] && !isIdle(recheckBSession),
           "recheck ignores a banner over B during a continuation probe when A stays clear")

    // 7. Finger moves to window edge while A stays inside: continues; A goes off-display while B stays on: refuses.
    let edgeFold = Rig()
    var edgeFoldSession = ScopedWheelSession()
    edgeFoldSession.horizontal(points: 10, anchor: pointA, windowID: windowID, io: edgeFold.io())
    edgeFoldSession.horizontal(points: 10, anchor: CGPoint(x: frame.minX + 2, y: 120), windowID: windowID, io: edgeFold.io())
    expect(edgeFold.posts.count == 2 && edgeFold.postedAt == [pointA, pointA],
           "finger moving within 4 pt of the edge does not refuse while lease anchor A is inside")
    edgeFold.displays = [CGRect(x: 0, y: 0, width: 2000, height: 1440)]
    edgeFoldSession.horizontal(points: 10, anchor: pointB, windowID: windowID, io: edgeFold.io())
    expect(edgeFold.posts.count == 2 && edgeFold.logs.contains(ScopedWheelScroll.refusalLine("offDisplay")) && isIdle(edgeFoldSession),
           "lease anchor A off-display refuses offDisplay even when finger B is on-display")
}

leased()
let postsBeforeExpiry = rig.posts.count
let probesBeforeExpiry = rig.probes
if case .leased(let lease) = session.state { rig.now = lease.restoreAt }
rig.post(11, session: &session)
expect(rig.warps.contains(home) && rig.warps.last == anchor, "a due lease restores before the packet places again")
expect(rig.probes == probesBeforeExpiry + 1 && rig.posts.count == postsBeforeExpiry + 1,
       "the fresh packet goes through the gate")
expect(rig.logs.contains { $0.contains("ended (quiet)") } && rig.logs.last == ScopedWheelScroll.leaseStartedLine,
       "the due lease ends before the new one starts")

leased()
session.rememberNative()
if case .leased(let lease) = session.state { rig.now = lease.restoreAt }
let postsBeforeBlocked = rig.posts.count
rig.post(11, session: &session)
expect(rig.posts.count == postsBeforeBlocked && session.blocksWheel && isIdle(session),
       "a due lease restores before the native block, and that block still refuses")
expect(rig.logs.contains { $0.contains("ended (quiet)") }, "the due lease logs quiet even when the stroke is native")

var rejected = Rig()
var rejectedSession = ScopedWheelSession()
rejected.postFails = true
expect(!rejected.post(20, session: &rejectedSession), "a refused wheel post does not report input activity")
expect(rejected.posts.isEmpty && rejected.warps == [anchor, home], "a failed first post warps home")
expect(isIdle(rejectedSession), "a failed first post does not lease")
expect(rejected.logs == [ScopedWheelScroll.failureLine("post")], "a failed first post is logged")
rejected.now += 0.5
rejected.post(20, session: &rejectedSession)
expect(rejected.logs == [ScopedWheelScroll.failureLine("post")], "the same failure is not logged again inside 2 s")
rejected.now += 2
rejected.post(20, session: &rejectedSession)
expect(rejected.logs.count == 2, "the same failure is logged again once 2 s have passed")
rejected.now += 0.5
rejected.postFails = false
rejected.warpSlop = CGPoint(x: 1.1, y: 0)
rejected.post(20, session: &rejectedSession)
expect(rejected.logs.count == 3 && rejected.logs.last == ScopedWheelScroll.failureLine("claim"),
       "a different failure inside the same 2 s is still logged: each reason keeps its own clock")
expect(ScopedWheelScroll.failureLine("claim") == "scoped scroll: wheel failed (claim)",
       "a failure line names the step that failed")

leased()
rig.postFails = true
rig.now += 0.05
rig.post(9, session: &session)
expect(isIdle(session) && rig.warps == [anchor, home]
       && rig.logs.contains { $0.contains("wheel lease ended (post)") }
       && rig.logs.last == ScopedWheelScroll.failureLine("post"),
       "a failed continuation post restores home and is logged")

// The opening's clock is the host's systemUptime. Were it non-finite, the lease's deadline is
// non-finite and already due, and the restore goes through the parked and button test.
var unclocked = Rig()
var unclockedSession = ScopedWheelSession()
unclocked.now = .nan
unclocked.post(20, session: &unclockedSession)
expect(unclocked.posts.count == 1 && unclockedSession.arm(now: .nan) == .due && unclockedSession.arm(now: 100) == .due,
       "a non-finite clock at the opening leaves a lease that is already due")
unclockedSession.service(io: unclocked.io())
expect(isIdle(unclockedSession) && unclocked.warps == [anchor, home], "that due lease goes back home through restore")
var unclockedMoved = Rig()
var unclockedMovedSession = ScopedWheelSession()
unclockedMoved.now = .nan
unclockedMoved.post(20, session: &unclockedMovedSession)
unclockedMoved.pointer.x += 3
unclockedMovedSession.service(io: unclockedMoved.io())
expect(isIdle(unclockedMovedSession) && unclockedMoved.warps == [anchor],
       "a non-finite clock does not warp home a pointer that left the parked point")

var quietDrop = ScopedWheelSession()
var quietRig = Rig()
quietDrop.drop(why: "foreign", io: quietRig.io())
expect(quietRig.snapshots == 0 && quietRig.warps.isEmpty && quietRig.logs.isEmpty, "a drop with no lease reads and allocates nothing")

func idle(at now: TimeInterval, mouse: TimeInterval, cursor: CGPoint?, key: TimeInterval = 9,
          scroll: TimeInterval = 9, gesture: (CGEventType, TimeInterval)? = nil) -> TimeInterval {
    ScopedWheelScroll.localIdle(age: { type in
        if ScopedWheelScroll.isMouse(type) { return mouse }
        if type == .scrollWheel { return scroll }
        if let gesture, type == gesture.0 { return gesture.1 }
        if type == .keyDown { return key }
        return 9
    }, now: now, cursor: cursor)
}
AppShareOwnHID.record(userMouseAt: 90, from: 100, to: 100.06, at: anchor)
expect(idle(at: 100.36, mouse: 0.30, cursor: anchor) >= ScopedWheelScroll.localIdleRequired,
       "a popup click then a swipe 0.3 s later is idle")
expect(idle(at: 100.07, mouse: 0.010, cursor: CGPoint(x: anchor.x + 20, y: anchor.y)) < ScopedWheelScroll.localIdleRequired,
       "a physical move 10 ms after the click, with the cursor elsewhere, is local")
expect(idle(at: 100.065, mouse: 0, cursor: anchor) >= ScopedWheelScroll.localIdleRequired,
       "a mouse event 5 ms after the click is still the click")
expect(idle(at: 100.066, mouse: 0, cursor: anchor) < ScopedWheelScroll.localIdleRequired,
       "a mouse event 6 ms after the click is local")
expect(idle(at: 100.36, mouse: 0.30, cursor: CGPoint(x: anchor.x + 0.5, y: anchor.y)) >= ScopedWheelScroll.localIdleRequired,
       "the cursor 0.5 pt from the click is still on it")
expect(idle(at: 100.36, mouse: 0.30, cursor: CGPoint(x: anchor.x + 0.6, y: anchor.y)) < ScopedWheelScroll.localIdleRequired,
       "the cursor 0.6 pt from the click counts as local")
expect(idle(at: 100.36, mouse: 0.30, cursor: nil) < ScopedWheelScroll.localIdleRequired,
       "a click with no cursor read counts as local")
expect(idle(at: 101.0, mouse: 0.97, cursor: anchor, key: 0.2) < ScopedWheelScroll.localIdleRequired,
       "a key during the click window still counts as local")
AppShareOwnHID.record(userMouseAt: 99.5, from: 100, to: 100.06, at: anchor)
expect(idle(at: 100.4, mouse: 0.37, cursor: anchor) < ScopedWheelScroll.localIdleRequired,
       "a local move 0.5 s before the click is still inside the 1.5 s idle")
expect(idle(at: 101.0, mouse: 0.97, cursor: anchor) >= ScopedWheelScroll.localIdleRequired,
       "that move allows the wheel 1.5 s after it, not 1.5 s after the click")

// P3-1: a popup click at the pointer, then a horizontal swipe 0.3 s later. The opening passes on the
// masked click. Once the warp has moved the pointer off the click, the mask tests the lease's home,
// so the continuations (cached and reprobed) pass too: no refusal, no warp home, no reopening.
do {
    let clicked = Rig()
    clicked.now = 500.3
    AppShareOwnHID.record(userMouseAt: 490, from: 500, to: 500.06, at: home)
    clicked.idleAt = { cursor in
        idle(at: clicked.now, mouse: clicked.now - 500.03, cursor: cursor ?? clicked.pointer)
    }
    var clickedSession = ScopedWheelSession()
    clicked.post(10, session: &clickedSession)
    clicked.now += 0.1
    clicked.post(10, session: &clickedSession)
    clicked.now += 0.25
    clicked.post(10, session: &clickedSession)
    expect(clicked.posts.count == 3 && clicked.warps == [anchor] && !isIdle(clickedSession)
           && !clicked.logs.contains(ScopedWheelScroll.refusalLine("localInput")),
           "a swipe 0.3 s after a popup click keeps one lease: the parked mask tests the lease's home")
    expect(clicked.idleCursors.count == 5 && clicked.idleCursors[0] == nil && clicked.idleCursors[1] == nil
           && clicked.idleCursors[2...].allSatisfy { $0 == home },
           "the opening reads the live cursor and every parked read (gate and recheck) passes the home")
    let unparked = Rig()
    unparked.now = 500.3
    unparked.idleAt = { cursor in
        idle(at: unparked.now, mouse: unparked.now - 500.03, cursor: cursor ?? unparked.pointer)
    }
    var unparkedSession = ScopedWheelSession()
    unparked.pointer = CGPoint(x: home.x + 40, y: home.y)
    unparked.post(10, session: &unparkedSession)
    expect(unparked.posts.isEmpty && unparked.logs.contains(ScopedWheelScroll.refusalLine("localInput")),
           "with the pointer off the click before any lease, the click is local input")
}

// Inspect the event without posting to WindowServer.
do {
    let point = CGPoint(x: 127.5, y: 89.25)
    let flags = CGEventFlags.maskShift
    let wheel = ScopedWheelScroll.PostedWheel(wheel1: -7, wheel2: 23, scrollPhase: 2,
                                             momentumPhase: 3, continuous: 1, flagsRaw: flags.rawValue)
    var sent = 0
    var windowFields: [CGEventField: Int64] = [:]
    // CoreGraphics reads both window fields as zero on an unposted wheel.
    let setWindowField: (CGEvent, CGEventField, Int64) -> Void = { _, field, value in
        windowFields[field] = value
    }
    let send: (CGEvent, CGEventTapLocation) -> Void = { event, tap in
        sent += 1
        expect(tap == .cgSessionEventTap && event.type == .scrollWheel, "the poster sends a session wheel")
        expect(event.location == point && event.flags == flags, "the wheel keeps the requested location and flags")
        let fields: [(CGEventField, Int64)] = [
            (.scrollWheelEventIsContinuous, 1),
            (.scrollWheelEventPointDeltaAxis1, -7),
            (.scrollWheelEventPointDeltaAxis2, 23),
            (.scrollWheelEventScrollPhase, 2),
            (.scrollWheelEventMomentumPhase, 3),
        ]
        for (field, value) in fields {
            expect(event.getIntegerValueField(field) == value, "the posted wheel preserves field \(field)")
        }
    }
    expect(ScopedWheelPoster.post(wheel, at: point, windowID: windowID, source: nil,
                                 setWindowField: setWindowField, send: send) && sent == 1,
           "valid wheel dispatches once")
    expect(windowFields == [.mouseEventWindowUnderMousePointer: Int64(windowID),
                            .mouseEventWindowUnderMousePointerThatCanHandleThisEvent: Int64(windowID)],
           "the poster requests both window fields before dispatch")

    let invalidTargets: [(CGPoint, CGWindowID)] = [
        (point, 0), (CGPoint(x: CGFloat.nan, y: point.y), windowID),
        (CGPoint(x: point.x, y: CGFloat.infinity), windowID),
    ]
    for (target, id) in invalidTargets {
        expect(!ScopedWheelPoster.post(wheel, at: target, windowID: id, source: nil, send: send) && sent == 1,
               "invalid wheel target refuses without dispatch")
    }
}

// The session tap delivers scoped wheels without advancing the HID scroll clock.
do {
    let rig = Rig()
    var session = ScopedWheelSession()
    let io = rig.io()
    var hidScrollAt = 150.0
    var sessionScrollAt = 150.0
    var posts = 0
    io.localIdle = { cursor in idle(at: rig.now, mouse: 9, cursor: cursor, scroll: rig.now - hidScrollAt) }
    io.post = { wheel, point in
        ScopedWheelPoster.post(wheel, at: point, windowID: windowID, source: nil, send: { _, tap in
            posts += 1
            sessionScrollAt = rig.now + 0.0064
            if tap == .cghidEventTap { hidScrollAt = sessionScrollAt }
        })
    }

    rig.now = 200
    session.horizontal(points: 10, anchor: anchor, windowID: windowID, io: io)
    rig.now = 200.01
    session.horizontal(points: 10, anchor: anchor, windowID: windowID, io: io)
    expect(posts == 2 && abs(sessionScrollAt - 200.0164) < 0.000001 && rig.logs.allSatisfy { !$0.contains("localInput") },
           "an own wheel dated 6.4 ms after dispatch lets the next 10 ms packet post")

    // Local or full-desktop HID input remains visible between scoped posts.
    hidScrollAt = 200.018
    rig.now = 200.02
    session.horizontal(points: 10, anchor: anchor, windowID: windowID, io: io)
    expect(posts == 2 && rig.logs.contains(ScopedWheelScroll.refusalLine("localInput")) && isIdle(session),
           "a later HID scroll 2 ms before the next packet refuses and ends the lease")
    expect(idle(at: 201.517, mouse: 9, cursor: home, scroll: 201.517 - hidScrollAt) < ScopedWheelScroll.localIdleRequired
           && idle(at: 201.519, mouse: 9, cursor: home, scroll: 201.519 - hidScrollAt) >= ScopedWheelScroll.localIdleRequired,
           "a local wheel clears 1.5 s after its own HID date")
}
expect(idle(at: 300, mouse: 9, cursor: anchor, key: 0.2) < ScopedWheelScroll.localIdleRequired,
       "a recent key counts as local input")
for ns in expectedGestures {
    let cg = CGEventType(rawValue: UInt32(ns.rawValue))!
    expect(idle(at: 300, mouse: 9, cursor: anchor, gesture: (cg, 0.2)) < ScopedWheelScroll.localIdleRequired,
           "recent gesture event \(ns.rawValue) counts as local input")
}
expect(ScopedWheelScroll.isForeignPointer(.scrollWheel) && ScopedWheelScroll.isForeignPointer(.mouseMoved)
       && ScopedWheelScroll.isForeignPointer(.leftMouseDown) && !ScopedWheelScroll.isForeignPointer(.keyDown)
       && !ScopedWheelScroll.isForeignPointer(.flagsChanged),
       "a full-desktop pointer or scroll post is foreign and a key is not")

func protect(_ node: String) -> ScopedWheelHit.Protection {
    node == "web" ? .open(role: "AXWebArea") : .open(role: "AXGroup")
}
func walk(_ nodes: [String: String], protection: @escaping (String) -> ScopedWheelHit.Protection,
          expired: @escaping () -> Bool = { false }, pidMatches: @escaping (String) -> Bool? = { _ in true }) -> ScopedWheelScroll.Hit {
    ScopedWheelHit.classify(from: "leaf", isWindow: { $0 == "window" },
                            parent: { nodes[$0] },
                            pidMatches: pidMatches,
                            protection: protection,
                            expired: expired)
}
let chain = ["leaf": "web", "web": "window"]
expect(walk(chain, protection: protect) == .web, "a web ancestor is web content")
expect(walk(chain, protection: { $0 == "window" ? .protected : protect($0) }) == .native,
       "protection on an ancestor is native")
expect(walk(chain, protection: { $0 == "web" ? .indeterminate : protect($0) }) == .indeterminate,
       "an unreadable protection attribute is indeterminate")
expect(walk(chain, protection: protect, expired: { true }) == .indeterminate,
       "a probe that is already expired is indeterminate")
var walkSteps = 0
let midWalk = ScopedWheelHit.classify(from: "leaf", isWindow: { $0 == "window" },
                                      parent: { chain[$0] },
                                      pidMatches: { _ in true },
                                      protection: protect,
                                      expired: {
                                          walkSteps += 1
                                          return walkSteps > 1
                                      })
expect(midWalk == .indeterminate, "a probe that expires during the ancestor walk is indeterminate")
var protectedTicks = 0
let lateProtected = ScopedWheelHit.classify(from: "leaf", isWindow: { $0 == "window" },
                                            parent: { chain[$0] },
                                            pidMatches: { _ in true },
                                            protection: { _ in
                                                protectedTicks += 1
                                                return .protected
                                            },
                                            expired: { protectedTicks > 0 })
expect(lateProtected == .indeterminate, "a protection read that finishes past the deadline is indeterminate")
var openTicks = 0
let lateOpen = ScopedWheelHit.classify(from: "window", isWindow: { $0 == "window" },
                                       parent: { _ in nil },
                                       pidMatches: { _ in true },
                                       protection: { _ in .open(role: "AXWebArea") },
                                       expired: {
                                           openTicks += 1
                                           return openTicks == 2
                                       })
expect(lateOpen == .indeterminate, "a role read that finishes past the deadline is indeterminate")
var ownerTicks = 0
let lateOwner = ScopedWheelHit.classify(from: "leaf", isWindow: { _ in false },
                                        parent: { $0 == "leaf" ? "next" : nil },
                                        pidMatches: { _ in false },
                                        protection: { _ in .open(role: "AXGroup") },
                                        expired: {
                                            ownerTicks += 1
                                            return ownerTicks == 4
                                        })
expect(lateOwner == .indeterminate, "a pid read that finishes past the deadline is indeterminate")
expect(ScopedWheelHit.interpretProtection(role: .text("AXTextField"), subrole: .text("AXSecureTextField"), content: .missing) == .protected,
       "a secure text field is protected")
expect(ScopedWheelHit.interpretProtection(role: .text("AXGroup"), subrole: .missing, content: .flag(true)) == .protected,
       "AXProtectedContent protects the node")
expect(ScopedWheelHit.interpretProtection(role: .unreadable, subrole: .missing, content: .missing) == .indeterminate,
       "an unreadable role is indeterminate")
expect(ScopedWheelHit.interpretProtection(role: .text("AXGroup"), subrole: .missing, content: .unreadable) == .indeterminate,
       "an unreadable protected-content attribute is indeterminate")
expect(ScopedWheelHit.interpretProtection(role: .text("AXGroup"), subrole: .missing, content: .missing) == .open(role: "AXGroup"),
       "a missing subrole and missing protected content are open")

var timeouts: [Float] = []
let copied: String? = ScopedWheelHit.withMessagingTimeout(0.02, set: { value in
    timeouts.append(value)
    return .success
}) { "hit" }
expect(copied == "hit" && timeouts == [0.02, ScopedWheelHit.systemTimeout], "a short read restores the 0.05 system timeout")
timeouts = []
let capped: String? = ScopedWheelHit.withMessagingTimeout(1, set: { value in
    timeouts.append(value)
    return .success
}) { "hit" }
expect(capped == "hit" && timeouts == [ScopedWheelHit.systemTimeout, ScopedWheelHit.systemTimeout],
       "a read is capped at the 0.05 system timeout")
timeouts = []
let missed: String? = ScopedWheelHit.withMessagingTimeout(0.05, set: { value in
    timeouts.append(value)
    return .success
}) { nil }
expect(missed == nil && timeouts == [0.05, ScopedWheelHit.systemTimeout], "a failed copy still restores 0.05")
timeouts = []
let refusedTimeout: String? = ScopedWheelHit.withMessagingTimeout(0, set: { value in
    timeouts.append(value)
    return .success
}) { "no" }
expect(refusedTimeout == nil && timeouts.isEmpty, "a non-positive timeout does not change the default")
expect(ScopedWheelHit.systemTimeout == 0.05, "the popup and the divider keep a 0.05 system timeout")
expect(!ScopedWheelPoster.warp(to: CGPoint(x: CGFloat.nan, y: 1), source: nil), "a non-finite warp returns false")
expect(ScopedWheelScroll.probeBudget == 0.05, "the whole hit probe shares a 50 ms budget")

let actions = (try? String(contentsOfFile: "Sources/SillHost/ScopedAXActions.swift", encoding: .utf8)) ?? ""
// c4ccd232 replaced the parked lease with a phased pixel wheel. began and momentumEnded end the
// stroke. ended and momentumBegan only finish the current phase, so inertia can follow.
expect(actions.contains("""
    func scrollBoundary(_ phase: ScrollPhase) {
        switch phase {
        case .began:
            endStroke()
            wheel.phase = .scroll
        case .ended:
            finishWheelPhase()
            wheel.phase = .idle
        case .momentumBegan:
            finishWheelPhase()
            wheel.phase = .momentum
        case .momentumEnded:
            endStroke()
        }
    }
"""),
       "scrollBoundary ends the stroke on began and momentumEnded and phases the pixel wheel")
expect(!actions.contains("releaseWheel(why: \"anchor\")"), "a moved anchor does not release the lease")
expect(actions.contains("} else if wheelSearch.takeRetry(dx: dx, dy: dy) {"),
       "only a horizontal retry resolves the horizontal search again")
expect(actions.contains("defer { verticalTarget = vertical }"), "a horizontal retry keeps the vertical target")
expect(actions.contains("guard started, let anchor else { return nil }")
       && actions.contains("case .idle: return nil")
       && actions.contains("guard let ending = wheel.finish(), postPointerEvents, let wheelSource,"),
       "an idle release builds no wheel IO")
expect(actions.contains("""
    func endStroke() {
        pendingPopupRetry?.cancel()
        pendingPopupRetry = nil
        releaseWheel()
        resetScrollTargets()
    }
""") && actions.contains("""
    func releaseWheel(why: String = "stop") {
        finishWheelPhase()
        wheel = WheelGesture()
    }
""") && actions.contains("private var remainder = CGPoint.zero"),
       "ending the stroke clears the wheel remainder")
expect(!actions.contains("menuBarHeight"), "the wheel IO has no menu-bar height")
expect(actions.contains("ScopedWheelSearch.walkTargets(") && actions.contains("wheelSearch.finishWalk("),
       "ScopedAXActions delegates target walking to the tested ScopedWheelSearch helper")
expect(actions.contains("let point = wheel.anchor ?? requestedPoint")
       && actions.contains("pointerRefusal(window, at: point,")
       && actions.contains("ScopedWheelPoster.post($0, at: point, windowID: windowID, pid: pid, source: wheelSource)")
       && actions.contains("ScopedWheelPoster.post(ending.wheel, at: ending.point, windowID: windowID, pid: pid, source: wheelSource)")
       && !actions.contains("postingAt"),
       "the pixel wheel probes and posts the same resolved anchor")
expect(actions.contains("ScopedPanelPointer.canPlacePointer(localIdle: ScopedWheelHit.localIdle(),")
       && !actions.contains("localIdle(cursor:"),
       "the panel pixel wheel checks local idle on the live cursor")
expect(actions.contains("        case .failed:\n            bar = .failed\n        case .value(let element):"),
       "a failed horizontal bar read still reads the page action, as 7a997e2b did")
let injector = (try? String(contentsOfFile: "Sources/SillHost/InputInjector.swift", encoding: .utf8)) ?? ""
expect(!injector.contains("AppShareOwnHID"), "a full-desktop post does not stamp the idle clock")
let selfTest = (try? String(contentsOfFile: "Sources/SillHost/VirtualDisplaySelfTest.swift", encoding: .utf8)) ?? ""
expect(!selfTest.contains("AppShareOwnHID"), "the virtual-display self-test does not stamp the idle clock")
let hitSource = (try? String(contentsOfFile: "Sources/SillHost/ScopedWheelHit.swift", encoding: .utf8)) ?? ""
expect(hitSource.contains("CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: type)"),
       "local idle reads the HID clock that excludes session-tap wheels")
expect(hitSource.contains("defer { _ = set(systemTimeout) }"), "the messaging timeout is put back to 0.05")
expect(hitSource.contains("cursor: cursor ?? CGEvent(source: nil)?.location)"),
       "local idle reads the live cursor only when the session passes no mask cursor")
expect(hitSource.contains("if expired(deadline) { return .unreadable }"), "a copy that finishes past the deadline is unreadable")
expect(!hitSource.contains("func role("), "protection returns the role it already read")
expect(hitSource.contains("AXUIElementSetMessagingTimeout(system, 0.05)") == false, "the wheel does not leave the system timeout at 0")
expect(actions.contains("AXUIElementSetMessagingTimeout(system, 0.05)"), "the popup sets the system-wide timeout to 0.05")
let divider = (try? String(contentsOfFile: "Sources/SillHost/ScopedDividerDriver.swift", encoding: .utf8)) ?? ""
expect(divider.contains("AXUIElementSetMessagingTimeout(systemWide, 0.05)"), "the divider sets the system-wide timeout to 0.05 at init")

if failures == 0 {
    print("ok")
} else {
    print("\(failures) failed")
}
exit(failures == 0 ? 0 : 1)
