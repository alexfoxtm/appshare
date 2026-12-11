package expo.modules.appsharemirror

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import expo.modules.kotlin.exception.CodedException
import org.json.JSONObject

/**
 * The module's session: one connection at a time (§4). Owns the connection
 * and share state machines, the transport and decoder seams, and the kind 9
 * sender. The view owns the zoom state and reports pane changes here; this
 * is the only place a kind 9 goes out, and only on a pane, frame-rate or
 * pointer-flag change — never from a zoom, pinch or pan (§6).
 */
class MirrorSession(decoder: MirrorFrameDecoder = UnavailableFrameDecoder()) {
  sealed interface Connection {
    data object Idle : Connection
    data class Connecting(val macId: String) : Connection
    data class Connected(val macId: String, val macName: String, val route: String) : Connection
    data class Reconnecting(val macId: String, val attempt: Int) : Connection
    data class Closed(
      val macId: String,
      val reason: String,
      val message: String?,
      val willRetry: Boolean,
    ) : Connection
  }

  sealed interface Share {
    data object None : Share
    data class Starting(val target: String) : Share
    data class SharingScreen(val picture: MirrorGeometry.Size) : Share
    data class SharingWindow(val app: String, val title: String, val picture: MirrorGeometry.Size) : Share
    data object Switching : Share
    data class Ended(val reason: String) : Share
  }

  enum class ShareTarget { SCREEN, WINDOW }

  data class Sources(
    val screenOffered: Boolean = false,
    val displayId: String? = null,
    val displays: List<MirrorMirrorGrant.Display> = emptyList(),
    val canControl: Boolean = false,
    val inputPaused: Boolean = false,
    val windowOffered: Boolean = false,
  )

  var connection: Connection = Connection.Idle
    private set(value) {
      if (value != field) {
        field = value
        onConnection?.invoke(value)
      }
    }
  var share: Share = Share.None
    private set(value) {
      if (value != field) {
        field = value
        onShare?.invoke(value)
      }
    }
  var sources: Sources = Sources()
    set(value) {
      field = value
      onSources?.invoke(value)
    }

  var onConnection: ((Connection) -> Unit)? = null
  var onShare: ((Share) -> Unit)? = null
  var onSources: ((Sources) -> Unit)? = null

  /** First frame of the current share, with the share's target (§4.4). */
  var onFirstFrame: ((Int, MirrorGeometry.Size, ShareTarget) -> Unit)? = null

  /** A later frame of the same share changed size (§5.5, no readiness). */
  var onPictureSizeChanged: ((Int, MirrorGeometry.Size) -> Unit)? = null
  var onShareEnded: (() -> Unit)? = null

  /**
   * Captures a held pointer's release, if any, as a wire payload. The view
   * sets this in `attach` (and clears it in `detach`); `connect` captures
   * it together with the epoch bump, before any suspension, so an
   * overlapping replacement cannot miss it.
   */
  var onCapturePointerRelease: (() -> ByteArray?)? = null

  /**
   * One connect entry: the reserved epoch, the displaced waiter, whether a
   * share was live, and this connect's turn on the ordered stream — all
   * taken in the same critical section, before any suspension. The release
   * moves into the turn's closure.
   */
  private data class CloseEntry(
    val owned: Int,
    val macId: String?,
    val pending: CompletableDeferred<Unit>?,
    val regrant: PendingRegrant?,
  )

  private data class ConnectEntry(
    val epoch: Int,
    val displaced: CompletableDeferred<Unit>?,
    val hadShare: Boolean,
    val turn: Deferred<Result<Map<String, String>>>,
    val regrant: PendingRegrant?,
  )

  /**
   * The tail of the ordered connect stream: the most recently reserved
   * connect turn. Each `connect` does all of its transport work as one
   * turn, and a turn starts only after the turn before it has completely
   * finished, so at most one `open` is ever in flight. Waiting for the
   * previous turn already includes waiting for its release write.
   */
  private var transportTurn: Job? = null

  /**
   * The first frame of the live share, kept so a view that mounts onto a
   * running share gets both events with no new frame needed (§4.4).
   */
  var lastFrame: Triple<Int, MirrorGeometry.Size, ShareTarget>? = null
    private set
  private var frameId = 0

  var transport: MirrorTransport? = null
  val decoder: MirrorFrameDecoder = decoder

  private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
  private var connectEpoch = 0

  /** The epoch whose `connect` published `connected`. Zero before the first one. */
  private var connectedEpoch = 0
  private var shareGeneration = 0

  /**
   * Serializes waiter completion and invalidation (§4.3). Every take,
   * install and clear of the pending share holds this mutex, so a frame, a
   * stop and a replacement cannot interleave.
   */
  private val shareMutex = Mutex()

