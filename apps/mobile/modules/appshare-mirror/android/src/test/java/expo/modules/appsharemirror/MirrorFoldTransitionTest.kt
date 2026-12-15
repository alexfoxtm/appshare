package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import kotlin.math.abs

/**
 * Galaxy Fold cover<->inner transitions in the middle of a mirror session.
 *
 * The view stays attached through the configuration change: the pane changes,
 * an active stroke is cancelled with its rollback rebased, the base and the
 * session are kept, and the drawing is re-derived through the existing
 * [MirrorFocalZoom.withViewSize] helper instead of jumping to zoom 1 or
 * keeping a stale pan.
 *
 * The view itself is an ExpoView and cannot be instantiated on a plain JVM,
 * so this fixture is split the way [MirrorBaseScaleTest] is: the pure helper
 * is driven through a mutable viewport, and the exact view wiring is audited
 * in its source.
 */
class MirrorFoldTransitionTest {
  // The rail spec §7's Fold sizes in layout units, and a 16:10 Mac display.
  private val cover = MirrorGeometry.Size(360.0, 840.0)
  private val inner = MirrorGeometry.Size(712.0, 844.0)
  private val picture = MirrorGeometry.Size(1440.0, 900.0)
  private val keyboard = MirrorGeometry.Size(712.0, 844.0 - 300.0)

  /**
   * One mounted mirror view whose pane changes under it. `zoom` is relative
   * to fit (1 = the whole picture), `pan` is view units from centred, and
   * [rollback] is an active stroke's start snapshot.
   */
  private class Viewport(
    var pane: MirrorGeometry.Size,
    val picture: MirrorGeometry.Size,
    val base: MirrorBaseScale,
  ) {
    var zoom = MirrorGeometry.MIN_ZOOM
    var pan = MirrorGeometry.Point.ZERO
    var rollback: MirrorFocalZoom.State? = null
    var gesture = "idle"

    fun cover(): Double = MirrorGeometry.coverZoom(pane, picture)
    fun floor(): Double = if (base == MirrorBaseScale.FILL) cover() else MirrorGeometry.MIN_ZOOM
    fun ceiling(): Double = MirrorGeometry.maxZoom(cover())
    fun limits(zoom: Double): MirrorGeometry.Point =
      MirrorGeometry.panLimits(pane, MirrorGeometry.fittedSize(pane, picture), zoom)

    fun beginStroke() {
      rollback = MirrorFocalZoom.State(zoom, MirrorFocalZoom.Point(pan.x, pan.y))
      gesture = "pinching"
    }

    /** The live stroke moves the drawing; only the rollback survives a fold. */
    fun drag(zoom: Double, pan: MirrorGeometry.Point) {
      this.zoom = zoom
      this.pan = pan
    }

    /**
     * One layout pass with a new pane, the way the view runs it: an active
     * stroke is cancelled (its rollback is rebased first), then the drawing
     * is rebased through the same helper.
     */
    fun layout(next: MirrorGeometry.Size) {
      pane = next
      rollback?.let { saved ->
        val rebased = rebase(saved)
        zoom = rebased.gestureZoom
        pan = MirrorGeometry.Point(rebased.offset.x, rebased.offset.y)
        rollback = null
      }
      val drawing = rebase(MirrorFocalZoom.State(zoom, MirrorFocalZoom.Point(pan.x, pan.y)))
      zoom = drawing.gestureZoom
      pan = MirrorGeometry.Point(drawing.offset.x, drawing.offset.y)
      gesture = "idle"
    }

    /** The production helper, with the context of the current pane. */
    fun rebase(state: MirrorFocalZoom.State): MirrorFocalZoom.State {
      val context = MirrorFocalZoom.Context(
        view = MirrorFocalZoom.Size(pane.width, pane.height),
        content = MirrorFocalZoom.Size(picture.width, picture.height),
        baseScale = MirrorGeometry.fitScale(pane, picture),
        maxScale = ceiling(),
        minScale = floor(),
      )
      return MirrorFocalZoom.withViewSize(state, context, context.view)
    }
  }

  private fun fill(initial: MirrorGeometry.Size = cover): Viewport =
    Viewport(initial, picture, MirrorBaseScale.FILL).apply {
      pan = MirrorGeometry.Point.ZERO
      zoom = cover()
    }

  // MARK: - The drawing survives the switch

