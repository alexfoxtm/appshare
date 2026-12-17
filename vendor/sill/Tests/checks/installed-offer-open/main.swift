// One live exact offer's installed-row open:
//
//   Tests/checks/installed-offer-open/run.sh
//
// InstalledOfferOpen is run against a fixture catalog and a fake opener: a known id opens the app
// without activating it, a running bundle is left alone, a launch error is reported, and a spent or
// unknown id calls no opener. StreamCoordinator.swift and StreamServer.swift are read as text for
// the wiring a check cannot start (the server needs Network.framework and the whole host).
import AppKit

var cases = 0, failures = 0
func check(_ ok: Bool, _ what: String) {
    cases += 1
    print((ok ? "ok   " : "FAIL ") + what)
    if !ok { failures += 1 }
}

// MARK: the decision, with the host's real catalog and a fake opener

let fm = FileManager.default
let fixture = fm.temporaryDirectory.appendingPathComponent("installed-offer-open-\(UUID().uuidString)")
defer { try? fm.removeItem(at: fixture) }
let applications = fixture.appendingPathComponent("Applications")
let home = fixture.appendingPathComponent("Home")
try! fm.createDirectory(at: home, withIntermediateDirectories: true)

/// One fixture .app Bundle(url:) reads: an Info.plist with an identifier and an executable.
func app(_ name: String, id: String) {
    let bundle = applications.appendingPathComponent(name)
    let contents = bundle.appendingPathComponent("Contents")
    let macos = contents.appendingPathComponent("MacOS")
    try! fm.createDirectory(at: macos, withIntermediateDirectories: true)
    let plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundlePackageType": "APPL",
                               "CFBundleExecutable": "App"]
    try! PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        .write(to: contents.appendingPathComponent("Info.plist"))
    let executable = macos.appendingPathComponent("App")
    try! "#!/bin/sh\nexit 0\n".write(to: executable, atomically: true, encoding: .utf8)
    try! fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
}
app("Browser.app", id: "com.example.Browser")
app("Editor.app", id: "com.example.Editor")

func catalog() -> InstalledOfferCatalog {
    InstalledOfferCatalog.listing(in: [applications.path],
                                  reach: InstalledApps.Reach(home: home.path),
                                  ownBundleID: "me.saffer.sill.mac", ownBundlePath: nil)
}

let offer = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
let otherOffer = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
let unknownID = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"

/// A catalog and one of its ids: each catalog mints its own ids, so they are read together.
func fresh() -> (catalog: InstalledOfferCatalog, id: String) {
    let listed = catalog()
    return (listed, listed.apps.first { $0.bundleID == "com.example.Browser" }!.id)
}

var launches: [(URL, NSWorkspace.OpenConfiguration)] = []
let closed = InstalledAppOpen.Opener(isRunning: { _ in false },
                                    launch: { launches.append(($0, $1)); return nil })

var live = fresh().catalog
let browserID = live.apps.first { $0.bundleID == "com.example.Browser" }!.id
if let launch = InstalledOfferOpen.launch(offer: offer, id: browserID, liveOffer: offer, catalog: &live) {
    let reply = await InstalledOfferOpen.reply(for: launch, offer: offer, id: browserID, using: closed)
    check(reply.result == .opened && reply.offer == offer && reply.id == browserID,
          "a known id opens and the reply echoes the ask")
    check(launches.count == 1, "one open ask launches once")
    check(launches.first?.0 == launch.url, "the verified bundle url is the one opened")
    check(launches.first?.1.activates == false, "the open does not activate the app")
    check(launches.first?.1.createsNewApplicationInstance == false, "the open starts no new instance")
    check(launches.first?.1.allowsRunningApplicationSubstitution == false, "the open allows no substitution")
} else {
    check(false, "a listed id resolves through the decision type")
}

let spent = InstalledOfferOpen.launch(offer: offer, id: browserID, liveOffer: offer, catalog: &live)
check(spent == nil, "a second resolve of the same id resolves to nothing")
check(launches.count == 1, "a spent id calls no opener")

let unknown = InstalledOfferOpen.launch(offer: offer, id: unknownID, liveOffer: offer, catalog: &live)
check(unknown == nil, "an unknown id resolves to nothing")
check(launches.count == 1, "an unknown id calls no opener")

