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
check("phone width is two columns", PickerCardMetrics.columns(for: 390) == 2)
check("narrow width is one column", PickerCardMetrics.columns(for: 320) == 1)
check("wide width is three columns", PickerCardMetrics.columns(for: 1024) == 3)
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

if fails == 0 {
    print("picker-cards: all checks passed")
} else {
    print("picker-cards: \(fails) failed")
    exit(1)
}
