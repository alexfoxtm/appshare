import CoreGraphics
import Foundation

// Checks SettingsWindowFit (Sources/SillMenuBar/SettingsWindowFit.swift; issue #59,
// docs/settings-window-plan.md): how tall Sill's Settings window may be on a screen, and where it
// goes when Sill changes its size. Compiled alone with swiftc (CoreGraphics only), build.sh:
//   swiftc -O Sources/SillMenuBar/SettingsWindowFit.swift Tests/checks/settings-window/main.swift
// First the cases the issue raises, then seeded random screens, chromes and frames against the
// rules' properties.

typealias Fit = SettingsWindowFit
var checks = 0, failures = 0
func check(_ ok: Bool, _ what: @autoclosure () -> String, line: Int = #line) {
    checks += 1
    if !ok { failures += 1; print("FAIL line \(line): \(what())") }
}
func same(_ got: CGFloat, _ want: CGFloat, _ what: String, line: Int = #line) {
    check(got == want, "\(what): got \(got), want \(want)", line: line)
}
func same(_ got: CGRect, _ want: CGRect, _ what: String, line: Int = #line) {
    check(got == want, "\(what): got \(got), want \(want)", line: line)
}
func same(_ got: CGSize, _ want: CGSize, _ what: String, line: Int = #line) {
    check(got == want, "\(what): got \(got), want \(want)", line: line)
}

let m = Fit.margin
same(m, 12, "the margin")
same(Fit.minimumContent, 200, "the least a pane is given")

// The fixed window (SettingsWindowFit): every tab shows in the same content size, and the height
// never follows a pane's Form, only the screen cap on a screen too short for it.
same(Fit.contentWidth, 720, "AppShare's pane width")
same(Fit.contentHeight, 560, "the fixed pane height")
same(Fit.sidebarWidth, 200, "the sidebar's width")
same(Fit.contentSize, CGSize(width: 720, height: 560), "the fixed content")
same(Fit.fittedContentHeight(limit: 845), 560, "a roomy screen: the fixed height")
same(Fit.fittedContentHeight(limit: 560), 560, "exactly the fixed height")
same(Fit.fittedContentHeight(limit: 400), 400, "a short screen: all it allows")
same(Fit.fittedContentHeight(limit: Fit.minimumContent), Fit.minimumContent, "the least")
for limit in [CGFloat(0), 200, 300, 496, 596, 775, 845, 1032, 1311, 10_000] {
    check(Fit.fittedContentHeight(limit: limit) <= limit, "never more than the screen's limit \(limit)")
    check(Fit.fittedContentHeight(limit: limit) <= Fit.contentHeight, "never more than the fixed height: \(limit)")
    check(Fit.fittedContentHeight(limit: limit) == min(Fit.contentHeight, limit), "the fixed height or the limit, whichever is less: \(limit)")
}
check(Fit.fittedContentHeight(limit: 845) == Fit.fittedContentHeight(limit: 1311),
      "the same size on every screen that can show it, whatever a pane wants")

// Positive path: a first launch, discovery, live capture proof, then local pairing.
typealias Checklist = PermissionChecklist
var permissionsState = Checklist(clipboardEnabled: true, automation: .denied)
check(Checklist.shouldOnboard(firstUse: true, resume: false, synthetic: false, settingsVisible: false),
      "First use opens the guide regardless of preflight")
check(permissionsState.viewingStep(captureVerified: false) == .discovery, "Start with discovery")
permissionsState.network = .discoverable
check(permissionsState.viewingStep(captureVerified: false) == .capture, "Discovery leads to Screen Recording")
check(!permissionsState.offersRelaunch(returnedFromScreenSetup: false), "No relaunch before a setup attempt")
check(permissionsState.offersRelaunch(returnedFromScreenSetup: true), "Returning without access offers relaunch")
check(Checklist.shouldOnboard(firstUse: false, resume: true, synthetic: false, settingsVisible: false),
      "An explicit setup relaunch returns to Permissions")
permissionsState.screenRecording = true
check(!permissionsState.offersRelaunch(returnedFromScreenSetup: true), "Effective access hides relaunch")
check(permissionsState.viewingStep(captureVerified: false) == .capture, "Preflight alone is not proof")
check(permissionsState.viewingStep(captureVerified: true) == .pair,
      "Pairing needs no Accessibility, clipboard or Automation")

