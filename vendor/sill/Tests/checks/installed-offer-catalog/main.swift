// InstalledOfferCatalog (Sources/SillHost/InstalledOfferCatalog.swift) on fixture applications:
// only apps with a user interface are listed; Sill, helpers, services and background-only apps are
// not; and an id resolves once, in its own offer, only while its bundle is the same app.
//
//   swiftc -O Sources/SillHost/InstalledApps.swift Sources/SillHost/InstalledOfferCatalog.swift \
//       Tests/checks/installed-offer-catalog/main.swift -o .build/checks/installed-offer-catalog/check \
//       && .build/checks/installed-offer-catalog/check
import Foundation

var failures = 0
var cases = 0
func check(_ ok: Bool, _ what: String) {
    cases += 1
    print((ok ? "ok   " : "FAIL ") + what)
    if !ok { failures += 1 }
}

let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent("installed-offer-catalog-\(UUID().uuidString)")
defer { try? fm.removeItem(at: root) }
let applications = root.appendingPathComponent("Applications")

/// One fixture .app Bundle(url:) reads: an Info.plist with an identifier and an executable.
func app(_ name: String, id: String, info extra: [String: Any] = [:]) {
    let bundle = applications.appendingPathComponent(name)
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
app("Host Helper.app", id: "com.example.Host.helper")                 // a helper of Host
app("Agent.app", id: "com.example.Agent", info: ["LSUIElement": true]) // an agent with no Dock UI
app("Daemon.app", id: "com.example.Daemon", info: ["LSBackgroundOnly": true])
app("Service.app", id: "com.example.Service", info: ["XPCService": ["ServiceType": "Application"]])
app("Sill.app", id: "me.saffer.sill.mac")                             // this host itself

let home = root.appendingPathComponent("Home")
try! fm.createDirectory(at: home, withIntermediateDirectories: true)
let found = InstalledApps.find(in: [applications.path], reach: InstalledApps.Reach(home: home.path))
check(found.count == 8, "the fixture folder has all eight apps before the catalog filters")

var offer = InstalledOfferCatalog.listing(in: [applications.path],
                                         reach: InstalledApps.Reach(home: home.path),
                                         ownBundleID: "me.saffer.sill.mac", ownBundlePath: nil)
let listed = Set(offer.apps.map(\.bundleID))
check(listed == ["com.example.Browser", "com.example.Editor", "com.example.Host"],
      "only apps with a user interface are listed, not Sill, a helper, a service, an agent or a background app")
check(offer.apps.allSatisfy { InstalledOfferCatalog.isOpaqueID($0.id) },
      "every row id is a canonical lowercase UUID, never the zero one")
check(Set(offer.apps.map(\.id)).count == offer.apps.count, "every row id is distinct")
check(offer.apps.map(\.name) == ["Browser", "Editor", "Host"], "the rows keep the Apps list's order")

var uppercaseOffer = InstalledOfferCatalog.listing(in: [applications.path],
                                                  reach: InstalledApps.Reach(home: home.path),
                                                  ownBundleID: "me.saffer.sill.mac", ownBundlePath: nil,
                                                  makeID: { UUID().uuidString })
check(uppercaseOffer.apps.count == 3, "an id made in uppercase is still listed")
check(uppercaseOffer.apps.allSatisfy { InstalledOfferCatalog.isOpaqueID($0.id) },
      "and each is a canonical lowercase UUID")

let editor = offer.apps.first { $0.bundleID == "com.example.Editor" }!
check(offer.resolve(editor.id) == editor, "a listed id resolves to its app")
check(offer.resolve(editor.id) == nil, "a repeated id resolves to nothing")
check(offer.resolve(editor.id) == nil, "and stays unresolved after that")
check(offer.resolve("00000000-0000-0000-0000-000000000000") == nil, "an id no row has resolves to nothing")

var anotherOffer = InstalledOfferCatalog.listing(in: [applications.path],
                                                reach: InstalledApps.Reach(home: home.path),
                                                ownBundleID: "me.saffer.sill.mac", ownBundlePath: nil)
check(anotherOffer.resolve(editor.id) == nil, "another offer's id is foreign and resolves to nothing")

var staleOffer = InstalledOfferCatalog.listing(in: [applications.path],
                                              reach: InstalledApps.Reach(home: home.path),
                                              ownBundleID: "me.saffer.sill.mac", ownBundlePath: nil)
let browser = staleOffer.apps.first { $0.bundleID == "com.example.Browser" }!
try! fm.removeItem(at: applications.appendingPathComponent("Browser.app"))
check(staleOffer.resolve(browser.id) == nil, "an id whose bundle was removed is stale and resolves to nothing")

var replacedOffer = InstalledOfferCatalog.listing(in: [applications.path],
                                                 reach: InstalledApps.Reach(home: home.path),
                                                 ownBundleID: "me.saffer.sill.mac", ownBundlePath: nil)
let host = replacedOffer.apps.first { $0.bundleID == "com.example.Host" }!
app("Host.app", id: "com.example.SomethingElse")
check(replacedOffer.resolve(host.id) == nil, "an id whose bundle was replaced is stale and resolves to nothing")

let repeatedID = UUID().uuidString.lowercased()
var made = 0
var poisoned = InstalledOfferCatalog.listing(in: [applications.path],
                                             reach: InstalledApps.Reach(home: home.path),
                                             ownBundleID: "me.saffer.sill.mac", ownBundlePath: nil,
                                             makeID: {
    made += 1
    return made <= 2 ? repeatedID : UUID().uuidString.lowercased()
})
check(!poisoned.apps.contains { $0.id == repeatedID }, "an id made for two apps names neither")
check(poisoned.resolve(repeatedID) == nil, "and that repeated id resolves to nothing")

print("\(cases - failures) of \(cases) checks passed")
exit(failures == 0 ? 0 : 1)
