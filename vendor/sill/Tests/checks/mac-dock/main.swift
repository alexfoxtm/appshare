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
let control = "4d5e6f70-8192-4dae-bfc0-3b4c5d6e7f80"
check(MacDockRequest.parse(Wire.encode(MacDockRequest.open(offer: offer, id: appA, control: control)))
          == .open(offer: offer, id: appA, control: control), "a Mirror open names its control grant and round-trips")
check(MacDockRequest.parse(data(#"{"action":"open","offer":"\#(offer)","id":"\#(appA)","control":"\#(control.uppercased())"}"#)) == nil,
      "an uppercase control scope is refused")
check(MacDockRequest.parse(data(#"{"action":"open","offer":"\#(offer)","id":"\#(appA)","control":"on"}"#)) == nil,
      "a control scope that is no UUID is refused")
check(MacDockRequest.parse(data(#"{"action":"request","control":"\#(control)"}"#)) == nil, "a request that names a control grant is refused")
let padded = #"{"action":"request","pad":""# + String(repeating: " ", count: 260) + #""}"#
check(MacDockRequest.parse(data(padded)) == nil, "more than 256 bytes is refused")
check(MacDockRequest.parse(data("not json")) == nil, "garbage is refused")
let copyOffer = "7a8b9c0d-1e2f-4a3b-8c4d-5e6f708192a3"
let copyA = "8b9c0d1e-2f30-4b4c-9d5e-6f708192a3b4"
let copyB = "9c0d1e2f-3041-4c5d-ae6f-708192a3b4c5"
check(MacDockRequest.parse(data(#"{"action":"open","offer":"\#(offer)","id":"\#(appA)","choose":true}"#))
          == .open(offer: offer, id: appA, choose: true), "choose is accepted on an open")
check(MacDockRequest.parse(data(#"{"action":"request","choose":true}"#)) == nil, "choose on a request is refused")
check(MacDockRequest.parse(data(#"{"action":"openCopy","offer":"\#(copyOffer)","id":"\#(copyA)","choose":true}"#)) == nil,
      "choose on an openCopy is refused")
check(MacDockRequest.parse(Wire.encode(MacDockRequest.openCopy(offer: copyOffer, id: copyA)))
          == .openCopy(offer: copyOffer, id: copyA), "an openCopy names two lowercase ids and round-trips")
check(MacDockRequest.parse(Wire.encode(MacDockRequest.openCopy(offer: copyOffer, id: copyA, control: control)))
          == .openCopy(offer: copyOffer, id: copyA, control: control), "an openCopy may name the control grant")
check(MacDockRequest.parse(data(#"{"action":"openCopy","offer":"\#(copyOffer)","id":"\#(copyA)","path":"/Applications/Claude.app","pid":501}"#))
          == .openCopy(offer: copyOffer, id: copyA), "extra keys on an openCopy (a path, a pid) are dropped")
check(MacDockRequest.parse(data(#"{"action":"openCopy","offer":"\#(copyOffer.uppercased())","id":"\#(copyA)"}"#)) == nil,
      "an uppercase copy offer is refused")
check(MacDockRequest.parse(data(#"{"action":"openCopy","offer":"\#(copyOffer)","id":"\#(copyA)","control":"on"}"#)) == nil,
      "an openCopy control scope that is no UUID is refused")
check(MacDockRequest.parse(data(#"{"action":"openCopy","offer":"\#(copyOffer)"}"#)) == nil, "an openCopy without its copy is refused")
check(Wire.encode(MacDockRequest.open(offer: offer, id: appA, choose: true)).count <= MacDock.maxRequestBytes
          && Wire.encode(MacDockRequest.open(offer: offer, id: appA, control: control, choose: true)).count <= MacDock.maxRequestBytes
          && Wire.encode(MacDockRequest.openCopy(offer: copyOffer, id: copyA, control: control)).count <= MacDock.maxRequestBytes,
      "an open that can choose, and an openCopy, stay within 256 bytes")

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
let listedCopies = MacDockCopies(offer: copyOffer, copies: [
    MacDockCopy(id: copyA, label: "Claude", detail: "Chat", launched: 1_700_000_000),
    MacDockCopy(id: copyB, label: "Claude (2)", detail: "Hidden", launched: 1_700_000_100),
])
let chooseResult = MacDockResult(offer: offer, id: appA, opened: false, choose: listedCopies)
check(MacDockMessage.parse(MacDockMessage.result(chooseResult).payload) == .result(chooseResult), "a copy list round-trips")
func chooseJSON(opened: Bool = false, note: String? = nil, copies: String) -> Data {
    let noteJSON = note.map { #","note":"\#($0)""# } ?? ""
    return data(#"{"result":{"version":1,"offer":"\#(offer)","id":"\#(appA)","opened":\#(opened)\#(noteJSON),"choose":{"offer":"\#(copyOffer)","copies":[\#(copies)]}}}"#)
}
func copyJSON(_ id: String, _ label: String, detail: String? = "Chat", launched: Int = 1_700_000_000) -> String {
    let detailJSON = detail.map { #","detail":"\#($0)""# } ?? ""
    return #"{"id":"\#(id)","label":"\#(label)"\#(detailJSON),"launched":\#(launched)}"#
}
let twoCopies = copyJSON(copyA, "Claude") + "," + copyJSON(copyB, "Claude (2)", detail: "Hidden", launched: 1_700_000_100)
check(MacDockMessage.parse(chooseJSON(opened: true, copies: twoCopies)) == nil, "a copy list that says it opened is refused")
check(MacDockMessage.parse(chooseJSON(note: "Choose it on the Mac.", copies: twoCopies)) == nil, "a copy list with a note is refused")
check(MacDockMessage.parse(chooseJSON(copies: copyJSON(copyA, "Claude"))) == nil, "one copy is refused")
let nine = (0..<9).map { copyJSON(String(format: "00000000-0000-4000-8000-%012d", $0), "Claude (\($0 + 1))") }.joined(separator: ",")
check(MacDockMessage.parse(chooseJSON(copies: nine)) == nil, "nine copies are refused")
check(MacDockMessage.parse(chooseJSON(copies: copyJSON(copyA, "Claude") + "," + copyJSON(copyA, "Claude (2)"))) == nil,
      "a duplicate copy id is refused")
check(MacDockMessage.parse(chooseJSON(copies: copyJSON(copyA.uppercased(), "Claude") + "," + copyJSON(copyB, "Claude (2)"))) == nil,
      "an uppercase copy id is refused")
check(MacDockMessage.parse(chooseJSON(copies: copyJSON(copyA, "   ") + "," + copyJSON(copyB, "Claude (2)"))) == nil,
      "a blank copy label is refused")
check(MacDockMessage.parse(data(#"{"catalog":{"version":1,"offer":"\#(offer)","apps":[],"order":"live"},"result":{"version":1,"offer":"\#(offer)","id":"\#(appA)","opened":true}}"#)) == nil,
      "a catalog and a result at once are refused")
check(MacDockMessage.parse(data("{}")) == nil, "neither is refused")

// MARK: The host's catalogs

func installation(_ n: UInt64, executable: String = "/Applications/X.app/Contents/MacOS/X") -> MacDockInstallation {
    let stamp = MacDockInstallation.Stamp(device: 1, inode: n, size: 10, modified: 20)
    return MacDockInstallation(executablePath: executable, bundle: stamp, info: stamp, executable: stamp)
}
func entry(_ path: String, _ bundleID: String, _ name: String, running: Bool, dockPath: String? = nil,
           installation n: UInt64 = 1) -> MacDockEntry {
    MacDockEntry(bundlePath: path, bundleID: bundleID, name: name, running: running, dockPath: dockPath ?? path,
                 installation: installation(n))
}
let notes = entry("/Applications/Notes.app", "com.example.notes", "Notes", running: true)
let calendar = entry("/Applications/Calendar.app", "com.example.calendar", "Calendar", running: false)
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
let big = offers.issue((0..<70).map { entry("/Applications/A\($0).app", "a.\($0)", "A\($0)", running: false) },
                       for: s1, key: k1, scope: windowsMode, now: 300)
check(big.ids.count == MacDock.maxApps, "a catalog holds at most 64 apps")
offers.clear()
check(offers.isEmpty, "lock and Stop clear every catalog")

// MARK: Copy offers

let early = WindowOwnerLaunch.launchServices(Date(timeIntervalSince1970: 1_700_000_000))
let later = WindowOwnerLaunch.launchServices(Date(timeIntervalSince1970: 1_700_000_100))
let claude = entry("/Applications/Claude.app", "com.anthropic.claude", "Claude", running: true)
var copyOffers = MacDockOffers()
let issuedCopies = copyOffers.issueCopies([(pid: 11, launched: early), (pid: 22, launched: later)], entry: claude,
                                          verifiedPath: "/Applications/Claude.app", for: s1, key: k1, scope: windowsMode, now: 10_000)
let heldOffer = issuedCopies.offer.uuidString.lowercased()
let heldIDs = issuedCopies.ids.map { $0.uuidString.lowercased() }
check(!copyOffers.isEmpty, "a copy offer is held on its own")
check(copyOffers.resolveCopy(offer: heldOffer, id: heldIDs[0], for: s2, key: k1, scope: windowsMode, now: 10_000) == .stale,
      "another session's copy offer resolves nothing")
check(copyOffers.resolveCopy(offer: heldOffer, id: heldIDs[0], for: s1, key: k2, scope: windowsMode, now: 10_000) == .stale,
      "another key's copy offer resolves nothing")
check(copyOffers.resolveCopy(offer: heldOffer, id: heldIDs[0], for: s1, key: k1, scope: mirrorMode, now: 10_000) == .stale,
      "another selection's copy offer resolves nothing")
_ = copyOffers.issue([notes], for: s1, key: k1, scope: windowsMode, now: 10_000)
check(copyOffers.resolveCopy(offer: heldOffer, id: heldIDs[0], for: s1, key: k1, scope: windowsMode, now: 10_000)
          == .choice(claude, "/Applications/Claude.app", 11, early),
      "a fresh catalog leaves the copy offer, and the first resolve returns that copy")
check(copyOffers.resolveCopy(offer: heldOffer, id: heldIDs[1], for: s1, key: k1, scope: windowsMode, now: 10_001) == .stale,
      "the second resolve of a copy offer is stale")
let spaced = copyOffers.issueCopies([(pid: 11, launched: early), (pid: 22, launched: later)], entry: claude,
                                    verifiedPath: "/Applications/Claude.app", for: s1, key: k1, scope: windowsMode, now: 10_000)
let spacedOffer = spaced.offer.uuidString.lowercased(), spacedID = spaced.ids[0].uuidString.lowercased()
check(copyOffers.resolveCopy(offer: spacedOffer, id: spacedID, for: s1, key: k1, scope: windowsMode, now: 10_000.2) == .tooSoon,
      "a copy pick sooner than 0.5 s after this key's last open is ignored")
check(copyOffers.resolveCopy(offer: spacedOffer, id: spacedID, for: s1, key: k1, scope: windowsMode, now: 10_000.6)
          == .choice(claude, "/Applications/Claude.app", 11, early),
      "and that ignored pick did not use the offer up")
let expiring = copyOffers.issueCopies([(pid: 11, launched: early), (pid: 22, launched: later)], entry: claude,
                                      verifiedPath: "/Applications/Claude.app", for: s1, key: k2, scope: windowsMode, now: 20_000)
check(copyOffers.resolveCopy(offer: expiring.offer.uuidString.lowercased(), id: expiring.ids[0].uuidString.lowercased(),
                             for: s1, key: k2, scope: windowsMode, now: 20_060) == .stale,
      "after 60 s the copy offer is stale")
let forgotten = copyOffers.issueCopies([(pid: 11, launched: early), (pid: 22, launched: later)], entry: claude,
                                       verifiedPath: "/Applications/Claude.app", for: s2, key: k2, scope: mirrorMode, now: 21_000)
copyOffers.forget(s2)
check(copyOffers.resolveCopy(offer: forgotten.offer.uuidString.lowercased(), id: forgotten.ids[0].uuidString.lowercased(),
                             for: s2, key: k2, scope: mirrorMode, now: 21_001) == .stale,
      "a closed session's copy offer goes with it")
let revoked = copyOffers.issueCopies([(pid: 11, launched: early), (pid: 22, launched: later)], entry: claude,
                                     verifiedPath: "/Applications/Claude.app", for: s1, key: k2, scope: windowsMode, now: 22_000)
copyOffers.revoke(key: k2)
check(copyOffers.resolveCopy(offer: revoked.offer.uuidString.lowercased(), id: revoked.ids[0].uuidString.lowercased(),
                             for: s1, key: k2, scope: windowsMode, now: 22_001) == .stale,
      "revoking the key drops its copy offers")
let cleared = copyOffers.issueCopies([(pid: 11, launched: early), (pid: 22, launched: later)], entry: claude,
                                     verifiedPath: "/Applications/Claude.app", for: s1, key: k1, scope: windowsMode, now: 30_000)
copyOffers.clear()
check(copyOffers.isEmpty && copyOffers.resolveCopy(offer: cleared.offer.uuidString.lowercased(),
                                                   id: cleared.ids[0].uuidString.lowercased(),
                                                   for: s1, key: k1, scope: windowsMode, now: 30_001) == .stale,
      "lock and Stop clear every copy offer")

// MARK: Copy labels

let claudeRows = MacDockCopyLabels.make(name: "Claude", copies: [
    (pid: 22, launched: 1_700_000_100, frontTitle: "Later chat", hidden: false),
    (pid: 0, launched: 1_700_000_050, frontTitle: "No pid", hidden: false),
    (pid: 11, launched: 1_700_000_000, frontTitle: "Chat", hidden: false),
    (pid: 33, launched: nil, frontTitle: "No launch", hidden: false),
])
check(claudeRows?.map(\.label) == ["Claude", "Claude (2)"] && claudeRows?.map(\.pid) == [11, 22]
          && claudeRows?.map(\.detail) == ["Chat", "Later chat"] && claudeRows?.map(\.launched) == [1_700_000_000, 1_700_000_100],
      "two copies of Claude are Claude and Claude (2), in launch order, with the front window")
check(MacDockCopyLabels.make(name: "Claude", copies: [
    (pid: 11, launched: 1_700_000_000, frontTitle: "Chat", hidden: true),
    (pid: 22, launched: 1_700_000_100, frontTitle: "   ", hidden: false),
])?.map(\.detail) == ["Hidden", "No open window"], "a hidden copy says Hidden, and one with no title says No open window")
check(MacDockCopyLabels.make(name: "Claude", copies: [
    (pid: 11, launched: 1_700_000_000, frontTitle: "Only", hidden: false),
    (pid: -1, launched: 1_700_000_100, frontTitle: "Skipped", hidden: false),
]) == nil, "fewer than two copies that can be chosen is the refusal")
check(MacDockCopyLabels.make(name: "   ", copies: [
    (pid: 11, launched: 1, frontTitle: nil, hidden: false),
    (pid: 22, launched: 2, frontTitle: nil, hidden: false),
]) == nil, "a blank name is no list")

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

// MARK: A tap opens only the Dock entry the Mac lists now, installed as the catalog showed it

let linked = entry("/Applications/Utilities/Tool.app", "com.example.tool", "Tool", running: false,
                   dockPath: "/Users/u/Apps/Tool.app")
let dockNow = [MacDockLayout.Item(url: URL(fileURLWithPath: "/Applications/Calendar.app/"), running: false),
               MacDockLayout.Item(url: URL(fileURLWithPath: "/Users/u/Apps/./Tool.app"), running: false)]
check(calendar.stillDocked(in: dockNow), "a tile the Dock still lists is docked")
check(linked.stillDocked(in: dockNow), "a tile is matched by the path the Dock lists, not the app it leads to")
check(!notes.stillDocked(in: dockNow), "an app unpinned or quit since the catalog is no longer docked")
check(!calendar.stillDocked(in: []), "an empty Dock lists nothing")
check(!entry("/Applications/Calendar.app", "com.example.calendar", "Calendar", running: false,
             dockPath: "/Users/u/Apps/Calendar.app").stillDocked(in: dockNow),
      "a different tile leading to the same app is not this tile")

check(notes.isStill(bundlePath: "/Applications/Notes.app", bundleID: "com.example.notes", installation: installation(1)),
      "the same path, bundle id and installation are the same app")
check(!notes.isStill(bundlePath: "/Applications/Notes.app", bundleID: "com.example.notes", installation: installation(2)),
      "another installation at the same path, with the same bundle id, is not")
check(!notes.isStill(bundlePath: "/Applications/Notes.app", bundleID: "com.example.other", installation: installation(1)),
      "another bundle id is not")
check(!notes.isStill(bundlePath: "/Applications/Other.app", bundleID: "com.example.notes", installation: installation(1)),
      "a tile that now leads elsewhere is not")
check(!notes.isStill(bundlePath: nil, bundleID: nil, installation: nil), "an app that no longer verifies is not")
check(notes.iconKey != entry("/Applications/Notes.app", "com.example.notes", "Notes", running: true, installation: 2).iconKey,
      "an app replaced at the same path draws its own icon")
check(notes.iconKey == entry("/Applications/Notes.app", "com.example.notes", "Notes", running: false).iconKey,
      "the same installation keeps its icon")

// Real bundles on disk, in a scratch folder: the installation is read from file metadata.
let fm = FileManager.default
let scratch = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mac-dock-\(UUID().uuidString)")
func makeBundle(_ name: String, executable: String = "Tool", body: String = "#!/bin/sh\n", at time: Date? = nil) -> String {
    let bundle = scratch.appendingPathComponent(name)
    try? fm.removeItem(at: bundle)
    try! fm.createDirectory(at: bundle.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
    let info: NSDictionary = ["CFBundleIdentifier": "com.example.tool", "CFBundleExecutable": executable]
    try! info.write(to: bundle.appendingPathComponent("Contents/Info.plist"))
    let exe = bundle.appendingPathComponent("Contents/MacOS/Tool")
    try! Data(body.utf8).write(to: exe)
    if let time {
        for file in [exe, bundle.appendingPathComponent("Contents/Info.plist")] {
            try! fm.setAttributes([.modificationDate: time], ofItemAtPath: file.path)
        }
    }
    return bundle.path
}
let toolPath = makeBundle("Tool.app")
let tool = MacDockInstallation.read(bundlePath: toolPath)
check(tool != nil && tool?.executablePath == toolPath + "/Contents/MacOS/Tool", "a bundle's installation reads, with the executable its Info.plist names")
check(tool.map { $0.stillAt(toolPath) } == true && MacDockInstallation.read(bundlePath: toolPath) == tool,
      "read again, untouched, it is the same installation")
let exeURL = URL(fileURLWithPath: toolPath + "/Contents/MacOS/Tool")
let handle = try! FileHandle(forWritingTo: exeURL)
try! handle.write(contentsOf: Data("#!/bin/zz\n".utf8))   // the same size, rewritten in place
try! handle.close()
check(tool.map { $0.stillAt(toolPath) } == false, "an executable rewritten in place, at the same size, is another installation")
let fixed = Date(timeIntervalSince1970: 1_700_000_000)
let originalPath = makeBundle("Moved.app", at: fixed)
let original = MacDockInstallation.read(bundlePath: originalPath)
_ = makeBundle("Staged.app", at: fixed)
try! fm.removeItem(atPath: originalPath)
try! fm.moveItem(atPath: scratch.appendingPathComponent("Staged.app").path, toPath: originalPath)
let replaced = MacDockInstallation.read(bundlePath: originalPath)
check(original != nil && replaced != nil && original != replaced && original.map { $0.stillAt(originalPath) } == false,
      "another bundle moved into the same path, with the same id, contents, sizes and times, is another installation")
let infoURL = URL(fileURLWithPath: originalPath + "/Contents/Info.plist")
let before = MacDockInstallation.read(bundlePath: originalPath)
try! (["CFBundleIdentifier": "com.example.other", "CFBundleExecutable": "Tool"] as NSDictionary).write(to: infoURL)
check(before.map { $0.stillAt(originalPath) } == false, "an Info.plist changed in place is another installation")
let escaping = makeBundle("Escaping.app", executable: "../../outside")
try! Data("x".utf8).write(to: URL(fileURLWithPath: escaping + "/outside"))
check(MacDockInstallation.read(bundlePath: escaping) == nil, "an Info.plist naming an executable outside Contents/MacOS reads nothing")
let folder = makeBundle("Folder.app", executable: "Inner")
try! fm.createDirectory(atPath: folder + "/Contents/MacOS/Inner", withIntermediateDirectories: true)
check(MacDockInstallation.read(bundlePath: folder) == nil, "an executable that is a folder reads nothing")
check(MacDockInstallation.read(bundlePath: makeBundle("Missing.app", executable: "Gone")) == nil, "a missing executable reads nothing")
try! fm.removeItem(atPath: toolPath)
check(tool.map { $0.stillAt(toolPath) } == false && MacDockInstallation.read(bundlePath: toolPath) == nil,
      "a removed app has no installation")

// An open's last check, right before each act (open, reopen, activation): the Dock read first, then the app the
// listed tile leads to and the installation there, read after it.
final class DockNow: @unchecked Sendable { var items: [MacDockLayout.Item] = []; var during: (() -> Void)? }
let actPath = MacDockActCheck.target(of: URL(fileURLWithPath: makeBundle("Act.app"))), dockNowBox = DockNow()
let linkPath = scratch.appendingPathComponent("Pinned.app").path
try! fm.createSymbolicLink(atPath: linkPath, withDestinationPath: actPath)
func actCheck(listed: String) -> MacDockActCheck {
    MacDockActCheck(entry: MacDockEntry(bundlePath: actPath, bundleID: "com.example.tool", name: "Act", running: false,
                                        dockPath: listed, installation: MacDockInstallation.read(bundlePath: actPath)!),
                    dock: { dockNowBox.during?(); return dockNowBox.items })
}
let actTile = MacDockLayout.Item(url: URL(fileURLWithPath: actPath), running: false)
let linkTile = MacDockLayout.Item(url: URL(fileURLWithPath: linkPath), running: false)
let act = actCheck(listed: actPath), linkedAct = actCheck(listed: linkPath)
dockNowBox.items = [actTile, linkTile]
check(act.verdict() == .allowed && act.allows() && act.note(.allowed) == nil && linkedAct.verdict() == .allowed,
      "an open acts while the Dock lists its tile, directly or through a link, leading to the installation the catalog showed")
dockNowBox.items = []
let unpinnedVerdict = act.verdict()
dockNowBox.items = [actTile, linkTile]
let otherPath = makeBundle("Other.app")
try! fm.removeItem(atPath: linkPath)
try! fm.createSymbolicLink(atPath: linkPath, withDestinationPath: otherPath)
let redirectedVerdict = linkedAct.verdict()
dockNowBox.during = { _ = makeBundle("Act.app", body: "#!/bin/sh\nexit 1\n") }
let replacedDuringRead = act.verdict()
dockNowBox.during = nil
check(unpinnedVerdict == .undocked && redirectedVerdict == .replaced && replacedDuringRead == .replaced && !act.allows()
          && act.note(.undocked) == "Act is no longer in the Mac’s Dock.",
      "unpinned with its bundle still installed, its tile redirected to another app, or replaced while the Dock was read: it acts on nothing")
try? fm.removeItem(at: scratch)

// MARK: Full Screen Mirror: the control grant, the display and the running copy, checked right before acting

check(MacDockMirrorGate.sameControl(tapped: control, current: control), "a tap under the current control grant may act")
check(!MacDockMirrorGate.sameControl(tapped: control, current: "5e6f7081-92a3-4ebf-80d1-4c5d6e7f8091"),
      "a tap from before Stop Control and Start Control again may not")
check(!MacDockMirrorGate.sameControl(tapped: nil, current: control), "a tap that names no control grant may not")
check(!MacDockMirrorGate.sameControl(tapped: control, current: nil), "with Control off on the Mac, nothing may act")

let mirrorUUID = "6f708192-a3b4-4fc0-81e2-5d6e7f8091a2"
let mirrorBounds = CGRect(x: 0, y: 0, width: 1512, height: 982)
func display(online: Bool = true, active: Bool = true, uuid: String? = mirrorUUID.uppercased(),
             bounds: CGRect = mirrorBounds) -> MacDockMirrorGate.Display {
    .init(online: online, active: active, uuid: uuid, bounds: bounds)
}
check(MacDockMirrorGate.sameDisplay(display(), uuid: mirrorUUID, bounds: mirrorBounds), "the same display, where it was, may act")
check(!MacDockMirrorGate.sameDisplay(display(online: false), uuid: mirrorUUID, bounds: mirrorBounds), "a disconnected display may not")
check(!MacDockMirrorGate.sameDisplay(display(active: false), uuid: mirrorUUID, bounds: mirrorBounds), "a sleeping display may not")
check(!MacDockMirrorGate.sameDisplay(display(uuid: "7081..."), uuid: mirrorUUID, bounds: mirrorBounds),
      "another display under the same number may not")
check(!MacDockMirrorGate.sameDisplay(display(uuid: nil), uuid: mirrorUUID, bounds: mirrorBounds), "a display with no identity may not")
check(!MacDockMirrorGate.sameDisplay(display(bounds: mirrorBounds.offsetBy(dx: 1512, dy: 0)), uuid: mirrorUUID, bounds: mirrorBounds),
      "a display moved or resized since may not")

let toolEntry = MacDockEntry(bundlePath: "/Applications/Tool.app", bundleID: "com.example.tool", name: "Tool", running: true,
                             dockPath: "/Applications/Tool.app", installation: installation(1))
func instance(pid: Int32 = 501, terminated: Bool = false, bundleID: String? = "com.example.tool",
              path: String? = "/Applications/Tool.app") -> MacDockMirrorGate.Instance {
    .init(pid: pid, terminated: terminated, bundleID: bundleID, bundlePath: path)
}
func effect(_ lookedUp: Int32?, _ now: MacDockMirrorGate.Instance?, restricted: Bool = true,
            admitted: Bool = true) -> MacDockMirrorGate.Effect {
    MacDockMirrorGate.effect(for: toolEntry, lookedUp: lookedUp, now: now, restricted: restricted, admitted: admitted)
}
check(effect(501, instance()) == .bringForward(501),
      "a picture that lists its processes brings forward that same running copy, through Accessibility")
check(effect(501, nil) == .refuse, "an app that quit since it was looked up is refused, never launched outside the picture")
check(effect(501, instance(terminated: true)) == .refuse, "an app quitting now is refused")
check(effect(501, instance(pid: 502)) == .refuse, "another process is refused")
check(effect(nil, nil) == .refuse, "a closed app is refused where the picture lists its processes")
check(effect(501, instance(bundleID: "com.example.other")) == .refuse, "a process that is now another app is refused")
check(effect(501, instance(path: "/Users/u/Tool.app")) == .refuse, "a copy from another path is refused")
check(effect(501, instance(), admitted: false) == .refuse, "a process the picture no longer admits is refused")
check(effect(nil, nil, restricted: false) == .open && effect(501, nil, restricted: false) == .open,
      "where the picture is the whole display, the app opens as a click on its Dock tile does")
func chosenEffect(_ lookedUp: Int32?, _ now: MacDockMirrorGate.Instance?, restricted: Bool = false,
                  admitted: Bool = true) -> MacDockMirrorGate.Effect {
    MacDockMirrorGate.effect(for: toolEntry, lookedUp: lookedUp, now: now, restricted: restricted, admitted: admitted,
                             chosen: true)
}
check(chosenEffect(501, instance()) == .bringForward(501),
      "a chosen copy is brought forward by pid, and Launch Services is not asked to open the app by name")
check(chosenEffect(501, instance(pid: 502)) == .refuse, "a chosen copy that is now another pid is refused")
check(chosenEffect(501, instance(terminated: true)) == .refuse, "a chosen copy that has quit is refused")
check(chosenEffect(501, instance(bundleID: "com.example.other")) == .refuse, "a chosen copy that is now another app is refused")
check(MacDockMirrorGate.effect(for: toolEntry, lookedUp: nil, now: nil, restricted: false, admitted: true, chosen: false) == .open,
      "a single copy, not chosen, still opens where the picture is the whole display")

print("mac-dock: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