// Regression: no stale readiness or automatic window on dismissal, denial or network churn.
check(!Checklist.shouldOnboard(firstUse: false, resume: false, synthetic: false, settingsVisible: false),
      "Closing or skipping setup stays dismissed on ordinary launch")
check(!Checklist.shouldOnboard(firstUse: true, resume: true, synthetic: true, settingsVisible: false),
      "Synthetic host never onboards")
check(!Checklist.shouldOnboard(firstUse: true, resume: true, synthetic: false, settingsVisible: true),
      "An open Settings window stays on its current tab")
check(permissionsState.viewingStep(captureVerified: false) == .capture, "Expired proof returns to Check Access")
permissionsState.screenRecording = false
check(permissionsState.viewingStep(captureVerified: true) == .capture, "Lost effective access wins over prior proof")
permissionsState.screenRecording = true
for network in [Checklist.Network.checking, .unavailable, .failed, .firewall, .hostUnavailable] {
    permissionsState.network = network
    check(permissionsState.viewingStep(captureVerified: true) == .discovery && !network.guidance.isEmpty,
          "Unconfirmed discovery needs recovery even after capture proof: \(network)")
}
check(
    PermissionStep.allCases.map(\.settingsURL) == [
        "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
        "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
        "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork",
        "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard",
        "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation",
        "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders",
        "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
    ],
    "Each action has an exact Privacy & Security destination"
)

// The Settings window's title bar alone: the window is a sidebar beside a pane, with no toolbar.
// 28 pt, as the running app measures it (-SillSettingsAfter's "chrome"); the toolbar check measures
// its own window rather than assuming this.
let chrome: CGFloat = Fit.titleBarHeight
// The fixed window's frame with that title bar: the same for every tab.
same(Fit.frameSize(chrome: chrome), CGSize(width: 720, height: 588), "the fixed frame")
/// The window's height for a screen limit: the fixed pane height or the screen's cap, plus the title bar.
func windowHeight(_ limit: CGFloat) -> CGFloat { Fit.fittedContentHeight(limit: limit) + chrome }

// MARK: The cases

// A 14-inch MacBook Pro at its default scaling, 1,512 × 982 pt: 949 under macOS 27's 33-pt menu bar
// (this Mac), the Dock hidden. Every tab gets the fixed height; the limit only caps it.
let mbp = CGRect(x: 0, y: 0, width: 1512, height: 949)
let mbpLimit = Fit.contentLimit(visible: mbp, chrome: chrome)
same(mbpLimit, 949 - 28 - 24, "14-inch, default scaling, no Dock")
same(Fit.fittedContentHeight(limit: mbpLimit), 560, "every tab gets the fixed height on a 14-inch")
same(windowHeight(mbpLimit), 588, "so the window is 588 pt")

// The same with a Dock at the bottom taking 70 pt.
let mbpDock = CGRect(x: 0, y: 70, width: 1512, height: 879)
let mbpDockLimit = Fit.contentLimit(visible: mbpDock, chrome: chrome)
same(mbpDockLimit, 879 - 28 - 24, "14-inch, default scaling, Dock")
same(Fit.fittedContentHeight(limit: mbpDockLimit), 560, "the fixed height above the Dock too")

// The scalings with larger text: 1,352 × 878, 1,147 × 745 and 1,024 × 665 pt, the 33-pt menu bar,
// with and without the Dock.
for (screen, noDock, dock) in [(878.0, 793.0, 723.0), (745.0, 660.0, 590.0), (665.0, 580.0, 510.0)] as [(CGFloat, CGFloat, CGFloat)] {
    let v = CGRect(x: 0, y: 0, width: 1024, height: screen - 33)
    same(Fit.contentLimit(visible: v, chrome: chrome), noDock, "larger text, \(screen) pt tall, no Dock")
    same(Fit.fittedContentHeight(limit: Fit.contentLimit(visible: v, chrome: chrome)), 560, "larger text, \(screen) pt tall, no Dock: the fixed height")
    let d = CGRect(x: 0, y: 70, width: 1024, height: screen - 33 - 70)
    same(Fit.contentLimit(visible: d, chrome: chrome), dock, "larger text, \(screen) pt tall, Dock")
}
// The smallest, 1,024 × 665 with the Dock: the one real scaling too short for the fixed height. The
// cap wins there, and it is the same for every tab.
let small = CGRect(x: 0, y: 70, width: 1024, height: 665 - 33 - 70)
same(Fit.contentLimit(visible: small, chrome: chrome), 510, "the smallest screen's limit")
same(Fit.fittedContentHeight(limit: Fit.contentLimit(visible: small, chrome: chrome)), 510, "the smallest screen gives every tab 510")

