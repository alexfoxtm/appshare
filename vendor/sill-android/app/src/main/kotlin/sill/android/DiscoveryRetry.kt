package sill.android

import sill.protocol.Goodbye
import sill.protocol.Plan
import sill.protocol.Target
import sill.protocol.Tls

/** Backoff for consecutive NSD browser failures. A stable run resets the next wait. */
internal object DiscoveryRetry {
    private val delays = longArrayOf(1_000, 2_000, 4_000, 8_000, 16_000, 30_000)
    private val resolveDelays = longArrayOf(250, 1_000, 2_000, 4_000, 8_000)

    fun nextFailure(previous: Int, ranForMillis: Long): Int =
        if (ranForMillis >= 30_000) 1 else (previous + 1).coerceAtMost(delays.size)

    fun delay(failures: Int): Long = delays[failures.coerceIn(1, delays.size) - 1]

    /** Wait before resolving an announced Mac again after its resolve failed. Capped at 8 s. */
    fun resolveDelay(failures: Int): Long = resolveDelays[failures.coerceIn(1, resolveDelays.size) - 1]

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
        return LanResumePlan(fresh, maxOf(1, attempt), clearUserEnded = true)
    }

    /**
     * A session end during the background hold or resume grace keeps the stream screen and
     * reconnects quietly only for a socket failure with no goodbye, or a Mac goodbye that asked
     * for a reconnect. Every other goodbye takes the foreground path: show the Mac's words,
     * hold the redial, and wait for a quit to register again.
     */
    fun quietResume(revoked: Boolean, goodbye: Goodbye?): Boolean =
        !revoked && (goodbye == null || goodbye.reconnect == true)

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
     * Every other entry past that deadline expires, unless the account state is a sign-in the
     * user is still completing. A sign-in snapshot restarts the clock, so the following
     * "starting" gets its own window. [deadlineReached] covers a timer tick whose measured
     * wait is a millisecond short of the deadline.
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
        if (waited >= deadlineMillis && !signInInProgress(state)) return PendingNetworkDial.EXPIRED
        return PendingNetworkDial.WAIT
    }

    enum class PendingSignIn { HOLD, ABANDON, NONE }

    /**
     * needsLogin and needsApproval hold the pending dial and restart its clock. The status for
     * that hold is the account banner. login-unfinished drops the dial instead.
     */
    fun pendingSignIn(state: String, failure: String?, loginCancelled: Boolean): PendingSignIn = when {
        loginCancelled || failure == "login-unfinished" -> PendingSignIn.ABANDON
        state == "needsLogin" || state == "needsApproval" -> PendingSignIn.HOLD
        else -> PendingSignIn.NONE
    }

    /** needsLogin and needsApproval still route when the network later reaches "running". */
    private fun signInInProgress(state: String) =
        pendingSignIn(state, failure = null, loginCancelled = false) == PendingSignIn.HOLD

    /**
     * One account poll while a dial is pending. [atMillis] is the time since the tap.
     * A sign-in beat restarts the clock at [atMillis].
     */
    data class AccountBeat(val state: String, val atMillis: Long, val failure: String? = null)

    /**
     * Walks account snapshots from the tap. A sign-in beat restarts the clock, so a later
     * "starting" is timed from that beat. An unfinished sign-in drops the dial.
     */
    fun pendingDialAfter(
        beats: List<AccountBeat>,
        retry: Boolean,
        wanted: Boolean,
        attempt: Int,
        deadlineMillis: Long = PENDING_NETWORK_DEADLINE_MS,
    ): PendingNetworkDial {
        var since = 0L
        var decision = PendingNetworkDial.WAIT
        for (beat in beats) {
            if (pendingSignIn(beat.state, beat.failure, loginCancelled = false) == PendingSignIn.ABANDON) {
                return PendingNetworkDial.DROP
            }
            if (signInInProgress(beat.state)) since = beat.atMillis
            decision = pendingNetworkDial(
                beat.state, retry, wanted, attempt,
                waitedMillis = beat.atMillis - since,
                deadlineMillis = deadlineMillis,
            )
            if (decision != PendingNetworkDial.WAIT) return decision
        }
        return decision
    }

    /** An explicit session replaces any pending network dial. A retry keeps the one it armed. */
    fun explicitSessionSupersedesPending(retry: Boolean) = !retry

    /** Tapping a paired Mac replaces any pending network dial before the attempt is cleared. */
    fun pairedTapSupersedesPending() = true

    /**
     * A pending network dial owns a failed dial only when it is that same Mac.
     * A different Mac keeps its status and fallback, and the pending entry stays put.
     */
    fun pendingOwnsFailedDial(pendingMacID: String?, failedMacID: String?): Boolean =
        pendingMacID != null && pendingMacID == failedMacID
}
