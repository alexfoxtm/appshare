package sill.android

import sill.protocol.Target

/** Backoff for consecutive NSD browser failures. A stable run resets the next wait. */
internal object DiscoveryRetry {
    private val delays = longArrayOf(1_000, 2_000, 4_000, 8_000, 16_000, 30_000)

    fun nextFailure(previous: Int, ranForMillis: Long): Int =
        if (ranForMillis >= 30_000) 1 else (previous + 1).coerceAtMost(delays.size)

    fun delay(failures: Int): Long = delays[failures.coerceIn(1, delays.size) - 1]

    data class LanResume(val target: Target?, val attempt: Int) {
        val refreshDiscovery: Boolean get() = target == null
    }

    fun lanResume(fresh: Target?, attempt: Int) = LanResume(fresh, maxOf(1, attempt))

    fun isListed(target: Target, nearby: FoundMac?) =
        nearby != null && nearby.host == target.host && nearby.port == target.port

    fun attemptDuringPinLookup(attempt: Int, retry: Boolean): Int = if (retry) attempt else 0

    // A null account state denotes a completed peer lookup that missed.
    fun retryLanAfterNetworkFailure(attempt: Int, wanted: Boolean, accountState: String? = null): Boolean =
        attempt > 0 && wanted && when (accountState) {
            null, "needsLogin", "needsApproval", "error", "stopped" -> true
            else -> false
        }
}
