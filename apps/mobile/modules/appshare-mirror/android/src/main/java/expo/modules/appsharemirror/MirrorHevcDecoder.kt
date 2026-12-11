package expo.modules.appsharemirror

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.view.Surface
import java.nio.ByteBuffer
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

/**
 * The Android HEVC decoder for the Mirror slice (A2, round 1/3): one
 * MediaCodec decoder that renders the host's kind 0 parameter sets and kind 1
 * access units onto a Surface the caller owns.
 *
 * Ported from Sill for Android, `app/src/main/kotlin/sill/android/VideoDecoder.kt`
 * at 612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02 (Apache-2.0, Copyright 2026
 * Rahim Nathwani; the wire protocol is Sill's, Copyright 2026 Noah Saffer).
 * The codec setup, the feeder/drain split, the bounded queue with keyframe
 * recovery and the codec-candidate order are the native ones. This slice
 * adds an explicit Surface contract, a generation that invalidates stale
 * share/Surface work, and a first-frame boundary taken from the codec's own
 * surface-rendered callback.
 *
 * What this is not: no view is wired to it, and it claims no production
 * display. [onFirstFrame] means the codec reported a frame rendered onto the
 * Surface, not that a person saw it. Hardware decode itself cannot run in an
 * offline JVM check; the unit tests cover framing and queue policy only.
 *
 * Threading: every public call may come from any thread. State is under one
 * lock; `MediaCodec` calls run on the decoder's own feeder and drain threads,
 * never on the caller. Callbacks ([onFirstFrame], [onPictureSizeChanged],
 * [onKeyframeRequest]) are delivered on [main].
 *
 * Surface ownership: the caller creates, owns and releases the Surface.
 * [setSurface] only stores it; [setSurface] with null (or [shutdown]) stops and
 * releases the codec before returning, so the caller may release the old
 * Surface afterwards. This class never calls `Surface.release()`.
 */