  /** The share request waiting on its first drawn frame (§4.3). */
  private var pendingShare: CompletableDeferred<Unit>? = null
  private var pendingShareGeneration = 0

  /**
   * The tail of the ordered share write stream: the most recently reserved
   * start or stop write. A turn starts only after the turn before it has
   * completely finished, so a stop that follows a suspended start waits for
   * the start write instead of overtaking it on the wire. Local retirement
   * and waiter cancellation stay immediate and never wait on a write.
   */
  private var wireTurn: Job? = null
  private var pane = MirrorGeometry.Size.ZERO
  private var localCursor = true
  private var fps = 60

  /**
   * The last kind 2 this connection sent, cleared with the epoch that
   * owned it. The share requests read its viewer-mode generation, display
   * offer and input grant.
   */
  private var windowList: MirrorWindowList? = null

  /**
   * The one-shot viewer-mode generation a request already used. The host
   * rotates the generation after every begin or reject; a repeated request
   * with the old one is refused here before it reaches the Mac.
   */
  private var reservedGeneration: String? = null

  /**
   * The viewer-mode generation and share generation of the pending
   * first-frame request, so a rejection or timeout settles it and never a
   * replacement.
   */
  private var pendingRequestGeneration: String? = null
  private var pendingRequestShareGeneration: Int? = null
  private var pendingTimeout: Job? = null

  /** The mode and owner of the share admitted, carried through stop, rejection and timeout. */
  private var admittedMode: MirrorEligibility.Share? = null
  private var admittedEpoch: Int? = null
  private var admittedDisplay: String? = null
  private var admittedControl: Boolean? = null

  /**
   * A Control change waiting for the host's matching list. It keeps the
   * running picture: only the waiter is settled, never the share.
   */
  private data class PendingRegrant(
    val deferred: CompletableDeferred<Unit>,
    val requestGeneration: String,
    val display: String,
    val control: Boolean,
    val shareGeneration: Int,
    var timeout: Job? = null,
  )
  private var pendingRegrant: PendingRegrant? = null

  // MARK: - Connection (§4.2)

  private fun requireTransport(): MirrorTransport {
    // A missing transport is a failure: nothing may report a Mac connected
    // without the transport confirming it.
    return transport ?: throw MirrorModuleError("notConnected", "The share service is not ready.")
  }

  suspend fun connect(macId: String, macName: String): Map<String, String> {
    val transport = requireTransport()
    // Reserve the epoch and retire the share together, before any
    // suspension, capturing the view's held release at that point and
    // reserving this connect's turn on the ordered stream. An overlapping
    // second connect then sees the consumed press and the newer epoch and
    // queues behind this turn instead of opening immediately.
    val entry = shareMutex.withLock {
      connectEpoch += 1
      // The cached list and its one-shot generation belonged to the epoch
      // that just ended. A new Mac must never inherit the previous offer.
      windowList = null
      reservedGeneration = null
      // A second connect retires the current share in the same critical
      // section as the epoch bump: admission closes and the share is gone
      // together, before any I/O.
      val hadShare = share != Share.None || pendingShare != null
      val displaced = retireShareLocked()
      val regrant = takeRegrantLocked()
      val release = onCapturePointerRelease?.invoke()
      connection = Connection.Connecting(macId)
      val epoch = connectEpoch
      val turn = enqueueTransportTurn { runConnectTurn(epoch, macId, macName, release, transport) }
      ConnectEntry(epoch, displaced, hadShare, turn, regrant)
    }
    // The old Mac's sources are gone with its epoch; publish the empty set
    // before this connect can suspend.
    sources = Sources()
    entry.regrant?.deferred?.completeExceptionally(
      MirrorModuleError("superseded", "A newer connect took its place."),
    )
    entry.displaced?.completeExceptionally(MirrorModuleError("cancelled", "Cancelled."))
    // The retire cleared the share; now clear the mounted view. The press is
    // already consumed above, so this sends no second release.
    if (entry.hadShare) {
      onShareEnded?.invoke()
    }
    // The one await in `connect`: its own turn's outcome. Nothing else.
    // A cancelled caller continues waiting for the session-owned turn's
    // outcome; the turn lives in the session so the stream never stalls.
    return withContext(NonCancellable) { entry.turn.await() }.getOrThrow()
  }

  /**
   * Reserve the next position on the ordered transport stream and run `work`
   * after the previous turn completely finished. Synchronous: call in the
   * entry critical section so positions follow epoch order. The body runs
   * on Dispatchers.Main — not the scope's Main.immediate — so it starts
   * only after the caller reaches its await, and a predecessor's failure is
   * absorbed by join() instead of leaking into this turn.
   */
  private fun enqueueTransportTurn(
    work: suspend () -> Result<Map<String, String>>,
  ): Deferred<Result<Map<String, String>>> {
    val previous = transportTurn
    val turn = scope.async(Dispatchers.Main) {
      previous?.join()
      work()
    }
    transportTurn = turn
    return turn
  }

