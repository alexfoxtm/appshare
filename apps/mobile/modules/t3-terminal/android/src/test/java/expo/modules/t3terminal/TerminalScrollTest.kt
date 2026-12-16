package expo.modules.t3terminal

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The Terminal's scroll routing: what a swipe or a wheel does in less, vim
 * and the shell must match the iPhone viewport. On the old code every scroll
 * was local history, so the wheel and key cases below failed there.
 */
class TerminalScrollTest {
  private val none = TerminalScrollModes(
    mouseTracking = false,
    alternateScreen = false,
    alternateScroll = false,
    applicationCursor = false,
  )

  private fun modes(
    mouseTracking: Boolean = false,
    alternateScreen: Boolean = false,
    alternateScroll: Boolean = false,
    applicationCursor: Boolean = false,
  ) = TerminalScrollModes(mouseTracking, alternateScreen, alternateScroll, applicationCursor)

  @Test
  fun oneStepIsTheIphonesEighteenPointsAtLeast() {
    // At the default 10sp the 18dp floor wins, and density turns it into px.
    assertEquals(54f, TerminalScrollRouter.stepPx(fontSizeSp = 10f, density = 3f), 0.001f)
    assertEquals(18f, TerminalScrollRouter.stepPx(fontSizeSp = 5f, density = 1f), 0.001f)
    // Above the floor the font size times 1.15 wins.
    assertEquals(46f, TerminalScrollRouter.stepPx(fontSizeSp = 20f, density = 2f), 0.001f)
  }

  @Test
  fun theNativeMaskCarriesEveryMode() {
    val all = TerminalScrollModes.fromMask(
      TerminalScrollModes.MOUSE_TRACKING or
        TerminalScrollModes.ALTERNATE_SCREEN or
        TerminalScrollModes.ALTERNATE_SCROLL or
        TerminalScrollModes.APPLICATION_CURSOR,
    )
    assertEquals(modes(mouseTracking = true, alternateScreen = true, alternateScroll = true, applicationCursor = true), all)
    assertEquals(none, TerminalScrollModes.fromMask(0))
  }

  @Test
  fun aMouseTrackingProgramGetsWheelReportsNotHistory() {
    val tracking = modes(mouseTracking = true)
    assertEquals(TerminalScrollAction.Wheel(up = true, count = 2), TerminalScrollRouter.route(-2, tracking))
    assertEquals(TerminalScrollAction.Wheel(up = false, count = 3), TerminalScrollRouter.route(3, tracking))
    // Mouse tracking wins over the alternate-screen key route.
    assertEquals(
      TerminalScrollAction.Wheel(up = true, count = 1),
      TerminalScrollRouter.route(-1, tracking.copy(alternateScreen = true, alternateScroll = true)),
    )
  }

  @Test
  fun theAlternateScreenTurnsSwipesIntoCursorKeys() {
    val alternate = modes(alternateScreen = true, alternateScroll = true)
    assertEquals(TerminalScrollAction.Keys("\u001b[A"), TerminalScrollRouter.route(-1, alternate))
    assertEquals(TerminalScrollAction.Keys("\u001b[B\u001b[B"), TerminalScrollRouter.route(2, alternate))
    // DECCKM (application cursor keys) changes the same arrows to SS3.
    val application = alternate.copy(applicationCursor = true)
    assertEquals(TerminalScrollAction.Keys("\u001bOA"), TerminalScrollRouter.route(-1, application))
    assertEquals(TerminalScrollAction.Keys("\u001bOB"), TerminalScrollRouter.route(1, application))
  }

  @Test
  fun withoutTheAlternateScrollRequestTheSwipeStaysHistory() {
    // An app that turned 1007 off keeps its scrollback.
    assertEquals(
      TerminalScrollAction.History(-3),
      TerminalScrollRouter.route(-3, modes(alternateScreen = true)),
    )
    // 1007 on the primary screen is not alternate scroll either.
    assertEquals(
      TerminalScrollAction.History(1),
      TerminalScrollRouter.route(1, modes(alternateScroll = true)),
    )
  }

  @Test
  fun plainScreenScrollsHistoryByTheSameRows() {
    assertEquals(TerminalScrollAction.History(-5), TerminalScrollRouter.route(-5, none))
    assertEquals(TerminalScrollAction.History(5), TerminalScrollRouter.route(5, none))
    assertEquals(TerminalScrollAction.History(0), TerminalScrollRouter.route(0, none))
    assertTrue(TerminalScrollRouter.route(1, none) is TerminalScrollAction.History)
  }
}
