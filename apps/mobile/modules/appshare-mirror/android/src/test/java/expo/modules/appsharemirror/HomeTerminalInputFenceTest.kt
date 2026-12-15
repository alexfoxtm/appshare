package expo.modules.appsharemirror

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class HomeTerminalInputFenceTest {
  @Test
  fun theBridgeMustNameTheResumedPresentation() {
    val fence = HomeTerminalInputFence()
    val original = fence.snapshot().generation
    assertTrue(fence.allowsToolbar(null))
    assertTrue(fence.allowsToolbar(original))
    fence.setActive(false)
    assertFalse(fence.allowsToolbar(original))
    val resumed = fence.setActive(true).generation
    assertFalse(fence.allowsToolbar(null))
    assertFalse(fence.allowsToolbar(original))
    assertTrue(fence.allowsToolbar(resumed))
  }

  @Test
  fun anOldQueuedInputNeverAdoptsTheResumedPresentation() = runBlocking {
    val fence = HomeTerminalInputFence()
    val old = fence.snapshot().generation
    assertTrue(fence.allows(old))
    val suspension = fence.setActive(false)
    assertEquals(suspension, fence.setActive(false))
    assertFalse(fence.allows(suspension.generation))
    val resumed = fence.setActive(true)
    assertFalse(fence.allows(old))

    val committed = mutableListOf<Int>()
    fence.sendChunks(byteArrayOf(4, 5), old, 1) { _, _ ->
      error("A queued input reached a newer presentation")
    }
    fence.sendChunks(byteArrayOf(7, 9), resumed.generation, 1) { bytes, authorize ->
      assertTrue(authorize())
      committed += bytes.single().toInt()
      true
    }
    assertEquals(listOf(7, 9), committed)
  }

  @Test
  fun aDequeuedInputCannotCommitAfterSuspendOrFastResume() = runBlocking {
    val fence = HomeTerminalInputFence()
    val old = fence.snapshot().generation
    var attempted = 0
    fence.sendChunks(byteArrayOf(1, 2, 3), old, 1) { _, authorize ->
      attempted += 1
      // The frame is built and waiting for the transport's commit check.
      fence.setActive(false)
      assertFalse(authorize())
      fence.setActive(true)
      assertFalse(authorize())
      false
    }
    assertEquals(1, attempted)
  }

  @Test
  fun aLaterChunkIsNotAdmittedAfterTheFirstWasCommitted() = runBlocking {
    val fence = HomeTerminalInputFence()
    val generation = fence.snapshot().generation
    val committed = mutableListOf<Int>()
    fence.sendChunks(byteArrayOf(1, 2, 3), generation, 1) { bytes, authorize ->
      assertTrue(authorize())
      committed += bytes.single().toInt()
      fence.setActive(false)
      true
    }
    assertEquals(listOf(1), committed)
  }
}