// More Space, 1,800 × 1,169: the fixed height with room to spare.
let moreSpace = Fit.contentLimit(visible: CGRect(x: 0, y: 0, width: 1800, height: 1169 - 33), chrome: chrome)
let moreSpaceDock = Fit.contentLimit(visible: CGRect(x: 0, y: 70, width: 1800, height: 1169 - 33 - 70), chrome: chrome)
same(moreSpace, 1084, "More Space, no Dock")
same(moreSpaceDock, 1014, "More Space, Dock")
for limit in [moreSpace, moreSpaceDock] { same(Fit.fittedContentHeight(limit: limit), 560, "More Space: the fixed height (\(limit) allowed)") }

// An external 4K display, as the main screen: looking like 1,920 × 1,080 (a 25-pt menu bar), with and
// without the Dock, and like 2,560 × 1,440.
same(Fit.contentLimit(visible: CGRect(x: 0, y: 0, width: 1920, height: 1055), chrome: chrome), 1003, "4K at 1,920 × 1,080")
same(Fit.contentLimit(visible: CGRect(x: 0, y: 70, width: 1920, height: 985), chrome: chrome), 933, "4K at 1,920 × 1,080, Dock")
let k4 = Fit.contentLimit(visible: CGRect(x: 0, y: 0, width: 2560, height: 1415), chrome: chrome)
same(k4, 1363, "4K at 2,560 × 1,440")
for limit in [mbpLimit, mbpDockLimit, moreSpace, moreSpaceDock, k4] {
    same(Fit.fittedContentHeight(limit: limit), 560, "the same fixed height on every screen with room: \(limit)")
}

// That 4K display above the laptop, its own origin: the limit and the move use its own frame.
let above = CGRect(x: -200, y: 982, width: 2560, height: 1415)
same(Fit.contentLimit(visible: above, chrome: chrome), 1363, "a screen above the laptop: its own height")
same(Fit.placed(CGRect(x: 800, y: 1500, width: 720, height: 1063), in: above),
     CGRect(x: 800, y: 2397 - 12 - 1063, width: 720, height: 1063), "a window whose top is above that screen's: moved down")
same(Fit.placed(CGRect(x: 800, y: 900, width: 720, height: 1063), in: above),
     CGRect(x: 800, y: 982 + 12, width: 720, height: 1063), "a window reaching below that screen: moved up onto it")
// Beside it, to the right of the laptop and lower.
let beside = CGRect(x: 1512, y: -300, width: 1920, height: 1055)
same(Fit.placed(CGRect(x: 1700, y: -500, width: 720, height: 925), in: beside),
     CGRect(x: 1700, y: -300 + 12, width: 720, height: 925), "a screen beside and lower: moved up within it")

// A fractional visible height (a scaled mode can give one): whole points, rounded down.
same(Fit.contentLimit(visible: CGRect(x: 0, y: 0, width: 1800, height: 1136.5), chrome: chrome), 1084, "whole points")

// A screen too short for the fixed height: the cap wins, the same for every tab, and the window's
// top stays reachable.
let tiny = CGRect(x: 0, y: 0, width: 800, height: 250)
same(Fit.contentLimit(visible: tiny, chrome: chrome), 200, "a tiny screen still gets 200 pt")
same(Fit.fittedContentHeight(limit: Fit.contentLimit(visible: tiny, chrome: chrome)), 200, "a tiny screen: the cap for every tab")
same(Fit.placed(CGRect(x: 100, y: -100, width: 720, height: 280), in: tiny),
     CGRect(x: 68, y: 250 - 280, width: 720, height: 280), "taller than the screen: its top at the top, 12 pt inside the 800-pt width")