  @Test
  fun fitStaysFitThroughCoverInnerCover() {
    val viewport = Viewport(cover, picture, MirrorBaseScale.FIT)
    for (next in listOf(inner, cover, inner)) {
      viewport.layout(next)
      assertEquals(MirrorGeometry.MIN_ZOOM, viewport.zoom, 0.0)
      assertEquals(0.0, viewport.pan.x, 0.0)
      assertEquals(0.0, viewport.pan.y, 0.0)
    }
  }

  @Test
  fun aPannedZoomKeepsItsLogicalZoomAcrossTheSwitch() {
    val viewport = fill()
    viewport.zoom = 6.0
    viewport.pan = MirrorGeometry.Point(viewport.limits(6.0).x / 2, 0.0)
    val kept = viewport.zoom
    for (next in listOf(inner, cover, inner)) {
      viewport.layout(next)
      // Never a jump to 1: the same logical zoom, re-clamped to the new range.
      assertEquals(kept, viewport.zoom, 0.0)
      assertNotEquals(MirrorGeometry.MIN_ZOOM, viewport.zoom)
      val limit = viewport.limits(viewport.zoom)
      assertTrue(abs(viewport.pan.x) <= limit.x + 1e-9)
      assertTrue(abs(viewport.pan.y) <= limit.y + 1e-9)
      assertTrue(viewport.zoom >= viewport.floor() - 1e-9)
    }
  }

  @Test
  fun theCeilingFollowsTheWiderViewInsteadOfOverflowing() {
    val viewport = fill()
    viewport.zoom = viewport.ceiling()
    assertTrue(viewport.zoom > viewport.ceilingOf(inner))
    viewport.layout(inner)
    // The Fold opened wider: the cover drops, and the kept zoom follows it.
    assertEquals(viewport.ceiling(), viewport.zoom, 1e-9)
    viewport.layout(cover)
    // Back on the cover the old zoom is not resurrected, but it is not lost to 1.
    assertTrue(viewport.zoom > MirrorGeometry.MIN_ZOOM)
  }

  private fun Viewport.ceilingOf(size: MirrorGeometry.Size): Double =
    MirrorGeometry.maxZoom(MirrorGeometry.coverZoom(size, picture))

  @Test
  fun aFillDrawingNeverDropsUnderTheNewCover() {
    val viewport = fill(inner)
    viewport.zoom = viewport.cover() * 1.01
    viewport.layout(cover)
    // The cover's cover is higher than the inner drawing: the base floors it.
    assertEquals(viewport.cover(), viewport.zoom, 1e-9)
  }

  @Test
  fun thePanIsReclampedToTheSmallerView() {
    val viewport = fill(inner)
    viewport.zoom = 6.0
    viewport.pan = MirrorGeometry.Point(viewport.limits(6.0).x, 0.0)
    val stale = viewport.pan.x
    viewport.layout(cover)
    val limit = viewport.limits(viewport.zoom)
    assertTrue("the inner pan $stale exceeds the cover's ${limit.x}", stale > limit.x)
    assertEquals(limit.x, viewport.pan.x, 1e-9)
  }

  @Test
  fun anActiveStrokeIsCancelledOntoItsRebasedRollback() {
    val viewport = fill(inner)
    viewport.zoom = 6.0
    viewport.pan = MirrorGeometry.Point(viewport.limits(6.0).x, 0.0)
    viewport.beginStroke()
    val rollback = viewport.rollback!!
    // The fingers keep moving after the stroke started.
    viewport.drag(8.0, MirrorGeometry.Point(viewport.limits(8.0).x, 0.0))
    viewport.layout(cover)
    // The live sample is gone, the rollback survives with its logical zoom ...
    assertEquals(rollback.gestureZoom, viewport.zoom, 0.0)
    assertNotEquals(MirrorGeometry.MIN_ZOOM, viewport.zoom)
    // ... held inside the new pane, never the old pane's stale offset.
    val limit = viewport.limits(viewport.zoom)
    assertEquals(limit.x, viewport.pan.x, 1e-9)
    assertTrue(abs(viewport.pan.x) <= limit.x + 1e-9)
    assertEquals("idle", viewport.gesture)
    assertNull(viewport.rollback)
  }

