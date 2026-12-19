package expo.modules.appsharemirror

import java.util.UUID
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/** The contract's item states, in the order one item passes through them. */
internal enum class HomeFileState(val wire: String) {
  PREPARING("preparing"), READY("ready"), SENDING("sending"), SENT("sent"),
  FAILED("failed"), UNCONFIRMED("unconfirmed"),
}

internal enum class HomeFileReason(val wire: String) {
  UNREADABLE("unreadable"), CHANGED("changed"), TOO_LARGE("too-large"),
  REFUSED("refused"), NO_ANSWER("no-answer"),
}

internal enum class HomeFileLink(val wire: String) {
  CONNECTING("connecting"), READY("ready"), NOT_ALLOWED("not-allowed"),
  LOCKED("locked"), UNREACHABLE("unreachable"), OUTDATED("outdated"),
  BLOCKED_BY_MIRROR("blocked-by-mirror"), BLOCKED_BY_TERMINAL("blocked-by-terminal"),
  CLOSED("closed"),
}

internal enum class HomeFileStop(val wire: String) {
  CANCELLED("cancelled"), STOPPED_ON_MAC("stopped-on-mac"), LOST("lost"),
  LOCKED("locked"), NOT_ALLOWED("not-allowed"), NO_ROOM("no-room"),
  CANT_SAVE("cant-save"), BUSY("busy"), BACKGROUND("background"),
}

internal data class HomeFileItem(
  val id: String,
  val name: String,
  val bytes: Long?,
  val state: HomeFileState,
  val sentBytes: Long = 0,
  val savedName: String? = null,
  val reason: HomeFileReason? = null,
)

internal data class HomeFilesEvent(
  val owner: Int,
  val link: HomeFileLink,
  val sending: Boolean,
  val stop: HomeFileStop?,
  val folder: String?,
  val items: List<HomeFileItem>,
)

/**
 * One Files link for one saved Mac and one owner token.
 *
 * The Mac decides this link's class from the Hello: it is never a viewer, so
 * nothing but upload frames and transport control is sent. The list and the
 * picks belong to the owner, not to the socket: a lost link or a backgrounded
 * app keeps them, and only a tap sends bytes again. Every item that may have
 * reached the Mac is `unconfirmed` until its receipt, never sent twice by a
 * bulk retry.
 */
