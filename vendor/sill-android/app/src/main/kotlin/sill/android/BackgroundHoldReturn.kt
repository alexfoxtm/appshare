package sill.android

import android.os.Bundle

/**
 * What the five-minute background hold needs after Android ends the process: which saved Mac
 * to dial again, over the route kind the session had, and how long the Mac still holds it.
 *
 * Only an opaque Mac id, the route kind, a viewer mode id and the hold clock are written to
 * the saved instance state. No key, fingerprint, address, account or traffic is kept there.
 */
internal data class BackgroundHoldReturn(
    val macID: String,
    val embedded: Boolean,
    val viewerMode: String?,
    val startedAt: Long,
    val deadline: Long,
) {
    /**
     * The hold survives process death, not a reboot: [startedAt] and [deadline] are elapsed
     * realtime, so a clock that now reads before the start means the hold cannot be trusted.
     */
    fun liveAt(now: Long): Boolean = now >= startedAt && now < deadline

    fun toBundle(): Bundle = Bundle().apply {
        putString(KEY_MAC, macID)
        putBoolean(KEY_EMBEDDED, embedded)
        putString(KEY_VIEWER_MODE, viewerMode)
        putLong(KEY_STARTED, startedAt)
        putLong(KEY_DEADLINE, deadline)
    }

    companion object {
        private const val KEY_MAC = "mac"
        private const val KEY_EMBEDDED = "embedded"
        private const val KEY_VIEWER_MODE = "viewerMode"
        private const val KEY_STARTED = "started"
        private const val KEY_DEADLINE = "deadline"

        /**
         * The hold to carry across process death, or null when there is none: no Mac, no hold,
         * a session the person ended, or a reconnect the Mac already held.
         */
        fun capture(
            macID: String?,
            embedded: Boolean,
            viewerMode: String?,
            startedAt: Long,
            holdMs: Long,
            userEnded: Boolean,
            autoHold: Boolean,
        ): BackgroundHoldReturn? {
            if (macID.isNullOrEmpty() || startedAt <= 0L || holdMs <= 0L) return null
            if (userEnded || autoHold) return null
            return BackgroundHoldReturn(macID, embedded, viewerMode, startedAt, startedAt + holdMs)
        }

        fun fromBundle(bundle: Bundle?): BackgroundHoldReturn? {
            val mac = bundle?.getString(KEY_MAC)?.takeIf { it.isNotEmpty() } ?: return null
            val started = bundle.getLong(KEY_STARTED)
            val deadline = bundle.getLong(KEY_DEADLINE)
            if (started <= 0L || deadline <= started) return null
            return BackgroundHoldReturn(
                macID = mac,
                embedded = bundle.getBoolean(KEY_EMBEDDED),
                viewerMode = bundle.getString(KEY_VIEWER_MODE),
                startedAt = started,
                deadline = deadline,
            )
        }
    }
}
