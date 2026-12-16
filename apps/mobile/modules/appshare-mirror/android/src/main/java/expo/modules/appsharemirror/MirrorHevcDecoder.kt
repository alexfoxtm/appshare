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
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit

/**
 * A terminal decoder failure, tied to one share/owner and delivered on the
 * main looper only while that owner is still current.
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
 * Android HEVC decoder for the host's kind 0 parameter sets and kind 1
 * access units. The caller owns the Surface.
 *
 * Ported from Sill for Android, `app/src/main/kotlin/sill/android/VideoDecoder.kt`
 * at 612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02 (Apache-2.0, Copyright 2026
 * Rahim Nathwani; the wire protocol is Sill's, Copyright 2026 Noah Saffer).
 * The codec setup, feeder/drain split, candidate order and prompt output
 * release are the native ones. This slice adds explicit owner tokens, an
 * off-lock codec driver, per-codec feed queues, deterministic recovery and a
 * rendered-callback acknowledgment.
 *
 * ## Ownership
 * Two opaque caller tokens, never object equality of the Surface:
 * - **share**: [beginShare]/[endShare] fence kind 0/1 ingress and callbacks.
 * - **Surface attachment**: [attachSurface]/[detachSurface] fence the Surface.
 *   `SurfaceHolder.getSurface()` may return the same object after a
 *   re-create, so an attach with a new token always retires the codec and
 *   reconfigures even when the object is identical; a detach is honored only
 *   for the token that attached it. The caller owns the Surface and must keep
 *   it alive until [attachmentLedger] confirms that every codec has let
 *   go of that attachment.
 *
 * ## Threading
 * Public calls may come from any thread. A single driver thread performs every
 * blocking MediaCodec create/configure/start/stop/release off the shared lock
 * and off the UI. Feeder and drain threads per codec do bounded codec I/O.
 * Callbacks are delivered on [main].
 */
