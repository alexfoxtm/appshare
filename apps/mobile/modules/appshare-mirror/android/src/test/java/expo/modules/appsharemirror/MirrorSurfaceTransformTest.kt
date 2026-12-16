package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.roundToInt

/**
 * The per-sample transform: its numbers must be the geometry the touch model
 * uses, and a sample that changes nothing must not invalidate the surface a
 * second time.
 */
class MirrorSurfaceTransformTest {
  private val pane = MirrorGeometry.Size(400.0, 800.0)
  private val picture = MirrorGeometry.Size(1440.0, 900.0)
  private val density = 3.0f

  @Test
  fun theNumbersAreTheGeometryTheTouchModelUses() {
    val transform = MirrorSurfaceTransform()
    val fitted = MirrorGeometry.fittedSize(pane, picture)
    val zoom = 2.5
    val pan = MirrorGeometry.Point(12.0, -7.0)
    assertEquals(
      MirrorSurfaceTransform.Change.CHANGED,
      transform.compute(pane, picture, zoom, pan.x, pan.y, density),
    )
    assertEquals((fitted.width * zoom / pane.width).toFloat(), transform.scaleX, 0f)
    assertEquals((fitted.height * zoom / pane.height).toFloat(), transform.scaleY, 0f)
    assertEquals((pane.width * density / 2).toFloat(), transform.centerX, 0f)
    assertEquals((pane.height * density / 2).toFloat(), transform.centerY, 0f)
    assertEquals((pan.x * density).toFloat(), transform.translateX, 0f)
    assertEquals((pan.y * density).toFloat(), transform.translateY, 0f)
  }

  @Test
  fun aRepeatedSampleDoesNotInvalidateAgain() {
    val transform = MirrorSurfaceTransform()
    assertEquals(
      MirrorSurfaceTransform.Change.CHANGED,
      transform.compute(pane, picture, 2.0, 10.0, 5.0, density),
    )
    // The touch panel often reports the same geometry twice in one display
    // frame: the second one must be a no-op, not another invalidate.
    repeat(100) {
      assertEquals(
        MirrorSurfaceTransform.Change.UNCHANGED,
        transform.compute(pane, picture, 2.0, 10.0, 5.0, density),
      )
    }
  }

  @Test
  fun everyDistinctSampleInvalidatesExactlyOnce() {
    val transform = MirrorSurfaceTransform()
    var changed = 0
    var zoom = 1.0
    repeat(1_000) {
      zoom += 0.001
      if (transform.compute(pane, picture, zoom, zoom / 2, 0.0, density) ==
        MirrorSurfaceTransform.Change.CHANGED
      ) changed += 1
    }
    assertEquals(1_000, changed)
  }

  @Test
  fun aLostPictureIsClearedOnceAndNotPerSample() {
    val transform = MirrorSurfaceTransform()
    // Nothing to draw yet: there is no matrix to reset.
    assertEquals(
      MirrorSurfaceTransform.Change.UNCHANGED,
      transform.compute(pane, null, 1.0, 0.0, 0.0, density),
    )
    assertEquals(
      MirrorSurfaceTransform.Change.CHANGED,
      transform.compute(pane, picture, 1.0, 0.0, 0.0, density),
    )
    assertEquals(
      MirrorSurfaceTransform.Change.INVALID,
      transform.compute(pane, null, 1.0, 0.0, 0.0, density),
    )
    repeat(10) {
      assertEquals(
        MirrorSurfaceTransform.Change.UNCHANGED,
        transform.compute(pane, null, 1.0, 0.0, 0.0, density),
      )
    }
  }

  @Test
  fun aDensityChangeRedrawsEvenWhenEveryDpInputIsUnchanged() {
    val transform = MirrorSurfaceTransform()
    assertEquals(
      MirrorSurfaceTransform.Change.CHANGED,
      transform.compute(pane, picture, 2.0, 10.0, 5.0, density),
    )
    // A proportional display switch keeps the pane, the picture, the zoom and
    // the pan; only the density moves. The pivot and the translation are
    // pixels, so the matrix differs and must be drawn again.
    assertEquals(
      MirrorSurfaceTransform.Change.CHANGED,
      transform.compute(pane, picture, 2.0, 10.0, 5.0, density * 2),
    )
  }

  // MARK: - The SurfaceTexture keeps the decoder's presentation rect

  /** A 16:10 Mac picture, and the Galaxy Fold panes in pixels. */
  private val macPicture = MirrorGeometry.Size(2880.0, 1800.0)
  private val foldCover = MirrorGeometry.Size(1080.0, 2340.0)
  private val foldInner = MirrorGeometry.Size(2136.0, 2532.0)
  private val foldInnerLandscape = MirrorGeometry.Size(2532.0, 2136.0)

  /**
   * One synthetic SurfaceTexture: [defaultBuffer] is what the producer would
   * see. TextureView writes the view's pixel size into it on creation and on
   * every size change, then calls `onSurfaceTextureSizeChanged`; the mirror's
   * re-assert is the only writer of the presentation rect.
   */
  private class SyntheticSurfaceTexture {
    var defaultBuffer = MirrorPresentationBuffer.Size(0, 0)
      private set
    private val mirror = MirrorPresentationBuffer()

