package sill.android

import sill.protocol.Goodbye
import sill.protocol.Plan
import sill.protocol.Target
import sill.protocol.Tls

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

    data class LanResumePlan(val target: Target?, val attempt: Int, val clearUserEnded: Boolean) {
        val refreshDiscovery: Boolean get() = target == null
    }

    /**
     * Foreground return of a LAN session. Auto-connect hold, a user end, and a goodbye that
     * drops the pairing all stay down. A resume that proceeds clears the user-ended flag so
     * the dial is allowed to run.
     */
    fun planLanResume(
        autoHold: Boolean,
        userEnded: Boolean,
        goodbyeReason: String?,
        fresh: Target?,
        attempt: Int,
    ): LanResumePlan? {
        if (autoHold || userEnded) return null
        if (goodbyeReason == Goodbye.REMOVED || goodbyeReason == Goodbye.PAIRING_REQUIRED) return null
        val resume = lanResume(fresh, attempt)
        return LanResumePlan(resume.target, resume.attempt, clearUserEnded = true)
    }

    fun isListed(target: Target, nearby: FoundMac?) =
        nearby != null && nearby.host == target.host && nearby.port == target.port

    fun attemptDuringPinLookup(attempt: Int, retry: Boolean): Int = if (retry) attempt else 0

    // A null account state denotes a completed peer lookup that missed.
    fun retryLanAfterNetworkFailure(attempt: Int, wanted: Boolean, accountState: String? = null): Boolean =
        attempt > 0 && wanted && when (accountState) {
            null, "needsLogin", "needsApproval", "error", "stopped" -> true
            else -> false
        }

    enum class SavedRouteRetry { HOLD, REARM }

    /**
     * Sign-in and revocation need the user, so a retry holds: the banner already says why,
     * and nothing may stay armed. A direct dial or a missing path is transient, so the
     * existing backoff is re-armed. A first tap (retry false) only reports status.
     */
    fun savedRouteRetry(plan: Plan, retry: Boolean): SavedRouteRetry? = when {
        !retry -> null
        plan == Plan.SIGN_IN || plan == Plan.REVOKED -> SavedRouteRetry.HOLD
        plan == Plan.DIRECT || plan == Plan.NO_PATH -> SavedRouteRetry.REARM
        else -> null
    }

    /**
     * How long a pending network dial may stay in "starting" before the LAN retry takes over.
     * This is [Tls.DIAL_TIMEOUT_MS], the budget a LAN dial uses when the short network-ready
     * timeout (2 s on a ready peer, 4 s when that peer is also nearby) does not apply.
     */
    val PENDING_NETWORK_DEADLINE_MS = Tls.DIAL_TIMEOUT_MS.toLong()

    /** Shown when a pending start gives up. A sign-in still in progress does not use this. */
    const val PENDING_NETWORK_EXPIRED = "Couldn't start AppShare Network. Tap again."

    enum class PendingNetworkDial { ROUTE, DROP, LAN_RETRY, WAIT, EXPIRED }

    /**
     * A running snapshot is routed as soon as the LAN dial is no longer busy. Terminal account
     * failures use [retryLanAfterNetworkFailure]. Any other state waits until
     * [PENDING_NETWORK_DEADLINE_MS]. A wanted retry with an attempt then uses the LAN backoff.
     * A first tap, or a retry whose attempt was cleared, expires instead, unless the account
     * state is a sign-in the user is still completing. [deadlineReached] covers a timer tick
     * whose measured wait is a millisecond short of the deadline.
     */
    fun pendingNetworkDial(
        state: String,
        retry: Boolean,
        wanted: Boolean,
        attempt: Int,
        waitedMillis: Long,
        deadlineMillis: Long = PENDING_NETWORK_DEADLINE_MS,
        deadlineReached: Boolean = false,
    ): PendingNetworkDial {
        val waited = if (deadlineReached) maxOf(waitedMillis, deadlineMillis) else waitedMillis
        if (state == "running") {
            return if (!retry || wanted) PendingNetworkDial.ROUTE else PendingNetworkDial.DROP
        }
        if (retryLanAfterNetworkFailure(attempt, wanted, state)) return PendingNetworkDial.LAN_RETRY
        if (wanted && attempt > 0 && waited >= deadlineMillis) return PendingNetworkDial.LAN_RETRY
        if (waited >= deadlineMillis && !signInInProgress(state) && (!retry || attempt == 0)) {
            return PendingNetworkDial.EXPIRED
        }
        return PendingNetworkDial.WAIT
    }

    /** needsLogin and needsApproval still route when the network later reaches "running". */
    private fun signInInProgress(state: String) = state == "needsLogin" || state == "needsApproval"

    /** An explicit session replaces any pending network dial. A retry keeps the one it armed. */
    fun explicitSessionSupersedesPending(retry: Boolean) = !retry

    /**
     * A pending network dial owns a failed dial only when it is that same Mac.
     * A different Mac keeps its status and fallback, and the pending entry stays put.
     */
    fun pendingOwnsFailedDial(pendingMacID: String?, failedMacID: String?): Boolean =
        pendingMacID != null && pendingMacID == failedMacID
}