internal class MirrorHevcDecoder(
  override val attachmentLedger: MirrorAttachmentLedger = MirrorAttachmentLedger(),
  private val main: Handler = Handler(Looper.getMainLooper()),
) : MirrorFrameDecoder, MirrorSurfaceSink<Surface>, MirrorSink, MirrorSyncLossSink, MirrorReadinessSink,
  MirrorRecoverySink {
  private val lock = Any()
  private val tokens = OwnerTokens()
  private val driver = DriverLane()

  private var driverTicket = 0
  private var generation = 0
  private var owner: CodecOwner? = null
  private var surface: Surface? = null
  private var sets: MirrorHevcParameterSets? = null
  private var spsSize: MirrorHevc.Size? = null
  private var outputSize: MirrorGeometry.Size? = null
  private var lastPresentationUs = 0L
  private var lastAskAt: Long? = null
  private var ended = false

  /**
   * Exact readiness of this decoder and Surface attachment. Guarded by
   * [lock]; it moves before any cleanup is posted, so a consumer sees a
   * frozen or replaced picture synchronously. A render carries the value it
   * was produced under and is accepted only under the same one.
   */
  @Volatile
  private var readiness = 0L
  override val readinessGeneration: Long get() = readiness
  @Volatile
  override var uninterruptedSince = 0L
    private set

  override fun requestRenderReport() {
    synchronized(lock) { owner?.renderReports?.invalidate() }
  }

  /**
   * True from a codec start or a reference loss until a fresh keyframe
   * renders. Read by the slow-link rule, which stays silent while the
   * decoder, not the link, is what froze the picture.
   */
  override val isRecovering: Boolean
    get() = synchronized(lock) { owner?.recovery?.waiting == true }

  /** Release failures per Surface attachment until its final detach fence. */
  private val releaseFailures = ReleaseLedger()

  @Volatile
  private var picture: MirrorGeometry.Size? = null
  override val pictureSize: MirrorGeometry.Size? get() = picture

  @Volatile
  override var onFirstFrame: ((MirrorGeometry.Size) -> Unit)? = null
  @Volatile
  override var onPictureSizeChanged: ((MirrorGeometry.Size) -> Unit)? = null
  @Volatile
  override var onRendered: MirrorRenderObserver? = null

  /**
   * Recovery ask for kind 44, invoked on [main] only while its owner is
   * current. The integration binds it to the owned link with send-time share
   * validation; this decoder sends nothing itself. At most once a second,
   * backing off 2 s to 32 s while the picture stays interrupted.
   */
  @Volatile
  override var onKeyframeRequest: (() -> Unit)? = null

  /** Terminal failure for this owner. Delivered once, on [main]. */
  @Volatile
  override var onTerminalError: ((MirrorDecoderError) -> Unit)? = null

  /**
   * The reference chain was lost or the configuration was replaced and the
   * visible picture is frozen until a keyframe renders. Delivered on [main]
   * with the displaced readiness generation. The session suspends input,
   * retaining approval only across uninterrupted parameter changes.
   */
  @Volatile
  override var onSyncLoss: ((Long) -> Unit)? = null

  @Volatile
  var decoderName: String? = null
    private set

  private inner class CodecOwner(
    val generation: Int,
    val codec: MediaCodec,
    val share: Any,
    val surfaceToken: Any,
    /** The Surface this codec may still hold until its release proves otherwise. */
    val surface: Surface,
    val slot: ReleaseLedger.Slot,
  ) {
    val feed = FeedQueue(MAX_QUEUED, MAX_QUEUED_BYTES, MirrorHevc.MAX_FRAME_PAYLOAD)
    val recovery = RecoveryPolicy()
    val renderLock = Any()

    /** Bounded pts correlation; stamps epochs at real input admission. */
    val ledger = RenderLedger(MAX_IN_FLIGHT)

    /** Set under [lock]; read by the workers without it. */
    @Volatile
    var revoked = false

    /**
     * Start of the feeder's current codec input dequeue, or 0 when it is not
     * in one. Written only by the feeder thread; a sync-loss log on the
     * reader reads it to tell a blocked codec from a full queue.
     */
    @Volatile
    var dequeueStartedAt = 0L
    var failed = false
    var recoveryCheck: Runnable? = null
    val renderReports = MirrorRenderReports()
    var lastRenderedUs = Long.MIN_VALUE
    var consecutiveErrors = 0
    var recoverableErrors = 0
    var inputThread: Thread? = null
    var outputThread: Thread? = null
  }

  // MARK: - Ownership

  /**
   * Starts one share, retiring the previous one: codec, queued work,
   * parameter sets and readiness. The Surface attachment is untouched.
   */
  override fun beginShare(share: Any) {
    synchronized(lock) {
      if (ended) return
      tokens.beginShare(share)
      retireLocked(clearSets = true, completion = null)
    }
  }

  /** Ends [share] if it is still the current one; a late old end does nothing. */
  override fun endShare(share: Any): Boolean = synchronized(lock) {
    if (!tokens.endShare(share)) return false
    retireLocked(clearSets = true, completion = null)
    true
  }

  /**
   * Binds [surface] to [attachment]. A new token always retires the previous
   * codec and reconfigures, even when Android hands back the same Surface
   * object. An already attached token is refused.
   */
  override fun attachSurface(attachment: Any, surface: Surface): Boolean = synchronized(lock) {
    if (ended) return false
    // This early refusal is advisory. Every codec acquisition reserves its
    // own slot on the driver, including replacements on the same attachment.
    if (!releaseFailures.admits(attachment)) return false
    val previous = tokens.surfaceOwner
    if (!tokens.attachSurface(attachment)) return false
    this.surface = surface
    if (previous == null) retireLocked(clearSets = false, completion = null)
    else retireAttachmentLocked(previous)
    if (sets != null) requestConfigureLocked()
    true
  }

  override fun detachSurface(attachment: Any): Boolean = synchronized(lock) {
    if (!tokens.detachSurface(attachment)) return false
    surface = null
    retireAttachmentLocked(attachment)
  }

  private fun retireAttachmentLocked(token: Any): Boolean {
    val scheduled = retireLocked(clearSets = false, fence = token, completion = {
      attachmentLedger.released(token, it)
    })
    if (!scheduled) main.post { attachmentLedger.released(token, false) }
    return scheduled
  }

  /**
   * Ends the decoder after queued driver work. Main receives the current
   * attachment's actual outcome before [onReleased], which summarizes every
   * borrower. A false return means no global completion was scheduled.
   */
  override fun shutdown(onReleased: ((released: Boolean) -> Unit)?): Boolean = synchronized(lock) {
    if (ended) return false
    ended = true
    val attachment = tokens.surfaceOwner
    tokens.clear()
    surface = null
    val scheduled = retireLocked(clearSets = true, completion = null)
    val fenced = driver.execute {
      val attachmentClean = attachment == null || !releaseFailures.failed(attachment)
      val decoderClean = !releaseFailures.any()
      main.post {
        if (attachment != null) attachmentLedger.released(attachment, attachmentClean)
        onReleased?.invoke(decoderClean)
      }
    }
    if (!fenced && attachment != null) main.post { attachmentLedger.released(attachment, false) }
    onRendered = null
    onFirstFrame = null
    onPictureSizeChanged = null
    onKeyframeRequest = null
    onTerminalError = null
    onSyncLoss = null
    driver.shutdown()
    scheduled && fenced
  }

  /** Convenience for callers that do not need the release completion. */
  fun shutdown(): Boolean = shutdown(null)

  // MARK: - Input

  /**
   * One inbound payload from [share]. [keyframe] is the wire header's flag
   * when the caller has it; null means only the payload is known and an IRAP
   * NAL may be recognized (it never promotes a delta). Returns true when the
   * payload was applied or admitted, never that a frame was drawn.
   */
  override fun submit(share: Any, kind: MirrorWireKind, payload: ByteArray, keyframe: Boolean?): Boolean =
    submit(share, kind, payload, keyframe, MirrorAdmission())

  override fun submit(
    share: Any, kind: MirrorWireKind, payload: ByteArray, keyframe: Boolean?, admission: MirrorAdmission,
  ): Boolean =
    when (kind) {
      MirrorWireKind.PARAMETER_SETS -> applyParameterSets(share, payload)
      MirrorWireKind.FRAME -> submitAccessUnit(share, payload, keyframe, admission)
      else -> false
    }

  /** Convenience for callers without the wire header flag. */
  fun submit(share: Any, kind: MirrorWireKind, payload: ByteArray): Boolean =
    submit(share, kind, payload, null)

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
    // A structurally valid kind 0 is not yet a usable configuration: every
    // SPS must parse to the same capped size, with VPS and PPS present,
    // before replacing what works now.
    val size = decoded.validatedSize() ?: return false
    synchronized(lock) {
      if (!tokens.isShare(share)) return false
      if (decoded.sameAs(sets)) return false
      sets = decoded
      spsSize = size
      retireLocked(clearSets = false, completion = null, parameterChange = true)
      if (surface != null) requestConfigureLocked()
      return true
    }
  }

  override fun awaitDeltaRoom(share: Any, bytes: Int) {
    val feed = synchronized(lock) {
      if (!tokens.isShare(share)) return
      owner?.feed ?: return
    }
    feed.awaitDeltaRoom(bytes)
  }

  private fun submitAccessUnit(
    share: Any, payload: ByteArray, keyframe: Boolean?, admission: MirrorAdmission,
  ): Boolean {
    val params = synchronized(lock) {
      if (!tokens.isShare(share)) return false
      sets ?: return false
    }
    // One validated split decides every boundary the codec will see: Annex B
    // conversion, in-band parameter-set inspection and IRAP recognition all
    // read the same NAL list, so they cannot disagree about the unit.
    val units = MirrorHevc.nalUnits(payload, params.nalLength) ?: run {
      synchronized(lock) {
        if (tokens.isShare(share) && sets === params) {
          owner?.let { loseSyncLocked(it, DecoderLossReason.MALFORMED) }
        }
      }
      return false
    }
    // The keyframe status is known from the validated NALs without a copy, and
    // it decides which feed budget the unit must fit: a delta can never be
    // admitted past the bounded delta queue, so refuse it before conversion
    // allocates, while a recovery keyframe may use the whole framing cap.
    val isKeyframe = keyframe ?: MirrorHevc.hasIrap(payload, units)
    // Conversion allocates; it runs outside the lock. Admission is rechecked
    // on the parameter-set identity and share token, not the codec
    // generation: a Surface swap must not drop a fresh keyframe.
    val annexB = MirrorHevc.toAnnexB(payload, units, maxAnnexBBytes(isKeyframe)) ?: run {
      synchronized(lock) {
        if (tokens.isShare(share) && sets === params) {
          owner?.let { loseSyncLocked(it, DecoderLossReason.ANNEX_B_OVERSIZE) }
        }
      }
      return false
    }
    // In-band VPS/SPS/PPS that differ from the tracked kind 0 would change the
    // codec's configuration behind it: refuse the unit and recover.
    if (MirrorHevc.untrackedParameterSets(payload, units, params)) {
      synchronized(lock) {
        if (tokens.isShare(share) && sets === params) {
          owner?.let { loseSyncLocked(it, DecoderLossReason.UNTRACKED_PARAMETERS) }
        }
      }
      return false
    }
    synchronized(lock) {
      if (!tokens.isShare(share) || sets !== params) return false
      val active = owner ?: return false
      if (active.revoked) return false
      val presentationUs = maxOf(System.nanoTime() / 1_000, lastPresentationUs + 1)
      lastPresentationUs = presentationUs
      when (active.feed.offer(AccessUnit(annexB, isKeyframe, presentationUs, admission))) {
        FeedQueue.Offer.QUEUED -> return true
        // The wait is already open: this delta was never takeable, so a burst
        // must not cost another loss (and another control retirement).
        FeedQueue.Offer.DROPPED_WHILE_WAITING -> return false
        FeedQueue.Offer.OVERFLOW -> {
          loseSyncLocked(active, DecoderLossReason.FEEDER_BACKLOG)
          return false
        }
        FeedQueue.Offer.CLOSED -> return false
      }
    }
  }

  // MARK: - Driver (all blocking MediaCodec lifecycle work)

  private fun requestConfigureLocked() {
    val ticket = ++driverTicket
    driver.execute { configureOnDriver(ticket) }
  }

  /**
   * Orders [completion] behind every earlier driver task, including a
   * configure that still borrows the Surface even when no codec is installed
   * yet. Returns false when the driver is shut down: the completion will not
   * run and nothing was promised.
   */
  private fun requestReleaseLocked(
    target: CodecOwner?,
    completion: ((Boolean) -> Unit)?,
    fence: Any? = null,
  ): Boolean {
    if (target == null && completion == null) return !driver.isShutdown()
    return driver.execute {
      if (target != null) releaseOnDriver(target)
      if (completion != null) {
        val clean = fence == null || !releaseFailures.failed(fence)
        main.post { completion(clean) }
      }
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
    var opened: DecoderOpen.Started<MediaCodec>? = null
    var openedName: String? = null
    for (name in candidates(width, height)) {
      if (synchronized(lock) { driverTicket != ticket }) return
      when (val result = openDecoderCandidate(
        ledger = releaseFailures,
        attachment = snapshot.attachment,
        surface = snapshot.surface,
        create = { MediaCodec.createByCodecName(name) },
        configure = { candidate ->
          val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_HEVC, width, height)
          format.setByteBuffer("csd-0", ByteBuffer.wrap(snapshot.params.annexB()))
          format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, maxInputBytes(width, height))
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
          opened = result
          openedName = name
          break
        }
        is DecoderOpen.Refused -> Log.w(TAG, "decoder $name refused ${width}x$height: ${result.error}")
        DecoderOpen.NoSlot -> {
          synchronized(lock) {
            if (driverTicket == ticket) reportTerminalLocked(
              MirrorDecoderError.CodecFailed(true, RETENTION_FULL, "codec retention full"), snapshot.share,
            )
          }
          return
        }
      }
    }
    val acquisition = opened
    if (acquisition == null) {
      synchronized(lock) {
        if (driverTicket == ticket) reportTerminalLocked(MirrorDecoderError.NoDecoder(width, height), snapshot.share)
      }
      return
    }
    val codec = acquisition.codec
    var stale = false
    var installed: CodecOwner? = null
    synchronized(lock) {
      if (driverTicket != ticket || surface !== snapshot.surface ||
        sets !== snapshot.params || !tokens.isShare(snapshot.share) ||
        !tokens.isSurface(snapshot.attachment)
      ) {
        stale = true
      } else {
        val gen = ++generation
        val created = CodecOwner(gen, codec, snapshot.share, snapshot.attachment, snapshot.surface, acquisition.slot)
        owner = created
        decoderName = openedName
        outputSize = null
        // A replacement codec always waits for a fresh keyframe: a cached IDR
        // from an earlier codec could be preceded by deltas this codec never saw.
        created.feed.onParameterSets()
        startRecoveryLocked(created, FIRST_FRAME_GRACE_MS)
        installed = created
        Log.i(TAG, "decoder $openedName for ${width}x$height")
      }
    }
    if (stale) {
      runCatching { codec.stop() }.onFailure { Log.w(TAG, "stale stop: $it") }
      releaseCodec(codec, snapshot.surface, acquisition.slot)
      return
    }
    val target = installed ?: return
    // Listener registration is a platform call: outside the shared lock. A
    // failure retires this owner and reports a terminal error.
    if (!observeRendered(target)) return
    synchronized(lock) {
      if (isCurrentLocked(target)) startWorkers(target)
    }
  }

  private fun releaseOnDriver(target: CodecOwner) {
    // The drain never holds the shared lock while taking the render lock.
    synchronized(target.renderLock) {
      runCatching { target.codec.stop() }.onFailure { Log.w(TAG, "stop: $it") }
      releaseCodec(target.codec, target.surface, target.slot)
    }
  }

  private fun releaseCodec(codec: MediaCodec, surface: Surface, slot: ReleaseLedger.Slot) {
    runCatching { codec.release() }.fold(
      onSuccess = { slot.free() },
      onFailure = {
        slot.retain(codec, surface)
        Log.w(TAG, "release: $it")
      },
    )
  }

  /** Revoke the owner before scheduling release and its attachment fence. */
  private fun retireLocked(
    clearSets: Boolean,
    completion: ((Boolean) -> Unit)?,
    fence: Any? = null,
    parameterChange: Boolean = false,
  ): Boolean {
    driverTicket++
    generation++
    tokens.bumpEpoch()
    // Reconfiguration (share, attachment, parameter sets, failure) is a new
    // readiness generation: a render of the old codec never settles it.
    val displaced = readiness
    if (!parameterChange) uninterruptedSince = displaced + 1
    readiness += 1
    val old = owner
    owner = null
    old?.let { retired ->
      retired.revoked = true
      retired.feed.close()
      retired.recoveryCheck?.let(main::removeCallbacks)
      retired.recoveryCheck = null
      retired.ledger.clear()
    }
    outputSize = null
    picture = null
    if (clearSets) {
      sets = null
      spsSize = null
    }
    // The decision made under the displaced readiness is stale even when the
    // codec that produced it is already gone; the consumer keys retirement to
    // the exact generation, so this cannot cancel a newer one.
    notifyDisplacedLocked(displaced)
    return requestReleaseLocked(old, completion, fence)
  }

  /**
   * Delivers a readiness displacement on [main]. It is not tied to the codec
   * being current: a queued loss from an already retired codec still has to
   * retire the decision it displaced. Only a replaced callback drops it.
   */
  private fun notifyDisplacedLocked(displaced: Long) {
    val notify = onSyncLoss ?: return
    main.post {
      val current = synchronized(lock) { onSyncLoss === notify }
      if (current) notify(displaced)
    }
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
            owner.dequeueStartedAt = System.nanoTime()
            try {
              while (index < 0 && !owner.revoked) index = owner.codec.dequeueInputBuffer(INPUT_WAIT_US)
            } finally {
              owner.dequeueStartedAt = 0L
            }
            if (index < 0) {
              loseSync(owner, DecoderLossReason.FEEDER_REJECTION)
              continue
            }
            val buffer = owner.codec.getInputBuffer(index)
            if (buffer == null) {
              owner.codec.queueInputBuffer(index, 0, 0, 0, 0)
              loseSync(owner, DecoderLossReason.FEEDER_REJECTION)
              continue
            }
            buffer.clear()
            if (unit.data.size > buffer.capacity()) {
              owner.codec.queueInputBuffer(index, 0, 0, 0, 0)
              loseSync(owner, DecoderLossReason.FEEDER_REJECTION)
              continue
            }
            buffer.put(unit.data)
            // Record admission before the codec can render the frame: a fast
            // rendered callback must find its correlation entry instead of
            // being discarded. The entry is rolled back if submission fails.
            // The generation and input revision are the packet's own frozen
            // values, never what the session holds now.
            owner.ledger.onInputAdmitted(
              unit.presentationUs, unit.keyframe, take.chain,
              unit.admission.controlRevision, unit.admission.ingressGeneration,
            )
            try {
              owner.codec.queueInputBuffer(
                index,
                0,
                unit.data.size,
                unit.presentationUs,
                if (unit.keyframe) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0,
              )
            } catch (error: Exception) {
              owner.ledger.discard(unit.presentationUs)
              throw error
            }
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
                runCatching { owner.codec.releaseOutputBuffer(index, false) }
              } else {
                runCatching { owner.codec.releaseOutputBuffer(index, true) }.onFailure { error ->
                  handleCodecError(owner, error)
                }
              }
            }
          }
          index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
            // A platform call and its parsing stay off the shared lock; only
            // the bounded result is published under it.
            val format = owner.codec.outputFormat
            val parsed = parseOutputSize(format)
            if (parsed == null) {
              fail(
                owner,
                MirrorDecoderError.CodecFailed(
                  true,
                  0,
                  "output size ${format.intOrNull(MediaFormat.KEY_WIDTH)}x" +
                    "${format.intOrNull(MediaFormat.KEY_HEIGHT)}",
                ),
              )
            } else {
              synchronized(lock) {
                if (!isCurrentLocked(owner)) return@synchronized
                outputSize = parsed
              }
            }
          }
        }
      } catch (error: Exception) {
        if (owner.revoked) return
        handleCodecError(owner, error)
      }
    }
  }

  /**
   * The output picture from a codec format, or null when it cannot be trusted.
   * The coded size is checked first, then crop bounds must be ordered and
   * contained in it, and every sum is widened: `right - left + 1` in Int can
   * wrap, and a small crop must not mask an invalid coded size.
   */
  private fun parseOutputSize(format: MediaFormat): MirrorGeometry.Size? = validatedOutputSize(
    codedWidth = format.intOrNull(MediaFormat.KEY_WIDTH),
    codedHeight = format.intOrNull(MediaFormat.KEY_HEIGHT),
    cropLeft = format.intOrNull("crop-left"),
    cropRight = format.intOrNull("crop-right"),
    cropTop = format.intOrNull("crop-top"),
    cropBottom = format.intOrNull("crop-bottom"),
  )

  private fun MediaFormat.intOrNull(key: String): Int? = try {
    if (containsKey(key)) getInteger(key) else null
  } catch (_: Exception) {
    null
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
    val (recipient, render) = synchronized(lock) {
      if (!isCurrentLocked(owner) || presentationUs <= owner.lastRenderedUs) return
      owner.lastRenderedUs = presentationUs
      // Only a real render from the post-loss input chain can clear recovery.
      if (!owner.ledger.onRendered(presentationUs)) return
      val controlRevision = owner.ledger.renderedControl()
      owner.recovery.onKeyframe()
      cancelRecoveryCheckLocked(owner)
      val size = outputSize
        ?: spsSize?.let { MirrorGeometry.Size(it.width.toDouble(), it.height.toDouble()) }
        ?: return
      val recipient = onRendered
      // Both values belong to the unit that rendered, recorded at its own
      // admission: a later grant or picture publication never relabels it.
      val ingressGeneration = owner.ledger.renderedIngress()
      val readinessAtRender = readiness
      val first = owner.renderReports.isFirst
      // The readiness is part of the report identity: the first render after a
      // loss is reported even at the same size, so recovery is always visible.
      if (!owner.renderReports.record(size, ingressGeneration, controlRevision, readinessAtRender)) return
      picture = size
      if (recipient == null) {
        val legacy = if (first) onFirstFrame else onPictureSizeChanged
        main.post {
          val valid = synchronized(lock) {
            isCurrentLocked(owner) && onRendered == null && readiness == readinessAtRender &&
              (if (first) onFirstFrame else onPictureSizeChanged) === legacy
          }
          if (valid) legacy?.invoke(size)
        }
        return
      }
      val render = MirrorRendered(
        share = owner.share,
        attachment = owner.surfaceToken,
        size = size,
        ingressGeneration = ingressGeneration,
        controlRevision = controlRevision,
        readinessGeneration = readinessAtRender,
        isCurrent = {
          synchronized(lock) {
            isCurrentLocked(owner) && onRendered === recipient && readiness == readinessAtRender
          }
        },
      )
      recipient to render
    }
    if (render.isCurrent()) recipient.deliver(render)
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

  private fun loseSyncLocked(owner: CodecOwner, reason: DecoderLossReason) {
    if (!isCurrentLocked(owner)) return
    // The chain moves before the ledger records the loss: a keyframe already
    // polled by the feeder carries the old chain and cannot arm the floor.
    val chain = owner.feed.onParameterSets()
    val firstLoss = owner.ledger.onLoss(chain, reason)
    owner.recovery.onLoss(SystemClock.uptimeMillis(), 0)
    // Readiness is invalidated here, synchronously under the decoder lock,
    // before any posted notification: a queued input, rendered callback or
    // control offer sees the loss immediately. Only cleanup is deferred.
    val displaced = readiness
    uninterruptedSince = displaced + 1
    readiness += 1
    scheduleRecoveryLocked(owner)
    // The visible picture is frozen from here until a fresh keyframe renders:
    // a control lease over it must retire, revalidated at dispatch. The
    // displaced generation names exactly the decision this loss retires.
    if (firstLoss) {
      val detail = if (reason == DecoderLossReason.FEEDER_BACKLOG) {
        val started = owner.dequeueStartedAt
        val dequeueUs = if (started == 0L) -1L else (System.nanoTime() - started) / 1_000
        owner.feed.overflowDetail(dequeueUs)
      } else {
        null
      }
      reason.log(detail)
    }
    notifyDisplacedLocked(displaced)
  }

  private fun loseSync(owner: CodecOwner, reason: DecoderLossReason) {
    synchronized(lock) { loseSyncLocked(owner, reason) }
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
            // A codec that keeps demanding reconfiguration must settle: each
            // recovery asks once, and the owner fails when the count runs out.
            owner.recoverableErrors += 1
            if (owner.recoverableErrors >= MAX_RECOVERABLE_ERRORS) {
              MirrorDecoderError.CodecFailed(
                fatal = true,
                code = error.errorCode,
                reason = error.diagnosticInfo ?: error.message ?: "codec exception",
              )
            } else {
              null
            }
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
      loseSync(owner, DecoderLossReason.CODEC_ERROR)
    }
  }

  /**
   * One terminal event per owner, delivered only while its share and
   * configuration epoch are still current: a replacement configuration can
   * never be failed by a delayed callback from the retired one.
   */
  private fun fail(owner: CodecOwner, error: MirrorDecoderError) {
    var callback: ((MirrorDecoderError) -> Unit)? = null
    var share: Any? = null
    var epoch = 0
    synchronized(lock) {
      if (!isCurrentLocked(owner) || owner.failed) return
      owner.failed = true
      callback = onTerminalError
      share = tokens.shareOwner
      retireLocked(clearSets = false, completion = null)
      epoch = tokens.epoch
    }
    val recipient = callback
    if (recipient != null) reportTerminal(recipient, share, epoch, error)
  }

  private fun reportTerminalLocked(error: MirrorDecoderError, share: Any?) {
    val recipient = onTerminalError ?: return
    reportTerminal(recipient, share, tokens.epoch, error)
  }

  private fun reportTerminal(
    recipient: (MirrorDecoderError) -> Unit,
    share: Any?,
    epoch: Int,
    error: MirrorDecoderError,
  ) {
    main.post {
      val current = synchronized(lock) {
        onTerminalError === recipient && tokens.isShare(share) && tokens.isEpoch(epoch)
      }
      if (current) recipient(error)
    }
  }

  private fun isCurrentLocked(candidate: CodecOwner): Boolean =
    owner === candidate && !candidate.revoked &&
      tokens.isShare(candidate.share) && tokens.isSurface(candidate.surfaceToken)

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
    private const val RETENTION_FULL = -1
    private const val MAX_RECOVERABLE_ERRORS = 5
    private const val MAX_IN_FLIGHT = 64
    private const val DEFAULT_WIDTH = 1920
    private const val DEFAULT_HEIGHT = 1080
    private const val MAX_INPUT_BYTES = MirrorHevc.MAX_FRAME_PAYLOAD

    /**
     * Input buffers must be able to hold any access unit the framing layer
     * admits: a recovery keyframe can be up to [MirrorHevc.MAX_FRAME_PAYLOAD]
     * even for a small picture, and a buffer that refuses it can never restore
     * synchronization. The SPS validator caps a picture at
     * [MirrorHevc.MAX_CODED_PIXELS], the same 32 MiB, so the pixel term can
     * never raise this above the framing cap; asking the codec to reserve more
     * would only allocate memory no admitted unit can use.
     */
    internal fun maxInputBytes(width: Int, height: Int): Int =
      (width.toLong() * height.toLong())
        .coerceAtMost(MAX_INPUT_BYTES.toLong())
        .coerceAtLeast(MirrorHevc.MAX_FRAME_PAYLOAD.toLong())
        .toInt()

    /**
     * Most Annex B bytes a unit can ever be admitted with, by keyframe status:
     * one keyframe may use the whole framing cap while the delta queue stays
     * bounded at [MAX_QUEUED_BYTES]. An oversized delta is refused before its
     * copy allocates, exactly as the feed would reject it afterwards.
     */
    internal fun maxAnnexBBytes(keyframe: Boolean): Int =
      if (keyframe) MirrorHevc.MAX_FRAME_PAYLOAD else MAX_QUEUED_BYTES
  }
}

