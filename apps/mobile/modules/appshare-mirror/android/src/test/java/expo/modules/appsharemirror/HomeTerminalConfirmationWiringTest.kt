package expo.modules.appsharemirror

import java.io.File
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The wiring contract that keeps an owned confirmation's window blur from
 * starting the 120s bound while leaving every real loss final.
 *
 * [HomeTerminalView] is an ExpoView and cannot be instantiated on a plain JVM,
 * so the exact branches are audited here as source contracts, the way
 * HomeTerminalViewerInputTest audits the viewer gate. The hold's token
 * ownership is exercised by HomeTerminalConfirmationTest, and the bounded
 * suspension itself by HomeTerminalSuspensionTest.
 */
class HomeTerminalConfirmationWiringTest {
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

  @Test
  fun anOwnedConfirmationBlurNeverStartsTheBound() {
    val loss = body(source(androidView), "private fun loseForeground(")
    val owned = loss.indexOf("if (ownedConfirmation)")
    assertTrue("loseForeground must branch on the owned confirmation", owned >= 0)
    // The lock stays final even under a dialog.
    assertTrue(
      "a locked display must still end before the hold is consulted",
      loss.indexOf("deviceLocked()") in 0 until owned,
    )
    // The owned arm retires input but starts no timer and ends nothing.
    val arm = loss.substring(owned, loss.indexOf("heldFocusLoss = false", owned))
    assertTrue("the dialog blur still retires input", arm.contains("suspendInput()"))
    assertFalse("the dialog blur must not start the bound", arm.contains("suspension.suspend("))
    assertFalse("the dialog blur must not post the expiry", arm.contains("postDelayed("))
    assertFalse("the dialog blur must not end the shell", arm.contains("terminate("))
    // The real path is unchanged.
    val real = loss.substring(loss.indexOf("heldFocusLoss = false"))
    assertTrue("a real loss still starts the bound", real.contains("suspension.suspend(now)"))
    assertTrue("a real loss still arms the expiry", real.contains("postDelayed(suspendExpiry"))
  }

  @Test
  fun aRealHostPauseNeverConsultsTheConfirmationHold() {
    val pause = body(source(androidView), "fun onHostPause()")
    assertTrue("a host pause is still a real loss", pause.contains("loseForeground()"))
    assertFalse("a host pause must not be excused by a pending dialog", pause.contains("owned"))
    assertFalse(pause.contains("confirmation"))
  }

  @Test
  fun onlyTheWindowBlurReadsTheHold() {
    val focus = body(source(androidView), "override fun onWindowFocusChanged(")
    assertTrue(
      "the window blur passes the exact hold to the loss",
      focus.contains("loseForeground(ownedConfirmation = confirmation.held)"),
    )
    assertTrue("a gained focus still revalidates", focus.contains("gainForeground()"))
  }

  @Test
  fun aGainedFocusRestoresWhatTheDialogRetired() {
    val gain = body(source(androidView), "private fun gainForeground(")
    val held = gain.indexOf("if (heldFocusLoss)")
    assertTrue("gainForeground must settle a held blur", held >= 0)
    val restore = gain.substring(held, gain.indexOf("resumeInputAfterFocusGain()", held))
    assertTrue("the restore waits for real focus", restore.contains("if (!focused) return"))
    assertTrue("the restore clears the held state", restore.contains("heldFocusLoss = false"))
    assertTrue(
      "the restore republishes the editor for the viewer",
      restore.contains("setNativeInputEnabled(viewerActive)"),
    )
    assertTrue(
      "the restore republishes input through the fence",
      gain.substring(held).contains("resumeInputAfterFocusGain()"),
    )
  }

  @Test
  fun teardownClearsTheHold() {
    for (signature in listOf("private fun retire(", "private fun terminate(")) {
      val teardown = body(source(androidView), signature)
      assertTrue("$signature must clear the owned hold", teardown.contains("confirmation.clear()"))
      assertTrue("$signature must clear the held blur", teardown.contains("heldFocusLoss = false"))
    }
  }
}
