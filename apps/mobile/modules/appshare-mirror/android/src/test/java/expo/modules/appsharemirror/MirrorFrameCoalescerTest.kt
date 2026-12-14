package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The frame coalescer: a burst of samples becomes one apply of the newest
 * state, a cancelled burst applies nothing, and a callback that was already
 * posted can never apply after its burst was cancelled or superseded.
 */
class MirrorFrameCoalescerTest {
  /**
   * Drives the coalescer the way the view does: a sample updates the model
   * and keeps the token of the one scheduled frame; the callback carries the
   * token it was posted with, not whatever is current when it runs.
   */
  private class FrameLoop<T : Any>(private val coalescer: MirrorFrameCoalescer<T>) {
    val applied = mutableListOf<T>()
    var scheduledToken = 0L
      private set

    fun sample(value: T) {
      val token = coalescer.offer(value)
      if (token != null) scheduledToken = token
    }

    fun frame(postedToken: Long = scheduledToken) {
      val value = coalescer.frame(postedToken) ?: return
      applied += value
      scheduledToken = 0L
    }

    fun cancel() {
      coalescer.cancel()
      scheduledToken = 0L
    }
  }

  @Test
  fun manySamplesInOneFrameApplyOnceWithTheFinalState() {
    val loop = FrameLoop(MirrorFrameCoalescer<Int>())
    repeat(100) { loop.sample(it) }
    assertEquals(emptyList<Int>(), loop.applied)
    loop.frame()
    assertEquals(listOf(99), loop.applied)
    // The burst is spent: another callback for it applies nothing.
    loop.frame()
    assertEquals(listOf(99), loop.applied)
  }

  @Test
  fun samplesAfterAFrameStartANewBurst() {
    val loop = FrameLoop(MirrorFrameCoalescer<Int>())
    loop.sample(1)
    loop.frame()
    loop.sample(2)
    loop.sample(3)
    loop.frame()
    assertEquals(listOf(1, 3), loop.applied)
  }

  @Test
  fun cancelDropsThePendingApply() {
    val loop = FrameLoop(MirrorFrameCoalescer<Int>())
    loop.sample(1)
    loop.cancel()
    loop.frame()
    assertEquals(emptyList<Int>(), loop.applied)
  }

  @Test
  fun anAlreadyPostedCallbackNeverAppliesAfterCancel() {
    val loop = FrameLoop(MirrorFrameCoalescer<Int>())
    loop.sample(1)
    val posted = loop.scheduledToken
    loop.cancel()
    // The callback was already in the queue when the stroke ended.
    loop.frame(posted)
    assertEquals(emptyList<Int>(), loop.applied)
  }

  @Test
  fun aStaleCallbackDoesNotApplyTheNextBurst() {
    val loop = FrameLoop(MirrorFrameCoalescer<Int>())
    loop.sample(1)
    val stale = loop.scheduledToken
    loop.cancel()
    loop.sample(2)
    loop.frame(stale)
    assertEquals(emptyList<Int>(), loop.applied)
    loop.frame()
    assertEquals(listOf(2), loop.applied)
  }

  @Test
  fun aTokenAppliesAtMostOnce() {
    val coalescer = MirrorFrameCoalescer<Int>()
    val token = coalescer.offer(7)!!
    assertEquals(7, coalescer.frame(token))
    assertNull(coalescer.frame(token))
    assertFalse(coalescer.isPending)
  }

  @Test
  fun offerKeepsOneFramePending() {
    val coalescer = MirrorFrameCoalescer<Int>()
    assertFalse(coalescer.isPending)
    val first = coalescer.offer(1)!!
    assertTrue(coalescer.isPending)
    repeat(10) { assertNull(coalescer.offer(it + 2)) }
    assertEquals(11, coalescer.frame(first))
    assertFalse(coalescer.isPending)
  }

  @Test
  fun tokensAreNotReusedAcrossBursts() {
    val coalescer = MirrorFrameCoalescer<Int>()
    val first = coalescer.offer(1)!!
    coalescer.frame(first)
    val second = coalescer.offer(2)!!
    assertNotEquals(first, second)
  }

  @Test
  fun cancelAfterAFrameDoesNotBlockTheNextBurst() {
    val coalescer = MirrorFrameCoalescer<Int>()
    val token = coalescer.offer(1)!!
    assertEquals(1, coalescer.frame(token))
    coalescer.cancel()
    assertNull(coalescer.frame(token))
    val next = coalescer.offer(2)!!
    assertEquals(2, coalescer.frame(next))
  }
}
