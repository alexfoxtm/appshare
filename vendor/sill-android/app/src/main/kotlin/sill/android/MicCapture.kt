package sill.android

import android.annotation.SuppressLint
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioRecordingConfiguration
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.os.Process
import android.util.Log
import sill.protocol.MicAsc
import sill.protocol.MicCodec
import java.nio.ByteBuffer
import java.util.concurrent.Executor
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Opens the microphone only after [start]. PCM is 48 kHz mono signed little-endian, 960 bytes a
 * packet. AAC-ELD is used only when a codec on this device advertises that profile and the uplink
 * asked for it. A fold's microphones stay on the platform route for voice communication. Nothing
 * is written to disk.
 */
class MicCapture(
    private val onPcm: (frames: List<ByteArray>, firstSampleMs: Long, segmentStart: Boolean) -> Unit,
    private val onAacFormat: (cookie: ByteArray, primingFrames: Int, framesPerPacket: Int, bitrate: Int) -> Boolean,
    private val onAac: (packets: List<ByteArray>, firstSampleMs: Long, segmentStart: Boolean) -> Unit,
    private val onFailure: (codec: String, why: String) -> Unit,
    private val recordingAllowed: () -> Boolean = { true },
    private val onSilencedChanged: () -> Unit = {},
    private val onEnded: () -> Unit,
) {
    @Volatile private var running = false
    @Volatile private var stopRequested = false
    @Volatile private var silenced = false
    @Volatile var mode: Mode = Mode.OFF
        private set
    private var thread: Thread? = null
    private val failureSent = AtomicBoolean(false)
    private val recordLock = Any()
    private var active: AudioRecord? = null
    private var recordingCallback: AudioManager.AudioRecordingCallback? = null
    private val silenceGuard = RecorderSilenceGuard()
    private val callbackExecutor = Executor { it.run() }

    internal val isLiveAndSilenced: Boolean
        get() = synchronized(recordLock) {
            running && !stopRequested && active != null && silenceGuard.isSilenced
        }

    enum class Mode { OFF, PCM, AAC }

    fun ensure(want: Mode) {
        if (want == Mode.OFF) {
            stop()
            return
        }
        if (running && mode == want) return
        stop()
        start(want)
    }

    fun stop() {
        stopRequested = true
        running = false
        silenced = false
        val t = synchronized(recordLock) {
            silenceGuard.unbind()
            val record = active
            val callback = recordingCallback
            recordingCallback = null
            if (record != null && callback != null) {
                try { record.unregisterAudioRecordingCallback(callback) } catch (_: Exception) {}
            }
            try { record?.stop() } catch (_: Exception) {}
            thread.also { thread = null }
        }
        t?.join(1_000)
        mode = Mode.OFF
    }

    private fun start(want: Mode) {
        if (want == Mode.AAC && MicAacEld.encoderName() == null) {
            fail(MicCodec.AAC_ELD, "no AAC-ELD encoder")
            return
        }
        stopRequested = false
        failureSent.set(false)
        running = true
        mode = want
        val worker = Thread({
            try {
                Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
                if (want == Mode.PCM) loopPcm() else loopAac()
            } catch (e: Exception) {
                if (!stopRequested) fail(if (want == Mode.PCM) MicCodec.PCM_S16LE else MicCodec.AAC_ELD, e.javaClass.simpleName)
            } finally {
                val ended = synchronized(recordLock) {
                    if (thread !== Thread.currentThread() || !running || stopRequested) false
                    else {
                        running = false
                        true
                    }
                }
                if (ended) onEnded()
            }
        }, "sill-mic-capture")
        worker.isDaemon = true
        synchronized(recordLock) { thread = worker }
        worker.start()
    }

    @SuppressLint("MissingPermission")
    private fun loopPcm() {
        val record = openRecord() ?: run {
            fail(MicCodec.PCM_S16LE, "AudioRecord")
            return
        }
        var canceller: AcousticEchoCanceler? = null
        if (!publish(record)) return
        try {
            if (!recordingAllowed()) {
                fail(MicCodec.PCM_S16LE, "SecurityException")
                return
            }
            canceller = attachEchoCanceller(record)
            val generation = attachSilenceCallback(record) ?: return
            record.startRecording()
            if (record.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
                fail(MicCodec.PCM_S16LE, "not recording")
                return
            }
            checkInitialSilence(record, generation)
            readLoop(record, MicCodec.PCM_S16LE) { frames, first, segment -> onPcm(frames, first, segment) }
        } finally {
            releaseEchoCanceller(canceller)
            release(record)
        }
    }

    /** Platform AEC on this recorder's session when the device has one; null otherwise. */
    private fun attachEchoCanceller(record: AudioRecord): AcousticEchoCanceler? {
        if (!AcousticEchoCanceler.isAvailable()) return null
        val effect = try {
            AcousticEchoCanceler.create(record.audioSessionId)
        } catch (_: RuntimeException) {
            null
        } ?: return null
        return try {
            effect.enabled = true
            effect
        } catch (_: RuntimeException) {
            releaseEchoCanceller(effect)
            null
        }
    }

    private fun releaseEchoCanceller(effect: AcousticEchoCanceler?) {
        if (effect == null) return
        try { effect.enabled = false } catch (_: RuntimeException) {}
        try { effect.release() } catch (_: RuntimeException) {}
    }

    /** False when [stop] already ran: the recorder is released and the loop must not start. */
    private fun publish(record: AudioRecord): Boolean {
        synchronized(recordLock) {
            if (stopRequested) {
                record.release()
                return false
            }
            active = record
            return true
        }
    }

    @SuppressLint("MissingPermission")
    private fun loopAac() {
        val name = MicAacEld.encoderName() ?: run {
            fail(MicCodec.AAC_ELD, "no AAC-ELD encoder")
            return
        }
        val codec = try {
            MediaCodec.createByCodecName(name)
        } catch (e: Exception) {
            fail(MicCodec.AAC_ELD, "create")
            return
        }
        val record = openRecord() ?: run {
            codec.release()
            fail(MicCodec.AAC_ELD, "AudioRecord")
            return
        }
        if (!publish(record)) {
            codec.release()
            return
        }
        var canceller: AcousticEchoCanceler? = null
        try {
            val format = MediaFormat.createAudioFormat(MIME, MicCodec.SAMPLE_RATE, MicCodec.CHANNELS)
            format.setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectELD)
            format.setInteger(MediaFormat.KEY_BIT_RATE, MicCodec.AAC_BITRATE)
            format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, MicCodec.PCM_PACKET_BYTES)
            codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            codec.start()
            if (!recordingAllowed()) {
                fail(MicCodec.AAC_ELD, "SecurityException")
                return
            }
            canceller = attachEchoCanceller(record)
            val generation = attachSilenceCallback(record) ?: return
            record.startRecording()
            if (record.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
                fail(MicCodec.AAC_ELD, "not recording")
                return
            }
            checkInitialSilence(record, generation)
            encodeLoop(record, codec)
        } catch (e: Exception) {
            if (!stopRequested) fail(MicCodec.AAC_ELD, "configure")
        } finally {
            try { codec.stop() } catch (_: Exception) {}
            codec.release()
            releaseEchoCanceller(canceller)
            release(record)
        }
    }

    private fun encodeLoop(record: AudioRecord, codec: MediaCodec) {
        var announced = false
        var cookie = cookieOf(codec.outputFormat)
        var priming = primingOf(codec.outputFormat)
        val pending = ArrayList<ByteArray>(MicCodec.PACKETS_PER_MESSAGE)
        var batchStart = 0L
        var batchSegment = true
        var nextMs: Long? = null
        val one = ByteArray(MicCodec.PCM_PACKET_BYTES)
        var filled = 0
        var wasSilenced = false
        while (running && !stopRequested) {
            val n = record.read(one, filled, one.size - filled)
            if (n < 0) {
                if (!stopRequested) fail(MicCodec.AAC_ELD, "read $n")
                return
            }
            if (silenced) {
                filled = 0
                pending.clear()
                nextMs = null
                wasSilenced = true
                continue
            }
            if (wasSilenced) {
                wasSilenced = false
                announced = false
                pending.clear()
                nextMs = null
            }
            filled += n
            if (filled < one.size) continue
            filled = 0
            if (silenced) continue
            val now = System.currentTimeMillis()
            val predicted = nextMs
            val gap = predicted == null || (now - MicTimeStep) - predicted > GAP_MS
            val start = if (gap) now - MicTimeStep else predicted
            nextMs = start + MicTimeStep
            if (!feed(codec, one, start)) {
                fail(MicCodec.AAC_ELD, "input")
                return
            }
            val produced = drain(codec)
            if (produced.cookie != null) cookie = produced.cookie
            if (produced.priming != null) priming = produced.priming
            if (!announced) {
                val csd = cookie
                if (csd == null || !MicAsc.isEld(csd)) {
                    if (produced.packets.isNotEmpty() || csd != null) {
                        fail(MicCodec.AAC_ELD, "cookie")
                        return
                    }
                    continue
                }
                if (!onAacFormat(csd, priming, MicCodec.FRAMES_PER_PACKET, MicCodec.AAC_BITRATE)) return
                announced = true
            }
            if (gap && pending.isNotEmpty()) {
                onAac(pending.toList(), batchStart, batchSegment)
                pending.clear()
            }
            for (packet in produced.packets) {
                if (pending.isEmpty()) {
                    batchStart = start
                    batchSegment = gap
                }
                pending.add(packet)
                if (pending.size == MicCodec.PACKETS_PER_MESSAGE) {
                    onAac(pending.toList(), batchStart, batchSegment)
                    pending.clear()
                }
            }
        }
    }

    private fun readLoop(record: AudioRecord, codecName: String, emit: (List<ByteArray>, Long, Boolean) -> Unit) {
        val one = ByteArray(MicCodec.PCM_PACKET_BYTES)
        var filled = 0
        val pending = ArrayList<ByteArray>(MicCodec.PACKETS_PER_MESSAGE)
        var batchStart = 0L
        var batchSegment = true
        var nextMs: Long? = null
        while (running && !stopRequested) {
            val n = record.read(one, filled, one.size - filled)
            if (n < 0) {
                if (!stopRequested) fail(codecName, "read $n")
                return
            }
            if (silenced) {
                filled = 0
                pending.clear()
                nextMs = null
                continue
            }
            filled += n
            if (filled < one.size) continue
            val frame = one.copyOf()
            filled = 0
            if (silenced) continue
            val now = System.currentTimeMillis()
            val predicted = nextMs
            val gap = predicted == null || (now - MicTimeStep) - predicted > GAP_MS
            val start = if (gap) now - MicTimeStep else predicted
            nextMs = start + MicTimeStep
            if (gap && pending.isNotEmpty()) {
                emit(pending.toList(), batchStart, batchSegment)
                pending.clear()
            }
            if (pending.isEmpty()) {
                batchStart = start
                batchSegment = gap
            }
            pending.add(frame)
            if (pending.size == MicCodec.PACKETS_PER_MESSAGE) {
                emit(pending.toList(), batchStart, batchSegment)
                pending.clear()
            }
        }
        if (pending.isNotEmpty() && !stopRequested && !silenced) emit(pending.toList(), batchStart, batchSegment)
    }

    /**
     * Registers a recorder-scoped AudioRecordingCallback before startRecording so Android's
     * sharing-audio-input silencing transitions update busy state only for this exact recorder.
     */
    private fun attachSilenceCallback(record: AudioRecord): Long? {
        val pair = synchronized(recordLock) {
            if (stopRequested || active !== record) return null
            val generation = silenceGuard.bind(record.audioSessionId)
            silenced = false
            val callback = object : AudioManager.AudioRecordingCallback() {
                override fun onRecordingConfigChanged(configs: MutableList<AudioRecordingConfiguration>) {
                    val pairs = configs.map { it.clientAudioSessionId to it.isClientSilenced }
                    applySilenceConfigs(record, generation, pairs)
                }
            }
            recordingCallback = callback
            generation to callback
        }
        return try {
            record.registerAudioRecordingCallback(callbackExecutor, pair.second)
            pair.first
        } catch (_: RuntimeException) {
            synchronized(recordLock) {
                if (active === record && recordingCallback === pair.second) {
                    recordingCallback = null
                    silenceGuard.unbind()
                    silenced = false
                }
            }
            pair.first
        }
    }

    private fun checkInitialSilence(record: AudioRecord, generation: Long) {
        val config = try { record.activeRecordingConfiguration } catch (_: RuntimeException) { null } ?: return
        applySilenceConfigs(record, generation, listOf(config.clientAudioSessionId to config.isClientSilenced))
    }

    private fun applySilenceConfigs(record: AudioRecord, generation: Long, configs: List<Pair<Int, Boolean>>) {
        synchronized(recordLock) {
            if (stopRequested || active !== record) return
            silenceGuard.onRecordingConfigs(generation, configs)?.also { silenced = it }
        } ?: return
        onSilencedChanged()
    }

    private fun feed(codec: MediaCodec, pcm: ByteArray, startMs: Long): Boolean {
        val inIndex = codec.dequeueInputBuffer(10_000)
        if (inIndex < 0) return false
        val buf = codec.getInputBuffer(inIndex) ?: return false
        buf.clear()
        buf.put(pcm)
        codec.queueInputBuffer(inIndex, 0, pcm.size, startMs * 1000L, 0)
        return true
    }

    private class Drained(val packets: List<ByteArray>, val cookie: ByteArray?, val priming: Int?)

    private fun drain(codec: MediaCodec): Drained {
        val packets = ArrayList<ByteArray>()
        var cookie: ByteArray? = null
        var priming: Int? = null
        val info = MediaCodec.BufferInfo()
        while (true) {
            val out = codec.dequeueOutputBuffer(info, 0)
            when {
                out == MediaCodec.INFO_TRY_AGAIN_LATER -> return Drained(packets, cookie, priming)
                out == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    cookie = cookieOf(codec.outputFormat) ?: cookie
                    priming = primingOf(codec.outputFormat)
                }
                out >= 0 -> {
                    val buf = codec.getOutputBuffer(out)
                    if (buf != null && info.size > 0) {
                        val bytes = ByteArray(info.size)
                        buf.position(info.offset)
                        buf.get(bytes)
                        if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) cookie = bytes else packets.add(bytes)
                    }
                    codec.releaseOutputBuffer(out, false)
                }
                else -> return Drained(packets, cookie, priming)
            }
        }
    }

    private fun cookieOf(format: MediaFormat): ByteArray? {
        return try {
            val buf: ByteBuffer = format.getByteBuffer("csd-0") ?: return null
            val out = ByteArray(buf.remaining())
            buf.get(out)
            out.takeIf { it.isNotEmpty() }
        } catch (_: Exception) {
            null
        }
    }

    private fun primingOf(format: MediaFormat): Int =
        if (format.containsKey(MediaFormat.KEY_ENCODER_DELAY)) format.getInteger(MediaFormat.KEY_ENCODER_DELAY).coerceIn(0, 2048) else 0

    @SuppressLint("MissingPermission")
    private fun openRecord(): AudioRecord? {
        val size = AudioRecord.getMinBufferSize(MicCodec.SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        if (size <= 0) return null
        val buffer = maxOf(size, MicCodec.PCM_PACKET_BYTES * 20)
        val sources = intArrayOf(MediaRecorder.AudioSource.VOICE_COMMUNICATION, MediaRecorder.AudioSource.MIC)
        for (source in sources) {
            val record = try {
                AudioRecord.Builder()
                    .setAudioSource(source)
                    .setAudioFormat(AudioFormat.Builder()
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setSampleRate(MicCodec.SAMPLE_RATE)
                        .setChannelMask(AudioFormat.CHANNEL_IN_MONO)
                        .build())
                    .setBufferSizeInBytes(buffer)
                    .build()
            } catch (_: Exception) {
                null
            }
            if (record != null && record.state == AudioRecord.STATE_INITIALIZED) return record
            record?.release()
        }
        return null
    }

    private fun release(record: AudioRecord) {
        val callback = synchronized(recordLock) {
            if (active === record) {
                active = null
                silenceGuard.unbind()
                silenced = false
                recordingCallback.also { recordingCallback = null }
            } else null
        }
        if (callback != null) {
            try { record.unregisterAudioRecordingCallback(callback) } catch (_: Exception) {}
        }
        try { record.stop() } catch (_: Exception) {}
        record.release()
    }

    private fun fail(codec: String, why: String) {
        if (stopRequested) return
        if (!failureSent.compareAndSet(false, true)) return
        running = false
        Log.w(TAG, "capture stopped ($codec)")
        onFailure(codec, why)
    }

    private companion object {
        const val TAG = "sill.mic"
        const val MIME = "audio/mp4a-latm"
        const val MicTimeStep = 10L
        const val GAP_MS = 30L
    }
}

/** AAC-ELD at 48 kHz mono, or nothing. A device that only has AAC-LC stays closed. */
object MicAacEld {
    fun encoderName(): String? {
        return try {
            val found = ArrayList<String>()
            val list = MediaCodecList(MediaCodecList.REGULAR_CODECS)
            for (info in list.codecInfos) {
                if (!info.isEncoder) continue
                if (info.supportedTypes.none { it.equals("audio/mp4a-latm", ignoreCase = true) }) continue
                try {
                    val caps = info.getCapabilitiesForType("audio/mp4a-latm")
                    val eld = caps.profileLevels.any { it.profile == MediaCodecInfo.CodecProfileLevel.AACObjectELD }
                    val audio = caps.audioCapabilities
                    if (!eld || audio == null || !audio.isSampleRateSupported(MicCodec.SAMPLE_RATE) || audio.maxInputChannelCount < 1) {
                        continue
                    }
                    found.add(info.name)
                } catch (_: Exception) {
                    continue
                }
            }
            found.firstOrNull { it.contains("c2.android") || it.contains("OMX.google") } ?: found.firstOrNull()
        } catch (_: Exception) {
            null
        }
    }
}
