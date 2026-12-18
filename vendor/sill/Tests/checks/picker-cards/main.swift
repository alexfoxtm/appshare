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
check("phone width is two columns", PickerCardMetrics.columns(for: 390) == 2)
check("narrow width is one column", PickerCardMetrics.columns(for: 320) == 1)
check("duo width is four columns", PickerCardMetrics.columns(for: 800) == 4)
check("iPad width is five columns", PickerCardMetrics.columns(for: 1024) == 5)
check("large iPad is six columns", PickerCardMetrics.columns(for: 1200) == 6)
check("phone app rows are one column", PickerCardMetrics.rowColumns(for: 390) == 1)
check("iPad app rows are three columns", PickerCardMetrics.rowColumns(for: 1024) == 3)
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
      apps[1].items.map(\.app) == ["Mail", "Pages"])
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
check("two Claude windows are one app row with count 2",
      claudeApps.first?.items.count == 1
        && claudeApps.first?.items.first?.app == "Claude"
        && claudeApps.first?.items.first?.windowCount == 2
        && PickerCardBoard.rowTitle(claudeApps[0].items[0], segment: .apps) == "Claude"
        && PickerCardBoard.rowDetail(claudeApps[0].items[0], segment: .apps) == "2 windows")
check("minimized is its own marker",
      PickerCardBoard.marker(detail: notes.detail) == .minimized
        && PickerCardBoard.marker(detail: "Off-screen") == .hidden
        && PickerCardBoard.rowDetail(notes, segment: .windows) == "Notes")

let terminalOne = PickerCardItem(id: "t1", app: "Terminal", title: "zsh", kind: "window", detail: nil,
                                bundleID: "com.apple.Terminal", appID: "app-terminal",
                                iconPNG: nil, virtualDesktop: nil)
var terminalTwo = terminalOne
terminalTwo.id = "t2"
check("two same-titled windows share one picture key", terminalOne.imageKey == terminalTwo.imageKey)
check("a shared picture key is not a stable picture",
      PickerCardBoard.uniqueImageKeys([terminalOne, terminalTwo, safari]) == [safari.imageKey])
var terminalOneNext = terminalOne
terminalOneNext.id = "t1-next"
var terminalTwoNext = terminalTwo
terminalTwoNext.id = "t2-next"
let reloadedTerminals = [terminalOneNext, terminalTwoNext]
check("a retry reopens the tapped same-titled window, not its twin",
      PickerCardBoard.retryIndex(reloadedTerminals, key: terminalOne.imageKey, rank: 1) == 1)
check("a retry falls back to the first match when the rank is gone",
      PickerCardBoard.retryIndex(reloadedTerminals, key: terminalOne.imageKey, rank: nil) == 0
        && PickerCardBoard.retryIndex(reloadedTerminals, key: terminalOne.imageKey, rank: 7) == 0)
check("a retry with no match opens nothing",
      PickerCardBoard.retryIndex(reloadedTerminals, key: "missing", rank: 0) == nil)

// MARK: - The Windows/Apps switch (issue #165)

let gridPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "iOSClient/PickerCardGrid.swift"
let grid = try String(contentsOfFile: gridPath, encoding: .utf8)

let segmentButton = grid.components(separatedBy: "private func segmentButton(").last?
    .components(separatedBy: "private var sharedActions").first ?? ""
check("the segment button height uses the iOS minimum target",
      segmentButton.contains(".frame(maxWidth: .infinity, minHeight: CGFloat(AppShareDesign.MinTarget.ios))")
        || segmentButton.contains(".frame(maxWidth: .infinity, minHeight: AppShareDesign.MinTarget.ios)"))
check("the segment button is no longer 36 pt tall",
      !segmentButton.contains("minHeight: 36"))
check("the segment button keeps its selected foreground and background",
      segmentButton.contains(".foregroundStyle(Color.white.opacity(on ? 0.95 : 0.36))")
        && segmentButton.contains(".background(on ? Color(hex: 0x78A8FF).opacity(0.28) : Color.clear, in: Capsule())"))
check("the segment button reports its selected state to VoiceOver",
      segmentButton.contains(".accessibilityAddTraits(on ? .isSelected : [])"))

let segmentSwitch = grid.components(separatedBy: "private var segmentSwitch: some View {").last?
    .components(separatedBy: "private func segmentButton(").first ?? ""
check("the switch still offers Windows and Apps only",
      segmentSwitch.contains("segmentButton(.windows, PickerCardBoard.windowsLabel)")
        && segmentSwitch.contains("segmentButton(.apps, PickerCardBoard.appsLabel)")
        && !segmentSwitch.contains("desktop"))
check("desktop switching stays off", PickerCardSegment(rawValue: "desktop") == nil)

// Issue 166: the card grid keeps to one page of an active fold.
func size(_ w: CGFloat, _ h: CGFloat) -> CGSize { CGSize(width: w, height: h) }
func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }
func gridLevels(_ posture: DuoPosture, _ room: CGSize, header: CGFloat = 0) -> DuoPosture.PickerLevels {
    posture.pickerLevels(in: room, regularWidth: false, headerHeight: header, minimumHeight: 240,
                         minimumWidth: 76, minimumPane: 280, gutter: 16)
}
func gridPage(_ posture: DuoPosture, _ room: CGSize, header: CGFloat = 0) -> CGRect {
    PickerCardMetrics.page(in: rect(0, 0, room.width, room.height),
                           fold: posture.info(in: room), levels: gridLevels(posture, room, header: header))
}
func cardColumnsCross(_ page: CGRect, _ band: CGRect) -> Bool {
    let content = page.width - 2 * PickerCardMetrics.pageInset
    let columns = PickerCardMetrics.columns(for: content)
    let card = (content - CGFloat(columns - 1) * PickerCardMetrics.gridGap) / CGFloat(columns)
    return (0..<columns).contains { index in
        let x = page.minX + PickerCardMetrics.pageInset + CGFloat(index) * (card + PickerCardMetrics.gridGap)
        return !CGRect(x: x, y: page.minY, width: card, height: page.height).intersection(band).isEmpty
    }
}
let bookBand = rect(455.5, 0, 40, 669)
let bookPosture = DuoPosture(hinge: .partiallyOpen, fold: bookBand)
let bookPage = gridPage(bookPosture, size(951, 669))
check("book pose keeps the switch and every card column off the fold",
      bookPage.maxX <= bookBand.minX && !cardColumnsCross(bookPage, bookBand))
let laptopBand = rect(0, 455.5, 669, 40)
let laptopPosture = DuoPosture(hinge: .partiallyOpen, fold: laptopBand)
let laptopPage = gridPage(laptopPosture, size(669, 951))
check("laptop pose keeps the grid on the lower page", laptopPage.minY >= laptopBand.maxY)
let crowdedPage = gridPage(laptopPosture, size(669, 590), header: 56)
check("a crowded keyboard keeps the grid on the upper page", crowdedPage.maxY <= laptopBand.minY)
let coverPage = gridPage(DuoPosture(hinge: .closed), size(382, 678))
check("the cover keeps one full-column picker", coverPage == rect(0, 0, 382, 678))
let flatPage = gridPage(DuoPosture(hinge: .fullyOpen, fold: bookBand), size(951, 669))
check("open flat keeps the full-width grid", flatPage == rect(0, 0, 951, 669))

if fails == 0 {
    print("picker-cards: all checks passed")
} else {
    print("picker-cards: \(fails) failed")
    exit(1)
}
