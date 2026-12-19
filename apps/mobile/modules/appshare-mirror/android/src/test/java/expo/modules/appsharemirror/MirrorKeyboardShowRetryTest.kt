package expo.modules.appsharemirror

import java.io.File
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * A queued IME show retry belongs to the view that posted it. After a detach
 * and rehost the newer view owns the keyboard, so the stale retry must do
 * nothing: [AppShareMirrorView] is an ExpoView and cannot be instantiated on a
 * plain JVM, so the retry's decision is exercised through
 * [MirrorKeyboardShowRetry] and the view's wiring is audited as a source
 * contract, the way [MirrorFocusWiringTest] audits the rest of the keyboard.
 */
class MirrorKeyboardShowRetryTest {
  private val androidView =
    "android/src/main/java/expo/modules/appsharemirror/AppShareMirrorView.kt"

  private fun moduleRoot(): File {
    val configured = System.getProperty("mirror.module.root") ?: System.getenv("MIRROR_MODULE_ROOT")
    if (configured != null) return File(configured).absoluteFile
    var dir: File? = File(System.getProperty("user.dir")).absoluteFile
    while (dir != null) {
      val at: File = dir
      if (File(at, androidView).isFile) return at
      if (File(at, "apps/mobile/modules/appshare-mirror/$androidView").isFile) {
        return File(at, "apps/mobile/modules/appshare-mirror")
      }
      if (File(at, "src/main/java/expo/modules/appsharemirror/AppShareMirrorView.kt").isFile) {
        return at.parentFile
      }
      dir = at.parentFile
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

  /**
   * The race: the detached view's retry is still its own newest show, and the
   * rehosted view has asked for the keyboard again. Only ownership can stop
   * it, and when it does, nothing of the new owner's state may move.
   */
  @Test
  fun aQueuedRetryFromADetachedViewLeavesTheNewOwnersKeyboardUntouched() {
    var wanted = true
    var asked = false
    var refused = false
    val retry = MirrorKeyboardShowRetry(
      attempt = 1,
      latestAttempt = { 1 },
      stillOurs = { false },
      show = {
        asked = true
        false
      },
      onRefused = {
        refused = true
        wanted = false
      },
    )

    retry.run()

    assertTrue("the new owner still wants the keyboard", wanted)
    assertFalse("the stale retry never asks the IME", asked)
    assertFalse("the stale retry records no refusal or blur", refused)
  }

  /** A newer show on the same view owns the answer, even while that view owns the keyboard. */
  @Test
  fun aNewerShowOnTheSameViewOwnsTheAnswer() {
    var asked = false
    val retry = MirrorKeyboardShowRetry(
      attempt = 1,
      latestAttempt = { 2 },
      stillOurs = { true },
      show = {
        asked = true
        false
      },
      onRefused = {},
    )

    retry.run()

    assertFalse("the older show's retry is dropped", asked)
  }

  /** The retry that still owns the ask keeps the old behavior: a refusal is answered. */
  @Test
  fun aRefusedRetryStillAnswersWhenTheViewOwnsTheKeyboard() {
    var refused = false
    val retry = MirrorKeyboardShowRetry(
      attempt = 1,
      latestAttempt = { 1 },
      stillOurs = { true },
      show = { false },
      onRefused = { refused = true },
    )

    retry.run()

    assertTrue("a refused retry answers", refused)
  }

  /** An accepted retry leaves the wanted state alone. */
  @Test
  fun anAcceptedRetryLeavesTheWantedStateAlone() {
    var refused = false
    val retry = MirrorKeyboardShowRetry(
      attempt = 1,
      latestAttempt = { 1 },
      stillOurs = { true },
      show = { true },
      onRefused = { refused = true },
    )

    retry.run()

    assertFalse("an accepted show is not a refusal", refused)
  }

  @Test
  fun theViewRetryRechecksOwnershipBeforeTouchingKeyboardState() {
    val show = body(source(androidView), "private fun showKeyboard(")
    assertTrue("the retry is posted", show.contains("post {"))
    val retry = show.substringAfter("post {")
    assertTrue(
      "the retry re-checks both the wanted state and this view's ownership",
      retry.contains("stillOurs = { session.controlKeyboardWanted && ownsKeyboardPresentation() }"),
    )
    val ownsAt = retry.indexOf("ownsKeyboardPresentation()")
    val askAt = retry.indexOf("showSoftInput(")
    val clearAt = retry.indexOf("session.controlKeyboardHidden()")
    assertTrue("ownership is checked before the IME is asked again", ownsAt in 0 until askAt)
    assertTrue(
      "ownership is checked before the wanted state can be cleared",
      ownsAt in 0 until clearAt,
    )
    val refused = retry.substringAfter("onRefused = {").substringBefore("}")
    assertTrue(
      "only the owner's refusal clears the wanted state",
      refused.contains("session.controlKeyboardHidden()"),
    )
  }
}
