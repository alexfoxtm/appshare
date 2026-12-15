package expo.modules.t3terminal

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The snapshot frame lifecycle: a burst renders once with its final state,
 * and a callback that is already in flight can never render for, or consume,
 * the burst posted after it.
 */
class TerminalSnapshotSchedulerTest {
  /**
   * A frame queue that keeps every posted callback, because Choreographer may
   * dispatch one after the owner already withdrew it.
   */
  private class FakeFrames {
    private var nextId = 1
    private val callbacks = mutableMapOf<Int, () -> Unit>()
    private val pending = linkedSetOf<Int>()

    fun post(onFrame: () -> Unit): SnapshotFrameHandle {
      val id = nextId++
      callbacks[id] = onFrame
      pending += id
      return SnapshotFrameHandle { pending -= id }
    }

    fun pendingIds(): List<Int> = pending.toList()

    fun run(id: Int) {
      pending -= id
      callbacks.getValue(id)()
    }
  }

  private class Terminal {
    val frames = FakeFrames()
    val rendered = mutableListOf<String>()
    var state = ""
    val scheduler = TerminalSnapshotScheduler(frames::post) { rendered += state }

    fun feed(chunk: String) {
      state += chunk
      scheduler.schedule()
    }
  }

  @Test
  fun aBurstRendersOnceWithTheFinalState() {
    val terminal = Terminal()
    repeat(100) { terminal.feed("line $it\n") }
    val posted = terminal.frames.pendingIds().single()
    assertEquals(emptyList<String>(), terminal.rendered)

    terminal.frames.run(terminal.frames.pendingIds().single())
    assertEquals(listOf(terminal.state), terminal.rendered)
    assertFalse(terminal.scheduler.isPending)

    // The burst is spent: running the same callback again decodes nothing.
    terminal.frames.run(posted)
    assertEquals(1, terminal.rendered.size)
  }

  @Test
  fun aCancelledCallbackThatRunsBeforeTheNextBurstsCallbackAppliesNothing() {
    val terminal = Terminal()
    terminal.feed("first")
    val stale = terminal.frames.pendingIds().single()
    terminal.scheduler.cancel()
    assertTrue(terminal.frames.pendingIds().isEmpty())

    // The next burst posts its own callback while the old one is still out.
    terminal.feed("second")
    val fresh = terminal.frames.pendingIds().single()

    terminal.frames.run(stale)
    assertEquals(emptyList<String>(), terminal.rendered)
    assertTrue(terminal.scheduler.isPending)

    terminal.frames.run(fresh)
    assertEquals(listOf("firstsecond"), terminal.rendered)
    assertFalse(terminal.scheduler.isPending)
  }

  @Test
  fun aStaleCallbackDoesNotOrphanTheNewerFrame() {
    val terminal = Terminal()
    terminal.feed("first")
    val stale = terminal.frames.pendingIds().single()
    terminal.scheduler.cancel()
    terminal.feed("second")
    val fresh = terminal.frames.pendingIds().single()

    terminal.frames.run(stale)
    // Cancel must still withdraw the frame posted for the newer burst.
    terminal.scheduler.cancel()
    assertTrue(terminal.frames.pendingIds().isEmpty())
    terminal.frames.run(fresh)
    assertEquals(emptyList<String>(), terminal.rendered)
  }

  @Test
  fun flushRendersTheFinalStateOnceAndDropsTheCallback() {
    val terminal = Terminal()
    repeat(10) { terminal.feed("$it") }
    val posted = terminal.frames.pendingIds().single()

    terminal.scheduler.flush()
    assertEquals(listOf(terminal.state), terminal.rendered)
    assertTrue(terminal.frames.pendingIds().isEmpty())
    assertFalse(terminal.scheduler.isPending)

    // The callback was already posted when the owner tore down.
    terminal.frames.run(posted)
    assertEquals(1, terminal.rendered.size)
  }

  @Test
  fun cancelDropsTheBurstAndTheNextFeedPostsAgain() {
    val terminal = Terminal()
    terminal.feed("gone")
    val posted = terminal.frames.pendingIds().single()
    terminal.scheduler.cancel()

    terminal.frames.run(posted)
    assertEquals(emptyList<String>(), terminal.rendered)

    terminal.feed("next")
    terminal.frames.run(terminal.frames.pendingIds().single())
    assertEquals(listOf("gonenext"), terminal.rendered)
  }
}
