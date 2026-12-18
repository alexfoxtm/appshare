// InstalledPickerSection (Sources/SillHost/InstalledPickerSection.swift): the installed section of
// a window list, built from one InstalledOfferCatalog offer. Every row is {id, app, title} for a
// canonical nonzero lowercase UUID; a non-opaque or repeated id is left out; an iconPNG appears only
// from bytes WindowPickerIcon.encode accepts; and no bundle id, path, pid or window number is written.
import Foundation

var failures = 0
var cases = 0
func check(_ ok: Bool, _ what: String) {
    cases += 1
    print((ok ? "ok   " : "FAIL ") + what)
    if !ok { failures += 1 }
}

let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent("installed-picker-section-\(UUID().uuidString)")
defer { try? fm.removeItem(at: root) }
let applications = root.appendingPathComponent("Applications")
let home = root.appendingPathComponent("Home")
try! fm.createDirectory(at: home, withIntermediateDirectories: true)

/// One fixture .app Bundle(url:) reads: an Info.plist with an identifier and an executable.
func app(_ name: String, id: String, info extra: [String: Any] = [:], in folder: URL? = nil) {
    let bundle = (folder ?? applications).appendingPathComponent(name)
    let contents = bundle.appendingPathComponent("Contents")
    let macos = contents.appendingPathComponent("MacOS")
    try! fm.createDirectory(at: macos, withIntermediateDirectories: true)
    var plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundlePackageType": "APPL",
                               "CFBundleExecutable": "App"]
    for (key, value) in extra { plist[key] = value }
    try! PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        .write(to: contents.appendingPathComponent("Info.plist"))
    let executable = macos.appendingPathComponent("App")
    try! "#!/bin/sh\nexit 0\n".write(to: executable, atomically: true, encoding: .utf8)
    try! fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
}

app("Browser.app", id: "com.example.Browser")
app("Editor.app", id: "com.example.Editor")
app("Host.app", id: "com.example.Host")
app("Host Helper.app", id: "com.example.Host.helper")
app("Agent.app", id: "com.example.Agent", info: ["LSUIElement": true])

let rowIDs = ["11111111-1111-4111-8111-111111111111",
              "22222222-2222-4222-8222-222222222222",
              "33333333-3333-4333-8333-333333333333"]
var made = 0
let catalog = InstalledOfferCatalog.listing(in: [applications.path],
                                            reach: InstalledApps.Reach(home: home.path),
                                            ownBundleID: "me.saffer.sill.mac", ownBundlePath: nil,
                                            makeID: {
    let id = rowIDs[made % rowIDs.count]
    made += 1
    return id
})
check(catalog.apps.map(\.bundleID) == ["com.example.Browser", "com.example.Editor", "com.example.Host"],
      "three user-facing apps, in the Apps list's order")

let offer = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
let section = InstalledPickerSection.state(offer: offer, catalog: catalog)
check(section?.state == .ready, "the section is a ready window picker")
check(section?.catalog == WindowPickerState.installedCatalog, "it names the installed catalog")
check(section?.offer == offer, "it carries the offer's canonical id")
check(section?.choices?.map(\.id) == catalog.apps.map(\.id), "one row per app, in the catalog's order")
check(section?.choices?.map(\.app) == catalog.apps.map(\.name), "app is the display name")
check(section?.choices?.map(\.title) == catalog.apps.map(\.name), "title is the same display name")
check(section?.choices?.allSatisfy {
    $0.kind == nil && $0.appID == nil && $0.detail == nil && $0.bundleID == nil
        && $0.virtualDesktop == nil && $0.mirrorFocusable == nil
} == true, "a row carries nothing but id, app and title")
check(section?.choices?.allSatisfy { InstalledOfferCatalog.isOpaqueID($0.id) } == true,
      "every row id is a canonical nonzero lowercase UUID")

// The phone's side of the same object: only the named keys, and the app's own name, never where it is.
let encoded = Wire.encode(section!)
let object = try! JSONSerialization.jsonObject(with: encoded) as! [String: Any]
check(Set(object.keys) == ["version", "state", "offer", "choices", "catalog"],
      "the JSON object is the windowPicker value with no other key")
