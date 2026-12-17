import Foundation

// Offline probe for the installed-app catalog and the open ask: the exact
// window choice stays exactly {id, app, title}, the installed list is read
// separately and bounded, and an open names only two canonical opaque UUIDs.
// It opens no view, socket or wire.

@main
struct MirrorInstalledAppsProbe {
  private static var assertions = 0

  private static func check(_ condition: Bool, _ label: String) {
    assertions += 1
    precondition(condition, label)
  }

  private static func json(_ object: [String: Any]) -> Data {
    (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
  }

  private static let offer = "10000000-0000-4000-8000-000000000001"
  private static let first = "20000000-0000-4000-8000-000000000002"
  private static let second = "30000000-0000-4000-8000-000000000003"
  private static let lettered = "abcdef01-2345-4678-9abc-def012345678"

  static func main() throws {
    windowChoiceStaysThree()
    installedList()
    windowListReadsInstalled()
    openAsk()
    openReply()
    installedInbound()
    installedAskWaits()
    print("MIRROR INSTALLED APPS PROBE: \(assertions) assertions passed")
  }

  // One kind 202 payload is the catalog, an open answer, or neither: a catalog
  // never settles an open, a malformed answer still does, and a foreign answer
  // stays an answer for the session to drop.
  private static func installedInbound() {
    let catalog = json([
      "catalog": "installed", "offer": offer,
      "choices": [["id": first, "app": "Safari", "title": "Safari"]],
    ])
    check(
      MirrorInstalledInbound.parse(catalog) == .catalog,
      "A catalog is the catalog, not an open answer")
    // The catalog key is read first, even beside an answer's own fields.
    let mixed = json([
      "catalog": "installed", "version": 1, "offer": offer, "id": first, "result": "opened",
    ])
    check(MirrorInstalledInbound.parse(mixed) == .catalog, "The catalog key wins over an answer")

    let opened = json(["version": 1, "offer": offer, "id": first, "result": "opened"])
    check(
      MirrorInstalledInbound.parse(opened) == .open(MirrorInstalledOpenReply.parse(opened)),
      "A valid answer is the open's answer")

    // A malformed answer is still an answer: the waiting ask settles couldNotOpen.
    for (index, bad) in [
      ["version": 2, "offer": offer, "id": first, "result": "opened"],
      ["version": 1, "offer": offer, "id": first, "result": "madeUp"],
      ["version": 1, "offer": "not-a-uuid", "id": first, "result": "opened"],
      ["result": "opened"],
      ["version": 1],
    ].enumerated() {
      check(
        MirrorInstalledInbound.parse(json(bad)) == .open(nil),
        "A malformed answer \(index) is still an answer")
    }

    // A valid answer for another row is an answer, not a catalog: the session drops it.
    let foreign = json(["version": 1, "offer": offer, "id": second, "result": "opened"])
    if case .open(let reply)? = MirrorInstalledInbound.parse(foreign) {
      check(reply?.id == second, "A foreign row is an answer for the session to drop")
    } else {
      check(false, "A foreign row is an answer for the session to drop")
    }

    check(
      MirrorInstalledInbound.parse(json(["offer": offer, "id": first])) == nil,
      "A payload with neither key is ignored")
    check(
      MirrorInstalledInbound.parse(Data("not json".utf8)) == nil,
      "A non-JSON payload is ignored")
  }

  // The session sources are not in this probe's compile set, so the ask is
  // audited where it runs: it waits for the Mac's catalog for its offer and
  // never returns the rows the window list already carried.
  private static func installedAskWaits() {
    let session = source("ios/MirrorSession.swift")
    let ask = functionBody("requestInstalledApps", in: session) ?? ""
    let answer = functionBody("receiveInstalledCatalog", in: session) ?? ""
    check(
      ask.contains("withCheckedContinuation") && !ask.contains("installedApps")
        && answer.contains("catalog.offer == waiting.offer"),
      "The installed ask waits for its offer's catalog, not the list's current rows")
  }

  private static func source(_ relative: String) -> String {
    let url = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()  // tests
      .deletingLastPathComponent()  // appshare-mirror
      .appendingPathComponent(relative)
    return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
  }

  /// One `func name` body, up to its own two-space closing brace.
  private static func functionBody(_ name: String, in source: String) -> String? {
    guard let start = source.range(of: "func \(name)(")?.lowerBound,
      let end = source.range(of: "\n  }\n", range: start..<source.endIndex)?.lowerBound
    else { return nil }
    return String(source[start..<end])
  }

  // The exact window choice is a closed three-key row; the installed list is
  // never a fourth key on it, so a list from an older Mac still decodes.
  private static func windowChoiceStaysThree() {
    let three = json(["id": first, "app": "Safari", "title": "Start Page"])
    check(
      (try? JSONDecoder().decode(
        MirrorViewerModeState.SingleWindow.Choice.self, from: three)) != nil,
      "A three-key window choice decodes")
    let four = json([
      "id": first, "app": "Safari", "title": "Start Page", "kind": "installed",
    ])
    check(
      (try? JSONDecoder().decode(
        MirrorViewerModeState.SingleWindow.Choice.self, from: four)) == nil,
      "A fourth key is refused, not read as an installed row")
  }

  private static func installedList() {
    let longNote = String(repeating: "n", count: MirrorInstalledCatalog.maxNote + 20)
    let payload = json([
      "version": 1,
      "state": "ready",
      "catalog": "installed",
      "offer": offer,
      "note": longNote,
      "choices": [
        [
          "id": first, "app": "Safari", "title": "Safari", "kind": "installed",
          "detail": "No open window", "bundleID": "com.example.safari",
          "iconPNG": String(repeating: "A", count: 8),
        ],
        // A repeated id is dropped in silence.
        ["id": first, "app": "Safari again", "title": "Safari again"],
        // A malformed id drops only this row.
        ["id": "not-a-uuid", "app": "Broken", "title": "Broken"],
        // The zero UUID is never an opaque id.
        ["id": MirrorMirrorGrant.zeroUUID, "app": "Zero", "title": "Zero"],
        // A too-long optional detail or icon is dropped, not the row.
        [
          "id": second, "app": "Notes", "title": "Notes",
          "detail": String(repeating: "d", count: MirrorInstalledCatalog.maxDetail + 1),
          "iconPNG": String(repeating: "A", count: MirrorInstalledCatalog.maxIconEncoded + 1),
        ],
      ],
    ])
    guard let catalog = try? JSONDecoder().decode(MirrorInstalledCatalog.self, from: payload)
    else {
      check(false, "The installed catalog decodes")
      return
    }
    check(catalog.catalog == "installed", "The catalog names itself")
    check(catalog.offer == offer, "The offer is kept")
    check(catalog.choices.map(\.id) == [first, second], "Unique valid rows survive in order")
    check(catalog.choices[0].detail == "No open window", "The Mac's short state is kept")
    check(catalog.choices[0].iconPNG != nil, "A bounded icon is kept")
    check(catalog.choices[1].detail == nil, "An oversized detail is dropped")
    check(catalog.choices[1].iconPNG == nil, "An oversized icon is dropped")
    check(catalog.note?.count == MirrorInstalledCatalog.maxNote, "The note is cut to its bound")

    // A list without the installed section still decodes, with nothing shown.
    let running = json(["version": 1, "state": "ready", "offer": offer, "choices": []])
    let empty = try? JSONDecoder().decode(MirrorInstalledCatalog.self, from: running)
    check(empty?.choices.isEmpty == true, "A catalog without installed rows decodes empty")
    check(empty?.catalog == nil, "A running catalog is not called installed")

    // A foreign offer is never kept as if it belonged to this link.
    let foreign = json(["catalog": "installed", "offer": "not-a-uuid", "choices": []])
    check(
      (try? JSONDecoder().decode(MirrorInstalledCatalog.self, from: foreign))?.offer == nil,
      "A malformed offer is dropped")
  }

  // The live window list carries the ordinary picker's installed section beside
  // its exact choices: it is read from the list, never merged into a window
  // choice, and no bad section or row takes the list down.
  private static func windowListReadsInstalled() {
    let list = json([
      "macName": "Mac",
      "windows": [],
      "windowPicker": [
        "catalog": "installed",
        "offer": offer,
        "choices": [
          ["id": first, "app": "Safari", "title": "Safari"],
          ["id": "not-a-uuid", "app": "Broken", "title": "Broken"],
          ["id": MirrorMirrorGrant.zeroUUID, "app": "Zero", "title": "Zero"],
        ],
      ],
    ])
    let decoded = try? JSONDecoder().decode(MirrorWindowList.self, from: list)
    check(decoded?.installedApps?.catalog == "installed", "The window list reads the installed catalog")
    check(decoded?.installedApps?.offer == offer, "The installed offer is kept")
    check(
      decoded?.installedApps?.choices.map(\.id) == [first],
      "A bad installed row is dropped, not the window list")

    // A picker for the running catalog is not the installed section.
    let running = json([
      "macName": "Mac", "windows": [],
      "windowPicker": [
        "catalog": "running",
        "choices": [["id": first, "app": "Safari", "title": "Safari"]],
      ],
    ])
    check(
      (try? JSONDecoder().decode(MirrorWindowList.self, from: running))?.installedApps == nil,
      "A running picker is not read as installed")

    // A malformed section is dropped whole; the list still decodes.
    let malformed = json([
      "macName": "Mac", "windows": [],
      "windowPicker": ["catalog": "installed", "choices": "not-an-array"],
    ])
    let tolerant = try? JSONDecoder().decode(MirrorWindowList.self, from: malformed)
    check(tolerant != nil, "A malformed installed section leaves the list decoded")
    check(tolerant?.installedApps?.choices.isEmpty == true, "Its rows are empty, not fatal")

    // An older Mac sends no section at all.
    let absent = json(["macName": "Mac", "windows": []])
    check(
      (try? JSONDecoder().decode(MirrorWindowList.self, from: absent))?.installedApps == nil,
      "A list without the installed section still decodes")
  }

  private static func openAsk() {
    guard let ask = MirrorInstalledOpenRequest.make(offer: offer, id: first) else {
      check(false, "Two canonical distinct ids compose an open")
      return
    }
    let encoded = (try? JSONEncoder().encode(ask)) ?? Data()
    let object = (try? JSONSerialization.jsonObject(with: encoded)) as? [String: Any]
    check(Set(object?.keys.map { $0 } ?? []) == ["action", "offer", "id"],
      "An open has exactly action, offer and id")
    check(object?["action"] as? String == "open", "The action is open")
    check(object?["offer"] as? String == offer, "The offer travels")
    check(object?["id"] as? String == first, "The row id travels")
    check(!String(decoding: encoded, as: UTF8.self).contains("bundle"), "No bundle id travels")

    for bad in [
      ("not-a-uuid", first),
      (offer, "not-a-uuid"),
      (lettered.uppercased(), first),
      (offer, MirrorMirrorGrant.zeroUUID),
      (MirrorMirrorGrant.zeroUUID, first),
      (offer, offer),
    ] {
      check(
        MirrorInstalledOpenRequest.make(offer: bad.0, id: bad.1) == nil,
        "A malformed, zero, or same-id open composes nothing")
    }
  }

  // The catalog ask is exactly action and allApps, and the Mac's one reply is
  // read only when it names this ask with a known result.
  private static func openReply() {
    let ask = (try? JSONEncoder().encode(MirrorInstalledCatalogRequest())) ?? Data()
    let askObject = (try? JSONSerialization.jsonObject(with: ask)) as? [String: Any]
    check(Set(askObject?.keys.map { $0 } ?? []) == ["action", "allApps"],
      "The catalog ask has exactly action and allApps")
    check(askObject?["action"] as? String == "request", "The catalog action is request")
    check(askObject?["allApps"] as? Bool == true, "The catalog ask is allApps true")

    let opened = json([
      "version": 1, "offer": offer, "id": first, "result": "opened", "note": "Opened Notes.",
    ])
    let reply = MirrorInstalledOpenReply.parse(opened)
    check(reply?.result == .opened, "An opened reply names its result")
    check(reply?.offer == offer && reply?.id == first, "The reply echoes the ask")
    check(reply.map { MirrorInstalledOpenAnswer($0) } == MirrorInstalledOpenAnswer(
      outcome: "opened", note: "Opened Notes."), "The answer carries the Mac's sentence")

    let already = MirrorInstalledOpenReply.parse(
      json(["version": 1, "offer": offer, "id": first, "result": "alreadyOpen"]))
    check(already?.result == .alreadyOpen, "An already-open reply is read")
    check(MirrorInstalledOpenAnswer(already!).note == nil, "An absent note stays absent")

    let longNote = String(repeating: "n", count: MirrorInstalledOpenReply.maxNote + 20)
    let cut = MirrorInstalledOpenReply.parse(
      json(["version": 1, "offer": offer, "id": first, "result": "couldNotOpen", "note": longNote]))
    check(cut?.result == .couldNotOpen, "A could-not-open reply is read")
    check(cut?.note?.count == MirrorInstalledOpenReply.maxNote, "The note is cut to its bound")

    for (index, bad) in [
      ["version": 2, "offer": offer, "id": first, "result": "opened"],
      ["version": 1, "offer": lettered.uppercased(), "id": first, "result": "opened"],
      ["version": 1, "offer": offer, "id": MirrorMirrorGrant.zeroUUID, "result": "opened"],
      ["version": 1, "offer": offer, "id": offer, "result": "opened"],
      ["version": 1, "offer": offer, "id": first, "result": "madeUp"],
      ["version": 1, "offer": "not-a-uuid", "id": first, "result": "opened"],
    ].enumerated() {
      check(
        MirrorInstalledOpenReply.parse(json(bad)) == nil,
        "A malformed reply \(index) is dropped, never read as an outcome")
    }
  }
}
