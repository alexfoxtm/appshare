import CoreGraphics
import Foundation

private var fails = 0
private func check(_ name: String, _ ok: Bool) {
    if ok { print("ok  ", name) } else { fails += 1; print("FAIL", name) }
}

let safari = PickerCardItem(id: "w1", app: "Safari", title: "Inbox", kind: "window", detail: nil,
                            bundleID: "com.apple.Safari", appID: "app-safari", iconPNG: nil, virtualDesktop: nil)
var safariRefresh = safari
safariRefresh.id = "w1-next"
let notes = PickerCardItem(id: "w2", app: "Notes", title: "Draft", kind: "window", detail: "Minimized",
                           bundleID: "com.apple.Notes", appID: "app-notes", iconPNG: nil, virtualDesktop: nil)
let mailApp = PickerCardItem(id: "a1", app: "Mail", title: "", kind: "app", detail: nil,
                             bundleID: "com.apple.mail", appID: "app-mail", iconPNG: nil, virtualDesktop: nil)
let mailAgain = PickerCardItem(id: "a2", app: "Mail", title: "Re", kind: "app", detail: nil,
                               bundleID: "com.apple.mail", appID: "app-mail", iconPNG: nil, virtualDesktop: nil)
let reopen = PickerCardItem(id: "r1", app: "Mail", title: "", kind: "reopen", detail: "Closed · Open & share",
                            bundleID: "com.apple.mail", appID: nil, iconPNG: nil, virtualDesktop: nil)
let pages = PickerCardItem(id: "i1", app: "Pages", title: "", kind: "installed", detail: "Open & share",
                           bundleID: "com.apple.Pages", appID: nil, iconPNG: nil, virtualDesktop: nil)

check("refresh interval is 4 seconds", PickerCardMetrics.refreshInterval == 4)
let start = Date(timeIntervalSince1970: 1_700_000_000)
check("a hidden grid does not refresh",
      !PickerCardMetrics.shouldRefresh(visible: false, sceneActive: true, now: start, last: nil))
check("an inactive scene does not refresh",
      !PickerCardMetrics.shouldRefresh(visible: true, sceneActive: false, now: start, last: nil))
check("the first visible moment refreshes",
      PickerCardMetrics.shouldRefresh(visible: true, sceneActive: true, now: start, last: nil))
check("3.9 seconds is not due",
      !PickerCardMetrics.shouldRefresh(visible: true, sceneActive: true,
                                      now: start.addingTimeInterval(3.9), last: start))
check("4 seconds is due",
      PickerCardMetrics.shouldRefresh(visible: true, sceneActive: true,
                                     now: start.addingTimeInterval(4), last: start))

check("a refreshed offer keeps the same picture key", safari.imageKey == safariRefresh.imageKey)
let claudeAppsRow = PickerCardItem(id: "claude-offer-1", app: "Claude", title: "", kind: "app", detail: nil,
                                   bundleID: "com.anthropic.claudefordesktop", appID: "offer-claude-1",
                                   iconPNG: nil, virtualDesktop: nil)
var claudeAppsReloaded = claudeAppsRow
claudeAppsReloaded.id = "claude-offer-2"
claudeAppsReloaded.appID = "offer-claude-2"
let claudeSecondInstance = PickerCardItem(id: "claude-2-offer", app: "Claude (2)", title: "", kind: "app",
                                          detail: nil, bundleID: "com.anthropic.claudefordesktop",
                                          appID: "offer-claude-second", iconPNG: nil, virtualDesktop: nil)
check("a reloaded Apps row matches after a new app id, and Claude does not match Claude (2)",
      claudeAppsRow.imageKey == claudeAppsReloaded.imageKey
        && claudeAppsRow.imageKey != claudeSecondInstance.imageKey)
let keyBase = PickerCardItem(id: "k1", app: "Key", title: "Title", kind: "window", detail: "Detail",
                             bundleID: "com.key", appID: "app-key", iconPNG: nil, virtualDesktop: nil)
var keyTitle = keyBase
keyTitle.title = "Other"
var keyKind = keyBase
keyKind.kind = "app"
var keyDetail = keyBase
keyDetail.detail = "Other"
var keyBundle = keyBase
keyBundle.bundleID = "com.other"
check("the picture key tells a title, kind, detail and bundle id apart",
      keyBase.imageKey != keyTitle.imageKey && keyBase.imageKey != keyKind.imageKey
        && keyBase.imageKey != keyDetail.imageKey && keyBase.imageKey != keyBundle.imageKey)