let rows = object["choices"] as! [[String: Any]]
check(rows.allSatisfy { Set($0.keys) == ["id", "app", "title"] }, "each JSON row is exactly {id, app, title}")
let text = String(decoding: encoded, as: UTF8.self)
check(!text.contains("com.example") && !text.contains(applications.path) && !text.contains("bundleID"),
      "no bundle id or path is written")
check(!text.contains("pid") && !text.contains("windowID"), "no pid or window number is written")

// An offer id that a phone could not name back is refused whole.
for bad in ["", "not-a-uuid", offer.uppercased(), "00000000-0000-0000-0000-000000000000",
            "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa "] {
    check(InstalledPickerSection.state(offer: bad, catalog: catalog) == nil, "a non-opaque offer id is refused")
}

// Icons: only bytes the icon format accepts ride a row, and a bad one is dropped, not the row.
let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAADgAAAA4CAYAAACohjseAAAAWklEQVR4nO3PsQ0AMAjAMP5/mp6BUnnIHs/O7M/N9QAgIOD9BCAg4L8B1gOsB1gPsB5gPcB6gPUA6wHWA6wHWA+wHmA9wHqA9QDrAdYDrAdYD7AeYD3AeoD1HnXiaOk3zCixAAAAAElFTkSuQmCC")!
let browser = catalog.apps.first { $0.bundleID == "com.example.Browser" }!
let editor = catalog.apps.first { $0.bundleID == "com.example.Editor" }!
let withIcons = InstalledPickerSection.state(offer: offer, catalog: catalog,
                                             icons: [browser.bundleID: png, editor.bundleID: Data([1, 2, 3])])
check(withIcons?.choices?.first?.iconPNG == WindowPickerIcon.encode(png), "a valid PNG rides its row, encoded")
check(withIcons?.choices?[1].iconPNG == nil, "bytes the icon format refuses are omitted")
check(withIcons?.icons == WindowPickerIcon.version, "the section advertises icons only when one rides it")
check(section?.icons == nil, "no icons, no icon format")

// A row whose made id is not opaque never reaches the section.
var mixedMade = 0
let mixedIDs = ["not-a-uuid", rowIDs[1], "00000000-0000-0000-0000-000000000000"]
let mixed = InstalledOfferCatalog.listing(in: [applications.path],
                                          reach: InstalledApps.Reach(home: home.path),
                                          ownBundleID: "me.saffer.sill.mac", ownBundlePath: nil,
                                          makeID: {
    let id = mixedIDs[mixedMade % mixedIDs.count]
    mixedMade += 1
    return id
})
let mixedSection = InstalledPickerSection.state(offer: offer, catalog: mixed)
check(mixedSection?.choices?.count == 1, "rows with a non-opaque id are left out")
check(mixedSection?.choices?.allSatisfy { InstalledOfferCatalog.isOpaqueID($0.id) } == true,
      "only opaque rows remain")

// A catalog larger than one offer may carry: the section stops at maxChoices × maxPages rows.
let manyApplications = root.appendingPathComponent("ManyApplications")
for index in 1...481 {
    app(String(format: "Bulk %03d.app", index), id: "com.example.bulk\(index)", in: manyApplications)
}
let many = InstalledOfferCatalog.listing(in: [manyApplications.path],
                                        reach: InstalledApps.Reach(home: home.path),
                                        ownBundleID: "me.saffer.sill.mac", ownBundlePath: nil)
check(many.apps.count == 481, "a large catalog lists every app")
let manySection = InstalledPickerSection.state(offer: offer, catalog: many)
let cap = WindowPickerState.maxChoices * WindowPickerState.maxPages
check(manySection?.choices?.count == cap, "a section holds at most maxChoices × maxPages rows")
check(manySection?.choices?.map(\.id) == Array(many.apps.prefix(cap).map(\.id)),
      "the rows are the catalog's first maxChoices × maxPages apps, in its order")

print("\(cases - failures) of \(cases) checks passed")
exit(failures == 0 ? 0 : 1)