  /**
   * One connect's transport work on the ordered stream (T0 already waited
   * by the stream wrapper, which also covered the previous turn's release
   * write and cleanup close):
   * T1 send the captured release even if already superseded;
   * T2 recheck ownership, else superseded with no open and no close;
   * T3 open; T4 on throw failOpen and the mapped error, no close;
   * T5 publish; T6 on loss close inside the turn, then superseded.
   * Returns its outcome and never throws it.
   */
  private suspend fun runConnectTurn(
    epoch: Int,
    macId: String,
    macName: String,
    release: ByteArray?,
    transport: MirrorTransport,
  ): Result<Map<String, String>> {
    // T1: the press was on the old Mac and that Mac must get its leftUp,
    // even if this connect already lost the epoch.
    if (release != null) {
      sendRelease(release)
    }
    // T2: recheck ownership under the lock. The next statement after a pass
    // is the open.
    if (!shareMutex.withLock { connectEpoch == epoch }) {
      return Result.failure(MirrorModuleError("superseded", "A newer connect took its place."))
    }
    // Inbound messages belong to this connect's epoch. A handler left by an
    // earlier turn drops what arrives after the epoch moved, so a queued
    // window list cannot land on a later session.
    transport.onMessage = { inbound ->
      scope.launch(Dispatchers.Main) {
        // The owner travels with the message and is read under the mutex
        // that moves the epoch: an old socket delivered through the newest
        // callback still carries the old owner.
        if (shareMutex.withLock { connectEpoch == inbound.owner }) {
          handleMessage(inbound.kind, inbound.payload)
        }
      }
    }
    // T3: open.
    try {
      transport.open(macId, epoch)
    } catch (error: MirrorModuleError) {
      // T4: failOpen as today; the mapped error is the outcome; no close.
      failOpen(epoch, macId)
      return Result.failure(error)
    } catch (error: Exception) {
      failOpen(epoch, macId)
      return Result.failure(MirrorModuleError("timeout", "The Mac did not answer in time.", error))
    }
    // T5: publish; T6: close on loss, then superseded.
    return try {
      Result.success(publishConnected(epoch, macId, macName))
    } catch (error: MirrorModuleError) {
      try {
        transport.close()
      } catch (closeError: CancellationException) {
        throw closeError
      } catch (closeError: Throwable) {
        // A close that fails is still a close.
      }
      Result.failure(error)
    }
  }

  /**
   * The post-open check, kept as a helper: throw `superseded` when the
   * epoch moved, otherwise publish `connected` and open admission together
   * with it.
   */
  private suspend fun publishConnected(
    epoch: Int,
    macId: String,
    macName: String,
  ): Map<String, String> = shareMutex.withLock {
    if (connectEpoch != epoch) {
      throw MirrorModuleError("superseded", "A newer connect took its place.")
    }
    connection = Connection.Connected(macId, macName, "nearby")
    connectedEpoch = epoch
    mapOf("macId" to macId, "macName" to macName)
  }

  /**
   * A failed `open` never leaves the connection at `connecting`: when the
   * epoch still owns the state, publish `closed` with reason `timeout` and
   * no retry. A `connect` or `disconnect` that started during the open owns
   * the state now, and this completion publishes nothing.
   */
  private suspend fun failOpen(epoch: Int, macId: String) {
    shareMutex.withLock {
      if (connectEpoch == epoch) {
        connection = Connection.Closed(macId, "timeout", null, false)
      }
    }
  }

  // MARK: - Inbound (§7.1)

  /**
   * One message the transport read. Only the window list acts so far;
   * pictures and goodbye land with the decoder and the transport.
   */
  private suspend fun handleMessage(kind: MirrorWireKind, payload: ByteArray) {
    when (kind) {
      MirrorWireKind.WINDOW_LIST -> {
        val list = parseMirrorWindowList(payload)
        // A list that cannot be read is a withdrawal, not a reason to keep
        // the previous offer: nothing may fall back to legacy from it.
        if (list == null) withdrawWindowList() else applyWindowList(list)
      }
      else -> Unit
    }
  }

