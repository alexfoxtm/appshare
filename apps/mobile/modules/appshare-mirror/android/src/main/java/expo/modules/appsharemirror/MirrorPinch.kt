package expo.modules.appsharemirror

import kotlin.math.abs
import kotlin.math.hypot

/**
 * Fit/Fill as a frozen base scale: Fit draws at the whole frame (gesture zoom
 * 1), Fill at the cover. A stroke freezes one of them; the gesture magnifies
 * on top and never changes it. There is no UIScrollView on Android, so the
 * stroke owns the floor explicitly instead of inheriting it from a zooming
 * view the way the iOS scroll-view port does.
 */
internal enum class MirrorBaseScale { FIT, FILL }

/**
 * One two-finger pinch's arithmetic, kept pure so a sample sequence is
 * testable without a device. The view owns classification, the picture and
 * the wire; this class only turns finger samples into zoom and pan.
 *
 * Every sample is a step from the previous one: the fingers' midpoint moves
 * and their spacing changes by a factor. [MirrorFocalZoom.stepInto] keeps
 * the picture point under the fingers and holds the result to the zoom and
 * pan limits. While nothing is clamped the steps compose to the same state
 * as one step from the first sample, so the sequence never drifts.
 *
 * Fit and fill are only the base scale frozen for this stroke: gesture zoom 1
 * for a Fit stroke, the cover for a Fill one. The gesture multiplies the
 * gesture zoom and pans the offset, it never toggles the base, and a Fill
 * stroke floors at the cover, so it can never report fit. The pane, picture,
 * base and ceiling are fixed for the stroke: the view cancels a stroke
 * whenever one of them changes the drawing (a new pane or base, or a picture
 * of a different shape), and a mid-idle base change (fit/fill/setZoom or a
 * resize) re-derives the limits instead of touching a live stroke. A
 * proportional resolution adaptation (4K to 1080p) changes only the pixel
 * count, so the frozen picture still describes the drawing and the stroke is
 * kept.
 *
 * Taps and clicks keep their existing mapping ([MirrorGeometry.frameFraction]):
 * its math is the same focal inverse ([MirrorFocalZoom.inverse] with the
 * stroke's base scale), pinned equal by MirrorFocalPortTest, and only the
 * frameFraction spelling carries the edge-tolerance and interior-pixel
 * contract the press cache relies on. Rewiring the seven input call sites
 * across the Point types would change no fraction.
 */
internal class MirrorPinchStroke(
  pane: MirrorGeometry.Size,
  picture: MirrorGeometry.Size,
  private val ceiling: Double,
  startZoom: Double,
  startPan: MirrorGeometry.Point,
  spacing: Double,
  mid: MirrorGeometry.Point,
  /** The base frozen for this stroke; the gesture never toggles it. */
  val base: MirrorBaseScale = MirrorBaseScale.FIT,
) {
  val zoom: Double get() = cursor.gestureZoom
  val panX: Double get() = cursor.offsetX
  val panY: Double get() = cursor.offsetY
  val pan: MirrorGeometry.Point get() = MirrorGeometry.Point(cursor.offsetX, cursor.offsetY)

  private val viewWidth = pane.width
  private val viewHeight = pane.height
  private val contentWidth = picture.width
  private val contentHeight = picture.height
  /**
   * The frozen floor: gesture zoom 1 is the whole picture fitted for a Fit
   * stroke, the cover for a Fill one. A Fill stroke floors at the cover, so
   * it can never report fit; a Fit stroke floors at 1, so it can always come
   * back. Computed from the frozen pane and picture, never re-derived.
   */
  val floor: Double = if (base == MirrorBaseScale.FILL) {
    MirrorGeometry.coverZoom(pane, picture)
  } else {
    MirrorGeometry.MIN_ZOOM
  }
  /** The focal model's base: the fit scale gesture zoom 1 draws at. */
  private val baseScale = MirrorGeometry.fitScale(pane, picture)
  private var lastSpacing = spacing
  private var lastMidX = mid.x
  private var lastMidY = mid.y
  /** Reused by every sample: the per-sample path allocates nothing. */
  private val cursor = MirrorFocalZoom.Cursor().apply {
    gestureZoom = startZoom
    offsetX = startPan.x
    offsetY = startPan.y
  }

  /** A finger re-landed: the next step starts from where the fingers are now. */
  fun rebaseline(spacing: Double, mid: MirrorGeometry.Point) = rebaseline(spacing, mid.x, mid.y)

  fun rebaseline(spacing: Double, midX: Double, midY: Double) {
    lastSpacing = spacing
    lastMidX = midX
    lastMidY = midY
  }

  /** One sample of both fingers; false when the spacing cannot make a step. */
  fun sample(spacing: Double, mid: MirrorGeometry.Point): Boolean = sample(spacing, mid.x, mid.y)

  fun sample(spacing: Double, midX: Double, midY: Double): Boolean {
    if (!(lastSpacing > 0) || !(spacing > 0) || !spacing.isFinite()) return false
    MirrorFocalZoom.stepInto(
      zoom = cursor.gestureZoom,
      offsetX = cursor.offsetX,
      offsetY = cursor.offsetY,
      focalX = lastMidX,
      focalY = lastMidY,
      factor = spacing / lastSpacing,
      panX = midX - lastMidX,
      panY = midY - lastMidY,
      viewWidth = viewWidth,
      viewHeight = viewHeight,
      contentWidth = contentWidth,
      contentHeight = contentHeight,
      baseScale = baseScale,
      minScale = floor,
      maxScale = ceiling,
      out = cursor,
    )
    lastSpacing = spacing
    lastMidX = midX
    lastMidY = midY
    return true
  }
}

