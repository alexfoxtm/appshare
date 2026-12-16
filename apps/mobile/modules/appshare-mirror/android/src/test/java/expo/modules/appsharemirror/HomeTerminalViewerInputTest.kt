package expo.modules.appsharemirror

import java.io.File
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The viewer gate's input contract in the Android Home Terminal view.
 *
 * [HomeTerminalView] is an ExpoView and cannot be instantiated on a plain JVM,
 * so the exact wiring that retires the input generation on viewer loss and
 * republishes it on a validated viewer return is audited here as source
 * contracts, the way MirrorPinchGestureTest audits AppShareMirrorView. The
 * generation semantics themselves are exercised by HomeTerminalInputFenceTest:
 * a retired generation never adopts a later active one.
 */
class HomeTerminalViewerInputTest {
  private val androidView =
    "android/src/main/java/expo/modules/appsharemirror/HomeTerminalView.kt"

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
      if (File(dir, "src/main/java/expo/modules/appsharemirror/HomeTerminalView.kt").isFile) {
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

  /** The `else` arm of the first `if` in [body], brace-matched. */
  private fun elseArm(body: String): String {
    val marker = body.indexOf("} else {")
    assertTrue("missing else arm", marker >= 0)
    val open = body.indexOf('{', marker)
    var depth = 0
    for (index in open until body.length) {
      when (body[index]) {
        '{' -> depth += 1
        '}' -> {
          depth -= 1
          if (depth == 0) return body.substring(open + 1, index)
        }
      }
    }
    throw AssertionError("unbalanced else arm")
  }

  @Test
  fun gestureScrollBytesNeverConsumeTheOneShotModifier() {
    val gesture = body(source(androidView), "override fun onGestureInput(")
    assertTrue(
      "gesture bytes go straight to the session",
      gesture.contains("active?.input("),
    )
    assertFalse(
      "a one-shot modifier must never rewrite or clear a scroll's bytes",
      gesture.contains("resolveInput"),
    )
  }

  @Test
  fun aGestureStepIsDroppedNotFatalWhenTheQueueIsFull() {
    val session = body(
      source("android/src/main/java/expo/modules/appsharemirror/HomeTerminalSession.kt"),
      "fun input(bytes: ByteArray",
    )
    assertTrue(
      "a full byte budget must not end the session for a gesture step",
      session.contains("if (!gesture) finish(\"failed\")"),
    )
    assertTrue(
      "a full channel must not end the session for a gesture step",
      session.contains("if (!gesture && inputFence.allows(input.generation)) finish(\"failed\")"),
    )
  }

  @Test
  fun aCoveredViewerRetiresTheInputGenerationWithoutEndingTheSession() {
    val covered = elseArm(body(source(androidView), "private fun applyViewerActive("))
    assertTrue(
      "viewer loss must retire the queued input generation",
      covered.contains("suspendInput()"),
    )
    assertTrue(
      "viewer loss still disables the native editor",
      covered.contains("setNativeInputEnabled(false)"),
    )
    assertFalse("viewer loss must not republish input", covered.contains("resumeInput()"))
    for (forbidden in listOf("terminate(", "nativeWipe(", ".close(", "retire(")) {
      assertFalse(
        "viewer loss must preserve the attachment and its output: found $forbidden",
        covered.contains(forbidden),
      )
    }
  }

  @Test
  fun aViewerReturnRepublishesOnlyForTheReadyPresentation() {
    val apply = body(source(androidView), "private fun applyViewerActive(")
    assertTrue("viewer return must republish input", apply.contains("resumeInput()"))
    val beforeResume = apply.substringBefore("resumeInput()")
    assertTrue(
      "viewer return must be gated on a ready, unsuspended attachment",
      beforeResume.contains("if (readyNow)"),
    )
  }

  @Test
  fun aViewerReturnNeverRaisesTheKeyboard() {
    val apply = body(source(androidView), "private fun applyViewerActive(")
    assertFalse(
      "a viewer return must not request the IME: the mask that hid it clears on the hide",
      apply.contains("requestKeyboardFocus") || apply.contains("showSoftInput"),
    )
    assertTrue(
      "a viewer return still restores the editor, without focusing it",
      apply.contains("setNativeInputEnabled(readyNow, showKeyboard = false)"),
    )
  }

  @Test
  fun theReadyPresentationCarriesTheRenderersCellHeight() {
    val status = body(source(androidView), "private fun readyStatus(")
    assertTrue(
      "the mask must budget with the renderer's real cell, not a 1.35 em estimate",
      status.contains("nativeCellHeightDp()"),
    )
  }

  @Test
  fun theInteractivePredicateIncludesTheViewer() {
    val start = body(source(androidView), "private fun maybeStart(")
    assertTrue(
      "queued input must not stay interactive while another route covers Terminal",
      start.contains("interactive = { viewerActive && isInteractive(claim) }"),
    )
  }

  @Test
  fun aSuspendedResumeNeverRepublishesInputWhileCovered() {
    val gain = body(source(androidView), "private fun gainForeground(")
    val gate = gain.indexOf("if (viewerActive) {")
    assertTrue("gainForeground must branch on the viewer", gate >= 0)
    val resume = gain.indexOf("resumeInput()")
    assertTrue("the suspended resume must stay behind the viewer gate", resume > gate)
    val covered = elseArm(gain.substring(gate - 1))
    assertTrue(
      "a covered resume must keep the input episode retired",
      covered.contains("suspendInput()"),
    )
  }

  @Test
  fun aCoveredViewerForgetsThePendingPaste() {
    val covered = elseArm(body(source(androidView), "private fun applyViewerActive("))
    assertTrue(
      "a paste must never survive into whatever the viewer shows next",
      covered.contains("forgetPendingPaste()"),
    )
  }

  @Test
  fun aRealForegroundLossForgetsThePendingPaste() {
    val lose = body(source(androidView), "private fun loseForeground(")
    assertTrue(
      "the confirmed paste is one-shot: a real leave drops it",
      lose.contains("forgetPendingPaste()"),
    )
  }

  @Test
  fun aConfirmedPasteIsDeliveredOnceOnTheDialogsOwnReturn() {
    val deliver = body(source(androidView), "private fun deliverConfirmedPaste(")
    val forget = deliver.indexOf("pendingPaste = null")
    val send = deliver.indexOf("session.sendPaste")
    assertTrue("the paste is forgotten before its one attempt", forget in 0 until send)
    assertFalse(
      "an ordinary resume must never deliver a confirmed paste",
      body(source(androidView), "private fun resumeInput(").contains("deliverConfirmedPaste"),
    )
    assertTrue(
      "the owned dialog's focus return is the one delivery point",
      body(source(androidView), "private fun gainForeground(").contains("deliverConfirmedPaste()"),
    )
  }

  @Test
  fun theLengthAnswerComesBeforeTheLineBreakQuestion() {
    val paste = body(source(androidView), "private fun pasteFromClipboard(")
    val admits = paste.indexOf("HomeTerminalPaste.admits")
    val question = paste.indexOf("needsConfirmation")
    assertTrue("the paste path must check the cap", admits >= 0)
    assertTrue("too long is answered before the question is asked", question > admits)
  }
}
