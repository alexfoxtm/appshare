package expo.modules.appsharemirror

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The Mac's offer validity, opaque per-attachment ownership, the one admitted
 * switch and the suspended lease, with the same vectors as the iOS
 * MirrorSpacesProbe.
 */
class MirrorSpacesTest {
  private val revision = "6f1c2a5e-9b3d-4c8a-8f2e-1d4b6a8c0e2f"
  private val request = "aaaaaaaa-1111-4111-8111-111111111111"
  private val scope = "bbbbbbbb-2222-4222-8222-222222222222"
  private val nextScope = "cccccccc-3333-4333-8333-333333333333"
  private val generation = "dddddddd-4444-4444-8444-444444444444"
  private val nextGeneration = "eeeeeeee-5555-4555-8555-555555555555"
  private val display = "fbdc8d6e-97a2-4d23-9401-0d3a77bb7231"
  private val picture = "ffffffff-6666-4666-8666-666666666666"

  private fun offer(
    ids: List<String> = listOf("1", "2", "3"),
    current: String = "2",
    consent: Boolean = true,
  ) = MirrorSpacesOffer.valid(revision, current, ids, consent)

  private fun attachment(session: String = "7", display: String = "D", grant: String = "C") =
    MirrorSpacesAttachment(session, display, grant)

  private fun request(ownership: String, revision: String = this.revision, space: String = "3") =
    MirrorSpaceRequest(ownership, revision, space)

  private fun facts(
    phase: MirrorSpaceConsentFacts.Phase = MirrorSpaceConsentFacts.Phase.GRANTED,
    request: String? = this.request,
    scope: String? = this.scope,
    generation: String? = this.generation,
    display: String = this.display,
    picture: String = this.picture,
  ) = MirrorSpaceConsentFacts(phase, request, scope, generation, display, picture)

  @Test
  fun offerValidityFollowsTheMac() {
    assertEquals(listOf("1", "2", "3"), offer()?.ids)
    // Mission Control's order is kept, never sorted.
    assertEquals(listOf("3", "1", "2"), offer(listOf("3", "1", "2"))?.ids)
    // The revision is a lowercase UUID only.
    assertNull(MirrorSpacesOffer.valid(revision.uppercase(), "2", listOf("1", "2")))
    assertNull(MirrorSpacesOffer.valid("x", "2", listOf("1", "2")))
    // At most 32 ids.
    assertNull(MirrorSpacesOffer.valid(revision, "2", (1..33).map(Int::toString)))
    assertTrue(MirrorSpacesOffer.valid(revision, "32", (1..32).map(Int::toString)) != null)
    // Unique, current in the list.
    assertNull(offer(listOf("1", "2", "2")))
    assertNull(offer(listOf("1", "2"), current = "9"))
    // Canonical decimal UInt64 strings.
    for (bad in listOf("0", "01", "1.0", "-1", " 1", "1 ", "abc", "18446744073709551616")) {
      assertNull("accepted $bad", offer(listOf(bad, "2")))
    }
    // The full UInt64 range, including above Long.MAX_VALUE.
    assertTrue(offer(listOf("18446744073709551615", "2")) != null)
    assertTrue(offer(listOf("9223372036854775808", "2")) != null)
    // No ids can never name a current desktop.
    assertNull(MirrorSpacesOffer.valid(revision, "1", emptyList()))
    // The switch marker is separate from validity: an unmarked offer is a
    // valid offer this viewer may not act on.
    assertFalse(offer(consent = false)!!.consentSwitch)
    assertTrue(offer()!!.consentSwitch)
  }

