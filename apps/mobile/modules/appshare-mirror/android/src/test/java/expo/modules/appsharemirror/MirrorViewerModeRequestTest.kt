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
    offerGeneration: String = generation,
    mirror: MirrorMirrorGrant? = grant(),
    locked: Boolean? = false,
  ) = MirrorWindowList(
    macName = "Studio",
    windows = emptyList(),
    viewerModes = MirrorViewerModeState(
      offerGeneration,
      if (offersMirror) listOf("mirror", "windows") else listOf("windows"),
      "mirror",
      null,
      mirror,
    ),
    locked = locked,
    offConsole = null,
    scopedWindow = null,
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
    assertNull(mirrorViewerModeRequest(list(offerGeneration = "not-a-uuid"), null, null))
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

  @Test
  fun refusesControlWhileInputIsPaused() {
    assertNull(mirrorViewerModeRequest(list(mirror = grant(inputPaused = true)), null, true))
    // Turning Control off is always allowed.
    assertEquals(false, mirrorViewerModeRequest(list(mirror = grant(inputPaused = true)), null, false)?.control)
  }

  @Test
  fun explicitViewOnlySurvivesTheFirstRequest() {
    // The host's automatic Control applies only when the field is omitted.
    val noGrant = mirrorViewerModeRequest(list(mirror = null), null, false)
    assertEquals(false, noGrant?.control)
    val viewOnly = mirrorViewerModeRequest(list(mirror = grant(canControl = false, control = null)), null, false)
    assertEquals(false, viewOnly?.control)
  }

  @Test
  fun parsesTheHostsMirrorList() {
    val json = """
      {"macName":"Studio","windows":[],"active":{"desktop":{}},
       "viewerModes":{"generation":"$generation","offered":["mirror","windows"],
       "active":"mirror","mirror":{"displays":[
       {"id":"$displayA","name":"Built-in"},
       {"id":"$displayB","name":"Studio Display","role":"screen"}],
       "display":"$displayA","canControl":true,"controlScope":"$controlScope",
       "pictureScope":"$pictureScope","inputPaused":false}},
       "scopedWindow":true,"locked":false}
    """
    val list = parseMirrorWindowList(json.toByteArray())
    assertEquals(generation, list?.viewerModes?.generation)
    assertEquals(displayA, list?.viewerModes?.mirror?.display)
    assertEquals(2, list?.viewerModes?.mirror?.displays?.size)
    assertEquals(true, list?.scopedWindow)
    assertEquals(true, list?.viewerModes?.mirror?.valid)
  }

  @Test
  fun rejectsAViewerModesOfTheWrongType() {
    // Present but not an object: a rejected list, never "absent" (legacy).
    assertNull(parseMirrorWindowList("""{"viewerModes":"legacy"}""".toByteArray()))
    // The host always sends macName and windows: `{}` is not a legacy list.
    assertNull(parseMirrorWindowList("{}".toByteArray()))
    assertNull(parseMirrorWindowList("""{"viewerModes":{"generation":1}}""".toByteArray()))
  }

  @Test
  fun eligibilityIsOneRuleForSourcesAndWrites() {
    assertEquals(
      MirrorEligibility.Share.VIEWER_MODE,
      mirrorEligibility(list()).share,
    )
    assertEquals(
      MirrorEligibility.Share.LEGACY_DESKTOP,
      mirrorEligibility(MirrorWindowList("Studio", emptyList(), null, null, null, null)).share,
    )
    // A scoped list without viewer modes is not legacy.
    assertEquals(
      MirrorEligibility.Share.NONE,
      mirrorEligibility(MirrorWindowList("Studio", emptyList(), null, null, null, true)).share,
    )
    assertEquals(
      MirrorEligibility.Share.NONE,
      mirrorEligibility(list(locked = true)).share,
    )
    assertEquals(
      MirrorEligibility.Share.NONE,
      mirrorEligibility(MirrorWindowList("Studio", emptyList(), null, null, true, null)).share,
    )
    assertEquals(
      MirrorEligibility.Share.NONE,
      mirrorEligibility(list(offersMirror = false)).share,
    )
    assertEquals(
      MirrorEligibility.Share.NONE,
      mirrorEligibility(list(mirror = grant(display = "66666666-6666-4666-8666-666666666666"))).share,
    )
  }
}