/**
 * One admitted access unit: Annex B bytes, the wire header's keyframe flag
 * (or conservative IRAP recognition when the seam has no flag), and a
 * monotonic presentation time in microseconds.
 */
internal class AccessUnit(
  val data: ByteArray,
  val keyframe: Boolean,
  val presentationUs: Long,
  /** Frozen at packet ingress: generation and input revision, never relabelled later. */
  val admission: MirrorAdmission = MirrorAdmission(),
)

/**
 * One codec's own bounded feed: capacity, byte budget, keyframe gating and a
 * close that wakes a waiting feeder. Being per codec is what stops a retired
 * feeder from taking the replacement's keyframe.
 *
 * Every queued unit is stamped with the queue's loss chain when it is
 * offered. A loss (parameter sets, overflow, close of the reference chain)
 * bumps the chain and empties the queue under the same monitor, so a unit
 * polled before the loss can never clear the wait or arm the render floor
 * after it. Dequeue, byte accounting, reset and offer all run under that one
 * monitor: a concurrent reset cannot leave [queuedBytes] understated.
 *
 * [capacity] and [byteBudget] bound the deltas queued behind a keyframe, not
 * the keyframe itself: one recovery frame may be as large as [keyframeBudget]
 * (the framing limit) while the bounded delta queue stays small. Counting the
 * keyframe against a delta bound would let the next delta evict the very
 * keyframe that restores synchronization.
 */
