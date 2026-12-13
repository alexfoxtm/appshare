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
import org.json.JSONObject

/** What one link may carry. A Terminal link never admits picture or input kinds. */
internal enum class MirrorLiveChannel { MIRROR, TERMINAL }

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
) {
  init {
    require(!terminal || mirrorControlConsent == null)
    require(mirrorControlConsent == null || mirrorControlConsent == MirrorControlConsent.VERSION)
    require(singleWindow == 1 || singleWindow == 2)
  }

  fun payload(): ByteArray = JSONObject().apply {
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
        val socket = MirrorLiveSocket(
          connection, owner, writeTimeoutMillis, pictureSink, onMessage, onClose, channel,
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

private fun deadlineAfter(millis: Long): Long = System.nanoTime() + millis * 1_000_000

private class MirrorLiveSocket(
  private val endpoint: MirrorAuthenticatedSocket,
  private val owner: Int,
  private val writeTimeoutMillis: Long,
  private val pictureSink: MirrorLivePictureSink?,
  private val onMessage: suspend (MirrorInbound) -> Unit,
  private val onClose: suspend (MirrorGoodbye) -> Unit,
  private val channel: MirrorLiveChannel,
) : MirrorLink {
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
  private val localClose = AtomicBoolean()
  private val writers = SupervisorJob()
  private val reader = SupervisorJob()
  private val queue = Channel<Write>(capacity = 1, onUndeliveredElement = { write ->
    write.result.completeExceptionally(IOException("Mirror connection closed"))
  })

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
  }

  suspend fun sendHello(payload: ByteArray, deadline: Long) {
    write(MirrorWireKind.HELLO, payload, deadline) { true }
  }

  override suspend fun send(kind: MirrorWireKind, payload: ByteArray?, authorize: suspend () -> Boolean) {
    sendBefore(kind, payload, deadlineAfter(writeTimeoutMillis), authorize)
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
    // The absolute handshake deadline can only tighten the ordinary write bound.
    write(kind, payload, minOf(deadline, deadlineAfter(writeTimeoutMillis)), authorize)
  }

  private suspend fun write(
    kind: MirrorWireKind, payload: ByteArray?, deadline: Long, authorize: suspend () -> Boolean,
  ) {
    currentCoroutineContext().ensureActive()
    if (stopped) throw IOException("Mirror connection closed")
    val length = payload?.size ?: 0
    require(length <= MAX_CLIENT_PAYLOAD)
    val packet = ByteBuffer.allocate(HEADER_LENGTH + length)
      .put(kind.value.toByte()).putLong(0).put(0).putInt(length)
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
    val admitted = synchronized(state) {
      if (stopped || !write.operation.isActive) false
      else {
        active = write
        true
      }
    }
    if (!admitted) {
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

  private fun terminate() {
    val interrupted = synchronized(state) {
      if (stopped) return
      stopped = true
      active.also { active = null }
    }
    stopIO()
    interrupted?.result?.completeExceptionally(IOException("Mirror connection closed"))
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
      headerBytes[0] = first.toByte()
      input.readFully(headerBytes, 1, HEADER_LENGTH - 1)
      val length = header.getInt(10).toLong() and 0xffff_ffffL
      val cap = when (first) {
        MirrorWireKind.FRAME.value -> 32 shl 20
        32 -> 12 shl 20 // clipboard
        209 -> 45 + (64 shl 10) // file transfer
        MirrorWireKind.TERMINAL.value -> if (channel == MirrorLiveChannel.TERMINAL) {
          HomeTerminalProtocol.MAX_PAYLOAD_BYTES
        } else {
          4 shl 20
        }
        else -> 4 shl 20
      }
      if (length > cap) throw IOException("Oversized Mirror packet")
      if (stopped) break

      val kind = when (first) {
        MirrorWireKind.WINDOW_LIST.value -> MirrorWireKind.WINDOW_LIST
        MirrorWireKind.GOODBYE.value -> MirrorWireKind.GOODBYE
        // Identity and settings are general metadata, never this Terminal
        // link's traffic: the dedicated host returns before sending them.
        MirrorWireKind.PARAMETER_SETS.value ->
          MirrorWireKind.PARAMETER_SETS.takeIf { channel == MirrorLiveChannel.MIRROR }
        MirrorWireKind.FRAME.value -> MirrorWireKind.FRAME.takeIf { channel == MirrorLiveChannel.MIRROR }
        MirrorWireKind.TERMINAL.value ->
          MirrorWireKind.TERMINAL.takeIf { channel == MirrorLiveChannel.TERMINAL }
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
        var remaining = length.toInt()
        while (remaining > 0) {
          val count = minOf(remaining, scratch.size)
          input.readFully(scratch, 0, count)
          remaining -= count
        }
        continue
      }

      val payload = ByteArray(length.toInt())
      input.readFully(payload)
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

  private fun decodeGoodbye(payload: ByteArray): MirrorGoodbye {
    val neutral = MirrorGoodbye(null, false)
    val goodbye = runCatching { JSONObject(payload.toString(Charsets.UTF_8)) }.getOrNull() ?: return neutral
    val message = goodbye.opt("message").takeUnless { it == JSONObject.NULL }
    val reconnect = goodbye.opt("reconnect").takeUnless { it == JSONObject.NULL }
    if (goodbye.opt("reason") !is String || (message != null && message !is String) ||
      (reconnect != null && reconnect !is Boolean)
    ) return neutral
    return MirrorGoodbye(message as? String, reconnect == true, goodbye.opt("reason") == "removed")
  }

  private companion object {
    const val HEADER_LENGTH = 14
    const val MAX_CLIENT_PAYLOAD = 1 shl 20
  }
}

/** A write rejected by its authorization fence before anything reached the socket. */
internal class MirrorWriteRevoked : IOException("Mirror write authorization ended")
