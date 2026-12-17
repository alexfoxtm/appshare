package expo.modules.appsharemirror

import java.nio.ByteBuffer
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class HomeFileWireTest {
  private val grant = "0f5c2f5e-6a1b-4c3d-9e8f-0a1b2c3d4e5f"
  private val id = "9b2d3f4e-5a6b-4c7d-8e9f-0123456789ab"

  @Test
  fun mirrorAndTerminalHellosAreByteForByteTheOldBuilder() {
    fun oldHello(
      terminal: Boolean,
      consent: Int?,
      single: Int,
    ): ByteArray = JSONObject().apply {
      put("appVersion", "0.7")
      put("build", "42")
      put("protocol", 1)
      put("device", "Pixel 8")
      put("viewerModes", 1)
      if (terminal) put("terminalConsent", 1) else put("singleWindow", single)
      consent?.let {
        put("mirrorControlConsent", it)
        put("scopedWindowSwitch", MirrorFieldFocusHello.SCOPED_WINDOW_SWITCH)
        put("scopedFieldFocus", MirrorFieldFocusHello.SCOPED_FIELD_FOCUS)
        put("mirrorFieldFocus", MirrorFieldFocusHello.MIRROR_FIELD_FOCUS)
        put("mirrorFieldTap", MirrorFieldFocusHello.MIRROR_FIELD_TAP)
      }
    }.toString().toByteArray(Charsets.UTF_8)

    for (single in listOf(1, 2)) {
      val hello = MirrorNegotiatedHello("0.7", "42", 1, "Pixel 8", singleWindow = single)
      assertArrayEquals(oldHello(false, null, single), hello.payload())
    }
    assertArrayEquals(
      oldHello(true, null, 1),
      MirrorNegotiatedHello("0.7", "42", 1, "Pixel 8", terminal = true).payload(),
    )
    assertArrayEquals(
      oldHello(false, MirrorControlConsent.VERSION, 2),
      MirrorNegotiatedHello(
        "0.7", "42", 1, "Pixel 8", mirrorControlConsent = MirrorControlConsent.VERSION, singleWindow = 2,
      ).payload(),
    )
  }

  /**
   * The Mac registers Mirror field focus per connection from these Hello
   * markers. A marked Hello carries the full set; an unmarked one carries none,
   * because the Mac refuses any other shape.
   */
  @Test
  fun onlyAMarkedMirrorHelloAdvertisesFieldFocus() {
    val marked = JSONObject(
      MirrorNegotiatedHello("0.7", "42", 1, "Pixel 8", mirrorControlConsent = MirrorControlConsent.VERSION)
        .payload().toString(Charsets.UTF_8),
    )
    assertEquals(MirrorFieldFocusHello.SCOPED_WINDOW_SWITCH, marked.getInt("scopedWindowSwitch"))
    assertEquals(MirrorFieldFocusHello.SCOPED_FIELD_FOCUS, marked.getInt("scopedFieldFocus"))
    assertEquals(MirrorFieldFocusHello.MIRROR_FIELD_FOCUS, marked.getInt("mirrorFieldFocus"))
    assertEquals(MirrorFieldFocusHello.MIRROR_FIELD_TAP, marked.getInt("mirrorFieldTap"))
    for (absent in listOf("scopedFieldTap", "scopedSlider")) {
      assertFalse("$absent is not negotiated by this link", marked.has(absent))
    }

    val unmarked = JSONObject(
      MirrorNegotiatedHello("0.7", "42", 1, "Pixel 8").payload().toString(Charsets.UTF_8),
    )
    for (absent in listOf(
      "scopedWindowSwitch", "scopedFieldFocus", "mirrorFieldFocus", "mirrorFieldTap",
    )) {
      assertFalse("$absent must not ride an unmarked Hello", unmarked.has(absent))
    }
  }

  @Test
  fun filesHelloCarriesExactlyTheUploadFields() {
    val hello = JSONObject(
      MirrorNegotiatedHello("0.7", "42", 1, "Pixel 8", filesOnly = true)
        .payload().toString(Charsets.UTF_8),
    )
    assertEquals(
      setOf("appVersion", "build", "protocol", "device", "fileSend", "uploadGrantBinding", "filesOnly"),
      hello.keys().asSequence().toSet(),
    )
    assertEquals(1, hello.getInt("fileSend"))
    assertEquals(1, hello.getInt("uploadGrantBinding"))
    assertEquals(1, hello.getInt("filesOnly"))
    assertEquals(1, hello.getInt("protocol"))
    for (absent in listOf(
      "viewerModes", "singleWindow", "terminalConsent", "mirrorControlConsent", "fileReceive", "macTerminal",
    )) {
      assertFalse("$absent must not be in a files-only Hello", hello.has(absent))
    }
  }

  @Test
  fun aFilesHelloWithAnyViewerFeatureIsRefused() {
    assertThrows(IllegalArgumentException::class.java) {
      MirrorNegotiatedHello(filesOnly = true, terminal = true)
    }
    assertThrows(IllegalArgumentException::class.java) {
      MirrorNegotiatedHello(filesOnly = true, mirrorControlConsent = MirrorControlConsent.VERSION)
    }
  }

  @Test
  fun namesAreCleanedByTheMacRules() {
    val vectors = mapOf(
      "a/b:c" to "a-b-c",
      "  report. . " to "report",
      "..hidden" to "File..hidden",
      "" to "File",
      "line\nfeed" to "linefeed",
      "bidi\u202Etxt" to "biditxt",
      "zero\u200Bwidth" to "zerowidth",
    )
    for ((raw, clean) in vectors) {
      assertEquals(raw, clean, HomeFileWire.clean(raw))
      assertEquals("idempotent", clean, HomeFileWire.clean(clean))
      assertTrue(HomeFileWire.validName(clean))
    }
    assertFalse(HomeFileWire.validName(".hidden"))
    assertFalse(HomeFileWire.validName("a:b"))
    assertFalse(HomeFileWire.validName(""))
  }

  @Test
  fun aLongNameKeepsItsExtensionWhole() {
    val name = "x".repeat(300) + ".pdf"
    val clean = HomeFileWire.clean(name)
    assertTrue(clean.endsWith(".pdf"))
    assertTrue(clean.toByteArray().size <= 255)
  }

  @Test
  fun sha256MatchesTheEmptyDigest() {
    assertEquals(HomeFileWire.EMPTY_SHA256, HomeFileWire.sha256(ByteArray(0)))
  }

  @Test
  fun offerHasTheMacShapeAndTheExactGrant() {
    val payload = HomeFileWire.offer(id, "clip.mov", 1234, HomeFileWire.sha256(byteArrayOf(1)), "video/quicktime", grant)
    assertEquals(HomeFileWire.Op.OFFER.value, payload[0].toInt())
    val json = JSONObject(payload.decodeToString(1, payload.size))
    assertEquals(id, json.getString("id"))
    assertEquals("clip.mov", json.getString("name"))
    assertEquals(1234, json.getLong("size"))
    assertEquals(grant, json.getString("uploadGrant"))
    assertEquals("video/quicktime", json.getString("mimeType"))
    assertTrue(HomeFileWire.isToken(json.getString("id")))
    assertTrue(HomeFileWire.isGrant(json.getString("uploadGrant")))
  }

  @Test
  fun aFileOverTwoGiBIsRefused() {
    assertThrows(IllegalArgumentException::class.java) {
      HomeFileWire.offer(id, "big.mov", HomeFileWire.MAX_FILE_SIZE + 1, HomeFileWire.EMPTY_SHA256, null, grant)
    }
  }

  @Test
  fun chunkCarriesTheBigEndianOffsetAndOnlyItsBytes() {
    val data = ByteArray(70_000) { (it % 251).toByte() }
    val payload = HomeFileWire.chunk(id, 65_536, data, 65_536)
    assertEquals(HomeFileWire.CHUNK_HEADER_BYTES + 65_536, payload.size)
    assertEquals(HomeFileWire.Op.CHUNK.value, payload[0].toInt())
    assertEquals(id, payload.decodeToString(1, 1 + 36))
    assertEquals(65_536L, ByteBuffer.wrap(payload, 37, 8).long)
    assertThrows(IllegalArgumentException::class.java) {
      HomeFileWire.chunk(id, HomeFileWire.MAX_FILE_SIZE, ByteArray(2), 2)
    }
  }

  @Test
  fun inboundFramesAreValidatedBeforeTheyAreBelieved() {
    val accept = byteArrayOf(14) + """{"id":"$id","window":65536}""".toByteArray()
    assertEquals(HomeFileWire.Inbound.Accept(id, 65_536), HomeFileWire.parseInbound(accept))
    assertEquals(
      HomeFileWire.Inbound.Accept(id, 65_536),
      HomeFileWire.parseInbound(byteArrayOf(14) + """{"id":"$id"}""".toByteArray()),
    )
    assertNull(HomeFileWire.parseInbound(byteArrayOf(14) + """{"id":"$id","window":0}""".toByteArray()))
    assertNull(HomeFileWire.parseInbound(byteArrayOf(14) + """{"id":"not-a-uuid","window":65536}""".toByteArray()))
    assertEquals(
      HomeFileWire.Inbound.Ack(id, 4096),
      HomeFileWire.parseInbound(byteArrayOf(16) + """{"id":"$id","received":4096}""".toByteArray()),
    )
    assertNull(HomeFileWire.parseInbound(byteArrayOf(16) + """{"id":"$id","received":-1}""".toByteArray()))
    assertEquals(
      HomeFileWire.Inbound.Cancel(id, "busy"),
      HomeFileWire.parseInbound(byteArrayOf(18) + """{"id":"$id","reason":"busy"}""".toByteArray()),
    )
    // An offer or chunk is Mac-to-device only: the device never accepts one.
    assertNull(HomeFileWire.parseInbound(byteArrayOf(13) + """{"id":"$id"}""".toByteArray()))
  }

  @Test
  fun receiptsNeedARealAbsolutePathAndACleanName() {
    val receipt = byteArrayOf(17) +
      """{"id":"$id","verified":true,"savedFolder":"/Users/me/Downloads/AppShare","savedName":"clip.mov"}"""
        .toByteArray()
    assertEquals(
      HomeFileWire.Inbound.Complete(id, "/Users/me/Downloads/AppShare", "clip.mov"),
      HomeFileWire.parseInbound(receipt),
    )
    for (bad in listOf(
      """{"id":"$id","verified":false,"savedFolder":"/Users/me","savedName":"clip.mov"}""",
      """{"id":"$id","verified":true,"savedFolder":"relative","savedName":"clip.mov"}""",
      """{"id":"$id","verified":true,"savedFolder":"/Users/../me","savedName":"clip.mov"}""",
      """{"id":"$id","verified":true,"savedFolder":"/Users/me","savedName":".hidden"}""",
      """{"id":"$id","verified":true,"savedFolder":"/Users/me","savedName":"a/b"}""",
    )) {
      assertNull(bad, HomeFileWire.parseInbound(byteArrayOf(17) + bad.toByteArray()))
    }
  }

  @Test
  fun statusReadsOnlyTypedFieldsAndNeverInventsAGrant() {
    val status = HomeFileWire.parseStatus(
      """{"macName":"Studio","windows":[],"locked":false,"hostFileReceive":true,"uploadGrant":"$grant","filesOnly":1}"""
        .toByteArray(),
    )
    assertEquals(HomeFileWire.Status(false, true, grant, true), status)
    assertEquals(
      HomeFileWire.Status(true, false, null, false),
      HomeFileWire.parseStatus("""{"locked":true,"hostFileReceive":false}""".toByteArray()),
    )
    assertNull(
      HomeFileWire.parseStatus("""{"locked":false,"uploadGrant":"not-a-grant"}""".toByteArray())
        ?.uploadGrant,
    )
    assertNull(HomeFileWire.parseStatus("not json".toByteArray()))
  }
}
