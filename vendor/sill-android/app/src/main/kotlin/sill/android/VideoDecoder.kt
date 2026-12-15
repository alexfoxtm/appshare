package sill.android

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.os.Build
import android.os.Handler
import android.os.SystemClock
import android.util.Log
import android.view.Surface
import sill.protocol.Hevc
import sill.protocol.ParameterSets
import sill.protocol.Session
import sill.protocol.Source
import sill.protocol.WindowList
import java.nio.ByteBuffer

/**
 * Decodes the Mac's HEVC stream onto a Surface with MediaCodec, as fast as it arrives: no
 * B-frames, no reordering, each decoded frame rendered at once (latency beats smoothness).
 *
 * The session's reader thread only hands frames over ([onFrame] never waits), so a decoder that
 * falls behind never stops the phone reading (the Mac drops a device that stops reading for 4 s).
 * A feeder thread puts them into the codec. When frames pile up, the deltas are dropped and the
 * decoder asks for the next keyframe. A still window may send no more frames on its own.
 * A new decoder can reuse a buffered keyframe only while it is still the latest picture.
 */
class VideoDecoder(
    private val main: Handler,
    private val onMirrorPresentationChanged: () -> Unit = {},
    private val onVideoSize: (width: Int, height: Int) -> Unit,
) {
    private class Frame(val data: ByteArray, val keyframe: Boolean, val presentationUs: Long)
    private data class Picture(
        val source: Source,
        val launchID: String?,
        val locked: Boolean,
        val scope: String?,
        val modeGeneration: String?,
        val mirror: MirrorPicture?,
    )

    private val lock = Object()
    private var session: Session? = null
    private var picture: Picture? = null
    private var mirrorLease: MirrorCapture? = null
    private var presentedMirror: MirrorCapture? = null
    private var presentedMirrorPicture: MirrorPicture? = null
    private var lastPresentationUs = 0L
    private var earliestMirrorPresentationUs = 0L
    private var submittingSize: Pair<Int, Int>? = null
    private var foreground = false
    private var surface: Surface? = null
    private var sets: ParameterSets? = null
    private var size: Hevc.Size? = null
    private var codec: MediaCodec? = null
    private var generation = 0
    private val queue = ArrayDeque<Frame>()
    private var lastKeyframe: Frame? = null
    private var needKeyframe = true
    private var recovery: Any? = null
    private var recoveryCheck: Runnable? = null
    private var lastKeyframeRequest: Long? = null
    private var retryDelayMs = INITIAL_RETRY_MS
    @Volatile var decoderName: String? = null
        private set
    @Volatile var droppedFrames = 0
        private set

    fun bind(s: Session?) = synchronized(lock) {
        if (session === s) return@synchronized
        session = s
        picture = null
        mirrorLease = null
        lastKeyframeRequest = null
        reset()
    }

    fun setForeground(on: Boolean) = synchronized(lock) {
        if (foreground == on) return@synchronized
        foreground = on
        val mirror = picture?.mirror != null
        if (!on) {
            if (mirror) {
                lastKeyframe = null
                release()
            } else {
                cancelRecoveryCheck()
            }
        } else if (mirror && codec == null) {
            configure(expectKeyframe = true)
        } else {
            scheduleRecovery()
        }
    }

    internal fun hasPresentedMirrorFrame(s: Session, expected: MirrorCapture): Boolean = synchronized(lock) {
        session === s && foreground && codec != null && presentedMirror == expected && mirrorLease == expected
    }

    internal fun hasPresentedMirrorPicture(s: Session, expected: MirrorPicture): Boolean = synchronized(lock) {
        session === s && foreground && codec != null && presentedMirrorPicture == expected && picture?.mirror == expected
    }

    fun onWindowList(s: Session, list: WindowList) = synchronized(lock) {
        if (s !== session) return@synchronized
        val source = if (list.scopedWindow == true && list.active == Source.Desktop && !s.admitsViewerMirror(list)) {
            Source.None
        } else list.active
        val lease = if (source == Source.Desktop) MirrorCapture.from(list) else null
        val previousLease = mirrorLease
        if (previousLease != lease) {
            mirrorLease = lease
            if (lease != null && previousLease?.canCarryPresentation(lease) == true) {
                // Keep the receipt during a pause so Close Mission Control remains available.
                // Resuming normal input requires a frame after the new list.
                if (presentedMirror == previousLease) presentedMirror = lease
            } else {
                earliestMirrorPresentationUs = lastPresentationUs + 1
                presentedMirror = null
            }
        }
        val mirror = lease?.picture
        val next = Picture(source, list.launchID, list.locked == true, list.scopedWindowSwitch,
            list.viewerModes?.generation.takeIf { mirror == null }, mirror)
        val usable = next.source != Source.None && !next.locked
        if (next == picture) {
            if (codec == null && usable) configure(expectKeyframe = true)
            return@synchronized
        }
        val previous = picture
        val changedSource = previous != null
        if (changedSource) {
            clearRecovery()
            lastKeyframe = null
            queue.clear()
            needKeyframe = true
        }
        picture = next
        if (previous != null && (previous.modeGeneration != next.modeGeneration || previous.mirror != next.mirror)) {
            // Invalidate output already inside the codec as well as the feeder queue.
            release()
        }
        when {
            codec == null && usable -> configure(expectKeyframe = true)
            changedSource && codec != null -> loseSync(FIRST_FRAME_GRACE_MS)
            else -> scheduleRecovery()
        }
    }

    fun setSurface(s: Surface?) = synchronized(lock) {
        if (s === surface) return@synchronized
        surface = s
        release()
        if (s != null) configure()
    }

    fun onParameterSets(s: Session, new: ParameterSets) = synchronized(lock) {
        if (s !== session || new.sameAs(sets)) return@synchronized
        sets = new
        lastKeyframe = null
        size = new.sps()?.let { Hevc.spsSize(it) }
        release()
        configure(expectKeyframe = true)
    }

    /** From the reader thread; never blocks on the codec. */
    fun onFrame(s: Session, payload: ByteArray, keyframe: Boolean) {
        val (params, expectedPicture, presentationUs) = synchronized(lock) {
            val current = sets?.takeIf { s === session } ?: return
            lastPresentationUs = maxOf(System.nanoTime() / 1_000, lastPresentationUs + 1)
            Triple(current, picture, lastPresentationUs)
        }
        val data = Hevc.toAnnexB(payload, params.nalLength)
        synchronized(lock) {
            if (s !== session || params !== sets || expectedPicture != picture) return
            if (!keyframe || data == null) lastKeyframe = null
            if (data == null) {
                if (codec != null) loseSync()
                return
            }
            val f = Frame(data, keyframe, presentationUs)
            if (keyframe) {
                lastKeyframe = f
                queue.clear()          // a keyframe makes everything before it moot
                clearRecovery()
            } else if (queue.size >= MAX_QUEUED) {
                droppedFrames += queue.size + 1
                loseSync()
                return
            }
            if (codec == null) return  // kept as lastKeyframe for when the codec exists
            queue.addLast(f)
            lock.notifyAll()
        }
    }

    fun shutdown() = synchronized(lock) {
        session = null
        picture = null
        mirrorLease = null
        lastKeyframeRequest = null
        surface = null
        reset()
    }

    /** Drops the old picture and codec. The Surface stays, so the next parameter sets start clean. */
    fun reset() = synchronized(lock) {
        release()
        sets = null
        lastKeyframe = null
        size = null
        queue.clear()
        needKeyframe = true
    }

    private fun configure(expectKeyframe: Boolean = false) {
        if (!foreground && picture?.mirror != null) return
        val s = surface ?: return
        val p = sets ?: return
        val w = size?.codedWidth ?: 1920
        val h = size?.codedHeight ?: 1080
        for (name in candidates(w, h)) {
            // create, configure, or start can fail after the codec exists. Release that candidate
            // before the next name: a leftover handle keeps the Surface and the next stream stays black.
            when (val opened = openDecoderCandidate(
                create = { MediaCodec.createByCodecName(name) },
                configure = { candidate ->
                    val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_HEVC, w, h)
                    format.setByteBuffer("csd-0", ByteBuffer.wrap(p.annexB()))
                    format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, maxOf(w * h, 2 * 1024 * 1024))
                    format.setInteger(MediaFormat.KEY_PRIORITY, 0)
                    if (Build.VERSION.SDK_INT >= 30) format.setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
                    // Vendor switches for the same thing on older Qualcomm and Exynos decoders.
                    format.setInteger("vendor.qti-ext-dec-low-latency.enable", 1)
                    format.setInteger("vendor.rtc-ext-dec-low-latency.enable", 1)
                    candidate.configure(format, s, null, 0)
                },
                start = { it.start() },
                release = { it.release() },
            )) {
                is DecoderOpen.Started -> {
                    val c = opened.codec
                    codec = c
                    decoderName = name
                    needKeyframe = true
                    queue.clear()
                    val latest = lastKeyframe
                    if (latest != null) queue.addLast(latest)
                    else loseSync(if (expectKeyframe) FIRST_FRAME_GRACE_MS else 0L)
                    generation++
                    observeMirrorPresentation(c, generation)
                    startThreads(c, generation, size)
                    Log.i(TAG, "decoder $name for ${w}x$h")
                    return
                }
                is DecoderOpen.Refused -> Log.w(TAG, "decoder $name refused ${w}x$h: ${opened.error}")
            }
        }
        Log.e(TAG, "no HEVC decoder takes ${w}x$h")
    }

    /** HEVC decoders, hardware first, those that say they take the size before the rest. */
    private fun candidates(w: Int, h: Int): List<String> {
        val all = MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.filter { info ->
            !info.isEncoder && info.supportedTypes.any { it.equals(MediaFormat.MIMETYPE_VIDEO_HEVC, true) }
        }
        fun fits(info: MediaCodecInfo) = try {
            info.getCapabilitiesForType(MediaFormat.MIMETYPE_VIDEO_HEVC).videoCapabilities?.isSizeSupported(w, h) == true
        } catch (_: Exception) { false }
        return all.sortedWith(compareByDescending<MediaCodecInfo> { fits(it) }.thenByDescending { it.isHardwareAccelerated })
            .map { it.name }
    }

    private fun alive(gen: Int, c: MediaCodec) =
        synchronized(lock) { ownsDecoderOutput(generation, gen, codec, c) }

    private fun observeMirrorPresentation(c: MediaCodec, gen: Int) {
        val expected = picture?.mirror ?: return
        // Returning an output buffer is too early. Wait for this codec's surface-rendered callback.
        runCatching {
            c.setOnFrameRenderedListener({ rendered, presentationUs, _ ->
                val changed = synchronized(lock) {
                    val visibleSize = submittingSize
                    val lease = mirrorLease
                    val currentCodec = ownsDecoderOutput(generation, gen, codec, rendered)
                    if (visibleSize == null || !currentCodec || !foreground || picture?.mirror != expected) {
                        return@synchronized false
                    }
                    val pictureChanged = presentedMirrorPicture != expected
                    val controlChanged = presentedMirror != lease &&
                        acceptsMirrorPresentation(expected, lease, presentationUs, earliestMirrorPresentationUs, currentCodec, foreground)
                    if (pictureChanged || controlChanged) {
                        onVideoSize(visibleSize.first, visibleSize.second)
                        presentedMirrorPicture = expected
                        if (controlChanged) presentedMirror = lease
                        true
                    } else false
                }
                if (changed) onMirrorPresentationChanged()
            }, main)
        }
    }

    /** Loss is one interruption, even if more deltas arrive before the replacement keyframe. */
    private fun loseSync(graceMs: Long = 0) {
        queue.clear()
        needKeyframe = true
        if (recovery == null) recovery = Any()
        scheduleRecovery(graceMs)
    }

    /** All recovery state is under [lock]. The writer rechecks the same ticket before sending. */
    private fun scheduleRecovery(graceMs: Long = 0) {
        val ticket = recovery ?: return
        val bound = session ?: return
        val source = picture ?: return
        if (!foreground || codec == null || source.source == Source.None || source.locked || recoveryCheck != null) return
        val delay = lastKeyframeRequest?.let {
            (it + retryDelayMs - SystemClock.uptimeMillis()).coerceAtLeast(0)
        } ?: 0L
        val check = object : Runnable {
            override fun run() {
                synchronized(lock) {
                    if (recoveryCheck !== this) return
                    recoveryCheck = null
                    if (recovery !== ticket || session !== bound || picture != source || !foreground || codec == null) return
                    lastKeyframeRequest = SystemClock.uptimeMillis()
                    bound.requestKeyframe {
                        synchronized(lock) {
                            recovery === ticket && session === bound && picture == source && foreground && codec != null
                        }
                    }
                    scheduleRecovery()
                    retryDelayMs = (retryDelayMs * 2).coerceAtMost(MAX_RETRY_MS)
                }
            }
        }
        recoveryCheck = check
        main.postDelayed(check, maxOf(delay, graceMs))
    }

    private fun cancelRecoveryCheck() {
        recoveryCheck?.let(main::removeCallbacks)
        recoveryCheck = null
    }

    private fun clearRecovery() {
        recovery = null
        retryDelayMs = INITIAL_RETRY_MS
        cancelRecoveryCheck()
    }

    private fun startThreads(c: MediaCodec, gen: Int, expectedSize: Hevc.Size?) {
        // The feeder: frames from the queue into the codec, in order, waiting as long as it takes.
        Thread({
            while (true) {
                val f = synchronized(lock) {
                    while (ownsDecoderOutput(generation, gen, codec, c) && queue.isEmpty()) lock.wait(100)
                    if (!ownsDecoderOutput(generation, gen, codec, c)) return@Thread
                    val next = queue.removeFirst()
                    if (needKeyframe && !next.keyframe) null else next.also { needKeyframe = false }
                } ?: continue
                try {
                    var index = -1
                    while (index < 0 && alive(gen, c)) index = c.dequeueInputBuffer(20_000)
                    if (index < 0) break
                    val buf = c.getInputBuffer(index) ?: continue
                    buf.clear()
                    if (f.data.size > buf.capacity()) {
                        c.queueInputBuffer(index, 0, 0, 0, 0)
                        synchronized(lock) { if (ownsDecoderOutput(generation, gen, codec, c)) loseSync() }
                        continue
                    }
                    buf.put(f.data)
                    c.queueInputBuffer(index, 0, f.data.size, f.presentationUs,
                        if (f.keyframe) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0)
                } catch (e: Exception) {
                    if (!alive(gen, c)) break
                    Log.w(TAG, "decode: $e")
                    synchronized(lock) { if (ownsDecoderOutput(generation, gen, codec, c)) loseSync() }
                }
            }
        }, "sill-decoder-in").apply { isDaemon = true }.start()

        // The drain: each decoded frame rendered at once.
        Thread({
            val info = MediaCodec.BufferInfo()
            var outputSize = expectedSize?.let { it.width to it.height }
            var reportedSize: Pair<Int, Int>? = null
            while (alive(gen, c)) {
                try {
                    val i = c.dequeueOutputBuffer(info, 10_000)
                    // Dequeue can return a buffer from the codec this generation already released.
                    // Rendering it draws onto the Surface the replacement decoder is using.
                    if (!alive(gen, c)) {
                        if (i >= 0) c.releaseOutputBuffer(i, false)
                        break
                    }
                    when {
                        i >= 0 -> {
                            val renderedSize = outputSize
                            synchronized(lock) {
                                if (!ownsDecoderOutput(generation, gen, codec, c)) return@Thread
                                submittingSize = renderedSize
                                c.releaseOutputBuffer(i, true)
                            }
                            if (renderedSize != null && renderedSize != reportedSize) {
                                reportedSize = renderedSize
                                // Keep the existing picture fitted until this codec submits a replacement frame.
                                main.post {
                                    synchronized(lock) {
                                        if (ownsDecoderOutput(generation, gen, codec, c)) {
                                            onVideoSize(renderedSize.first, renderedSize.second)
                                        }
                                    }
                                }
                            }
                        }
                        i == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                            val f = c.outputFormat
                            val cw = cropWidth(f); val ch = cropHeight(f)
                            if (cw > 0 && ch > 0) outputSize = cw to ch
                        }
                    }
                } catch (_: Exception) {
                    if (!alive(gen, c)) break
                    Thread.sleep(5)
                }
            }
        }, "sill-decoder-out").apply { isDaemon = true }.start()
    }

    private fun cropWidth(f: MediaFormat): Int =
        if (f.containsKey("crop-right") && f.containsKey("crop-left")) f.getInteger("crop-right") - f.getInteger("crop-left") + 1
        else if (f.containsKey(MediaFormat.KEY_WIDTH)) f.getInteger(MediaFormat.KEY_WIDTH) else 0

    private fun cropHeight(f: MediaFormat): Int =
        if (f.containsKey("crop-bottom") && f.containsKey("crop-top")) f.getInteger("crop-bottom") - f.getInteger("crop-top") + 1
        else if (f.containsKey(MediaFormat.KEY_HEIGHT)) f.getInteger(MediaFormat.KEY_HEIGHT) else 0

    /** Called with [lock] held. The threads see the generation change and stop before release. */
    private fun release() {
        clearRecovery()
        submittingSize = null
        if (presentedMirror != null || presentedMirrorPicture != null) {
            presentedMirror = null
            presentedMirrorPicture = null
            main.post(onMirrorPresentationChanged)
        }
        val c = codec ?: return
        codec = null
        decoderName = null
        generation++
        queue.clear()
        lock.notifyAll()
        needKeyframe = true
        // MediaCodec calls from the threads that are still inside one fail with
        // IllegalStateException, which they treat as the end.
        try { c.stop() } catch (_: Exception) {}
        try { c.release() } catch (_: Exception) {}
    }

    companion object {
        private const val TAG = "SillDecoder"
        /** Frames waiting for the codec before the deltas are given up (about 50 ms at 60 fps). */
        private const val MAX_QUEUED = 3
        // A source or format announcement normally arrives beside the encoder's first keyframe.
        private const val FIRST_FRAME_GRACE_MS = 250L
        private const val INITIAL_RETRY_MS = 2_000L
        private const val MAX_RETRY_MS = 32_000L
    }
}

/** A decoder the caller may publish, or a candidate released because create, configure, or start failed. */
internal sealed interface DecoderOpen<out T> {
    class Started<T>(val codec: T) : DecoderOpen<T>
    class Refused(val error: Exception) : DecoderOpen<Nothing>
}

/**
 * Starts one codec candidate. [release] runs only when [create] returned and [configure] or [start]
 * then failed, so the refused decoder does not keep its handle or the Surface.
 */
internal fun <T> openDecoderCandidate(
    create: () -> T,
    configure: (T) -> Unit,
    start: (T) -> Unit,
    release: (T) -> Unit,
): DecoderOpen<T> {
    var created: T? = null
    return try {
        val codec = create().also { created = it }
        configure(codec)
        start(codec)
        created = null
        DecoderOpen.Started(codec)
    } catch (error: Exception) {
        created?.let { failed ->
            try { release(failed) } catch (_: Exception) {}
        }
        DecoderOpen.Refused(error)
    }
}

/** The output thread may render only the codec this generation published. */
internal fun ownsDecoderOutput(generation: Int, expected: Int, published: Any?, output: Any?): Boolean =
    published != null && published === output && generation == expected