let runningOffer = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
var notLive = catalog()
let notLiveID = notLive.apps.first { $0.bundleID == "com.example.Browser" }!.id
check(InstalledOfferOpen.launch(offer: offer, id: notLiveID, liveOffer: otherOffer, catalog: &notLive) == nil,
      "an ask for another offer resolves to nothing")
check(launches.count == 1, "an ask for another offer calls no opener")

launches = []
let running = InstalledAppOpen.Opener(isRunning: { $0 == "com.example.Browser" },
                                      launch: { launches.append(($0, $1)); return nil })
var runningCatalog = catalog()
let runningID = runningCatalog.apps.first { $0.bundleID == "com.example.Browser" }!.id
if let launch = InstalledOfferOpen.launch(offer: runningOffer, id: runningID, liveOffer: runningOffer,
                                         catalog: &runningCatalog) {
    let reply = await InstalledOfferOpen.reply(for: launch, offer: runningOffer, id: runningID, using: running)
    check(reply.result == .alreadyOpen, "a running bundle is already open")
    check(launches.isEmpty, "a running bundle is not launched again")
} else {
    check(false, "the running bundle's id resolves")
}

launches = []
let failing = InstalledAppOpen.Opener(
    isRunning: { _ in false },
    launch: { _, _ in NSError(domain: "check", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not open."]) })
var failingCatalog = catalog()
let failingID = failingCatalog.apps.first { $0.bundleID == "com.example.Browser" }!.id
if let launch = InstalledOfferOpen.launch(offer: offer, id: failingID, liveOffer: offer,
                                         catalog: &failingCatalog) {
    let reply = await InstalledOfferOpen.reply(for: launch, offer: offer, id: failingID, using: failing)
    check(reply.result == .couldNotOpen, "a launch error is couldNotOpen")
    check(reply.note == "Could not open.", "the launch error's sentence is the note")
} else {
    check(false, "the failing app's id resolves")
}

// MARK: the live-offer decision, before and after the launch await

/// The sentence a decision carries, if it refuses.
func note(_ decision: InstalledOpenDecision) -> String? {
    if case .refuse(let refusal) = decision { return refusal.note }
    return nil
}

let selectionID = UUID()
let liveFacts = InstalledOpenDecision.Facts(
    foreground: true, askedOffer: offer,
    selection: .init(id: selectionID, offer: offer, lockRevision: 7),
    lockRevision: 7,
    retained: .init(selection: selectionID, offer: offer, sameConnection: true),
    recipientCurrent: true, windowsOffered: true,
    page: .init(selection: selectionID, offer: offer))
check(InstalledOpenDecision.decide(liveFacts) == .admit, "a live offer with its stored page is admitted")

var noPage = liveFacts
noPage.page = nil
let missing = InstalledOpenDecision.decide(noPage)
check(missing == .refuse(.catalogMissing), "a live offer with no stored catalog page is refused as missing")
check(note(missing) == "That offer has no installed apps page.", "a missing page has its own sentence")
check(note(missing) != "That offer is no longer live.", "a missing page is not called a dead offer")

var otherPage = liveFacts
otherPage.page = .init(selection: UUID(), offer: offer)
check(InstalledOpenDecision.decide(otherPage) == .refuse(.catalogMissing),
      "a page stored for another selection is missing for this one")
otherPage.page = .init(selection: selectionID, offer: otherOffer)
check(InstalledOpenDecision.decide(otherPage) == .refuse(.catalogMissing),
      "a page stored for another offer is missing for this one")

var dead: [(String, InstalledOpenDecision.Facts)] = []
func deadOffer(_ name: String, _ change: (inout InstalledOpenDecision.Facts) -> Void) {
    var facts = liveFacts
    change(&facts)
    dead.append((name, facts))
}
deadOffer("not in the foreground") { $0.foreground = false }
deadOffer("another offer asked") { $0.askedOffer = otherOffer }
deadOffer("no selection") { $0.selection = nil }
deadOffer("another selected offer") { $0.selection?.offer = otherOffer }
deadOffer("the lock moved") { $0.lockRevision += 1 }
deadOffer("the selection's lock moved") { $0.selection?.lockRevision += 1 }
deadOffer("no retained choices") { $0.retained = nil }
deadOffer("another retained selection") { $0.retained?.selection = UUID() }
deadOffer("another retained offer") { $0.retained?.offer = otherOffer }
deadOffer("another retained connection") { $0.retained?.sameConnection = false }
deadOffer("the recipient left") { $0.recipientCurrent = false }
deadOffer("windows no longer offered") { $0.windowsOffered = false }
for (name, facts) in dead {
    let decision = InstalledOpenDecision.decide(facts)
    check(decision == .refuse(.offerNotLive), "\(name): the offer is dead")
    check(note(decision) == "That offer is no longer live.", "\(name): says the dead-offer sentence")
}

let success = InstalledChooserReply(offer: offer, id: unknownID, result: .opened)
let settled = InstalledOpenDecision.answer(success, facts: dead[0].1)
check(settled.result == .couldNotOpen, "a success whose offer died during the await becomes couldNotOpen")
check(settled.note == "That offer is no longer live.", "and it carries the dead-offer sentence")
check(InstalledOpenDecision.answer(success, facts: liveFacts) == success,
      "a success on a still-live offer is kept")
check(InstalledOpenDecision.answer(success, facts: noPage).result == .couldNotOpen,
      "a success whose page vanished during the await becomes couldNotOpen")

var lockMoved = liveFacts
lockMoved.lockRevision += 1
let lockRefused = InstalledOpenDecision.answer(success, facts: lockMoved)
check(lockRefused.result == .couldNotOpen,
      "a success whose lock revision moved during the await becomes couldNotOpen")
check(lockRefused != success, "and it does not keep the successful launch result")
lockMoved = liveFacts
lockMoved.selection?.lockRevision += 1
check(InstalledOpenDecision.answer(success, facts: lockMoved).result == .couldNotOpen,
      "a success whose selection lock moved during the await becomes couldNotOpen")

let long = InstalledChooserReply(offer: offer, id: unknownID, result: .couldNotOpen,
                                 note: String(repeating: "x", count: InstalledChooser.maxNote * 4))
let bounded = InstalledOpenDecision.answer(long, facts: liveFacts)
check(bounded.note?.unicodeScalars.count == InstalledChooser.maxNote,
      "a long note is bounded to maxNote before it is sent")
check(bounded.note != long.note, "the long note is not sent whole")
let boundedPayload = Wire.encode(bounded)
check(boundedPayload.count <= InstalledChooser.maxReplyBytes, "the bounded reply fits the reply cap")
check(InstalledChooserReply.parse(boundedPayload)?.note == bounded.note,
      "and the device reads the bounded note back whole")

// A 160-code-point note is not 512 bytes in a 3- or 4-byte script, so the reply bound counts bytes.
for (name, note) in [("CJK", String(repeating: "界", count: InstalledChooser.maxNote)),
                     ("emoji", String(repeating: "😀", count: InstalledChooser.maxNote))] {
    let wide = InstalledChooserReply(offer: offer, id: unknownID, result: .couldNotOpen, note: note).bounded
    let payload = Wire.encode(wide)
    check(payload.count <= InstalledChooser.maxReplyBytes,
          "a \(InstalledChooser.maxNote)-code-point \(name) note encodes within the reply cap (\(payload.count) bytes)")
    check(InstalledChooserReply.parse(payload)?.note == wide.note,
          "and the device reads the \(name) note back")
}

// MARK: the wiring, read as text

let root = ProcessInfo.processInfo.environment["CHECK_ROOT"].map { URL(fileURLWithPath: $0) }
    ?? URL(fileURLWithPath: fm.currentDirectoryPath)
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
let server = source("Sources/SillHost/StreamServer.swift")
check(!coordinator.isEmpty && !server.isEmpty, "the two host sources are read (\(root.path))")

let picker = body(of: "private func handlePicker(", in: coordinator) ?? ""
let askAt = picker.range(of: "InstalledChooser.parseRequest")?.lowerBound
let choiceAt = picker.range(of: "handleSingleWindowChoice(message, from: connection, session: modes, foreground: foreground)")?.lowerBound
check(askAt != nil && choiceAt != nil && askAt! < choiceAt!,
      "the installed asks are handled before the exact window choice")
check(picker.contains("case .open(let offer, let row):"), "the open ask is handled in handlePicker")
check(picker.contains("handleInstalledOpen((offer: offer, id: row)"), "it goes to the installed open, not the choice")
let openAt = picker.range(of: "handleInstalledOpen((offer: offer, id: row)")?.lowerBound
check(openAt != nil && choiceAt != nil && openAt! < choiceAt!,
      "the installed open is handled before the exact window choice")

let open = body(of: "private func handleInstalledOpen(", in: coordinator) ?? ""
check(!open.isEmpty, "handleInstalledOpen is found")
check(open.contains("InstalledOpenDecision.decide("), "the open asks the decision type")
let awaitAt = open.range(of: "await InstalledOfferOpen.reply")?.lowerBound
let answerAt = open.range(of: "InstalledOpenDecision.answer")?.lowerBound
check(awaitAt != nil && answerAt != nil && awaitAt! < answerAt!,
      "the same live-offer decision runs again after the launch await")
for forbidden in ["singleWindowChoices[id] = nil", "permitsPicker", "startSingleWindow", "beginCapture"] {
    check(!open.contains(forbidden), "the open never runs \(forbidden)")
}

/// The name a line binds to `lockGate.snapshot`, from the first such line in `text`.
func snapshotBinding(in text: Substring) -> String? {
    guard let at = text.range(of: "lockGate.snapshot") else { return nil }
    let lineStart = text[..<at.lowerBound].lastIndex(of: "\n").map { text.index(after: $0) }
        ?? text.startIndex
    guard let lineEnd = text[at.upperBound...].firstIndex(of: "\n"),
          let letAt = text[lineStart..<lineEnd].range(of: "let ") else { return nil }
    let rest = text[letAt.upperBound..<lineEnd]
    guard let eq = rest.firstIndex(of: "=") else { return nil }
    return rest[..<eq].trimmingCharacters(in: .whitespaces)
}

if let awaitAt {
    let afterAwait = open[awaitAt...]
    let snapshotAt = afterAwait.range(of: "lockGate.snapshot")
    let factsAt = afterAwait.range(of: "installedOpenFacts")
    let sendAt = afterAwait.range(of: "sendInstalledOpenReply")
    check(snapshotAt != nil && factsAt != nil && sendAt != nil
          && snapshotAt!.lowerBound < factsAt!.lowerBound && factsAt!.lowerBound < sendAt!.lowerBound,
          "after the await the open reads the lock, decides, then sends")
    if let fresh = snapshotBinding(in: afterAwait), let factsAt, let sendAt {
        check(afterAwait[factsAt.lowerBound..<sendAt.lowerBound].contains("lock: \(fresh)"),
              "the decision after the await takes the fresh lock snapshot")
        check(afterAwait[sendAt.lowerBound...].contains("lock: \(fresh)"),
              "the reply after the await takes that same fresh snapshot")
    } else {
        check(false, "the path after the await binds a fresh lock snapshot")
    }
} else {
    check(false, "the open awaits the launch")
}

check(coordinator.contains("catalog: InstalledOfferCatalog)] = [:]"),
      "the catalog that minted the page's ids is stored beside it")
check(coordinator.contains("singleWindowInstalledPages[id] = (selection.id, offer, page, built.0)"),
      "the built page and its catalog are published together")
check(coordinator.contains("InstalledPickerSection.state(offer: offer, catalog: catalog, icons: icons)"),
      "icons are passed into InstalledPickerSection.state")
check(coordinator.contains("Self.closedAppIconPNG(for: URL(fileURLWithPath: app.path))"),
      "the icon PNGs come from the existing helper, built off the main thread")

check(server.contains("InstalledChooser.parseRequest(payload) != nil"),
      "StreamServer admits the installed asks on the single-window v2 path")

let reply = body(of: "func sendInstalledOpenReply(", in: server) ?? ""
check(!reply.isEmpty, "sendInstalledOpenReply is found")
check(reply.contains("kind: .windowPicker"), "the reply is a kind 202")
check(reply.contains("handOff(data, to: client"), "the reply is handed off directly, past the dedicated kind allowlist")
check(!reply.contains("send(data, to: client)"), "the reply does not take the filtered send path")
check(!reply.contains("broadcast") && !reply.contains("generation"), "it has no picture generation and no broadcast")

print("\(cases - failures) of \(cases) checks passed")
exit(failures == 0 ? 0 : 1)