class MirrorHevcDecoder(
  private val main: Handler = Handler(Looper.getMainLooper()),
) : MirrorFrameDecoder {
  private val lock = Any()
  private val frames = AccessUnitQueue(MAX_QUEUED)

  @Volatile
  private var picture: MirrorGeometry.Size? = null
  override val pictureSize: MirrorGeometry.Size? get() = picture

  @Volatile
  override var onFirstFrame: ((MirrorGeometry.Size) -> Unit)? = null
  @Volatile
  override var onPictureSizeChanged: ((MirrorGeometry.Size) -> Unit)? = null

  /**
   * Recovery ask for kind 44. The integration binds this to the transport
   * (`sendDetached(transport, KEYFRAME_REQUEST, null)`); this decoder has no
   * transport and sends nothing itself. Called on [main], at most once a
   * second and with bounded backoff while the picture stays interrupted.
   */
  @Volatile
  var onKeyframeRequest: (() -> Unit)? = null

  private var surface: Surface? = null
  private var sets: MirrorHevcParameterSets? = null
  private var spsSize: MirrorHevc.Size? = null
  private var outputSize: MirrorGeometry.Size? = null

  private var codec: MediaCodec? = null

  /**
   * Stream-instance generation: bumped by every codec release and every
   * successful configure. Threads, queued work and rendered callbacks carry
   * the generation they were admitted under and are dropped when it moves.
   */
  private var generation = 0

  private var lastPresentationUs = 0L
  private var lastKeyframe: AccessUnit? = null

  private var firstFrameDelivered = false
  private var publishedSize: MirrorGeometry.Size? = null

  private var recoveryTicket: Any? = null
  private var recoveryCheck: Runnable? = null
  private var lastKeyframeRequestAt: Long? = null
  private var retryDelayMs = INITIAL_RETRY_MS

  @Volatile
  var decoderName: String? = null
    private set

  /** Access units dropped while waiting for a keyframe or on overflow. */
  @Volatile
  var droppedFrames = 0
    private set

  /** Frames the codec reported rendered onto the Surface (current generation only). */
  @Volatile
  var renderedFrames = 0
    private set

  /**
   * The codec's own message entry. [keyframe] is the wire header's keyframe
   * flag when the caller has it; null means the legacy [decode] seam, which
   * carries only kind + payload. In that case an IRAP access unit counts as a
   * keyframe (never the reverse), so a keyframe is not lost while the header
   * flag is still unplumbed. Returns true when the payload was applied or
   * admitted; presentation is reported only by the rendered callback.
   */
  fun submit(kind: MirrorWireKind, payload: ByteArray, keyframe: Boolean? = null): Boolean =
    when (kind) {
      MirrorWireKind.PARAMETER_SETS -> applyParameterSets(payload)
      MirrorWireKind.FRAME -> submitAccessUnit(payload, keyframe)
      else -> false
    }

  override fun decode(data: ByteArray, kind: MirrorWireKind): Boolean = submit(kind, data)

  /**
   * Installs or clears the output Surface. Clearing stops the codec first;
   * after it returns the caller may release the old Surface.
   */
  fun setSurface(next: Surface?) = synchronized(lock) {
    if (next === surface) return@synchronized
    surface = next
    // The codec is this class's; the Surface is not. Release only the codec.
    releaseCodecLocked()
    if (next != null && sets != null) configureLocked(expectKeyframe = true)
  }

  /**
   * A share boundary or grant change: the old picture, parameter sets and
   * readiness are no longer this stream's. The next kind 0 configures again.
   * The Surface stays installed and is not touched.
   */
  fun invalidate() = synchronized(lock) {
    lastKeyframe = null
    sets = null
    spsSize = null
    releaseCodecLocked()
  }

  /** Ends the decoder: codec released, callbacks cleared, Surface untouched. */
  fun shutdown() = synchronized(lock) {
    surface = null
    lastKeyframe = null
    sets = null
    spsSize = null
    releaseCodecLocked()
    onFirstFrame = null
    onPictureSizeChanged = null
    onKeyframeRequest = null
  }

  // MARK: - Input

  private fun applyParameterSets(payload: ByteArray): Boolean {
    val decoded = MirrorHevcParameterSets.decode(payload) ?: return false
    synchronized(lock) {
      if (decoded.sameAs(sets)) return false
      sets = decoded
      spsSize = decoded.sps()?.let(MirrorHevc::spsSize)
      // Every set is a new stream identity: old queued pictures and the old
      // codec must not survive it.
      lastKeyframe = null
      releaseCodecLocked()
      if (surface != null) configureLocked(expectKeyframe = true)
      return true
    }
  }

  private fun submitAccessUnit(payload: ByteArray, keyframe: Boolean?): Boolean {
    val (params, expectedGeneration) = synchronized(lock) {
      val current = sets ?: return false
      current to generation
    }
    // Conversion allocates; it runs outside the lock so a caller is never
    // held behind it. The identity is rechecked before anything is admitted.
    val annexB = MirrorHevc.toAnnexB(payload, params.nalLength) ?: run {
      synchronized(lock) {
        if (generation == expectedGeneration && sets === params) loseSyncLocked()
      }
      return false
    }
    val isKeyframe = keyframe ?: MirrorHevc.hasIrap(payload, params.nalLength)
    synchronized(lock) {
      if (generation != expectedGeneration || sets !== params) return false
      val presentationUs = maxOf(System.nanoTime() / 1_000, lastPresentationUs + 1)
      lastPresentationUs = presentationUs
      val frame = AccessUnit(annexB, isKeyframe, presentationUs)
      val offer = frames.offer(frame)
      droppedFrames = frames.dropped
      when (offer) {
        AccessUnitQueue.Offer.QUEUED -> {
          if (isKeyframe) {
            lastKeyframe = frame
            clearRecoveryLocked()
          }
          return true
        }
        AccessUnitQueue.Offer.DROPPED_WHILE_WAITING -> return false
        AccessUnitQueue.Offer.OVERFLOW -> {
          loseSyncLocked()
          return false
        }
      }
    }
  }

  // MARK: - Codec lifecycle

  private fun configureLocked(expectKeyframe: Boolean) {
    val outputSurface = surface ?: return
    val params = sets ?: return
    val width = spsSize?.codedWidth ?: 1920
    val height = spsSize?.codedHeight ?: 1080
    for (name in candidates(width, height)) {
      // create, configure or start can fail after the codec exists. Release
      // that candidate before the next name: a leftover handle keeps the
      // Surface and the next stream stays black.
      when (val opened = openDecoderCandidate(
        create = { MediaCodec.createByCodecName(name) },
        configure = { candidate ->
          val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_HEVC, width, height)
          format.setByteBuffer("csd-0", ByteBuffer.wrap(params.annexB()))
          format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, maxOf(width * height, 2 * 1024 * 1024))
          format.setInteger(MediaFormat.KEY_PRIORITY, 0)
          if (Build.VERSION.SDK_INT >= 30) format.setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
          // Vendor switches for the same thing on older Qualcomm and Exynos decoders.
          format.setInteger("vendor.qti-ext-dec-low-latency.enable", 1)
          format.setInteger("vendor.rtc-ext-dec-low-latency.enable", 1)
          candidate.configure(format, outputSurface, null, 0)
        },
        start = { it.start() },
        release = { it.release() },
      )) {
        is DecoderOpen.Started -> {
          val started = opened.codec
          codec = started
          decoderName = name
          frames.onParameterSets()
          val latest = lastKeyframe
          if (latest != null) frames.offer(latest) else loseSyncLocked(FIRST_FRAME_GRACE_MS)
          generation++
          val gen = generation
          observeRenderedFramesLocked(started, gen)
          startThreadsLocked(started, gen)
          Log.i(TAG, "decoder $name for ${width}x$height")
          return
        }
        is DecoderOpen.Refused -> Log.w(TAG, "decoder $name refused ${width}x$height: ${opened.error}")
      }
    }
    Log.e(TAG, "no HEVC decoder takes ${width}x$height")
  }

  /** HEVC decoders, hardware first, those that accept the size before the rest. */
  private fun candidates(width: Int, height: Int): List<String> {
    val all = MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.filter { info ->
      !info.isEncoder && info.supportedTypes.any { it.equals(MediaFormat.MIMETYPE_VIDEO_HEVC, true) }
    }
    fun fits(info: MediaCodecInfo): Boolean = try {
      info.getCapabilitiesForType(MediaFormat.MIMETYPE_VIDEO_HEVC)
        .videoCapabilities?.isSizeSupported(width, height) ?: false
    } catch (_: Exception) {
      false
    }
    fun hardware(info: MediaCodecInfo): Boolean =
      if (Build.VERSION.SDK_INT >= 29) info.isHardwareAccelerated else true
    return all.sortedWith(
      compareByDescending<MediaCodecInfo> { fits(it) }.thenByDescending { hardware(it) },
    ).map { it.name }
  }

  /**
   * Called with [lock] held. The threads see the generation move and stop
   * before the codec is released. The Surface is left alone.
   */
  private fun releaseCodecLocked() {
    clearRecoveryLocked()
    frames.onParameterSets()
    outputSize = null
    firstFrameDelivered = false
    publishedSize = null
    picture = null
    renderedFrames = 0
    generation++
    val released = codec ?: return
    codec = null
    decoderName = null
    // MediaCodec calls from the threads still inside one fail with
    // IllegalStateException, which they treat as the end.
    runCatching { released.stop() }
    runCatching { released.release() }
  }

  private fun aliveLocked(gen: Int, candidate: MediaCodec): Boolean =
    generation == gen && codec === candidate

  private fun alive(gen: Int, candidate: MediaCodec): Boolean =
    synchronized(lock) { aliveLocked(gen, candidate) }

  // MARK: - Rendered boundary

  /**
   * The only place readiness comes from: MediaCodec's surface-rendered
   * callback, which runs after the frame was rendered, never on buffer
   * dequeue. [main] delivers it; a stale generation or a replaced codec is
   * dropped here and again before the callback runs.
   */
  private fun observeRenderedFramesLocked(candidate: MediaCodec, gen: Int) {
    val listener = MediaCodec.OnFrameRenderedListener { rendered, _, _ ->
      var first = false
      var size: MirrorGeometry.Size? = null
      synchronized(lock) {
        if (!aliveLocked(gen, rendered)) return@synchronized
        val current = outputSize
          ?: spsSize?.let { MirrorGeometry.Size(it.width.toDouble(), it.height.toDouble()) }
          ?: return@synchronized
        renderedFrames += 1
        if (!firstFrameDelivered) {
          firstFrameDelivered = true
          picture = current
          publishedSize = current
          first = true
          size = current
        } else if (current != publishedSize) {
          publishedSize = current
          picture = current
          size = current
        }
      }
      val delivered = size
      if (delivered != null) {
        main.post {
          val callback = synchronized(lock) {
            if (!aliveLocked(gen, rendered)) return@post
            if (first) onFirstFrame else onPictureSizeChanged
          }
          callback?.invoke(delivered)
        }
      }
    }
    runCatching { candidate.setOnFrameRenderedListener(listener, main) }
  }

  // MARK: - Worker threads

  private fun startThreadsLocked(candidate: MediaCodec, gen: Int) {
    // Feeder: access units into the codec, in order. Waiting happens here,
    // never on the caller.
    Thread({
      while (true) {
        val frame = frames.poll(100L) ?: continue
        val admitted = synchronized(lock) {
          if (!aliveLocked(gen, candidate)) return@Thread
          if (frames.needKeyframe && !frame.keyframe) {
            false
          } else {
            frames.needKeyframe = false
            true
          }
        }
        if (!admitted) continue
        try {
          var index = -1
          while (index < 0 && alive(gen, candidate)) index = candidate.dequeueInputBuffer(INPUT_WAIT_US)
          if (index < 0) {
            if (alive(gen, candidate)) synchronized(lock) { if (aliveLocked(gen, candidate)) loseSyncLocked() }
            continue
          }
          val buffer = candidate.getInputBuffer(index) ?: continue
          buffer.clear()
          if (frame.data.size > buffer.capacity()) {
            candidate.queueInputBuffer(index, 0, 0, 0, 0)
            synchronized(lock) { if (aliveLocked(gen, candidate)) loseSyncLocked() }
            continue
          }
          buffer.put(frame.data)
          candidate.queueInputBuffer(
            index,
            0,
            frame.data.size,
            frame.presentationUs,
            if (frame.keyframe) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0,
          )
        } catch (error: Exception) {
          if (!alive(gen, candidate)) break
          Log.w(TAG, "decode: $error")
          synchronized(lock) { if (aliveLocked(gen, candidate)) loseSyncLocked() }
        }
      }
    }, "appshare-hevc-in").apply { isDaemon = true }.start()

    // Drain: each decoded frame rendered at once (latency beats smoothness).
    // The render call and the generation check share the lock, so a Surface
    // swap cannot start a new render after it returns.
    Thread({
      val info = MediaCodec.BufferInfo()
      while (alive(gen, candidate)) {
        try {
          val index = candidate.dequeueOutputBuffer(info, OUTPUT_WAIT_US)
          synchronized(lock) {
            if (!aliveLocked(gen, candidate)) {
              if (index >= 0) runCatching { candidate.releaseOutputBuffer(index, false) }
              return@synchronized
            }
            when {
              index >= 0 -> runCatching { candidate.releaseOutputBuffer(index, true) }
              index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                val format = candidate.outputFormat
                val width = cropWidth(format)
                val height = cropHeight(format)
                if (width > 0 && height > 0) {
                  outputSize = MirrorGeometry.Size(width.toDouble(), height.toDouble())
                }
              }
            }
          }
        } catch (_: Exception) {
          if (!alive(gen, candidate)) break
          Thread.sleep(5)
        }
      }
    }, "appshare-hevc-out").apply { isDaemon = true }.start()
  }

  private fun cropWidth(format: MediaFormat): Int =
    if (format.containsKey("crop-right") && format.containsKey("crop-left")) {
      format.getInteger("crop-right") - format.getInteger("crop-left") + 1
    } else if (format.containsKey(MediaFormat.KEY_WIDTH)) {
      format.getInteger(MediaFormat.KEY_WIDTH)
    } else {
      0
    }

  private fun cropHeight(format: MediaFormat): Int =
    if (format.containsKey("crop-bottom") && format.containsKey("crop-top")) {
      format.getInteger("crop-bottom") - format.getInteger("crop-top") + 1
    } else if (format.containsKey(MediaFormat.KEY_HEIGHT)) {
      format.getInteger(MediaFormat.KEY_HEIGHT)
    } else {
      0
    }

  // MARK: - Recovery

  override suspend fun requestKeyframe() {
    val callback = synchronized(lock) { takeKeyframeRequestLocked() } ?: return
    deliverKeyframeRequest(callback)
  }

  /** Loss is one interruption, even if more deltas arrive before the keyframe. */
  private fun loseSyncLocked(graceMs: Long = 0) {
    frames.onParameterSets()
    if (recoveryTicket == null) recoveryTicket = Any()
    scheduleRecoveryLocked(graceMs)
  }

  /** Bounded, nonblocking recovery: one ask, then exponential backoff to the cap. */
  private fun scheduleRecoveryLocked(graceMs: Long = 0) {
    val ticket = recoveryTicket ?: return
    if (recoveryCheck != null || codec == null || surface == null || sets == null) return
    val now = SystemClock.uptimeMillis()
    val due = maxOf(now + graceMs, (lastKeyframeRequestAt ?: 0L) + KEYFRAME_MIN_INTERVAL_MS)
    val check = object : Runnable {
      override fun run() {
        var callback: (() -> Unit)? = null
        synchronized(lock) {
          if (recoveryCheck !== this || recoveryTicket !== ticket || codec == null) return
          recoveryCheck = null
          callback = takeKeyframeRequestLocked()
          retryDelayMs = (retryDelayMs * 2).coerceAtMost(MAX_RETRY_MS)
          scheduleRecoveryLocked()
        }
        callback?.let(::deliverKeyframeRequest)
      }
    }
    recoveryCheck = check
    main.postDelayed(check, maxOf(0L, due - now))
  }

  private fun takeKeyframeRequestLocked(): (() -> Unit)? {
    val callback = onKeyframeRequest ?: return null
    val now = SystemClock.uptimeMillis()
    val last = lastKeyframeRequestAt
    if (last != null && now - last < KEYFRAME_MIN_INTERVAL_MS) return null
    lastKeyframeRequestAt = now
    return callback
  }

  private fun deliverKeyframeRequest(callback: () -> Unit) {
    if (Looper.myLooper() == main.looper) callback() else main.post(callback)
  }

  private fun clearRecoveryLocked() {
    recoveryTicket = null
    retryDelayMs = INITIAL_RETRY_MS
    recoveryCheck?.let(main::removeCallbacks)
    recoveryCheck = null
  }

  companion object {
    private const val TAG = "AppShareHevc"
    private const val MAX_QUEUED = 3
    private const val INPUT_WAIT_US = 20_000L
    private const val OUTPUT_WAIT_US = 10_000L
    private const val KEYFRAME_MIN_INTERVAL_MS = 1_000L
    private const val FIRST_FRAME_GRACE_MS = 250L
    private const val INITIAL_RETRY_MS = 2_000L
    private const val MAX_RETRY_MS = 32_000L
  }
}