  /**
   * Publishes what kind 2 lets Mirror do now and applies the host's decision
   * rule to the request actually outstanding: a withdrawal ends it; an
   * outcome is read only from a different generation (a sticky note is not an
   * outcome); a matching active Mirror is acceptance; a note otherwise is a
   * rejection.
   */
  private suspend fun applyWindowList(list: MirrorWindowList) {
    val eligibility = mirrorEligibility(list)
    val result = shareMutex.withLock {
      windowList = list
      val reserved = reservedGeneration
      if (reserved != null && list.viewerModes?.generation != reserved) {
        reservedGeneration = null
      }
      val modes = list.viewerModes
      val withdrawn = list.locked == true || list.offConsole == true || modes?.offersMirror == false
      var pending: CompletableDeferred<Unit>? = null
      var regrant: PendingRegrant? = null
      var regrantError: MirrorModuleError? = null
      if (withdrawn) {
        pending = retireShareLocked()
        regrant = takeRegrantLocked()
        if (regrant != null) {
          regrantError = MirrorModuleError("notOffered", "This Mac is not offering that.")
        }
      } else if (modes != null) {
        val request = pendingRequestGeneration
        val display = admittedDisplay
        val control = admittedControl
        if (request != null && modes.generation != request) {
          val matchesDisplay = display == null || modes.mirror?.display == display
          val matchesControl = control == null ||
            ((modes.mirror?.controlScope != null) == control)
          val accepted = modes.active == "mirror" && matchesDisplay && matchesControl
          if (accepted) {
            // The host took the request; the picture still owns readiness.
            pendingRequestGeneration = null
            pendingRequestShareGeneration = null
          } else if (modes.note != null) {
            pending = retireShareLocked()
          }
        }
        val current = pendingRegrant
        if (current != null && modes.generation != current.requestGeneration) {
          val matchesDisplay = modes.mirror?.display == current.display
          val matchesControl = (modes.mirror?.controlScope != null) == current.control
          if (modes.active == "mirror" && matchesDisplay && matchesControl && modes.note == null) {
            regrant = takeRegrantLocked()
          } else if (modes.note != null) {
            regrant = takeRegrantLocked()
            regrantError = MirrorModuleError("notOffered", "This Mac is not offering that.")
          } else if (modes.active != "mirror") {
            regrant = takeRegrantLocked()
            regrantError = MirrorModuleError("notOffered", "This Mac is not offering that.")
            pending = retireShareLocked()
          }
        }
      }
      Triple(pending, regrant, regrantError)
    }
    val pending = result.first
    if (pending != null) {
      pending.completeExceptionally(
        MirrorModuleError("notOffered", "This Mac is not offering that."),
      )
      onShareEnded?.invoke()
    }
    val regrant = result.second
    if (regrant != null) {
      val error = result.third
      if (error == null) regrant.deferred.complete(Unit) else regrant.deferred.completeExceptionally(error)
    }
    publishSources(eligibility)
  }

  /** A kind 2 this module cannot read: drop the offer, settle as withdrawn. */
  private suspend fun withdrawWindowList() {
    val (pending, regrant) = shareMutex.withLock {
      windowList = null
      reservedGeneration = null
      Pair(retireShareLocked(), takeRegrantLocked())
    }
    if (pending != null) {
      pending.completeExceptionally(MirrorModuleError("notOffered", "This Mac is not offering that."))
      onShareEnded?.invoke()
    }
    regrant?.deferred?.completeExceptionally(
      MirrorModuleError("notOffered", "This Mac is not offering that."),
    )
    publishSources(MirrorEligibility())
  }

  /** The one place sources are written, from the same eligibility the writes read. */
  private fun publishSources(eligibility: MirrorEligibility) {
    sources = Sources(
      screenOffered = eligibility.share != MirrorEligibility.Share.NONE,
      displayId = eligibility.displayId,
      displays = eligibility.displays,
      canControl = eligibility.canControl,
      inputPaused = eligibility.inputPaused,
      windowOffered = eligibility.windowOffered,
    )
  }

  suspend fun disconnect(expectedEpoch: Int? = null) {
    closeConnection(expectedEpoch, "userDisconnected", null)
  }

  /**
   * Ends exactly the connection that owns [expectedEpoch] (or the current
   * one), once: bump the epoch so no queued command from it can send, retire
   * the share and any regrant, close the transport, and publish `closed` with
   * [reason] if this close still owns the state.
   */
  private suspend fun closeConnection(expectedEpoch: Int?, reason: String, message: String?) {
    val entry = shareMutex.withLock {
      if (expectedEpoch != null && connectEpoch != expectedEpoch) return@withLock null
      connectEpoch += 1
      windowList = null
      reservedGeneration = null
      val owned = connectEpoch
      val macId = when (val current = connection) {
        is Connection.Connected -> current.macId
        is Connection.Connecting -> current.macId
        is Connection.Reconnecting -> current.macId
        else -> null
      }
      CloseEntry(owned, macId, retireShareLocked(), takeRegrantLocked())
    } ?: return
    // The epoch moved: the old Mac's list and sources are no longer this
    // session's. Published before the close can suspend.
    sources = Sources()
    entry.pending?.completeExceptionally(MirrorModuleError("cancelled", "Cancelled."))
    entry.regrant?.deferred?.completeExceptionally(MirrorModuleError("cancelled", "Cancelled."))
    onShareEnded?.invoke()
    try {
      transport?.close()
    } catch (error: CancellationException) {
      throw error
    } catch (error: Throwable) {
      // A close that fails is still a close.
    }
    shareMutex.withLock {
      val mac = entry.macId
      if (connectEpoch == entry.owned && mac != null) {
        connection = Connection.Closed(mac, reason, message, false)
      }
    }
  }

