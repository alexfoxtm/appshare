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
  private val attachmentLedger: MirrorAttachmentLedger = MirrorAttachmentLedger.shared,
) : MirrorFrameDecoder, MirrorSurfaceSink<Surface>, MirrorSink {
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

  /** Release failures per Surface attachment until its final detach fence. */
  private val releaseFailures = ReleaseLedger()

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
  override var onKeyframeRequest: (() -> Unit)? = null

  /** Terminal failure for this owner. Delivered once, on [main]. */
  @Volatile
  override var onTerminalError: ((MirrorDecoderError) -> Unit)? = null

  @Volatile
  var decoderName: String? = null
    private set

  private inner class CodecOwner(
    val generation: Int,
    val codec: MediaCodec,
    val share: Any,
    val surfaceToken: Any,
    /** The Surface this codec may still hold until its release proves otherwise. */
    val surface: Surface?,
  ) {
    val feed = FeedQueue(MAX_QUEUED, MAX_QUEUED_BYTES)
    val recovery = RecoveryPolicy()
    val renderLock = Any()

    /** Bounded pts correlation; stamps epochs at real input admission. */
    val ledger = RenderLedger(MAX_IN_FLIGHT)

    /** Set under [lock]; read by the workers without it. */
    @Volatile
    var revoked = false
    var failed = false
    var recoveryCheck: Runnable? = null
    var firstReported = false
    var lastSize: MirrorGeometry.Size? = null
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
   * object; an identical token and object is a no-op.
   */
  override fun attachSurface(attachment: Any, surface: Surface): Boolean = synchronized(lock) {
    if (ended) return false
    // No new borrower is admitted once a failed release could no longer be
    // retained: safety never depends on dropping an unresolved resource.
    if (!releaseFailures.admits()) return false
    val previous = tokens.surfaceOwner
    val changed = tokens.attachSurface(attachment)
    if (!changed && this.surface === surface) return false
    this.surface = surface
    val completion: ((Boolean) -> Unit)? = previous?.let { superseded ->
      { released -> attachmentLedger.released(superseded, released) }
    }
    val scheduled = retireLocked(
      clearSets = false,
      completion = completion,
      fence = previous,
    )
    if (completion != null && !scheduled) attachmentLedger.released(previous!!, false)
    if (sets != null) requestConfigureLocked()
    true
  }

  /**
   * Unbinds the Surface attached by [attachment]. Ignored when a newer
   * attachment owns it. [onDetached] runs on main after the codec has
   * finished with that Surface, with true when release succeeded; release
   * the Surface only on true. False from this call means the token was stale
   * or the release work could not be scheduled (the driver is shut down):
   * nothing was promised and the completion will not run.
   */
  override fun detachSurface(
    attachment: Any,
    onDetached: ((released: Boolean) -> Unit)?,
  ): Boolean = synchronized(lock) {
    if (!tokens.isSurface(attachment)) return false
    tokens.detachSurface(attachment)
    surface = null
    retireLocked(clearSets = false, completion = onDetached, fence = attachment)
  }

  /** Convenience for callers that do not need the detach completion. */
  fun detachSurface(attachment: Any): Boolean = detachSurface(attachment, null)

  /**
   * Ends the decoder. The codec is released off-lock; [onReleased] runs on
   * main after it, with true when release succeeded, and only then may the
   * caller release the Surface. Queued driver work finishes first. False
   * means the completion could not be scheduled (already shut down).
   */
  override fun shutdown(onReleased: ((released: Boolean) -> Unit)?): Boolean = synchronized(lock) {
    ended = true
    tokens.clear()
    surface = null
    val scheduled = retireLocked(clearSets = true, completion = onReleased, decoderWide = true)
    onFirstFrame = null
    onPictureSizeChanged = null
    onKeyframeRequest = null
    onTerminalError = null
    driver.shutdown()
    scheduled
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
    when (kind) {
      MirrorWireKind.PARAMETER_SETS -> applyParameterSets(share, payload)
      MirrorWireKind.FRAME -> submitAccessUnit(share, payload, keyframe)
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
    // One validated split decides every boundary the codec will see: Annex B
    // conversion, in-band parameter-set inspection and IRAP recognition all
    // read the same NAL list, so they cannot disagree about the unit.
    val units = MirrorHevc.nalUnits(payload, params.nalLength) ?: run {
      synchronized(lock) { if (tokens.isShare(share) && sets === params) owner?.let { loseSyncLocked(it) } }
      return false
    }
    // Conversion allocates; it runs outside the lock. Admission is rechecked
    // on the parameter-set identity and share token, not the codec
    // generation: a Surface swap must not drop a fresh keyframe.
    val annexB = MirrorHevc.toAnnexB(payload, units) ?: run {
      synchronized(lock) { if (tokens.isShare(share) && sets === params) owner?.let { loseSyncLocked(it) } }
      return false
    }
    // In-band VPS/SPS/PPS that differ from the tracked kind 0 would change the
    // codec's configuration behind it: refuse the unit and recover.
    if (MirrorHevc.untrackedParameterSets(payload, units, params)) {
      synchronized(lock) { if (tokens.isShare(share) && sets === params) owner?.let { loseSyncLocked(it) } }
      return false
    }
    val isKeyframe = keyframe ?: MirrorHevc.hasIrap(payload, units)
    synchronized(lock) {
      if (!tokens.isShare(share) || sets !== params) return false
      val active = owner ?: return false
      if (active.revoked) return false
      val presentationUs = maxOf(System.nanoTime() / 1_000, lastPresentationUs + 1)
      lastPresentationUs = presentationUs
      when (active.feed.offer(AccessUnit(annexB, isKeyframe, presentationUs))) {
        FeedQueue.Offer.QUEUED -> return true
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
    decoderWide: Boolean = false,
  ): Boolean {
    if (target == null) {
      if (completion == null) return !driver.isShutdown()
      // Nothing is installed for this attachment, but an earlier borrower may
      // have failed to release its Surface. The driver is serial, so this reads
      // every outcome recorded before this fence: one attachment for a detach,
      // all of them for a decoder-wide shutdown.
      return driver.execute {
        val clean = when {
          decoderWide -> !releaseFailures.any()
          fence != null -> !releaseFailures.failed(fence)
          else -> !releaseFailures.any()
        }
        main.post { completion(clean) }
      }
    }
    return driver.execute { releaseOnDriver(target, completion, decoderWide) }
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
        release = { failed ->
          try {
            failed.release()
          } catch (error: Exception) {
            // A refused candidate that cannot be released may still hold the
            // Surface: the attachment's later detach must not report success.
            releaseFailures.record(snapshot.attachment, failed, snapshot.surface)
            throw error
          }
        },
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
    var installed: CodecOwner? = null
    synchronized(lock) {
      if (driverTicket != ticket || surface !== snapshot.surface ||
        sets !== snapshot.params || !tokens.isShare(snapshot.share) ||
        !tokens.isSurface(snapshot.attachment)
      ) {
        stale = true
      } else {
        val gen = ++generation
        val created = CodecOwner(gen, codec, snapshot.share, snapshot.attachment, snapshot.surface)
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
      runCatching { codec.release() }.onFailure {
        Log.w(TAG, "stale release: $it")
        releaseFailures.record(snapshot.attachment, codec, snapshot.surface)
      }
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

  private fun releaseOnDriver(
    target: CodecOwner,
    completion: ((Boolean) -> Unit)?,
    decoderWide: Boolean,
  ) {
    // Wait for any in-flight render submission before the codec (and with it
    // the Surface reference) is torn down. The drain never holds the shared
    // lock while taking this one.
    var released = false
    synchronized(target.renderLock) {
      val stopError = runCatching { target.codec.stop() }.exceptionOrNull()
      if (stopError != null) Log.w(TAG, "stop: $stopError")
      val releaseError = runCatching { target.codec.release() }.exceptionOrNull()
      if (releaseError != null) Log.w(TAG, "release: $releaseError")
      val clean = releaseError == null
      if (completion != null) {
        // The final fence: per attachment for a detach, decoder-wide for
        // shutdown. A false result leaves the record in place for the next
        // fence and keeps the codec and Surface alive.
        released = releaseFailures.settle(
          token = target.surfaceToken,
          codec = target.codec,
          surface = target.surface,
          clean = clean,
          decoderWide = decoderWide,
        )
      } else if (!clean) {
        // No completion was asked for (a share ended, a codec was replaced):
        // remember the failure for the attachment's eventual detach.
        releaseFailures.record(target.surfaceToken, target.codec, target.surface)
      }
    }
    if (completion != null) main.post { completion(released) }
  }

  /**
   * Retires the installed codec: fences the driver, revokes the owner, wakes
   * its feeder and hands stop/release to the driver. The Surface is untouched.
   * [fence] scopes a detach completion to one Surface attachment; a
   * decoder-wide shutdown passes [decoderWide] instead. Returns whether the
   * release work (and its completion) was scheduled.
   */
  private fun retireLocked(
    clearSets: Boolean,
    completion: ((Boolean) -> Unit)?,
    fence: Any? = null,
    decoderWide: Boolean = false,
  ): Boolean {
    driverTicket++
    generation++
    tokens.bumpEpoch()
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
    return requestReleaseLocked(old, completion, fence, decoderWide)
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
            val buffer = owner.codec.getInputBuffer(index)
            if (buffer == null) {
              owner.codec.queueInputBuffer(index, 0, 0, 0, 0)
              loseSync(owner)
              continue
            }
            buffer.clear()
            if (unit.data.size > buffer.capacity()) {
              owner.codec.queueInputBuffer(index, 0, 0, 0, 0)
              loseSync(owner)
              continue
            }
            buffer.put(unit.data)
            // Record admission before the codec can render the frame: a fast
            // rendered callback must find its correlation entry instead of
            // being discarded. The entry is rolled back if submission fails.
            owner.ledger.onInputAdmitted(unit.presentationUs, unit.keyframe, take.chain)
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
    var first = false
    var size: MirrorGeometry.Size? = null
    var callback: ((MirrorGeometry.Size) -> Unit)? = null
    synchronized(lock) {
      // Exact owner: the codec, the share and the Surface attachment this
      // callback belongs to must all still be the current ones. A callback
      // from a replaced share or attachment changes nothing.
      if (!isCurrentLocked(owner)) return
      // The codec reports frames in order; a duplicate, batched or late
      // callback never rewinds the acknowledgment.
      if (presentationUs <= owner.lastRenderedUs) return
      owner.lastRenderedUs = presentationUs
      // Progress on the post-loss chain only: the ledger stamped this pts at
      // input admission, so a picture from before the loss cannot clear it.
      if (!owner.ledger.onRendered(presentationUs)) return
      owner.recovery.onKeyframe()
      cancelRecoveryCheckLocked(owner)
      val current = outputSize
        ?: spsSize?.let { MirrorGeometry.Size(it.width.toDouble(), it.height.toDouble()) }
        ?: return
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
        isCurrentLocked(owner) &&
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
    // The chain moves before the ledger records the loss: a keyframe already
    // polled by the feeder carries the old chain and cannot arm the floor.
    val chain = owner.feed.onParameterSets()
    owner.ledger.onLoss(chain)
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
      loseSync(owner)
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
    private const val MAX_RECOVERABLE_ERRORS = 5
    private const val MAX_IN_FLIGHT = 64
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
 *
 * Every queued unit is stamped with the queue's loss chain when it is
 * offered. A loss (parameter sets, overflow, close of the reference chain)
 * bumps the chain and empties the queue under the same monitor, so a unit
 * polled before the loss can never clear the wait or arm the render floor
 * after it. Dequeue, byte accounting, reset and offer all run under that one
 * monitor: a concurrent reset cannot leave [queuedBytes] understated.
 */
internal class FeedQueue(private val capacity: Int, private val byteBudget: Int) {
  sealed interface Take {
    /** [chain] is the loss chain the unit was offered in. */
    data class Frame(val unit: AccessUnit, val chain: Int) : Take
    data object Empty : Take
    data object Closed : Take
  }

  enum class Offer { QUEUED, OVERFLOW, CLOSED }

  private class Queued(val unit: AccessUnit, val chain: Int)

  private val monitor = Object()
  private val queue = ArrayDeque<Queued>()
  private var closed = false
  private var chain = 0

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
    queue.clear()
    queuedBytes = 0
    needKeyframe = true
    monitor.notifyAll()
    chain
  }

  /**
   * Queues like native `onFrame`: a delta is not refused here because a
   * keyframe is still queued ahead of it. Only the feeder filters while it
   * waits for a keyframe, so an ordered delta behind an admitted IDR is kept.
   */
  fun offer(unit: AccessUnit): Offer = synchronized(monitor) {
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
      queue.addLast(Queued(unit, chain))
      queuedBytes = bytes
      monitor.notifyAll()
      return Offer.QUEUED
    }
    if (queue.size >= capacity || queuedBytes + bytes > byteBudget) {
      dropped += queue.size + 1
      queue.clear()
      queuedBytes = 0
      needKeyframe = true
      return Offer.OVERFLOW
    }
    queue.addLast(Queued(unit, chain))
    queuedBytes += bytes
    monitor.notifyAll()
    return Offer.QUEUED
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
    queue.clear()
    queuedBytes = 0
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
  private class Entry(val epoch: Int)

  private val entries = LinkedHashMap<Long, Entry>()
  private var floorPts: Long? = null
  private var epoch = 0
  private var lossChain: Int? = null

  var droppedUnacked = 0
    private set

  /** [chain] is the feed's loss chain at the moment of the loss. */
  @Synchronized
  fun onLoss(chain: Int) {
    epoch++
    floorPts = null
    lossChain = chain
  }

  /**
   * A unit was actually queued to the codec: correlate its pts now. Only a
   * keyframe from the chain the last loss recorded may establish the floor.
   */
  @Synchronized
  fun onInputAdmitted(presentationUs: Long, keyframe: Boolean, chain: Int) {
    if (keyframe && floorPts == null && (lossChain == null || chain == lossChain)) {
      floorPts = presentationUs
    }
    entries[presentationUs] = Entry(epoch)
    while (entries.size > capacity) {
      entries.remove(entries.keys.first())
      droppedUnacked++
    }
  }

  /** True when this rendered pts proves progress on the post-loss chain. */
  @Synchronized
  fun onRendered(presentationUs: Long): Boolean {
    val entry = entries.remove(presentationUs) ?: return false
    if (entry.epoch != epoch) return false
    val floor = floorPts ?: return false
    return presentationUs >= floor
  }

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

/**
 * Codec release failures keyed by Surface attachment, kept until that
 * attachment's final detach fence. A failed release means the codec may still
 * reference the Surface, so a later detach must not report success. Every
 * failed borrower's actual codec and Surface is kept alive (a token alone
 * would let them be collected while the native codec still holds the
 * Surface), and the record is session-owned: a discarded view cannot drop it.
 *
 * Bounded: at the cap the oldest attachment is dropped and [saturated] stays
 * set, so every later fence reports failure instead of inventing a success.
 * An attachment fence reads only its own record; a decoder-wide shutdown
 * reads all of them.
 */
internal class ReleaseLedger(private val capacity: Int = 16) {
  class Borrower(val codec: Any?, val surface: Any?)

  private val failures = LinkedHashMap<Any, MutableList<Borrower>>()
  private var saturated = false

  @Synchronized
  fun record(token: Any, codec: Any?, surface: Any?) {
    val borrowers = failures.getOrPut(token) { mutableListOf() }
    borrowers += Borrower(codec, surface)
    if (borrowers.size > MAX_BORROWERS) {
      borrowers.removeAt(0)
      saturated = true
    }
    while (failures.size > capacity) {
      failures.remove(failures.keys.first())
      // A dropped record can never produce a true fence again.
      saturated = true
    }
  }

  /** True when [token] still has an unresolved release failure. */
  @Synchronized
  fun failed(token: Any): Boolean = saturated || failures.containsKey(token)

  /**
   * Whether a new borrower may be admitted. False once any record was dropped
   * or the ledger is full: admitting more would make a later fence unable to
   * prove that everything released.
   */
  @Synchronized
  fun admits(): Boolean =
    !saturated && failures.size < capacity && failures.values.all { it.size < MAX_BORROWERS }

  /** True while any attachment still has an unresolved release failure. */
  @Synchronized
  fun any(): Boolean = saturated || failures.isNotEmpty()

  /** Removes [token] and reports whether an unresolved release failure had it. */
  @Synchronized
  fun consume(token: Any): Boolean = failures.remove(token) != null || saturated

  /**
   * One final fence. True only when this release was clean and no borrower of
   * this attachment is unresolved; [decoderWide] also requires every other
   * attachment to be clean. A false result keeps every unresolved borrower, so
   * the next fence cannot report a success over it.
   */
  @Synchronized
  fun settle(
    token: Any,
    codec: Any?,
    surface: Any?,
    clean: Boolean,
    decoderWide: Boolean,
  ): Boolean {
    val prior = failures[token]
    val elsewhere = decoderWide && (saturated || failures.keys.any { it !== token })
    // After a saturated ledger no fence can prove the whole chain clean.
    val released = clean && prior == null && !elsewhere && !saturated
    if (!clean) {
      if (prior != null) {
        prior += Borrower(codec, surface)
        if (prior.size > MAX_BORROWERS) {
          prior.removeAt(0)
          saturated = true
        }
      } else {
        record(token, codec, surface)
      }
    }
    return released
  }

  /** Test/diagnostic: what is being kept alive for [token]. */
  @Synchronized
  fun retained(token: Any): List<Borrower>? = failures[token]?.toList()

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