same(Fit.placed(CGRect(x: 100, y: 50, width: 720, height: 280), in: tiny),
     CGRect(x: 68, y: 250 - 280, width: 720, height: 280), "taller than the screen, its top below the top: moved up to it")

// MARK: Where the window goes

// Inside the visible frame: left alone, also within the margin of an edge.
let inside = CGRect(x: 300, y: 100, width: 720, height: 600)
same(Fit.placed(inside, in: mbp), inside, "inside: unchanged")
same(Fit.placed(CGRect(x: 300, y: 5, width: 720, height: 600), in: mbp),
     CGRect(x: 300, y: 5, width: 720, height: 600), "inside, 5 pt over the bottom: unchanged")
same(Fit.placed(CGRect(x: 300, y: 300, width: 720, height: 640), in: mbp),
     CGRect(x: 300, y: 300, width: 720, height: 640), "inside, its top 9 pt under the menu bar: unchanged")
same(Fit.placed(CGRect(x: 300, y: 0, width: 720, height: 949), in: mbp),
     CGRect(x: 300, y: 0, width: 720, height: 949), "exactly the visible frame: unchanged")
// Partly off the screen below (a pane grown, or a frame saved by a version before the cap).
same(Fit.placed(CGRect(x: 300, y: -150, width: 720, height: 925), in: mbp),
     CGRect(x: 300, y: 12, width: 720, height: 925), "partly below the screen: up to 12 pt over its bottom")
same(Fit.placed(CGRect(x: 300, y: 40, width: 720, height: 826), in: mbpDock),
     CGRect(x: 300, y: 82, width: 720, height: 826), "partly under the Dock: up to 12 pt over it")
// No room for the margin: as far up as keeps the top inside.
same(Fit.placed(CGRect(x: 300, y: -5, width: 720, height: 940), in: mbp),
     CGRect(x: 300, y: 9, width: 720, height: 940), "940 pt in 949: its top at the top")
// Above the visible frame (moved from a taller screen): down to 12 pt under the menu bar, or as far
// as keeps the bottom inside.
same(Fit.placed(CGRect(x: 300, y: 100, width: 720, height: 925), in: mbp),
     CGRect(x: 300, y: 12, width: 720, height: 925), "its top above the screen's: down to 12 pt under it")
same(Fit.placed(CGRect(x: 300, y: 20, width: 720, height: 940), in: mbp),
     CGRect(x: 300, y: 0, width: 720, height: 940), "940 pt in 949, its top above: its bottom at the bottom")
// Sideways: a display change can leave it partly off the screen, so it is moved back in, never
// resized (a window fully across is left where it is).
same(Fit.placed(CGRect(x: 300, y: 100, width: 720, height: 600), in: mbp),
     CGRect(x: 300, y: 100, width: 720, height: 600), "across: unchanged")
same(Fit.placed(CGRect(x: 1300, y: -100, width: 720, height: 600), in: mbp),
     CGRect(x: 780, y: 12, width: 720, height: 600), "partly off to the right: up and left, 12 pt inside")
same(Fit.placed(CGRect(x: -400, y: 500, width: 720, height: 600), in: mbp),
     CGRect(x: 12, y: 349 - 12, width: 720, height: 600), "partly off to the left: down and right, 12 pt inside")
same(Fit.placed(CGRect(x: -100, y: 100, width: 900, height: 600), in: CGRect(x: 0, y: 0, width: 800, height: 800)),
     CGRect(x: 0, y: 100, width: 900, height: 600), "wider than the screen: its leading edge on the screen's")

// MARK: The screen