  // MARK: - Sharing (§4.3)

  /**
   * Reserve the next position on the ordered share write stream and run
   * `work` after the previous turn completely finished. Synchronous: call
   * in the admission critical section or right after invalidation so
   * positions follow call order. The body runs on Dispatchers.Main — never
   * inline — so it starts only after the caller reaches its await, and a
   * predecessor's failure is absorbed by join() instead of leaking into
   * this turn.
   */
  private fun enqueueWireWrite(work: suspend () -> Unit): Job {
    val previous = wireTurn
    val turn = scope.launch(Dispatchers.Main) {
      previous?.join()
      work()
    }
    wireTurn = turn
    return turn
  }

  private suspend fun beginShare(
    target: String,
    epoch: Int? = null,
    mode: MirrorEligibility.Share? = null,
    requestGeneration: String? = null,
    requestDisplay: String? = null,
    requestControl: Boolean? = null,
    send: suspend (MirrorTransport) -> Unit,
  ) {
    val transport = requireTransport()
    // The waiter is registered before the send, in the same critical
    // section that opens the generation: a frame that arrives inside the
    // send still finds its waiter. Admission is fenced to the epoch that
    // published the list, and the start write rechecks that owner before
    // it transmits.
    val deferred = CompletableDeferred<Unit>()
    shareMutex.withLock {
      if (connectedEpoch == 0 || connectedEpoch != connectEpoch ||
        (epoch != null && connectedEpoch != epoch)
      ) {
        throw MirrorModuleError("notConnected", "Not connected to this Mac.")
      }
      if (requestGeneration != null) {
        if (reservedGeneration == requestGeneration) {
          throw MirrorModuleError("notOffered", "This Mac is not offering that.")
        }
        reservedGeneration = requestGeneration
      }
      shareGeneration += 1
      val generation = shareGeneration
      pendingShare?.completeExceptionally(
        MirrorModuleError("superseded", "A newer share took its place."),
      )
      pendingShare = deferred
      pendingShareGeneration = generation
      admittedMode = mode
      admittedEpoch = epoch ?: connectedEpoch
      admittedDisplay = requestDisplay
      admittedControl = requestControl
      pendingRequestGeneration = requestGeneration
      pendingRequestShareGeneration = if (requestGeneration == null) null else generation
      lastFrame = null
      share = Share.Starting(target)
      decoder.onFirstFrame = { size -> scope.launch(Dispatchers.Main) { didDrawFirstFrame(size, generation) } }
      decoder.onPictureSizeChanged = { size -> scope.launch(Dispatchers.Main) { didChangePictureSize(size, generation) } }
      pendingTimeout?.cancel()
      if (mode != null) {
        // Every bounded share, legacy or negotiated, gets a deadline. A
        // legacy one is cancelled with kind 6 none; a negotiated one closes
        // its owning connection, because the Mac keeps capturing otherwise.
        pendingTimeout = scope.launch {
          delay(10_000)
          expireShare(generation)
        }
      }
      val write: suspend () -> Unit = {
        try {
          send(transport)
        } catch (error: CancellationException) {
          throw error
        } catch (error: Throwable) {
          // Enqueued on Main behind any first-frame callback already queued.
          scope.launch(Dispatchers.Main) {
            failShare(generation, MirrorModuleError("timeout", "The Mac did not answer in time.", error))
          }
        }
      }
      if (epoch != null) {
        enqueueOwnedWrite(epoch = epoch, expected = generation, work = write)
      } else {
        enqueueWireWrite(write)
      }
    }
    onShareEnded?.invoke()
    deferred.await()
  }

  /** The current kind 2 with the epoch that owns it, read under the mutex. */
  private suspend fun currentOffer(): Pair<Int, MirrorWindowList>? = shareMutex.withLock {
    if (connectedEpoch == 0 || connectedEpoch != connectEpoch) {
      null
    } else {
      windowList?.let { connectedEpoch to it }
    }
  }

  /** Marks a one-shot generation used, under the mutex and only for its epoch. */
  private fun reserveLocked(requestGeneration: String, epoch: Int): Boolean {
    if (connectEpoch != epoch || connectedEpoch != epoch ||
      reservedGeneration == requestGeneration
    ) {
      return false
    }
    reservedGeneration = requestGeneration
    return true
  }

