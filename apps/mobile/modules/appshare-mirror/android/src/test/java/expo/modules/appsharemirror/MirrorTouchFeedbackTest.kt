package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Touch feedback marks: what is drawn, where, and for how long. No view and
 * no clock of its own: every event carries its time, like a frame would.
 */
class MirrorTouchFeedbackTest {
  private fun at(x: Double, y: Double) = MirrorGeometry.Point(x, y)

  @Test
  fun aTapDrawsOneRippleOnlyForItsLength() {
    val feedback = MirrorTouchFeedback()
    feedback.tap(at(10.0, 20.0), now = 1_000)

    assertEquals(1, feedback.ripples.size)
    assertEquals(MirrorTouchFeedback.ClickKind.PRIMARY, feedback.ripples[0].kind)
    assertEquals(at(10.0, 20.0), feedback.ripples[0].at)
    assertTrue(feedback.isActive)

    feedback.tick(1_479)
    assertEquals(1, feedback.ripples.size)
    feedback.tick(1_480)
    assertTrue(feedback.ripples.isEmpty())
    // Expired means idle: the overlay has no reason to draw another frame.
    assertFalse(feedback.isActive)
  }

  @Test
  fun aSecondaryTapIsDistinctAndItsSecondRippleStartsLater() {
    val feedback = MirrorTouchFeedback()
    feedback.secondaryTap(at(5.0, 6.0), now = 1_000)

    assertEquals(2, feedback.ripples.size)
    assertTrue(feedback.ripples.all { it.kind == MirrorTouchFeedback.ClickKind.SECONDARY })
    assertEquals(1_000L, feedback.ripples[0].start)
    assertEquals(1_000 + feedback.secondaryDelay, feedback.ripples[1].start)

    // The trailing ripple keeps it alive past the first one's end.
    feedback.tick(1_480)
    assertEquals(1, feedback.ripples.size)
    feedback.tick(1_570)
    assertFalse(feedback.isActive)
  }

  @Test
  fun aHoldRingFollowsTheFingerTightensOnDragAndFadesAfterRelease() {
    val feedback = MirrorTouchFeedback()
    feedback.beginHold(at(10.0, 10.0), now = 100)
    val hold = feedback.holds.single()
    assertEquals(at(10.0, 10.0), hold.at)
    assertNull(hold.dragAt)

    feedback.moveHold(at(30.0, 40.0))
    assertEquals(at(30.0, 40.0), hold.at)

    feedback.beginDrag(now = 200)
    assertEquals(200L, hold.dragAt)
    // A later drag sample does not restart the tighten.
    feedback.beginDrag(now = 260)
    assertEquals(200L, hold.dragAt)

    feedback.endHold(now = 300)
    assertEquals(300L, hold.endAt)
    feedback.tick(300 + feedback.holdFade - 1)
    assertTrue(feedback.holds.isNotEmpty())
    feedback.tick(300 + feedback.holdFade)
    assertFalse(feedback.isActive)
  }

  @Test
  fun aSecondHoldEndsTheFirstAndTheNewestOwnsMoveAndDrag() {
    val feedback = MirrorTouchFeedback()
    feedback.beginHold(at(1.0, 1.0), now = 0)
    feedback.beginHold(at(2.0, 2.0), now = 100)

    assertEquals(100L, feedback.holds[0].endAt)
    feedback.moveHold(at(9.0, 9.0))
    feedback.beginDrag(now = 150)
    assertEquals(at(9.0, 9.0), feedback.holds[1].at)
    assertEquals(150L, feedback.holds[1].dragAt)
    assertNull(feedback.holds[0].dragAt)
  }

  @Test
  fun moveAndDragWithoutAHoldDrawNothing() {
    val feedback = MirrorTouchFeedback()
    feedback.beginDrag(now = 10)
    feedback.moveHold(at(4.0, 4.0))
    feedback.endHold(now = 20)

    assertFalse(feedback.isActive)
  }

  @Test
  fun clearDropsEveryMarkAtOnce() {
    val feedback = MirrorTouchFeedback()
    feedback.tap(at(1.0, 1.0), now = 0)
    feedback.beginHold(at(2.0, 2.0), now = 0)
    feedback.beginDrag(now = 50)
    feedback.clear()

    assertFalse(feedback.isActive)
    assertTrue(feedback.ripples.isEmpty())
    assertTrue(feedback.holds.isEmpty())
  }

  @Test
  fun reducedMotionKeepsABriefStaticMarkAndDropsTheSecondRipple() {
    val feedback = MirrorTouchFeedback(animationsEnabled = false)
    assertTrue(feedback.rippleLength < MirrorTouchFeedback().rippleLength)
    assertEquals(0L, feedback.holdFade)

    feedback.secondaryTap(at(1.0, 1.0), now = 0)
    assertEquals(1, feedback.ripples.size)
    feedback.tick(feedback.rippleLength)
    assertFalse(feedback.isActive)

    // A released ring goes without a fade window.
    feedback.beginHold(at(2.0, 2.0), now = 10)
    feedback.endHold(now = 20)
    feedback.tick(20)
    assertFalse(feedback.isActive)
  }
}