check("phone width is two columns", PickerCardMetrics.columns(for: 390) == 2)
check("narrow width is one column", PickerCardMetrics.columns(for: 320) == 1)
check("duo width is four columns", PickerCardMetrics.columns(for: 800) == 4)
check("iPad width is five columns", PickerCardMetrics.columns(for: 1024) == 5)
check("large iPad is six columns", PickerCardMetrics.columns(for: 1200) == 6)
check("phone app rows are one column", PickerCardMetrics.rowColumns(for: 390) == 1)
check("iPad app rows are three columns", PickerCardMetrics.rowColumns(for: 1024) == 3)
check("a medium app list is two columns", PickerCardMetrics.rowColumns(for: 800) == 2)
check("thumbnail long side is 720", PickerCardMetrics.thumbnailLongSide == 720)
check("card metrics stay on the measured scale",
      PickerCardMetrics.pageInset == 16 && PickerCardMetrics.gridGap == 12
        && PickerCardMetrics.titlePointSize == 15 && PickerCardMetrics.subtitlePointSize == 12
        && PickerCardMetrics.cardRadius == 16)

let windows = PickerCardBoard.sections(segment: .windows, running: [safari, notes, mailApp, reopen], installed: [pages])
check("windows is one section of window cards",
      windows.count == 1 && windows[0].kind == .windows && windows[0].items.map(\.id) == ["w1", "w2"])

let apps = PickerCardBoard.sections(segment: .apps, running: [safari, mailApp, mailAgain, reopen], installed: [pages, mailApp])
check("apps puts Open now above All apps",
      apps.map(\.title) == [PickerCardBoard.openNowTitle, PickerCardBoard.allAppsTitle])
check("open now keeps one row per app and a separate reopen row",
      apps[0].items.map(\.id) == ["a1", "r1", "w1"])
check("all apps groups installed rows",
      apps.count == 2 && apps[1].items.map(\.app) == ["Mail", "Pages"])
let mailRow = apps[0].items.first { $0.id == "a1" }
check("an app row counts windows, not app rows",
      mailRow?.windowCount == 0
        && mailRow.map { PickerCardBoard.rowDetail($0, segment: .apps) } == "")
var mailWithIcon = mailAgain
mailWithIcon.iconPNG = "png"
check("a grouped row keeps the first icon",
      PickerCardBoard.groupedApps([mailAgain, mailWithIcon]).first?.iconPNG == "png")
let tieA = PickerCardItem(id: "z", app: "Tie", title: "", kind: "app", detail: nil,
                          bundleID: "com.tie", appID: "app-tie", iconPNG: nil, virtualDesktop: nil)
var tieB = tieA
tieB.id = "a"
tieB.appID = "app-tie-a"
check("same-name apps sort by id",
      PickerCardBoard.groupedApps([tieA, tieB]).map(\.id) == ["a", "z"])
check("an empty windows list is still the windows section",
      PickerCardBoard.sections(segment: .windows, running: [mailApp], installed: []).first?.items.isEmpty == true)
check("empty copy names the screen recording hint",
      PickerCardBoard.emptyWindowsTitle == "No windows to show"
        && PickerCardBoard.emptyWindowsDetail.contains("Screen Recording")
        && PickerCardBoard.refreshLabel == "Refresh"
        && PickerCardBoard.closeWindowLabel == "Close Window"
        && PickerCardBoard.quitAppLabel == "Quit App")

let claudeOne = PickerCardItem(id: "c1", app: "Claude", title: "One", kind: "window", detail: nil,
                               bundleID: "com.anthropic.claudefordesktop", appID: "app-claude",
                               iconPNG: nil, virtualDesktop: nil)
let claudeTwo = PickerCardItem(id: "c2", app: "Claude", title: "Two", kind: "window", detail: "Minimized",
                               bundleID: "com.anthropic.claudefordesktop", appID: "app-claude",
                               iconPNG: nil, virtualDesktop: nil)
let claudeWindows = PickerCardBoard.sections(segment: .windows, running: [claudeOne, claudeTwo], installed: [])
let claudeApps = PickerCardBoard.sections(segment: .apps, running: [claudeOne, claudeTwo], installed: [])
check("windows keeps one item per window",
      claudeWindows.count == 1 && claudeWindows[0].items.map(\.id) == ["c1", "c2"])
