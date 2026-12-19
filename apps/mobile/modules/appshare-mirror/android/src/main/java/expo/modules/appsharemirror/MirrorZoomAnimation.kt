package expo.modules.appsharemirror

/**
 * One zoom command's motion across display frames, kept pure so the frame
 * sequence is testable without a device. The view owns the Choreographer
 * callback; this class only answers what the drawing looks like at a time.
 *
 * Every frame is one [MirrorGeometry.pinchStep] from the frozen start state
 * with `from == to == anchor`: the point under the anchor stays put, exactly
 * as it does for an unanimated set. Because each frame steps from the same
 * baseline (never from the previous frame), the last frame is bit-identical
 * to the one-step target and rounding cannot accumulate across the motion.
 *
 * [DURATION_MS] is short enough to finish well under 300 ms and long enough
 * for at least four frames at 60 Hz.
 */
internal class MirrorZoomAnimation(
  private val pane: MirrorGeometry.Size,
  private val picture: MirrorGeometry.Size,
  private val ceiling: Double,
  private val anchor: MirrorGeometry.Point,
  private val startZoom: Double,
  private val startPan: MirrorGeometry.Point,
  val targetZoom: Double,
  private val durationMs: Long = DURATION_MS,
) {
  private val fitted = MirrorGeometry.fittedSize(pane, picture)

  /** Where an unanimated set to [targetZoom] about the same anchor ends. */
  val targetPan: MirrorGeometry.Point = stepAtProgress(1.0).pan

  /** Nothing to move: the caller applies the target once instead of animating. */
  val isStill: Boolean get() = targetZoom == startZoom && targetPan == startPan

  fun isFinished(elapsedMs: Long): Boolean = elapsedMs >= durationMs

  /** The drawing at [elapsedMs] after the first frame; the ends are exact. */
  fun frameAt(elapsedMs: Long): MirrorGeometry.ZoomStep {
    if (elapsedMs <= 0L) return MirrorGeometry.ZoomStep(startZoom, startPan)
    if (elapsedMs >= durationMs) return MirrorGeometry.ZoomStep(targetZoom, targetPan)
    val t = elapsedMs.toDouble() / durationMs
    // Ease out: most of the motion lands in the first half, then it settles.
    val eased = 1.0 - (1.0 - t) * (1.0 - t) * (1.0 - t)
    return stepAtProgress(eased)
  }

  private fun stepAtProgress(progress: Double): MirrorGeometry.ZoomStep {
    val zoom = if (progress >= 1.0) {
      targetZoom
    } else {
      startZoom + (targetZoom - startZoom) * progress
    }
    // At fit the pan limits are zero on both axes, so the target is centred
    // whatever the anchor was; the view applies the same rule unanimated.
    if (zoom == MirrorGeometry.MIN_ZOOM) {
      return MirrorGeometry.ZoomStep(zoom, MirrorGeometry.Point.ZERO)
    }
    return MirrorGeometry.pinchStep(
      startZoom, startPan, pane, fitted, ceiling,
      from = anchor, to = anchor, factor = zoom / startZoom,
    )
  }

  companion object {
    /** 180 ms: 11 frames at 60 Hz, finished well before 300 ms. */
    const val DURATION_MS = 180L

    /** A missing flag animates, matching iOS; an explicit false applies once. */
    fun animatedOf(options: Map<String, Any?>?): Boolean =
      options?.get("animated") as? Boolean ?: true

    /**
     * Whether a command moves in frames. A change of base applies whole: the
     * mode change re-lays out the picture slot in the same breath, and a resize
     * or touch between two frames would strand the drawing between the bases -
     * a Fit from Fill stuck at 1.4x. A same-base zoom, such as Fit while
     * already Fit, still animates.
     */
    fun animates(animated: Boolean, baseChanged: Boolean): Boolean = animated && !baseChanged

    /**
     * The frame sequence for one command, or null when the target is applied
     * once: an explicit false, or a target the drawing already has.
     */
    fun plan(
      pane: MirrorGeometry.Size,
      picture: MirrorGeometry.Size,
      ceiling: Double,
      anchor: MirrorGeometry.Point,
      startZoom: Double,
      startPan: MirrorGeometry.Point,
      targetZoom: Double,
      animated: Boolean,
    ): MirrorZoomAnimation? {
      if (!animated) return null
      val animation =
        MirrorZoomAnimation(pane, picture, ceiling, anchor, startZoom, startPan, targetZoom)
      return if (animation.isStill) null else animation
    }

    /** A new zoomBy compounds the in-flight target, never the mid-frame zoom. */
    fun zoomByTarget(shownZoom: Double, inFlightTarget: Double?, factor: Double): Double =
      (inFlightTarget ?: shownZoom) * factor
  }
}
