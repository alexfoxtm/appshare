package sill.android

import sill.protocol.AudioPlaybackWire
import sill.protocol.MicCodec
import sill.protocol.MicSnapshot
import sill.protocol.Source
import sill.protocol.WindowList

/**
 * Device microphone consent for one scoped window. [owner] is the exact session object, [launch]
 * the Mac's launch, [micToken] the host's live `scopedMic` grant and [nonce] this arming alone.
 * [audioGrant] is set only for combined voice chat, which also needs that `scopedAudio` grant.
 * Pure, so the rules are unit tested without a device.
 */
internal class MicScope private constructor(
    val owner: Any,
    val launch: String?,
    val window: Source.Window,
    val micToken: String,
    val audioGrant: String?,
    val nonce: Long,
) {
    val combined: Boolean get() = audioGrant != null

    /** True while this consent may still produce samples for [list] on [session]. */
    fun matches(session: Any?, list: WindowList?): Boolean =
        session === owner && list != null && MicScopes.micGrant(list) == micToken &&
            list.active == window && list.launchID == launch &&
            (audioGrant == null || AudioPlaybackWire.grant(list) == audioGrant)

    companion object {
        /**
         * Null when [list] is not a scoped, unlocked window with microphone generation 1 and a live
         * `scopedMic`. A scoped host that predates `scopedMic` fails closed. [audioGrant] must equal
         * the list's live `scopedAudio` grant when given.
         */
        fun arm(owner: Any, list: WindowList?, audioGrant: String?, nonce: Long): MicScope? {
            if (list == null) return null
            val token = MicScopes.micGrant(list) ?: return null
            val window = list.active as? Source.Window ?: return null
            if (audioGrant != null && AudioPlaybackWire.grant(list) != audioGrant) return null
            return MicScope(owner, list.launchID, window, token, audioGrant, nonce)
        }
    }
}

internal object MicScopes {
    fun micGrant(list: WindowList?): String? {
        if (list?.scopedWindow != true || list.locked == true || list.microphone != 1) return null
        if (list.active !is Source.Window) return null
        return list.scopedMic
    }

    /**
     * Whether kind 48 samples may go out now. A stock (unscoped) host keeps its upstream rule. A
     * scoped host needs a live scope for this exact session. End always goes.
     */
    fun sendAllowed(scope: MicScope?, session: Any?, list: WindowList?, ending: Boolean): Boolean = when {
        ending -> true
        scope != null -> scope.matches(session, list)
        else -> list?.scopedWindow != true
    }

    /** Whether the plain Share Microphone switch arms unscoped consent (stock host only). */
    fun unscoped(list: WindowList?): Boolean = list != null && list.scopedWindow != true
}

/**
 * Android audio mode ownership for combined voice chat. AppShare enters communication mode only
 * from normal mode, so a phone call, ringtone or another app's call is never taken over, and puts
 * normal mode back only while the mode is still the one it set.
 */
internal object VoiceAudioMode {
    const val NORMAL = 0 // AudioManager.MODE_NORMAL
    const val IN_COMMUNICATION = 3 // AudioManager.MODE_IN_COMMUNICATION

    fun mayEnter(current: Int): Boolean = current == NORMAL

    /** The mode to restore on exit, or null to leave the platform's current mode alone. */
    fun restoreTo(owned: Boolean, current: Int): Int? = if (owned && current == IN_COMMUNICATION) NORMAL else null
}

/** What the Settings sheet shows for app audio and voice chat. Mute never stops voice chat. */
internal data class VoiceUi(val grant: String?, val listening: Boolean, val voice: Boolean, val muted: Boolean) {
    /** Labels in order: the voice button (if any), then the app audio button. */
    fun labels(microphoneAvailable: Boolean): List<String> = when {
        grant == null -> emptyList()
        voice -> listOf(STOP_VOICE, if (muted) UNMUTE else MUTE)
        microphoneAvailable -> listOf(START_VOICE, if (listening) MUTE else HEAR)
        else -> listOf(if (listening) MUTE else HEAR)
    }

    companion object {
        const val START_VOICE = "Use This Device for Voice Chat"
        const val STOP_VOICE = "Stop Voice Chat"
        const val HEAR = "Hear App Audio"
        const val MUTE = "Mute App Audio"
        const val UNMUTE = "Unmute App Audio"
    }
}

/**
 * Guards Android's recorder-scoped AudioRecordingCallback against stale callbacks from a prior or
 * stopped AudioRecord and filters configurations to this recorder's audioSessionId.
 */
internal class RecorderSilenceGuard {
    private var activeGeneration = 0L
    private var activeSessionId: Int? = null
    private var silenced = false

    val isSilenced: Boolean get() = silenced

    fun bind(audioSessionId: Int): Long {
        activeGeneration++
        activeSessionId = audioSessionId
        silenced = false
        return activeGeneration
    }

    fun unbind(): Boolean {
        activeGeneration++
        activeSessionId = null
        val was = silenced
        silenced = false
        return was
    }

    /** Returns the updated silenced state only when [generation] and [activeSessionId] match and state changed. */
    fun onRecordingConfigs(generation: Long, configs: List<Pair<Int, Boolean>>): Boolean? {
        val sessionId = activeSessionId ?: return null
        if (generation != activeGeneration) return null
        val match = configs.firstOrNull { it.first == sessionId } ?: return null
        if (match.second == silenced) return null
        silenced = match.second
        return silenced
    }
}

/**
 * Keeps a silenced AudioRecord attached only while user consent, foreground, active session,
 * permission, and host demand all still hold, so Android's AudioRecordingCallback can report
 * un-silence without sending PCM while silenced and without hidden re-arm after revocation or stop.
 */
internal object MicBusyPolicy {
    fun keepSilencedRecorder(snapshot: MicSnapshot, externalBusy: Boolean, recorderSilenced: Boolean): Boolean =
        recorderSilenced && !externalBusy &&
            snapshot.consent && snapshot.sessionActive && snapshot.permissionGranted &&
            snapshot.foreground && snapshot.microphoneGeneration == MicCodec.GENERATION &&
            snapshot.host?.wanted == true
}
