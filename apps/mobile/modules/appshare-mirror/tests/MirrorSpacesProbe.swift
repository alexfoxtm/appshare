import Foundation

/// Offline proof for the Mirror Spaces rules: the Mac's offer validity,
/// opaque per-attachment ownership and the one admitted switch.
@main
struct MirrorSpacesProbe {
  static func main() {
    offerValidity()
    wireDecode()
    ownership()
    selection()
    gesturePayload()
    print("MIRROR SPACES PROBE: offer, ownership, one switch passed")
  }

  private static let revision = "6f1c2a5e-9b3d-4c8a-8f2e-1d4b6a8c0e2f"

  private static func offer(_ ids: [String] = ["1", "2", "3"], current: String = "2")
    -> MirrorSpacesOffer?
  {
    MirrorSpacesOffer.valid(revision: revision, current: current, ids: ids)
  }

  private static func attachment(
    session: String = "7", display: String = "D", grant: String = "C"
  ) -> MirrorSpacesAttachment {
    MirrorSpacesAttachment(session: session, display: display, grant: grant)
  }

  private static func request(
    ownership: String, revision: String = MirrorSpacesProbe.revision, space: String = "3"
  ) -> MirrorSpaceRequest {
    MirrorSpaceRequest(ownership: ownership, revision: revision, space: space)
  }

  private static func offerValidity() {
    precondition(offer()?.ids == ["1", "2", "3"])
    // Mission Control's order is kept, never sorted.
    precondition(offer(["3", "1", "2"])?.ids == ["3", "1", "2"])
    // The revision is a lowercase UUID only.
    precondition(
      MirrorSpacesOffer.valid(revision: revision.uppercased(), current: "2", ids: ["1", "2"]) == nil)
    precondition(MirrorSpacesOffer.valid(revision: "x", current: "2", ids: ["1", "2"]) == nil)
    // At most 32 ids.
    let many = (1...33).map(String.init)
    precondition(MirrorSpacesOffer.valid(revision: revision, current: "2", ids: many) == nil)
    let full = (1...32).map(String.init)
    precondition(MirrorSpacesOffer.valid(revision: revision, current: "32", ids: full) != nil)
    // Unique, current in the list.
    precondition(offer(["1", "2", "2"]) == nil)
    precondition(offer(["1", "2"], current: "9") == nil)
    // Canonical decimal UInt64 strings.
    for bad in ["0", "01", "1.0", "-1", " 1", "1 ", "abc", "18446744073709551616"] {
      precondition(offer([bad, "2"]) == nil, "accepted \(bad)")
    }
    // The full UInt64 range, including above Int64.max.
    precondition(offer(["18446744073709551615", "2"]) != nil)
    precondition(offer(["9223372036854775808", "2"]) != nil)
    // No ids can never name a current desktop.
    precondition(MirrorSpacesOffer.valid(revision: revision, current: "1", ids: []) == nil)
  }

  private struct Wire: Decodable {
    let spaces: MirrorSpacesOffer?
    init(from decoder: Decoder) throws {
      let fields = try decoder.container(keyedBy: Key.self)
      spaces = (try? fields.decodeIfPresent(MirrorSpacesOffer.self, forKey: .spaces)) ?? nil
    }
    enum Key: String, CodingKey { case spaces }
  }

  private static func wireDecode() {
    let good = """
      {"spaces":{"revision":"\(revision)","current":"2","ids":["1","2","3"]}}
      """
    let goodDecoded = try? JSONDecoder().decode(Wire.self, from: Data(good.utf8))
    precondition(goodDecoded?.spaces != nil)
    // A bad offer is no offer, not a failed decode of the whole list.
    for bad in [
      "{\"spaces\":{\"revision\":\"\(revision)\",\"current\":\"9\",\"ids\":[\"1\",\"2\"]}}",
      "{\"spaces\":{\"revision\":\"NOT-A-UUID\",\"current\":\"2\",\"ids\":[\"1\",\"2\"]}}",
      "{\"spaces\":{\"revision\":\"\(revision)\",\"current\":\"2\",\"ids\":[\"01\",\"2\"]}}",
      "{\"spaces\":{\"revision\":\"\(revision)\",\"current\":\"2\",\"ids\":[\"1\",\"2\",\"2\"]}}",
      "{\"spaces\":{\"revision\":\"\(revision)\"}}",
      "{\"spaces\":\"nope\"}",
      "{}",
    ] {
      let decoded = try? JSONDecoder().decode(Wire.self, from: Data(bad.utf8))
      precondition(decoded?.spaces == nil)
    }
  }

