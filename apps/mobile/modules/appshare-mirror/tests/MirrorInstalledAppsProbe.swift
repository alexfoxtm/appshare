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
    print("MIRROR INSTALLED APPS PROBE: \(assertions) assertions passed")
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
}
