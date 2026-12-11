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
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit

/**
 * A terminal decoder failure, tied to one share/owner and delivered on the
 * main looper only while that owner is still current. The future session
 * turns it into a failed share or a closed connection instead of waiting
 * forever; nothing here closes a session itself.
 */
sealed class MirrorDecoderError {
  /** No HEVC decoder on this device accepted the stream size. */
  data class NoDecoder(val width: Int, val height: Int) : MirrorDecoderError()

  /**
   * The codec failed. [fatal] is true when MediaCodec called it
   * non-recoverable/non-transient or its state is broken; [code] is
   * `CodecException.errorCode` when there is one.
   */
  data class CodecFailed(val fatal: Boolean, val code: Int, val reason: String) : MirrorDecoderError()
}

/**
 * The Android HEVC decoder for the Mirror slice (A2, round 2/3): one
 * MediaCodec decoder that renders the host's kind 0 parameter sets and kind 1
 * access units onto a Surface the caller owns.
 *
 * Ported from Sill for Android, `app/src/main/kotlin/sill/android/VideoDecoder.kt`
 * at 612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02 (Apache-2.0, Copyright 2026
 * Rahim Nathwani; the wire protocol is Sill's, Copyright 2026 Noah Saffer).
 * The codec setup, feeder/drain split, candidate order and prompt output
 * release are the native ones. This slice adds explicit owner tokens, an
 * off-lock codec driver, per-codec feed queues, deterministic recovery and a
 * rendered-callback acknowledgment.
 *
 * What this is not: no view is wired to it, and it claims no production
 * display. [MirrorFrameDecoder.onFirstFrame] means MediaCodec reported a
 * submitted frame rendered onto the Surface, not that a person saw it.
 * Hardware decode cannot run in an offline JVM check.
 *
 * ## Ownership
 * Two opaque caller tokens, never object equality of the Surface:
 * - **share**: [beginShare]/[endShare] fence kind 0/1 ingress and callbacks.
 * - **Surface attachment**: [attachSurface]/[detachSurface] fence the Surface.
 *   `SurfaceHolder.getSurface()` may return the same object after a
 *   re-create, so an attach with a new token always retires the codec and
 *   reconfigures even when the object is identical; a detach is honored only
 *   for the token that attached it. The caller owns the Surface and must keep
 *   it alive until [detachSurface]'s completion (or [shutdown]'s) runs: the
 *   codec may still reference it before that, and this class never calls
 *   `Surface.release()`.
 *
 * ## Threading
 * Public calls may come from any thread. A single driver thread performs every
 * blocking MediaCodec create/configure/start/stop/release off the shared lock
 * and off the UI. Feeder and drain threads per codec do bounded codec I/O.
 * Callbacks are delivered on [main].
 */