internal class FeedQueue(
  private val capacity: Int,
  private val byteBudget: Int,
  private val keyframeBudget: Int = byteBudget,
  private val waitForRoom: (Any, Long) -> Unit = TimeUnit.NANOSECONDS::timedWait,
) {
  sealed interface Take {
    /** [chain] is the loss chain the unit was offered in. */
    data class Frame(val unit: AccessUnit, val chain: Int) : Take
    data object Empty : Take
    data object Closed : Take
  }

  enum class Offer { QUEUED, DROPPED_WHILE_WAITING, OVERFLOW, CLOSED }

  private class Queued(val unit: AccessUnit, val chain: Int)

  /**
   * Why one [offer] overflowed: the bounded queue it refused, the unit that
   * did not fit, which bound said no, and how long the reader had already
   * waited in this burst (-1 when it had not waited). Allocated only on an
   * overflow, never per frame.
   */
  private class Overflow(
    val deltaCount: Int,
    val deltaBytes: Int,
    val unitBytes: Int,
    val countLimit: Boolean,
    val byteLimit: Boolean,
    val waitNanos: Long,
  )

  private val monitor = Object()
  private val queue = ArrayDeque<Queued>()
  private var closed = false
  private var chain = 0

  /** Bytes of queued deltas; a keyframe at the head does not count against [byteBudget]. */
  private var deltaBytes = 0
  private var waitedForRoom = false

  /** How long the reader waited in this burst, or -1 when it did not wait. */
  private var waitedNanos = -1L

  /** Last overflow decision; read by [overflowDetail] right after it. */
  private var overflow: Overflow? = null

  /** Guarded by [monitor]; volatile so the feeder and tests can read it. */
  @Volatile
  var needKeyframe = true
    private set
  @Volatile
  var queuedBytes = 0
    private set
  @Volatile
  var dropped = 0
    private set

  /**
   * A loss of the reference chain: everything queued belongs to the old one.
   * Returns the new chain, which the render ledger records with the loss.
   */
  fun onParameterSets(): Int = synchronized(monitor) {
    chain += 1
    waitedForRoom = false
    waitedNanos = -1L
    clearLocked()
    needKeyframe = true
    monitor.notifyAll()
    chain
  }

  private fun clearLocked() {
    queue.clear()
    queuedBytes = 0
    deltaBytes = 0
  }

  private fun deltaFits(bytes: Int): Boolean {
    val queuedDeltas = queue.size - if (queue.firstOrNull()?.unit?.keyframe == true) 1 else 0
    return queuedDeltas < capacity && deltaBytes + bytes <= byteBudget
  }

  // One pause per burst, never per frame on a slow codec. 8 ms stays under one
  // 120 Hz interval, so the serial reader keeps up. Wire size is a lower bound;
  // offer still enforces the exact converted size under lock.
  fun awaitDeltaRoom(bytes: Int) = synchronized(monitor) {
    if (closed || waitedForRoom || bytes > byteBudget || deltaFits(bytes)) return
    waitedForRoom = true
    val started = System.nanoTime()
    var remaining = TimeUnit.MILLISECONDS.toNanos(8)
    val deadline = started + remaining
    try {
      while (remaining > 0 && !closed && !deltaFits(bytes)) {
        try {
          waitForRoom(monitor, remaining)
        } catch (_: InterruptedException) {
          Thread.currentThread().interrupt()
          return
        }
        remaining = deadline - System.nanoTime()
      }
    } finally {
      waitedNanos = System.nanoTime() - started
    }
  }

  /**
   * Queues like native `onFrame`: a delta behind a queued keyframe is kept,
   * because only the feeder filters while it waits. With no keyframe queued
   * the wait makes every delta untakeable (a later keyframe clears it), so a
   * burst is refused here instead of overflowing into a redundant loss.
   */
  fun offer(unit: AccessUnit): Offer = synchronized(monitor) {
    if (closed) return Offer.CLOSED
    val bytes = unit.data.size
    if (unit.keyframe) {
      // Record what the keyframe displaces before clearing: a keyframe overflow
      // is still diagnosed from the deltas it threw away.
      val queuedDeltas = queue.size - if (queue.firstOrNull()?.unit?.keyframe == true) 1 else 0
      val queuedDeltaBytes = deltaBytes
      clearLocked()
      if (bytes > keyframeBudget) {
        overflow = Overflow(
          queuedDeltas,
          queuedDeltaBytes,
          bytes,
          countLimit = false,
          byteLimit = true,
          waitNanos = if (waitedForRoom) waitedNanos else -1L,
        )
        dropped += 1
        needKeyframe = true
        return Offer.OVERFLOW
      }
      queue.addLast(Queued(unit, chain))
      queuedBytes = bytes
      monitor.notifyAll()
      return Offer.QUEUED
    }
    // A delta offered while the wait is open and no keyframe is queued can
    // never be taken: the feeder refuses it, and any later keyframe clears it.
    // Refusing it here keeps the bounded queue empty instead of letting a
    // burst overflow into a second loss (a new readiness generation, control
    // retirement and recovery ask) for a chain that is already recovering.
    if (needKeyframe && queue.firstOrNull()?.unit?.keyframe != true) {
      dropped += 1
      return Offer.DROPPED_WHILE_WAITING
    }
    // The keyframe at the head has its own slot: only the deltas behind it
    // count against [capacity], exactly like [byteBudget]. Evicting the
    // keyframe here would freeze the picture until recovery asks again.
    if (!deltaFits(bytes)) {
      val queuedDeltas = queue.size - if (queue.firstOrNull()?.unit?.keyframe == true) 1 else 0
      overflow = Overflow(
        deltaCount = queuedDeltas,
        deltaBytes = deltaBytes,
        unitBytes = bytes,
        countLimit = queuedDeltas >= capacity,
        byteLimit = deltaBytes + bytes > byteBudget,
        // A wait whose burst already drained is not this overflow's wait.
        waitNanos = if (waitedForRoom) waitedNanos else -1L,
      )
      dropped += queue.size + 1
      clearLocked()
      needKeyframe = true
      return Offer.OVERFLOW
    }
    queue.addLast(Queued(unit, chain))
    queuedBytes += bytes
    deltaBytes += bytes
    monitor.notifyAll()
    return Offer.QUEUED
  }

  /**
   * One line of numbers describing the last overflow, or null when none has
   * happened. [dequeueUs] is how long the feeder has been inside its current
   * codec input dequeue, or -1 when it is not in one. Allocates only on a
   * loss, never per frame.
   */
  fun overflowDetail(dequeueUs: Long): String? = synchronized(monitor) {
    val o = overflow ?: return null
    val limit = when {
      o.countLimit && o.byteLimit -> "count+bytes"
      o.countLimit -> "count"
      o.byteLimit -> "bytes"
      else -> "none"
    }
    buildString {
      append("queued=").append(o.deltaCount)
      append(" queuedB=").append(o.deltaBytes)
      append(" unitB=").append(o.unitBytes)
      append(" limit=").append(limit)
      append(" waitUs=").append(if (o.waitNanos < 0) "none" else o.waitNanos / 1_000)
      append(" dequeueUs=").append(if (dequeueUs < 0) "none" else dequeueUs)
    }
  }

  fun take(timeoutMs: Long): Take = synchronized(monitor) {
    val deadline = System.currentTimeMillis() + timeoutMs
    while (queue.isEmpty() && !closed) {
      val wait = deadline - System.currentTimeMillis()
      if (wait <= 0) return Take.Empty
      try {
        monitor.wait(wait)
      } catch (_: InterruptedException) {
        return Take.Empty
      }
    }
    if (queue.isEmpty()) return Take.Closed
    val item = queue.removeFirst()
    queuedBytes -= item.unit.data.size
    if (!item.unit.keyframe) deltaBytes -= item.unit.data.size
    if (waitedForRoom) {
      if (queue.isEmpty()) {
        waitedForRoom = false
        waitedNanos = -1L
      }
      monitor.notifyAll()
    }
    if (needKeyframe && !item.unit.keyframe) {
      // Waiting for a keyframe: this reference has no current chain. The
      // loss that set the wait owns recovery; the feeder never feeds it.
      dropped += 1
      return Take.Empty
    }
    // Only a keyframe from the chain the wait belongs to clears it. A
    // keyframe polled before a loss stays in the old chain and leaves the
    // wait for the fresh one the recovery ask will bring.
    if (item.unit.keyframe && item.chain == chain) needKeyframe = false
    return Take.Frame(item.unit, item.chain)
  }

  fun close() = synchronized(monitor) {
    closed = true
    clearLocked()
    monitor.notifyAll()
  }
}

