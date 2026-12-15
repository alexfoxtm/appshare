package expo.modules.appsharemirror

import kotlinx.coroutines.channels.Channel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * A resize is a latest-wins fact: under slow writes + repeated layout changes
 * bursts must never fill the 32-entry outbound channel and push the next
 * input or VT reply into the fatal overflow path.
 */
class HomeTerminalResizeCoalescerTest {
  private fun size(columns: Int, rows: Int) = HomeTerminalProtocol.Size(columns, rows)

  @Test
  fun burstUnderBlockedChannelKeepsOneQueuedAndFinalWins() {
    val coalescer = HomeTerminalResizeCoalescer()
    // One resize slot, permanently blocked: the first enqueue sticks, the
    // channel below never drains while the burst runs.
    val channel = Channel<HomeTerminalProtocol.Size>(capacity = 1)
    var overflow = 0
    fun tryEnqueue(next: HomeTerminalProtocol.Size): Boolean {
      val result = channel.trySend(next)
      if (result.isFailure) overflow += 1
      return result.isSuccess
    }

    val total = 200
    repeat(total) { index ->
      // Sizes stay in the valid 2..360 x 2..120 grid.
      val next = size(80 + (index % 40), 24 + (index % 20))
      coalescer.offer(next, ::tryEnqueue)
    }

    // Exactly one resize notification is queued; everything newer collapsed
    // into the single replaceable pending slot.
    var queued = 0
    var drained: HomeTerminalProtocol.Size? = null
    while (true) {
      val got = channel.tryReceive().getOrNull() ?: break
      queued += 1
      drained = got
    }
    assertEquals(1, queued)
    assertTrue(coalescer.queuedForTest)
    // Only the first enqueue could fail never: after it sticks, offers must
    // suppress further sends instead of hammering the full channel.
    assertEquals(0, overflow)

    val pending = coalescer.pendingForTest
    val final = size(80 + ((total - 1) % 40), 24 + ((total - 1) % 20))
    assertEquals(final, pending)

    // The writer folds the pending latest into this single write: the host
    // lands on the final grid with no second frame outstanding.
    val sent = coalescer.consume(checkNotNull(drained))
    assertEquals(final, sent)
    assertFalse(coalescer.queuedForTest)
    assertEquals(null, coalescer.pendingForTest)

    // With the slot free, a later resize queues at once.
    val later = size(120, 40)
    assertTrue(coalescer.offer(later, ::tryEnqueue))
    assertTrue(coalescer.queuedForTest)
    assertEquals(later, channel.tryReceive().getOrNull())
  }

  @Test
  fun fullChannelKeepsNewestPendingForNextDrain() {
    val coalescer = HomeTerminalResizeCoalescer()
    // tryEnqueue always fails: the outbound channel is full of input/reply
    // frames while the writer is stuck in a slow send.
    var attempts = 0
    val failing: (HomeTerminalProtocol.Size) -> Boolean = {
      attempts += 1
      false
    }
    val sizes = listOf(size(80, 24), size(100, 30), size(120, 40))
    for (next in sizes) coalescer.offer(next, failing)

    assertEquals(sizes.size, attempts)
    assertFalse(coalescer.queuedForTest)
    assertEquals(sizes.last(), coalescer.pendingForTest)

    // The next drain sends the newest only.
    val sent = mutableListOf<HomeTerminalProtocol.Size>()
    assertTrue(coalescer.flush { next ->
      sent.add(next)
      true
    })
    assertEquals(listOf(sizes.last()), sent)
    assertTrue(coalescer.queuedForTest)
    assertEquals(null, coalescer.pendingForTest)
  }

  @Test
  fun preReadyStagesReplaceAndFlushSendsLatestOnce() {
    val coalescer = HomeTerminalResizeCoalescer()
    coalescer.stage(size(80, 24))
    coalescer.stage(size(100, 30))
    assertEquals(size(100, 30), coalescer.pendingForTest)

    val sent = mutableListOf<HomeTerminalProtocol.Size>()
    assertTrue(coalescer.flush { next ->
      sent.add(next)
      true
    })
    assertEquals(listOf(size(100, 30)), sent)
    // A repeat flush with nothing pending keeps the queued flag, sends nothing.
    assertTrue(coalescer.flush(sent::add))
    assertEquals(1, sent.size)
  }
}
