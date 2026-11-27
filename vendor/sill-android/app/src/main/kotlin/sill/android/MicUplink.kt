package sill.android

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import sill.protocol.Kind
import sill.protocol.MicCaptureMode
import sill.protocol.MicCodec
import sill.protocol.MicDatagram
import sill.protocol.MicPanel
import sill.protocol.MicSession
import sill.protocol.MicState
import sill.protocol.WindowList
import java.util.ArrayDeque
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Kind 48 for one session. This class does not touch [sill.protocol.Session] or [MainActivity].
 *
 * The activity owns both and wires them like this:
 *
 * ```
 * val mic = MicUplink(this, send = { payload, timestamp, current ->
 *     session?.sendAt(Kind.MICROPHONE, payload, timestamp, current)
 * })
 *
 * // SessionListener, on the reader thread is fine:
 * override fun onWindowList(list: WindowList) { mic.onWindowList(list) }
 * override fun onHostSettings(state: Map<String, Any?>) { mic.onHostSettings(state) }
 * override fun onConnected(session: Session) { mic.setSessionActive(true) }
 * override fun onEnded(goodbye: Goodbye?, error: Throwable?) { mic.setSessionActive(false) }
 *
 * // Activity lifecycle. Consent stays off until MicConsentRow reports it. Do not persist it.
 * override fun onResume() { mic.setInForeground(true) }
 * override fun onPause() { mic.setInForeground(false) } // stops AudioRecord; sends pause=background
 * override fun onDestroy() { mic.close() }
 *
 * // Runtime permission. Manifest already declares RECORD_AUDIO.
 * override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, results: IntArray) {
 *     if (requestCode == MicUplink.PERMISSION_REQUEST) {
 *         mic.setPermissionGranted(results.firstOrNull() == PackageManager.PERMISSION_GRANTED)
 *     }
 * }
 * ```
 *
 * Kind 48 type 1 (a codec-less offer, with `claim` only on the consent rising edge) can go out
 * while the Mac is idle or using another microphone, so the Mac can move to inUse. Type 2 and
 * [MicCapture] stay closed until consent, an active session, RECORD_AUDIO, foreground, generation
 * exactly 1, and host state inUse. pcm-s16le wins whenever that codec is advertised.
 *
 * [send] rechecks the supplied generation predicate when it writes to the socket.
 * At most two packet messages are waiting on that write. Format and end stay in order with them.
 * No samples are logged or stored.
 */
