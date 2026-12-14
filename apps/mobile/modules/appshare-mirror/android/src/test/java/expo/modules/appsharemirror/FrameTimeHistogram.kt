package expo.modules.appsharemirror

import kotlin.math.ceil

/**
 * Frame-time histogram over injected timestamps, one per applied transform (or
 * per presented frame). Fixed buckets: recording is O(1) and nothing grows
 * with the run length, so a minute-long pinch measures the same as the first
 * second without perturbing what it measures.
 *
 * The same class is what the device protocol in
 * `docs/operations/appshare-pinch-capture.md` reads a `framestats` dump into:
 * before the fix the transform updates arrive every ~34 ms, after it every
 * touch sample, and the percentiles tell the two apart.
 */
internal class FrameTimeHistogram(
  private val bucketNanos: Long = NANOS_PER_MS,
  private val buckets: Int = 64,
) {
  private val counts = LongArray(buckets)
  private var overflow = 0L
  private var last: Long? = null
  private var recorded = 0L
  private var total = 0L
  private var max = 0L

  /** Records [timestampNanos]; returns the gap since the previous one, or null for the first. */
  fun record(timestampNanos: Long): Long? {
    val previous = last
    last = timestampNanos
    if (previous == null) return null
    val gap = timestampNanos - previous
    if (gap < 0) return null
    recorded += 1
    total += gap
    if (gap > max) max = gap
    val bucket = (gap / bucketNanos).toInt()
    if (bucket < buckets) counts[bucket] += 1 else overflow += 1
    return gap
  }

  val samples: Long get() = recorded

  data class Summary(
    val frames: Long,
    val meanMs: Double,
    val p50Ms: Double,
    val p95Ms: Double,
    val p99Ms: Double,
    val maxMs: Double,
    val overBudget: Long,
  )

  /** Percentiles are the lower edge of their 1 ms bucket, enough to compare signatures. */
  fun summary(budgetNanos: Long = DEFAULT_BUDGET_NANOS): Summary {
    fun percentile(fraction: Double): Double {
      if (recorded == 0L) return 0.0
      val rank = maxOf(1L, ceil(recorded * fraction).toLong())
      var seen = 0L
      for (index in 0 until buckets) {
        seen += counts[index]
        if (seen >= rank) return index * bucketNanos / NANOS_PER_MS.toDouble()
      }
      return max / NANOS_PER_MS.toDouble()
    }

    var over = overflow
    val budgetBucket = (budgetNanos / bucketNanos).toInt()
    for (index in maxOf(0, budgetBucket) until buckets) over += counts[index]
    return Summary(
      frames = recorded,
      meanMs = if (recorded == 0L) 0.0 else total / recorded / NANOS_PER_MS.toDouble(),
      p50Ms = percentile(0.50),
      p95Ms = percentile(0.95),
      p99Ms = percentile(0.99),
      maxMs = max / NANOS_PER_MS.toDouble(),
      overBudget = over,
    )
  }

  companion object {
    const val NANOS_PER_MS = 1_000_000L

    /** One 120 Hz frame (8.33 ms): the budget a smooth pinch must fit in. */
    const val DEFAULT_BUDGET_NANOS = 8_333_333L
  }
}