  /** The running local share's generation, if there is a picture to preserve. */
  private fun runningShareGenerationLocked(): Int? = when (share) {
    is Share.SharingScreen, is Share.SharingWindow -> shareGeneration
    else -> null
  }

  private suspend fun runningShareGeneration(): Int? = shareMutex.withLock {
    runningShareGenerationLocked()
  }

  suspend fun shareScreen(displayId: String?, control: Boolean? = null) {
    // One eligibility rule for publication and writes: kind 216 for a
    // viewer-mode list, kind 6 Desktop only for a genuine legacy one (§7.1).
    val offer = currentOffer()
      ?: throw MirrorModuleError("notOffered", "This Mac is not offering that.")
    val (epoch, list) = offer
    when (mirrorEligibility(list).share) {
      MirrorEligibility.Share.NONE ->
        throw MirrorModuleError("notOffered", "This Mac is not offering that.")
      MirrorEligibility.Share.LEGACY_DESKTOP -> {
        if (displayId != null || control == true) {
          throw MirrorModuleError("notOffered", "This Mac is not offering that.")
        }
        val payload = MirrorStreamSource.Desktop.payload()
        beginShare("screen", epoch = epoch, mode = MirrorEligibility.Share.LEGACY_DESKTOP) { transport ->
          transport.send(MirrorWireKind.SELECT_SOURCE, payload)
        }
      }
      MirrorEligibility.Share.VIEWER_MODE -> {
        val modes = list.viewerModes
        val mirror = modes?.mirror
        // A Control change on the running Mirror capture is the host's
        // regrant: same picture generation, no restart, only keyframe
        // recovery. It needs a matching running local share and reports
        // success only after the host's matching list.
        if (control != null && modes?.active == "mirror" && mirror != null && mirror.valid &&
          (displayId == null || displayId == mirror.display) &&
          runningShareGeneration() != null
        ) {
          val request = mirrorViewerModeRequest(list, mirror.display, control)
            ?: throw MirrorModuleError("notOffered", "This Mac is not offering that.")
          regrant(request, mirror.display, control, epoch)
          return
        }
        val request = mirrorViewerModeRequest(list, displayId, control)
          ?: throw MirrorModuleError("notOffered", "This Mac is not offering that.")
        val payload = request.payload()
        beginShare(
          "screen", epoch = epoch, mode = MirrorEligibility.Share.VIEWER_MODE,
          requestGeneration = request.generation, requestDisplay = request.display,
          requestControl = request.control,
        ) { transport ->
          transport.send(MirrorWireKind.VIEWER_MODE_REQUEST, payload)
        }
      }
    }
  }

  /**
   * Sends one Control change to the running capture and completes only after
   * the host's matching list. The picture generation, readiness and frame
   * cache are untouched.
   */
  private suspend fun regrant(
    request: MirrorViewerModeRequest,
    display: String,
    control: Boolean,
    epoch: Int,
  ) {
    val transport = transport
      ?: throw MirrorModuleError("notConnected", "The share service is not ready.")
    val deferred = CompletableDeferred<Unit>()
    val running = shareMutex.withLock {
      if (pendingRegrant != null || !reserveLocked(request.generation, epoch)) {
        throw MirrorModuleError("notOffered", "This Mac is not offering that.")
      }
      val running = runningShareGenerationLocked()
        ?: throw MirrorModuleError("notOffered", "This Mac is not offering that.")
      val pending = PendingRegrant(deferred, request.generation, display, control, running)
      pending.timeout = scope.launch {
        delay(10_000)
        expireRegrant()
      }
      pendingRegrant = pending
      running
    }
    enqueueOwnedWrite(epoch = epoch, expected = running) {
      try {
        transport.send(MirrorWireKind.VIEWER_MODE_REQUEST, request.payload())
      } catch (error: CancellationException) {
        throw error
      } catch (_: Throwable) {
        // The waiter is settled by the host list or the timeout.
      }
    }
    deferred.await()
  }

  /** Takes the pending regrant under the mutex; the caller completes it. */
  private fun takeRegrantLocked(): PendingRegrant? {
    val regrant = pendingRegrant ?: return null
    pendingRegrant = null
    regrant.timeout?.cancel()
    return regrant
  }

  private suspend fun expireRegrant() {
    val regrant = shareMutex.withLock { takeRegrantLocked() } ?: return
    regrant.deferred.completeExceptionally(
      MirrorModuleError("timeout", "The Mac did not answer in time."),
    )
  }

  suspend fun shareWindow(offerId: String, choiceId: String) {
    beginShare("window") { transport -> transport.send(MirrorWireKind.WINDOW_PICKER, null) }
  }

  suspend fun shareWindowId(windowId: Int) {
    beginShare("window") { transport -> transport.send(MirrorWireKind.SELECT_SOURCE, null) }
  }