class MicUplink(
    context: Context,
    private val send: (payload: ByteArray, timestamp: Double, current: () -> Boolean) -> Unit,
    makesAacEld: Boolean = MicAacEld.encoderName() != null,
    /** Main thread: consent is on but the platform or the recorder refused the microphone. */
    private val onPermissionLost: () -> Unit = {},
    /** Main thread: local capture state (e.g. Android audio-input silencing) changed. */
    private val onStateChanged: () -> Unit = {},
) {
    private val app = context.applicationContext
    private val handler = Handler(Looper.getMainLooper())
    private val gate = Any()
    private val logic = MicSession(makesAacEld, lastEpoch = (System.nanoTime() and 0xFFFF).toInt())
    private val closed = AtomicBoolean(false)
    /** Cleared when the recorder rejects a grant the platform still reports, until the activity sets it again. */
    @Volatile private var trustOsGrant = true
    private var externalBusy = false
    private var recorderSilenced = false
    private data class Queued(val message: MicDatagram, val generation: Long)
    @Volatile private var generation = 0L
    private val out = ArrayDeque<Queued>()
    @Suppress("PLATFORM_CLASS_MAPPED_TO_KOTLIN")
    private val outLock = Object()
    private val stopToken = Queued(MicDatagram(ByteArray(0), Double.NaN, packets = false), -1L)

    private val capture = MicCapture(
        onPcm = { frames, first, segment ->
            synchronized(gate) { if (captureAllowed()) emit(logic.pushPcm(frames, first, segment)) }
        },
        onAacFormat = { cookie, priming, frames, bitrate ->
            val decision = synchronized(gate) {
                logic.noteAacFormat(cookie, priming, frames, bitrate, System.currentTimeMillis())
                    .also { if (captureAllowed()) emit(it.messages) }
            }
            val ok = decision.capture == MicCaptureMode.AAC
            if (!ok) handler.post { refresh() }
            ok
        },
        onAac = { packets, first, segment ->
            synchronized(gate) { if (captureAllowed()) emit(logic.pushAac(packets, first, segment)) }
        },
        recordingAllowed = { permissionGranted() },
        onSilencedChanged = ::recorderSilenceChanged,
        onEnded = { if (!closed.get()) handler.post { refresh() } },
        onFailure = { codec, why ->
            handler.post {
                if (closed.get()) return@post
                val changed = synchronized(gate) {
                    val recorderChanged = refreshRecorderSilence()
                    if (why == "SecurityException" || !permissionGranted()) {
                        trustOsGrant = false
                        logic.setPermissionGranted(false)
                    } else logic.markCaptureBroken(codec)
                    recorderChanged
                }
                refresh() // reports onPermissionLost while consent is still on
                if (changed && !closed.get()) onStateChanged()
            }
        },
    )

    private val sender = Thread({
        while (true) {
            val queued = synchronized(outLock) {
                while (out.isEmpty()) {
                    try {
                        outLock.wait()
                    } catch (_: InterruptedException) {
                        return@synchronized stopToken
                    }
                }
                out.removeFirst()
            }
            val message = queued.message
            if (message.timestamp.isNaN()) break
            try {
                if (queued.generation == generation) send(message.payload, message.timestamp) { queued.generation == generation }
            } catch (_: Exception) {
                // The session owner sees the socket error. Do not keep the permit.
            } finally {
                if (message.packets) synchronized(gate) { logic.onPacketsWritten() }
            }
        }
    }, "sill-mic-send").also { it.isDaemon = true; it.start() }

    fun setConsent(on: Boolean) = update {
        val revoking = !on && logic.snapshot().consent
        if (revoking) generation++
        if (!on) {
            recorderSilenced = false
            logic.setMicrophoneBusy(externalBusy)
        }
        logic.setConsent(on)
        if (revoking) emit(logic.evaluate(System.currentTimeMillis()).messages)
    }
    fun setSessionActive(on: Boolean) = update {
        if (!on) {
            recorderSilenced = false
            logic.setMicrophoneBusy(externalBusy)
        }
        logic.setSessionActive(on)
    }
    fun setPermissionGranted(on: Boolean) = update {
        trustOsGrant = true
        if (!on) {
            recorderSilenced = false
            logic.setMicrophoneBusy(externalBusy)
        }
        logic.setPermissionGranted(on)
    }
    fun setInForeground(on: Boolean) = update {
        val leaving = !on && logic.snapshot().let { it.foreground && it.consent }
        if (leaving) generation++
        if (!on) {
            recorderSilenced = false
            logic.setMicrophoneBusy(externalBusy)
        }
        logic.setInForeground(on)
        if (leaving) emit(logic.evaluate(System.currentTimeMillis()).messages)
    }

    /** A phone call or another app holds the microphone. Sends pause=busy and stops the recorder. */
    fun setMicrophoneBusy(on: Boolean) {
        update {
            val entering = on && !logic.snapshot().microphoneBusy
            if (entering) generation++
            externalBusy = on
            logic.setMicrophoneBusy(externalBusy || recorderSilenced)
            if (entering) emit(logic.evaluate(System.currentTimeMillis()).messages)
        }
        handler.post { if (!closed.get()) onStateChanged() }
    }

    fun onWindowList(list: WindowList) = update { logic.setMicrophoneGeneration(list.microphone) }

    fun onHostSettings(json: Map<String, Any?>) = update { logic.setHost(MicState.parse(json)) }

    fun panel(): MicPanel = synchronized(gate) { logic.panel() }

    fun close() {
        if (!closed.compareAndSet(false, true)) return
        handler.removeCallbacksAndMessages(null)
        capture.stop()
        synchronized(gate) {
            if (logic.snapshot().consent) generation++
            recorderSilenced = false
            externalBusy = false
            logic.setMicrophoneBusy(false)
            logic.setConsent(false)
            logic.setSessionActive(false)
            emit(logic.evaluate(System.currentTimeMillis()).messages)
        }
        synchronized(outLock) {
            out.add(stopToken)
            outLock.notifyAll()
        }
        sender.join(1_000)
    }

    private fun update(block: () -> Unit) {
        if (closed.get()) return
        synchronized(gate) { block() }
        handler.post { refresh() }
    }

    private fun recorderSilenceChanged() {
        if (closed.get()) return
        val changed = synchronized(gate) { refreshRecorderSilence() }
        if (changed) handler.post {
            if (!closed.get()) {
                refresh()
                onStateChanged()
            }
        }
    }

    /** Under gate. Read the live recorder so a dead recorder or delayed callback cannot latch busy. */
    private fun refreshRecorderSilence(): Boolean {
        val silenced = capture.isLiveAndSilenced
        if (recorderSilenced == silenced || (silenced && !captureAllowed())) return false
        val entering = silenced && !logic.snapshot().microphoneBusy
        if (entering) generation++
        recorderSilenced = silenced
        logic.setMicrophoneBusy(externalBusy || silenced)
        if (entering) emit(logic.evaluate(System.currentTimeMillis()).messages)
        return true
    }

    private fun refresh() {
        if (closed.get()) return
        // The platform grant is the gate. Consent still has to be on before any kind 48 is written.
        val lost = synchronized(gate) {
            val granted = permissionGranted() && trustOsGrant
            logic.setPermissionGranted(granted)
            !granted && logic.snapshot().consent
        }
        if (lost) {
            onPermissionLost()
            if (closed.get()) return
        }
        val (decision, keepSilenced, silenceChanged) = synchronized(gate) {
            val changed = refreshRecorderSilence()
            val decision = logic.evaluate(System.currentTimeMillis()).also { emit(it.messages) }
            val keepSilenced = MicBusyPolicy.keepSilencedRecorder(logic.snapshot(), externalBusy, recorderSilenced)
            Triple(decision, keepSilenced, changed)
        }
        val want = when (decision.capture) {
            MicCaptureMode.OFF -> MicCapture.Mode.OFF
            MicCaptureMode.PCM -> MicCapture.Mode.PCM
            MicCaptureMode.AAC -> MicCapture.Mode.AAC
        }
        var cleared = false
        if ((want == MicCapture.Mode.OFF && !keepSilenced) || !permissionGranted()) {
            capture.stop()
            cleared = synchronized(gate) {
                if (recorderSilenced) {
                    recorderSilenced = false
                    logic.setMicrophoneBusy(externalBusy)
                    true
                } else false
            }
        }
        if (want != MicCapture.Mode.OFF && permissionGranted()) capture.ensure(want)
        if (silenceChanged || cleared) onStateChanged()
    }

    private fun permissionGranted(): Boolean =
        app.checkSelfPermission(PERMISSION) == PackageManager.PERMISSION_GRANTED

    private fun captureAllowed(): Boolean = logic.snapshot().let {
        it.consent && it.foreground && it.sessionActive && it.permissionGranted && !it.microphoneBusy &&
            it.microphoneGeneration == MicCodec.GENERATION && it.host?.wanted == true
    }

    private fun emit(messages: List<MicDatagram>) {
        if (messages.isEmpty()) return
        synchronized(outLock) {
            for (message in messages) out.add(Queued(message, generation))
            outLock.notifyAll()
        }
    }

    companion object {
        const val PERMISSION = Manifest.permission.RECORD_AUDIO
        const val PERMISSION_REQUEST = 48
        const val KIND = Kind.MICROPHONE
    }
}
