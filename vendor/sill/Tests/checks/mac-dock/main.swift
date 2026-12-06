import CoreGraphics
import Foundation

var passed = 0
var failed = 0
func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    if condition() { passed += 1 } else { failed += 1; print("FAIL \(label)") }
}
func data(_ json: String) -> Data { Data(json.utf8) }

let offer = "1a2b3c4d-5e6f-4a7b-8c9d-0e1f2a3b4c5d"
let appA = "2b3c4d5e-6f70-4b8c-9dae-1f2a3b4c5d6e"
let appB = "3c4d5e6f-7081-4c9d-aebf-2a3b4c5d6e7f"

// MARK: Device → host

check(MacDockRequest.parse(data(#"{"action":"request"}"#)) == MacDockRequest(action: .request), "a request names nothing")
check(MacDockRequest.parse(Wire.encode(MacDockRequest.open(offer: offer, id: appA))) == .open(offer: offer, id: appA),
      "an open round-trips")
check(MacDockRequest.parse(data(#"{"action":"request","id":"\#(appA)"}"#)) == nil, "a request that names an app is refused")
check(MacDockRequest.parse(data(#"{"action":"open","offer":"\#(offer)"}"#)) == nil, "an open without its app is refused")
check(MacDockRequest.parse(data(#"{"action":"open","offer":"\#(offer.uppercased())","id":"\#(appA)"}"#)) == nil,
      "an uppercase catalog id is refused")
check(MacDockRequest.parse(data(#"{"action":"open","offer":"\#(offer)","id":"/Applications/Calculator.app"}"#)) == nil,
      "a path in place of an id is refused")
check(MacDockRequest.parse(data(#"{"action":"open","offer":"\#(offer)","id":"com.apple.Terminal"}"#)) == nil,
      "a bundle id in place of an id is refused")
check(MacDockRequest.parse(data(#"{"action":"launch","offer":"\#(offer)","id":"\#(appA)"}"#)) == nil, "an unknown action is refused")
let extra = MacDockRequest.parse(data(#"{"action":"open","offer":"\#(offer)","id":"\#(appA)","path":"/bin/sh","url":"file:///x.app"}"#))
check(extra == .open(offer: offer, id: appA), "extra keys (a path, a URL) are dropped: only the two ids reach the Mac")
let padded = #"{"action":"request","pad":""# + String(repeating: " ", count: 260) + #""}"#
check(MacDockRequest.parse(data(padded)) == nil, "more than 256 bytes is refused")
check(MacDockRequest.parse(data("not json")) == nil, "garbage is refused")

// MARK: Host → device

// The smallest bytes the picker's icon check accepts: the PNG signature and a 56×56 IHDR.
let iconBytes = Data([137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 56, 0, 0, 0, 56, 8, 6, 0, 0, 0])
let icon = iconBytes.base64EncodedString()
let catalog = MacDockCatalog(offer: offer, apps: [MacDockApp(id: appA, name: "Notes", running: true, iconPNG: icon),
                                                  MacDockApp(id: appB, name: "Calendar", running: false)],
                             order: MacDock.liveOrder)
check(MacDockMessage.parse(MacDockMessage.catalog(catalog).payload) == .catalog(catalog), "a catalog round-trips")
func catalogJSON(version: Int = 1, offer: String = offer, apps: String, order: String = "live") -> Data {
    data(#"{"catalog":{"version":\#(version),"offer":"\#(offer)","apps":[\#(apps)],"order":"\#(order)"}}"#)
}
func app(_ id: String, _ name: String, running: Bool = false, icon: String? = nil) -> String {
    #"{"id":"\#(id)","name":"\#(name)","running":\#(running)\#(icon.map { #","iconPNG":"\#($0)""# } ?? "")}"#
}
check(MacDockMessage.parse(catalogJSON(apps: app(appA, "Notes") + "," + app(appA, "Notes 2"))) == nil, "a repeated app id drops the catalog")
check(MacDockMessage.parse(catalogJSON(apps: app(appA.uppercased(), "Notes"))) == nil, "an uppercase app id drops the catalog")
check(MacDockMessage.parse(catalogJSON(apps: app(appA, "   "))) == nil, "an app with no name drops the catalog")
check(MacDockMessage.parse(catalogJSON(version: 2, apps: app(appA, "Notes"))) == nil, "another version is refused")
check(MacDockMessage.parse(catalogJSON(apps: app(appA, "Notes"), order: "random")) == nil, "an unknown order is refused")
check(MacDockMessage.parse(catalogJSON(offer: "x", apps: app(appA, "Notes"))) == nil, "a catalog id that is no UUID is refused")
let many = (0...MacDock.maxApps).map { index in app(String(format: "00000000-0000-4000-8000-%012d", index), "App \(index)") }
check(MacDockMessage.parse(catalogJSON(apps: many.dropLast().joined(separator: ","))) != nil, "64 apps are a catalog")
check(MacDockMessage.parse(catalogJSON(apps: many.joined(separator: ","))) == nil, "65 apps are refused")
if case .catalog(let cleaned)? = MacDockMessage.parse(catalogJSON(apps: app(appA, "Notes\\u0007\\u202e", running: true, icon: "AAAA") + ","
                                                                    + app(appB, "Calendar", icon: icon))) {
    check(cleaned.apps.map(\.name) == ["Notes", "Calendar"], "names are cleaned of controls and reordering marks")
    check(cleaned.apps[0].iconPNG == nil && cleaned.apps[1].iconPNG == icon, "a bad icon drops only itself")
    check(cleaned.apps.map(\.running) == [true, false], "the running dots stay")
} else {
    check(false, "a catalog with a bad icon still parses")
}
let result = MacDockResult(offer: offer, id: appA, opened: false, note: "Start Control first.")
check(MacDockMessage.parse(MacDockMessage.result(result).payload) == .result(result), "a result round-trips")
check(MacDockMessage.parse(data(#"{"catalog":{"version":1,"offer":"\#(offer)","apps":[],"order":"live"},"result":{"version":1,"offer":"\#(offer)","id":"\#(appA)","opened":true}}"#)) == nil,
      "a catalog and a result at once are refused")
check(MacDockMessage.parse(data("{}")) == nil, "neither is refused")

// MARK: The host's catalogs

let notes = MacDockEntry(bundlePath: "/Applications/Notes.app", bundleID: "com.example.notes", name: "Notes", running: true)
let calendar = MacDockEntry(bundlePath: "/Applications/Calendar.app", bundleID: "com.example.calendar", name: "Calendar", running: false)
let s1 = ObjectIdentifier(NSObject.self), s2 = ObjectIdentifier(NSString.self)
let k1 = Data([1]), k2 = Data([2])
let windowsMode = UUID(), mirrorMode = UUID()
var offers = MacDockOffers()
check(offers.isEmpty, "no catalog at first")
let first = offers.issue([notes, calendar], for: s1, key: k1, scope: windowsMode, now: 0)
let o1 = first.offer.uuidString.lowercased()
let ids = first.ids.map { $0.uuidString.lowercased() }
check(ids.count == 2 && Set(ids).count == 2 && !ids.contains(o1), "each app gets its own opaque id")
check(offers.resolve(offer: o1, id: ids[0], for: s1, key: k1, scope: windowsMode, now: 1) == .entry(notes),
      "a fresh id resolves to the Mac's own entry for a running app")
check(offers.resolve(offer: o1, id: ids[1], for: s1, key: k1, scope: windowsMode, now: 1.2) == .tooSoon,
      "a second open within 0.5 s is ignored")
check(offers.resolve(offer: o1, id: ids[1], for: s1, key: k1, scope: windowsMode, now: 1.6) == .entry(calendar),
      "and a pinned closed app resolves after it")
check(offers.resolve(offer: o1, id: ids[0], for: s1, key: k2, scope: windowsMode, now: 3) == .stale, "another paired key resolves nothing")
check(offers.resolve(offer: o1, id: ids[0], for: s2, key: k1, scope: windowsMode, now: 3) == .stale, "another session resolves nothing")
check(offers.resolve(offer: o1, id: ids[0], for: s1, key: k1, scope: mirrorMode, now: 3) == .stale,
      "another viewer-mode selection resolves nothing")
check(offers.resolve(offer: o1, id: ids[0].uppercased(), for: s1, key: k1, scope: windowsMode, now: 3) == .stale, "an uppercase id resolves nothing")
check(offers.resolve(offer: o1, id: UUID().uuidString.lowercased(), for: s1, key: k1, scope: windowsMode, now: 3) == .stale,
      "an id the catalog does not hold resolves nothing")
check(offers.resolve(offer: o1, id: "/Applications/Calculator.app", for: s1, key: k1, scope: windowsMode, now: 3) == .stale,
      "a path resolves nothing")
check(offers.resolve(offer: o1, id: ids[0], for: s1, key: k1, scope: windowsMode, now: 120) == .stale, "after 120 s the catalog is stale")
let second = offers.issue([notes], for: s1, key: k1, scope: windowsMode, now: 200)
check(offers.resolve(offer: o1, id: ids[0], for: s1, key: k1, scope: windowsMode, now: 201) == .stale,
      "a newer catalog makes the older one stale")
let o2 = second.offer.uuidString.lowercased(), n2 = second.ids[0].uuidString.lowercased()
check(offers.resolve(offer: o1, id: n2, for: s1, key: k1, scope: windowsMode, now: 201) == .stale,
      "the older catalog's id with a current app's id resolves nothing")
check(offers.resolve(offer: o2, id: n2, for: s1, key: k1, scope: windowsMode, now: 201) == .entry(notes), "the newer one resolves")
_ = offers.issue([calendar], for: s2, key: k2, scope: mirrorMode, now: 210)
offers.revoke(key: k1)
check(offers.resolve(offer: o2, id: n2, for: s1, key: k1, scope: windowsMode, now: 211) == .stale, "revoking the key drops its catalogs")
check(!offers.isEmpty, "and only its own")
offers.forget(s2)
check(offers.isEmpty, "a closed session's catalog goes with it")
let big = offers.issue((0..<70).map { MacDockEntry(bundlePath: "/Applications/A\($0).app", bundleID: "a.\($0)", name: "A\($0)", running: false) },
                       for: s1, key: k1, scope: windowsMode, now: 300)
check(big.ids.count == MacDock.maxApps, "a catalog holds at most 64 apps")
offers.clear()
check(offers.isEmpty, "lock and Stop clear every catalog")

// MARK: The Dock's own order

func tile(_ path: String?, subrole: String? = MacDockLayout.applicationSubrole, running: Bool? = false,
          at point: CGPoint? = nil) -> MacDockLayout.Tile {
    MacDockLayout.Tile(subrole: subrole, url: path.map { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : URL(string: $0)! },
                       running: running, position: point)
}
let bottom = MacDockLayout.items([
    tile("/System/Applications/Notes.app", running: true, at: CGPoint(x: 300, y: 1000)),
    tile("/Applications/Finder.app", running: true, at: CGPoint(x: 100, y: 1000)),
    tile(nil, subrole: "AXSeparatorDockItem", at: CGPoint(x: 350, y: 1000)),
    tile("/Users/u/Downloads", subrole: "AXFolderDockItem", at: CGPoint(x: 900, y: 1000)),
    tile("/Applications/Calendar.app", running: nil, at: CGPoint(x: 200, y: 1000)),
    tile("/Users/u/Documents/Report.pdf", at: CGPoint(x: 400, y: 1000)),
    tile("/Users/u/Downloads/Installer.app", subrole: "AXFileDockItem", at: CGPoint(x: 450, y: 1000)),
    tile("https://example.com/Evil.app", at: CGPoint(x: 500, y: 1000)),
    tile("/Applications/Finder.app", running: true, at: CGPoint(x: 600, y: 1000)),
])
check(bottom.map(\.url.lastPathComponent) == ["Finder.app", "Calendar.app", "Notes.app"],
      "a bottom Dock: application tiles left to right; separators, folders, files (an .app file tile too), web URLs and repeats left out")
check(bottom.map(\.running) == [true, false, true], "the running flags follow, unknown as closed")
let side = MacDockLayout.items([
    tile("/Applications/B.app", at: CGPoint(x: 0, y: 400)),
    tile("/Applications/A.app", at: CGPoint(x: 2, y: 100)),
    tile("/Applications/C.app", at: CGPoint(x: 1, y: 700)),
])
check(side.map(\.url.lastPathComponent) == ["A.app", "B.app", "C.app"], "a side Dock: top to bottom")
let unplaced = MacDockLayout.items([tile("/Applications/B.app"), tile("/Applications/A.app", at: CGPoint(x: 0, y: 0))])
check(unplaced.map(\.url.lastPathComponent) == ["B.app", "A.app"], "a tile without a position: the list's order")
let tied = MacDockLayout.items([tile("/Applications/B.app", at: CGPoint(x: 5, y: 0)), tile("/Applications/A.app", at: CGPoint(x: 5, y: 0)),
                                tile("/Applications/C.app", at: CGPoint(x: 1, y: 0))])
check(tied.map(\.url.lastPathComponent) == ["C.app", "B.app", "A.app"], "a tie keeps the list's order")

let saved: [Any] = [
    ["tile-data": ["file-data": ["_CFURLString": "file:///Applications/Safari.app/", "_CFURLStringType": 15]]],
    ["tile-data": ["file-data": ["_CFURLString": "/System/Applications/Notes.app", "_CFURLStringType": 0]]],
    ["tile-data": ["file-data": ["_CFURLString": "Applications/Relative.app", "_CFURLStringType": 0]]],
    ["tile-data": ["file-data": ["_CFURLString": "https://example.com/Evil.app", "_CFURLStringType": 15]]],
    ["tile-data": ["file-data": ["_CFURLString": "file:///Users/u/Downloads/", "_CFURLStringType": 15]]],
    ["tile-data": ["no-file": true]],
    "not a tile",
    ["tile-data": ["file-data": ["_CFURLString": "file:///Applications/Safari.app", "_CFURLStringType": 15]]],
]
check(MacDockLayout.savedApps(saved).map(\.path) == ["/Applications/Safari.app", "/System/Applications/Notes.app"],
      "saved pinned apps: file URLs and absolute paths to apps, in order; anything else and repeats left out")
check(MacDockLayout.savedApps(nil).isEmpty && MacDockLayout.savedApps("x").isEmpty, "no saved Dock: no apps")

// MARK: App Windows: the picker's grant and the window it shares

let launched = WindowOwnerLaunch.launchServices(Date(timeIntervalSince1970: 1))
func source(_ id: UInt32, _ kind: WindowPickerBroker.Source.Kind) -> WindowPickerBroker.Source {
    WindowPickerBroker.Source(windowID: id, pid: 7, launched: launched, app: "Notes", title: "Synthetic \(id)",
                              bundleID: "com.example.notes", kind: kind)
}
check(MacDockLayout.windowSource([source(1, .minimized), source(2, .window), source(3, .window)])?.windowID == 2,
      "a running app shares its first window on screen, in the picker's order")
check(MacDockLayout.windowSource([source(0, .app(hidden: false)), source(4, .offscreen), source(5, .minimized)])?.windowID == 4,
      "else a minimized or off-screen one")
check(MacDockLayout.windowSource([source(0, .app(hidden: true))])?.windowID == 0, "else the app itself")
check(MacDockLayout.windowSource([]) == nil, "nothing to share: none")

var broker = WindowPickerBroker()
let closed = WindowPickerBroker.Source(windowID: 0, pid: 0, launched: launched, app: "Calendar", title: "",
                                       bundleID: "com.example.calendar", kind: .installedApp(bundlePath: "/Applications/Calendar.app"))
let ticket = broker.grantDock(closed, from: s1, key: k1, now: 0)
check(ticket != nil && broker.isCurrent(ticket!), "an App Windows open takes the picker's slot under a new ticket")
check(broker.grantDock(source(2, .window), from: s1, key: k1, now: 1) == nil, "not while this key's pick is in flight")
check(broker.grantDock(source(2, .window), from: s2, key: k2, now: 1) == nil, "not while another key holds the slot")
if let ticket { broker.finish(ticket) }
check(broker.grantDock(source(2, .window), from: s2, key: k2, now: 2) != nil, "once it is done, the next one can")

print("mac-dock: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
