package expo.modules.appsharemirror

import android.content.Context
import android.os.Build
import java.net.SocketTimeoutException
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/**
 * One dedicated Terminal channel for one saved local Mac.
 *
 * It borrows the installed Home ticket once, sends its own restricted Hello,
 * waits for an exact `terminalConsent` offer, sends the one-use request and
 * opens exactly one Mac Terminal attachment after the matching grant. Input
 * is admitted only after the attachment's `opened` event and only while this
 * owner and foreground presentation are current. A short suspension holds
 * this attachment; it never reconnects, reattaches or replays user input.
 */
internal class HomeTerminalSession(
  private val context: Context,
  private val macId: String,
  private val revision: String,
  private val owner: String,
  private val current: () -> Boolean,
  private val interactive: () -> Boolean,
  columns: Int,
  rows: Int,
  private val onStatus: (String) -> Unit,
  private val onOutput: (ByteArray) -> Unit,
) {
  private sealed interface Outbound {
    class Input(val bytes: ByteArray, val generation: Long) : Outbound

    /**
     * Already encoded paste text, framed by the renderer. [bracketed] is what
     * the remote program asked for, so a cut paste can close its frame.
     */
    class Paste(val bytes: ByteArray, val generation: Long, val bracketed: Boolean) : Outbound

    /** A renderer-generated VT reply, never user input and never suspended. */
    class Reply(val bytes: ByteArray) : Outbound

    class Resize(val columns: Int, val rows: Int) : Outbound
  }

  private class TerminalFailure : Exception()

  private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
  private val started = AtomicBoolean()
  private val ended = AtomicBoolean()
  private val outbound = Channel<Outbound>(capacity = 32)
  // The channel bounds entries, not bytes; this bounds the aggregate retained
  // input until the writer consumes it. See HomeTerminalInputBudget.
  private val pendingInput = HomeTerminalInputBudget(MAX_PENDING_INPUT_BYTES)
  private val requested = CompletableDeferred<Unit>()
  private val granted = CompletableDeferred<String>()
  private val opened = CompletableDeferred<Unit>()

  @Volatile private var ready = false
  private val inputFence = HomeTerminalInputFence()
  @Volatile private var attachmentOpened = false
  @Volatile private var link: MirrorLink? = null
  @Volatile private var attachment: String? = null
  @Volatile private var approvalDeadline: Long? = null
  // A reply is accepted only after this side committed the write that could
  // cause it: no pending before the 216 commit, no opened before the open one.
  @Volatile private var requestInFlight = false
  @Volatile private var requestTarget: String? = null
  @Volatile private var requestGeneration: String? = null
  @Volatile private var openInFlight = false
  @Volatile private var openCommitted = false
  // Set in the authorization fence at the closest point to the real write.
  // A reply that arrived earlier is never held or credited to a later success.
  @Volatile private var requestWriteStarted = false
  @Volatile private var openWriteStarted = false

  @Volatile private var size = HomeTerminalProtocol.Size(columns.coerceIn(2, 360), rows.coerceIn(2, 120))
  // Latest-wins resize staging: one replaceable pending size plus at most one
  // queued channel notification, never a queue of 32. See HomeTerminalResizeCoalescer.
  private val resizes = HomeTerminalResizeCoalescer()
  private var pending: MirrorHomeOpen? = null
  private var unwatch: (() -> Unit)? = null
  private var pendingGeneration: String? = null
  private var pendingSeen = false
  private var grantedSeen = false
  private var openedSeen = false
  private var seenOffer = false
  private var heldOffer: HomeTerminalProtocol.Offer.Offered? = null
  // A reply that arrives before its write commits waits here, bounded, and is
  // discarded with the owner if that write fails.
  private val heldReplies = ArrayDeque<HomeTerminalProtocol.Offer>()
  private var heldOpened: String? = null
  private var launchID: String? = null
  private var macName: String? = null
  private var lastPhase: String? = null

  fun start() {
    if (!started.compareAndSet(false, true)) return
    // Dispatched, not immediate: the view's whole prop batch (including the
    // onStatus listener) is applied before the first status can be emitted.
    scope.launch(Dispatchers.Main) { run() }
  }

  /**
   * Bytes from the native renderer, already bounded and transient. A
   * [gesture] step (scroll-derived keys or wheel reports) may be dropped under
   * backpressure, because the user can swipe again; a typed key may not be
   * lost silently, so a full queue still ends the session for it.
   */
  fun input(bytes: ByteArray, gesture: Boolean = false) {
    val input = inputFence.snapshot()
    if (bytes.isEmpty() || ended.get() || !ready || !input.active || !interactive()) return
    // The budget is checked before the entry is admitted: a queued IME commit
    // is only chunked after dequeue, so an unbounded one would be retained whole.
    if (!pendingInput.tryReserve(bytes.size)) {
      if (!gesture) finish("failed")
      return
    }
    if (outbound.trySend(Outbound.Input(bytes, input.generation)).isFailure) {
      pendingInput.release(bytes.size)
      if (!gesture && inputFence.allows(input.generation)) finish("failed")
    }
  }

  /** Bytes already queued for the Mac, counted against the paste cap. */
  val pendingInputBytes: Int get() = pendingInput.bytes

  enum class PasteOutcome {
    SENT,

    /** Not now: covered, suspended, ended, replaced or detached. */
    REFUSED,

    /** Over the Mac's safe waiting-input bound: nothing was queued. */
    TOO_LONG,
  }

  /**
   * One encoded paste as ordinary fenced user input. It never takes the fatal
   * queue path: a paste that does not fit the 32 KiB Mac bound is refused
   * whole, never silently truncated. The writer remembers an opened bracketed
   * paste so a suspension can close it.
   */
  fun sendPaste(bytes: ByteArray, bracketed: Boolean): PasteOutcome {
    val input = inputFence.snapshot()
    if (bytes.isEmpty() || ended.get() || !ready || !input.active || !interactive()) {
      return PasteOutcome.REFUSED
    }
    if (!HomeTerminalPaste.admits(bytes.size, pendingInput.bytes)) return PasteOutcome.TOO_LONG
    if (HomeTerminalPaste.frames(bytes).isEmpty()) return PasteOutcome.REFUSED
    if (!pendingInput.tryReserve(bytes.size)) return PasteOutcome.TOO_LONG
    if (outbound.trySend(Outbound.Paste(bytes, input.generation, bracketed)).isFailure) {
      pendingInput.release(bytes.size)
      return PasteOutcome.REFUSED
    }
    return PasteOutcome.SENT
  }

  /** A VT reply: terminal-generated state, kept while user input is suspended. */
  fun reply(bytes: ByteArray) {
    if (bytes.isEmpty() || ended.get() || !ready) return
    if (outbound.trySend(Outbound.Reply(bytes)).isFailure) finish("failed")
  }

  /**
   * Stops user input for a short foreground loss. Queued user input is dropped
   * by the writer, never replayed after resume; nothing typed in the
   * background is ever buffered.
   */
  fun suspendInput() {
    inputFence.setActive(false)
  }

  fun resumeInput(): Boolean {
    if (ended.get() || !ready || !isCurrent() || !interactive()) return false
    inputFence.setActive(true)
    if (!ended.get()) return true
    inputFence.setActive(false)
    return false
  }

  fun inputState(): HomeTerminalInputFence.State = inputFence.snapshot()

  fun currentInteractiveInput(): HomeTerminalInputFence.State? {
    val input = inputFence.snapshot()
    return input.takeIf {
      ready && isCurrent() && interactive() && inputFence.allows(it.generation)
    }
  }

  fun allowsToolbar(generation: Long?): Boolean =
    !ended.get() && interactive() && inputFence.allowsToolbar(generation)

  fun resize(columns: Int, rows: Int) {
    val next = try {
      HomeTerminalProtocol.Size(columns, rows)
    } catch (_: IllegalArgumentException) {
      return
    }
    if (next == size) return
    size = next
    if (ended.get()) return
    if (!ready) {
      resizes.stage(next)
      return
    }
    // One latest size only: a successful enqueue supersedes any older pending
    // one, so a later flush can never append A behind B and leave the host
    // stale. A full queue keeps the newest size for the writer's next drain,
    // and an already-queued resize suppresses further enqueues: bursts occupy
    // at most one channel slot, leaving input and VT replies their headroom.
    resizes.offer(next) { staged ->
      outbound.trySend(Outbound.Resize(staged.columns, staged.rows)).isSuccess
    }
  }

  fun close(phase: String = "ended") = finish(phase)

  private suspend fun run() {
    MirrorSessionStore.awaitHomeSettled()
    val source = MirrorSessionStore.homeSource()
    if (source == null || ended.get()) return finish("unavailable")
    publish("connecting")
    try {
      val dialDeadline = System.nanoTime() + DIAL_NANOS
      val ticket = try {
        source.captureTicket(macId, if (source.requiresRevision) revision else null, dialDeadline, ::isCurrent)
      } catch (failure: MirrorHomeRouteSource.OpenError) {
        return finish(if (failure.reason == MirrorHomeRouteSource.Reason.CANCELLED) "closed" else "unavailable")
      } catch (_: Exception) {
        return finish("unavailable")
      }
      val open = MirrorHomeOpen(
        macId,
        OWNER_SEQUENCE.incrementAndGet(),
        ticket,
        dialDeadline,
        ::isCurrent,
        hello(),
        channel = MirrorLiveChannel.TERMINAL,
      )
      pending = open
      unwatch = ticket.observeRevocation { finish("closed") }
      val owned = open.open({ inbound -> receive(inbound) }) { goodbye ->
        withContext(Dispatchers.Main.immediate) {
          try {
            // The authenticated removal revokes this exact saved owner, as the
            // ordinary Mirror session does. The message is never shown.
            if (goodbye.removed && isCurrent()) ticket.removed()
          } finally {
            finish(if (ready) "ended" else "closed")
          }
        }
      }
      pending = null
      link = owned
      if (ended.get()) {
        closeQuietly(owned)
        return
      }
      publish("waiting")
      heldOffer?.let {
        heldOffer = null
        request(it)
      }
      // The one-use request starts the approval deadline; it is never refreshed.
      if (withTimeoutOrNull(OFFER_NANOS) { requested.await() } == null) return finish("closed")
      val approvalLeft = ((approvalDeadline ?: 0L) - System.nanoTime()) / 1_000_000
      if (approvalLeft <= 0) return finish("closed")
      val token = withTimeoutOrNull(approvalLeft) { granted.await() } ?: return finish("closed")
      attachment = token
      if (ended.get() || link !== owned) return
      publish("opening")
      // One absolute deadline covers request, open and opened; it is never renewed.
      if (handshakeExpired()) return finish("closed")
      openAttachment(owned, token)
      if (!openedSeen) {
        val left = ((approvalDeadline ?: 0L) - System.nanoTime()) / 1_000_000
        if (left <= 0) return finish("closed")
        if (withTimeoutOrNull(left) { opened.await() } == null) return finish("closed")
      }
      // The opened acceptance already published ready before releasing output.
      flushPendingResize()
      writeLoop(owned, token)
    } catch (_: TerminalFailure) {
      // The path that failed a wait published its own terminal phase.
    } catch (failure: CancellationException) {
      throw failure
    } catch (_: Exception) {
      finish("failed")
    }
  }

  @Suppress("DEPRECATION") // This package-info overload is available on every supported API.
  private fun hello(): MirrorNegotiatedHello {
    val info = context.packageManager.getPackageInfo(context.packageName, 0)
    return MirrorNegotiatedHello(
      appVersion = info.versionName ?: "0",
      build = info.longVersionCode.toString(),
      protocolVersion = 1,
      device = Build.MODEL ?: "Android",
      terminal = true,
    )
  }

  private suspend fun receive(inbound: MirrorInbound) {
    // Snapshot on the socket reader. A packet received before the matching
    // write started cannot become a valid reply while waiting for Main.
    val requestStarted = requestWriteStarted
    val openStarted = openWriteStarted
    val source = link
    withContext(Dispatchers.Main.immediate) {
      if (ended.get() || !isCurrent()) return@withContext
      when (inbound.kind) {
        MirrorWireKind.WINDOW_LIST -> receiveWindowList(inbound.payload, requestStarted)
        MirrorWireKind.TERMINAL -> {
          if (!openStarted || source == null || source !== link) return@withContext finish("failed")
          receiveTerminal(inbound.payload, source)
        }
        // Identity and settings are general metadata, never this Terminal
        // link's traffic: the dedicated host returns before sending them.
        else -> finish("failed")
      }
    }
  }

  private fun receiveWindowList(payload: ByteArray, requestStarted: Boolean) {
    val offer = HomeTerminalProtocol.parseOffer(payload)
    if (offer == null) {
      // A waiting catalog is only the inert pre-offer shape, and only before
      // the first real offer. It never grants and is never a fallback.
      if (!seenOffer && !requestInFlight && requestGeneration == null &&
        HomeTerminalProtocol.isHarmlessWaitingList(payload)
      ) {
        return
      }
      return finish("failed")
    }
    if (offer !is HomeTerminalProtocol.Offer.Offered && !requestStarted) return finish("failed")
    seenOffer = true
    if (launchID != null && launchID != offer.launchID) return finish("failed")
    if (macName != null && macName != offer.macName) return finish("failed")
    launchID = offer.launchID
    macName = offer.macName
    when (offer) {
      is HomeTerminalProtocol.Offer.Offered -> {
        // One request only: a repeated identical offer before the first write
        // commits is ignored; a changed one never launches another send or
        // resets the deadline.
        if (requestGeneration != null) return finish("failed")
        if (requestInFlight) {
          if (requestTarget == offer.generation) return
          return finish("failed")
        }
        val held = heldOffer
        if (held != null && held.generation != offer.generation) return finish("failed")
        request(offer)
      }
      is HomeTerminalProtocol.Offer.Pending -> when {
        requestInFlight -> holdReply(offer)
        requestGeneration == null -> finish("failed")
        else -> acceptPending(offer)
      }
      is HomeTerminalProtocol.Offer.Granted -> when {
        requestInFlight -> holdReply(offer)
        requestGeneration == null -> finish("failed")
        else -> acceptGranted(offer)
      }
    }
  }

  private fun acceptPending(offer: HomeTerminalProtocol.Offer.Pending) {
    if (ended.get()) return
    if (!isCurrent()) return finish("closed")
    val requestedGeneration = requestGeneration ?: return finish("failed")
    if (handshakeExpired()) return finish("closed")
    // Exactly one pending for the consumed request; repeats are not state.
    if (offer.request != requestedGeneration || pendingSeen || grantedSeen) return finish("failed")
    pendingGeneration = offer.generation
    pendingSeen = true
  }

  private fun acceptGranted(offer: HomeTerminalProtocol.Offer.Granted) {
    if (ended.get()) return
    if (!isCurrent()) return finish("closed")
    val requestedGeneration = requestGeneration ?: return finish("failed")
    if (handshakeExpired()) return finish("closed")
    if (!pendingSeen || grantedSeen || offer.request != requestedGeneration) return finish("failed")
    if (offer.generation == pendingGeneration || offer.attachment == pendingGeneration) {
      return finish("failed")
    }
    grantedSeen = true
    attachment = offer.attachment
    granted.complete(offer.attachment)
  }

  private fun request(offer: HomeTerminalProtocol.Offer.Offered) {
    val owned = link ?: run {
      heldOffer = offer
      return
    }
    if (requestInFlight || requestGeneration != null || attachment != null) return finish("failed")
    // In flight once, before the launch: no second offer can start another.
    requestInFlight = true
    val generation = offer.generation
    requestTarget = generation
    approvalDeadline = System.nanoTime() + APPROVAL_NANOS
    scope.launch {
      try {
        owned.send(MirrorWireKind.VIEWER_MODE_REQUEST, HomeTerminalProtocol.request(generation)) {
          // A pure fence: the state below is published only after the write,
          // and the reply gate opens only at this closest point to it.
          val allowed = !ended.get() && isCurrent() && link === owned && requestInFlight &&
            requestTarget == generation && requestGeneration == null && attachment == null &&
            (approvalDeadline ?: 0L) - System.nanoTime() > 0
          if (allowed) requestWriteStarted = true
          allowed
        }
        // The writer boundary: the exact request bytes are committed before
        // any pending or granted reply can be accepted.
        if (ended.get()) return@launch
        if (!isCurrent() || link !== owned) return@launch finish("closed")
        requestInFlight = false
        requestGeneration = generation
        requestTarget = null
        requested.complete(Unit)
        drainHeld()
      } catch (_: Exception) {
        requestInFlight = false
        requestWriteStarted = false
        requestTarget = null
        finish("failed")
      }
    }
  }

  private suspend fun receiveTerminal(payload: ByteArray, source: MirrorLink) {
    val token = attachment ?: return finish("failed")
    when (val event = HomeTerminalProtocol.readEvent(payload)) {
      null -> finish("failed")
      is HomeTerminalProtocol.Event.Opened -> when {
        event.id != token || openedSeen -> finish("failed")
        openCommitted -> acceptOpened(event.id)
        openInFlight && openWriteStarted -> holdOpened(event.id)
        else -> finish("failed")
      }
      is HomeTerminalProtocol.Event.Output -> when {
        event.id != token -> finish("failed")
        // The one reader stays suspended behind a held opened: output that
        // follows it never overtakes the ready state it is waiting for.
        heldOpened != null -> {
          try {
            opened.await()
          } catch (failure: CancellationException) {
            throw failure
          } catch (_: Exception) {
            return finish("failed")
          }
          if (!isCurrent() || source !== link || token != attachment) return finish("closed")
          if (ready && attachmentOpened && openCommitted) onOutput(event.bytes) else finish("failed")
        }
        // No output is released before opened, the open commit and ready:
        // the renderer's replies must be live first.
        !attachmentOpened || !openCommitted || !ready -> finish("failed")
        else -> onOutput(event.bytes)
      }
      is HomeTerminalProtocol.Event.Ended -> {
        if (event.id != token) return finish("failed")
        finish(HomeTerminalProtocol.endPhase(event.reason))
      }
    }
  }

  private fun acceptOpened(token: String) {
    if (ended.get()) return
    if (token != attachment || !openCommitted || openedSeen) return finish("failed")
    if (handshakeExpired()) return finish("closed")
    openedSeen = true
    attachmentOpened = true
    // Replies are enabled before the first output byte is released.
    ready = true
    publish("ready")
    opened.complete(Unit)
  }

  private fun holdReply(reply: HomeTerminalProtocol.Offer) {
    // A reply read before this side reached the request write is not evidence
    // for it: a later successful write must never credit it.
    if (!requestWriteStarted) return finish("failed")
    if (heldReplies.size >= MAX_HELD_REPLIES) return finish("failed")
    heldReplies.addLast(reply)
  }

  private fun holdOpened(token: String) {
    if (heldOpened != null) return finish("failed")
    heldOpened = token
  }

  /** Replays replies held before their write committed, in wire order. */
  private fun drainHeld() {
    if (ended.get()) return
    if (!isCurrent()) return finish("closed")
    while (!ended.get() && heldReplies.isNotEmpty()) {
      if (!isCurrent()) return finish("closed")
      val reply = heldReplies.removeFirst()
      when (reply) {
        is HomeTerminalProtocol.Offer.Pending -> acceptPending(reply)
        is HomeTerminalProtocol.Offer.Granted -> acceptGranted(reply)
        is HomeTerminalProtocol.Offer.Offered -> finish("failed")
      }
    }
    if (ended.get()) return
    val token = heldOpened ?: return
    if (!isCurrent()) return finish("closed")
    heldOpened = null
    acceptOpened(token)
  }

  private fun handshakeExpired(): Boolean = (approvalDeadline ?: 0L) - System.nanoTime() <= 0

  private suspend fun writeLoop(owned: MirrorLink, token: String) {
    for (item in outbound) {
      try {
        if (ended.get() || link !== owned) return
        when (item) {
          is Outbound.Input ->
            inputFence.sendChunks(item.bytes, item.generation, HomeTerminalProtocol.MAX_DATA_BYTES) { bytes, current ->
              writeFenced(owned, token, HomeTerminalProtocol.input(token, bytes), current)
            }
          is Outbound.Paste -> writePaste(owned, token, item)
          // A renderer reply aggregates a whole feed, so one frame could exceed
          // the protocol limit and its encoder would throw, ending the session.
          // Write consecutive protocol-sized frames instead; each keeps its own
          // authorization check in writeFenced.
          is Outbound.Reply -> for (frame in HomeTerminalProtocol.inputChunks(token, item.bytes)) {
            if (ended.get() || link !== owned) return
            writeFenced(owned, token, frame)
          }
          is Outbound.Resize -> {
            // Latest wins in a single frame: a newer staging folds into this
            // write and frees the queue slot, so the burst after a slow write
            // needs at most one more frame for the final grid. A folded size
            // equal to the committed one is a duplicate and is skipped.
            val target = resizes.consume(HomeTerminalProtocol.Size(item.columns, item.rows))
            if (target != null) {
              if (writeFenced(owned, token, HomeTerminalProtocol.resize(token, target))) {
                resizes.settle(target)
              } else {
                resizes.abandon()
              }
            }
          }
        }
        flushPendingResize()
      } finally {
        // The entry leaves the queue whether or not every chunk was written.
        when (item) {
          is Outbound.Input -> pendingInput.release(item.bytes.size)
          is Outbound.Paste -> pendingInput.release(item.bytes.size)
          else -> Unit
        }
      }
    }
  }

  /**
   * Writes one encoded paste frame by frame, each fenced like a key. A cut
   * paste (suspension, viewer loss, end) never replays. If it was bracketed
   * and at least one frame was written, the closing marker is written as
   * protocol traffic so the remote program leaves paste mode; the marker may
   * travel under the cover because it restores terminal state and carries no
   * text.
   */
  private suspend fun writePaste(owned: MirrorLink, token: String, paste: Outbound.Paste) {
    var written = false
    var cut = false
    for (frame in HomeTerminalPaste.frames(paste.bytes)) {
      if (ended.get() || link !== owned) {
        cut = true
        break
      }
      val current = { inputFence.allows(paste.generation) }
      if (!current()) {
        cut = true
        break
      }
      if (!writeFenced(owned, token, HomeTerminalProtocol.input(token, frame), current)) {
        cut = true
        break
      }
      written = true
    }
    if (cut && written && paste.bracketed && !ended.get() && link === owned) {
      writeFenced(owned, token, HomeTerminalProtocol.input(token, HomeTerminalPaste.BRACKETED_END))
    }
  }

  private fun flushPendingResize() {
    resizes.flush { staged ->
      outbound.trySend(Outbound.Resize(staged.columns, staged.rows)).isSuccess
    }
  }

  /**
   * The commit rechecks ownership. A write whose owner retired is dropped,
   * never retried.
   */
  private suspend fun writeFenced(
    owned: MirrorLink, token: String, payload: ByteArray, inputCurrent: (() -> Boolean)? = null,
  ): Boolean {
    if (ended.get() || link !== owned) return false
    val staleInput = if (inputCurrent != null) AtomicBoolean() else null
    try {
      owned.send(MirrorWireKind.TERMINAL, payload) {
        if (!authorizeData(owned, token)) false
        else if (inputCurrent != null && (!inputCurrent() || !interactive())) {
          staleInput?.set(true)
          false
        } else true
      }
    } catch (failure: MirrorWriteRevoked) {
      // A foreground generation retired during the wait is a dropped user
      // action, not a failed or revoked attachment. Other refusals still end it.
      if (!ended.get() && staleInput?.get() != true) throw failure
      return false
    }
    return true
  }

  private suspend fun openAttachment(owned: MirrorLink, token: String) {
    val deadline = approvalDeadline ?: run {
      finish("closed")
      throw TerminalFailure()
    }
    if (deadline - System.nanoTime() <= 0) {
      finish("closed")
      throw TerminalFailure()
    }
    openInFlight = true
    val openSize = size
    try {
      // The open write itself is bounded by what is left of the one absolute
      // handshake deadline, never by a fresh independent write timeout.
      owned.sendBefore(
        MirrorWireKind.TERMINAL, HomeTerminalProtocol.open(token, openSize), deadline,
      ) {
        authorizeOpen(owned, token)
      }
    } catch (failure: CancellationException) {
      throw failure
    } catch (_: MirrorWriteRevoked) {
      // The deadline or the owner's retirement ended this open before it committed.
      finish("closed")
      throw TerminalFailure()
    } catch (_: SocketTimeoutException) {
      finish("closed")
      throw TerminalFailure()
    } finally {
      openInFlight = false
    }
    if (ended.get()) return
    if (link !== owned || attachment != token) {
      finish("closed")
      return
    }
    // The host has this grid from the open: a later request for it is not a
    // resize, and an unsent intermediate size is superseded.
    resizes.settle(openSize)
    // The writer boundary: opened may be accepted only after this exact open.
    openCommitted = true
    drainHeld()
  }

  private suspend fun closeQuietly(owned: MirrorLink) {
    try {
      owned.close()
    } catch (_: Exception) {
      // The ticket or foreground fence already retired this link.
    }
  }

  private fun authorizeOpen(owned: MirrorLink, token: String): Boolean {
    val deadline = approvalDeadline ?: return false
    // Pure fence: openCommitted is published only after the write returns,
    // and the opened reply gate opens only at this closest point to it.
    val allowed = openInFlight && !openCommitted && !ended.get() &&
      deadline - System.nanoTime() > 0 && isCurrent() && link === owned && attachment == token
    if (allowed) openWriteStarted = true
    return allowed
  }

  private fun authorizeData(owned: MirrorLink, token: String): Boolean =
    !ended.get() && ready && isCurrent() && link === owned && attachment == token

  private fun isCurrent(): Boolean = !ended.get() && current()

  private fun publish(phase: String) {
    val rank = PHASES[phase] ?: return
    val previous = lastPhase
    if (previous != null) {
      val previousRank = PHASES[previous] ?: 0
      // A terminal phase is final, and the handshake never moves backwards.
      if (previousRank == TERMINAL_RANK || rank < previousRank) return
    }
    lastPhase = phase
    onStatus(phase)
  }

  /**
   * Retires this owner once. The exact link is closed, and no close frame is
   * attempted through a fence that already rejects it: connection close ends
   * the nonresumable PTY.
   */
  private fun finish(phase: String) {
    if (!ended.compareAndSet(false, true)) return
    ready = false
    inputFence.setActive(false)
    requestInFlight = false
    openInFlight = false
    requestWriteStarted = false
    openWriteStarted = false
    outbound.close()
    pendingInput.retire()
    resizes.clear()
    val owned = link
    link = null
    scope.launch {
      // Main-only handshake state is discarded on the same dispatcher that owns it.
      heldReplies.clear()
      heldOpened = null
      heldOffer = null
      requestTarget = null
      unwatch?.invoke()
      unwatch = null
      pending?.cancel()
      pending = null
      requested.cancel()
      granted.completeExceptionally(TerminalFailure())
      opened.completeExceptionally(TerminalFailure())
      publish(phase)
      try {
        owned?.close()
      } catch (_: Exception) {
        // The link is retired locally even if its close reports an error.
      }
      scope.cancel()
    }
  }

  private companion object {
    const val DIAL_NANOS = 10_000_000_000L
    const val OFFER_NANOS = 15_000L
    const val APPROVAL_NANOS = 65_000_000_000L
    const val MAX_HELD_REPLIES = 4
    // The same aggregate cap on queued input bytes the iOS session enforces.
    const val MAX_PENDING_INPUT_BYTES = 64 * 1024
    val OWNER_SEQUENCE = AtomicInteger()
    const val TERMINAL_RANK = 4
    val PHASES = mapOf(
      "connecting" to 0,
      "waiting" to 1,
      "opening" to 2,
      "ready" to 3,
      "ended" to TERMINAL_RANK,
      "unavailable" to TERMINAL_RANK,
      "closed" to TERMINAL_RANK,
      "failed" to TERMINAL_RANK,
    )
  }
}
