package sill.android

/** Backoff for consecutive NSD browser failures. A stable run resets the next wait. */
internal object DiscoveryRetry {
    private val delays = longArrayOf(1_000, 2_000, 4_000, 8_000, 16_000, 30_000)

    fun nextFailure(previous: Int, ranForMillis: Long): Int =
        if (ranForMillis >= 30_000) 1 else (previous + 1).coerceAtMost(delays.size)

    fun delay(failures: Int): Long = delays[failures.coerceIn(1, delays.size) - 1]

    // onStart already started a fresh browse. A restart would clear its results just before redial.
    fun refreshAfterDrop(wasLive: Boolean, foreground: Boolean, stopped: Boolean, inResumeGrace: Boolean): Boolean =
        wasLive && foreground && !stopped && !inResumeGrace
}
