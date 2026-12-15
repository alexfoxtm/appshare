package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import kotlin.math.abs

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
    // A pinch from Fit ends above the cover; its base never moved.
    val first = stroke(MirrorBaseScale.FIT, startZoom = MirrorGeometry.MIN_ZOOM)
    var spread = 100.0
    repeat(20) {
      spread *= 1.15
      assertTrue(first.sample(spread, mid))
    }
    assertTrue("fit stroke must leave fit, got ${first.zoom}", first.zoom > cover)
    assertEquals(MirrorBaseScale.FIT, first.base)
    val settled = MirrorGeometry.settleStroke(first.zoom, first.floor)
    assertTrue("settled fit stroke must stay above the cover, got $settled", settled > cover)

    // The real switch: fill() resolves to the cover with the pan anchored at
    // the pane centre — the same pinchStep the view's fill() uses, not a
    // hand-picked zoom — and moves the base to Fill.
    val at = MirrorGeometry.Point(pane.width / 2, pane.height / 2)
    val anchored = MirrorGeometry.pinchStep(
      zoom = settled, pan = first.pan, pane = pane, fitted = MirrorGeometry.fittedSize(pane, wide),
      maxZoom = ceiling, from = at, to = at, factor = cover / settled,
    )
    assertEquals("fill() must land on the cover", cover, anchored.zoom, 1e-9)

    // The next stroke freezes whatever the switch left: the same fingers from
    // the same start zoom floor differently.
    val fromFit = stroke(MirrorBaseScale.FIT, startZoom = cover)
    val fromFill = stroke(MirrorBaseScale.FILL, startZoom = anchored.zoom)
    assertEquals(MirrorGeometry.MIN_ZOOM, fromFit.floor, 0.0)
    assertEquals(cover, fromFill.floor, 0.0)
    var pull = 100.0
    repeat(40) {
      pull *= 0.9
      assertTrue(fromFit.sample(pull, mid))
      assertTrue(fromFill.sample(pull, mid))
    }
    // Identical samples: the FIT-based stroke pulls under the cover toward
    // fit, while the FILL-based one never leaves the cover.
    assertTrue("fit stroke must leave the cover, got ${fromFit.zoom}", fromFit.zoom < cover)
    assertEquals(cover, fromFill.zoom, 0.0)
    assertEquals(MirrorBaseScale.FIT, fromFit.base)
    assertEquals(MirrorBaseScale.FILL, fromFill.base)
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
    val view = source(androidView)
    val set = body(view, "fun setZoom(")
    // The exact floor expression, not just a token: a command is clamped to
    // the range first, then floored at the base.
    assertTrue(
      "setZoom must floor at the base, or a command from Fill would go " +
        "under the cover",
      set.contains("maxOf(MirrorGeometry.clampZoom(zoom, ceiling), baseFloor)"),
    )
    // Prove the value with the view's own expression: from Fill (baseFloor is
    // the cover) a command under the cover lands on it, one above it stays.
    assertEquals(cover, maxOf(MirrorGeometry.clampZoom(0.5, ceiling), cover), 0.0)
    assertEquals(cover, maxOf(MirrorGeometry.clampZoom(2.0, ceiling), cover), 0.0)
    assertEquals(5.0, maxOf(MirrorGeometry.clampZoom(5.0, ceiling), cover), 0.0)
    // From Fit the floor is still 1.
    assertEquals(
      MirrorGeometry.MIN_ZOOM,
      maxOf(MirrorGeometry.clampZoom(0.5, ceiling), MirrorGeometry.MIN_ZOOM),
      0.0,
    )

    val resolve = body(view, "private fun resolveGeometry(")
    assertTrue(
      "a resize must lift a Fill drawing at the base floor, or a fold " +
        "would leave it under the new cover",
      resolve.contains("val floor = if (base == MirrorBaseScale.FILL) cover") &&
        resolve.contains("MirrorZoomRebase.rebase("),
    )
    // Prove the lift numerically through the view's own branch order — zoom 1
    // first, old-cover retarget, clamp, then the Fill floor — on a Fill
    // drawing a resize left under the new cover.
    val fitted = MirrorGeometry.fittedSize(pane, wide)
    val kept = MirrorGeometry.clampZoom(1.5, ceiling)
    val rawPan = MirrorGeometry.clampPan(
      MirrorGeometry.Point.ZERO, MirrorGeometry.panLimits(pane, fitted, kept),
    )
    val lifted = if (MirrorBaseScale.FILL == MirrorBaseScale.FILL && kept < cover) {
      MirrorGeometry.ZoomStep(
        cover,
        MirrorGeometry.clampPan(rawPan, MirrorGeometry.panLimits(pane, fitted, cover)),
      )
    } else {
      MirrorGeometry.ZoomStep(kept, rawPan)
    }
    assertEquals("a Fill zoom under the new cover becomes the cover", cover, lifted.zoom, 0.0)
    val limit = MirrorGeometry.panLimits(pane, fitted, lifted.zoom)
    assertTrue(abs(lifted.pan.x) <= limit.x + 1e-9)
    assertTrue(abs(lifted.pan.y) <= limit.y + 1e-9)
    // The same zoom with a Fit base is untouched: the floor is the base.
    assertEquals(1.5, MirrorGeometry.clampZoom(1.5, ceiling), 0.0)
  }

  @Test
  fun theViewMovesTheBaseOnlyThroughTheSwitchAndNewShares() {
    val view = source(androidView)
    assertTrue(body(view, "fun fit()").contains("base = MirrorBaseScale.FIT"))
    assertTrue(body(view, "fun fill()").contains("base = MirrorBaseScale.FILL"))
    // A share ending resets the base: the next share must not inherit the
    // old mode.
    assertTrue(
      "clearPicture must reset the base, or a Fill share leaks into the next one",
      body(view, "private fun clearPicture()").contains("base = MirrorBaseScale.FIT"),
    )
    val first = body(view, "private fun setFirstPicture(")
    assertTrue(first.contains("MirrorBaseScale.FIT"))
    assertTrue(first.contains("MirrorBaseScale.FILL"))
    // startAt-dependent, not always Fill: the branch reads startAt and the
    // window-share rule that always starts at fit.
    assertTrue(
      "setFirstPicture must branch on startAt, not always start filled",
      first.contains("startAt") && first.contains("WINDOW") && first.contains("base = if"),
    )
    // No other function moves the base. `base ==` comparisons only read it;
    // the one `base = base` in startPinch freezes the mode into the stroke.
    val movesBase = Regex("""base\s*=\s*MirrorBaseScale""")
    for (signature in listOf(
      "fun setZoom(", "fun zoomBy(", "private fun endStroke(",
      "private fun cancelStroke(", "private fun resolveGeometry(",
      "private fun updateViewportGeometry(", "fun currentViewport(",
      "private fun applyPinchSample(",
    )) {
      assertFalse(
        "$signature must never assign the base; only fit/fill/first-frame/clear move it",
        movesBase.containsMatchIn(body(view, signature)),
      )
    }
    val start = body(view, "private fun startPinch()")
    assertTrue(
      "startPinch must freeze the mode into the stroke",
      start.contains("base = base"),
    )
    assertFalse(
      "startPinch freezes the base but must not move it",
      movesBase.containsMatchIn(start),
    )
    // And the global count: every enum-typed base assignment in the file
    // lives in exactly one of fit, fill, first-frame or clear.
    val hits = movesBase.findAll(view).toList()
    assertEquals("unexpected base assignment outside fit/fill/first-frame/clear", 4, hits.size)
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
    assertTrue(body(view, "private fun markPictureHidden(").contains("cancelStroke()"))
    assertTrue(body(view, "private fun refreshDensity()").contains("cancelStroke()"))
    assertTrue(body(view, "private fun updateDisplayMetrics(").contains("cancelStroke()"))
    val cancel = body(view, "private fun cancelStroke()")
    assertTrue(
      "cancelStroke must balance the pointer it interrupted",
      cancel.contains("releasePointer(") || cancel.contains("cancelControlStroke()"),
    )
  }
}
