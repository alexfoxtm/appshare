package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The relative pointer over one picture: travel, modest acceleration,
 * clamping, cursor persistence and button balance. Pure: no view, no lease.
 */
class MirrorTrackpadTest {
  private val picture = MirrorGeometry.Size(100.0, 100.0)

  private fun point(x: Double, y: Double) = MirrorGeometry.Point(x, y)

  private fun actions(events: List<MirrorTrackpadEvent>): List<String> =
    events.mapNotNull { (it as? MirrorTrackpadEvent.Pointer)?.action }

  private fun pointers(events: List<MirrorTrackpadEvent>): List<MirrorTrackpadEvent.Pointer> =
    events.filterIsInstance<MirrorTrackpadEvent.Pointer>()

  @Test
  fun hardwarePointerDropsSupersededOrUnauthorizedSamples() {
    val mouse = MirrorHardwarePointer<Any>()
    val grant = Any()
    val at = point(0.25, 0.5)
    val to = point(0.5, 0.375)
    fun hover(raw: MirrorGeometry.Point = at) = mouse.sample(grant, true, true, raw, picture)
    hover()
    hover(to)
    assertEquals(to, mouse.take(grant, true))
    assertEquals(null, mouse.take(grant, true))
    hover()
    hover(point(0.25, -0.1))
    assertEquals(null, mouse.take(grant, true))
    hover()
    assertEquals(null, mouse.take(Any(), true))
    hover()
    assertEquals(null, mouse.take(grant, false))
    hover()
    mouse.cancel()
    assertEquals(null, mouse.take(grant, true))
    mouse.sample(grant, true, false, at, picture)
    assertEquals(null, mouse.take(grant, true))
    assertTrue(mouse.sample(null, true, true, at, picture, secondary = true).isEmpty())
    assertTrue(mouse.sample(grant, false, true, at, picture, wheelEnd = to).isEmpty())
    assertEquals(
      listOf(MirrorTrackpadEvent.Pointer("rightDown", at), MirrorTrackpadEvent.Pointer("rightUp", at)),
      mouse.sample(grant, true, false, at, picture, secondary = true),
    )
    hover()
    assertEquals(
      listOf(MirrorTrackpadEvent.Scroll(at.x, at.y, 0.25, -0.125)),
      mouse.sample(grant, true, false, at, picture, wheelEnd = to),
    )
    assertEquals(null, mouse.take(grant, true))
  }

  @Test
  fun seedsOnceFromTheFirstValidPointAndKeepsItAcrossLifts() {
    val trackpad = MirrorTrackpadInterpreter()
    trackpad.begin(point(0.5, 0.5), picture, 0.0)
    val tap = trackpad.end(point(0.5, 0.5), picture, 0.1)
    assertEquals(listOf("leftDown", "leftUp"), actions(tap))
    assertEquals(point(0.5, 0.5), pointers(tap).first().fraction)

    // A later stroke far away does not jump the cursor: the last valid point wins.
    trackpad.begin(point(0.1, 0.1), picture, 2.0)
    val second = trackpad.end(point(0.1, 0.1), picture, 2.1)
    assertEquals(point(0.5, 0.5), pointers(second).first().fraction)
  }

  @Test
  fun travelIsModestAndGrowsWithSpeed() {
    val slow = MirrorTrackpadInterpreter()
    slow.begin(point(0.5, 0.5), picture, 0.0)
    slow.move(point(0.6, 0.5), picture, 1.0)
    val slowTravel = slow.cursor!!.x - 0.5

    val fast = MirrorTrackpadInterpreter()
    fast.begin(point(0.5, 0.5), picture, 0.0)
    fast.move(point(0.6, 0.5), picture, 0.01)
    val fastTravel = fast.cursor!!.x - 0.5

    // At least 1:1 travel, never more than the modest ceiling, and faster goes farther.
    assertTrue(slowTravel >= 0.1)
    assertTrue(slowTravel <= 0.1 * MirrorTrackpadInterpreter.TRAVEL * MirrorTrackpadInterpreter.MAX_ACCELERATION)
    assertTrue(fastTravel > slowTravel)
  }

