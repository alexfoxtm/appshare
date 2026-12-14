package expo.modules.appsharemirror

/**
 * Per-stroke cost accumulator for the mirror's pinch path. Plain integer
 * counters: nothing here allocates, so it can run on every two-finger move.
 * Durations stay in nanoseconds until [summary] is read, so repeated
 * microsecond rounding cannot drift the total.
 *
 * One instance lives with the view; [reset] starts a stroke and [summary]
 * closes it.
 */
class MirrorFrameStats {
  /** Two-finger moves received while the stroke is a pinch. */
  var samples = 0
    private set

  /** Transforms actually applied; a sample with no usable baseline is not one. */
  var applies = 0
    private set

  /** Viewport events delivered, immediate or trailing. */
  var emits = 0
    private set

  /** Samples whose viewport delivery was deferred or merged by the throttle. */
  var coalesced = 0
    private set

  var totalNanos = 0L
    private set

  var maxNanos = 0L
    private set

  fun sample() {
    samples += 1
  }

  /**
   * One transform applied in [nanos] of monotonic time. A non-positive
   * measurement still counts the apply but never lowers the max or the total.
   */
  fun applied(nanos: Long) {
    applies += 1
    if (nanos <= 0L) return
    totalNanos += nanos
    if (nanos > maxNanos) maxNanos = nanos
  }

  fun emitted() {
    emits += 1
  }

  fun coalesced() {
    coalesced += 1
  }

  fun reset() {
    samples = 0
    applies = 0
    emits = 0
    coalesced = 0
    totalNanos = 0L
    maxNanos = 0L
  }

  /**
   * The one line per stroke, or null when no pinch sample was seen. `maxUs`
   * and `totalUs` are whole microseconds; the nanoseconds stay exact until
   * here.
   */
  fun summary(): String? {
    if (samples == 0) return null
    return "cap.pinch.samples=$samples apply=$applies emit=$emits " +
      "coalesced=$coalesced maxUs=${maxNanos / 1_000} totalUs=${totalNanos / 1_000}"
  }
}
