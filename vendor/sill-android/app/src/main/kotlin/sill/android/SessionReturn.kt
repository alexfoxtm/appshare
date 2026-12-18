package sill.android

import sill.protocol.PairedMac
import sill.protocol.Target

/**
 * What an Android recreation carries from one MainActivity to the next through
 * [android.app.Activity.onRetainNonConfigurationInstance]. The live session, decoder and
 * executor stay with the old instance (it closes them); the new one dials the same Mac
 * again inside the Mac's background hold and asks for the same viewer mode.
 *
 * This is in memory only. A process death has no retained instance, so its hold behaviour
 * is unchanged.
 */
internal class SessionReturn(
    val name: String,
    val target: Target,
    val mac: PairedMac?,
    val nodeID: String?,
    val viewerMode: ViewerMode?,
    /** When the Mac's background hold ends, on [android.os.SystemClock.elapsedRealtime]. */
    val holdDeadline: Long,
    val autoHold: Boolean,
) {
    fun expired(now: Long): Boolean = now >= holdDeadline

    /** The mode is only meaningful for a paired Mac: a plain door has no viewer modes. */
    fun viewerModeToResume(): Pair<PairedMac, ViewerMode>? {
        val peer = mac ?: return null
        val mode = viewerMode ?: return null
        return peer to mode
    }

    companion object {
        /**
         * [holdStartedAt] is when the background hold began, or 0 if this recreation happened
         * before onStop set one (then the full hold starts now). An ended session is not carried:
         * it was the person's choice, or the hold already expired.
         */
        fun of(
            sessionActive: Boolean,
            userEnded: Boolean,
            name: String,
            target: Target,
            mac: PairedMac?,
            nodeID: String?,
            viewerMode: ViewerMode?,
            holdStartedAt: Long,
            now: Long,
            holdMs: Long,
            autoHold: Boolean,
        ): SessionReturn? {
            if (!sessionActive || userEnded) return null
            val deadline = if (holdStartedAt > 0L) holdStartedAt + holdMs else now + holdMs
            return SessionReturn(name, target, mac, nodeID, viewerMode, deadline, autoHold)
        }
    }
}