  @Test
  fun clampsToTheLastInteriorPixel() {
    val trackpad = MirrorTrackpadInterpreter()
    trackpad.begin(point(0.5, 0.5), picture, 0.0)
    trackpad.move(point(50.0, 50.0), picture, 1.0)
    // 100 pixels: the last interior fraction is (100 - 0.5) / 100.
    assertEquals(0.995, trackpad.cursor!!.x, 1e-9)
    assertEquals(0.995, trackpad.cursor!!.y, 1e-9)
    trackpad.move(point(-50.0, -50.0), picture, 2.0)
    assertEquals(0.0, trackpad.cursor!!.x, 1e-9)
    assertEquals(0.0, trackpad.cursor!!.y, 1e-9)
  }

  @Test
  fun holdIsADragWithExactlyOneRelease() {
    val trackpad = MirrorTrackpadInterpreter()
    trackpad.begin(point(0.5, 0.5), picture, 0.0)
    assertEquals(listOf("leftDown"), actions(trackpad.hold(picture)))
    assertEquals(listOf("move"), actions(trackpad.move(point(0.6, 0.5), picture, 1.0)))
    assertEquals(listOf("leftUp"), actions(trackpad.end(point(0.6, 0.5), picture, 1.1)))
    // Nothing is owed after the release.
    assertTrue(trackpad.cancel().isEmpty())
  }

  @Test
  fun cancelDuringADragBalancesOnce() {
    val trackpad = MirrorTrackpadInterpreter()
    trackpad.begin(point(0.5, 0.5), picture, 0.0)
    trackpad.hold(picture)
    assertEquals(listOf("leftUp"), actions(trackpad.cancel()))
    assertTrue(trackpad.cancel().isEmpty())
  }

  @Test
  fun aSecondFingerBalancesADragAndScrolls() {
    val trackpad = MirrorTrackpadInterpreter()
    trackpad.begin(point(0.5, 0.5), picture, 0.0)
    trackpad.hold(picture)
    assertEquals(
      listOf("leftUp"),
      actions(trackpad.secondDown(point(0.5, 0.5), point(0.5, 0.5), picture, 0.6)),
    )
    val scroll =
      trackpad.secondMove(point(0.55, 0.5), point(0.55, 0.5)).first() as MirrorTrackpadEvent.Scroll
    assertEquals(0.05, scroll.dx, 1e-9)
    assertEquals(0.0, scroll.dy, 1e-9)
    // The scroll is anchored on the cursor, not on the fingers.
    assertEquals(0.5, scroll.x, 1e-9)
    assertEquals(0.5, scroll.y, 1e-9)
  }

  @Test
  fun twoFingerTapIsTheSecondaryClick() {
    val trackpad = MirrorTrackpadInterpreter()
    trackpad.begin(point(0.4, 0.4), picture, 0.0)
    trackpad.secondDown(point(0.55, 0.5), point(0.65, 0.5), picture, 0.1)
    trackpad.partialLift()
    val events = trackpad.end(point(0.5, 0.5), picture, 0.2)
    assertEquals(listOf("rightDown", "rightUp"), actions(events))
    assertEquals(point(0.4, 0.4), pointers(events).first().fraction)
  }

  @Test
  fun aMovingTwoFingerStrokeIsNeverAClick() {
    val trackpad = MirrorTrackpadInterpreter()
    trackpad.begin(point(0.4, 0.4), picture, 0.0)
    trackpad.secondDown(point(0.55, 0.5), point(0.65, 0.5), picture, 0.1)
    trackpad.secondMove(point(0.6, 0.5), point(0.7, 0.5))
    assertTrue(actions(trackpad.end(point(0.5, 0.5), picture, 0.2)).isEmpty())
  }

