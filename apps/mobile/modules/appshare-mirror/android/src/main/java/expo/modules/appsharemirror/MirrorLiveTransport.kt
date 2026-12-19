package expo.modules.appsharemirror

import java.io.DataInputStream
import java.io.IOException
import java.net.Socket
import java.net.SocketTimeoutException
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CompletableJob
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject

/** What one link may carry. A Terminal link never admits picture or input kinds. */
internal enum class MirrorLiveChannel { MIRROR, TERMINAL, FILES }

/** The dialer owns all partially opened connections until it returns a ready paired LAN socket. */
internal fun interface MirrorLocalDialer {
  suspend fun dial(macId: String, deadlineNanos: Long): MirrorAuthenticatedSocket
}

/**
 * The dialer transfers a socket with no app bytes exchanged and its owning abort.
 * Providers whose abort can block retire the link before disposal completes.
 */
internal class MirrorAuthenticatedSocket(
  val socket: Socket,
  val checkOwner: (() -> Unit)? = null,
  val checkBorrow: (() -> Unit)? = null,
  private val waitForAbort: Boolean = true,
  abort: () -> Unit,
) {
  private val release = AtomicReference<(() -> Unit)?>(abort)
  private val released = CompletableDeferred<Unit>()

  fun abort() {
    val closeSocket = release.getAndSet(null) ?: return
    try {
      closeSocket()
    } catch (_: IOException) {
      // The dialer's abort already consumed ownership of the socket.
    } finally {
      released.complete(Unit)
    }
  }

  suspend fun awaitAbort() {
    if (waitForAbort) withContext(NonCancellable) { released.await() }
  }
}

internal data class MirrorNegotiatedHello(
  val appVersion: String? = null,
  val build: String? = null,
  val protocolVersion: Int? = null,
  val device: String? = null,
  val terminal: Boolean = false,
  val mirrorControlConsent: Int? = null,
  /** The singleWindow marker this Mirror link negotiates: 2 only on the marked paired profile. */
  val singleWindow: Int = 1,
  /** The dedicated Files link: exactly the upload fields, no viewer feature at all. */
  val filesOnly: Boolean = false,
) {
  init {
    require(!terminal || mirrorControlConsent == null)
    require(mirrorControlConsent == null || mirrorControlConsent == MirrorControlConsent.VERSION)
    require(singleWindow == 1 || singleWindow == 2)
    require(!filesOnly || (!terminal && mirrorControlConsent == null))
  }

  fun payload(): ByteArray = if (filesOnly) JSONObject().apply {
    // The Mac decides this link's class from these fields alone: a viewer
    // feature here would make it a mixed Hello and it would be refused.
    put("appVersion", appVersion)
    put("build", build)
    put("protocol", protocolVersion)
    put("device", device)
    put("fileSend", 1)
    put("uploadGrantBinding", 1)
    put("filesOnly", 1)
  }.toString().toByteArray(Charsets.UTF_8) else JSONObject().apply {
    put("appVersion", appVersion)
    put("build", build)
    put("protocol", protocolVersion)
    put("device", device)
    put("viewerModes", 1)
    if (terminal) put("terminalConsent", 1) else put("singleWindow", singleWindow)
    mirrorControlConsent?.let { put("mirrorControlConsent", it) }
  }.toString().toByteArray(Charsets.UTF_8)
}

/** Authorization captured before reading the body and redeemed at submission. */
internal class MirrorPictureIngress(
  val grant: MirrorSession.PictureGrant,
  /** The picture-access generation at packet ingress, frozen with the packet. */
  val ingressGeneration: Long = 0,
  /** The input revision at packet ingress, frozen with the packet. */
  val controlRevision: Long = 0,
  val submitIfCurrent: (() -> Boolean) -> Boolean,
)

internal data class MirrorLivePicture(val ingress: MirrorPictureIngress, val inbound: MirrorInbound)

/** Admission runs in wire order. The sink may enqueue bounded decoder work with this exact tag. */
internal class MirrorLivePictureSink(
  val capture: suspend (Int) -> MirrorPictureIngress?,
  val accept: suspend (MirrorLivePicture) -> Unit,
)

