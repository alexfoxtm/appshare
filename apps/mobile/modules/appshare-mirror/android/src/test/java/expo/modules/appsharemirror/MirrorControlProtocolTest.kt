package expo.modules.appsharemirror

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The control wire pieces against the agreed shapes: strict consent phases,
 * the marked ask, the unmarked stop and kind 8 events stamped with the live
 * scope. Pure values: no session, transport or surface.
 */
class MirrorControlProtocolTest {
  private val offer = "11111111-1111-4111-8111-111111111111"
  private val display = "22222222-2222-4222-8222-222222222222"
  private val picture = "33333333-3333-4333-8333-333333333333"
  private val scope = "44444444-4444-4444-8444-444444444444"

  private fun json(bytes: ByteArray): JSONObject = JSONObject(bytes.toString(Charsets.UTF_8))

  private fun desktop(
    active: MirrorActiveSource? = MirrorActiveSource.Desktop,
    generation: String = offer,
    display: String = this.display,
    scope: String? = this.scope,
    picture: String? = this.picture,
    consent: MirrorControlConsent = MirrorControlConsent.Offered(1),
    automatic: Boolean? = null,
    single: MirrorSingleWindow? = null,
  ) = MirrorWindowList(
    macName = "Studio",
    windows = emptyList(),
    viewerModes = MirrorViewerModeState(
      generation, listOf("mirror"), "mirror", null,
      MirrorMirrorGrant(
        displays = listOf(MirrorMirrorGrant.Display(display, "Built-in", null)),
        display = display,
        canControl = true,
        controlScope = scope,
        inputPaused = false,
        pictureScope = picture,
        automaticControl = automatic,
        controlConsent = consent,
      ),
    ),
    locked = false,
    offConsole = false,
    scopedWindow = true,
    singleWindow = single,
    active = active,
  )

  @Test
  fun exactConsentAskAndScopedEvents() {
    assertEquals(
      MirrorControlConsent.Offered(1),
      MirrorControlConsent.parse(JSONObject("""{"version":1,"phase":"offered"}""")),
    )
    assertEquals(
      MirrorControlConsent.Pending(1, offer),
      MirrorControlConsent.parse(JSONObject("""{"version":1,"phase":"pending","request":"$offer"}""")),
    )
    assertEquals(
      MirrorControlConsent.Granted(1, offer),
      MirrorControlConsent.parse(JSONObject("""{"version":1,"phase":"granted","request":"$offer"}""")),
    )

    val askBytes = MirrorControlAsk(offer, display).payload()
    assertTrue(askBytes.size <= 256)
    val ask = json(askBytes)
    assertEquals(
      setOf("generation", "mode", "display", "control", "mirrorControlConsent"),
      ask.keys().asSequence().toSet(),
    )
    assertEquals(offer, ask.getString("generation"))
    assertEquals("mirror", ask.getString("mode"))
    assertEquals(display, ask.getString("display"))
    assertEquals(false, ask.getBoolean("control"))
    assertEquals(1, ask.getInt("mirrorControlConsent"))

    val stop = json(MirrorControlStop(offer, display).payload())
    assertEquals(setOf("generation", "mode", "display", "control"), stop.keys().asSequence().toSet())
    assertEquals(false, stop.getBoolean("control"))

    val click = json(MirrorControlEvent.Pointer("leftDown", 0.375, 0.5).payload(scope))
    assertEquals(scope, click.getString("scopedWindowSwitch"))
    assertEquals("leftDown", click.getJSONObject("pointer").getString("_0"))

    val key = json(MirrorControlEvent.Key(MirrorHid.RETURN, true, MirrorHid.SHIFT).payload(scope))
    assertEquals(MirrorHid.RETURN, key.getJSONObject("key").getInt("hidUsage"))
    assertEquals(MirrorHid.SHIFT, key.getJSONObject("key").getLong("modifiers"))

    val text = json(MirrorControlEvent.Text("Aé🙂").payload(scope))
    assertEquals("Aé🙂", text.getJSONObject("text").getString("_0"))
  }