/**
 * One admitted access unit: Annex B bytes, the wire header's keyframe flag
 * (or the conservative IRAP recognition when the seam has no flag), and a
 * monotonic presentation time in microseconds.
 */
internal class AccessUnit(val data: ByteArray, val keyframe: Boolean, val presentationUs: Long)

/**
 * The bounded access-unit policy, independent of MediaCodec so it can be
 * exercised offline: one keyframe is the only way in while waiting, deltas
 * are dropped instead of queued without bound, and an overflow asks for a
 * keyframe instead of growing.
 */
internal class AccessUnitQueue(private val capacity: Int = 3) {
  enum class Offer { QUEUED, DROPPED_WHILE_WAITING, OVERFLOW }

  private val queue = LinkedBlockingQueue<AccessUnit>(capacity)

  var needKeyframe = true
  var dropped = 0
    private set

  fun onParameterSets() {
    queue.clear()
    needKeyframe = true
  }

  fun offer(unit: AccessUnit): Offer {
    if (unit.keyframe) {
      queue.clear()
      queue.offer(unit)
      needKeyframe = false
      return Offer.QUEUED
    }
    if (needKeyframe) {
      dropped += 1
      return Offer.DROPPED_WHILE_WAITING
    }
    if (!queue.offer(unit)) {
      dropped += queue.size + 1
      queue.clear()
      needKeyframe = true
      return Offer.OVERFLOW
    }
    return Offer.QUEUED
  }

  fun poll(timeoutMs: Long): AccessUnit? = queue.poll(timeoutMs, TimeUnit.MILLISECONDS)
}

/** A decoder the caller may publish, or a candidate released because create, configure or start failed. */
internal sealed interface DecoderOpen<out T> {
  class Started<T>(val codec: T) : DecoderOpen<T>
  class Refused(val error: Exception) : DecoderOpen<Nothing>
}

/**
 * Starts one codec candidate. [release] runs only when [create] returned and
 * [configure] or [start] then failed, so a refused decoder keeps neither its
 * handle nor the Surface.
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
      runCatching { release(failed) }
    }
    DecoderOpen.Refused(error)
  }
}