  @Test
  fun wireDecodeDropsABadOfferWithoutRejectingTheList() {
    val good = JSONObject(
      """{"spaces":{"revision":"$revision","current":"2","ids":["1","2","3"]}}""",
    )
    assertEquals(listOf("1", "2", "3"), MirrorSpacesOffer.parse(good.optJSONObject("spaces"))?.ids)
    assertFalse(MirrorSpacesOffer.parse(good.optJSONObject("spaces"))!!.consentSwitch)
    // Exactly the integer 1 marks the viewer; anything else is not a marker.
    val marked = JSONObject(
      """{"spaces":{"revision":"$revision","current":"2","ids":["1","2","3"],"consentSwitch":1}}""",
    )
    assertTrue(MirrorSpacesOffer.parse(marked.optJSONObject("spaces"))!!.consentSwitch)
    for (other in listOf("0", "true", "\"1\"", "2")) {
      val json = JSONObject(
        """{"spaces":{"revision":"$revision","current":"2","ids":["1","2"],"consentSwitch":$other}}""",
      )
      val parsed = MirrorSpacesOffer.parse(json.optJSONObject("spaces"))
      // A malformed marker is no marker, never a rejected offer.
      assertTrue("rejected $other", parsed != null)
      assertFalse("accepted $other", parsed!!.consentSwitch)
    }
    for (bad in listOf(
      """{"revision":"$revision","current":"9","ids":["1","2"]}""",
      """{"revision":"NOT-A-UUID","current":"2","ids":["1","2"]}""",
      """{"revision":"$revision","current":"2","ids":["01","2"]}""",
      """{"revision":"$revision","current":"2","ids":["1","2","2"]}""",
      """{"revision":"$revision"}""",
      """{"revision":"$revision","current":"2","ids":[1,2]}""",
    )) {
      assertNull(MirrorSpacesOffer.parse(JSONObject(bad)))
    }
    assertNull(MirrorSpacesOffer.parse(JSONObject("""{"revision":1}""")))
  }

  @Test
  fun ownershipIsOpaqueStableAndPerAttachment() {
    var counter = 0
    val state = MirrorSpacesState { "own-${++counter}" }
    assertNull(state.ownership)
    state.attach(attachment())
    assertEquals("own-1", state.ownership)
    // A duplicate publication of the same attachment keeps the identity.
    state.attach(attachment())
    assertEquals("own-1", state.ownership)
    // Any field change mints a fresh one.
    state.attach(attachment(session = "8"))
    assertEquals("own-2", state.ownership)
    state.attach(attachment(display = "E"))
    assertEquals("own-3", state.ownership)
    state.attach(attachment(grant = "C2"))
    assertEquals("own-4", state.ownership)
    // Never the grant, the display or the session it stands for.
    val current = attachment(grant = "C2")
    assertNotEquals(current.grant, state.ownership)
    assertNotEquals(current.display, state.ownership)
    // Detach clears it; a re-attach mints again, never reusing the old one.
    state.attach(null)
    assertNull(state.ownership)
    state.attach(attachment())
    assertEquals("own-5", state.ownership)
  }

  @Test
  fun oneSwitchIsAdmittedAtATime() {
    val state = MirrorSpacesState { "own-1" }
    state.attach(attachment())
    state.publish(offer(consent = false))
    // An unmarked offer is never selectable, however good it is.
    assertFalse(state.canSelect)
    assertEquals(
      MirrorSpaceAdmission.UNAVAILABLE,
      state.begin(request("own-1"), attached = true, wholeDisplay = true),
    )
    state.publish(offer())
    assertTrue(state.canSelect)
    val first = request("own-1")
    // No control or no whole-display share: unavailable, never queued.
    assertEquals(MirrorSpaceAdmission.UNAVAILABLE, state.begin(first, attached = false, wholeDisplay = true))
    assertEquals(MirrorSpaceAdmission.UNAVAILABLE, state.begin(first, attached = true, wholeDisplay = false))
    // No offer or no ownership: unavailable.
    val empty = MirrorSpacesState { "own-1" }
    assertEquals(MirrorSpaceAdmission.UNAVAILABLE, empty.begin(first, attached = true, wholeDisplay = true))
    empty.attach(attachment())
    assertEquals(MirrorSpaceAdmission.UNAVAILABLE, empty.begin(first, attached = true, wholeDisplay = true))
    // A foreign ownership, an old revision, the current desktop or an
    // unlisted id: stale, and nothing is admitted.
    assertEquals(MirrorSpaceAdmission.STALE, state.begin(request("own-2"), attached = true, wholeDisplay = true))
    assertEquals(
      MirrorSpaceAdmission.STALE,
      state.begin(request("own-1", revision = java.util.UUID.randomUUID().toString()), attached = true, wholeDisplay = true),
    )
    assertEquals(MirrorSpaceAdmission.STALE, state.begin(request("own-1", space = "2"), attached = true, wholeDisplay = true))
    assertEquals(MirrorSpaceAdmission.STALE, state.begin(request("own-1", space = "9"), attached = true, wholeDisplay = true))
    // Exactly one is admitted; a second tap is refused, not queued.
    assertEquals(MirrorSpaceAdmission.SENT, state.begin(first, attached = true, wholeDisplay = true))
    assertEquals(first, state.inFlight)
    assertEquals(
      MirrorSpaceAdmission.STALE,
      state.begin(request("own-1", space = "1"), attached = true, wholeDisplay = true),
    )
    // A late answer for another request settles nothing.
    state.settle(request("own-1", space = "1"))
    assertEquals(first, state.inFlight)
    // Its own answer settles it once.
    state.settle(first)
    assertNull(state.inFlight)
    state.settle(first)
    assertNull(state.inFlight)
    // A new offer revision settles an old switch.
    assertEquals(MirrorSpaceAdmission.SENT, state.begin(first, attached = true, wholeDisplay = true))
    val nextRevision = java.util.UUID.randomUUID().toString()
    state.publish(MirrorSpacesOffer(nextRevision, "2", listOf("1", "2", "3"), consentSwitch = true))
    assertNull(state.inFlight)
    // A changed attachment settles it too.
    val next = request("own-1", revision = nextRevision)
    assertEquals(MirrorSpaceAdmission.SENT, state.begin(next, attached = true, wholeDisplay = true))
    state.attach(attachment(display = "E"))
    assertNull(state.inFlight)
    // Clear drops everything.
    state.clear()
    assertNull(state.offer)
    assertNull(state.ownership)
    assertNull(state.inFlight)
  }

