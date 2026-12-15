package expo.modules.t3terminal

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The snapshot coalescer: a burst of output becomes one decode of the final
 * state, a failed or torn-down burst never decodes late, and a posted callback
 * can never consume the next burst.
 */
class TerminalSnapshotCoalescerTest {
  /**
   * Drives the coalescer the way the view does: feeds update the terminal
   * state, and the one posted frame reads whatever state is current when it
   * runs. A failed decode tears the renderer down, as the view's does.
   */
  private class FrameLoop {
    private val coalescer = TerminalSnapshotCoalescer()
    val decoded = mutableListOf<String>()
    var state = ""
      private set
    var postedToken = 0L
      private set
    var failNextDecode = false

    val isPending: Boolean get() = coalescer.isPending

    fun feed(chunk: String) {
      state += chunk
      postedToken = coalescer.request() ?: postedToken
    }

    fun frame(token: Long = postedToken) {
      if (!coalescer.frame(token)) return
      postedToken = 0L
      decode()
    }

    fun flush() {
      if (!coalescer.flush()) return
      postedToken = 0L
      decode()
    }

    fun cancel() {
      coalescer.cancel()
      postedToken = 0L
    }

    private fun decode() {
      if (failNextDecode) {
        failNextDecode = false
        // The failure path destroys the renderer, whose teardown cancels the frame.
        cancel()
        return
      }
      decoded += state
    }
  }

  @Test
  fun manyFeedsInOneFrameDecodeOnceWithTheFinalState() {
    val loop = FrameLoop()
    repeat(100) { loop.feed("line $it\n") }
    assertEquals(emptyList<String>(), loop.decoded)
    loop.frame()
    assertEquals(1, loop.decoded.size)
    assertEquals(loop.state, loop.decoded.single())
    assertTrue(loop.decoded.single().endsWith("line 99\n"))
    // The burst is spent: a second run of the same callback decodes nothing.
    loop.frame()
    assertEquals(1, loop.decoded.size)
    assertFalse(loop.isPending)
  }

  @Test
  fun feedsAfterAFrameStartANewBurst() {
    val loop = FrameLoop()
    loop.feed("a")
    loop.frame()
    loop.feed("b")
    loop.feed("c")
    loop.frame()
    assertEquals(listOf("a", "abc"), loop.decoded)
  }

  @Test
  fun aFailedDecodeEndsTheBurstAndTheNextFeedRecovers() {
    val loop = FrameLoop()
    loop.feed("broken")
    loop.failNextDecode = true
    loop.frame()
    assertEquals(emptyList<String>(), loop.decoded)
    assertFalse(loop.isPending)
    loop.feed(" fixed")
    loop.frame()
    assertEquals(listOf("broken fixed"), loop.decoded)
  }

  @Test
  fun flushOnTeardownDecodesTheFinalStateOnce() {
    val loop = FrameLoop()
    repeat(10) { loop.feed("$it") }
    loop.flush()
    assertEquals(listOf(loop.state), loop.decoded)
    assertFalse(loop.isPending)
    // The callback was already posted when the owner tore down: it applies nothing.
    loop.frame()
    assertEquals(1, loop.decoded.size)
  }

  @Test
  fun cancelOnTeardownDropsThePendingDecode() {
    val loop = FrameLoop()
    loop.feed("gone")
    loop.cancel()
    loop.frame()
    assertEquals(emptyList<String>(), loop.decoded)
    loop.feed("next")
    loop.frame()
    assertEquals(listOf("gonenext"), loop.decoded)
  }

  @Test
  fun oneFrameIsOwedUntilItRuns() {
    val coalescer = TerminalSnapshotCoalescer()
    assertFalse(coalescer.isPending)
    val token = coalescer.request()!!
    assertTrue(coalescer.isPending)
    repeat(10) { assertNull(coalescer.request()) }
    assertTrue(coalescer.frame(token))
    assertFalse(coalescer.frame(token))
    assertFalse(coalescer.isPending)
  }

  @Test
  fun aStaleCallbackNeverConsumesTheNextBurst() {
    val coalescer = TerminalSnapshotCoalescer()
    val stale = coalescer.request()!!
    coalescer.cancel()
    val next = coalescer.request()!!
    assertNotEquals(stale, next)
    assertFalse(coalescer.frame(stale))
    assertTrue(coalescer.frame(next))
  }
}
