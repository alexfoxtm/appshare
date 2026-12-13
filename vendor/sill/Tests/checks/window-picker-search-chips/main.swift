// The filter in iOSClient/WindowPickerSearchChips.swift: typing narrows the rows the device
// already holds, chips count windows per app, and a miss says "No windows match".
//   swiftc -O iOSClient/WindowPickerSearchChips.swift Tests/checks/window-picker-search-chips/main.swift -o .build/checks/window-picker-search-chips/check && .build/checks/window-picker-search-chips/check
import Foundation

let safari = "11111111-1111-4111-8111-111111111111"
let notes = "22222222-2222-4222-8222-222222222222"
var fails = 0

func check(_ name: String, _ ok: Bool) {
    if ok { print("ok  ", name) } else { fails += 1; print("FAIL", name) }
}

func row(_ id: String, _ app: String, _ title: String, kind: String? = "window", appID: String? = nil) -> WindowPickerSearchRow {
    WindowPickerSearchRow(id: id, app: app, title: title, kind: kind, appID: appID)
}

let sample = [
    row("a", "Safari", "Start Page", appID: safari),
    row("b", "Notes", "Shopping", appID: notes),
    row("c", "Safari", "Budget", appID: safari),
    row("d", "Mail", "", kind: "app", appID: "33333333-3333-4333-8333-333333333333"),
    row("e", "Claude", "Claude", kind: "reopen"),
    row("f", "Safari", "", kind: "app", appID: safari),
]

func applied(_ query: String, echoed: String = "", key: String? = nil, rows: [WindowPickerSearchRow] = sample) -> WindowPickerLocalFilter.Result {
    WindowPickerLocalFilter.apply(rows: rows, query: query, echoedQuery: echoed, appKey: key)
}

func labels(_ chips: [WindowPickerLocalFilter.Chip]) -> [String] {
    chips.map { "\($0.name) \($0.count)" }
}

let open = applied("")
check("unfiltered list stays in its order", open.shown.map(\.id) == ["a", "b", "c", "d", "e", "f"])
check("chips are All, then apps by name, windows only", labels(open.chips) == ["All 3", "Notes 1", "Safari 2"])
check("an open list is not a miss", !open.noMatch)

let budget = applied("budget")
check("a title match keeps that window", budget.shown.map(\.id) == ["c"])
check("chip counts follow the typed query", labels(budget.chips) == ["All 1", "Safari 1"])
check("a hit is not a miss", !budget.noMatch && budget.noMatchTitle == "No windows match \"budget\"")

let byApp = applied("  SAFARI  ")
check("an app name keeps every row of that app", byApp.shown.map(\.id) == ["a", "c", "f"])
check("the app chip counts windows, not the app row", labels(byApp.chips) == ["All 2", "Safari 2"])

let notesCase = applied("NOTES")
check("matching ignores case", notesCase.shown.map(\.id) == ["b"] && labels(notesCase.chips) == ["All 1", "Notes 1"])

let safariKey = WindowPickerLocalFilter.appKey(for: sample[0])
let picked = applied("", key: safariKey)
check("a chip keeps that app's rows in order", picked.shown.map(\.id) == ["a", "c", "f"])
check("a chip that still has rows is not a miss", !picked.noMatch && picked.noMatchTitle == "No windows match")

let missed = applied("zzz")
check("nothing left says no windows match", missed.shown.isEmpty && missed.noMatch)
check("the miss quotes the typed query", missed.noMatchTitle == "No windows match \"zzz\"")
check("a miss with no windows has no chips", missed.chips.isEmpty)

let echoed = applied("zzz", echoed: "zzz")
check("the Mac's echoed query is not filtered again", echoed.shown.map(\.id) == sample.map(\.id) && !echoed.noMatch)

let echoedEmpty = applied("zzz", echoed: "zzz", rows: [])
check("an empty Mac result is a miss", echoedEmpty.noMatch && echoedEmpty.noMatchTitle == "No windows match \"zzz\"")

let unknown = applied("", key: "id:does-not-exist")
check("an unknown chip leaves the list alone", unknown.shown.map(\.id) == sample.map(\.id) && !unknown.noMatch)

let openApp = applied("open")
check("an app row with no window matches Open App", openApp.shown.map(\.id) == ["d", "f"])
check("an app row does not grow a chip", openApp.chips.isEmpty && !openApp.noMatch)

let untitled = applied("untitled", rows: [row("u", "Preview", "")])
check("a blank window title matches Untitled Window", untitled.shown.map(\.id) == ["u"] && labels(untitled.chips) == ["All 1", "Preview 1"])

let previews = [
    row("p1", "Preview", "One"),
    row("p2", "Preview", "Two"),
]
let previewFilter = applied("", rows: previews)
check("windows with no app id share one chip", labels(previewFilter.chips) == ["All 2", "Preview 2"])
check("that chip's key is the app name", previewFilter.chips.last?.key == "name:Preview")

let upper = row("u1", "Maps", "City", appID: "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA")
check("an uppercase app id does not group the process", WindowPickerLocalFilter.appKey(for: upper) == "name:Maps")
check("a lowercase app id groups the process", safariKey == "id:\(safari)")
check("a reopen row does not join its app", WindowPickerLocalFilter.appKey(for: sample[4]) == "reopen:e")

let blank = applied("", rows: [row("m", "", "Desk")])
check("a blank app name reads as Mac App", labels(blank.chips) == ["All 1", "Mac App 1"])

let longName = String(repeating: "N", count: 200)
let long = applied("", rows: [row("n", longName, "Doc")])
check("a long app name stays on one chip and ends with an ellipsis",
      long.chips.count == 2 && long.chips[1].name.hasSuffix("…") && long.chips[1].name.count <= WindowPickerLocalFilter.maxApp)

check("an empty search may clear the Mac", WindowPickerLocalFilter.acceptsDeepSearch(""))
check("a normal search may go to the Mac", WindowPickerLocalFilter.acceptsDeepSearch("Safari"))
check("128 bytes may go to the Mac", WindowPickerLocalFilter.acceptsDeepSearch(String(repeating: "y", count: 128)))
check("129 bytes may not", !WindowPickerLocalFilter.acceptsDeepSearch(String(repeating: "y", count: 129)))
check("a line break may not", !WindowPickerLocalFilter.acceptsDeepSearch("a\nb"))
check("a bidirectional override may not", !WindowPickerLocalFilter.acceptsDeepSearch("ok\u{202E}x"))

if fails > 0 {
    print("window-picker-search-chips: \(fails) failed")
    exit(1)
}
print("window-picker-search-chips: local filter, chips, and no-match")
