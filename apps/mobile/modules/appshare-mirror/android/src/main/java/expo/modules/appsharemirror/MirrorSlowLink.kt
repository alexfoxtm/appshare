package expo.modules.appsharemirror

import java.util.ArrayDeque

/**
 * One boolean from the facts a live link already holds: is it slow?
 *
 * Round trip only. A still desktop sends no frames but answers pings on time,
 * so the picture's age is never an input. The baseline is the median of the
 * round trips seen outside a slow stretch: a slow sample never enters it, so
 * the slow stretch cannot widen its own threshold and hide itself. A decoder
 * repairing its own loss is not the link's fault, and no live share means
 * nothing is judged at all.
 *
 * The numbers are shared with MirrorSlowLink.swift; change one only with
 * evidence, on both platforms.
 */
internal class MirrorSlowLinkRule(private val timing: Timing = Timing()) {
  data class Timing(
    /** No round trip under this is slow, however good the baseline. */
    val floorMillis: Long = 250,
    /** Slow is also this multiple of the recent baseline. */
    val baselineFactor: Long = 3,
    /** Stay over the threshold this long before calling it slow. */
    val slowDwellMillis: Long = 2_000,
    /** Stay under it this long before clearing. */
    val clearDwellMillis: Long = 3_000,
    /** Baseline samples kept: one probe a second covers 30 s. */
    val baselineSamples: Int = 30,
  )

  private val recent = ArrayDeque<Long>()
  private var slowSince: Long? = null
  private var fastSince: Long? = null
  private var slow = false

  val isSlow: Boolean get() = slow

  /** Median of the recent non-slow round trips; 0 before any. */
  fun baselineMillis(): Long {
    if (recent.isEmpty()) return 0
    val sorted = recent.sorted()
    return sorted[sorted.size / 2]
  }

  /**
   * One ping round trip at [at] (monotonic ms). [recovering] is the decoder
   * waiting for its own keyframe; [sharing] is a live share on screen.
   * Returns the verdict. [reset] on a share end, reconnect or route change.
   */
  fun sample(at: Long, rttMillis: Long, recovering: Boolean, sharing: Boolean): Boolean {
    if (!sharing) {
      reset()
      return false
    }
    if (recovering) {
      // The decoder is repairing its own loss: no verdict while it does, and
      // the dwell starts over after, so its recovery is never announced.
      slowSince = null
      fastSince = null
      slow = false
      return false
    }
    // The first round trip seeds the baseline even if it is high: a remote
    // route's ordinary round trip must not be judged against the floor forever.
    if (recent.isEmpty()) record(rttMillis)
    val threshold = maxOf(timing.floorMillis, timing.baselineFactor * baselineMillis())
    if (rttMillis >= threshold) {
      fastSince = null
      val since = slowSince ?: at
      slowSince = since
      if (at - since >= timing.slowDwellMillis) slow = true
    } else {
      slowSince = null
      if (slow) {
        val since = fastSince ?: at
        fastSince = since
        if (at - since >= timing.clearDwellMillis) slow = false
      } else {
        fastSince = null
      }
      // Only a round trip outside the slow band is a baseline; the slow
      // stretch never widens the threshold it must cross.
      if (!slow) record(rttMillis)
    }
    return slow
  }

  /** A share end, reconnect or route change: the next sample starts fresh. */
  fun reset() {
    recent.clear()
    slowSince = null
    fastSince = null
    slow = false
  }

  private fun record(rttMillis: Long) {
    recent.addLast(rttMillis)
    while (recent.size > timing.baselineSamples) recent.removeFirst()
  }
}
