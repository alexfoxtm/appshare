package expo.modules.appsharemirror

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The wiring contract that keeps a short window-focus loss from becoming a
 * control loss: the view disarms and releases input, the session keeps the
 * grant, and a real picture loss still withdraws.
 *
 * [AppShareMirrorView] is an ExpoView and cannot be instantiated on a plain
 * JVM, so the exact branches are audited here as source contracts, the way
 * [HomeTerminalConfirmationWiringTest] audits [HomeTerminalView]. The session
 * behavior itself is exercised by
 * `MirrorHomeBindingTest.focusLossKeepsTheGrantReleasesHeldKeysAndDropsInput`.
 */
class MirrorFocusWiringTest {
  private val androidView =
    "android/src/main/java/expo/modules/appsharemirror/AppShareMirrorView.kt"
  private val androidModule =
    "android/src/main/java/expo/modules/appsharemirror/AppShareMirrorModule.kt"
  private val androidSession =
    "android/src/main/java/expo/modules/appsharemirror/MirrorSession.kt"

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

  @Test
  fun aFocusLossDisarmsAndReleasesWithoutWithdrawingThePicture() {
    val focus = body(source(androidView), "override fun onWindowFocusChanged(")
    assertTrue("the loss suspends input in the session", focus.contains("session.focusLost(presentation)"))
    assertTrue("the loss releases what this view held", focus.contains("releaseInputForFocusLoss()"))
    assertTrue("a regained focus re-arms the same presentation", focus.contains("session.focusRegained(presentation)"))
    // A focus loss is not a picture loss: the grant and its shown frame stay.
    assertFalse("the focus loss must not withdraw the picture", focus.contains("markPictureHidden"))
  }

  @Test
  fun theReleaseLetsGoOfEveryHeldInput() {
    val release = body(source(androidView), "private fun releaseInputForFocusLoss(")
    for (call in listOf(
      "cancelLiftAsk()", "discardTrackpad()", "cancelStroke()", "hardware.cancel()",
      "balanceHeldKeys()", "invalidateEditor()",
    )) {
      assertTrue("a focus loss must $call", release.contains(call))
    }
  }

  /**
   * Every event the view dispatches is declared for export. Expo resolves a
   * view event against the module's `Events(...)` and silently drops an
   * undeclared one, so a notice (or any other callback) missing there is dead
   * on the platform even though the view sends it.
   */
  @Test
  fun everyViewEventIsExported() {
    val declared = Regex("""private val (\w+) by EventDispatcher\(\)""")
      .findAll(source(androidView))
      .map { it.groupValues[1] }
      .toSet()
    val viewBlock = source(androidModule).substringAfter("View(AppShareMirrorView::class)")
    val exported = Regex("""Events\(([^)]*)\)""")
      .find(viewBlock)
      ?.groupValues
      ?.get(1)
      ?.split(',')
      ?.map { it.trim().trim('"') }
      ?.filter { it.isNotEmpty() }
      ?.toSet()
      .orEmpty()
    assertTrue("the view dispatches events", declared.isNotEmpty())
    assertEquals(
      "Events(...) must name every EventDispatcher property, or Expo drops it",
      declared,
      exported,
    )
  }

  @Test
  fun aRefusedShowIsReportedAndRetried() {
    val show = body(source(androidView), "private fun showKeyboard(")
    assertTrue(
      "the show is only asked for a current presentation and an armed lease",
      show.contains("presentationCurrent()") && show.contains("session.controlInputArmed"),
    )
    assertTrue("the press focuses the view first", show.contains("requestFocus()"))
    assertTrue("the IME is asked", show.contains("showSoftInput("))
    assertTrue("a first refusal is retried after the focus move", show.contains("post {"))
    assertTrue("only the newest show owns the retry", show.contains("attempt != keyboardShowAttempt"))
    assertTrue("a refusal clears the wanted state", show.contains("session.controlKeyboardHidden()"))
    assertTrue("only the person's press hears a refusal", show.contains("if (explicit) onNotice("))
  }

  /**
   * One action, one line: the notice the Android view speaks is the shared
   * `keyboardUnavailable` copy, so Galaxy, Duo and iPad read the same words.
   */
  @Test
  fun theNativeRefusalSaysWhatTheSharedCopySays() {
    val view = source(androidView)
    val native = Regex("""const val KEYBOARD_UNAVAILABLE = "([^"]+)"""")
      .find(view)?.groupValues?.get(1)
    val mobile = moduleRoot().parentFile.parentFile
    val copy = File(mobile, "src/features/mirror/mirrorCopy.ts").readText()
    val shared = Regex("""keyboardUnavailable: \(\) => m\(msg\("([^"]+)"\)\)""")
      .find(copy)?.groupValues?.get(1)
    assertTrue("the view names its refusal", native != null)
    assertEquals("the Android notice repeats the shared line", shared, native)
  }

  @Test
  fun onlyThePersonsPressSpeaksARefusal() {
    val manual = body(source(androidSession), "internal suspend fun setControlKeyboardRoute(")
    assertTrue("the route press is explicit", manual.contains("invoke(true, true)"))
    val decision = body(source(androidSession), "private fun performFocusDecision(")
    assertTrue("the Mac's focus is not the person's press", decision.contains("invoke(true, false)"))
  }

  @Test
  fun theSessionKeepsTheGrantAndStillRetiresOnARealLoss() {
    val session = source(androidSession)
    val lost = body(session, "internal fun focusLost(")
    assertTrue("the loss suspends input", lost.contains("controlFocusSuspended = true"))
    assertTrue("the loss fences the queue", lost.contains("fenceInputLocked()"))
    assertFalse("the loss sends no Stop", lost.contains("stopControlLocked("))
    assertFalse("the loss keeps the grant", lost.contains("withdrawControlLocked("))
    val regained = body(session, "internal fun focusRegained(")
    assertTrue("the regain lifts the suspension", regained.contains("controlFocusSuspended = false"))
    // Any real retirement ends a suspension: a pause during the loss still
    // withdraws through the ordinary path.
    val withdraw = body(session, "private fun withdrawControlLocked(")
    assertTrue("a retirement clears the suspension", withdraw.contains("controlFocusSuspended = false"))
  }
}
