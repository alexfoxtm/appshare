// The live exact offer's installed page:
//
//   Tests/checks/exact-offer-installed-page/run.sh
//
// The server needs Network.framework and the whole host, so a pure check cannot start one. The
// wiring in StreamCoordinator.swift is read as text, and the page it publishes is built with the
// host's real InstalledPickerSection from a fixture catalog. The running-window picker keeps its
// own state: it is never relabelled as the installed catalog.
import Foundation

var cases = 0, failures = 0
func check(_ ok: Bool, _ what: String) {
    cases += 1
    print((ok ? "ok   " : "FAIL ") + what)
    if !ok { failures += 1 }
}

// MARK: the wiring, read as text

let root = ProcessInfo.processInfo.environment["CHECK_ROOT"].map { URL(fileURLWithPath: $0) } ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
func source(_ path: String) -> String {
    (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
}
/// One member function's text, from its signature to the next closing brace at member indentation.
func body(of signature: String, in text: String) -> String? {
    guard let start = text.range(of: signature),
          let end = text.range(of: "\n    }\n", range: start.upperBound..<text.endIndex) else { return nil }
    return String(text[start.lowerBound..<end.upperBound])
}

let coordinator = source("Sources/SillHost/StreamCoordinator.swift")
check(!coordinator.isEmpty, "StreamCoordinator.swift is read (\(root.path))")

let exactBranch = "if let modes = viewerModes[id], modes.isSingleWindowV2 {"
let choiceCall = "handleSingleWindowChoice(message, from: connection, session: modes, foreground: foreground)"
var branch = ""
if let start = coordinator.range(of: exactBranch), let end = coordinator.range(of: choiceCall, range: start.upperBound..<coordinator.endIndex) {
    branch = String(coordinator[start.upperBound..<end.lowerBound])
}
check(!branch.isEmpty, "the single-window v2 branch is found, up to its exact-window choice call")
/// The text between the braces that follow `signature`, matched by depth.
func block(after signature: String, in text: String) -> Range<String.Index>? {
    guard let sig = text.range(of: signature),
          let open = text.range(of: "{", range: sig.upperBound..<text.endIndex) else { return nil }
    var depth = 0
    var i = open.lowerBound
    while i < text.endIndex {
        if text[i] == "{" { depth += 1 }
        if text[i] == "}" {
            depth -= 1
            if depth == 0 { return open.upperBound..<i }
        }
        i = text.index(after: i)
    }
    return nil
}

let publishCall = "publishInstalledPickerPage(from: connection, session: modes, foreground: foreground)"
let askBlock = block(after: "if let ask = InstalledChooser.parseRequest(message.payload)", in: branch)
let switchBlock = block(after: "switch ask", in: branch)
check(askBlock != nil, "the branch parses the ask")
var switchInsideAsk = false
if let askBlock, let switchBlock {
    switchInsideAsk = askBlock.contains(switchBlock.lowerBound) && switchBlock.upperBound <= askBlock.upperBound
}
check(switchInsideAsk, "the parsed ask is switched on")

// The catalog arm runs to the next case label, or to the switch's close when it is the last case.
var catalogArm: String?
if let switchBlock {
    let arms = branch[switchBlock]
    if let caseAt = arms.range(of: "case .catalog:") {
        let after = arms[caseAt.upperBound...]
        let end = after.range(of: "case ")?.lowerBound ?? after.endIndex
        catalogArm = String(after[..<end])
    }
}
check(catalogArm != nil, "the catalog case is handled in that branch")
check(catalogArm?.contains(publishCall) == true, "the catalog case publishes the installed page")

var returnsAfterSwitch = false
if let askBlock, let switchBlock, switchBlock.upperBound <= askBlock.upperBound {
    returnsAfterSwitch = branch[switchBlock.upperBound..<askBlock.upperBound].contains("return")
}
check(catalogArm?.contains("return") == true || returnsAfterSwitch,
      "the catalog ask returns before the exact window choice")

let publish = body(of: "private func publishInstalledPickerPage(", in: coordinator) ?? ""
check(!publish.isEmpty, "publishInstalledPickerPage is found")
check(publish.contains("InstalledPickerSection.state(offer: offer, catalog:"),
      "it builds the page with the live offer and the installed catalog")
check(publish.contains("publishPicker(id)"), "it publishes on the asking connection's window list")
check(publish.contains("session.selected == selection") && publish.contains("singleWindowChoices[id]?.request == offer"),
      "it publishes only while the same selection and exact offer are live")
for forbidden in ["handleSingleWindowChoice", "chooseWindow", "startSingleWindow", "permitsPicker", "allApps"] {
    check(!publish.contains(forbidden), "it never routes through or flips \(forbidden)")
}

let picker = body(of: "private func pickerState(for id: ObjectIdentifier) -> WindowPickerState? {", in: coordinator) ?? ""
check(!picker.isEmpty, "pickerState is found")
check(!picker.contains("installedCatalog"), "the running-window picker is never given the installed catalog")
check(!picker.contains("catalog ="), "the running-window picker sets no catalog at all")
check(!coordinator.contains("WindowPickerState.installedCatalog"),
      "nothing in the coordinator labels a picker as catalog installed; the installed page comes from InstalledPickerSection")

check(coordinator.contains("list.windowPicker = singleWindowInstalledPage(for: id) ?? pickerState(for: id)"),
      "the window list takes the installed page before the running-window state")

let installedPage = body(of: "private func singleWindowInstalledPage(for id: ObjectIdentifier)", in: coordinator) ?? ""
check(!installedPage.isEmpty, "singleWindowInstalledPage is found")
check(installedPage.contains("session.isSingleWindowV2") && installedPage.contains("session.selected?.singleRequest == page.offer"),
      "the installed page is read only on a live v2 exact offer")
check(installedPage.contains("return page.page"), "it returns the published page")

// MARK: the page, with the host's real builder

let fm = FileManager.default
let fixture = fm.temporaryDirectory.appendingPathComponent("exact-offer-installed-page-\(UUID().uuidString)")
defer { try? fm.removeItem(at: fixture) }
let applications = fixture.appendingPathComponent("Applications")
let home = fixture.appendingPathComponent("Home")
try! fm.createDirectory(at: home, withIntermediateDirectories: true)
func app(_ name: String, id: String) {
    let bundle = applications.appendingPathComponent(name)
    let contents = bundle.appendingPathComponent("Contents")
    let macos = contents.appendingPathComponent("MacOS")
    try! fm.createDirectory(at: macos, withIntermediateDirectories: true)
    let plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundlePackageType": "APPL", "CFBundleExecutable": "App"]
    try! PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        .write(to: contents.appendingPathComponent("Info.plist"))
    let executable = macos.appendingPathComponent("App")
    try! "#!/bin/sh\nexit 0\n".write(to: executable, atomically: true, encoding: .utf8)
    try! fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
}
app("Browser.app", id: "com.example.Browser")
app("Editor.app", id: "com.example.Editor")
app("Host.app", id: "com.example.Host")
let catalog = InstalledOfferCatalog.listing(in: [applications.path],
                                            reach: InstalledApps.Reach(home: home.path),
                                            ownBundleID: "me.saffer.sill.mac", ownBundlePath: nil)
check(catalog.apps.count == 3, "the fixture catalog lists the three user-facing apps")

let offer = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
let runningOffer = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
let page = InstalledPickerSection.state(offer: offer, catalog: catalog)
check(page?.catalog == WindowPickerState.installedCatalog, "the published page names the installed catalog")
check(page?.offer == offer, "the published page carries the exact offer")
check(page?.state == .ready, "the published page is ready")
check(page?.choices?.map(\.app) == catalog.apps.map(\.name), "the published page lists the installed apps")
check(page?.choices?.map(\.title) == catalog.apps.map(\.name), "each row's title is the app's display name")
check(page?.choices?.allSatisfy { InstalledOfferCatalog.isOpaqueID($0.id) } == true,
      "every row id is opaque")
let ids = page?.choices?.map(\.id) ?? []
check(Set(ids).count == ids.count, "no row id repeats")
check(page?.choices?.allSatisfy { $0.bundleID == nil } == true, "no row carries a bundle id")
check(page?.icons == nil, "no icon format is advertised when no row has an icon")

check(!InstalledOfferCatalog.isOpaqueID("00000000-0000-0000-0000-000000000000"),
      "the zero id is not opaque")
check(!InstalledOfferCatalog.isOpaqueID(offer.uppercased()), "an uppercase id is not opaque")
check(!InstalledOfferCatalog.isOpaqueID("not-a-uuid"), "a non-UUID is not opaque")

// What the same connection would otherwise see: the running-window rows, with no catalog named.
let running = WindowPickerState(state: .ready, offer: runningOffer,
                                choices: [.init(id: "cccccccc-cccc-4ccc-8ccc-cccccccccccc",
                                                app: "Running", title: "Running Window")])
check(running.catalog == nil, "the running-window picker names no catalog")
check(running.offer != offer, "it is not the exact offer")
func published(installed: WindowPickerState?, running: WindowPickerState) -> WindowPickerState { installed ?? running }
check(published(installed: page, running: running) == page,
      "after the ask, the exact offer's installed page is what is published")
check(published(installed: page, running: running).offer == offer,
      "and it is for that offer, not the running list's")
check(published(installed: nil, running: running) == running,
      "without the ask, the running-window rows are published unchanged")
check(published(installed: nil, running: running).catalog == nil,
      "never relabelled as the installed catalog")

print("\(cases - failures) of \(cases) checks passed")
exit(failures == 0 ? 0 : 1)