  @Test
  fun ourSwitchSuspendsTheLeaseAndRenewsIt() {
    val now = 1_000_000L
    fun waiting(): MirrorSpacesState {
      val state = MirrorSpacesState { "own-1" }
      state.attach(attachment())
      state.publish(offer())
      assertEquals(
        MirrorSpaceAdmission.SENT,
        state.begin(request("own-1"), attached = true, wholeDisplay = true),
      )
      state.settle(request("own-1"))
      state.expect(
        MirrorSpaceSwitch(
          request, display, picture, scope, generation, "3", now + MirrorSpaceSwitch.WAIT_NANOS,
        ),
      )
      return state
    }

    // No ask of ours: the offer is judged as today, nothing is suspended.
    val none = MirrorSpacesState()
    assertEquals(
      MirrorSpaceSwitchAnswer.NONE,
      none.observeSwitch(facts(MirrorSpaceConsentFacts.Phase.PENDING, scope = null), now),
    )

    // Our ask, then pending with the same R, display and picture: switching.
    val good = waiting()
    assertEquals(
      MirrorSpaceSwitchAnswer.SWITCHING,
      good.observeSwitch(facts(MirrorSpaceConsentFacts.Phase.PENDING, scope = null), now),
    )
    assertEquals("3", good.switchingSpace)
    // A repeat of the held grant before the Mac starts changes nothing.
    assertEquals(MirrorSpaceSwitchAnswer.UNCHANGED, good.observeSwitch(facts(), now))
    assertEquals("3", good.switchingSpace)
    // Another pending repeat stays switching, never a renewal.
    assertEquals(
      MirrorSpaceSwitchAnswer.SWITCHING,
      good.observeSwitch(facts(MirrorSpaceConsentFacts.Phase.PENDING, scope = null), now),
    )
    // A list with no desktops during our switch keeps the last offer.
    good.publish(null)
    assertEquals(listOf("1", "2", "3"), good.offer?.ids)
    // Granted with the same R, display and picture and a new C2: renewed,
    // with the mark kept until the new desktop's frame.
    assertEquals(
      MirrorSpaceSwitchAnswer.RENEWED(nextScope, nextGeneration, generation),
      good.observeSwitch(facts(scope = nextScope, generation = nextGeneration), now),
    )
    assertNull(good.switchWait)
    assertEquals("3", good.switchingSpace)
    good.frameDrawn()
    assertNull(good.switchingSpace)

    // The same lists with no ask of ours: no suspension at all.
    val unasked = MirrorSpacesState { "own-1" }
    unasked.attach(attachment())
    unasked.publish(offer())
    assertEquals(
      MirrorSpaceSwitchAnswer.NONE,
      unasked.observeSwitch(facts(MirrorSpaceConsentFacts.Phase.PENDING, scope = null), now),
    )

    // Granted before pending ends it.
    val early = waiting()
    assertEquals(
      MirrorSpaceSwitchAnswer.ENDED,
      early.observeSwitch(facts(scope = nextScope, generation = nextGeneration), now),
    )
    assertNull(early.switchWait)

    // Wrong request, display or picture ends it.
    for (wrong in listOf(
      facts(MirrorSpaceConsentFacts.Phase.PENDING, request = nextGeneration, scope = null),
      facts(MirrorSpaceConsentFacts.Phase.PENDING, scope = null, display = "fbdc8d6e-97a2-4d23-9401-0d3a77bb7232"),
      facts(MirrorSpaceConsentFacts.Phase.PENDING, scope = null, picture = nextGeneration),
    )) {
      assertEquals(MirrorSpaceSwitchAnswer.ENDED, waiting().observeSwitch(wrong, now))
    }

    // C2 equal to C is not a renewal: a repeat under the same generation,
    // a conflict under a new one.
    val sameScope = waiting()
    assertEquals(MirrorSpaceSwitchAnswer.UNCHANGED, sameScope.observeSwitch(facts(), now))
    assertEquals(
      MirrorSpaceSwitchAnswer.ENDED,
      sameScope.observeSwitch(facts(generation = nextGeneration), now),
    )

    // A pending that still carries a scope is not the switch marker.
    assertEquals(
      MirrorSpaceSwitchAnswer.ENDED,
      waiting().observeSwitch(facts(MirrorSpaceConsentFacts.Phase.PENDING), now),
    )

    // An offered list withdrew the grant.
    assertEquals(
      MirrorSpaceSwitchAnswer.ENDED,
      waiting().observeSwitch(facts(MirrorSpaceConsentFacts.Phase.OFFERED, scope = null), now),
    )

    // 12 s without a result ends it; 11 s is still waiting.
    val late = waiting()
    assertEquals(
      MirrorSpaceSwitchAnswer.SWITCHING,
      late.observeSwitch(facts(MirrorSpaceConsentFacts.Phase.PENDING, scope = null), now + 11_000_000_000L),
    )
    assertEquals(
      MirrorSpaceSwitchAnswer.ENDED,
      late.observeSwitch(facts(MirrorSpaceConsentFacts.Phase.PENDING, scope = null), now + 12_000_000_000L),
    )
    assertNull(late.switchWait)
    assertNull(late.switchingSpace)

    // A second tap is refused while the switch runs, and the attachment
    // stays (so the row can mark it).
    val second = waiting()
    assertEquals(
      MirrorSpaceSwitchAnswer.SWITCHING,
      second.observeSwitch(facts(MirrorSpaceConsentFacts.Phase.PENDING, scope = null), now),
    )
    assertEquals(
      MirrorSpaceAdmission.UNAVAILABLE,
      second.begin(request("own-1"), attached = true, wholeDisplay = true),
    )
    assertEquals("own-1", second.ownership)

    // Attaching a changed grant ends it and a late granted renews nothing.
    val detached = waiting()
    detached.attach(attachment(grant = nextScope))
    assertNull(detached.switchWait)
    assertEquals(
      MirrorSpaceSwitchAnswer.NONE,
      detached.observeSwitch(facts(scope = nextScope, generation = nextGeneration), now),
    )

    // The 12 s bound: a silent refusal (never pending, same grant) forgets
    // only the wait; a shown pending or a changed grant retires.
    val refused = waiting()
    assertEquals(MirrorSpaceTimeout.FORGET, refused.expireSwitch(stillGranted = true))
    assertNull(refused.switchWait)
    assertEquals(MirrorSpaceTimeout.RETIRE, waiting().expireSwitch(stillGranted = false))
    val shown = waiting()
    assertEquals(
      MirrorSpaceSwitchAnswer.SWITCHING,
      shown.observeSwitch(facts(MirrorSpaceConsentFacts.Phase.PENDING, scope = null), now),
    )
    assertEquals(MirrorSpaceTimeout.RETIRE, shown.expireSwitch(stillGranted = true))
    assertEquals(MirrorSpaceTimeout.NONE, MirrorSpacesState().expireSwitch(stillGranted = true))
  }

  @Test
  fun gesturePayloadCarriesOnlyTheMacsFields() {
    val payload = JSONObject(mirrorSpaceGesture("7", revision, scope).decodeToString())
    assertEquals(
      setOf("gesture", "space", "spaceRevision", "scopedWindowSwitch"),
      payload.keys().asSequence().toSet(),
    )
    assertEquals("selectSpace", payload.getString("gesture"))
    assertEquals("7", payload.getString("space"))
    assertEquals(revision, payload.getString("spaceRevision"))
    assertEquals(scope, payload.getString("scopedWindowSwitch"))
    // No live scope, no gesture: it is never encoded without one.
    for (bad in listOf("", "not-a-uuid", "00000000-0000-0000-0000-000000000000")) {
      assertTrue(
        runCatching { mirrorSpaceGesture("7", revision, bad) }.isFailure,
      )
    }
  }
}
