package sill.android

import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.PowerManager
import android.os.Process
import android.os.SystemClock
import androidx.annotation.RequiresApi
import androidx.core.content.ContextCompat
import sill.protocol.AudioPlaybackWire
import sill.protocol.Session
import sill.protocol.Source
import sill.protocol.WindowList
import java.nio.ByteBuffer
import java.util.UUID

/**
 * Playback authorization belongs to one authenticated session and one host grant.
 *
 * Hear-only playback uses media attributes and never touches the audio mode. Combined voice chat
 * ([enable] with a voice id) plays as voice communication, holds communication mode only while it
 * runs and only when it entered from normal mode, leaves route choice to the platform, and ends on
 * any focus loss, noisy, screen-off, mode or device-route change. [voiceEnded] then reports the id
 * so the activity also ends the microphone and needs fresh consent.
 */
internal class ScopedAudioOutput(
    context: Context,
    val session: Session,
    private val decoderName: String,
    private val changed: () -> Unit,
    private val voiceEnded: (Long) -> Unit = {},
) : AutoCloseable {
    private data class Subscription(val grant: AudioPlaybackWire.ScopedGrant, val id: String, val voice: Long?)

    private val app = context.applicationContext
    private val main = Handler(Looper.getMainLooper())
    private val manager = app.getSystemService(AudioManager::class.java)
    private val keyguard = app.getSystemService(KeyguardManager::class.java)
    private val power = app.getSystemService(PowerManager::class.java)
    private val gate = Any()
    private val attributes = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
        .setAllowedCapturePolicy(AudioAttributes.ALLOW_CAPTURE_BY_NONE).build()
    private val voiceAttributes = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
        .setAllowedCapturePolicy(AudioAttributes.ALLOW_CAPTURE_BY_NONE).build()
    private val interruption = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = stop()
    }
    /** API 31+: another owner (a call, another app) moving the mode ends voice chat at once. */
    private var modeWatch: Any? = null
    private val routeWatch = object : AudioDeviceCallback() {
        override fun onAudioDevicesRemoved(removed: Array<out AudioDeviceInfo>) {
            synchronized(gate) { if (listening?.voice != null && removed.isNotEmpty()) stopLocked() }
        }
    }

    private var closed = false
    private var foreground = false
    private var grant: AudioPlaybackWire.ScopedGrant? = null
    private var listening: Subscription? = null
    private var permit = 0L
    private var format: AudioPlaybackWire.Format? = null
    private var generation = 0L
    private var lastOutputAt: Long? = null
    private var pending = 0
    private var focus: AudioFocusRequest? = null
    private var receiverRegistered = false
    private var modeOwned = false
    private var voiceWatching = false
    private var muted = false
    private var track: AudioTrack? = null
    private var thread: HandlerThread? = null
    private var worker: Handler? = null

    // Only the worker owns the codec. The generation checks fence it at the AudioTrack boundary.
    private var decoder: EldAudioDecoder? = null
    private var decoderGeneration = -1L
    private var nextSequence: UInt? = null

    fun setForeground(value: Boolean) = synchronized(gate) {
        foreground = value
        if (!value) stopLocked()
    }

    fun observe(list: WindowList) = synchronized(gate) {
        val latest = scope(list)
        if (latest != grant) {
            stopLocked()
            grant = latest
            changed()
        }
    }

    fun currentGrant(): String? = synchronized(gate) { grant?.token }
    fun isListening(): Boolean = synchronized(gate) { listening != null }
    /** The voice id of a running voice-chat subscription, or null for hear-only or none. */
    fun voiceId(): Long? = synchronized(gate) { listening?.voice }
    fun isMuted(): Boolean = synchronized(gate) { muted }

    /** Voice chat only: silences the speaker side locally. The subscription, focus and mode stay. */
    fun setMuted(expectedGrant: String, value: Boolean): Boolean = synchronized(gate) {
        val current = listening ?: return false
        if (current.voice == null || current.grant.token != expectedGrant) return false
        if (muted != value) {
            muted = value
            track?.let { runCatching { if (value) { it.pause(); it.flush() } else it.play() } }
            changed()
        }
        true
    }

    /**
     * Hear-only when [voice] is null. On an app window, a voice id replaces hear-only playback with
     * voice communication when the system audio mode is available. Mirror only supports hear-only.
     */
    fun enable(expectedGrant: String, voice: Long? = null): Boolean = synchronized(gate) {
        val current = grant ?: return false
        if (current.token != expectedGrant || !canPlay() || scope(session.windowList) != current) return false
        if (voice != null && current.source !is Source.Window) return false
        listening?.let { if (it.grant == current && it.voice == voice) return true }
        stopLocked()
        val audio = manager ?: return false
        if (voice != null && !VoiceAudioMode.mayEnter(audio.mode)) return false

        val stamp = ++permit
        val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
            .setAudioAttributes(if (voice != null) voiceAttributes else attributes)
            .setWillPauseWhenDucked(true)
            .setOnAudioFocusChangeListener({ change ->
                if (change < 0) synchronized(gate) { if (permit == stamp) stopLocked() }
            }, main)
            .build()
        if (audio.requestAudioFocus(request) != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) return false
        focus = request
        if (voice != null) {
            // Rechecked after focus: a call that started meanwhile keeps its mode.
            if (!VoiceAudioMode.mayEnter(audio.mode)) {
                stopLocked()
                return false
            }
            audio.mode = AudioManager.MODE_IN_COMMUNICATION
            modeOwned = audio.mode == AudioManager.MODE_IN_COMMUNICATION
            if (!modeOwned) {
                stopLocked()
                return false
            }
            try {
                if (Build.VERSION.SDK_INT >= 31) watchMode(audio)
                audio.registerAudioDeviceCallback(routeWatch, main)
                voiceWatching = true
            } catch (_: RuntimeException) {
                stopLocked()
                return false
            }
        }
        val filter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY).apply { addAction(Intent.ACTION_SCREEN_OFF) }
        try {
            ContextCompat.registerReceiver(app, interruption, filter, ContextCompat.RECEIVER_NOT_EXPORTED)
            receiverRegistered = true
        } catch (_: RuntimeException) {
            stopLocked()
            return false
        }
        val subscription = Subscription(current, UUID.randomUUID().toString(), voice)
        muted = false
        listening = subscription
        if (!session.listenForScopedAudio(current.token, subscription.id, true) {
                synchronized(gate) { permit == stamp && listening == subscription && canPlay() && scope(session.windowList) == current }
            }) {
            stopLocked()
            return false
        }
        changed()
        true
    }

    fun receive(payload: ByteArray): Unit = synchronized(gate) {
        val current = listening ?: return
        if (!canPlay() || scope(session.windowList) != current.grant) {
            stopLocked()
            return
        }
        when (payload.firstOrNull()?.toInt()) {
            AudioPlaybackWire.FORMAT -> {
                val header = AudioPlaybackWire.formatHeader(payload) ?: return stopLocked()
                if (header["grant"] != current.grant.token || header["subscription"] != current.id) return
                val next = AudioPlaybackWire.format(header, current.grant, current.id) ?: return stopLocked()
                val old = format
                if (old?.epoch == next.epoch) {
                    if (old.framesPerPacket != next.framesPerPacket || old.primingFrames != next.primingFrames ||
                        !old.asc.contentEquals(next.asc)) stopLocked()
                    return
                }
                resetMediaLocked()
                format = next
            }
            AudioPlaybackWire.PACKETS -> {
                val currentFormat = format ?: return
                val next = AudioPlaybackWire.packets(payload) ?: return stopLocked()
                if (currentFormat.epoch != next.epoch) return
                if (next.frames.size > MAX_QUEUED_PACKETS || pending + next.frames.size > MAX_QUEUED_PACKETS) return
                val stamp = generation
                val arrived = SystemClock.elapsedRealtime()
                pending += next.frames.size
                audioWorker().post {
                    try {
                        if (SystemClock.elapsedRealtime() - arrived <= MAX_DELAY_MS) play(stamp, currentFormat, next)
                    } catch (_: Exception) {
                        synchronized(gate) { if (generation == stamp) stopLocked() }
                    } finally {
                        synchronized(gate) { if (generation == stamp) pending -= next.frames.size }
                    }
                }
            }
            null -> stopLocked()
            else -> Unit
        }
    }

    fun stop(expectedGrant: String? = null) = synchronized(gate) {
        if (expectedGrant == null || listening?.grant?.token == expectedGrant) stopLocked()
    }

    fun fence() = synchronized(gate) {
        stopLocked()
        grant = null
        changed()
    }

    override fun close(): Unit = synchronized(gate) {
        if (closed) return@synchronized
        closed = true
        stopLocked()
        grant = null
        thread?.quitSafely()
    }

    private fun canPlay() = !closed && foreground && !session.isEnded && power?.isInteractive == true && keyguard?.isDeviceLocked == false

    private fun scope(list: WindowList?) = AudioPlaybackWire.scopedGrant(list, session.admitsViewerMirror(list))

    private fun stopLocked() {
        val previous = listening
        if (previous == null && focus == null && !modeOwned && !voiceWatching) return
        listening = null
        muted = false
        permit++
        resetMediaLocked()
        if (receiverRegistered) {
            app.unregisterReceiver(interruption)
            receiverRegistered = false
        }
        if (voiceWatching) {
            if (Build.VERSION.SDK_INT >= 31) unwatchMode()
            runCatching { manager?.unregisterAudioDeviceCallback(routeWatch) }
            voiceWatching = false
        }
        if (modeOwned) {
            modeOwned = false
            manager?.let { audio -> VoiceAudioMode.restoreTo(true, audio.mode)?.let { runCatching { audio.mode = it } } }
        }
        focus?.let { manager?.abandonAudioFocusRequest(it) }
        focus = null
        if (previous != null) {
            session.listenForScopedAudio(previous.grant.token, previous.id, false)
            changed()
            previous.voice?.let { id -> main.post { voiceEnded(id) } }
        }
    }

    @RequiresApi(31)
    private fun watchMode(audio: AudioManager) {
        val listener = AudioManager.OnModeChangedListener { mode ->
            synchronized(gate) { if (modeOwned && mode != VoiceAudioMode.IN_COMMUNICATION) stopLocked() }
        }
        audio.addOnModeChangedListener(ContextCompat.getMainExecutor(app), listener)
        modeWatch = listener
    }

    @RequiresApi(31)
    private fun unwatchMode() {
        (modeWatch as? AudioManager.OnModeChangedListener)?.let { runCatching { manager?.removeOnModeChangedListener(it) } }
        modeWatch = null
    }

    fun recentOutput(expected: String): Boolean? = synchronized(gate) {
        val current = listening ?: return@synchronized null
        if (!canPlay() || current.grant.token != expected || scope(session.windowList) != current.grant || muted) {
            return@synchronized null
        }
        lastOutputAt?.let { SystemClock.elapsedRealtime() - it <= 2_000 } ?: false
    }

    private fun resetMediaLocked() {
        generation++
        lastOutputAt = null
        format = null
        pending = 0
        worker?.removeCallbacksAndMessages(null)
        worker?.postAtFrontOfQueue { releaseDecoder() }
        val output = track
        track = null
        if (output != null) {
            runCatching {
                output.pause()
                output.flush()
            }
            output.release()
        }
    }

    private fun audioWorker(): Handler = worker ?: Handler(HandlerThread("appshare-audio", Process.THREAD_PRIORITY_AUDIO).let {
        it.start()
        thread = it
        it.looper
    }).also { worker = it }

    private fun play(stamp: Long, format: AudioPlaybackWire.Format, packets: AudioPlaybackWire.Packets) {
        if (!canDecode(stamp)) return
        if (decoderGeneration != stamp || packets.segmentStart || nextSequence != packets.sequence) {
            releaseDecoder()
            // A decoder joining mid-segment needs one packet to restore its overlap state.
            val skip = if (packets.segmentStart) format.primingFrames else format.framesPerPacket
            decoder = EldAudioDecoder(decoderName, format, skip)
            decoderGeneration = stamp
        }
        val codec = checkNotNull(decoder)
        for (packet in packets.frames) {
            if (!canDecode(stamp)) return
            if (!codec.decode(packet) { pcm -> present(stamp, pcm) }) {
                // A busy decoder lost this part of the segment. Re-prime on the next batch.
                releaseDecoder()
                return
            }
        }
        nextSequence = packets.sequence + packets.frames.size.toUInt()
    }

    private fun canDecode(stamp: Long): Boolean = synchronized(gate) {
        val current = listening ?: return false
        if (stamp != generation) return false
        if (canPlay() && scope(session.windowList) == current.grant) return true
        stopLocked()
        false
    }

    private fun releaseDecoder() {
        decoder?.let { runCatching { it.close() } }
        decoder = null
        decoderGeneration = -1L
        nextSequence = null
    }

    private fun present(stamp: Long, pcm: ByteBuffer): Unit = synchronized(gate) {
        val current = listening ?: return
        if (stamp != generation) return
        if (!canPlay() || scope(session.windowList) != current.grant) {
            stopLocked()
            return
        }
        if (muted) return
        val output = track ?: openTrack(current.voice != null).also {
            track = it
            it.play()
        }
        // The sink is bounded. On a burst, leave audio that cannot be written promptly behind.
        val byteCount = output.write(pcm, pcm.remaining(), AudioTrack.WRITE_NON_BLOCKING)
        check(byteCount >= 0 && byteCount % EldAudioDecoder.PCM_FRAME_BYTES == 0)
        if (byteCount > 0) lastOutputAt = SystemClock.elapsedRealtime()
    }

    private fun openTrack(voice: Boolean): AudioTrack {
        val mask = AudioFormat.CHANNEL_OUT_STEREO
        val encoding = AudioFormat.ENCODING_PCM_16BIT
        val minBytes = AudioTrack.getMinBufferSize(AudioPlaybackWire.SAMPLE_RATE, mask, encoding)
        check(minBytes > 0)
        val room = AudioPlaybackWire.SAMPLE_RATE * EldAudioDecoder.PCM_FRAME_BYTES / 25 // 40 ms
        return AudioTrack.Builder().setAudioAttributes(if (voice) voiceAttributes else attributes)
            .setAudioFormat(AudioFormat.Builder().setSampleRate(AudioPlaybackWire.SAMPLE_RATE).setChannelMask(mask)
                .setEncoding(encoding).build())
            .setBufferSizeInBytes(maxOf(minBytes, room)).setTransferMode(AudioTrack.MODE_STREAM).build().also {
                if (it.state != AudioTrack.STATE_INITIALIZED) {
                    it.release()
                    error("AudioTrack initialization failed")
                }
                if (Build.VERSION.SDK_INT >= 31) it.startThresholdInFrames = AudioPlaybackWire.SAMPLE_RATE / 50
            }
    }

    private companion object {
        const val MAX_QUEUED_PACKETS = 20
        const val MAX_DELAY_MS = 200
    }
}
