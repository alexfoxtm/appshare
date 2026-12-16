package expo.modules.appsharemirror

import kotlin.random.Random
import kotlin.time.Duration
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.seconds

/** What the OS has told us about the cost of the overlay path; none is wired yet. */
enum class MirrorOverlayCost { UNKNOWN, UNMETERED, METERED }

/**
 * The reconnect bounds and backoff of one Mirror session. Every value is
 * injectable so tests run the same decision code on virtual time.
 */
class MirrorReconnectPolicy(
  /** Attempts allowed in one retry window, including the first. */
  var maxAttempts: Int = 5,
  /** How long a link must stay up before its drops start a fresh window. */
  var stableAfter: Duration = 30.seconds,
  /** The shortest gap between two fast retries in one window. */
  var fastFloor: Duration = 2.seconds,
  /** Backoff before attempt n; the jittered 1, 2, 4, 8, 15 s curve. */
  var delay: (Int) -> Duration = { attempt ->
    delayMillis(attempt, Random.nextDouble(-1.0, 1.0)).milliseconds
  },
  var overlayCost: () -> MirrorOverlayCost = { MirrorOverlayCost.UNKNOWN },
  /** No OS metered source is wired yet; the default only denies a known metered path. */
  var allowsOverlayRetry: (MirrorOverlayCost) -> Boolean = { it != MirrorOverlayCost.METERED },
) {
  /**
   * The wait before retry [attempt]. A link that stayed up for [stableAfter]
   * retries its first drop at once; every later try keeps the old curve.
   */
  fun waitBefore(attempt: Int, stableLink: Boolean): Duration =
    if (stableLink && attempt == 1) Duration.ZERO else delay(attempt)

  /**
   * Whether a path change at [nowNanos] may fire an armed wait now: one fast
   * retry per change and never more often than [fastFloor].
   */
  fun fastRetryAllowed(nowNanos: Long, lastFastNanos: Long?): Boolean =
    lastFastNanos == null || nowNanos - lastFastNanos >= fastFloor.inWholeNanoseconds

  companion object {
    /**
     * The base curve 1, 2, 4, 8, 15 s with [jitter] in -1...1 scaling it by at
     * most ±20 %. Values outside that range clamp, so a caller cannot widen it.
     */
    fun delayMillis(attempt: Int, jitter: Double): Int {
      val base = if (attempt in 1..4) 1000 shl (attempt - 1) else 15_000
      return (base * (1 + jitter.coerceIn(-1.0, 1.0) * 0.2)).toInt()
    }
  }
}
