package expo.modules.appsharemirror

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The Mac's offer validity, opaque per-attachment ownership and the one
 * admitted switch, with the same vectors as the iOS MirrorSpacesProbe.
 */
class MirrorSpacesTest {
  private val revision = "6f1c2a5e-9b3d-4c8a-8f2e-1d4b6a8c0e2f"

  private fun offer(ids: List<String> = listOf("1", "2", "3"), current: String = "2") =
    MirrorSpacesOffer.valid(revision, current, ids)

  private fun attachment(session: String = "7", display: String = "D", grant: String = "C") =
    MirrorSpacesAttachment(session, display, grant)

  private fun request(ownership: String, revision: String = this.revision, space: String = "3") =
    MirrorSpaceRequest(ownership, revision, space)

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
  }

  @Test
  fun wireDecodeDropsABadOfferWithoutRejectingTheList() {
    val good = JSONObject(
      """{"spaces":{"revision":"$revision","current":"2","ids":["1","2","3"]}}""",
    )
    assertEquals(listOf("1", "2", "3"), MirrorSpacesOffer.parse(good.optJSONObject("spaces"))?.ids)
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
    state.publish(MirrorSpacesOffer(nextRevision, "2", listOf("1", "2", "3")))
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
  fun gesturePayloadCarriesOnlyTheMacsFields() {
    val payload = JSONObject(mirrorSpaceGesture("7", revision).decodeToString())
    assertEquals(setOf("gesture", "space", "spaceRevision"), payload.keys().asSequence().toSet())
    assertEquals("selectSpace", payload.getString("gesture"))
    assertEquals("7", payload.getString("space"))
    assertEquals(revision, payload.getString("spaceRevision"))
  }
}
