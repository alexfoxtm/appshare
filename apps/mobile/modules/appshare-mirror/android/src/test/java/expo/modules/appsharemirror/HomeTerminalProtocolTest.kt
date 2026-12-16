package expo.modules.appsharemirror

import java.util.UUID
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Synthetic offline vectors for the dedicated Terminal codec. Nothing here
 * opens a socket, a PTY or a device.
 */
class HomeTerminalProtocolTest {
  private val generation = UUID.randomUUID().toString()
  private val pendingGeneration = UUID.randomUUID().toString()
  private val approvedGeneration = UUID.randomUUID().toString()
  private val attachment = UUID.randomUUID().toString()
  private val launch = UUID.randomUUID().toString()

  private fun catalog(modes: JSONObject): ByteArray = JSONObject()
    .put("macName", "Example")
    .put("protocol", 1)
    .put("scopedWindow", true)
    .put("launchID", launch)
    .put("active", JSONObject().put("none", JSONObject()))
    .put("windows", emptyList<Any>())
    .put("viewerModes", modes)
    .toString()
    .toByteArray(Charsets.UTF_8)

  private fun modes(generation: String, phase: JSONObject): JSONObject = JSONObject()
    .put("generation", generation)
    .put("offered", listOf("terminal"))
    .put("terminalConsent", phase)

  private fun consent(phase: String, request: String? = null, attachment: String? = null) = JSONObject()
    .put("version", 1)
    .put("phase", phase)
    .apply {
      if (request != null) put("request", request)
      if (attachment != null) put("attachment", attachment)
    }

  @Test
  fun parsesTheThreeTerminalPhases() {
    assertEquals(
      HomeTerminalProtocol.Offer.Offered("Example", launch, generation),
      HomeTerminalProtocol.parseOffer(catalog(modes(generation, consent("offered")))),
    )
    assertEquals(
      HomeTerminalProtocol.Offer.Pending("Example", launch, pendingGeneration, generation),
      HomeTerminalProtocol.parseOffer(
        catalog(modes(pendingGeneration, consent("pending", request = generation))),
      ),
    )
    val granted = JSONObject()
      .put("generation", approvedGeneration)
      .put("offered", listOf("terminal"))
      .put("active", "terminal")
      .put("terminalConsent", consent("granted", request = generation, attachment = attachment))
    assertEquals(
      HomeTerminalProtocol.Offer.Granted("Example", launch, approvedGeneration, generation, attachment),
      HomeTerminalProtocol.parseOffer(catalog(granted)),
    )
  }

  @Test
  fun terminalHelloCarriesNoSingleWindowOrOtherCapability() {
    val hello = JSONObject(
      String(
        MirrorNegotiatedHello("1.0", "7", 1, "device", terminal = true).payload(),
        Charsets.UTF_8,
      ),
    )
    assertEquals(
      setOf("appVersion", "build", "protocol", "device", "viewerModes", "terminalConsent"),
      hello.keys().asSequence().toSet(),
    )
    assertEquals(1, hello.getInt("viewerModes"))
    assertEquals(1, hello.getInt("terminalConsent"))
  }

  @Test
  fun requestIsExactlyTheOneUseShape() {
    val request = JSONObject(String(HomeTerminalProtocol.request(generation), Charsets.UTF_8))
    assertEquals(setOf("generation", "mode", "terminalConsent"), request.keys().asSequence().toSet())
    assertEquals(generation, request.getString("generation"))
    assertEquals("terminal", request.getString("mode"))
    assertEquals(1, request.getInt("terminalConsent"))
  }

  @Test
  fun rejectsGeneralOffersAndMalformedConsent() {
    val mirror = JSONObject()
      .put("generation", generation)
      .put("offered", listOf("mirror"))
      .put("terminalConsent", consent("offered"))
    assertNull(HomeTerminalProtocol.parseOffer(catalog(mirror)))

    val extra = modes(generation, consent("offered")).put("active", "terminal")
    assertNull(HomeTerminalProtocol.parseOffer(catalog(extra)))

    val wrongVersion = modes(generation, consent("offered").put("version", 2))
    assertNull(HomeTerminalProtocol.parseOffer(catalog(wrongVersion)))

    val missingRequest = modes(pendingGeneration, consent("pending"))
    assertNull(HomeTerminalProtocol.parseOffer(catalog(missingRequest)))

    val uppercase = modes(generation.uppercase(), consent("offered"))
    assertNull(HomeTerminalProtocol.parseOffer(catalog(uppercase)))

    val duplicate = catalog(modes(generation, consent("offered")))
      .decodeToString()
      .replaceFirst("\"macName\":\"Example\"", "\"macName\":\"Example\",\"macName\":\"Example\"")
    assertNull(HomeTerminalProtocol.parseOffer(duplicate.toByteArray()))

    val locked = JSONObject(String(catalog(modes(generation, consent("offered"))), Charsets.UTF_8))
      .put("locked", false)
    assertNull(HomeTerminalProtocol.parseOffer(locked.toString().toByteArray()))
  }

  @Test
  fun waitingListCarriesNoGrant() {
    // The real pre-Hello catalog: empty windows, active none, metadata only.
    val waiting = JSONObject()
      .put("macName", "Example")
      .put("protocol", 1)
      .put("scopedWindow", true)
      .put("pointerTilt", 1)
      .put("launchID", launch)
      .put("hostVersion", "0.4.0")
      .put("scopedViewport", 1)
      .put("active", JSONObject().put("none", JSONObject()))
      .put("windows", emptyList<Any>())
      .toString()
      .toByteArray()
    assertTrue(HomeTerminalProtocol.isHarmlessWaitingList(waiting))
    assertNull(HomeTerminalProtocol.parseOffer(waiting))

    // A grant beside the same empty list is not a waiting catalog.
    val granted = JSONObject(String(waiting, Charsets.UTF_8)).put("macTerminal", 1)
    assertTrue(!HomeTerminalProtocol.isHarmlessWaitingList(granted.toString().toByteArray()))
  }

