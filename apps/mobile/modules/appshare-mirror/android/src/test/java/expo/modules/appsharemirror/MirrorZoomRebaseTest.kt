package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import kotlin.math.abs

/**
 * The mid-zoom rebase's pure side: a size change keeps the logical zoom,
 * re-derives the base on the new size and holds the pan to the new limits.
 *
 * The view resolves the §5.5 ordering (fit-first, cover retarget, Fill
 * floor) to a candidate and finishes through [MirrorZoomRebase]; the last
 * test audits that wiring as a source contract, the way MirrorBaseScaleTest
 * does.
 */
class MirrorZoomRebaseTest {
  /** Tall phone pane; wide picture: cover 3.2, ceiling 16. */
  private val pane = MirrorGeometry.Size(400.0, 800.0)
  private val picture = MirrorGeometry.Size(1440.0, 900.0)
  private val cover = MirrorGeometry.coverZoom(pane, picture)
  private val ceiling = MirrorGeometry.maxZoom(cover)

  private fun rebase(
    zoom: Double,
    pan: MirrorGeometry.Point = MirrorGeometry.Point.ZERO,
    pane: MirrorGeometry.Size = this.pane,
    picture: MirrorGeometry.Size = this.picture,
    floor: Double = MirrorGeometry.MIN_ZOOM,
    ceiling: Double = this.ceiling,
  ) = MirrorZoomRebase.rebase(zoom, pan, pane, picture, floor, ceiling)

  private fun limits(pane: MirrorGeometry.Size, zoom: Double): MirrorGeometry.Point =
    MirrorGeometry.panLimits(pane, MirrorGeometry.fittedSize(pane, picture), zoom)

  @Test
  fun fitStaysFitAcrossAFold() {
    // Unfold: the pane doubles in width at the same picture.
    val unfolded = MirrorGeometry.Size(800.0, 800.0)
    val out = rebase(MirrorGeometry.MIN_ZOOM, MirrorGeometry.Point.ZERO, unfolded)
    assertEquals(MirrorGeometry.MIN_ZOOM, out.zoom, 0.0)
    assertEquals(0.0, out.pan.x, 0.0)
    assertEquals(0.0, out.pan.y, 0.0)
  }

  @Test
  fun aZoomSurvivesUnfoldingWithoutAJump() {
    val unfolded = MirrorGeometry.Size(800.0, 800.0)
    val pan = MirrorGeometry.Point(40.0, 60.0)
    val out = rebase(2.0, pan, unfolded)
    assertEquals(2.0, out.zoom, 1e-12)
    val limit = limits(unfolded, 2.0)
    assertTrue(abs(out.pan.x) <= limit.x + 1e-9)
    assertTrue(abs(out.pan.y) <= limit.y + 1e-9)
  }

  @Test
  fun rotationKeepsTheZoomAndClampsThePan() {
    val rotated = MirrorGeometry.Size(800.0, 400.0)
    val out = rebase(2.5, MirrorGeometry.Point(500.0, 100.0), rotated)
    assertEquals(2.5, out.zoom, 1e-12)
    val limit = limits(rotated, 2.5)
    assertEquals(400.0, limit.x, 1e-9)
    assertEquals(limit.x, abs(out.pan.x), 1e-9)
    assertEquals(100.0, out.pan.y, 1e-9)
  }

  @Test
  fun aFillBaseNeverDropsUnderTheNewCover() {
    // Fold narrower: the new cover grows past the old zoom.
    val folded = MirrorGeometry.Size(300.0, 800.0)
    val newCover = MirrorGeometry.coverZoom(folded, picture)
    assertTrue("the fold must raise the cover", newCover > 2.0)
    val out = rebase(2.0, MirrorGeometry.Point.ZERO, folded, floor = newCover, ceiling = MirrorGeometry.maxZoom(newCover))
    assertEquals(newCover, out.zoom, 0.0)
  }

  @Test
  fun theCeilingFollowsTheNewCover() {
    // Unfold to the picture's own shape: the cover collapses to 1.
    val matched = MirrorGeometry.Size(1440.0, 900.0)
    val newCover = MirrorGeometry.coverZoom(matched, picture)
    assertEquals(1.0, newCover, 0.0)
    val out = rebase(
      12.0, MirrorGeometry.Point.ZERO, matched,
      floor = MirrorGeometry.MIN_ZOOM,
      ceiling = MirrorGeometry.maxZoom(newCover),
    )
    assertEquals(MirrorGeometry.maxZoom(newCover), out.zoom, 1e-12)
  }

