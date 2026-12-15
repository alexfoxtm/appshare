package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The lift hook's decision, as the view drives it from `endStroke`: one ask
 * per settled pinch above fit, none at fit, none after a new stroke or a
 * cancel, and never twice inside the kind-44 path's one-second floor.
 */
class MirrorLiftAskTest {
  @Test
  fun oneAskPerSettledPinchAboveFit() {
    val lift = MirrorLiftAsk()
    assertEquals(400L, lift.settled(2.0, 1_000))
    // A second settle while the first ask is pending keeps the first.
    assertNull(lift.settled(3.0, 1_100))
    assertTrue(lift.take(1_400))
    // The ask is one-shot: the same settle never asks twice.
    assertFalse(lift.take(1_401))
  }

  @Test
  fun noAskWhenTheSettleIsAtFit() {
    val lift = MirrorLiftAsk()
    assertNull(lift.settled(MirrorGeometry.MIN_ZOOM, 1_000))
    assertFalse(lift.take(1_400))
    // A settle back at fit also drops an ask pending from an earlier one.
    assertEquals(400L, lift.settled(1.5, 2_000))
    assertNull(lift.settled(MirrorGeometry.MIN_ZOOM, 2_100))
    assertFalse(lift.take(2_400))
  }

  @Test
  fun aNewStrokeOrCancelDropsTheAsk() {
    val lift = MirrorLiftAsk()
    assertEquals(400L, lift.settled(2.0, 1_000))
    // ACTION_DOWN, a three-finger cancel, a hidden view or a lost route.
    lift.cancel()
    assertFalse(lift.take(1_400))
    // The next settle is free to ask again.
    assertEquals(400L, lift.settled(2.0, 1_500))
    assertTrue(lift.take(1_900))
  }

  @Test
  fun asksKeepTheOneSecondFloor() {
    val lift = MirrorLiftAsk()
    assertEquals(400L, lift.settled(2.0, 0))
    assertTrue(lift.take(400))
    // A settle 100 ms after the ask: the delay stretches to the floor
    // instead of asking inside it.
    assertEquals(900L, lift.settled(2.0, 500))
    assertTrue(lift.take(1_400))
    // Past the floor the plain settle delay is back.
    assertEquals(400L, lift.settled(2.0, 2_000))
    assertTrue(lift.take(2_400))
  }

  @Test
  fun aThrottledAskDoesNotBlockTheNextSettle() {
    val lift = MirrorLiftAsk()
    assertEquals(400L, lift.settled(2.0, 0))
    assertTrue(lift.take(400))
    // Cancelled before its stretched deadline: nothing was asked.
    assertEquals(900L, lift.settled(2.0, 500))
    lift.cancel()
    assertFalse(lift.take(1_400))
    // The floor still counts from the ask that did go out.
    assertEquals(800L, lift.settled(2.0, 600))
    assertTrue(lift.take(1_400))
  }
}
