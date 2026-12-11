package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * The kind 216 composer against the host's `ViewerModeRequest.parse` and
 * `HostViewerModeSession.begin` rules. Pure: no JSON, no transport.
 */
class MirrorViewerModeRequestTest {
  private val generation = "11111111-1111-4111-8111-111111111111"
  private val displayA = "22222222-2222-4222-8222-222222222222"
  private val displayB = "33333333-3333-4333-8333-333333333333"
  private val controlScope = "44444444-4444-4444-8444-444444444444"
  private val pictureScope = "55555555-5555-4555-8555-555555555555"

  private fun grant(
    canControl: Boolean = true,
    inputPaused: Boolean? = false,
    display: String = displayA,
    control: String? = controlScope,
  ) = MirrorMirrorGrant(
    displays = listOf(
      MirrorMirrorGrant.Display(displayA, "Built-in", null),
      MirrorMirrorGrant.Display(displayB, "Studio Display", "screen"),
    ),
    display = display,
    canControl = canControl,
    controlScope = control,
    inputPaused = inputPaused,
    pictureScope = pictureScope,
    automaticControl = null,
  )

  private fun list(
    offersMirror: Boolean = true,
    generation: String = generation,
    mirror: MirrorMirrorGrant? = grant(),
    locked: Boolean? = false,
  ) = MirrorWindowList(
    viewerModes = MirrorViewerModeState(generation, listOf("mirror", "windows"), "mirror", null, mirror),
    locked = locked,
    offConsole = null,
  )

  @Test
  fun namesTheSelectedDisplayAndControl() {
    val request = mirrorViewerModeRequest(list(), displayB, true)
    assertEquals(generation, request?.generation)
    assertEquals("mirror", request?.mode)
    assertEquals(displayB, request?.display)
    assertEquals(true, request?.control)
  }

  @Test
  fun defaultsToTheMacsCurrentDisplay() {
    val request = mirrorViewerModeRequest(list(), null, null)
    assertEquals(displayA, request?.display)
    assertNull(request?.control)
  }

  @Test
  fun refusesControlTheGrantCannotGive() {
    assertNull(mirrorViewerModeRequest(list(mirror = grant(canControl = false, control = null)), null, true))
  }

  @Test
  fun stillAllowsViewOnlyWithoutControl() {
    val request = mirrorViewerModeRequest(list(mirror = grant(canControl = false, control = null)), null, null)
    assertEquals(generation, request?.generation)
  }

  @Test
  fun refusesADisplayTheOfferDoesNotList() {
    assertNull(
      mirrorViewerModeRequest(list(), "66666666-6666-4666-8666-666666666666", null),
    )
  }

  @Test
  fun refusesAMalformedGeneration() {
    assertNull(mirrorViewerModeRequest(list(generation = "not-a-uuid"), null, null))
  }

  @Test
  fun refusesWhenMirrorIsNotOffered() {
    assertNull(mirrorViewerModeRequest(list(offersMirror = false), null, null))
  }

  @Test
  fun refusesAGrantTheHostWouldNotAccept() {
    // The selected display is not in the list: ViewerMirrorState.valid is false.
    assertNull(
      mirrorViewerModeRequest(
        list(mirror = grant(display = "66666666-6666-4666-8666-666666666666")),
        null,
        null,
      ),
    )
    // A control scope without Control.
    assertNull(mirrorViewerModeRequest(list(mirror = grant(canControl = false)), null, null))
  }

  @Test
  fun modeSwitchBeforeAnyGrantCarriesNoDisplayOrControl() {
    val request = mirrorViewerModeRequest(list(mirror = null), null, null)
    assertEquals(generation, request?.generation)
    assertNull(request?.display)
    assertNull(request?.control)
    assertNull(mirrorViewerModeRequest(list(mirror = null), displayA, null))
    assertNull(mirrorViewerModeRequest(list(mirror = null), null, true))
  }
}