  @Test
  fun theKeyboardShrinkRebasesLikeAFold() {
    val viewport = fill(inner)
    viewport.zoom = 6.0
    viewport.layout(keyboard)
    // The IME takes the bottom: the drawing keeps its zoom over the shorter pane.
    assertEquals(6.0, viewport.zoom, 0.0)
    viewport.pan = MirrorGeometry.Point(0.0, viewport.limits(6.0).y)
    val stale = viewport.pan.y
    // The keyboard leaves: the pane grows back and the loose IME pan is held to
    // the tighter limit, never resurrected at its IME value.
    viewport.layout(inner)
    val limit = viewport.limits(6.0)
    assertTrue("the IME pan $stale is inside the taller pane's ${limit.y}", stale > limit.y)
    assertEquals(limit.y, viewport.pan.y, 1e-9)
    assertEquals(6.0, viewport.zoom, 0.0)
  }

  @Test
  fun everyStepOfAFoldSequenceStaysInsideTheDrawing() {
    val viewport = fill()
    val steps = listOf(inner, keyboard, inner, cover, cover, inner)
    for (zoom in listOf(1.0, viewport.cover(), 5.0, viewport.ceiling())) {
      viewport.zoom = zoom
      viewport.pan = MirrorGeometry.Point(viewport.limits(zoom).x, viewport.limits(zoom).y)
      for (step in steps) {
        viewport.layout(step)
        val limit = viewport.limits(viewport.zoom)
        assertTrue("zoom ${viewport.zoom} under the floor", viewport.zoom >= viewport.floor() - 1e-9)
        assertTrue("zoom ${viewport.zoom} over the ceiling", viewport.zoom <= viewport.ceiling() + 1e-9)
        assertTrue("pan x ${viewport.pan.x} over ${limit.x}", abs(viewport.pan.x) <= limit.x + 1e-9)
        assertTrue("pan y ${viewport.pan.y} over ${limit.y}", abs(viewport.pan.y) <= limit.y + 1e-9)
      }
    }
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
  fun theViewReadsDensityLiveAcrossADisplaySwitch() {
    val view = source(androidView)
    assertTrue(
      "a Fold cover<->inner switch changes the display density while the view " +
        "stays attached; a density cached at construction converts the new pane, " +
        "touches and transform with the old display's density",
      view.contains("private val density: Float get() = resources.displayMetrics.density"),
    )
    assertFalse(
      "density must not be captured once into a field",
      Regex("""private val density\s*=\s*resources\.displayMetrics\.density""")
        .containsMatchIn(view),
    )
  }

  @Test
  fun aPaneChangeCancelsTheStrokeBeforeRebasing() {
    val size = body(source(androidView), "override fun onSizeChanged(")
    val cancel = size.indexOf("cancelStroke()")
    val rebase = size.indexOf("updatePane(")
    assertTrue(
      "onSizeChanged must cancel an active stroke, or its frozen pane/picture/" +
        "ceiling outlive the drawing",
      cancel >= 0,
    )
    assertTrue(
      "the stroke is cancelled before updatePane rebases, so the rollback goes " +
        "through the new pane exactly once",
      rebase > cancel,
    )
  }

  @Test
  fun aPaneChangeRebasesTheDrawingAndTheRollback() {
    val view = source(androidView)
    assertTrue(
      "updatePane must finish through the one rebase helper",
      body(view, "private fun updatePane(").contains("updateViewportGeometry("),
    )
    val helper = body(view, "private fun updateViewportGeometry(")
    assertTrue(helper.contains("resolveGeometry("))
    assertTrue(
      "an active stroke's rollback must be rebased too, or a cancel after a fold " +
        "restores the old pane's pan",
      helper.contains("strokeZoom") && helper.contains("strokePan"),
    )
    for (member in listOf(
      "override fun onSizeChanged(",
      "private fun updatePane(",
      "private fun updateViewportGeometry(",
      "private fun resolveGeometry(",
    )) {
      assertFalse(
        "a size change must never move the base ($member)",
        body(view, member).contains("base = MirrorBaseScale"),
      )
    }
  }

  @Test
  fun aPaneChangeKeepsTheSessionAndItsSelectedDisplay() {
    val size = body(source(androidView), "override fun onSizeChanged(")
    assertTrue(
      "a fold keeps the session: the new pane is published on the same share",
      size.contains("session.paneDidChange("),
    )
    for (forbidden in listOf(
      "shareScreen(", "stopSharing(", "disconnect(", "clearPicture(", "setFirstPicture(",
    )) {
      assertFalse(
        "a fold must not $forbidden: the session and its selected display stay",
        size.contains(forbidden),
      )
    }
  }
}
