package expo.modules.appsharemirror

/**
 * One two-finger pinch's arithmetic, kept pure so a sample sequence is
 * testable without a device. The view owns classification, the picture and
 * the wire; this class only turns finger samples into zoom and pan.
 *
 * Every sample is a step from the previous one: the fingers' midpoint moves
 * and their spacing changes by a factor. [MirrorGeometry.pinchStep] keeps the
 * picture point under the fingers and holds the result to the zoom and pan
 * limits. While nothing is clamped the steps compose to the same state as one
 * step from the first sample, so the sequence never drifts.
 *
 * The pane, picture and ceiling are fixed for the stroke: the view cancels a
 * stroke whenever any of them changes.
 */
internal class MirrorPinchStroke(
  pane: MirrorGeometry.Size,
  picture: MirrorGeometry.Size,
  private val ceiling: Double,
  startZoom: Double,
  startPan: MirrorGeometry.Point,
  spacing: Double,
  mid: MirrorGeometry.Point,
) {
  var zoom = startZoom
    private set
  var pan = startPan
    private set

  private val paneSize = pane
  private val fitted = MirrorGeometry.fittedSize(pane, picture)
  private var lastSpacing = spacing
  private var lastMid = mid

  /** A finger re-landed: the next step starts from where the fingers are now. */
  fun rebaseline(spacing: Double, mid: MirrorGeometry.Point) {
    lastSpacing = spacing
    lastMid = mid
  }

  /** One sample of both fingers; false when the spacing cannot make a step. */
  fun sample(spacing: Double, mid: MirrorGeometry.Point): Boolean {
    if (!(lastSpacing > 0) || !(spacing > 0) || !spacing.isFinite()) return false
    val step = MirrorGeometry.pinchStep(
      zoom = zoom,
      pan = pan,
      pane = paneSize,
      fitted = fitted,
      maxZoom = ceiling,
      from = lastMid,
      to = mid,
      factor = spacing / lastSpacing,
    )
    zoom = step.zoom
    pan = step.pan
    lastSpacing = spacing
    lastMid = mid
    return true
  }
}

/**
 * The 30 Hz cadence of intermediate viewport events to JavaScript (§4.4).
 *
 * It never gates the native transform: the view applies that on every sample
 * and asks this class only when the JS event may go out. At most one trailing
 * delivery is pending, and it delivers the state at the time it runs, so the
 * newest move is never dropped. The caller owns the handler and cancels the
 * pending runnable through [cancel].
 */
internal class MirrorEmitCadence(private val intervalMs: Long = INTERVAL_MS) {
  sealed class Decision {
    /** Send the viewport now. */
    object EmitNow : Decision()

    /** Send the viewport after [delayMs]; this is the one pending delivery. */
    data class EmitLater(val delayMs: Long) : Decision()

    /** A trailing delivery is already pending; it will carry the latest state. */
    object KeepPending : Decision()
  }

  // Half the minimum value: `now - lastEmit` must not overflow on the first call.
  private var lastEmit = Long.MIN_VALUE / 2
  private var pendingAt: Long? = null

  fun offer(now: Long): Decision {
    if (now - lastEmit >= intervalMs) {
      lastEmit = now
      pendingAt = null
      return Decision.EmitNow
    }
    if (pendingAt != null) return Decision.KeepPending
    val at = lastEmit + intervalMs
    pendingAt = at
    return Decision.EmitLater(at - now)
  }

  /** The trailing delivery ran at [now]. */
  fun delivered(now: Long) {
    lastEmit = now
    pendingAt = null
  }

  fun cancel() {
    pendingAt = null
  }

  companion object {
    /** §4.4: intermediate pinch moves go out at most 30 times a second. */
    const val INTERVAL_MS = 34L
  }
}
