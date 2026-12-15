package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Fit/Fill as a frozen base scale on Android (no UIScrollView).
 *
 * The iOS scroll-view port made the base explicit (27ccf68f): the zooming
 * view's size is the base (Fit = 1, Fill = cover) and the gesture factor can
 * never toggle the mode; the base-mode fix (c8ac0dfd) floors every pinch,
 * command and resize at the base and settles the gesture factor instead of
 * the absolute zoom. Android keeps its own [MirrorPinchStroke] with the
 * per-sample matrix, so the stroke freezes the base instead: Fit floors at 1
 * and Fill at the cover, from the first sample, and the settle retires the
 * absolute cover snap while keeping the low band.
 *
 * The view itself is an ExpoView and cannot be instantiated on a plain JVM,
 * so the view half is covered the way MirrorTransformGenerationTest does it:
 * the real pure stroke and settle below, plus audits of the exact view
 * functions that freeze the base, floor commands and resizes, and report
 * the mode.
 */
class MirrorBaseScaleTest {
  private val pane = MirrorGeometry.Size(400.0, 800.0)
  /** Wide picture: cover 3.2, ceiling 16. */
  private val wide = MirrorGeometry.Size(1440.0, 900.0)
  private val cover = MirrorGeometry.coverZoom(pane, wide)
  private val ceiling = MirrorGeometry.maxZoom(cover)
  private val mid = MirrorGeometry.Point(200.0, 400.0)

  private fun stroke(
    base: MirrorBaseScale,
    startZoom: Double,
    spacing: Double = 100.0,
    at: MirrorGeometry.Point = mid,
    picture: MirrorGeometry.Size = wide,
    pane: MirrorGeometry.Size = this.pane,
  ) = MirrorPinchStroke(
    pane = pane,
    picture = picture,
    ceiling = MirrorGeometry.maxZoom(MirrorGeometry.coverZoom(pane, picture)),
    startZoom = startZoom,
    startPan = MirrorGeometry.Point.ZERO,
    spacing = spacing,
    mid = at,
    base = base,
  )

  // MARK: - A Fill stroke floors at the cover and stays Fill

  @Test
  fun aFillStrokeFloorsAtTheCoverAndNeverReportsFit() {
    val fill = stroke(MirrorBaseScale.FILL, startZoom = cover)
    assertEquals(MirrorBaseScale.FILL, fill.base)
    assertEquals(cover, fill.floor, 0.0)
    // Pull in hard: every sample stays at or above the cover.
    var spacing = 100.0
    repeat(40) {
      spacing *= 0.85
      assertTrue(fill.sample(spacing, mid))
      assertTrue("zoom ${fill.zoom} under the cover", fill.zoom >= cover)
    }
    assertEquals(cover, fill.zoom, 0.0)
    assertTrue(fill.zoom > MirrorGeometry.MIN_ZOOM)
    val limit = MirrorGeometry.panLimits(pane, MirrorGeometry.fittedSize(pane, wide), fill.zoom)
    assertTrue(kotlin.math.abs(fill.pan.x) <= limit.x + 1e-12)
    assertTrue(kotlin.math.abs(fill.pan.y) <= limit.y + 1e-12)
    // Out and back in: the floor holds both ways and the base never toggles.
    repeat(20) {
      spacing *= 1.2
      assertTrue(fill.sample(spacing, mid))
    }
    assertTrue(fill.zoom > cover)
    repeat(60) {
      spacing *= 0.85
      assertTrue(fill.sample(spacing, mid))
    }
    assertEquals(cover, fill.zoom, 0.0)
    assertEquals(MirrorBaseScale.FILL, fill.base)
  }

  @Test
  fun aFillStrokeSanitizesAStaleFitZoomUpToTheCover() {
    // A Fill base with a stale fit zoom (a base change the stroke predates
    // cannot happen through the view, but a direct start still floors): the
    // first sample clamps up to the cover instead of reporting fit.
    val fill = stroke(MirrorBaseScale.FILL, startZoom = MirrorGeometry.MIN_ZOOM)
    assertTrue(fill.sample(100.0, mid))
    assertEquals(cover, fill.zoom, 0.0)
  }

  // MARK: - A Fit stroke crosses the cover and keeps the Fit base

