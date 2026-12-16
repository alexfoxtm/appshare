package expo.modules.t3terminal

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Regression pin for the audit-round-2 suspension fix: a renderer's VT reply
 * is protocol traffic, not keyboard input, so emitResponse must deliver it to
 * the native sink while suspension has disabled the keyboard.
 *
 * Checked on the source because the view is an ExpoView over a JNI renderer
 * and cannot run on a plain JVM (same approach as T3TerminalViewSourceTest).
 *
 * Mutation that must fail this pin: re-adding the pre-fix
 * `if (nativeInputEnabled)` gate around `nativeSink?.onReply(response)`.
 */
class T3TerminalViewReplyTest {
  private fun viewSource(): String {
    val start = System.getProperty("user.dir") ?: "."
    var dir: File? = File(start).absoluteFile
    while (dir != null) {
      for (candidate in listOf(
        File(dir, "android/src/main/java/expo/modules/t3terminal/T3TerminalView.kt"),
        File(dir, "src/main/java/expo/modules/t3terminal/T3TerminalView.kt"),
        File(
          dir,
          "apps/mobile/modules/t3-terminal/android/src/main/java/expo/modules/t3terminal/T3TerminalView.kt",
        ),
      )) {
        if (candidate.isFile) return candidate.readText()
      }
      dir = dir.parentFile
    }
    throw AssertionError("T3TerminalView.kt not found from $start")
  }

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
  fun rendererRepliesStayLiveWhileTheKeyboardIsSuspended() {
    val emit = body(viewSource(), "private fun emitResponse(")
    assertTrue(
      "emitResponse must forward VT replies to the native sink",
      emit.contains("nativeSink?.onReply(response)"),
    )
    assertFalse(
      "VT replies are protocol traffic, not keyboard input: they must not wait for the keyboard",
      emit.contains("if (nativeInputEnabled)"),
    )
  }

  @Test
  fun scrollInputUsesTheGesturePath() {
    val type = body(viewSource(), "private fun typeScrollInput(")
    assertTrue(
      "scroll-derived keys and wheel reports are not key input",
      type.contains("onGestureInput("),
    )
  }

  @Test
  fun aStaleNativeLibraryFallsBackToHistory() {
    val source = viewSource()
    val probe = body(source, "private val scrollBridgeAvailable")
    assertTrue(
      "an old library must not crash the first swipe",
      probe.contains("catch (_: UnsatisfiedLinkError)"),
    )
    val route = body(source, "private fun routeScroll(")
    assertTrue(route.contains("if (!scrollBridgeAvailable)"))
    assertTrue(route.contains("nativeScroll(terminalHandle, rows)"))
  }

  @Test
  fun keyboardPathsStayGatedWhileTheKeyboardIsSuspended() {
    val source = viewSource()
    // Toolbar text still refuses while suspension disabled the keyboard.
    assertTrue(
      "nativeSendText must refuse while suspended",
      body(source, "fun nativeSendText(").contains("!nativeInputEnabled"),
    )
    // Every callback of the native editor keeps the same gate.
    val nativeMode = body(source, "fun enterNativeMode(")
    for (callback in listOf(
      "nativeInputView.onText =",
      "nativeInputView.onDelete =",
      "nativeInputView.onForwardDelete =",
    )) {
      assertTrue(
        "$callback must stay gated while suspended",
        body(nativeMode, callback).contains("nativeInputEnabled"),
      )
    }
  }
}