/**
 * Opaque share and Surface-attachment tokens. Identity is the token, never
 * `Surface == Surface`: Android may hand back the same Surface object for a
 * new attachment, and an old detach must not clear it. [epoch] moves on every
 * ownership or configuration change; a delayed terminal callback carries the
 * epoch it was produced under and is dropped when anything moved since.
 */
internal class OwnerTokens {
  var shareOwner: Any? = null
    private set
  var surfaceOwner: Any? = null
    private set
  var epoch = 0
    private set

  fun beginShare(owner: Any) {
    shareOwner = owner
    moved()
  }

  fun endShare(owner: Any): Boolean {
    if (shareOwner == null || shareOwner !== owner) return false
    shareOwner = null
    moved()
    return true
  }

  fun isShare(owner: Any?): Boolean = owner != null && shareOwner === owner

  /** True when this token is new (or different), even for the same Surface object. */
  fun attachSurface(owner: Any): Boolean {
    if (surfaceOwner === owner) return false
    surfaceOwner = owner
    moved()
    return true
  }

  fun detachSurface(owner: Any): Boolean {
    if (surfaceOwner == null || surfaceOwner !== owner) return false
    surfaceOwner = null
    moved()
    return true
  }

  fun isSurface(owner: Any?): Boolean = owner != null && surfaceOwner === owner