check("a window with a thumbnail is a window card",
      PickerCardBoard.placement(segment: .windows, isWindow: true, hasThumbnail: true) == .windowCard)
check("a missing thumbnail is a compact row",
      PickerCardBoard.placement(segment: .windows, isWindow: true, hasThumbnail: false) == .compactRow)
check("apps stay compact rows even when a thumbnail exists",
      PickerCardBoard.placement(segment: .apps, isWindow: true, hasThumbnail: true) == .compactRow)
check("a non-window stays a row even with a thumbnail",
      PickerCardBoard.placement(segment: .windows, isWindow: false, hasThumbnail: true) == .compactRow)
check("two Claude windows are one app row with count 2",
      claudeApps.first?.items.count == 1
        && claudeApps.first?.items.first?.app == "Claude"
        && claudeApps.first?.items.first?.windowCount == 2
        && PickerCardBoard.rowTitle(claudeApps[0].items[0], segment: .apps) == "Claude"
        && PickerCardBoard.rowDetail(claudeApps[0].items[0], segment: .apps) == "2 windows")
check("minimized is its own marker",
      PickerCardBoard.marker(detail: notes.detail) == .minimized
        && PickerCardBoard.marker(detail: "Off-screen") == .hidden
        && PickerCardBoard.marker(detail: "Hidden") == .hidden
        && PickerCardBoard.rowDetail(notes, segment: .windows) == "Notes")

let blankApp = PickerCardItem(id: "b1", app: "  ", title: "", kind: "app", detail: nil,
                              bundleID: nil, appID: nil, iconPNG: nil, virtualDesktop: nil)
let blankWindow = PickerCardItem(id: "b2", app: "Finder", title: " ", kind: "window", detail: nil,
                                 bundleID: nil, appID: nil, iconPNG: nil, virtualDesktop: nil)
check("blank names fall back",
      PickerCardBoard.rowTitle(blankApp, segment: .apps) == "Mac App"
        && PickerCardBoard.rowTitle(blankWindow, segment: .windows) == "Untitled Window")
check("a window row uses its title, a non-window row its app",
      PickerCardBoard.rowTitle(notes, segment: .windows) == "Draft"
        && PickerCardBoard.rowTitle(reopen, segment: .windows) == "Mail")

let plainReopen = PickerCardItem(id: "r2", app: "Mail", title: "", kind: "reopen", detail: nil,
                                bundleID: "com.apple.mail", appID: nil, iconPNG: nil, virtualDesktop: nil)
let plainInstalled = PickerCardItem(id: "i2", app: "Pages", title: "", kind: "installed", detail: nil,
                                   bundleID: "com.apple.Pages", appID: nil, iconPNG: nil, virtualDesktop: nil)
check("a reopen and an installed row have their own fallback copy",
      PickerCardBoard.rowDetail(plainReopen, segment: .apps) == "Closed · Open & share"
        && PickerCardBoard.rowDetail(plainInstalled, segment: .apps) == "Open & share")
let noIDMail = PickerCardItem(id: "n1", app: "Mail", title: "Inbox", kind: "window", detail: nil,
                             bundleID: "com.apple.mail", appID: nil, iconPNG: nil, virtualDesktop: nil)
check("a reopen row stays separate from a running app with the same bundle",
      PickerCardBoard.groupedApps([noIDMail, plainReopen]).map(\.id) == ["n1", "r2"])

let oneWindow = PickerCardItem(id: "o1", app: "Safari", title: "Inbox", kind: "window", detail: nil,
                               bundleID: "com.apple.Safari", appID: "app-safari", iconPNG: nil, virtualDesktop: nil)
let oneWindowRow = PickerCardBoard.groupedApps([oneWindow]).first
check("one window says window",
      oneWindowRow.map { PickerCardBoard.rowDetail($0, segment: .apps) } == "1 window")

var desktopNotes = notes
desktopNotes.virtualDesktop = 1
check("a window on a virtual desktop names it",
      PickerCardBoard.rowDetail(desktopNotes, segment: .windows) == "Notes · Virtual Desktop")

if fails == 0 {
    print("picker-cards: all checks passed")
} else {
    print("picker-cards: \(fails) failed")
    exit(1)
}