  @Test
  fun theKeyRowAdmitsOnlyItsFixedUsages() {
    val row = listOf(
      MirrorHid.RETURN, MirrorHid.ESCAPE, MirrorHid.TAB,
      MirrorHid.RIGHT, MirrorHid.LEFT, MirrorHid.DOWN, MirrorHid.UP,
      MirrorHid.DELETE_FORWARD, MirrorHid.HOME, MirrorHid.END,
      MirrorHid.PAGE_UP, MirrorHid.PAGE_DOWN,
    )
    for (usage in row) assertTrue(MirrorHid.isKeyRowUsage(usage))
    // Nothing outside the row rides the HID path: no arbitrary usages.
    for (usage in listOf(0, 4, MirrorHid.BACKSPACE, 45, 73, 83, 255)) {
      assertFalse(MirrorHid.isKeyRowUsage(usage))
    }
  }

  @Test
  fun theCommandPathAdmitsTheRowFunctionKeysAndShortcutsButNoArbitraryUsage() {
    for (usage in listOf(
      MirrorHid.RETURN, MirrorHid.ESCAPE, MirrorHid.TAB,
      MirrorHid.RIGHT, MirrorHid.LEFT, MirrorHid.DOWN, MirrorHid.UP,
      MirrorHid.DELETE_FORWARD, MirrorHid.HOME, MirrorHid.END,
      MirrorHid.PAGE_UP, MirrorHid.PAGE_DOWN,
    )) {
      assertTrue(MirrorHid.isCommandUsage(usage))
    }
    for (usage in MirrorHid.F1..MirrorHid.F12) assertTrue(MirrorHid.isCommandUsage(usage))
    // C, V, X, Z, A, S, F, T, W, Q, N and space.
    for (usage in listOf(6, 25, 27, 29, 4, 22, 9, 23, 26, 20, 17, MirrorHid.SPACE)) {
      assertTrue(MirrorHid.isCommandUsage(usage))
    }
    // A modifier is a field on the event, never a usage: its HID keys never ride.
    for (usage in listOf(0, 5, MirrorHid.BACKSPACE, 45, 73, 83, 224, 225, 226, 227, 255)) {
      assertFalse(MirrorHid.isCommandUsage(usage))
    }
  }

  @Test
  fun aShortcutKeyNeedsAModifier() {
    assertTrue(MirrorHid.admitsKey(6, MirrorHid.COMMAND))
    assertTrue(MirrorHid.admitsKey(MirrorHid.SPACE, MirrorHid.COMMAND or MirrorHid.SHIFT))
    // A bare letter or space is typing, which the keyboard owns.
    assertFalse(MirrorHid.admitsKey(6, 0L))
    assertFalse(MirrorHid.admitsKey(MirrorHid.SPACE, 0L))
    assertTrue(MirrorHid.admitsKey(MirrorHid.TAB, 0L))
    assertTrue(MirrorHid.admitsKey(MirrorHid.F1, 0L))
    assertTrue(MirrorHid.admitsKey(MirrorHid.HOME, 0L))
    assertTrue(MirrorHid.admitsKey(MirrorHid.PAGE_DOWN, MirrorHid.COMMAND))
    assertFalse(MirrorHid.admitsKey(6, MirrorHid.COMMAND or 1L))
    assertFalse(MirrorHid.admitsKey(5, MirrorHid.COMMAND))
  }

  @Test
  fun theModifierFieldIsStrictlyMasked() {
    assertTrue(MirrorHid.admitsModifiers(0))
    assertTrue(MirrorHid.admitsModifiers(MirrorHid.SHIFT or MirrorHid.COMMAND))
    assertTrue(MirrorHid.admitsModifiers(MirrorHid.MODIFIER_MASK))
    assertFalse(MirrorHid.admitsModifiers(1))
    assertFalse(MirrorHid.admitsModifiers(-1))
    assertFalse(MirrorHid.admitsModifiers(MirrorHid.MODIFIER_MASK or (1L shl 21)))
  }