  @Test
  fun everyDownIsBalancedByExactlyOneUp() {
    val trackpad = MirrorTrackpadInterpreter()
    val sent = mutableListOf<String>()
    sent += actions(trackpad.begin(point(0.5, 0.5), picture, 0.0))
    sent += actions(trackpad.hold(picture))
    sent += actions(trackpad.move(point(0.55, 0.5), picture, 1.0))
    sent += actions(trackpad.secondDown(point(0.5, 0.5), point(0.5, 0.5), picture, 1.1))
    sent += actions(trackpad.secondMove(point(0.45, 0.6), point(0.55, 0.6)))
    sent += actions(trackpad.end(point(0.5, 0.6), picture, 1.2))
    assertEquals(sent.count { it == "leftDown" }, sent.count { it == "leftUp" })
  }

  @Test
  fun oneFingerSmallSamplesThatSumPastTheSlopAreNotATap() {
    val trackpad = MirrorTrackpadInterpreter()
    trackpad.begin(point(0.5, 0.5), picture, 0.0)
    val step = MirrorTrackpadInterpreter.TAP_SLOP * 0.6
    repeat(3) { index ->
      trackpad.move(point(0.5 + step * (index + 1), 0.5), picture, index + 1.0)
    }
    // Every sample is under the slop; the whole travel from the start is not.
    assertTrue(actions(trackpad.end(point(0.5 + step * 3, 0.5), picture, 5.0)).isEmpty())
  }

  @Test
  fun twoFingersDriftingApartSumPastTheSlop() {
    val trackpad = MirrorTrackpadInterpreter()
    trackpad.begin(point(0.5, 0.5), picture, 0.0)
    trackpad.secondDown(point(0.4, 0.5), point(0.6, 0.5), picture, 0.1)
    val step = MirrorTrackpadInterpreter.TAP_SLOP * 0.6
    // Opposite drifts keep the midpoint still while each finger travels.
    repeat(3) { index ->
      val drift = step * (index + 1)
      trackpad.secondMove(point(0.4 - drift, 0.5), point(0.6 + drift, 0.5))
    }
    trackpad.partialLift()
    assertTrue(actions(trackpad.end(point(0.5, 0.5), picture, 0.2)).isEmpty())
  }

  @Test
  fun aLiftDisplacedBeyondTheSlopIsNotATap() {
    val trackpad = MirrorTrackpadInterpreter()
    trackpad.begin(point(0.5, 0.5), picture, 0.0)
    // No MOVE at all: the only sample after the down is the up itself.
    val events = trackpad.end(point(0.5 + MirrorTrackpadInterpreter.TAP_SLOP * 2, 0.5), picture, 0.1)
    assertTrue(actions(events).isEmpty())
  }

  @Test
  fun aSecondFingerAfterAConfirmedDragIsNotASecondaryClick() {
    val trackpad = MirrorTrackpadInterpreter()
    trackpad.begin(point(0.4, 0.4), picture, 0.0)
    trackpad.hold(picture)
    trackpad.secondDown(point(0.5, 0.5), point(0.6, 0.5), picture, 0.6)
    trackpad.partialLift()
    assertTrue(actions(trackpad.end(point(0.5, 0.5), picture, 0.7)).isEmpty())
  }

  @Test
  fun aSecondFingerAfterConfirmedSlopIsNotASecondaryClick() {
    val trackpad = MirrorTrackpadInterpreter()
    trackpad.begin(point(0.4, 0.4), picture, 0.0)
    trackpad.move(point(0.4 + MirrorTrackpadInterpreter.TAP_SLOP * 2, 0.4), picture, 0.1)
    trackpad.secondDown(point(0.5, 0.5), point(0.6, 0.5), picture, 0.2)
    trackpad.partialLift()
    assertTrue(actions(trackpad.end(point(0.5, 0.5), picture, 0.3)).isEmpty())
  }

  @Test
  fun resetForgetsTheCursor() {
    val trackpad = MirrorTrackpadInterpreter()
    trackpad.begin(point(0.5, 0.5), picture, 0.0)
    trackpad.end(point(0.5, 0.5), picture, 0.1)
    trackpad.reset()
    assertEquals(null, trackpad.cursor)
  }
}
