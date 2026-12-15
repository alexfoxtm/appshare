package expo.modules.t3terminal

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * The output path's shape, checked on the source because the view is an
 * ExpoView over a JNI renderer and cannot run on a plain JVM: every chunk is
 * fed at once, the snapshot decode is coalesced into one Choreographer frame,
 * and teardown settles the frame instead of leaving it posted.
 */
class T3TerminalViewSourceTest {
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
  fun everyOutputChunkIsFedImmediatelyAndOnlyTheFrameDraws() {
    val feed = body(viewSource(), "fun nativeFeed(")
    val applied = feed.indexOf("feedOutput(bytes)")
    val scheduled = feed.indexOf("scheduleSnapshot()")
    assertTrue("nativeFeed must feed the bytes", applied >= 0)
    assertTrue("nativeFeed must schedule the frame after feeding", scheduled > applied)
    assertFalse("nativeFeed must not decode per chunk", feed.contains("renderSnapshot()"))
  }

  @Test
  fun suspendedTerminalStillForwardsRepliesButRefusesKeyboardInput() {
    val view = viewSource()

    // A renderer reply is protocol traffic: suspension disables the keyboard,
    // never the reply path. The sink keeps its own session authorization.
    val response = body(view, "private fun emitResponse(")
    val nativeReply = response.substringAfter("if (nativeMode)").substringBefore("} else if")
    assertTrue(nativeReply.contains("nativeSink?.onReply(response)"))
    assertFalse(
      "replies must not depend on keyboard enablement",
      nativeReply.contains("nativeInputEnabled"),
    )
    assertTrue(
      "JS input stays read-only gated",
      response.substringAfter("} else if").contains("!readOnly"),
    )

    // Keyboard input is still refused while disabled: toolbar sends and every
    // callback of the native editor.
    assertTrue(body(view, "fun nativeSendText(").contains("!nativeInputEnabled"))
    val nativeMode = body(view, "fun enterNativeMode(")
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

  @Test
  fun oneChoreographerFrameDecodesOnceAndTeardownSettlesIt() {
    val view = viewSource()
    val frame = body(view, "private val applySnapshotFrame = Choreographer.FrameCallback ")
    assertTrue(frame.contains("snapshotFrames.frame(token)"))
    assertTrue(frame.contains("renderSnapshot()"))

    val schedule = body(view, "private fun scheduleSnapshot(")
    assertTrue(schedule.contains("snapshotFrames.request()"))
    assertTrue(schedule.contains("postFrameCallback("))

    val flush = body(view, "private fun flushScheduledSnapshot(")
    assertTrue(flush.contains("snapshotFrames.flush()"))
    assertTrue(flush.contains("removeFrameCallback("))
    assertTrue(flush.contains("renderSnapshot()"))
    assertTrue(body(view, "fun nativeWipe(").contains("flushScheduledSnapshot()"))
    assertTrue(body(view, "fun cleanup(").contains("flushScheduledSnapshot()"))
    assertTrue(body(view, "private fun destroyTerminal(").contains("cancelScheduledSnapshot()"))

    // A failed decode still ends the renderer and reports it to the owner.
    assertTrue(body(view, "private fun renderSnapshot(").contains("failNativeRenderer()"))
  }
}