  @Test
  fun aFitStrokeCrossingTheCoverKeepsItsBase() {
    val fit = stroke(MirrorBaseScale.FIT, startZoom = MirrorGeometry.MIN_ZOOM)
    assertEquals(MirrorBaseScale.FIT, fit.base)
    assertEquals(MirrorGeometry.MIN_ZOOM, fit.floor, 0.0)
    // Spread out: the zoom crosses the cover while the base stays Fit.
    var spacing = 100.0
    var crossed = false
    repeat(60) {
      spacing *= 1.1
      assertTrue(fit.sample(spacing, mid))
      if (fit.zoom >= cover) crossed = true
    }
    assertTrue("the sequence must cross the cover", crossed)
    assertTrue(fit.zoom > cover)
    assertEquals(MirrorBaseScale.FIT, fit.base)
    // And back to the landing spacing: Fit is the way back, exactly.
    repeat(60) {
      spacing /= 1.1
      assertTrue(fit.sample(spacing, mid))
    }
    assertEquals(MirrorGeometry.MIN_ZOOM, fit.zoom, 1e-9)
    assertEquals(0.0, fit.pan.x, 1e-9)
    assertEquals(0.0, fit.pan.y, 1e-9)
    assertEquals(MirrorBaseScale.FIT, fit.base)
  }

  // MARK: - The settle keeps the low band only

  @Test
  fun theSettleRestsAtTheBaseInsideTheLowBandAndStaysOtherwise() {
    // The low band is the kept snap: within 2% of the base it rests there.
    assertEquals(1.0, MirrorGeometry.settleStroke(1.0, 1.0), 0.0)
    assertEquals(1.0, MirrorGeometry.settleStroke(1.019, 1.0), 0.0)
    assertEquals(cover, MirrorGeometry.settleStroke(cover * 1.001, cover), 0.0)
    // Above the band it stays, even on the cover: the absolute cover snap
    // is retired from the gesture path, passing through it changes no mode.
    assertEquals(1.5, MirrorGeometry.settleStroke(1.5, 1.0), 0.0)
    assertEquals(cover * 1.01, MirrorGeometry.settleStroke(cover * 1.01, 1.0), 0.0)
    assertEquals(cover * 1.5, MirrorGeometry.settleStroke(cover * 1.5, cover), 0.0)
    // Settles never move against the fingers and never leave the range: above
    // the base the drawing only shrinks to it, below the base it floors up.
    for (zoom in listOf(1.0, 1.019, 1.5, cover, cover * 1.01, cover * 1.5, ceiling)) {
      for (base in listOf(1.0, cover)) {
        val settled = MirrorGeometry.settleStroke(zoom, base)
        if (zoom >= base) assertTrue("settle grew $zoom -> $settled", settled <= zoom + 1e-12)
        else assertEquals("settle must floor $zoom to $base", base, settled, 0.0)
        assertTrue(settled >= base - 1e-12 && settled <= ceiling + 1e-12)
      }
    }
    // Degenerate inputs read as the base, never as fit-plus-cover together.
    assertEquals(cover, MirrorGeometry.settleStroke(Double.NaN, cover), 0.0)
    assertEquals(
      MirrorGeometry.MIN_ZOOM,
      MirrorGeometry.settleStroke(0.5, Double.NaN),
      0.0,
    )
  }

  // MARK: - Matching shapes collapse Fill onto Fit

  @Test
  fun matchingShapesCollapseTheFillFloorOntoFit() {
    // Same shape as the pane: the cover is 1, so a Fill stroke floors where
    // a Fit one does. No mode can report fit and cover together from this.
    val same = MirrorGeometry.Size(400.0, 800.0)
    val fill = stroke(MirrorBaseScale.FILL, startZoom = 1.0, picture = same, pane = pane)
    assertEquals(1.0, MirrorGeometry.coverZoom(pane, same), 0.0)
    assertEquals(1.0, fill.floor, 0.0)
    assertTrue(fill.sample(40.0, mid))
    assertEquals(MirrorGeometry.MIN_ZOOM, fill.zoom, 0.0)
  }

  // MARK: - The switch moves the base; the next stroke picks it up