  /** A codec generation moved: pending callbacks of the old one are stale. */
  fun bumpEpoch() {
    moved()
  }

  fun isEpoch(captured: Int): Boolean = captured == epoch

  fun clear() {
    shareOwner = null
    surfaceOwner = null
    moved()
  }

  private fun moved() {
    epoch++
  }
}

// Explicit labels keep the diagnostic vocabulary stable under R8.
internal enum class DecoderLossReason(private val label: String) {
  MALFORMED("MALFORMED"),
  ANNEX_B_OVERSIZE("ANNEX_B_OVERSIZE"),
  UNTRACKED_PARAMETERS("UNTRACKED_PARAMETERS"),
  FEEDER_BACKLOG("FEEDER_BACKLOG"),
  FEEDER_REJECTION("FEEDER_REJECTION"),
  CODEC_ERROR("CODEC_ERROR");

  fun log(detail: String? = null) {
    try {
      Log.i("AppShareHevc", if (detail == null) "sync loss $label" else "sync loss $label $detail")
    } catch (_: RuntimeException) {
      // Local JVM tests have no Android log service.
    }
  }
}

/**
 * Bounded correlation between access units actually queued to a codec and
 * its rendered callbacks. An entry is stamped at input admission with the
 * loss epoch of that moment; a rendered pts clears recovery only when its
 * epoch is still current and it lies at or after the first keyframe admitted
 * after the loss *from the loss's own feed chain*. A keyframe the feeder
 * polled before the loss carries the old chain, so it can neither arm the
 * floor nor cancel the retry the fresh chain still needs. The map is capped,
 * so a best-effort (or absent) rendered callback can never retain an
 * unbounded ledger.
 */