  private static func ownership() {
    var counter = 0
    var state = MirrorSpacesState(makeID: {
      counter += 1
      return "own-\(counter)"
    })
    precondition(state.ownership == nil)
    state.attach(attachment())
    precondition(state.ownership == "own-1")
    // A duplicate publication of the same attachment keeps the identity.
    state.attach(attachment())
    precondition(state.ownership == "own-1")
    // Any field change mints a fresh one.
    state.attach(attachment(session: "8"))
    precondition(state.ownership == "own-2")
    state.attach(attachment(display: "E"))
    precondition(state.ownership == "own-3")
    state.attach(attachment(grant: "C2"))
    precondition(state.ownership == "own-4")
    // Never the grant, the display or the session it stands for.
    let current = attachment(grant: "C2")
    precondition(state.ownership != current.grant)
    precondition(state.ownership != current.display)
    // Detach clears it; a re-attach mints again, never reusing the old one.
    state.attach(nil)
    precondition(state.ownership == nil)
    state.attach(attachment())
    precondition(state.ownership == "own-5")
  }

  private static func selection() {
    var state = MirrorSpacesState(makeID: { "own-1" })
    state.attach(attachment())
    state.publish(offer())
    precondition(state.canSelect)
    // No control or no whole-display share: unavailable, never queued.
    let first = request(ownership: "own-1")
    precondition(state.begin(first, attached: false, wholeDisplay: true) == .unavailable)
    precondition(state.begin(first, attached: true, wholeDisplay: false) == .unavailable)
    // No offer or no ownership: unavailable.
    var empty = MirrorSpacesState(makeID: { "own-1" })
    precondition(empty.begin(first, attached: true, wholeDisplay: true) == .unavailable)
    empty.attach(attachment())
    precondition(empty.begin(first, attached: true, wholeDisplay: true) == .unavailable)
    // A foreign ownership, an old revision, the current desktop or an
    // unlisted id: stale, and nothing is admitted.
    precondition(
      state.begin(request(ownership: "own-2"), attached: true, wholeDisplay: true) == .stale)
    precondition(
      state.begin(
        request(ownership: "own-1", revision: UUID().uuidString.lowercased()),
        attached: true, wholeDisplay: true) == .stale)
    precondition(
      state.begin(request(ownership: "own-1", space: "2"), attached: true, wholeDisplay: true)
        == .stale)
    precondition(
      state.begin(request(ownership: "own-1", space: "9"), attached: true, wholeDisplay: true)
        == .stale)
    // Exactly one is admitted; a second tap is refused, not queued.
    precondition(state.begin(first, attached: true, wholeDisplay: true) == .sent)
    precondition(state.inFlight == first)
    precondition(
      state.begin(request(ownership: "own-1", space: "1"), attached: true, wholeDisplay: true)
        == .stale)
    // A late answer for another request settles nothing.
    state.settle(request(ownership: "own-1", space: "1"))
    precondition(state.inFlight == first)
    // Its own answer settles it once.
    state.settle(first)
    precondition(state.inFlight == nil)
    state.settle(first)
    precondition(state.inFlight == nil)
    // A new offer revision settles an old switch.
    precondition(state.begin(first, attached: true, wholeDisplay: true) == .sent)
    let nextRevision = UUID().uuidString.lowercased()
    state.publish(MirrorSpacesOffer(revision: nextRevision, current: "2", ids: ["1", "2", "3"]))
    precondition(state.inFlight == nil)
    // A changed attachment settles it too.
    let next = request(ownership: "own-1", revision: nextRevision)
    precondition(state.begin(next, attached: true, wholeDisplay: true) == .sent)
    state.attach(attachment(display: "E"))
    precondition(state.inFlight == nil)
    // Clear drops everything.
    state.clear()
    precondition(state.offer == nil && state.ownership == nil && state.inFlight == nil)
  }

  private static func gesturePayload() {
    let gesture = MirrorSpaceGesture(space: "7", revision: revision)
    guard let payload = gesture.payload(),
      let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any]
    else {
      preconditionFailure("no payload")
    }
    precondition(Set(object.keys) == ["gesture", "space", "spaceRevision"])
    precondition(object["gesture"] as? String == "selectSpace")
    precondition(object["space"] as? String == "7")
    precondition(object["spaceRevision"] as? String == revision)
  }
}