  @Test
  fun consecutiveStrokesFreezeWhateverBaseTheSwitchLeft() {
    // A pinch from Fit ends; the switch moves to Fill; the next stroke
    // starts at the cover and floors there. Strokes never share a base.
    val first = stroke(MirrorBaseScale.FIT, startZoom = MirrorGeometry.MIN_ZOOM)
    assertTrue(first.sample(200.0, mid))
    assertTrue(first.zoom > 1.0)
    val second = stroke(MirrorBaseScale.FILL, startZoom = cover)
    assertTrue(second.sample(50.0, mid))
    assertEquals(cover, second.zoom, 0.0)
    assertEquals(MirrorBaseScale.FIT, first.base)
    assertEquals(MirrorBaseScale.FILL, second.base)
  }

  // MARK: - The view's contract

  private val androidView =
    "android/src/main/java/expo/modules/appsharemirror/AppShareMirrorView.kt"

  private fun moduleRoot(): File {
    System.getProperty("mirror.module.root")?.let { return File(it).absoluteFile }
    System.getenv("MIRROR_MODULE_ROOT")?.let { return File(it).absoluteFile }
    var dir: File? = File(System.getProperty("user.dir")).absoluteFile
    while (dir != null) {
      if (File(dir, androidView).isFile) return dir
      if (File(dir, "apps/mobile/modules/appshare-mirror/$androidView").isFile) {
        return File(dir, "apps/mobile/modules/appshare-mirror")
      }
      // Gradle runs the module's unit tests with its android/ directory as cwd.
      if (File(dir, "src/main/java/expo/modules/appsharemirror/AppShareMirrorView.kt").isFile) {
        return dir.parentFile
      }
      dir = dir.parentFile
    }
    throw AssertionError("appshare-mirror module not found from ${System.getProperty("user.dir")}")
  }

  private fun source(relative: String): String = File(moduleRoot(), relative).readText()

  /** The body of the first declaration containing [signature], brace-matched. */
  private fun body(source: String, signature: String): String {
    val start = source.indexOf(signature)
    assertTrue("missing declaration: $signature", start >= 0)
    val open = source.indexOf('{', start)
    assertTrue("missing body: $signature", open >= 0)
    var depth = 0
    for (index in open until source.length) {
      when (source[index]) {
        '{' -> depth += 1
        '}' -> {
          depth -= 1
          if (depth == 0) return source.substring(open + 1, index)
        }
      }
    }
    throw AssertionError("unbalanced body: $signature")
  }

  @Test
  fun theViewFreezesItsBaseIntoEveryStroke() {
    val start = body(source(androidView), "private fun startPinch()")
    assertTrue(
      "startPinch must freeze the view's base into the stroke, or a Fill " +
        "pinch would floor at fit",
      start.contains("base = base"),
    )
  }

  @Test
  fun theViewSettlesTheGestureFactorAgainstTheBase() {
    val end = body(source(androidView), "private fun endStroke()")
    assertTrue(
      "endStroke must settle against the frozen base, or a Fill pinch " +
        "could come back reporting fit",
      end.contains("settleStroke("),
    )
    assertFalse(
      "the absolute cover snap is retired from the gesture path: ending " +
        "on the cover must not retarget the zoom",
      end.contains("settleZoom("),
    )
  }

  @Test
  fun theViewFloorsCommandsAndResizesAtTheBase() {
    val set = body(source(androidView), "fun setZoom(")
    assertTrue(
      "setZoom must floor at the base, or a command from Fill would go " +
        "under the cover",
      set.contains("baseFloor"),
    )
    val resolve = body(source(androidView), "private fun resolveGeometry(")
    assertTrue(
      "a resize must re-derive a Fill drawing at the new cover, or a fold " +
        "would leave it under it",
      resolve.contains("MirrorBaseScale.FILL"),
    )
  }

  @Test
  fun theViewMovesTheBaseOnlyThroughTheSwitchAndNewShares() {
    val view = source(androidView)
    assertTrue(body(view, "fun fit()").contains("MirrorBaseScale.FIT"))
    assertTrue(body(view, "fun fill()").contains("MirrorBaseScale.FILL"))
    assertTrue(
      body(view, "private fun setFirstPicture(").contains("MirrorBaseScale.FILL"),
    )
  }