/**
 * The two-finger classification of one stroke (§4.4): the fingers are a pinch
 * when their spacing changes, and the Mac's scroll when their midpoint moves.
 *
 * The first sample past the slop is the noisiest one there is - both deltas
 * are barely over the threshold - so a sample where neither signal clearly
 * dominates leaves the stroke undecided instead of locking the wrong way for
 * the rest of it (the stroke is decided once, and a wrongly classified pinch
 * can never zoom again). An ambiguous stroke still decides after
 * [AMBIGUITY_TRAVEL] slops of travel, on the larger signal, so it can never
 * stay dead. Once decided, [mode] never changes.
 */
internal class MirrorTwoFingerGesture(private val slop: Double, private val pinchEnabled: Boolean) {
  enum class Mode { UNDECIDED, PINCH, SCROLL }

  private var baselineSpacing = 0.0
  private var baselineMid = MirrorGeometry.Point.ZERO

  var mode = Mode.UNDECIDED
    private set

  /** Fingers landed or re-landed: the next decision is measured from here. */
  fun rebaseline(spacing: Double, mid: MirrorGeometry.Point) {
    baselineSpacing = spacing
    baselineMid = mid
  }

  /** One move sample; the mode is final once it leaves [Mode.UNDECIDED]. */
  fun sample(spacing: Double, mid: MirrorGeometry.Point): Mode {
    if (mode != Mode.UNDECIDED) return mode
    val moved = hypot(mid.x - baselineMid.x, mid.y - baselineMid.y)
    val spread = abs(spacing - baselineSpacing)
    // Wait for deliberate movement: a zero-motion first move must not lock
    // the stroke into scroll and let a later pinch send input.
    if (moved <= slop && spread <= slop) return mode
    if (!pinchEnabled) {
      mode = Mode.SCROLL
      return mode
    }
    mode = when {
      spread > moved * DOMINANCE -> Mode.PINCH
      moved > spread * DOMINANCE -> Mode.SCROLL
      // Ambiguous: give the gesture a few more samples to declare itself.
      maxOf(moved, spread) < slop * AMBIGUITY_TRAVEL -> Mode.UNDECIDED
      // Ties stay the Mac's scroll, as before.
      spread > moved -> Mode.PINCH
      else -> Mode.SCROLL
    }
    return mode
  }

  companion object {
    /** How far one signal must lead the other before one sample decides. */
    const val DOMINANCE = 1.25
    /** Slops of travel after which an ambiguous stroke must decide anyway. */
    const val AMBIGUITY_TRAVEL = 3.0
  }
}

/**
 * The one keyframe ask after a pinch settles sharper than fit.
 *
 * A settle above fit offers one ask a few hundred milliseconds later, so a
 * continuing pinch-lift-pinch sequence asks once instead of per lift. The
 * ask is dropped by [cancel] on a new stroke, a three-finger cancel, a hidden
 * view or a lost route, and it never repeats inside [MIN_INTERVAL_MS] - the
 * same one-a-second floor the decoder's recovery asks keep.
 *
 * It carries no timers and no wire: the view owns the handler, and the
 * existing kind-44 write is what a true [take] authorizes.
 */
internal class MirrorLiftAsk(
  private val settleDelayMs: Long = SETTLE_DELAY_MS,
  private val minIntervalMs: Long = MIN_INTERVAL_MS,
) {
  private var pendingAt: Long? = null
  private var lastAskAt: Long? = null

  /**
   * A pinch settled at [settledZoom]: the delay to the one ask, or null for
   * no ask. At fit there is nothing to sharpen, and that settle also drops an
   * ask still pending from an earlier one. While an ask is pending a second
   * settle keeps the first: one ask covers both.
   */
  fun settled(settledZoom: Double, now: Long): Long? {
    if (!(settledZoom > MirrorGeometry.MIN_ZOOM)) {
      pendingAt = null
      return null
    }
    if (pendingAt != null) return null
    val floor = lastAskAt?.let { it + minIntervalMs } ?: Long.MIN_VALUE
    val at = maxOf(now + settleDelayMs, floor)
    pendingAt = at
    return at - now
  }

  /**
   * The scheduled ask ran at [now]: true when it may go out. The pending ask
   * is consumed either way - a throttled or early one is dropped, never
   * re-armed, because the next settle offers a fresh one.
   */
  fun take(now: Long): Boolean {
    val at = pendingAt ?: return false
    pendingAt = null
    if (now < at) return false
    val last = lastAskAt
    if (last != null && now - last < minIntervalMs) return false
    lastAskAt = now
    return true
  }

  /** The settle's ask is stale: a new stroke, a cancel, a hidden view or a lost route. */
  fun cancel() {
    pendingAt = null
  }

  companion object {
    /** Let a continuing pinch-lift-pinch finish before asking. */
    const val SETTLE_DELAY_MS = 400L
    /** The kind-44 path keeps at most one ask a second. */
    const val MIN_INTERVAL_MS = 1_000L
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