  @Test
  fun aFunctionKeyEventCarriesItsUsageAndModifierBits() {
    val event = json(
      MirrorControlEvent.Key(
        MirrorHid.F12, true, MirrorHid.COMMAND or MirrorHid.SHIFT,
      ).payload(scope),
    )
    assertEquals(MirrorHid.F12, event.getJSONObject("key").getInt("hidUsage"))
    assertEquals(
      MirrorHid.COMMAND or MirrorHid.SHIFT,
      event.getJSONObject("key").getLong("modifiers"),
    )
    assertEquals(true, event.getJSONObject("key").getBoolean("down"))
    // Outside the mask the wire event itself refuses to build.
    assertThrows(IllegalArgumentException::class.java) {
      MirrorControlEvent.Key(MirrorHid.F12, true, 1L).payload(scope)
    }
  }

  @Test
  fun malformedConsentAndUnscopedEventsAreRejected() {
    assertNull(MirrorControlConsent.parse(JSONObject("""{"version":2,"phase":"offered"}""")))
    assertNull(MirrorControlConsent.parse(JSONObject("""{"version":1,"phase":"granted"}""")))
    assertNull(MirrorControlConsent.parse(JSONObject("""{"version":1,"phase":"pending","request":"not-a-uuid"}""")))
    assertNull(
      MirrorControlConsent.parse(JSONObject("""{"version":1,"phase":"offered","controlScope":"$scope"}""")),
    )
    assertThrows(IllegalArgumentException::class.java) {
      MirrorControlEvent.Pointer("bogus", 0.1, 0.2).payload(scope)
    }
    assertThrows(IllegalArgumentException::class.java) {
      MirrorControlEvent.Pointer("move", Double.NaN, 0.5).payload(scope)
    }
    assertThrows(IllegalArgumentException::class.java) {
      MirrorControlEvent.Text("bad\u0000text").payload(scope)
    }
    assertThrows(IllegalArgumentException::class.java) {
      MirrorControlEvent.Key(0, true, 0).payload(scope)
    }
    assertThrows(IllegalArgumentException::class.java) {
      MirrorControlEvent.Key(MirrorHid.RETURN, true, -1L).payload(scope)
    }
    assertThrows(IllegalArgumentException::class.java) {
      MirrorControlEvent.Pointer("move", 0.5, 0.5).payload("not-a-uuid")
    }
    assertThrows(IllegalArgumentException::class.java) {
      MirrorControlAsk("not-a-uuid", display).payload()
    }
  }

  @Test
  fun fullDesktopCatalogIsTheOnlyControlSource() {
    val list = desktop()
    val mirror = mirrorControlDesktop(list)
    assertNotNull(mirror)
    assertEquals(scope, mirror?.controlScope)
    assertEquals(display, mirror?.display)
  }

  @Test
  fun controlDesktopRejectsEveryNonDesktopShape() {
    assertNull(mirrorControlDesktop(desktop(active = MirrorActiveSource.None)))
    assertNull(mirrorControlDesktop(desktop(active = null)))
    assertNull(mirrorControlDesktop(desktop(active = MirrorActiveSource.Window(7))))
    assertNull(mirrorControlDesktop(desktop(generation = MirrorMirrorGrant.ZERO_UUID)))
    assertNull(mirrorControlDesktop(desktop(scope = display)))
    assertNull(mirrorControlDesktop(desktop(picture = scope)))
    assertNull(mirrorControlDesktop(desktop(consent = MirrorControlConsent.Granted(1, display))))
    assertNull(mirrorControlDesktop(desktop(automatic = true)))
    assertNull(mirrorControlDesktop(desktop(single = MirrorSingleWindow.Offered())))
  }
}
