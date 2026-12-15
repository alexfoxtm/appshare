package expo.modules.appsharemirror

import kotlin.math.hypot

/**
 * Double-tap detection for the Mirror picture: the second of two quick,
 * close single-finger taps resets the zoom to Fit (§4.4).
 *
 * Pure: the view owns the touch stream, the tap wire and the Fit command;
 * this class only decides whether a completed tap lift finishes a double.
 * It is fed exactly the taps the existing classifier committed as taps — a
 * stationary single-finger down + up. Drags, holds, two-finger strokes,
 * three-finger cancels, trackpad contacts and letterbox touches never reach
 * it: the view cancels or simply does not feed those, so the pinch/scroll
 * decisions are untouched. The two taps' wire is untouched as well: both
 * already travelled as clicks; the reset is local only, through the existing
 * Fit path, with no new wire message.
 *
 * The window is [DOUBLE_TAP_TIMEOUT_MS] after the previous tap's lift and
 * within [DOUBLE_TAP_SLOP] of its position. A completing second tap consumes
 * the pair, so a triple tap reads as tap, double, tap — never double, double.
 */
internal class MirrorDoubleTap(
  private val timeoutMs: Long = DOUBLE_TAP_TIMEOUT_MS,
  private val slop: Double = DOUBLE_TAP_SLOP,
) {
  private var lastUpMs: Long? = null
  private var lastX = 0.0
  private var lastY = 0.0

  /**
   * A committed tap lifted at ([x], [y]) at [nowMs] (monotonic ms): true
   * when this lift completes a double-tap. Degenerate positions never
   * complete, and a clock that runs backwards starts a fresh pair instead of
   * completing a stale one.
   */
  fun tap(x: Double, y: Double, nowMs: Long): Boolean {
    if (!x.isFinite() || !y.isFinite()) return false
    val last = lastUpMs
    if (last != null && nowMs >= last && nowMs - last <= timeoutMs &&
      hypot(x - lastX, y - lastY) <= slop
    ) {
      lastUpMs = null
      return true
    }
    lastUpMs = nowMs
    lastX = x
    lastY = y
    return false
  }

  /**
   * A non-tap lift, a second finger, a system cancel, a share change, a mode
   * change or a resize: forget the first tap so nothing later pairs with it.
   */
  fun cancel() {
    lastUpMs = null
  }

  companion object {
    /** The second lift must land inside this window after the first one. */
    const val DOUBLE_TAP_TIMEOUT_MS = 300L

    /**
     * How far the second lift may wander from the first, in layout units.
     * Generous tap wobble (~3x the drag slop), tight enough to stay
     * deliberate on both platforms.
     */
    const val DOUBLE_TAP_SLOP = 24.0
  }
}