internal class RenderLedger(private val capacity: Int = 64) {
  private class Entry(val epoch: Int, val control: Long, val ingress: Long)

  private val entries = LinkedHashMap<Long, Entry>()
  private var floorPts: Long? = null
  private var epoch = 0
  private var lossChain: Int? = null
  private var lastControl = 0L
  private var lastIngress = 0L

  var firstLoss: DecoderLossReason? = null
    private set

  var droppedUnacked = 0
    private set

  /** Each loss advances the render fence. Only the first since an accepted render gets a marker. */
  @Synchronized
  fun onLoss(chain: Int, reason: DecoderLossReason): Boolean {
    epoch++
    floorPts = null
    lossChain = chain
    if (firstLoss != null) return false
    firstLoss = reason
    return true
  }

  /**
   * A unit was actually queued to the codec: correlate its pts now. Only a
   * keyframe from the chain the last loss recorded may establish the floor.
   * [control] and [ingress] are the packet's frozen input revision and
   * picture generation at ingress, kept with the unit.
   */
  @Synchronized
  fun onInputAdmitted(
    presentationUs: Long, keyframe: Boolean, chain: Int, control: Long = 0, ingress: Long = 0,
  ) {
    if (keyframe && floorPts == null && (lossChain == null || chain == lossChain)) {
      floorPts = presentationUs
    }
    entries[presentationUs] = Entry(epoch, control, ingress)
    while (entries.size > capacity) {
      entries.remove(entries.keys.first())
      droppedUnacked++
    }
  }