let laptop = Fit.Screen(visible: mbp, sillVirtual: false)
let external = Fit.Screen(visible: above, sillVirtual: false)
let sillVirtual = Fit.Screen(visible: CGRect(x: 4000, y: 0, width: 1920, height: 1200), sillVirtual: true)
check(Fit.screenIndex(windowOn: 0, screens: [laptop, sillVirtual]) == 0, "on the laptop: the laptop")
check(Fit.screenIndex(windowOn: 1, screens: [laptop, external]) == 1, "on an external display: that display")
check(Fit.screenIndex(windowOn: 1, screens: [laptop, sillVirtual]) == 0, "on Sill's virtual display: the first other screen")
check(Fit.screenIndex(windowOn: nil, screens: [laptop, sillVirtual]) == 0, "on no screen: the first")
check(Fit.screenIndex(windowOn: 0, screens: [sillVirtual, external, laptop]) == 1, "the virtual display listed first: never it")
check(Fit.screenIndex(windowOn: nil, screens: [sillVirtual, laptop]) == 1, "on no screen, the virtual display first: the next")
check(Fit.screenIndex(windowOn: 7, screens: [laptop, external]) == 0, "an index no screen has: the first")
check(Fit.screenIndex(windowOn: -1, screens: [laptop]) == 0, "a negative index: the first")
check(Fit.screenIndex(windowOn: 0, screens: [sillVirtual]) == nil, "only the virtual display: none")
check(Fit.screenIndex(windowOn: nil, screens: []) == nil, "no screen: none")

// MARK: The test height (-SillTestScreenHeight)

same(Fit.visible(mbp, testHeight: 700), CGRect(x: 0, y: 249, width: 1512, height: 700), "700 pt: the top 700 of the visible frame")
same(Fit.contentLimit(visible: Fit.visible(mbp, testHeight: 700), chrome: chrome), 648, "700 pt: the limit")
same(Fit.visible(mbpDock, testHeight: 700), CGRect(x: 0, y: 249, width: 1512, height: 700), "with the Dock: still the top 700")
same(Fit.visible(above, testHeight: 700), CGRect(x: -200, y: 1697, width: 2560, height: 700), "another screen: its own top")
same(Fit.visible(mbp, testHeight: nil), mbp, "no test")
same(Fit.visible(mbp, testHeight: 0), mbp, "0: no test")
same(Fit.visible(mbp, testHeight: -5), mbp, "negative: no test")
same(Fit.visible(mbp, testHeight: 949), mbp, "the screen's own height: no test")
same(Fit.visible(mbp, testHeight: 2000), mbp, "taller than the screen: no test")

// MARK: Random screens, chromes and frames

/// A fixed sequence (SplitMix64), so a failure comes back the same.
struct Seeded {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func int(_ range: ClosedRange<Int>) -> Int { range.lowerBound + Int(next() % UInt64(range.count)) }
    /// Whole or half points in `range`.
    mutating func half(_ range: ClosedRange<Int>) -> CGFloat { CGFloat(int((range.lowerBound * 2)...(range.upperBound * 2))) / 2 }
}