internal class HomeFileSession(
  val owner: Int,
  val macId: String,
  val revision: String,
  private val source: MirrorHomeRouteSource,
  private val hello: MirrorNegotiatedHello,
  private val picks: HomeFilePicks,
  private val publish: (HomeFilesEvent) -> Unit,
  /** The window flag: true only while a file is really sending, false at every end. */
  private val keepAwake: (Boolean) -> Unit = {},
  private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
  private val timings: Timings = Timings(),
) {
  internal data class Timings(
    val notAllowedMillis: Long = 2_000,
    val outdatedMillis: Long = 3_000,
    val offerSpacingMillis: Long = 550,
    val ackTimeoutMillis: Long = 30_000,
    val rateLimitDelayMillis: Long = 1_000,
    val progressIntervalMillis: Long = 250,
    val dialTimeoutMillis: Long = 10_000,
  )

  private class ActiveTransfer(val itemId: String, val offerId: String) {
    val events = Channel<HomeFileWire.Inbound>(Channel.UNLIMITED)
    var accepted = false
    var lastSent: Long = 0
  }

  private val lock = Any()
  private var closed = false
  private var link = HomeFileLink.CONNECTING
  private var stop: HomeFileStop? = null
  private var sending = false
  private var folder: String? = null
  private val items = LinkedHashMap<String, HomeFileItem>()
  private var owned: MirrorLink? = null
  private var pending: MirrorHomeOpen? = null
  private var unwatch: (() -> Unit)? = null
  private var linkGeneration = 0L
  private var statusEpoch = 0L
  private var grant: String? = null
  private var filesOnlyAnswered = false
  private var locked = false
  /** The 2 s/3 s hints run from the first unlocked list, not from the socket. */
  private var deadlinesStarted = false
  private var active: ActiveTransfer? = null
  private var sendJob: Job? = null
  private var nextOfferAt = 0L
  private var lastProgressAt = 0L
  private var foreground = true
  /** The generation of the one open attempt in flight, if any. */
  private var opening: Long? = null
  /** The exact reservation this session's open attempt holds, if any. */
  private var gateOwner: String? = null
  /** Each explicit Send is its own batch: a stopped one can never act again. */
  private var batchGeneration = 0L
  /** The window flag is held only while bytes are really going to the Mac. */
  private var awake = false
  /** A Send tapped with no live link goes out on the grant; it never dials twice. */
  private var queuedSend: List<String>? = null

  fun start() {
    openLink()
  }

  /**
   * Adds an already opened pick and returns the new row's id; null when the
   * list is full or the name is unusable.
   */
  fun add(source: HomeFileSource): String? {
    val entry = picks.add(source) ?: return null
    return synchronized(lock) {
      if (closed) {
        picks.remove(entry.id)
        null
      } else {
        items[entry.id] = HomeFileItem(entry.id, entry.name, entry.declaredSize, HomeFileState.READY)
        publishLocked()
        entry.id
      }
    }
  }

  fun remove(id: String) {
    picks.remove(id)
    synchronized(lock) {
      if (items.remove(id) != null) publishLocked()
    }
  }

  /** The one explicit tap. Only ids the model names; an unconfirmed item comes only from Send Again. */
  fun send(ids: List<String>) {
    val dial = synchronized(lock) {
      if (closed || sending) return
      if (link != HomeFileLink.READY) {
        if (link == HomeFileLink.LOCKED) return
        // Send Remaining with no live link: this tap dials once, and the
        // picks go out on the grant. A failed dial waits for the next tap.
        queuedSend = ids.distinct()
        return@synchronized opening == null && owned == null && pending == null && foreground
      }
      beginBatchLocked(ids)
      false
    }
    if (dial) openLink()
  }

  /** Starts the one batch of this Send; shared by the tap and its queued grant. */
  private fun beginBatchLocked(ids: List<String>) {
    val allowed = ids.distinct().filter { id ->
      when (val item = items[id]) {
        null -> false
        else -> when (item.state) {
          HomeFileState.READY, HomeFileState.UNCONFIRMED -> true
          HomeFileState.FAILED ->
            item.reason == HomeFileReason.REFUSED || item.reason == HomeFileReason.NO_ANSWER
          else -> false
        }
      }
    }
    if (allowed.isEmpty()) {
      queuedSend = null
      return
    }
    queuedSend = null
    sending = true
    stop = null
    // The screen is held from the batch, not from its first offer: a long
    // copy or hash is exactly when the screen would sleep and stop it.
    setAwakeLocked(true)
    batchGeneration += 1
    val batch = batchGeneration
    publishLocked()
    sendJob = scope.launch { runBatch(allowed, batch) }
  }

  /** Stop the batch; finished items keep their receipts. */
  fun stop() {
    synchronized(lock) {
      // A queued Send is part of what the person stops, even when nothing is sending yet.
      queuedSend = null
      if (!sending) return
      stop = HomeFileStop.CANCELLED
      endBatchLocked(HomeFileStop.CANCELLED)
    }
  }

  /** The app went to the background: stop bytes, keep the list, reconnect for status later. */
  fun background() {
    foreground = false
    synchronized(lock) {
      if (sending) {
        stop = HomeFileStop.BACKGROUND
        endBatchLocked(HomeFileStop.BACKGROUND)
      }
      // Leaving always gives the Home route back, sending or not.
      retireLinkLocked()
      publishLocked()
    }
  }

  /** Back in front: a status-only link; nothing sends without a new tap. */
  fun foreground() {
    foreground = true
    openLink()
  }

  /** After the picker returns: the list is kept, the link is reacquired for status only. */
  fun reconnectForStatus() {
    synchronized(lock) { if (closed || sending) return }
    openLink()
  }

  fun close() {
    val retire = synchronized(lock) {
      if (closed) return
      closed = true
      if (sending) endBatchLocked(HomeFileStop.CANCELLED)
      retireLinkLocked()
      picks.close()
      publishLocked()
      true
    }
    if (retire) scope.coroutineContext[Job]?.cancel()
  }

  fun event(): HomeFilesEvent = synchronized(lock) { eventLocked() }

  /**
   * A failed open with no link to show: the screen hears `unreachable`
   * instead of waiting on a promise it never reads.
   */
  fun unreachable() {
    synchronized(lock) {
      if (closed) return
      if (sending) endBatchLocked(HomeFileStop.LOST)
      retireLinkLocked()
      link = HomeFileLink.UNREACHABLE
      publishLocked()
    }
  }

  // MARK: - Link

  private fun openLink() {
    val generation: Long
    synchronized(lock) {
      if (closed || sending || opening != null || owned != null || pending != null) return
      if (!foreground) return
      generation = ++linkGeneration
      opening = generation
      link = HomeFileLink.CONNECTING
      grant = null
      filesOnlyAnswered = false
      locked = false
      deadlinesStarted = false
      statusEpoch += 1
      publishLocked()
    }
    scope.launch {
      val token = "files:$owner:$generation"
      val blocker = HomeTerminalAdmission.filesBlocker()
      if (!HomeTerminalAdmission.reserveFiles(token)) {
        // The attempt is over here, before the try: without this a Try Again
        // would see an opening still in flight and never dial.
        synchronized(lock) {
          if (opening == generation) opening = null
          // A tap that could not dial is not retried by itself.
          queuedSend = null
        }
        setLink(generation, when (blocker) {
          "mirror" -> HomeFileLink.BLOCKED_BY_MIRROR
          "terminal" -> HomeFileLink.BLOCKED_BY_TERMINAL
          else -> HomeFileLink.CLOSED
        })
        return@launch
      }
      synchronized(lock) { if (isCurrentLocked(generation)) gateOwner = token }
      var handedOff = false
      var open: MirrorHomeOpen? = null
      var unwatchThis: (() -> Unit)? = null
      var failure: HomeFileLink? = null
      try {
        val deadline = System.nanoTime() + timings.dialTimeoutMillis * 1_000_000
        val ticket = try {
          source.captureTicket(macId, if (source.requiresRevision) revision else null, deadline) {
            isCurrent(generation)
          }
        } catch (_: Exception) {
          failure = HomeFileLink.UNREACHABLE
          return@launch
        }
        open = MirrorHomeOpen(
          macId, OWNER_SEQUENCE.incrementAndGet(), ticket, deadline, { isCurrent(generation) },
          hello, channel = MirrorLiveChannel.FILES,
        )
        synchronized(lock) {
          if (!isCurrentLocked(generation)) {
            open.cancel()
            return@launch
          }
          pending = open
        }
        unwatchThis = ticket.observeRevocation { onRevoked(generation) }
        synchronized(lock) { if (isCurrentLocked(generation)) unwatch = unwatchThis }
        val ownedLink = try {
          open.open({ inbound -> onInbound(generation, inbound) }) { goodbye ->
            onGoodbye(generation, goodbye)
          }
        } catch (_: Exception) {
          failure = HomeFileLink.UNREACHABLE
          return@launch
        }
        synchronized(lock) {
          pending = null
          if (!isCurrentLocked(generation)) {
            CoroutineScope(Dispatchers.IO).launch { runCatching { ownedLink.close() } }
            return@launch
          }
          owned = ownedLink
          handedOff = true
        }
        scheduleStatusDeadlines(generation)
      } finally {
        synchronized(lock) {
          if (opening == generation) opening = null
          if (pending === open) pending = null
          if (!handedOff) {
            unwatchThis?.invoke()
            if (unwatch === unwatchThis) unwatch = null
            HomeTerminalAdmission.releaseFiles(token)
            if (gateOwner == token) gateOwner = null
          }
          // The failure is published only after the attempt released everything,
          // so Try Again can dial at once.
          if (failure != null && isCurrentLocked(generation)) {
            link = failure
            // A tap that could not dial is not retried by itself.
            queuedSend = null
            publishLocked()
          }
        }
      }
    }
  }

  private fun isCurrent(generation: Long): Boolean = synchronized(lock) { isCurrentLocked(generation) }

  private fun isCurrentLocked(generation: Long): Boolean = !closed && generation == linkGeneration

  private fun setLink(generation: Long, value: HomeFileLink) {
    synchronized(lock) {
      if (!isCurrentLocked(generation)) return
      if (link != value) {
        link = value
        publishLocked()
      }
    }
  }

  private fun onGoodbye(generation: Long, goodbye: MirrorGoodbye) {
    synchronized(lock) {
      if (!isCurrentLocked(generation)) return
      if (goodbye.removed) unwatch?.invoke()
      if (sending) endBatchLocked(HomeFileStop.LOST)
      // A lost link is never left half-open: the next connect starts fresh.
      retireLinkLocked()
      publishLocked()
    }
  }

  /** The saved Mac was revoked under this link: stop and give the route back. */
  private fun onRevoked(generation: Long) {
    synchronized(lock) {
      if (!isCurrentLocked(generation)) return
      if (sending) endBatchLocked(HomeFileStop.LOST)
      retireLinkLocked()
      publishLocked()
    }
  }

  /** Drops the link and its gate reservation; the list stays. */
  private fun retireLinkLocked() {
    linkGeneration += 1
    // The retired attempt may still be unwinding its dial; it no longer
    // holds the next attempt back.
    opening = null
    statusEpoch += 1
    grant = null
    queuedSend = null
    setAwakeLocked(false)
    filesOnlyAnswered = false
    deadlinesStarted = false
    pending?.cancel()
    pending = null
    unwatch?.invoke()
    unwatch = null
    val linkToClose = owned
    owned = null
    if (linkToClose != null) {
      CoroutineScope(Dispatchers.IO).launch { runCatching { linkToClose.close() } }
    }
    gateOwner?.let { HomeTerminalAdmission.releaseFiles(it) }
    gateOwner = null
    link = HomeFileLink.CLOSED
  }

  // MARK: - Ingress

  private suspend fun onInbound(generation: Long, inbound: MirrorInbound) {
    when (inbound.kind) {
      MirrorWireKind.WINDOW_LIST -> onStatus(generation, inbound.payload)
      MirrorWireKind.FILE -> onFile(inbound.payload)
      else -> Unit
    }
  }

  private fun onStatus(generation: Long, payload: ByteArray) {
    val status = HomeFileWire.parseStatus(payload) ?: return
    synchronized(lock) {
      if (!isCurrentLocked(generation)) return
      if (status.locked) {
        locked = true
        statusEpoch += 1
        // A locked Mac grants nothing: an unlock without permission must not
        // keep the old grant alive (the 2 s hint checks for its absence).
        grant = null
        link = HomeFileLink.LOCKED
        if (sending) {
          endBatchLocked(HomeFileStop.LOCKED)
        } else {
          publishLocked()
        }
        return
      }
      val wasLocked = locked
      locked = false
      if (wasLocked || !deadlinesStarted) {
        // The 2 s and 3 s hints start at each first unlocked list.
        deadlinesStarted = true
        statusEpoch += 1
        scheduleStatusDeadlines(generation)
      }
      if (status.filesOnly) filesOnlyAnswered = true
      val nextGrant = status.uploadGrant
      if (nextGrant != null) {
        if (sending && grant != null && nextGrant != grant) {
          // A new grant is a new authorization: the current batch is over.
          grant = nextGrant
          link = HomeFileLink.NOT_ALLOWED
          endBatchLocked(HomeFileStop.NOT_ALLOWED)
          return
        }
        grant = nextGrant
      } else if (sending && grant != null) {
        // The Mac drops the grant before it can send a cancel; stop at once.
        grant = null
        link = HomeFileLink.NOT_ALLOWED
        endBatchLocked(HomeFileStop.NOT_ALLOWED)
        return
      }
      if (status.filesOnly && status.hostFileReceive && nextGrant != null) {
        link = HomeFileLink.READY
      } else if (!sending && link == HomeFileLink.READY && nextGrant == null) {
        link = HomeFileLink.NOT_ALLOWED
      }
      // The grant a queued Send waited for: it starts now, once.
      if (link == HomeFileLink.READY && !sending) queuedSend?.let { beginBatchLocked(it) }
      publishLocked()
    }
  }

  private fun onFile(payload: ByteArray) {
    val frame = HomeFileWire.parseInbound(payload) ?: return
    synchronized(lock) {
      val current = active ?: return
      if (frame.id != current.offerId) return
      current.events.trySend(frame)
    }
  }

  /**
   * The first unlocked list can lack the grant and the filesOnly answer while
   * the Mac finishes publishing them: 2 s without a grant means not allowed,
   * 3 s without the answer means the Mac is older. A late grant still wins.
   */
  private fun scheduleStatusDeadlines(generation: Long) {
    val epoch = synchronized(lock) { statusEpoch }
    scope.launch {
      delay(timings.notAllowedMillis)
      synchronized(lock) {
        if (!isCurrentLocked(generation) || statusEpoch != epoch || locked) return@synchronized
        if (grant == null && link != HomeFileLink.READY) {
          link = HomeFileLink.NOT_ALLOWED
          publishLocked()
        }
      }
      delay(timings.outdatedMillis - timings.notAllowedMillis)
      synchronized(lock) {
        if (!isCurrentLocked(generation) || statusEpoch != epoch || locked) return@synchronized
        if (!filesOnlyAnswered && link != HomeFileLink.READY) {
          link = HomeFileLink.OUTDATED
          publishLocked()
        }
      }
    }
  }

  // MARK: - Sending

  private suspend fun runBatch(ids: List<String>, batch: Long) = coroutineScope {
    var preparing: Deferred<HomeFilePickResult>? = null
    try {
      for ((index, id) in ids.withIndex()) {
        if (!batchLive(batch)) return@coroutineScope
        // The next file is opened, read and sized while this one is still on
        // the wire: the Mac waits only 2.5 s for the next offer.
        val prepared = preparing ?: async { picks.prepare(id) { !batchLive(batch) } }
        preparing = null
        ids.getOrNull(index + 1)?.let { next ->
          preparing = async { picks.prepare(next) { !batchLive(batch) } }
        }
        try {
          sendOne(id, batch, prepared)
        } catch (failure: kotlinx.coroutines.CancellationException) {
          throw failure
        } catch (_: Exception) {
          synchronized(lock) { if (batchLive(batch)) endBatchLocked(HomeFileStop.LOST) }
          return@coroutineScope
        }
      }
      finishBatch(batch)
    } finally {
      preparing?.cancel()
    }
  }

  private fun batchLive(batch: Long): Boolean = synchronized(lock) {
    !closed && sending && batch == batchGeneration
  }

  private suspend fun sendOne(id: String, batch: Long, preparing: Deferred<HomeFilePickResult>) {
    val entry = picks.entry(id)
    if (entry == null) {
      preparing.cancel()
      return failItem(id, HomeFileReason.UNREADABLE)
    }
    synchronized(lock) {
      if (!batchLive(batch)) return
      val state = items[id]?.state ?: return
      if (state != HomeFileState.READY && state != HomeFileState.UNCONFIRMED && state != HomeFileState.FAILED) {
        return
      }
      updateItem(id) { it.copy(state = HomeFileState.PREPARING, reason = null, sentBytes = 0) }
      publishLocked()
    }
    val prepared = preparing.await()
    if (prepared is HomeFilePickResult.Failed) {
      // A cancelled prepare was already reset by the batch's end.
      if (batchLive(batch)) failItem(id, prepared.reason)
      return
    }
    prepared as HomeFilePickResult.Ready
    synchronized(lock) {
      if (!batchLive(batch)) return
      updateItem(id) { it.copy(bytes = prepared.size, state = HomeFileState.SENDING) }
      publishLocked()
    }

    var attempt = 0
    while (true) {
      if (!batchLive(batch)) return
      val offerId = UUID.randomUUID().toString()
      val transfer = ActiveTransfer(id, offerId)
      synchronized(lock) {
        if (!batchLive(batch)) return
        active = transfer
      }
      try {
        val wait = synchronized(lock) { (nextOfferAt - now()).coerceAtLeast(0) }
        if (wait > 0) delay(wait)
        val currentGrant = synchronized(lock) { grant }
        if (currentGrant == null) {
          endBatchIfLive(batch, HomeFileStop.NOT_ALLOWED)
          return
        }
        val offer = HomeFileWire.offer(
          offerId, prepared.name, prepared.size, prepared.sha256, prepared.mimeType, currentGrant,
        )
        // The offer is the first byte that reaches the Mac: the screen is held
        // from here until the batch's end.
        val ownedLink = synchronized(lock) { owned } ?: return
        synchronized(lock) { setAwakeLocked(true) }
        if (prepared.size == 0L) {
          // The offer is the whole file for an empty one: it may commit it.
          synchronized(lock) {
            if (!batchLive(batch)) return
            updateItem(id) { it.copy(state = HomeFileState.UNCONFIRMED) }
            publishLocked()
          }
        }
        ownedLink.send(MirrorWireKind.FILE, offer) { batchLive(batch) }
        synchronized(lock) { nextOfferAt = now() + timings.offerSpacingMillis }

        val first = nextEvent(transfer, timings.ackTimeoutMillis) ?: run {
          // The Mac may have taken the offer even when its accept is lost.
          cancelTransfer(transfer, "timeout", force = true)
          return noAnswer(id)
        }
        when (first) {
          is HomeFileWire.Inbound.Accept -> {
            transfer.accepted = true
            val outcome = streamChunks(id, prepared, first.window, transfer, batch)
            when (outcome) {
              is ChunkOutcome.Finished -> Unit
              is ChunkOutcome.RateLimited -> {
                attempt += 1
                if (attempt > 3) return failItem(id, HomeFileReason.REFUSED)
                delay(timings.rateLimitDelayMillis)
                continue
              }
              is ChunkOutcome.Stopped -> return
            }
            awaitReceipt(id, transfer, batch)
            return
          }
          is HomeFileWire.Inbound.Cancel -> {
            if (first.reason == "rateLimited") {
              attempt += 1
              if (attempt > 3) return failItem(id, HomeFileReason.REFUSED)
              delay(timings.rateLimitDelayMillis)
              continue
            }
            handleCancel(id, first.reason)
            return
          }
          else -> {
            // An ack or receipt before the accept is not this transfer's state.
            failItem(id, HomeFileReason.REFUSED)
            return
          }
        }
      } finally {
        synchronized(lock) { if (active === transfer) active = null }
        transfer.events.close()
      }
    }
  }

  private fun endBatchIfLive(batch: Long, reason: HomeFileStop) {
    synchronized(lock) { if (batchLive(batch)) endBatchLocked(reason) }
  }

  /** Tells the Mac to drop a transfer that ended without a receipt. */
  private suspend fun cancelTransfer(transfer: ActiveTransfer, reason: String, force: Boolean = false) {
    // An unaccepted offer may still be live on the Mac: a timeout cancel goes
    // anyway, and the Mac ignores an id it does not know.
    if (!transfer.accepted && !force) return
    val ownedLink = synchronized(lock) { owned } ?: return
    runCatching {
      ownedLink.send(MirrorWireKind.FILE, HomeFileWire.cancel(transfer.offerId, reason)) { true }
    }
  }

  private sealed interface ChunkOutcome {
    object Finished : ChunkOutcome
    object RateLimited : ChunkOutcome
    object Stopped : ChunkOutcome
  }

  private suspend fun streamChunks(
    id: String,
    prepared: HomeFilePickResult.Ready,
    window: Long,
    transfer: ActiveTransfer,
    batch: Long,
  ): ChunkOutcome {
    var sent = 0L
    var acked = 0L
    val buffer = ByteArray(HomeFileWire.CHUNK_SIZE)
    while (sent < prepared.size) {
      if (!batchLive(batch)) return ChunkOutcome.Stopped
      var available = window - (sent - acked)
      while (available <= 0) {
        val next = nextEvent(transfer, timings.ackTimeoutMillis)
        when (next) {
          is HomeFileWire.Inbound.Ack -> acked = maxOf(acked, next.received)
          is HomeFileWire.Inbound.Cancel -> {
            if (next.reason == "rateLimited") return ChunkOutcome.RateLimited
            handleCancel(id, next.reason)
            return ChunkOutcome.Stopped
          }
          is HomeFileWire.Inbound.Complete -> {
            // A receipt proves only a file whose last byte has left. The Mac
            // never confirms one early; a stray receipt is not this transfer's.
            if (sent >= prepared.size) {
              acceptReceipt(id, next)
              return ChunkOutcome.Stopped
            }
          }
          is HomeFileWire.Inbound.Accept -> Unit
          null -> {
            cancelTransfer(transfer, "timeout")
            return noAnswerOutcome(id)
          }
        }
        available = window - (sent - acked)
      }
      val length = minOf(
        HomeFileWire.CHUNK_SIZE.toLong(), prepared.size - sent, available,
      ).toInt()
      val read = picks.read(id, sent, buffer, length)
      if (read != length) {
        cancelTransfer(transfer, "changed")
        failItem(id, HomeFileReason.CHANGED)
        return ChunkOutcome.Stopped
      }
      if (sent + length == prepared.size) {
        if (!picks.unchanged(id)) {
          cancelTransfer(transfer, "changed")
          failItem(id, HomeFileReason.CHANGED)
          return ChunkOutcome.Stopped
        }
        // The last piece may leave now: from here only a receipt resolves it.
        synchronized(lock) {
          if (!batchLive(batch)) return ChunkOutcome.Stopped
          updateItem(id) { it.copy(state = HomeFileState.UNCONFIRMED) }
          publishLocked()
        }
      }
      val ownedLink = synchronized(lock) { owned } ?: return ChunkOutcome.Stopped
      ownedLink.send(MirrorWireKind.FILE, HomeFileWire.chunk(transfer.offerId, sent, buffer, length)) {
        batchLive(batch)
      }
      sent += length
      synchronized(lock) {
        transfer.lastSent = sent
        updateItem(id) { it.copy(sentBytes = sent) }
        publishProgressLocked()
      }
    }
    if (prepared.size == 0L) {
      // Already unconfirmed before the offer; nothing else to send.
      return ChunkOutcome.Finished
    }
    return ChunkOutcome.Finished
  }

  private suspend fun awaitReceipt(id: String, transfer: ActiveTransfer, batch: Long) {
    while (true) {
      val next = nextEvent(transfer, timings.ackTimeoutMillis)
      when (next) {
        is HomeFileWire.Inbound.Complete -> {
          acceptReceipt(id, next)
          return
        }
        is HomeFileWire.Inbound.Cancel -> {
          handleCancel(id, next.reason)
          return
        }
        is HomeFileWire.Inbound.Ack -> Unit
        is HomeFileWire.Inbound.Accept -> Unit
        null -> {
          cancelTransfer(transfer, "timeout")
          noAnswer(id)
          return
        }
      }
    }
  }

  private suspend fun nextEvent(transfer: ActiveTransfer, timeout: Long): HomeFileWire.Inbound? =
    withTimeoutOrNull(timeout) { transfer.events.receiveCatching().getOrNull() }

  private fun acceptReceipt(id: String, receipt: HomeFileWire.Inbound.Complete) {
    synchronized(lock) {
      folder = receipt.savedFolder
      updateItem(id) {
        it.copy(state = HomeFileState.SENT, savedName = receipt.savedName, sentBytes = it.bytes ?: it.sentBytes)
      }
      publishLocked()
    }
    // The receipt is final: the bytes are on the Mac, and the pick's slot is
    // free for the next batch. The sent row stays in the list.
    picks.remove(id)
  }

  private fun handleCancel(id: String, reason: String) {
    val stopReason = when (reason) {
      "noRoom" -> HomeFileStop.NO_ROOM
      "cantSave", "storage" -> HomeFileStop.CANT_SAVE
      "busy" -> HomeFileStop.BUSY
      "cancelled" -> HomeFileStop.STOPPED_ON_MAC
      "locked" -> HomeFileStop.LOCKED
      "notAllowed", "declined", "unauthorized", "background" -> HomeFileStop.NOT_ALLOWED
      else -> null
    }
    synchronized(lock) {
      val item = items[id]
      if (item != null && item.state != HomeFileState.SENT) {
        if (item.state == HomeFileState.UNCONFIRMED) {
          updateItem(id) { it.copy(reason = HomeFileReason.REFUSED) }
        } else {
          updateItem(id) { it.copy(state = HomeFileState.FAILED, reason = HomeFileReason.REFUSED) }
        }
      }
      if (stopReason != null) {
        endBatchLocked(stopReason)
      } else {
        publishLocked()
      }
    }
  }

  /** A silence after a piece may have left is not a failure: it stays unconfirmed. */
  private fun noAnswerOutcome(id: String): ChunkOutcome {
    noAnswer(id)
    return ChunkOutcome.Stopped
  }

  private fun noAnswer(id: String) {
    synchronized(lock) {
      val item = items[id] ?: return
      if (item.state == HomeFileState.UNCONFIRMED) {
        updateItem(id) { it.copy(reason = HomeFileReason.NO_ANSWER) }
      } else {
        updateItem(id) { it.copy(state = HomeFileState.FAILED, reason = HomeFileReason.NO_ANSWER) }
      }
      publishLocked()
    }
  }

  private fun failItem(id: String, reason: HomeFileReason) {
    synchronized(lock) {
      updateItem(id) { it.copy(state = HomeFileState.FAILED, reason = reason) }
      publishLocked()
    }
  }

  private fun finishBatch(batch: Long) {
    synchronized(lock) {
      if (batch != batchGeneration) return
      sending = false
      sendJob = null
      active?.events?.close()
      active = null
      setAwakeLocked(false)
      publishLocked()
    }
  }

  /** Ends the running batch now: queued items are left ready, the current one is resolved. */
  private fun endBatchLocked(reason: HomeFileStop) {
    stop = reason
    sending = false
    setAwakeLocked(false)
    // A stopped batch is never live again, whatever its coroutine does later.
    batchGeneration += 1
    sendJob?.cancel()
    sendJob = null
    // An item with no offer out yet is reset by state, not by id: a prepare has
    // no active transfer, a Stop may land between marking the row sending and
    // handing it its transfer, and a prefetched next file is still ready while
    // its copy runs. A pick whose stream was taken but never copied cannot be
    // read again: the row is unreadable, not ready.
    for (item in items.values.toList()) {
      val unfinished = item.state == HomeFileState.PREPARING || item.state == HomeFileState.SENDING
      if (!unfinished && item.state != HomeFileState.READY) continue
      if (picks.isDead(item.id)) {
        updateItem(item.id) {
          it.copy(state = HomeFileState.FAILED, reason = HomeFileReason.UNREADABLE, sentBytes = 0)
        }
      } else if (unfinished) {
        updateItem(item.id) { it.copy(state = HomeFileState.READY, sentBytes = 0) }
      }
    }
    active?.let { transfer ->
      val item = items[transfer.itemId]
      if (item != null) {
        if (item.state == HomeFileState.SENDING || item.state == HomeFileState.PREPARING) {
          updateItem(item.id) { it.copy(state = HomeFileState.READY, sentBytes = 0) }
        }
        // An unconfirmed item keeps its state and its warning.
      }
      // Tell the Mac to drop its staging file when the link is still there;
      // its idle timeout is the fallback when it is not.
      val ownedLink = owned
      if (ownedLink != null) {
        val cancel = HomeFileWire.cancel(
          transfer.offerId,
          when (reason) {
            HomeFileStop.BACKGROUND -> "background"
            HomeFileStop.LOCKED -> "locked"
            else -> "cancelled"
          },
        )
        CoroutineScope(Dispatchers.IO).launch {
          runCatching { ownedLink.send(MirrorWireKind.FILE, cancel) { true } }
        }
      }
      transfer.events.close()
      active = null
    }
    publishLocked()
  }

  // MARK: - Publishing

  private fun updateItem(id: String, change: (HomeFileItem) -> HomeFileItem) {
    val item = items[id] ?: return
    items[id] = change(item)
  }

  private fun publishLocked() {
    lastProgressAt = now()
    publish(eventLocked())
  }

  /** One window flag at most: the screen is held only while a send is live. */
  private fun setAwakeLocked(value: Boolean) {
    if (awake == value) return
    awake = value
    keepAwake(value)
  }

  private fun publishProgressLocked() {
    if (now() - lastProgressAt < timings.progressIntervalMillis) return
    publishLocked()
  }

  private fun eventLocked(): HomeFilesEvent = HomeFilesEvent(
    owner = owner,
    link = link,
    sending = sending,
    stop = stop,
    folder = folder,
    items = items.values.toList(),
  )

  private fun now(): Long = System.nanoTime() / 1_000_000

  private companion object {
    val OWNER_SEQUENCE = AtomicInteger()
  }
}