  /**
   * Stops the share this session admitted. The mode and connection come from
   * that admission, never from the latest list: a later list cannot flip a
   * negotiated stop into a legacy one or the reverse.
   */
  suspend fun stopSharing(expectedEpoch: Int? = null) {
    val entry = shareMutex.withLock {
      if (expectedEpoch != null && connectEpoch != expectedEpoch) return@withLock null
      val mode = admittedMode
        ?: if (windowList?.viewerModes != null) MirrorEligibility.Share.VIEWER_MODE
        else MirrorEligibility.Share.LEGACY_DESKTOP
      val hadWork = pendingShare != null || share != Share.None || pendingRegrant != null
      val pending = retireShareLocked()
      val regrant = takeRegrantLocked()
      TeardownEntry(mode, connectEpoch, hadWork, pending, regrant, shareGeneration)
    } ?: return
    if (!entry.hadWork) return
    entry.pending?.completeExceptionally(MirrorModuleError("cancelled", "Cancelled."))
    entry.regrant?.deferred?.completeExceptionally(MirrorModuleError("cancelled", "Cancelled."))
    onShareEnded?.invoke()
    teardown(entry)
  }

  /**
   * The pending share's deadline. It settles only that generation, then tears
   * down exactly what the admitted mode needs: a negotiated Mirror closes its
   * owning connection, a legacy Desktop is cancelled with kind 6 none.
   */
  private suspend fun expireShare(generation: Int) {
    val entry = shareMutex.withLock {
      if (pendingShareGeneration != generation) return@withLock null
      val mode = admittedMode ?: return@withLock null
      val epoch = admittedEpoch ?: connectEpoch
      TeardownEntry(mode, epoch, true, retireShareLocked(), null, shareGeneration)
    } ?: return
    entry.pending?.completeExceptionally(
      MirrorModuleError("timeout", "The Mac did not answer in time."),
    )
    onShareEnded?.invoke()
    teardown(entry)
  }

  private data class TeardownEntry(
    val mode: MirrorEligibility.Share,
    val epoch: Int,
    val hadWork: Boolean,
    val pending: CompletableDeferred<Unit>?,
    val regrant: PendingRegrant?,
    val retiredGeneration: Int,
  )

  private suspend fun teardown(entry: TeardownEntry) {
    when (entry.mode) {
      MirrorEligibility.Share.VIEWER_MODE ->
        // Kind 6 none does not end Mirror: close exactly the owning connection.
        closeConnection(entry.epoch, "userDisconnected", null)
      MirrorEligibility.Share.LEGACY_DESKTOP -> {
        val active = transport ?: return
        val payload = MirrorStreamSource.None.payload()
        enqueueOwnedWrite(entry.epoch, entry.retiredGeneration) {
          try {
            active.send(MirrorWireKind.SELECT_SOURCE, payload)
          } catch (error: CancellationException) {
            throw error
          } catch (_: Throwable) {
            // Resolved already: the share is gone locally.
          }
        }.join()
      }
      MirrorEligibility.Share.NONE -> Unit
    }
  }

  /**
   * A wire position that transmits only while [epoch] owns the connection
   * (and [expected], when given, is still the share generation). The check and
   * the send start in the same step, so a retired owner's command is dropped
   * instead of crossing a replacement.
   */
  private fun enqueueOwnedWrite(epoch: Int, expected: Int? = null, work: suspend () -> Unit): Job =
    enqueueWireWrite {
      val owned = shareMutex.withLock {
        connectEpoch == epoch && (expected == null || shareGeneration == expected)
      }
      if (owned) work()
    }

  /**
   * One retire routine, always called with the mutex held. Returns the
   * pending waiter; the caller fails it after releasing the mutex. It has
   * exactly three callers: stop, the first step of disconnect, and a send
   * failure that wins its waiter.
   */
  private fun retireShareLocked(): CompletableDeferred<Unit>? {
    shareGeneration += 1
    decoder.onFirstFrame = null
    decoder.onPictureSizeChanged = null
    pendingRequestGeneration = null
    pendingRequestShareGeneration = null
    pendingTimeout?.cancel()
    pendingTimeout = null
    admittedMode = null
    admittedEpoch = null
    admittedDisplay = null
    admittedControl = null
    val pending = pendingShare
    pendingShare = null
    lastFrame = null
    // Under the same mutex: a replacement share cannot slip between the
    // invalidation and the stand-down.
    share = Share.None
    return pending
  }

  /**
   * Rejects the waiter only when it is still this generation's, retiring the
   * failed share where it started: the phase goes `starting` → `none`,
   * through the observer. When the waiter is gone or belongs to a newer
   * generation, a replacement keeps its waiter, callbacks and `starting`.
   */
  private suspend fun failShare(generation: Int, error: MirrorModuleError) {
    val pending = shareMutex.withLock {
      if (pendingShareGeneration != generation || pendingShare == null) return@withLock null
      retireShareLocked()
    }
    pending?.completeExceptionally(error)
  }