var rng = Seeded(state: 59)
var capped = 0, moved = 0, kept = 0
for _ in 0..<20_000 {
    let visible = CGRect(x: rng.half(-3000...3000), y: rng.half(-2000...2000), width: rng.half(800...6000), height: rng.half(150...3000))
    let ch = rng.half(28...140)
    let limit = Fit.contentLimit(visible: visible, chrome: ch)
    check(limit == limit.rounded(.down), "whole points: \(limit) for \(visible), chrome \(ch)")
    check(limit >= Fit.minimumContent, "never under the least: \(limit)")
    let room = visible.height - ch - 2 * m
    if room >= Fit.minimumContent {
        check(limit + ch + 2 * m <= visible.height, "fits with its margins: \(limit) + \(ch) in \(visible.height)")
        check(limit + ch + 2 * m > visible.height - 1, "uses the room to within a point: \(limit) + \(ch) in \(visible.height)")
    } else {
        check(limit == Fit.minimumContent, "too short a screen gives the least: \(limit) for \(visible.height), chrome \(ch)")
    }
    // The fixed height every tab shows in: never more than the pane's limit, and the margins hold
    // whenever the screen leaves room for them.
    let fixed = Fit.fittedContentHeight(limit: limit)
    check(fixed == min(Fit.contentHeight, limit), "the fixed height or the limit: \(fixed) for \(limit)")
    if room >= Fit.minimumContent {
        check(fixed + ch + 2 * m <= visible.height, "the fixed window keeps its margins: \(fixed) + \(ch) in \(visible.height)")
    }
    let taller = CGRect(x: visible.minX, y: visible.minY, width: visible.width, height: visible.height + rng.half(0...400))
    check(Fit.contentLimit(visible: taller, chrome: ch) >= limit, "a taller screen never gives less")
    check(Fit.contentLimit(visible: visible, chrome: ch + rng.half(0...60)) <= limit, "more chrome never gives more")

    // A window whose pane is capped by that limit, anywhere around the screen.
    let pane = rng.half(100...2600)
    let h = min(pane, limit) + ch
    if pane > limit { capped += 1 }
    let frame = CGRect(x: rng.half(-4000...6000), y: visible.minY + rng.half(-2500...2500), width: 720, height: h)
    let p = Fit.placed(frame, in: visible)
    check(p.size == frame.size, "never resized: \(frame) → \(p)")
    let wasInsideX = frame.minX >= visible.minX && frame.maxX <= visible.maxX
    if wasInsideX {
        check(p.minX == frame.minX, "inside sideways: unchanged: \(frame) → \(p)")
    } else if frame.width <= visible.width {
        check(p.minX >= visible.minX && p.maxX <= visible.maxX, "moved sideways into the screen: \(frame) → \(p) in \(visible)")
    }
    check(Fit.placed(p, in: visible) == p, "placed twice is placed once: \(frame) in \(visible)")
    let wasInside = frame.minY >= visible.minY && frame.maxY <= visible.maxY
    if wasInside { check(p.minY == frame.minY, "inside vertically: unchanged: \(frame) in \(visible)"); kept += 1 } else { moved += 1 }
    if h <= visible.height {
        check(p.minY >= visible.minY && p.maxY <= visible.maxY, "a window that fits ends inside: \(frame) → \(p) in \(visible)")
        if !wasInside && h + m <= visible.height {
            if frame.minY < visible.minY { same(p.minY, visible.minY + m, "moved up to the margin: \(frame) in \(visible)") }
            if frame.maxY > visible.maxY && frame.minY >= visible.minY { same(p.maxY, visible.maxY - m, "moved down to the margin: \(frame) in \(visible)") }
        }
        if room >= Fit.minimumContent && !wasInside {
            check(p.minY >= visible.minY + m || p.maxY <= visible.maxY - m, "a capped window keeps a margin on the side it was moved from")
        }
    } else {
        same(p.maxY, visible.maxY, "taller than the screen: its top at the top: \(frame) in \(visible)")
    }

    // A screen list: never the virtual display, the window's own screen when it is a real one.
    let count = rng.int(0...4)
    let screens = (0..<count).map { _ in Fit.Screen(visible: visible, sillVirtual: rng.int(0...2) == 0) }
    let on: Int? = rng.int(0...5) == 0 ? nil : rng.int(-1...5)
    let index = Fit.screenIndex(windowOn: on, screens: screens)
    if let index {
        check(screens.indices.contains(index) && !screens[index].sillVirtual, "a real screen: \(index) of \(screens.map(\.sillVirtual))")
        if let on, screens.indices.contains(on), !screens[on].sillVirtual { check(index == on, "the window's own screen: \(on), got \(index)") }
        else { check(index == screens.firstIndex { !$0.sillVirtual }, "the first real screen: got \(index) of \(screens.map(\.sillVirtual))") }
    } else {
        check(screens.allSatisfy(\.sillVirtual), "none only when every screen is the virtual display: \(screens.map(\.sillVirtual))")
    }
    let test = rng.half(-100...3200)
    let tv = Fit.visible(visible, testHeight: test)
    if test > 0 && test < visible.height {
        same(tv.maxY, visible.maxY, "a test height keeps the top")
        same(tv.height, test, "a test height is that tall")
        check(tv.minX == visible.minX && tv.width == visible.width, "a test height keeps the width")
    } else {
        same(tv, visible, "no test")
    }
}
check(capped > 1_000 && moved > 1_000 && kept > 1_000, "the random runs reach every branch: \(capped) capped, \(moved) moved, \(kept) left alone")

print("settings-window: \(checks) checks, \(failures) failed")
exit(failures == 0 ? 0 : 1)
