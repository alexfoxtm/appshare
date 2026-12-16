package expo.modules.t3terminal

import kotlin.math.abs
import kotlin.math.max

/**
 * The terminal modes one scroll step depends on, read from the native
 * terminal at the step. [fromMask] decodes the bitmask returned by
 * [GhosttyBridge.nativeScrollModes]; the bits are the JNI contract.
 */
internal data class TerminalScrollModes(
  val mouseTracking: Boolean,
  val alternateScreen: Boolean,
  val alternateScroll: Boolean,
  val applicationCursor: Boolean,
) {
  companion object {
    const val MOUSE_TRACKING = 1
    const val ALTERNATE_SCREEN = 1 shl 1
    const val ALTERNATE_SCROLL = 1 shl 2
    const val APPLICATION_CURSOR = 1 shl 3

    fun fromMask(mask: Int): TerminalScrollModes = TerminalScrollModes(
      mouseTracking = mask and MOUSE_TRACKING != 0,
      alternateScreen = mask and ALTERNATE_SCREEN != 0,
      alternateScroll = mask and ALTERNATE_SCROLL != 0,
      applicationCursor = mask and APPLICATION_CURSOR != 0,
    )
  }
}

/** What one scroll step means: history movement, a wheel report or cursor keys. */
internal sealed interface TerminalScrollAction {
  /** Scroll the local scrollback; positive is toward the bottom. */
  data class History(val rows: Int) : TerminalScrollAction

  /** Send a wheel report to the running program, one per row. */
  data class Wheel(val up: Boolean, val count: Int) : TerminalScrollAction

  /** Send cursor keys to the running program. */
  data class Keys(val sequence: String) : TerminalScrollAction
}

/**
 * Scroll routing, the same as the iPhone viewport's: a wheel report when the
 * program tracks the mouse, cursor keys on the alternate screen when it asked
 * for alternate scroll (DEC 1007), and local history otherwise.
 *
 * Rows keep the touch convention: positive scrolls toward later content,
 * negative toward earlier content.
 */
internal object TerminalScrollRouter {
  /**
   * Touch travel for one row, in px: the iPhone's step (1.15 lines, at least
   * 18) taken in density-independent pixels.
   */
  fun stepPx(fontSizeSp: Float, density: Float): Float =
    max(fontSizeSp * 1.15f, 18f) * density

  fun route(rows: Int, modes: TerminalScrollModes): TerminalScrollAction {
    if (rows == 0) return TerminalScrollAction.History(0)
    if (modes.mouseTracking) {
      return TerminalScrollAction.Wheel(up = rows < 0, count = abs(rows))
    }
    if (modes.alternateScreen && modes.alternateScroll) {
      val key = when {
        rows < 0 && modes.applicationCursor -> "\u001bOA"
        rows < 0 -> "\u001b[A"
        modes.applicationCursor -> "\u001bOB"
        else -> "\u001b[B"
      }
      return TerminalScrollAction.Keys(key.repeat(abs(rows)))
    }
    return TerminalScrollAction.History(rows)
  }
}