  @Test
  fun waitingListRejectsCapabilitiesAndDisplayInventory() {
    fun waiting(extra: JSONObject.() -> Unit): ByteArray = JSONObject()
      .put("macName", "Example")
      .put("active", JSONObject().put("none", JSONObject()))
      .put("windows", emptyList<Any>())
      .apply(extra)
      .toString()
      .toByteArray()

    // The idle scoped list may carry pointerTilt and the ordinary scoped fields.
    assertTrue(
      HomeTerminalProtocol.isHarmlessWaitingList(
        waiting {
          put("pointerTilt", 1)
          put("protocol", 1)
          put("scopedWindow", true)
          put("scopedViewport", 1)
        },
      ),
    )
    // General capabilities are never waiting metadata on the Terminal link.
    for (field in listOf(
      "clipboard", "recordings", "gestures", "pinch", "keyRepeat", "galaxyUpdate", "appleUpdate",
    )) {
      assertTrue(!HomeTerminalProtocol.isHarmlessWaitingList(waiting { put(field, 1) }))
    }
    // Neither a display count nor a display name/index is waiting metadata.
    assertTrue(!HomeTerminalProtocol.isHarmlessWaitingList(waiting { put("desktopDisplays", 2) }))
    assertTrue(
      !HomeTerminalProtocol.isHarmlessWaitingList(
        waiting {
          put("desktopDisplays", 2)
          put("desktopDisplay", 1)
          put("desktopDisplayNames", listOf("Main"))
        },
      ),
    )
  }

  @Test
  fun attachmentFramesRoundTrip() {
    val size = HomeTerminalProtocol.Size(80, 24)
    val open = HomeTerminalProtocol.open(attachment, size)
    assertEquals(HomeTerminalProtocol.HEADER_BYTES + 4, open.size)
    assertEquals(1, open[0].toInt())
    assertEquals(attachment, String(open, 1, 36, Charsets.US_ASCII))

    val opened = ByteArray(HomeTerminalProtocol.HEADER_BYTES).also {
      it[0] = 2
      attachment.toByteArray(Charsets.US_ASCII).copyInto(it, 1)
    }
    assertEquals(HomeTerminalProtocol.Event.Opened(attachment), HomeTerminalProtocol.readEvent(opened))

    val output = HomeTerminalProtocol.readEvent(
      byteArrayOf(4) + attachment.toByteArray(Charsets.US_ASCII) + "hé".toByteArray(),
    )
    assertTrue(output is HomeTerminalProtocol.Event.Output)
    assertEquals("hé", String((output as HomeTerminalProtocol.Event.Output).bytes, Charsets.UTF_8))

    val ended = HomeTerminalProtocol.readEvent(
      byteArrayOf(7) + attachment.toByteArray(Charsets.US_ASCII) + byteArrayOf(0),
    )
    assertEquals(HomeTerminalProtocol.Event.Ended(attachment, 0), ended)

    assertEquals(HomeTerminalProtocol.HEADER_BYTES, HomeTerminalProtocol.close(attachment).size)
  }

  @Test
  fun anExitedShellEndsNormallyWhateverPhaseItReached() {
    // Reason 0 is the shell exiting: a normal end even before ready. The old
    // code called that "failed" unless the attachment was already ready.
    assertEquals("ended", HomeTerminalProtocol.endPhase(0))
    assertEquals("unavailable", HomeTerminalProtocol.endPhase(1))
    assertEquals("unavailable", HomeTerminalProtocol.endPhase(2))
    assertEquals("failed", HomeTerminalProtocol.endPhase(3))
    assertEquals("unavailable", HomeTerminalProtocol.endPhase(4))
    assertEquals("closed", HomeTerminalProtocol.endPhase(5))
    assertEquals("closed", HomeTerminalProtocol.endPhase(6))
    assertEquals("unavailable", HomeTerminalProtocol.endPhase(7))
    assertEquals("failed", HomeTerminalProtocol.endPhase(99))
  }

  @Test
  fun rejectsOutOfBoundsAttachmentFrames() {
    assertNull(HomeTerminalProtocol.readEvent(ByteArray(HomeTerminalProtocol.HEADER_BYTES)))
    assertNull(
      HomeTerminalProtocol.readEvent(
        byteArrayOf(7) + attachment.toByteArray(Charsets.US_ASCII) + byteArrayOf(8),
      ),
    )
    assertNull(
      HomeTerminalProtocol.readEvent(
        byteArrayOf(4) + attachment.uppercase().toByteArray(Charsets.US_ASCII),
      ),
    )
    var rejected = false
    try {
      HomeTerminalProtocol.input(attachment, ByteArray(HomeTerminalProtocol.MAX_DATA_BYTES + 1))
    } catch (_: IllegalArgumentException) {
      rejected = true
    }
    assertTrue(rejected)
    var sizeRejected = false
    try {
      HomeTerminalProtocol.Size(361, 24)
    } catch (_: IllegalArgumentException) {
      sizeRejected = true
    }
    assertTrue(sizeRejected)
  }
}
