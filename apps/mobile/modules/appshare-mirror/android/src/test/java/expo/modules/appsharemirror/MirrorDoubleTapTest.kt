package expo.modules.appsharemirror

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Double-tap detection's pure side: two quick, close tap lifts complete a
 * double, everything else starts a fresh pair or is forgotten.
 *
 * The view owns the touch stream and feeds this class exactly the taps the
 * existing classifier committed as taps; the last two tests audit the exact
 * view functions as source contracts, the way MirrorPinchGestureTest does.
 */
class MirrorDoubleTapTest {
  private fun detector(
    timeoutMs: Long = MirrorDoubleTap.DOUBLE_TAP_TIMEOUT_MS,
    slop: Double = MirrorDoubleTap.DOUBLE_TAP_SLOP,
  ) = MirrorDoubleTap(timeoutMs, slop)

  @Test
  fun aSingleTapIsNotADouble() {
    val doubleTap = detector()
    assertFalse(doubleTap.tap(100.0, 200.0, 1_000L))
  }

  @Test
  fun twoQuickCloseTapsCompleteADouble() {
    val doubleTap = detector()
    assertFalse(doubleTap.tap(100.0, 200.0, 1_000L))
    assertTrue(doubleTap.tap(104.0, 203.0, 1_150L))
  }

  @Test
  fun aCompletingTapConsumesThePair() {
    val doubleTap = detector()
    assertFalse(doubleTap.tap(100.0, 200.0, 1_000L))
    assertTrue(doubleTap.tap(100.0, 200.0, 1_100L))
    // A triple tap is tap, double, tap — never double, double.
    assertFalse(doubleTap.tap(100.0, 200.0, 1_200L))
    assertTrue(doubleTap.tap(100.0, 200.0, 1_300L))
  }

  @Test
  fun aLateSecondTapStartsAFreshPair() {
    val doubleTap = detector(timeoutMs = 300L)
    assertFalse(doubleTap.tap(100.0, 200.0, 1_000L))
    assertFalse(doubleTap.tap(100.0, 200.0, 1_301L))
    // ...which can still complete with the next quick tap.
    assertTrue(doubleTap.tap(100.0, 200.0, 1_400L))
  }

  @Test
  fun theTimeoutIsInclusive() {
    val doubleTap = detector(timeoutMs = 300L)
    assertFalse(doubleTap.tap(100.0, 200.0, 1_000L))
    assertTrue(doubleTap.tap(100.0, 200.0, 1_300L))
  }

  @Test
  fun aFarSecondTapStartsAFreshPair() {
    val doubleTap = detector(slop = 24.0)
    assertFalse(doubleTap.tap(100.0, 200.0, 1_000L))
    assertFalse(doubleTap.tap(200.0, 200.0, 1_100L))
    // ...which can still complete with the next close tap.
    assertTrue(doubleTap.tap(204.0, 200.0, 1_200L))
  }

  @Test
  fun theSlopIsInclusive() {
    val doubleTap = detector(slop = 24.0)
    assertFalse(doubleTap.tap(100.0, 200.0, 1_000L))
    assertTrue(doubleTap.tap(124.0, 200.0, 1_100L))
  }

  @Test
  fun cancelForgetsTheFirstTap() {
    val doubleTap = detector()
    assertFalse(doubleTap.tap(100.0, 200.0, 1_000L))
    doubleTap.cancel()
    assertFalse(doubleTap.tap(100.0, 200.0, 1_100L))
  }

  @Test
  fun degeneratePositionsNeverComplete() {
    val doubleTap = detector()
    assertFalse(doubleTap.tap(100.0, 200.0, 1_000L))
    for (bad in listOf(
      Pair(Double.NaN, 200.0),
      Pair(100.0, Double.NaN),
      Pair(Double.POSITIVE_INFINITY, 200.0),
      Pair(100.0, Double.NEGATIVE_INFINITY),
    )) {
      assertFalse("second tap $bad must not complete", doubleTap.tap(bad.first, bad.second, 1_100L))
    }
  }

  @Test
  fun aBackwardsClockStartsAFreshPair() {
    val doubleTap = detector()
    assertFalse(doubleTap.tap(100.0, 200.0, 1_000L))
    assertFalse(doubleTap.tap(100.0, 200.0, 999L))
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
  fun theViewFeedsOnlyCommittedTapsToTheDetector() {
    val view = source(androidView)
    val lift = body(view, "private fun liftTransition(")
    assertTrue(
      "liftTransition must read tap-ness before releasePointer consumes the stroke",
      lift.contains("liftWasTap("),
    )
    assertTrue(
      "liftTransition must feed the detector only for committed taps",
      lift.contains("noteTap("),
    )
    val wasTap = body(view, "private fun liftWasTap(")
    assertTrue(
      "a control tap is an uncommitted press: slop or hold would have committed it",
      wasTap.contains("!stroke.committed"),
    )
    assertTrue(
      "a view-only tap is a stationary lift with no hold",
      wasTap.contains("holdFired"),
    )
  }

  @Test
  fun theDoubleTapResetsThroughFitWithNoNewWire() {
    val view = source(androidView)
    val note = body(view, "private fun noteTap(")
    assertTrue(
      "noteTap must consult the pure detector",
      note.contains("doubleTap.tap("),
    )
    assertTrue(
      "the reset goes through the existing Fit path",
      note.contains("fit()"),
    )
    assertTrue(
      "at Fit there is nothing to reset",
      note.contains("MirrorGeometry.MIN_ZOOM"),
    )
    for (forbidden in listOf("sendControl", "sendInput", "sendText", "requestPictureKeyframe")) {
      assertFalse(
        "noteTap must send no wire message: found $forbidden",
        note.contains(forbidden),
      )
    }
  }

  @Test
  fun theViewForgetsAPendingTapOnAnythingButATap() {
    val view = source(androidView)
    assertTrue(
      "a second finger is never a tap",
      body(view, "MotionEvent.ACTION_POINTER_DOWN -> {").contains("doubleTap.cancel()"),
    )
    assertTrue(
      "a three-finger cancel forgets the first tap",
      body(view, "private fun cancelStroke()").contains("doubleTap.cancel()"),
    )
    assertTrue(
      "a system cancel forgets the first tap",
      body(view, "MotionEvent.ACTION_CANCEL -> {").contains("doubleTap.cancel()"),
    )
    assertTrue(
      "a new share forgets the old share's tap",
      body(view, "private fun setFirstPicture(").contains("doubleTap.cancel()"),
    )
    assertTrue(
      "a cleared picture forgets the tap",
      body(view, "private fun clearPicture()").contains("doubleTap.cancel()"),
    )
  }
}