class MirrorHevcDecoder(
  private val main: Handler = Handler(Looper.getMainLooper()),
) : MirrorFrameDecoder {
  private val lock = Any()
  private val tokens = OwnerTokens()
  private val driver: ExecutorService = Executors.newSingleThreadExecutor { runnable ->
    Thread(runnable, "appshare-hevc-driver").apply { isDaemon = true }
  }

  private var driverTicket = 0
  private var generation = 0
  private var owner: CodecOwner? = null
  private var surface: Surface? = null
  private var sets: MirrorHevcParameterSets? = null
  private var spsSize: MirrorHevc.Size? = null
  private var outputSize: MirrorGeometry.Size? = null
  private var lastPresentationUs = 0L
  private var lastAskAt: Long? = null

  @Volatile
  private var picture: MirrorGeometry.Size? = null
  override val pictureSize: MirrorGeometry.Size? get() = picture

  @Volatile
  override var onFirstFrame: ((MirrorGeometry.Size) -> Unit)? = null
  @Volatile
  override var onPictureSizeChanged: ((MirrorGeometry.Size) -> Unit)? = null

  /**
   * Recovery ask for kind 44, invoked on [main] only while its owner is
   * current. The integration binds it to the owned link with send-time share
   * validation; this decoder sends nothing itself. At most once a second,
   * backing off 2 s to 32 s while the picture stays interrupted.
   */
  @Volatile
  var onKeyframeRequest: (() -> Unit)? = null

  /** Terminal failure for this owner. Delivered once, on [main]. */
  @Volatile
  var onTerminalError: ((MirrorDecoderError) -> Unit)? = null

  @Volatile
  var decoderName: String? = null
    private set

  private inner class CodecOwner(
    val generation: Int,
    val codec: MediaCodec,
    val share: Any,
    val surfaceToken: Any,
  ) {
    val feed = FeedQueue(MAX_QUEUED, MAX_QUEUED_BYTES)
    val recovery = RecoveryPolicy()
    val renderLock = Any()

    /** Set under [lock]; read by the workers without it. */
    /** Set under [lock]; read by the workers without it. */
    @Volatile
    var revoked = false
    var failed = false
    var recoveryCheck: Runnable? = null

    /** Bumped on every loss; a rendered ack clears recovery only if no loss followed. */
    var lossEpoch = 0

    /** Presentation times handed to the Surface and not yet acknowledged, with their loss epoch. */
    val inFlight = mutableMapOf<Long, Int>()
    var firstReported = false
    var lastSize: MirrorGeometry.Size? = null
    var consecutiveErrors = 0
    var inputThread: Thread? = null
    var outputThread: Thread? = null
  }

  // MARK: - Ownership

  /**
   * Starts one share, retiring the previous one: codec, queued work,
   * parameter sets and readiness. The Surface attachment is untouched.
   */
  fun beginShare(share: Any) = synchronized(lock) {
    tokens.beginShare(share)
    retireLocked(clearSets = true, completion = null)
  }

  /** Ends [share] if it is still the current one; a late old end does nothing. */
  fun endShare(share: Any): Boolean = synchronized(lock) {
    if (!tokens.endShare(share)) return false
    retireLocked(clearSets = true, completion = null)
    true
  }

  /**
   * Binds [surface] to [attachment]. A new token always retires the previous
   * codec and reconfigures, even when Android hands back the same Surface
   * object; an identical token and object is a no-op.
   */
  fun attachSurface(attachment: Any, surface: Surface): Boolean = synchronized(lock) {
    val changed = tokens.attachSurface(attachment)
    if (!changed && this.surface === surface) return false
    this.surface = surface
    retireLocked(clearSets = false, completion = null)
    if (sets != null) requestConfigureLocked()
    true
  }

  /**
   * Unbinds the Surface attached by [attachment]. Ignored when a newer
   * attachment owns it. [onDetached] runs on main after the codec no longer
   * references that Surface; release it only then.
   */
  fun detachSurface(attachment: Any, onDetached: (() -> Unit)? = null): Boolean = synchronized(lock) {
    if (!tokens.isSurface(attachment)) return false
    tokens.detachSurface(attachment)
    surface = null
    retireLocked(clearSets = false, completion = onDetached)
    true
  }

  /**
   * Ends the decoder. The codec is released off-lock; [onReleased] runs on
   * main after it no longer references the Surface, which the caller may
   * then release. Queued driver work finishes first.
   */
  fun shutdown(onReleased: (() -> Unit)? = null) = synchronized(lock) {
    tokens.clear()
    surface = null
    retireLocked(clearSets = true, completion = onReleased)
    onFirstFrame = null
    onPictureSizeChanged = null
    onKeyframeRequest = null
    onTerminalError = null
    if (!driver.isShutdown) driver.shutdown()
  }

  // MARK: - Input

  /**
   * One inbound payload from [share]. [keyframe] is the wire header's flag
   * when the caller has it; null means only the payload is known and an IRAP
   * NAL may be recognized (it never promotes a delta). Returns true when the
   * payload was applied or admitted, never that a frame was drawn.
   */
  fun submit(share: Any, kind: MirrorWireKind, payload: ByteArray, keyframe: Boolean? = null): Boolean =
    when (kind) {
      MirrorWireKind.PARAMETER_SETS -> applyParameterSets(share, payload)
      MirrorWireKind.FRAME -> submitAccessUnit(share, payload, keyframe)
      else -> false
    }

  /**
   * One whole wire message with its 14-byte header: the authoritative
   * keyframe bit is taken from byte 9 and the kind is mapped here.
   */
  fun submitWire(share: Any, message: ByteArray): Boolean {
    val parsed = MirrorStreamMessage.parse(message) ?: return false
    val kind = MirrorWireKind.entries.firstOrNull { it.value == parsed.kind } ?: return false
    return submit(share, kind, parsed.payload, parsed.keyframe)
  }

  override fun decode(data: ByteArray, kind: MirrorWireKind): Boolean {
    val share = synchronized(lock) { tokens.shareOwner } ?: return false
    return submit(share, kind, data)
  }

  private fun applyParameterSets(share: Any, payload: ByteArray): Boolean {
    val decoded = MirrorHevcParameterSets.decode(payload) ?: return false
    // A structurally valid kind 0 is not yet a usable configuration: the SPS
    // must parse inside the dimension and coded-area caps before replacing
    // what works now.
    val size = decoded.sps()?.let(MirrorHevc::spsSize) ?: return false
    synchronized(lock) {
      if (!tokens.isShare(share)) return false
      if (decoded.sameAs(sets)) return false
      sets = decoded
      spsSize = size
      retireLocked(clearSets = false, completion = null)
      if (surface != null) requestConfigureLocked()
      return true
    }
  }

  private fun submitAccessUnit(share: Any, payload: ByteArray, keyframe: Boolean?): Boolean {
    val params = synchronized(lock) {
      if (!tokens.isShare(share)) return false
      sets ?: return false
    }
    // Conversion allocates; it runs outside the lock. Admission is rechecked
    // on the parameter-set identity and share token, not the codec
    // generation: a Surface swap must not drop a fresh keyframe.
    val annexB = MirrorHevc.toAnnexB(payload, params.nalLength) ?: run {
      synchronized(lock) { if (tokens.isShare(share) && sets === params) owner?.let { loseSyncLocked(it) } }
      return false
    }
    val isKeyframe = keyframe ?: MirrorHevc.hasIrap(payload, params.nalLength)
    synchronized(lock) {
      if (!tokens.isShare(share) || sets !== params) return false
      val active = owner ?: return false
      if (active.revoked) return false
      val presentationUs = maxOf(System.nanoTime() / 1_000, lastPresentationUs + 1)
      lastPresentationUs = presentationUs
      when (val offer = active.feed.offer(AccessUnit(annexB, isKeyframe, presentationUs))) {
        FeedQueue.Offer.QUEUED -> return true
        FeedQueue.Offer.DROPPED_WHILE_WAITING -> return false
        FeedQueue.Offer.OVERFLOW -> {
          loseSyncLocked(active)
          return false
        }
        FeedQueue.Offer.CLOSED -> return false
      }
    }
  }

  // MARK: - Driver (all blocking MediaCodec lifecycle work)

  private fun requestConfigureLocked() {
    val ticket = ++driverTicket
    executeDriver { configureOnDriver(ticket) }
  }

  private fun requestReleaseLocked(target: CodecOwner?, completion: (() -> Unit)?) {
    if (target == null) {
      if (completion != null) main.post { completion() }
      return
    }
    executeDriver { releaseOnDriver(target, completion) }
  }

  private fun executeDriver(work: () -> Unit) {
    try {
      driver.execute(work)
    } catch (_: RejectedExecutionException) {
      // Shutdown already ran; there is nothing left to configure or release.
    }
  }

  private fun configureOnDriver(ticket: Int) {
    val snapshot = synchronized(lock) {
      if (driverTicket != ticket) return
      val attached = surface ?: return
      val params = sets ?: return
      val share = tokens.shareOwner ?: return
      val attachment = tokens.surfaceOwner ?: return
      ConfigureSnapshot(attached, params, spsSize, share, attachment)
    }
    val width = snapshot.size?.codedWidth ?: DEFAULT_WIDTH
    val height = snapshot.size?.codedHeight ?: DEFAULT_HEIGHT
    var opened: MediaCodec? = null
    var openedName: String? = null
    for (name in candidates(width, height)) {
      when (val result = openDecoderCandidate(
        create = { MediaCodec.createByCodecName(name) },
        configure = { candidate ->
          val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_HEVC, width, height)
          format.setByteBuffer("csd-0", ByteBuffer.wrap(snapshot.params.annexB()))
          val pixels = width.toLong() * height.toLong()
          val maxInput = pixels.coerceAtMost(MAX_INPUT_BYTES.toLong()).coerceAtLeast(MIN_INPUT_BYTES.toLong())
          format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, maxInput.toInt())
          format.setInteger(MediaFormat.KEY_PRIORITY, 0)
          if (Build.VERSION.SDK_INT >= 30) format.setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
          // Vendor switches for the same thing on older Qualcomm and Exynos decoders.
          format.setInteger("vendor.qti-ext-dec-low-latency.enable", 1)
          format.setInteger("vendor.rtc-ext-dec-low-latency.enable", 1)
          candidate.configure(format, snapshot.surface, null, 0)
        },
        start = { it.start() },
        release = { it.release() },
      )) {
        is DecoderOpen.Started -> {
          opened = result.codec
          openedName = name
          break
        }
        is DecoderOpen.Refused -> Log.w(TAG, "decoder $name refused ${width}x$height: ${result.error}")
      }
    }
    val codec = opened
    if (codec == null) {
      synchronized(lock) {
        if (driverTicket == ticket) reportTerminalLocked(MirrorDecoderError.NoDecoder(width, height), snapshot.share)
      }
      return
    }
    var stale = false
    synchronized(lock) {
      if (driverTicket != ticket || surface !== snapshot.surface ||
        sets !== snapshot.params || !tokens.isShare(snapshot.share) ||
        !tokens.isSurface(snapshot.attachment)
      ) {
        stale = true
      } else {
        val gen = ++generation
        val installed = CodecOwner(gen, codec, snapshot.share, snapshot.attachment)
        owner = installed
        decoderName = openedName
        outputSize = null
        // A replacement codec always waits for a fresh keyframe: a cached IDR
        // from an earlier codec could be preceded by deltas this codec never saw.
        installed.feed.onParameterSets()
        startRecoveryLocked(installed, FIRST_FRAME_GRACE_MS)
        if (observeRendered(installed)) startWorkers(installed)
        Log.i(TAG, "decoder $openedName for ${width}x$height")
      }
    }
    if (stale) {
      runCatching { codec.stop() }.onFailure { Log.w(TAG, "stale stop: $it") }
      runCatching { codec.release() }.onFailure { Log.w(TAG, "stale release: $it") }
    }
  }

  private fun releaseOnDriver(target: CodecOwner, completion: (() -> Unit)?) {
    // Wait for any in-flight render submission before the codec (and with it
    // the Surface reference) is torn down. The drain never holds the shared
    // lock while taking this one.
    synchronized(target.renderLock) {
      runCatching { target.codec.stop() }.onFailure { Log.w(TAG, "stop: $it") }
      runCatching { target.codec.release() }.onFailure { Log.w(TAG, "release: $it") }
    }
    if (completion != null) main.post { completion() }
  }

  /**
   * Retires the installed codec: fences the driver, revokes the owner, wakes
   * its feeder and hands stop/release to the driver. The Surface is untouched.
   */
  private fun retireLocked(clearSets: Boolean, completion: (() -> Unit)?) {
    driverTicket++
    generation++
    val old = owner
    owner = null
    old?.let { retired ->
      retired.revoked = true
      retired.feed.close()
      retired.recoveryCheck?.let(main::removeCallbacks)
      retired.recoveryCheck = null
      retired.inFlight.clear()
    }
    outputSize = null
    picture = null
    if (clearSets) {
      sets = null
      spsSize = null
    }
    requestReleaseLocked(old, completion)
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

  // MARK: - Workers

  private fun startWorkers(owner: CodecOwner) {
    owner.inputThread = Thread({ runInput(owner) }, "appshare-hevc-in-${owner.generation}")
      .apply { isDaemon = true; start() }
    owner.outputThread = Thread({ runOutput(owner) }, "appshare-hevc-out-${owner.generation}")
      .apply { isDaemon = true; start() }
  }

  /**
   * Feeder for exactly one codec. It polls its own queue, so a retired feeder
   * can never take the replacement's keyframe, and [FeedQueue.close] wakes it
   * even when no traffic arrives.
   */
  private fun runInput(owner: CodecOwner) {
    while (!owner.revoked) {
      when (val take = owner.feed.take(FEED_WAIT_MS)) {
        is FeedQueue.Take.Closed -> return
        is FeedQueue.Take.Empty -> continue
        is FeedQueue.Take.Frame -> {
          if (owner.revoked) return
          val unit = take.unit
          try {
            var index = -1
            while (index < 0 && !owner.revoked) index = owner.codec.dequeueInputBuffer(INPUT_WAIT_US)
            if (index < 0) {
              loseSync(owner)
              continue
            }
            val buffer = owner.codec.getInputBuffer(index) ?: continue
            buffer.clear()
            if (unit.data.size > buffer.capacity()) {
              owner.codec.queueInputBuffer(index, 0, 0, 0, 0)
              loseSync(owner)
              continue
            }
            buffer.put(unit.data)
            owner.codec.queueInputBuffer(
              index,
              0,
              unit.data.size,
              unit.presentationUs,
              if (unit.keyframe) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0,
            )
          } catch (error: Exception) {
            if (owner.revoked) return
            handleCodecError(owner, error)
          }
        }
      }
    }
  }

  /**
   * Drain for exactly one codec. A buffer is released for render under the
   * owner's render lock (never the shared lock); its presentation time is
   * recorded so the rendered callback can acknowledge that exact frame.
   */
  private fun runOutput(owner: CodecOwner) {
    val info = MediaCodec.BufferInfo()
    while (!owner.revoked) {
      try {
        val index = owner.codec.dequeueOutputBuffer(info, OUTPUT_WAIT_US)
        if (owner.revoked) {
          if (index >= 0) runCatching { owner.codec.releaseOutputBuffer(index, false) }
          return
        }
        when {
          index >= 0 -> {
            val presentationUs = info.presentationTimeUs
            val admitted = synchronized(lock) {
              if (!isCurrentLocked(owner)) {
                false
              } else {
                owner.inFlight[presentationUs] = owner.lossEpoch
                owner.consecutiveErrors = 0
                true
              }
            }
            if (!admitted) {
              runCatching { owner.codec.releaseOutputBuffer(index, false) }
              continue
            }
            synchronized(owner.renderLock) {
              if (owner.revoked) {
                synchronized(lock) { owner.inFlight.remove(presentationUs) }
                runCatching { owner.codec.releaseOutputBuffer(index, false) }
              } else {
                runCatching { owner.codec.releaseOutputBuffer(index, true) }.onFailure { error ->
                  synchronized(lock) { owner.inFlight.remove(presentationUs) }
                  handleCodecError(owner, error)
                }
              }
            }
          }
          index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> synchronized(lock) {
            if (!isCurrentLocked(owner)) return@synchronized
            val format = owner.codec.outputFormat
            val width = cropWidth(format)
            val height = cropHeight(format)
            if (width > 0 && height > 0) {
              outputSize = MirrorGeometry.Size(width.toDouble(), height.toDouble())
            }
          }
        }
      } catch (error: Exception) {
        if (owner.revoked) return
        handleCodecError(owner, error)
      }
    }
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

  // MARK: - Rendered acknowledgment

  /**
   * The only source of readiness: MediaCodec's surface-rendered callback,
   * matched to a presentation time this codec submitted for render. A
   * callback that does not acknowledge an in-flight frame, or arrives after
   * the owner moved, changes nothing. Returns false (and reports a terminal
   * error) when the listener cannot be installed, so no worker runs with no
   * readiness path.
   */
  private fun observeRendered(owner: CodecOwner): Boolean {
    val listener = MediaCodec.OnFrameRenderedListener { rendered, presentationUs, _ ->
      if (rendered === owner.codec) onRendered(owner, presentationUs)
    }
    return runCatching { owner.codec.setOnFrameRenderedListener(listener, main) }
      .fold(
        onSuccess = { true },
        onFailure = { error ->
          fail(owner, MirrorDecoderError.CodecFailed(true, 0, "no rendered callback: ${error.message}"))
          false
        },
      )
  }

  private fun onRendered(owner: CodecOwner, presentationUs: Long) {
    var first = false
    var size: MirrorGeometry.Size? = null
    var callback: ((MirrorGeometry.Size) -> Unit)? = null
    var share: Any? = null
    synchronized(lock) {
      if (!isCurrentLocked(owner)) return
      val epoch = owner.inFlight.remove(presentationUs) ?: return
      val current = outputSize
        ?: spsSize?.let { MirrorGeometry.Size(it.width.toDouble(), it.height.toDouble()) }
        ?: return
      // Progress, not admission: only a rendered frame clears recovery, and
      // only when no loss followed its submission.
      if (owner.lossEpoch == epoch) {
        owner.recovery.onKeyframe()
        cancelRecoveryCheckLocked(owner)
      }
      share = tokens.shareOwner
      if (!owner.firstReported) {
        owner.firstReported = true
        owner.lastSize = current
        picture = current
        first = true
        callback = onFirstFrame
        size = current
      } else if (current != owner.lastSize) {
        owner.lastSize = current
        picture = current
        callback = onPictureSizeChanged
        size = current
      }
    }
    val delivered = size ?: return
    val recipient = callback ?: return
    main.post {
      val current = synchronized(lock) {
        isCurrentLocked(owner) && tokens.isShare(share) &&
          (if (first) onFirstFrame else onPictureSizeChanged) === recipient
      }
      if (current) recipient.invoke(delivered)
    }
  }

  // MARK: - Recovery

  override suspend fun requestKeyframe() {
    var ownerToken: CodecOwner? = null
    var callback: (() -> Unit)? = null
    synchronized(lock) {
      val active = owner ?: return
      if (!isCurrentLocked(active)) return
      callback = takeAskLocked(active)
      ownerToken = active
    }
    val capturedOwner = ownerToken
    val captured = callback
    if (capturedOwner != null && captured != null) deliverKeyframeRequest(capturedOwner, captured)
  }

  private fun loseSyncLocked(owner: CodecOwner) {
    if (!isCurrentLocked(owner)) return
    owner.lossEpoch += 1
    owner.feed.onParameterSets()
    owner.recovery.onLoss(SystemClock.uptimeMillis(), 0)
    scheduleRecoveryLocked(owner)
  }

  private fun loseSync(owner: CodecOwner) {
    synchronized(lock) { loseSyncLocked(owner) }
  }

  private fun startRecoveryLocked(owner: CodecOwner, graceMs: Long) {
    owner.recovery.onLoss(SystemClock.uptimeMillis(), graceMs)
    scheduleRecoveryLocked(owner)
  }

  /**
   * One delayed runnable at a time, scheduled at the policy's next deadline.
   * It never reposts at zero: no consumer, no owner, or not-due means no
   * schedule. Each ask is revalidated against the owner and callback at
   * dispatch time.
   */
  private fun scheduleRecoveryLocked(owner: CodecOwner) {
    if (!isCurrentLocked(owner) || owner.recoveryCheck != null) return
    if (onKeyframeRequest == null) return
    val now = SystemClock.uptimeMillis()
    val due = owner.recovery.nextAskAt()
    if (due == Long.MAX_VALUE) return
    val check = object : Runnable {
      override fun run() {
        var callback: (() -> Unit)? = null
        synchronized(lock) {
          if (owner.recoveryCheck !== this || !isCurrentLocked(owner)) return
          owner.recoveryCheck = null
          val at = SystemClock.uptimeMillis()
          if (!owner.recovery.take(at)) {
            scheduleRecoveryLocked(owner)
            return
          }
          callback = takeAskLocked(owner)
          scheduleRecoveryLocked(owner)
        }
        callback?.let { deliverKeyframeRequest(owner, it) }
      }
    }
    owner.recoveryCheck = check
    main.postDelayed(check, maxOf(0L, due - now))
  }

  private fun takeAskLocked(owner: CodecOwner): (() -> Unit)? {
    if (!isCurrentLocked(owner)) return null
    val callback = onKeyframeRequest ?: return null
    val now = SystemClock.uptimeMillis()
    val last = lastAskAt
    if (last != null && now - last < KEYFRAME_MIN_INTERVAL_MS) return null
    lastAskAt = now
    return callback
  }

  private fun deliverKeyframeRequest(owner: CodecOwner, callback: () -> Unit) {
    main.post {
      val current = synchronized(lock) {
        isCurrentLocked(owner) && onKeyframeRequest === callback
      }
      if (current) callback()
    }
  }

  private fun cancelRecoveryCheckLocked(owner: CodecOwner) {
    owner.recoveryCheck?.let(main::removeCallbacks)
    owner.recoveryCheck = null
  }

  // MARK: - Failure

  private fun handleCodecError(owner: CodecOwner, error: Throwable) {
    var terminal: MirrorDecoderError? = null
    synchronized(lock) {
      if (!isCurrentLocked(owner)) return
      terminal = when (error) {
        is MediaCodec.CodecException ->
          if (error.isRecoverable || error.isTransient) {
            null
          } else {
            MirrorDecoderError.CodecFailed(
              fatal = true,
              code = error.errorCode,
              reason = error.diagnosticInfo ?: error.message ?: "codec exception",
            )
          }
        is IllegalStateException -> MirrorDecoderError.CodecFailed(
          fatal = true,
          code = 0,
          reason = error.message ?: "codec state",
        )
        else -> {
          owner.consecutiveErrors += 1
          if (owner.consecutiveErrors >= MAX_CODEC_ERRORS) {
            MirrorDecoderError.CodecFailed(false, 0, error.message ?: "codec error")
          } else {
            null
          }
        }
      }
    }
    val failure = terminal
    if (failure != null) {
      fail(owner, failure)
    } else {
      loseSync(owner)
    }
  }

  /** One terminal event per owner, delivered only while its share is current. */
  private fun fail(owner: CodecOwner, error: MirrorDecoderError) {
    var callback: ((MirrorDecoderError) -> Unit)? = null
    var share: Any? = null
    synchronized(lock) {
      if (!isCurrentLocked(owner) || owner.failed) return
      owner.failed = true
      callback = onTerminalError
      share = tokens.shareOwner
      retireLocked(clearSets = false, completion = null)
    }
    val recipient = callback
    if (recipient != null) reportTerminal(recipient, share, error)
  }

  private fun reportTerminalLocked(error: MirrorDecoderError, share: Any?) {
    val recipient = onTerminalError ?: return
    reportTerminal(recipient, share, error)
  }

  private fun reportTerminal(
    recipient: (MirrorDecoderError) -> Unit,
    share: Any?,
    error: MirrorDecoderError,
  ) {
    main.post {
      val current = synchronized(lock) { onTerminalError === recipient && tokens.isShare(share) }
      if (current) recipient(error)
    }
  }

  private fun isCurrentLocked(candidate: CodecOwner): Boolean =
    owner === candidate && !candidate.revoked

  private data class ConfigureSnapshot(
    val surface: Surface,
    val params: MirrorHevcParameterSets,
    val size: MirrorHevc.Size?,
    val share: Any,
    val attachment: Any,
  )

  companion object {
    private const val TAG = "AppShareHevc"
    private const val MAX_QUEUED = 3
    private const val MAX_QUEUED_BYTES = 8 shl 20
    private const val FEED_WAIT_MS = 100L
    private const val INPUT_WAIT_US = 20_000L
    private const val OUTPUT_WAIT_US = 10_000L
    private const val KEYFRAME_MIN_INTERVAL_MS = 1_000L
    private const val FIRST_FRAME_GRACE_MS = 250L
    private const val MAX_CODEC_ERRORS = 100
    private const val DEFAULT_WIDTH = 1920
    private const val DEFAULT_HEIGHT = 1080
    private const val MIN_INPUT_BYTES = 2 shl 20
    private const val MAX_INPUT_BYTES = 64 shl 20
  }
}

/**
 * One admitted access unit: Annex B bytes, the wire header's keyframe flag
 * (or conservative IRAP recognition when the seam has no flag), and a
 * monotonic presentation time in microseconds.
 */
internal class AccessUnit(val data: ByteArray, val keyframe: Boolean, val presentationUs: Long)

/**
 * One codec's own bounded feed: capacity, byte budget, keyframe gating and a
 * close that wakes a waiting feeder. Being per codec is what stops a retired
 * feeder from taking the replacement's keyframe.
 */
internal class FeedQueue(private val capacity: Int, private val byteBudget: Int) {
  sealed interface Take {
    data class Frame(val unit: AccessUnit) : Take
    data object Empty : Take
    data object Closed : Take
  }

  enum class Offer { QUEUED, DROPPED_WHILE_WAITING, OVERFLOW, CLOSED }

  private val queue = LinkedBlockingQueue<Any>(capacity)
  private val closedMarker = Any()

  @Volatile
  private var closed = false

  /** Guarded by [this]; take runs on the feeder, offer on the caller. */
  var needKeyframe = true
    private set
  var queuedBytes = 0
    private set
  var dropped = 0
    private set

  @Synchronized
  fun onParameterSets() {
    queue.clear()
    queuedBytes = 0
    needKeyframe = true
  }

  @Synchronized
  fun offer(unit: AccessUnit): Offer {
    if (closed) return Offer.CLOSED
    val bytes = unit.data.size
    if (unit.keyframe) {
      queue.clear()
      queuedBytes = 0
      if (bytes > byteBudget) {
        dropped += 1
        needKeyframe = true
        return Offer.OVERFLOW
      }
      queue.offer(unit)
      queuedBytes = bytes
      return Offer.QUEUED
    }
    if (needKeyframe) {
      dropped += 1
      return Offer.DROPPED_WHILE_WAITING
    }
    if (queue.size >= capacity || queuedBytes + bytes > byteBudget) {
      dropped += queue.size + 1
      queue.clear()
      queuedBytes = 0
      needKeyframe = true
      return Offer.OVERFLOW
    }
    queue.offer(unit)
    queuedBytes += bytes
    return Offer.QUEUED
  }

  fun take(timeoutMs: Long): Take {
    val item = queue.poll(timeoutMs, TimeUnit.MILLISECONDS) ?: return Take.Empty
    if (item === closedMarker) {
      // Keep the marker for any later poll; a closed queue never blocks.
      queue.offer(closedMarker)
      return Take.Closed
    }
    val unit = item as AccessUnit
    synchronized(this) {
      queuedBytes = (queuedBytes - unit.data.size).coerceAtLeast(0)
      if (needKeyframe && !unit.keyframe) {
        dropped += 1
        return Take.Empty
      }
      if (unit.keyframe) needKeyframe = false
    }
    return Take.Frame(unit)
  }

  fun close() {
    closed = true
    synchronized(this) {
      queue.clear()
      queuedBytes = 0
      queue.offer(closedMarker)
    }
  }
}

/**
 * Opaque share and Surface-attachment tokens. Identity is the token, never
 * `Surface == Surface`: Android may hand back the same Surface object for a
 * new attachment, and an old detach must not clear it.
 */
internal class OwnerTokens {
  var shareOwner: Any? = null
    private set
  var surfaceOwner: Any? = null
    private set

  fun beginShare(owner: Any) {
    shareOwner = owner
  }

  fun endShare(owner: Any): Boolean {
    if (shareOwner == null || shareOwner !== owner) return false
    shareOwner = null
    return true
  }

  fun isShare(owner: Any?): Boolean = owner != null && shareOwner === owner

  /** True when this token is new (or different), even for the same Surface object. */
  fun attachSurface(owner: Any): Boolean {
    if (surfaceOwner === owner) return false
    surfaceOwner = owner
    return true
  }

  fun detachSurface(owner: Any): Boolean {
    if (surfaceOwner == null || surfaceOwner !== owner) return false
    surfaceOwner = null
    return true
  }

  fun isSurface(owner: Any?): Boolean = owner != null && surfaceOwner === owner

  fun clear() {
    shareOwner = null
    surfaceOwner = null
  }
}

/**
 * Deterministic keyframe-recovery schedule: one ask at the grace deadline,
 * then exponential backoff from 2 s to 32 s, never closer than 1 s. It
 * carries no timers; the decoder posts the runnable at [nextAskAt].
 */
internal class RecoveryPolicy(
  private val minIntervalMs: Long = 1_000,
  private val initialDelayMs: Long = 2_000,
  private val maxDelayMs: Long = 32_000,
) {
  private var delayMs = initialDelayMs
  private var nextAt = Long.MAX_VALUE
  private var ticket: Any? = null
  private var lastAskAt: Long? = null

  val waiting: Boolean get() = ticket != null

  /** Starts one interruption; returns its first deadline, or null when one is already waiting. */
  fun onLoss(now: Long, graceMs: Long): Long? {
    if (ticket != null) return null
    ticket = Any()
    val floor = lastAskAt?.plus(minIntervalMs) ?: Long.MIN_VALUE
    nextAt = maxOf(now + graceMs, floor)
    return nextAt
  }

  /** True when an ask is due at [now]; records it and arms the backoff. */
  fun take(now: Long): Boolean {
    if (ticket == null || now < nextAt) return false
    lastAskAt = now
    nextAt = now + delayMs
    delayMs = (delayMs * 2).coerceAtMost(maxDelayMs)
    return true
  }

  fun nextAskAt(): Long = nextAt

  /** A rendered frame: the interruption is over and the backoff resets. */
  fun onKeyframe() {
    ticket = null
    delayMs = initialDelayMs
    nextAt = Long.MAX_VALUE
  }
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