    /** Framework `TextureView.onSizeChanged(view)` followed by the listener. */
    fun viewResized(pane: MirrorGeometry.Size, presentation: MirrorGeometry.Size?) {
      defaultBuffer = MirrorPresentationBuffer.Size(
        pane.width.roundToInt(), pane.height.roundToInt(),
      )
      mirror.next(presentation, viewResized = true)?.let { defaultBuffer = it }
    }

    /** A new picture or a resolution adaptation, with no view resize. */
    fun presentationChanged(presentation: MirrorGeometry.Size?) {
      mirror.next(presentation, viewResized = false)?.let { defaultBuffer = it }
    }
  }

  private fun presentation(picture: MirrorGeometry.Size) =
    MirrorPresentationBuffer.Size(picture.width.roundToInt(), picture.height.roundToInt())

  @Test
  fun aFoldNeverLeavesTheSyntheticSurfaceAtThePaneSize() {
    val surface = SyntheticSurfaceTexture()
    for (pane in listOf(foldCover, foldInner, foldInnerLandscape, foldCover)) {
      surface.viewResized(pane, macPicture)
      // The framework's write is the pane; the re-assert must win.
      assertNotEquals(presentation(pane), presentation(macPicture))
      assertEquals(presentation(macPicture), surface.defaultBuffer)
    }
  }

  @Test
  fun anOrientationChangeReassertsTheSamePresentationRect() {
    val surface = SyntheticSurfaceTexture()
    surface.viewResized(foldInner, macPicture)
    surface.viewResized(foldInnerLandscape, macPicture)
    assertEquals(presentation(macPicture), surface.defaultBuffer)
    // Even a pane that happens to keep one side equal to the picture is not
    // the presentation rect on the other axis.
    surface.viewResized(MirrorGeometry.Size(2880.0, 2136.0), macPicture)
    assertEquals(presentation(macPicture), surface.defaultBuffer)
  }

  @Test
  fun aResolutionAdaptationMovesThePresentationRect() {
    val fourK = MirrorGeometry.Size(3840.0, 2160.0)
    val hd = MirrorGeometry.Size(1920.0, 1080.0)
    val surface = SyntheticSurfaceTexture()
    surface.viewResized(foldInner, fourK)
    assertEquals(presentation(fourK), surface.defaultBuffer)
    surface.presentationChanged(hd)
    assertEquals(presentation(hd), surface.defaultBuffer)
  }

  @Test
  fun aRepeatedPresentationDoesNotWriteTheSurfaceAgain() {
    val mirror = MirrorPresentationBuffer()
    assertEquals(
      MirrorPresentationBuffer.Size(2880, 1800),
      mirror.next(macPicture, viewResized = false),
    )
    assertNull(mirror.next(macPicture, viewResized = false))
    // A view resize writes the same size again: the framework just reset it.
    assertEquals(
      MirrorPresentationBuffer.Size(2880, 1800),
      mirror.next(macPicture, viewResized = true),
    )
  }

  @Test
  fun noPictureLeavesTheViewSizeAlone() {
    val surface = SyntheticSurfaceTexture()
    surface.viewResized(foldCover, null)
    assertEquals(
      MirrorPresentationBuffer.Size(foldCover.width.roundToInt(), foldCover.height.roundToInt()),
      surface.defaultBuffer,
    )
    surface.viewResized(foldCover, MirrorGeometry.Size.ZERO)
    assertEquals(
      MirrorPresentationBuffer.Size(foldCover.width.roundToInt(), foldCover.height.roundToInt()),
      surface.defaultBuffer,
    )
  }

  /**
   * With the surface held at the presentation rect, Fill covers the pane,
   * keeps the picture's aspect and maps the drawn picture back to the same
   * fractions the touch model sends - the three properties the buffer exists
   * for.
   */
  @Test
  fun fillCoversKeepsAspectAndAlignsInputAcrossFoldStates() {
    for (pane in listOf(foldCover, foldInner, foldInnerLandscape)) {
      val fitted = MirrorGeometry.fittedSize(pane, macPicture)
      val cover = MirrorGeometry.coverZoom(pane, macPicture)
      val drawn = MirrorGeometry.Size(fitted.width * cover, fitted.height * cover)
      assertTrue("$pane: Fill leaves a horizontal bar", drawn.width >= pane.width - 1e-9)
      assertTrue("$pane: Fill leaves a vertical bar", drawn.height >= pane.height - 1e-9)
      assertEquals(
        macPicture.width / macPicture.height,
        drawn.width / drawn.height,
        1e-12,
      )
      val left = pane.width / 2 - drawn.width / 2
      val top = pane.height / 2 - drawn.height / 2
      val origin = MirrorGeometry.frameFraction(
        MirrorGeometry.Point(left, top), pane, macPicture, cover, MirrorGeometry.Point.ZERO,
      )!!
      assertEquals(0.0, origin.x, 1e-9)
      assertEquals(0.0, origin.y, 1e-9)
      val far = MirrorGeometry.frameFraction(
        MirrorGeometry.Point(left + drawn.width, top + drawn.height),
        pane, macPicture, cover, MirrorGeometry.Point.ZERO,
      )!!
      assertEquals(1.0, far.x, 1e-9)
      assertEquals(1.0, far.y, 1e-9)
      val middle = MirrorGeometry.frameFraction(
        MirrorGeometry.Point(pane.width / 2, pane.height / 2),
        pane, macPicture, cover, MirrorGeometry.Point.ZERO,
      )!!
      assertEquals(0.5, middle.x, 1e-12)
      assertEquals(0.5, middle.y, 1e-12)
    }
  }
}
