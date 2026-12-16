import Foundation

/// Offline proof for the Mirror Spaces rules: the Mac's offer validity,
/// opaque per-attachment ownership, the one admitted switch, and the
/// suspended lease while the Mac switches desktops.
@main
struct MirrorSpacesProbe {
  static func main() {
    offerValidity()
    wireDecode()
    ownership()
    selection()
    switchAnswer()
    gesturePayload()
    print("MIRROR SPACES PROBE: offer, ownership, one switch, suspended lease passed")
  }

  private static let revision = "6f1c2a5e-9b3d-4c8a-8f2e-1d4b6a8c0e2f"
  private static let request = "aaaaaaaa-1111-4111-8111-111111111111"
  private static let scope = "bbbbbbbb-2222-4222-8222-222222222222"
  private static let nextScope = "cccccccc-3333-4333-8333-333333333333"
  private static let generation = "dddddddd-4444-4444-8444-444444444444"
  private static let nextGeneration = "eeeeeeee-5555-4555-8555-555555555555"
  private static let display = "fbdc8d6e-97a2-4d23-9401-0d3a77bb7231"
  private static let picture = "ffffffff-6666-4666-8666-666666666666"

  private static func offer(
    _ ids: [String] = ["1", "2", "3"], current: String = "2", consent: Bool = true
  ) -> MirrorSpacesOffer? {
    MirrorSpacesOffer.valid(
      revision: revision, current: current, ids: ids, consentSwitch: consent)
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

  private static func facts(
    phase: MirrorSpaceConsentFacts.Phase = .granted, request: String? = MirrorSpacesProbe.request,
    scope: String? = MirrorSpacesProbe.scope, generation: String? = MirrorSpacesProbe.generation,
    display: String = MirrorSpacesProbe.display, picture: String = MirrorSpacesProbe.picture
  ) -> MirrorSpaceConsentFacts {
    MirrorSpaceConsentFacts(
      phase: phase, request: request, scope: scope, generation: generation, display: display,
      picture: picture)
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
    // The switch marker is separate from validity: an unmarked offer is a
    // valid offer this viewer may not act on.
    precondition(offer(consent: false)?.consentSwitch == false)
    precondition(offer()?.consentSwitch == true)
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
    precondition(goodDecoded?.spaces?.consentSwitch == false)
    // Exactly the integer 1 marks the viewer; anything else is not a marker.
    let marked = """
      {"spaces":{"revision":"\(revision)","current":"2","ids":["1","2","3"],"consentSwitch":1}}
      """
    precondition(
      (try? JSONDecoder().decode(Wire.self, from: Data(marked.utf8)))?.spaces?.consentSwitch == true)
    for other in ["0", "true", "\"1\"", "2"] {
      let json = """
        {"spaces":{"revision":"\(revision)","current":"2","ids":["1","2"],"consentSwitch":\(other)}}
        """
      let decoded = try? JSONDecoder().decode(Wire.self, from: Data(json.utf8))
      // A malformed marker is no marker, never a rejected offer.
      precondition(decoded?.spaces != nil, "rejected \(other)")
      precondition(decoded?.spaces?.consentSwitch == false, "accepted \(other)")
    }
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
    state.publish(offer(consent: false))
    // An unmarked offer is never selectable, however good it is.
    precondition(!state.canSelect)
    precondition(
      state.begin(request(ownership: "own-1"), attached: true, wholeDisplay: true) == .unavailable)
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
    state.publish(
      MirrorSpacesOffer(revision: nextRevision, current: "2", ids: ["1", "2", "3"], consentSwitch: true))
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

  private static func switchAnswer() {
    let now = ContinuousClock.now
    func waiting() -> MirrorSpacesState {
      var state = MirrorSpacesState(makeID: { "own-1" })
      state.attach(attachment())
      state.publish(offer())
      precondition(state.begin(request(ownership: "own-1"), attached: true, wholeDisplay: true) == .sent)
      state.settle(request(ownership: "own-1"))
      state.expect(
        MirrorSpaceSwitch(
          request: request, display: display, picture: picture, scope: scope,
          generation: generation, space: "3", now: now))
      return state
    }

    // No ask of ours: the offer is judged as today, nothing is suspended.
    var none = MirrorSpacesState()
    precondition(none.observeSwitch(facts(phase: .pending, scope: nil), now: now) == .none)

    // Our ask, then pending with the same R, display and picture: switching.
    var good = waiting()
    precondition(good.observeSwitch(facts(phase: .pending, scope: nil), now: now) == .switching)
    precondition(good.switchingSpace == "3")
    // A repeat of the held grant before the Mac starts changes nothing.
    precondition(good.observeSwitch(facts(), now: now) == .unchanged)
    precondition(good.switchingSpace == "3")
    // Another pending repeat stays switching, never a renewal.
    precondition(good.observeSwitch(facts(phase: .pending, scope: nil), now: now) == .switching)
    // A list with no desktops during our switch keeps the last offer.
    good.publish(nil)
    precondition(good.offer?.ids == ["1", "2", "3"])
    // Granted with the same R, display and picture and a new C2: renewed,
    // with the mark kept until the new desktop's frame.
    let renewed = good.observeSwitch(
      facts(scope: nextScope, generation: nextGeneration), now: now)
    precondition(renewed == .renewed(scope: nextScope, generation: nextGeneration, pending: generation))
    precondition(good.switchWait == nil && good.switchingSpace == "3")
    good.frameDrawn()
    precondition(good.switchingSpace == nil)

    // The same lists with no ask of ours: no suspension at all.
    var unasked = MirrorSpacesState(makeID: { "own-1" })
    unasked.attach(attachment())
    unasked.publish(offer())
    precondition(unasked.observeSwitch(facts(phase: .pending, scope: nil), now: now) == .none)

    // Granted before pending ends it.
    var early = waiting()
    precondition(early.observeSwitch(facts(scope: nextScope, generation: nextGeneration), now: now) == .ended)
    precondition(early.switchWait == nil)

    // Wrong request, display or picture ends it.
    for wrong in [
      facts(phase: .pending, request: nextGeneration, scope: nil),
      facts(phase: .pending, scope: nil, display: "fbdc8d6e-97a2-4d23-9401-0d3a77bb7232"),
      facts(phase: .pending, scope: nil, picture: nextGeneration),
    ] {
      var state = waiting()
      precondition(state.observeSwitch(wrong, now: now) == .ended)
    }

    // C2 equal to C is not a renewal: a repeat under the same generation,
    // a conflict under a new one.
    var sameScope = waiting()
    precondition(sameScope.observeSwitch(facts(), now: now) == .unchanged)
    precondition(
      sameScope.observeSwitch(facts(generation: nextGeneration), now: now) == .ended)

    // A pending that still carries a scope is not the switch marker.
    var scoped = waiting()
    precondition(scoped.observeSwitch(facts(phase: .pending), now: now) == .ended)

    // An offered list withdrew the grant.
    var offered = waiting()
    precondition(offered.observeSwitch(facts(phase: .offered, scope: nil), now: now) == .ended)

    // 12 s without a result ends it; 11 s is still waiting.
    var late = waiting()
    precondition(
      late.observeSwitch(facts(phase: .pending, scope: nil), now: now + .seconds(11)) == .switching)
    precondition(
      late.observeSwitch(facts(phase: .pending, scope: nil), now: now + .seconds(12)) == .ended)
    precondition(late.switchWait == nil && late.switchingSpace == nil)

    // A second tap is refused while the switch runs, and the attachment
    // stays (so the row can mark it).
    var second = waiting()
    precondition(second.observeSwitch(facts(phase: .pending, scope: nil), now: now) == .switching)
    precondition(
      second.begin(request(ownership: "own-1"), attached: true, wholeDisplay: true)
        == .unavailable)
    precondition(second.ownership == "own-1")

    // Attaching a changed grant ends it and a late granted renews nothing.
    var detached = waiting()
    detached.attach(attachment(grant: nextScope))
    precondition(detached.switchWait == nil)
    precondition(
      detached.observeSwitch(facts(scope: nextScope, generation: nextGeneration), now: now)
        == .none)

    // The 12 s bound: a silent refusal (never pending, same grant) forgets
    // only the wait; a shown pending or a changed grant retires.
    var refused = waiting()
    precondition(refused.expireSwitch(stillGranted: true) == .forget)
    precondition(refused.switchWait == nil)
    var changed = waiting()
    precondition(changed.expireSwitch(stillGranted: false) == .retire)
    var shown = waiting()
    precondition(shown.observeSwitch(facts(phase: .pending, scope: nil), now: now) == .switching)
    precondition(shown.expireSwitch(stillGranted: true) == .retire)
    var idle = MirrorSpacesState()
    precondition(idle.expireSwitch(stillGranted: true) == .none)
  }

  private static func gesturePayload() {
    let gesture = MirrorSpaceGesture(space: "7", revision: revision, scopedWindowSwitch: scope)
    guard let gesture, let payload = gesture.payload(),
      let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any]
    else {
      preconditionFailure("no payload")
    }
    precondition(Set(object.keys) == ["gesture", "space", "spaceRevision", "scopedWindowSwitch"])
    precondition(object["gesture"] as? String == "selectSpace")
    precondition(object["space"] as? String == "7")
    precondition(object["spaceRevision"] as? String == revision)
    precondition(object["scopedWindowSwitch"] as? String == scope)
    // No live scope, no gesture: it is never encoded without one.
    precondition(MirrorSpaceGesture(space: "7", revision: revision, scopedWindowSwitch: "") == nil)
    precondition(
      MirrorSpaceGesture(space: "7", revision: revision, scopedWindowSwitch: "not-a-uuid") == nil)
    precondition(
      MirrorSpaceGesture(
        space: "7", revision: revision,
        scopedWindowSwitch: "00000000-0000-0000-0000-000000000000") == nil)
  }
}