  private suspend fun didDrawFirstFrame(size: MirrorGeometry.Size, generation: Int) {
    // Only the current generation completes its share; earlier shares were
    // stopped, disconnected or replaced. The waiter is taken under the same
    // mutex that installs and invalidates it.
    val completed = shareMutex.withLock {
      if (generation != shareGeneration) return@withLock null
      val starting = share as? Share.Starting ?: return@withLock null
      val target = if (starting.target == "window") ShareTarget.WINDOW else ShareTarget.SCREEN
      val id = frameId++
      lastFrame = Triple(id, size, target)
      // The share state moves with the picture; emitted once via the setter.
      // Window labels come from the offer decode in a later round.
      share = if (starting.target == "window") {
        Share.SharingWindow("", "", size)
      } else {
        Share.SharingScreen(size)
      }
      val deferred = if (pendingShareGeneration == generation) pendingShare else null
      pendingShare = null
      pendingRequestGeneration = null
      pendingRequestShareGeneration = null
      pendingTimeout?.cancel()
      pendingTimeout = null
      Triple(id, target, deferred)
    } ?: return
    // Queued behind the state change: the view revalidates the id against
    // the live frame, so a queued event from an ended share is discarded.
    scope.launch { onFirstFrame?.invoke(completed.first, size, completed.second) }
    completed.third?.complete(Unit)
  }

  private suspend fun didChangePictureSize(size: MirrorGeometry.Size, generation: Int) {
    // A later frame of the same share changed size: publish the new share
    // size and apply §5.5 through the view, without replaying readiness.
    val updated = shareMutex.withLock {
      if (generation != shareGeneration) return@withLock null
      share = when (val current = share) {
        is Share.SharingScreen -> Share.SharingScreen(size)
        is Share.SharingWindow -> Share.SharingWindow(current.app, current.title, size)
        else -> return@withLock null
      }
      val last = lastFrame ?: return@withLock null
      lastFrame = Triple(last.first, size, last.third)
      last.first
    } ?: return
    scope.launch { onPictureSizeChanged?.invoke(updated, size) }
  }

  // MARK: - Pane changes (§5.5, §6)

  /**
   * The view's bounds changed. Sends kind 9 with the new pane — and nothing
   * else. Zoom commands, pinches and pans never come through here.
   */
  fun paneDidChange(pane: MirrorGeometry.Size, fps: Int, localCursor: Boolean) {
    val changed = pane != this.pane || fps != this.fps || localCursor != this.localCursor
    this.pane = pane
    this.fps = fps
    this.localCursor = localCursor
    if (!changed || connection !is Connection.Connected) return
    val message = mirrorViewportMessage(pane, localCursor, fps) ?: return
    val payload = JSONObject()
      .put("width", message.width)
      .put("height", message.height)
      .put("localCursor", message.localCursor)
      .put("fps", message.fps)
      .toString()
      .toByteArray()
    sendDetached(transport, MirrorWireKind.VIEWPORT, payload)
  }

  /** A touch aimed at the Mac, already mapped back through zoom and pan. */
  fun sendInput(payload: ByteArray?) {
    if (connection !is Connection.Connected) return
    sendDetached(transport, MirrorWireKind.INPUT, payload)
  }

  /**
   * Write one captured pointer release. Called as T1 of a connect turn, on
   * the still-old transport: the turn runs strictly after the previous turn
   * finished, and replacement opens wait behind it. No connection check —
   * the entry bump already moved the state to `connecting`.
   */
  private suspend fun sendRelease(payload: ByteArray) {
    val active = transport ?: return
    try {
      active.send(MirrorWireKind.INPUT, payload)
    } catch (error: CancellationException) {
      throw error
    } catch (error: Throwable) {
      // Dropped: superseded before the replacement opened.
    }
  }

  /**
   * Best-effort send from a detached coroutine: a failed pointer, scroll or
   * pane send during a stop or disconnect must not end the session scope
   * with an uncaught exception. Cancellation is rethrown.
   */
  private fun sendDetached(transport: MirrorTransport?, kind: MirrorWireKind, payload: ByteArray?) {
    val active = transport ?: return
    scope.launch {
      try {
        active.send(kind, payload)
      } catch (error: CancellationException) {
        throw error
      } catch (error: Throwable) {
        // Dropped: the share already ended locally, and no input send may
        // reach the uncaught-exception handler.
      }
    }
  }
}

/** Rejected promises carry one of these (`code` + a line safe to show). */
class MirrorModuleError(code: String, message: String, cause: Throwable? = null) :
  CodedException(code, message, cause)