  @Test
  fun theViewReportsTheModeNotAnEqualityOfNumbers() {
    val viewport = body(source(androidView), "fun currentViewport()")
    assertTrue(
      "isCover must read the base: a Fit pinch past the cover still reads Fit",
      viewport.contains("\"isCover\" to (base == MirrorBaseScale.FILL)"),
    )
  }

  // MARK: - A resolution adaptation is not a geometry change

  @Test
  fun aProportionalResolutionAdaptationKeepsTheLiveStroke() {
    // Galaxy adapts the stream resolution mid-pinch: 4K -> 1080p. Only the
    // pixel count changes - the fitted size, the cover, the base scale and
    // every pan limit are shape-only - so the stroke frozen on the old
    // picture computes exactly the drawing a stroke started on the new one
    // would. Cancelling it would snap zoom/pan back to the stroke start.
    val fourK = MirrorGeometry.Size(3840.0, 2160.0)
    val hd = MirrorGeometry.Size(1920.0, 1080.0)
    assertEquals(MirrorGeometry.fittedSize(pane, fourK), MirrorGeometry.fittedSize(pane, hd))
    assertEquals(MirrorGeometry.coverZoom(pane, fourK), MirrorGeometry.coverZoom(pane, hd), 0.0)
    val fourKCover = MirrorGeometry.coverZoom(pane, fourK)
    val carried = stroke(MirrorBaseScale.FILL, startZoom = fourKCover, picture = fourK)
    val successor = stroke(MirrorBaseScale.FILL, startZoom = fourKCover, picture = hd)
    assertEquals(successor.floor, carried.floor, 0.0)
    var spacing = 100.0
    repeat(8) { index ->
      spacing *= 1.07
      val at = MirrorGeometry.Point(mid.x + index * 9.0, mid.y + index * 4.0)
      assertTrue(carried.sample(spacing, at))
      assertTrue(successor.sample(spacing, at))
      assertEquals(successor.zoom, carried.zoom, 1e-12)
      assertEquals(successor.pan.x, carried.pan.x, 1e-12)
      assertEquals(successor.pan.y, carried.pan.y, 1e-12)
    }
    // The view half: a same-shape resize may not retire the stroke.
    val resize = body(source(androidView), "fun applyPictureSizeChanged(")
    val cancel = resize.indexOf("cancelStroke()")
    assertTrue("applyPictureSizeChanged must still retire a stale stroke", cancel >= 0)
    val shape = resize.indexOf("sameShape")
    assertTrue(
      "applyPictureSizeChanged retires the live stroke on a proportional 4K -> 1080p " +
        "adaptation. The stroke's frozen picture still describes the drawing (§5.5 is " +
        "shape-only) and cancelStroke() snaps zoom and pan back to the stroke start. " +
        "Guard the cancel with the picture's shape.",
      shape in 0 until cancel,
    )
  }

  @Test
  fun aRealShapeOrOwnerChangeStillRetiresTheLiveStroke() {
    // A shape change is real geometry: the fitted size moves, so the frozen
    // stroke's picture and limits are stale and it must go.
    val fourK = MirrorGeometry.Size(3840.0, 2160.0)
    val taller = MirrorGeometry.Size(1920.0, 1200.0)
    assertNotEquals(
      MirrorGeometry.fittedSize(pane, fourK),
      MirrorGeometry.fittedSize(pane, taller),
    )
    val view = source(androidView)
    assertTrue(
      "a shape-changing resize must still cancel the stroke",
      body(view, "fun applyPictureSizeChanged(").contains("cancelStroke()"),
    )
    // Ownership, density, rotation and viewport changes keep their
    // cancellation, and a cancel still releases the pointer.
    assertTrue(body(view, "private fun markPictureHidden()").contains("cancelStroke()"))
    assertTrue(body(view, "private fun refreshDensity()").contains("cancelStroke()"))
    assertTrue(body(view, "private fun updateDisplayMetrics(").contains("cancelStroke()"))
    val cancel = body(view, "private fun cancelStroke()")
    assertTrue(
      "cancelStroke must balance the pointer it interrupted",
      cancel.contains("releasePointer(") || cancel.contains("cancelControlStroke()"),
    )
  }
}