internal class MirrorLiveTransport(
  private val dialer: MirrorLocalDialer,
  private val hello: MirrorNegotiatedHello,
  private val pictureSink: MirrorLivePictureSink? = null,
  private val openTimeoutMillis: Long = 8_000,
  private val writeTimeoutMillis: Long = 3_000,
  private val channel: MirrorLiveChannel = MirrorLiveChannel.MIRROR,
  private val livenessTiming: MirrorRemoteLiveness.Timing = MirrorRemoteLiveness.Timing(),
  private val nowMillis: () -> Long = { System.nanoTime() / 1_000_000 },
) : MirrorTransport {
  override suspend fun open(
    macId: String,
    owner: Int,
    onMessage: suspend (MirrorInbound) -> Unit,
    onClose: suspend (MirrorGoodbye) -> Unit,
  ): MirrorLink = openBefore(macId, owner, deadlineAfter(openTimeoutMillis), null, onMessage, onClose)

  internal suspend fun openBefore(
    macId: String,
    owner: Int,
    deadline: Long,
    cancelDial: (() -> Unit)?,
    onMessage: suspend (MirrorInbound) -> Unit,
    onClose: suspend (MirrorGoodbye) -> Unit,
  ): MirrorLink {
    val payload = hello.payload()
    val remaining = deadline - System.nanoTime()
    if (remaining <= 0) throw SocketTimeoutException("Mirror open expired")
    var link: MirrorLiveSocket? = null
    try {
      val opened = withTimeout((remaining - 1) / 1_000_000 + 1) {
        val connection = dial(macId, deadline, cancelDial)
        // A files link obeys a slow uplink: the Mac still accepts a transfer
        // whose write or silence is longer than the Mirror's 3 s and 8 s.
        val linkWriteTimeout =
          if (channel == MirrorLiveChannel.FILES) maxOf(writeTimeoutMillis, FILES_TIMEOUT_MILLIS)
          else writeTimeoutMillis
        val linkTiming =
          if (channel == MirrorLiveChannel.FILES) {
            livenessTiming.copy(floorMillis = maxOf(livenessTiming.floorMillis, FILES_TIMEOUT_MILLIS))
          } else {
            livenessTiming
          }
        val socket = MirrorLiveSocket(
          connection, owner, linkWriteTimeout, pictureSink, onMessage, onClose, channel,
          linkTiming, nowMillis,
        )
        link = socket
        socket.sendHello(payload, deadline)
        socket
      }
      currentCoroutineContext().ensureActive()
      if (deadline - System.nanoTime() <= 0) throw SocketTimeoutException("Mirror open expired")
      opened.startReading()
      return opened
    } catch (failure: Exception) {
      link?.close()
      throw failure
    }
  }

  @OptIn(ExperimentalCoroutinesApi::class)
  @Suppress("DEPRECATION") // Keep the cancellation handoff compatible with coroutines 1.7.3.
  private suspend fun dial(
    macId: String, deadline: Long, cancelDial: (() -> Unit)?,
  ): MirrorAuthenticatedSocket =
    suspendCancellableCoroutine { result ->
      // The caller's timeout can finish even if the native dial is still unwinding.
      val worker = CoroutineScope(Dispatchers.IO).launch(start = CoroutineStart.LAZY) {
        val connection = try {
          dialer.dial(macId, deadline)
        } catch (failure: Exception) {
          result.resumeWithException(failure)
          return@launch
        }
        result.resume(connection) { _ ->
          CoroutineScope(Dispatchers.IO).launch { connection.abort() }
        }
      }
      result.invokeOnCancellation {
        cancelDial?.invoke()
        worker.cancel()
      }
      worker.start()
    }
}

/** How long a files link tolerates a slow uplink before it calls it silent. */
private const val FILES_TIMEOUT_MILLIS = 30_000L

private fun deadlineAfter(millis: Long): Long = System.nanoTime() + millis * 1_000_000

