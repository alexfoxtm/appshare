package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The mode-change fence: queued edges of the old mode are dropped, and a
 * button that already reached the wire gets exactly one up, under the press
 * it was delivered with.
 */
class MirrorInputFenceTest {
  private val fence = MirrorInputFence<String>()

  private fun down(key: String, press: String) =
    fence.submit(MirrorInputFence.Kind.DOWN, key, press)

  private fun up(key: String, press: String) =
    fence.submit(MirrorInputFence.Kind.UP, key, press)

  @Test
  fun modeChangeDropsQueuedEdgesAndReleasesTheDeliveredPress() {
    val pressDown = down("leftUp", "press-A")
    val move = fence.submit(MirrorInputFence.Kind.OTHER)
    assertTrue(fence.admits(pressDown))
    fence.delivered(pressDown)
    assertTrue(fence.admits(move))

    assertEquals(listOf("leftUp" to "press-A"), fence.modeChanged())
    assertFalse("a queued edge of the old mode never lands", fence.admits(move))
    assertEquals("one up per press, never two", emptyList<Pair<String, String>>(), fence.modeChanged())

    val release = fence.releaseTicket("leftUp", "press-A")
    assertTrue(fence.admits(release))
    assertFalse("the fence owns the release", fence.admits(up("leftUp", "press-A")))
    fence.delivered(release)
    assertFalse("the press is balanced now", fence.admits(up("leftUp", "press-A")))
    assertTrue("a new mode may press again", fence.admits(down("leftUp", "press-B")))
  }

  @Test
  fun modeChangeBeforeDeliveryDropsThePressAndOwesNoUp() {
    val pressDown = down("leftUp", "press-A")
    assertEquals(emptyList<Pair<String, String>>(), fence.modeChanged())
    assertFalse("an undelivered down is discarded", fence.admits(pressDown))
    assertFalse("its up is discarded with it", fence.admits(up("leftUp", "press-A")))
  }

  @Test
  fun eachHeldButtonGetsExactlyOneUp() {
    val left = down("leftUp", "left")
    val right = down("rightUp", "right")
    fence.delivered(left)
    fence.delivered(right)
    assertEquals(listOf("leftUp" to "left", "rightUp" to "right"), fence.modeChanged())
    assertTrue(fence.admits(fence.releaseTicket("leftUp", "left")))
    assertTrue(fence.admits(fence.releaseTicket("rightUp", "right")))
    assertEquals(emptyList<Pair<String, String>>(), fence.modeChanged())
  }

  @Test
  fun aNewConnectionForgetsEveryDebt() {
    val pressDown = down("leftUp", "press-A")
    fence.delivered(pressDown)
    fence.reset()
    assertEquals(emptyList<Pair<String, String>>(), fence.modeChanged())
    assertFalse(fence.admits(up("leftUp", "press-A")))
  }
}
