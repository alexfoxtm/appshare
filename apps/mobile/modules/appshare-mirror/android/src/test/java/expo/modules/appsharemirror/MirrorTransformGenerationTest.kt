package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File

/**
 * Native transform ownership across picture replacement, view re-bind and
 * teardown.
 *
 * Since 4562b3f2 the matrix is applied per sample
 * (`AppShareMirrorView.kt:523-542`), so the thing that can go stale is not a
 * queued matrix but the stroke that owns zoom and pan. [MirrorPinchStroke]
 * freezes the pane, picture and ceiling at construction (`MirrorPinch.kt:31-34`)
 * and has no operation that adopts a successor: only the view can drop it.
 * Both views are ExpoView/UIView subclasses and cannot be instantiated on a
 * plain JVM, so this fixture drives the real pure stroke and audits the exact
 * view functions that install a successor or unbind the view.
 *
 * The two Android ownership checks are RED at 4562b3f2 on purpose: they are
 * the defect this fixture exists for. Everything else is green.
 */
class MirrorTransformGenerationTest {
  private val pane = MirrorGeometry.Size(400.0, 800.0)
  /** Wide picture: cover 3.2, ceiling 16. */
  private val wide = MirrorGeometry.Size(1440.0, 900.0)
  /** Same shape as the pane: cover 1, ceiling 5. */
  private val square = MirrorGeometry.Size(400.0, 800.0)
  private val mid = MirrorGeometry.Point(200.0, 400.0)

  private fun stroke(picture: MirrorGeometry.Size) = MirrorPinchStroke(
    pane = pane,
    picture = picture,
    ceiling = MirrorGeometry.maxZoom(MirrorGeometry.coverZoom(pane, picture)),
    startZoom = MirrorGeometry.MIN_ZOOM,
    startPan = MirrorGeometry.Point.ZERO,
    spacing = 40.0,
    mid = mid,
  )

  // MARK: - The pure stroke boundary

  @Test
  fun aPinchStrokeKeepsTheCeilingOfItsStartPicture() {
    val carried = stroke(wide)
    val successor = stroke(square)
    // A finger re-landing is the stroke's only re-entry point: it
    // re-baselines the fingers, never the frozen pane/picture/ceiling.
    carried.rebaseline(40.0, mid)
    assertTrue(carried.sample(1200.0, mid)) // spacing x30
    assertTrue(successor.sample(1200.0, mid))
    // The successor caps at 5x its cover; the carried stroke still uses the
    // first picture's 16x. If the view keeps it, the next sample writes a
    // zoom far outside the successor's range (and its pan anchor was solved
    // for the old fitted size).
    assertEquals(16.0, carried.zoom, 1e-9)
    assertEquals(5.0, successor.zoom, 1e-9)
    assertNotEquals(carried.zoom, successor.zoom)
  }

  // MARK: - The view sources

  private val androidView = "android/src/main/java/expo/modules/appsharemirror/AppShareMirrorView.kt"
  private val iosView = "ios/AppShareMirrorView.swift"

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
    throw AssertionError(
      "appshare-mirror module not found from ${System.getProperty("user.dir")}; " +
        "pass -Dmirror.module.root=<.../modules/appshare-mirror>",
    )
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

  /** Any statement that retires the owning stroke. */
  private fun dropsStroke(body: String): Boolean =
    body.contains("cancelStroke()") || body.contains("pinch = null") || body.contains("discardGesture(")

  private fun firstDrop(body: String): Int? =
    listOf("cancelStroke()", "pinch = null", "discardGesture(")
      .map { body.indexOf(it) }.filter { it >= 0 }.minOrNull()

  // MARK: - Ownership at successor install and teardown

  @Test
  fun aPictureReplacementDropsTheActiveStrokeBeforeInstallingTheSuccessor() {
    val body = body(source(androidView), "private fun setFirstPicture(")
    val install = body.indexOf("picture = size")
    assertTrue("setFirstPicture no longer assigns the picture; update this fixture", install >= 0)
    val drop = firstDrop(body)
    assertTrue(
      "AppShareMirrorView.kt:378 setFirstPicture replaces the picture without dropping the " +
        "stroke that owns zoom/pan. A carried-over MirrorPinchStroke keeps the old pane, " +
        "picture and ceiling (MirrorPinch.kt:31-34), and applyPinchSample " +
        "(AppShareMirrorView.kt:907-913) writes its next sample straight into zoom/pan. " +
        "Drop the stroke before `picture = size`, as iOS does in applyFirstFrame " +
        "(AppShareMirrorView.swift:213).",
      drop != null && drop < install,
    )
  }

  @Test
  fun aViewTeardownDropsTheActiveStrokeAndItsPendingDelivery() {
    val body = body(source(androidView), "fun detach()")
    assertTrue(
      "AppShareMirrorView.kt:186 detach leaves the pending trailing delivery queued; " +
        "cancelTrailingDelivery() must run (cancelStroke() also does it).",
      body.contains("cancelTrailingDelivery()") || body.contains("cancelStroke()"),
    )
    assertTrue(
      "AppShareMirrorView.kt:186 detach leaves an active stroke (and its frozen geometry) " +
        "alive across a view re-bind. onDetachedFromWindow (AppShareMirrorView.kt:232-242) " +
        "only drops it when a picture mount exists (unmount -> hideBoundPicture -> " +
        "markPictureHidden -> cancelStroke); with no mount (non-live build) the stroke " +
        "survives into the next attach and applies to the successor surface. Drop it " +
        "here, as iOS does in detach (AppShareMirrorView.swift:164).",
      dropsStroke(body),
    )
  }

  // MARK: - Cancel/settle and the iOS counterpart

  @Test
  fun cancelAndSettleClearThePendingDelivery() {
    val android = source(androidView)
    assertTrue(body(android, "private fun cancelStroke()").contains("cancelTrailingDelivery()"))
    assertTrue(body(android, "private fun endStroke()").contains("cancelTrailingDelivery()"))
    assertTrue(body(android, "private fun clearPicture()").contains("cancelTrailingDelivery()"))

    val iosFile = File(moduleRoot(), iosView)
    assumeTrue("iOS source not in this checkout", iosFile.isFile)
    val ios = iosFile.readText()
    assertTrue(body(ios, "private func cancelStroke()").contains("cancelTrailingDelivery()"))
    assertTrue(body(ios, "private func endStroke()").contains("cancelTrailingDelivery()"))
    assertTrue(body(ios, "private func discardGesture(").contains("cancelTrailingDelivery()"))
  }

  @Test
  fun theIosViewDropsTheGestureOnSuccessorInstallAndUnbind() {
    val iosFile = File(moduleRoot(), iosView)
    assumeTrue("iOS source not in this checkout", iosFile.isFile)
    val ios = iosFile.readText()
    val first = body(ios, "private func applyFirstFrame(")
    val install = first.indexOf("self.picture = size")
    assertTrue("applyFirstFrame no longer assigns the picture; update this fixture", install >= 0)
    val drop = first.indexOf("discardGesture(")
    assertTrue(
      "AppShareMirrorView.swift:203 applyFirstFrame must discard the gesture before installing " +
        "a successor picture",
      drop in 0 until install,
    )
    assertTrue(dropsStroke(body(ios, "private func clearPicture()")))
    assertTrue(dropsStroke(body(ios, "func detach()")))
    // Application time re-checks the classified stroke; the step itself reads
    // the current pane, picture and ceiling instead of a captured snapshot.
    assertTrue(body(ios, "private func applyTwoFingerMove()").contains("strokeMode == .pinch"))
  }
}