private class MirrorLiveSocket(
  private val endpoint: MirrorAuthenticatedSocket,
  private val owner: Int,
  private val writeTimeoutMillis: Long,
  private val pictureSink: MirrorLivePictureSink?,
  private val onMessage: suspend (MirrorInbound) -> Unit,
  private val onClose: suspend (MirrorGoodbye) -> Unit,
  private val channel: MirrorLiveChannel,
  private val livenessTiming: MirrorRemoteLiveness.Timing,
  private val nowMillis: () -> Long,
) : MirrorLink, MirrorRoundTripLink {
  private class Write(
    val packet: ByteArray,
    val deadline: Long,
    val authorize: suspend () -> Boolean,
    val result: CompletableDeferred<Unit>,
    val operation: CompletableJob,
  ) {
    val committed = AtomicBoolean()
  }

  private val state = Any()
  @Volatile private var stopped = false
  private var active: Write? = null
  /** The one probe on the stream, if any: a second probe never piles up behind it. */
  private var probe: CompletableDeferred<Unit>? = null
  private val liveness = MirrorRemoteLiveness(nowMillis(), livenessTiming)
  private var probeTask: Job? = null
  private val localClose = AtomicBoolean()
  private val writers = SupervisorJob()
  private val reader = SupervisorJob()
  private val queue = Channel<Write>(capacity = 1, onUndeliveredElement = { write ->
    write.result.completeExceptionally(IOException("Mirror connection closed"))
  })

  /** The slow-link rule's feed: each matched round trip, on the reader. */
  override var onRoundTrip: ((at: Long, rttMillis: Long) -> Unit)? = null

  init {
    CoroutineScope(writers + Dispatchers.IO).launch {
      for (write in queue) writeOne(write)
    }
  }

  fun startReading() {
    CoroutineScope(reader + Dispatchers.IO).launch {
      val goodbye = try {
        readPackets()
      } catch (_: Exception) {
        currentCoroutineContext().ensureActive()
        MirrorGoodbye(null, false, transportLost = true)
      } finally {
        terminate()
        probeTask?.cancel()
        endpoint.awaitAbort()
      }
      if (!localClose.get()) {
        try {
          onClose(goodbye)
        } catch (_: Exception) {
          currentCoroutineContext().ensureActive()
        }
      }
    }
    // A dedicated Terminal link is revoked by the host on any ping, so it is
    // never probed: its strict ingress, the host's goodbye and a dead socket
    // are its only signals, and zero probes is the only correct count.
    if (channel != MirrorLiveChannel.TERMINAL) startProbing()
  }

  /**
   * The watchdog: one tick a second, judge silence, never write. The probe it
   * starts runs on its own, so a stream write stuck forever can neither stop
   * the next silence check nor the abort it owes.
   */
  private fun startProbing() {
    probeTask?.cancel()
    probeTask = CoroutineScope(reader + Dispatchers.IO).launch {
      var expected = nowMillis() + livenessTiming.pingIntervalMillis
      while (!stopped) {
        delay(livenessTiming.pingIntervalMillis)
        val now = nowMillis()
        // A late wake means the process was not scheduled (background, freeze,
        // reconnect). That gap is not host silence; probe again from here.
        liveness.resumeGap(expected, now)
        expected = now + livenessTiming.pingIntervalMillis
        if (liveness.isLost(now)) {
          // The same door as a read failure: the reader's own finally terminates
          // the link and then delivers onClose(transportLost = true) once.
          terminate()
          return@launch
        }
        probe(now)
      }
    }
  }

  /**
   * Starts at most one probe. The write is detached on purpose: a stream write
   * can block forever, and the watchdog must still expire silence and abort.
   * The write has its own bounded deadline, independent of the writer and of
   * inbound traffic: a probe that cannot finish retires this exact link rather
   * than holding the stream behind live frames.
   */
  private fun probe(now: Long) {
    val done = synchronized(state) {
      // One probe at a time and never inside an application packet.
      if (stopped || probe != null || active != null) return
      CompletableDeferred<Unit>().also { probe = it }
    }
    CoroutineScope(reader + Dispatchers.IO).launch {
      // The probe's own bound, not the writer's: a stream write that never
      // returns must not outlive it, however alive the read side looks.
      val expiry = launch {
        delay(writeTimeoutMillis)
        // Retire exactly this link, and only while this probe still owns it:
        // a probe that returned at the deadline is not a dead link.
        terminate(expectedProbe = done)
      }
      try {
        val payload = liveness.ping(now)
        val packet = ByteBuffer.allocate(HEADER_LENGTH + payload.size)
          .put(MirrorWireKind.PING.value.toByte()).putLong(0).put(0).putInt(payload.size)
          .put(payload).array()
        endpoint.socket.getOutputStream().write(packet)
      } catch (_: IOException) {
        // The link is already ending through the reader or a close; a probe
        // that could not be written proves nothing either way.
      } finally {
        expiry.cancel()
        synchronized(state) { if (probe === done) probe = null }
        done.complete(Unit)
      }
    }
  }

  suspend fun sendHello(payload: ByteArray, deadline: Long) {
    write(MirrorWireKind.HELLO, payload, deadline, { true })
  }

  override suspend fun send(kind: MirrorWireKind, payload: ByteArray?, authorize: suspend () -> Boolean) {
    sendBefore(kind, payload, deadlineAfter(writeTimeoutMillis), authorize)
  }

  override suspend fun sendMic(payload: ByteArray, sampleTime: Double, authorize: suspend () -> Boolean) {
    require(channel == MirrorLiveChannel.MIRROR)
    write(MirrorWireKind.MICROPHONE, payload, deadlineAfter(writeTimeoutMillis), authorize, sampleTime)
  }

  override suspend fun sendBefore(
    kind: MirrorWireKind,
    payload: ByteArray?,
    deadline: Long,
    authorize: suspend () -> Boolean,
  ) {
    require(kind != MirrorWireKind.HELLO)
    // A dedicated Terminal link carries only its one request and its attachment frames.
    if (channel == MirrorLiveChannel.TERMINAL) {
      require(kind == MirrorWireKind.VIEWER_MODE_REQUEST || kind == MirrorWireKind.TERMINAL)
    }
    // A dedicated Files link carries upload frames and nothing else.
    if (channel == MirrorLiveChannel.FILES) require(kind == MirrorWireKind.FILE)
    // The absolute handshake deadline can only tighten the ordinary write bound.
    write(kind, payload, minOf(deadline, deadlineAfter(writeTimeoutMillis)), authorize)
  }

  private suspend fun write(
    kind: MirrorWireKind, payload: ByteArray?, deadline: Long, authorize: suspend () -> Boolean,
    sampleTime: Double = 0.0,
  ) {
    currentCoroutineContext().ensureActive()
    if (stopped) throw IOException("Mirror connection closed")
    val length = payload?.size ?: 0
    require(length <= MAX_CLIENT_PAYLOAD)
    val packet = ByteBuffer.allocate(HEADER_LENGTH + length)
      .put(kind.value.toByte()).putDouble(sampleTime).put(0).putInt(length)
    if (payload != null) packet.put(payload)

    val result = CompletableDeferred<Unit>()
    val request = Write(packet.array(), deadline, authorize, result, Job(writers))
    if (!queue.trySend(request).isSuccess) {
      result.cancel()
      request.operation.cancel()
      throw IOException("Mirror writer unavailable")
    }
    try {
      result.await()
    } catch (failure: CancellationException) {
      if (!currentCoroutineContext().isActive) {
        request.operation.cancel()
        if (request.committed.get()) finish(request, failure, retire = true)
      }
      throw failure
    }
  }

  private suspend fun writeOne(write: Write) {
    val claimed = try {
      withContext(write.operation) { claimPacket(write) }
    } catch (failure: Exception) {
      write.result.completeExceptionally(failure)
      write.operation.cancel()
      return
    }
    if (!claimed) {
      write.result.completeExceptionally(IOException("Mirror write retired"))
      write.operation.cancel()
      return
    }
    val remaining = write.deadline - System.nanoTime()
    if (remaining <= 0) {
      finish(write, SocketTimeoutException("Mirror write expired"))
      write.operation.cancel()
      return
    }
    val timer = CoroutineScope(writers + Dispatchers.Default).launch {
      delay((remaining + 999_999) / 1_000_000)
      finish(write, SocketTimeoutException("Mirror write expired"), retire = true)
    }
    try {
      val output = try {
        endpoint.socket.getOutputStream()
      } catch (failure: IOException) {
        finish(write, failure, retire = true)
        return
      }
      withContext(write.operation) {
        ensureActive()
        endpoint.checkBorrow?.invoke()
        ensureActive()
        if (stopped) throw IOException("Mirror connection closed")
        if (System.nanoTime() - write.deadline >= 0) throw SocketTimeoutException("Mirror write expired")
        endpoint.checkOwner?.invoke()
        ensureActive()
        if (stopped) throw IOException("Mirror connection closed")
        if (System.nanoTime() - write.deadline >= 0) throw SocketTimeoutException("Mirror write expired")
        // Authorize at the closest point to the write: an owner that published
        // state for this packet only does so once every fence has passed.
        if (!write.authorize()) throw MirrorWriteRevoked()
        write.committed.set(true)
        // The stream write is the commit boundary. There is no dispatch, flush queue, or resend.
        // Packet exclusivity was claimed before every fence above was judged, and no probe
        // can start while this write owns it.
        output.write(write.packet)
      }
      finish(write)
    } catch (failure: Exception) {
      finish(write, failure, retire = write.committed.get())
    } finally {
      write.operation.complete()
      timer.cancel()
    }
  }

  /**
   * Claims packet exclusivity for [write]. A probe owns the stream while it is
   * in flight, so the claim waits for it - bounded by this write's own deadline -
   * and every fence is judged only after this returns: a rehost or a revocation
   * during the wait is seen before anything is written. False when the link or
   * the write is already retired.
   */
  private suspend fun claimPacket(write: Write): Boolean {
    while (true) {
      val waiting = synchronized(state) {
        if (stopped || !write.operation.isActive) return false
        probe ?: run {
          active = write
          return true
        }
      }
      val remaining = write.deadline - System.nanoTime()
      if (remaining <= 0) throw SocketTimeoutException("Mirror write expired")
      withTimeoutOrNull((remaining + 999_999) / 1_000_000) { waiting.await() }
        ?: throw SocketTimeoutException("Mirror write expired")
    }
  }

  private fun finish(write: Write, failure: Exception? = null, retire: Boolean = false) {
    val (outcome, disconnect) = synchronized(state) {
      // Return, deadline, and local close each get one chance to take the active request.
      if (active !== write) return
      val expired = failure == null && System.nanoTime() - write.deadline >= 0
      val disconnect = retire || expired
      active = null
      if (disconnect) stopped = true
      (if (expired) SocketTimeoutException("Mirror write expired") else failure) to disconnect
    }
    if (disconnect) stopIO()
    if (outcome == null) write.result.complete(Unit)
    else write.result.completeExceptionally(outcome)
  }

  override suspend fun close() {
    localClose.set(true)
    terminate()
    reader.cancel()
    endpoint.awaitAbort()
  }

  private fun terminate(expectedProbe: CompletableDeferred<Unit>? = null) {
    val (interrupted, probing) = synchronized(state) {
      if (stopped) return
      // A deadline retires the link only while the probe it was armed for is
      // still the one on the stream: a returned probe is not a dead link.
      if (expectedProbe != null && probe !== expectedProbe) return
      stopped = true
      val probing = probe
      probe = null
      active.also { active = null } to probing
    }
    stopIO()
    interrupted?.result?.completeExceptionally(IOException("Mirror connection closed"))
    // A writer waiting for the stream is released to see the stop, not left
    // behind a probe that may never return.
    probing?.complete(Unit)
  }

  private fun stopIO() {
    // The abort must outlive cancellation of the writer, reader, or close caller.
    CoroutineScope(Dispatchers.IO).launch { endpoint.abort() }
    queue.cancel()
    writers.cancel()
  }

  private suspend fun readPackets(): MirrorGoodbye {
    val input = DataInputStream(endpoint.socket.getInputStream())
    val headerBytes = ByteArray(HEADER_LENGTH)
    val header = ByteBuffer.wrap(headerBytes)
    val scratch = ByteArray(64 shl 10)
    while (!stopped) {
      val first = input.read()
      if (first < 0) break
      liveness.received(nowMillis())
      headerBytes[0] = first.toByte()
      readFully(input, headerBytes, 1, HEADER_LENGTH - 1)
      val length = header.getInt(10).toLong() and 0xffff_ffffL
      // Ping and pong are link control, not app traffic: the ordinary Mirror
      // link probes, so only it consumes a pong. A dedicated Terminal never
      // probes: a pong there is stray traffic and stays subject to its strict
      // ingress below.
      if (channel != MirrorLiveChannel.TERMINAL && first == MirrorWireKind.PONG.value) {
        if (length > MAX_PROBE_PAYLOAD) throw IOException("Oversized Mirror probe packet")
        val payload = ByteArray(length.toInt())
        readFully(input, payload)
        val now = nowMillis()
        liveness.pong(payload, now)?.let { rtt -> onRoundTrip?.invoke(now, rtt) }
        continue
      }
      val cap = when (first) {
        MirrorWireKind.FRAME.value -> 32 shl 20
        32 -> 12 shl 20 // clipboard
        209 -> 45 + (64 shl 10) // file transfer
        MirrorWireKind.WINDOW_ARTWORK.value -> 65_536 // one window icon: checked before any use
        MirrorWireKind.TEXT_INPUT_FOCUS.value -> MirrorTextInputFocusDecoder.MAX_BYTES
        MirrorWireKind.TERMINAL.value -> if (channel == MirrorLiveChannel.TERMINAL) {
          HomeTerminalProtocol.MAX_PAYLOAD_BYTES
        } else {
          4 shl 20
        }
        else -> 4 shl 20
      }
      if (length > cap) {
        // Artwork is optional: drain an oversized body instead of ending the
        // link, up to the ordinary packet limit.
        if (first == MirrorWireKind.WINDOW_ARTWORK.value && channel == MirrorLiveChannel.MIRROR &&
          length <= 4 shl 20
        ) {
          var remaining = length.toInt()
          while (remaining > 0) {
            val count = minOf(remaining, scratch.size)
            readFully(input, scratch, 0, count)
            remaining -= count
          }
          continue
        }
        throw IOException("Oversized Mirror packet")
      }
      if (stopped) break

      val kind = when (first) {
        MirrorWireKind.WINDOW_LIST.value -> MirrorWireKind.WINDOW_LIST
        MirrorWireKind.AUDIO.value -> MirrorWireKind.AUDIO.takeIf {
          channel == MirrorLiveChannel.MIRROR && length <= MirrorAudioWire.MAX_SOUND_BYTES
        }
        MirrorWireKind.HOST_SETTINGS.value -> MirrorWireKind.HOST_SETTINGS.takeIf {
          channel == MirrorLiveChannel.MIRROR && length <= 65536
        }
        MirrorWireKind.SCOPED_FIELD_FOCUS.value -> MirrorWireKind.SCOPED_FIELD_FOCUS.takeIf {
          channel == MirrorLiveChannel.MIRROR && length <= MirrorFieldFocus.MAX_BYTES
        }
        MirrorWireKind.GOODBYE.value -> MirrorWireKind.GOODBYE
        // Identity and settings are general metadata, never this Terminal
        // link's traffic: the dedicated host returns before sending them.
        MirrorWireKind.PARAMETER_SETS.value ->
          MirrorWireKind.PARAMETER_SETS.takeIf { channel == MirrorLiveChannel.MIRROR }
        MirrorWireKind.FRAME.value -> MirrorWireKind.FRAME.takeIf { channel == MirrorLiveChannel.MIRROR }
        MirrorWireKind.WINDOW_ARTWORK.value ->
          MirrorWireKind.WINDOW_ARTWORK.takeIf { channel == MirrorLiveChannel.MIRROR }
        // The Mac's text focus belongs to the ordinary Mirror link; the
        // Terminal and Files links never read it.
        MirrorWireKind.TEXT_INPUT_FOCUS.value ->
          MirrorWireKind.TEXT_INPUT_FOCUS.takeIf { channel == MirrorLiveChannel.MIRROR }
        // The Mac's cursor image: a hardware pointer over the picture draws it.
        MirrorWireKind.CURSOR_SHAPE.value ->
          MirrorWireKind.CURSOR_SHAPE.takeIf { channel == MirrorLiveChannel.MIRROR }
        // The installed catalog and one open answer; the session validates both.
        MirrorWireKind.WINDOW_PICKER.value ->
          MirrorWireKind.WINDOW_PICKER.takeIf { channel == MirrorLiveChannel.MIRROR }
        MirrorWireKind.TERMINAL.value ->
          MirrorWireKind.TERMINAL.takeIf { channel == MirrorLiveChannel.TERMINAL }
        MirrorWireKind.FILE.value ->
          MirrorWireKind.FILE.takeIf { channel == MirrorLiveChannel.FILES }
        else -> null
      }
      // Only the ordinary Mirror link drains what it does not use. A dedicated
      // Terminal must never receive picture, input, control or unknown traffic.
      if (channel == MirrorLiveChannel.TERMINAL && kind == null) {
        throw IOException("Unexpected Terminal packet")
      }
      val media = kind == MirrorWireKind.PARAMETER_SETS || kind == MirrorWireKind.FRAME
      val ingress = if (media) pictureSink?.capture?.invoke(owner)?.takeIf { it.grant.owner == owner } else null
      if (kind == null || (media && ingress == null)) {
        // The focus lane is bound by payload shape, not by a number: a host
        // kind this build does not know yet still reaches it when the message
        // names itself with `type`. Only a small Mirror payload is inspected,
        // and only for a truly unknown kind: 209 and 210 keep their channels.
        if (kind == null && MirrorFocusRouting.admitsPayloadShape(
            first, length, channel == MirrorLiveChannel.MIRROR,
          )
        ) {
          val payload = ByteArray(length.toInt())
          readFully(input, payload)
          if (!stopped && MirrorTextInputFocusDecoder.decode(payload) != null) {
            onMessage(
              MirrorInbound(owner, MirrorWireKind.SCOPED_FIELD_FOCUS, payload, headerBytes[9] == 1.toByte()),
            )
          }
          continue
        }
        var remaining = length.toInt()
        while (remaining > 0) {
          val count = minOf(remaining, scratch.size)
          readFully(input, scratch, 0, count)
          remaining -= count
        }
        continue
      }

      val payload = ByteArray(length.toInt())
      readFully(input, payload)
      currentCoroutineContext().ensureActive()
      if (stopped) break
      if (kind == MirrorWireKind.GOODBYE) {
        return decodeGoodbye(payload)
      }
      val inbound = MirrorInbound(owner, kind, payload, headerBytes[9] == 1.toByte())
      if (ingress != null) pictureSink?.accept?.invoke(MirrorLivePicture(ingress, inbound))
      else onMessage(inbound)
    }
    return MirrorGoodbye(null, false, transportLost = true)
  }

  /**
   * Reads exactly `count` bytes in bounded pieces. Every piece stamps
   * liveness: one large frame on a slow path is progress, not silence, and a
   * read that only returned on the whole frame would hide that.
   */
  private fun readFully(
    input: DataInputStream, buffer: ByteArray, offset: Int = 0, count: Int = buffer.size,
  ) {
    var done = offset
    val end = offset + count
    while (done < end) {
      val read = input.read(buffer, done, end - done)
      if (read < 0) throw IOException("Mirror connection ended")
      if (read > 0) liveness.received(nowMillis())
      done += read
    }
  }

  private fun decodeGoodbye(payload: ByteArray): MirrorGoodbye {
    val neutral = MirrorGoodbye(null, false)
    val goodbye = runCatching {
      val text = payload.toString(Charsets.UTF_8)
      require(TerminalJson.depthWithin(text))
      JSONObject(text)
    }.getOrNull() ?: return neutral
    val message = goodbye.opt("message").takeUnless { it == JSONObject.NULL }
    val reconnect = goodbye.opt("reconnect").takeUnless { it == JSONObject.NULL }
    if (goodbye.opt("reason") !is String || (message != null && message !is String) ||
      (reconnect != null && reconnect !is Boolean)
    ) return neutral
    val reason = goodbye.opt("reason")
    return MirrorGoodbye(message as? String, reconnect == true && reason != "windowClosed",
      removed = reason == "removed", windowClosed = reason == "windowClosed", hostReason = reason as String)
  }

  private companion object {
    const val HEADER_LENGTH = 14
    const val MAX_CLIENT_PAYLOAD = 1 shl 20
    const val MAX_PROBE_PAYLOAD = 64
  }
}

/** A write rejected by its authorization fence before anything reached the socket. */
internal class MirrorWriteRevoked : IOException("Mirror write authorization ended")