  /**
   * The rendered pts proves progress on the post-loss chain. True when it
   * does; [renderedControl] and [renderedIngress] then carry the values
   * recorded when that unit was admitted.
   */
  @Synchronized
  fun onRendered(presentationUs: Long): Boolean {
    val entry = entries.remove(presentationUs) ?: return false
    if (entry.epoch != epoch) return false
    val floor = floorPts ?: return false
    if (presentationUs < floor) return false
    firstLoss = null
    lastControl = entry.control
    lastIngress = entry.ingress
    return true
  }

  /** The input revision of the last unit [onRendered] accepted. */
  @Synchronized
  fun renderedControl(): Long = lastControl

  /** The picture generation of the last unit [onRendered] accepted. */
  @Synchronized
  fun renderedIngress(): Long = lastIngress

  /**
   * The unit was never queued to the codec after all: forget its correlation
   * and, if it was the floor, reopen the wait for a keyframe.
   */
  @Synchronized
  fun discard(presentationUs: Long) {
    entries.remove(presentationUs) ?: return
    if (floorPts == presentationUs) floorPts = null
  }

  @Synchronized
  fun clear() {
    entries.clear()
    floorPts = null
    lossChain = null
    firstLoss = null
    lastControl = 0
    lastIngress = 0
  }

  @Synchronized
  fun tracked(): Int = entries.size
}

/**
 * Validates one codec output format without Android types: coded size first,
 * then ordered and contained crop bounds, all sums widened to Long. A partial
 * crop, a wrapped extent or a crop that hides an invalid coded size is null.
 */
internal fun validatedOutputSize(
  codedWidth: Int?,
  codedHeight: Int?,
  cropLeft: Int?,
  cropRight: Int?,
  cropTop: Int?,
  cropBottom: Int?,
): MirrorGeometry.Size? {
  if (codedWidth != null && codedHeight != null) {
    if (codedWidth !in 1..MirrorHevc.MAX_DIMENSION) return null
    if (codedHeight !in 1..MirrorHevc.MAX_DIMENSION) return null
    if (codedWidth.toLong() * codedHeight.toLong() > MirrorHevc.MAX_CODED_PIXELS) return null
  }
  val anyCrop = cropLeft != null || cropRight != null || cropTop != null || cropBottom != null
  val hasCrop = cropLeft != null && cropRight != null && cropTop != null && cropBottom != null
  if (anyCrop && !hasCrop) return null
  val width: Long
  val height: Long
  if (hasCrop) {
    if (codedWidth == null || codedHeight == null) return null
    val left = cropLeft!!
    val right = cropRight!!
    val top = cropTop!!
    val bottom = cropBottom!!
    if (left < 0 || top < 0 || right < left || bottom < top) return null
    if (right >= codedWidth || bottom >= codedHeight) return null
    width = right.toLong() - left.toLong() + 1
    height = bottom.toLong() - top.toLong() + 1
  } else {
    if (codedWidth == null || codedHeight == null) return null
    width = codedWidth.toLong()
    height = codedHeight.toLong()
  }
  val max = MirrorHevc.MAX_DIMENSION.toLong()
  if (width !in 1..max || height !in 1..max) return null
  if (width * height > MirrorHevc.MAX_CODED_PIXELS) return null
  return MirrorGeometry.Size(width.toDouble(), height.toDouble())
}

/** Every codec reserves space before it can acquire the Surface. Failed
 * borrowers keep their slot and their actual handles for the decoder lifetime.
 */
internal class ReleaseLedger(private val capacity: Int = 16) {
  class Borrower(val codec: Any, val surface: Any)

  inner class Slot(val token: Any) {
    var borrower: Borrower? = null
      private set

    fun retain(codec: Any, surface: Any) = synchronized(this@ReleaseLedger) {
      check(this in slots && borrower == null)
      borrower = Borrower(codec, surface)
    }

    fun free() = synchronized(this@ReleaseLedger) {
      check(borrower == null && slots.remove(this))
    }
  }

  private val slots = LinkedHashSet<Slot>()

  @Synchronized
  fun reserve(token: Any): Slot? =
    if (admits(token)) Slot(token).also { slots.add(it) } else null

  @Synchronized
  fun admits(token: Any): Boolean =
    slots.size < capacity && slots.count { it.token === token } < MAX_BORROWERS

  @Synchronized
  fun failed(token: Any): Boolean = slots.any { it.token === token }

  @Synchronized
  fun any(): Boolean = slots.isNotEmpty()

  @Synchronized
  fun retained(token: Any): List<Borrower> =
    slots.filter { it.token === token }.mapNotNull { it.borrower }

  private companion object {
    const val MAX_BORROWERS = 8
  }
}

/**
 * The serial codec lane: every blocking MediaCodec lifecycle task runs here,
 * in submission order, off the UI and the shared lock. [execute] reports
 * whether the task was accepted; after [shutdown] it is not, so no completion
 * is promised when it cannot run.
 */
internal class DriverLane(
  private val executor: ExecutorService = Executors.newSingleThreadExecutor { runnable ->
    Thread(runnable, "appshare-hevc-driver").apply { isDaemon = true }
  },
) {
  fun execute(work: () -> Unit): Boolean = try {
    executor.execute(work)
    true
  } catch (_: RejectedExecutionException) {
    false
  }

  fun isShutdown(): Boolean = executor.isShutdown

  fun shutdown() {
    executor.shutdown()
  }

  /** Test/diagnostic only: waits for queued work to finish. */
  fun awaitTermination(timeoutMs: Long): Boolean =
    executor.awaitTermination(timeoutMs, TimeUnit.MILLISECONDS)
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

internal sealed interface DecoderOpen<out T> {
  class Started<T>(val codec: T, val slot: ReleaseLedger.Slot) : DecoderOpen<T>
  class Refused(val error: Exception) : DecoderOpen<Nothing>
  data object NoSlot : DecoderOpen<Nothing>
}

internal fun <T : Any> openDecoderCandidate(
  ledger: ReleaseLedger,
  attachment: Any,
  surface: Any,
  create: () -> T,
  configure: (T) -> Unit,
  start: (T) -> Unit,
  release: (T) -> Unit,
): DecoderOpen<T> {
  val slot = ledger.reserve(attachment) ?: return DecoderOpen.NoSlot
  var created: T? = null
  try {
    val codec = create().also { created = it }
    configure(codec)
    start(codec)
    return DecoderOpen.Started(codec, slot)
  } catch (error: Throwable) {
    val failed = created
    if (failed != null && runCatching { release(failed) }.isFailure) {
      slot.retain(failed, surface)
    } else {
      slot.free()
    }
    if (error !is Exception) throw error
    return DecoderOpen.Refused(error)
  }
}