  @Test
  fun degenerateZoomsSanitiseToTheFloor() {
    for (bad in listOf(Double.NaN, 0.0, -2.0, Double.NEGATIVE_INFINITY, Double.POSITIVE_INFINITY)) {
      val fit = rebase(bad, MirrorGeometry.Point(10.0, 10.0))
      assertEquals("zoom $bad must read the Fit floor", MirrorGeometry.MIN_ZOOM, fit.zoom, 0.0)
      assertEquals(0.0, fit.pan.x, 0.0)
      assertEquals(0.0, fit.pan.y, 0.0)
      val fill = rebase(bad, MirrorGeometry.Point(10.0, 10.0), floor = cover, ceiling = ceiling)
      assertEquals("zoom $bad must read the Fill floor", cover, fill.zoom, 0.0)
    }
  }

  @Test
  fun aDegenerateFloorReadsAsFit() {
    for (badFloor in listOf(Double.NaN, 0.0, -1.0, Double.NEGATIVE_INFINITY)) {
      val out = rebase(2.0, MirrorGeometry.Point.ZERO, floor = badFloor, ceiling = ceiling)
      assertEquals(2.0, out.zoom, 1e-12)
    }
  }

  @Test
  fun aNonFinitePanCentreInsteadOfGoingStale() {
    val out = rebase(
      2.0,
      MirrorGeometry.Point(Double.NaN, Double.POSITIVE_INFINITY),
    )
    assertEquals(2.0, out.zoom, 1e-12)
    assertEquals(0.0, out.pan.x, 0.0)
    assertEquals(0.0, out.pan.y, 0.0)
  }

  @Test
  fun theZoomNeverLeavesItsRange() {
    val panes = listOf(
      MirrorGeometry.Size(400.0, 800.0),
      MirrorGeometry.Size(800.0, 800.0),
      MirrorGeometry.Size(800.0, 400.0),
      MirrorGeometry.Size(300.0, 800.0),
      MirrorGeometry.Size(1440.0, 900.0),
    )
    for (pane in panes) {
      val newCover = MirrorGeometry.coverZoom(pane, picture)
      val newCeiling = MirrorGeometry.maxZoom(newCover)
      for (floor in listOf(MirrorGeometry.MIN_ZOOM, newCover)) {
        for (zoom in listOf(1.0, 1.5, newCover, 4.0, newCeiling, newCeiling * 2)) {
          val out = rebase(zoom, MirrorGeometry.Point(30.0, -40.0), pane, floor = floor, ceiling = newCeiling)
          assertTrue("zoom $zoom on $pane fell to ${out.zoom}", out.zoom >= floor - 1e-12)
          assertTrue("zoom $zoom on $pane escaped to ${out.zoom}", out.zoom <= newCeiling + 1e-12)
          val limit = limits(pane, out.zoom)
          assertTrue(abs(out.pan.x) <= limit.x + 1e-9)
          assertTrue(abs(out.pan.y) <= limit.y + 1e-9)
        }
      }
    }
  }

  @Test
  fun theRebaseMatchesTheFocalModelWithTheNewBase() {
    // The rebase IS the focal model's withViewSize with the re-derived base:
    // same inputs, same state, bit for bit.
    val newPane = MirrorGeometry.Size(800.0, 400.0)
    val kept = 2.5
    val pan = MirrorGeometry.Point(120.0, -60.0)
    val out = rebase(kept, pan, newPane)
    val baseScale = MirrorGeometry.fitScale(newPane, picture)
    val ctx = MirrorFocalZoom.Context(
      view = MirrorFocalZoom.Size(newPane.width, newPane.height),
      content = MirrorFocalZoom.Size(picture.width, picture.height),
      baseScale = baseScale,
      maxScale = ceiling,
      minScale = MirrorGeometry.MIN_ZOOM,
    )
    val state = MirrorFocalZoom.State(kept, MirrorFocalZoom.Point(pan.x, pan.y))
    val expected = MirrorFocalZoom.withViewSize(state, ctx, ctx.view)
    assertEquals(expected.gestureZoom, out.zoom, 0.0)
    assertEquals(expected.offset.x, out.pan.x, 0.0)
    assertEquals(expected.offset.y, out.pan.y, 0.0)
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
  fun theViewRebasesThroughTheFocalModel() {
    val view = source(androidView)
    val resolve = body(view, "private fun resolveGeometry(")
    assertTrue(
      "a resize must re-derive the base through the focal rebase, or a fold " +
        "leaves a stale base and a jump",
      resolve.contains("MirrorZoomRebase.rebase("),
    )
    assertTrue(
      "a resize must keep flooring a Fill drawing at the new cover",
      resolve.contains("MirrorBaseScale.FILL"),
    )
  }

  @Test
  fun aSizeChangeCancelsALiveStrokeFirst() {
    val view = source(androidView)
    assertTrue(
      "a fold or rotation with fingers down must reach the metrics update",
      body(view, "override fun onSizeChanged(").contains("updateDisplayMetrics("),
    )
    assertTrue(
      "a fold or rotation with fingers down must cancel the stroke before " +
        "the rebase, or the frozen base goes stale mid-gesture",
      body(view, "private fun updateDisplayMetrics(").contains("cancelStroke()"),
    )
  }
}
