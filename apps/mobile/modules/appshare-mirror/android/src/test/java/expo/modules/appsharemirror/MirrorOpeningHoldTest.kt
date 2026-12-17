package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The one-frame hold of a replaced picture: admitted only for the same live
 * connection with a presented frame, one frame and one deadline, and released
 * by every way an opening can end. The same vectors as the iOS
 * MirrorOpeningHoldProbe.
 */
class MirrorOpeningHoldTest {
  @Test
  fun `admits only a same-owner replacement with a frame`() {
    assertTrue(MirrorOpeningHold.admits(hadFrame = true, ingressOwner = 7, displayOwner = 7))
    assertFalse("a first start has no picture to hold", MirrorOpeningHold.admits(true, 7, null))
    assertFalse("another Mac's owner is never inherited", MirrorOpeningHold.admits(true, 7, 8))
    assertFalse("nothing to hold without a frame", MirrorOpeningHold.admits(false, 7, 7))
    assertFalse("no ingress is no opening", MirrorOpeningHold.admits(true, null, 7))
  }

  @Test
  fun `one hold at a time and the deadline only shortens`() {
    val hold = MirrorOpeningHold()
    assertTrue(hold.begin(owner = 7, remainingNanos = 60))
    assertTrue(hold.isHolding)
    assertFalse("a repeat never starts a second hold", hold.begin(owner = 7, remainingNanos = 60))
    assertFalse("nor replaces the owner while holding", hold.begin(owner = 9, remainingNanos = 60))
    assertEquals(MirrorOpeningHold.Decision.HOLD, hold.keep(ingressOwner = 7, remainingNanos = 50))
    assertEquals(MirrorOpeningHold.Decision.HOLD, hold.keep(ingressOwner = 7, remainingNanos = 40))
    assertEquals(MirrorOpeningHold.Decision.HOLD, hold.keep(ingressOwner = 7, remainingNanos = 1))
    assertEquals(MirrorOpeningHold.Decision.RELEASE, hold.keep(ingressOwner = 7, remainingNanos = 0))
    assertFalse(hold.isHolding)
  }

  @Test
  fun `every way an opening ends badly releases the one frame`() {
    fun held(): MirrorOpeningHold = MirrorOpeningHold().apply {
      assertTrue(begin(owner = 7, remainingNanos = 60))
    }

    assertEquals(MirrorOpeningHold.Decision.RELEASE, held().keep(ingressOwner = null, remainingNanos = 30))
    assertEquals(MirrorOpeningHold.Decision.RELEASE, held().keep(ingressOwner = 8, remainingNanos = 30))

    val ended = held()
    assertEquals(MirrorOpeningHold.Decision.RELEASE, ended.release())
    assertEquals("a second release is a no-op", MirrorOpeningHold.Decision.IDLE, ended.release())
    assertFalse(ended.isHolding)

    val drawn = held()
    assertEquals(MirrorOpeningHold.Decision.RELEASE, drawn.drawn())
    assertEquals("a second drawn is a no-op", MirrorOpeningHold.Decision.IDLE, drawn.drawn())

    // A release with no hold can never clear a live picture.
    val idle = MirrorOpeningHold()
    assertEquals(MirrorOpeningHold.Decision.IDLE, idle.keep(ingressOwner = 7, remainingNanos = 30))
    assertEquals(MirrorOpeningHold.Decision.IDLE, idle.release())
  }

  @Test
  fun `a passed deadline holds nothing and a fresh hold works after it`() {
    val expired = MirrorOpeningHold()
    assertFalse(expired.begin(owner = 7, remainingNanos = 0))
    assertFalse(expired.begin(owner = 7, remainingNanos = -5))
    assertTrue(expired.begin(owner = 7, remainingNanos = 2))
    assertEquals(MirrorOpeningHold.Decision.HOLD, expired.keep(ingressOwner = 7, remainingNanos = 2))
  }
}
