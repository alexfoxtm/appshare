package expo.modules.appsharenetwork

import expo.modules.appsharenetwork.LanSessionOpenError.Reason
import sill.protocol.DeviceIdentity
import sill.protocol.MacId
import sill.protocol.PairedMac
import sill.protocol.Tls
import java.io.IOException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.Socket
import java.net.SocketAddress
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import javax.net.ssl.SSLSocket

/** The native frame adapter owns this handle and closes it when authorization ends. */
class LanAuthenticatedSession internal constructor(
  private val socket: SSLSocket,
  private val isCurrent: () -> Boolean,
  private val release: () -> Unit,
) : AutoCloseable {
  /** Recheck the exact route and paired owner before borrowing the TLS socket. */
  fun socketIfCurrent(): Socket? {
    val current = try { !socket.isClosed && isCurrent() } catch (_: Exception) { false }
    if (current) return socket
    close()
    return null
  }

  override fun close() = release()
}

internal interface LanSessionRoute {
  val endpoint: InetSocketAddress
  fun bind(socket: Socket)
  fun isCurrent(source: InetAddress? = null): Boolean
}

internal class LanSessionOpenError(val reason: Reason) : IOException(reason.name) {
  enum class Reason { STALE, NO_PATH, IDENTITY_UNAVAILABLE, TIMEOUT, CANCELLED, PIN, ALPN, TRANSPORT }
}

/**
 * Open off the UI thread. The deadline aborts transport even when synchronous
 * authorization or identity callbacks are held. The caller must bound those
 * callbacks if it needs a wall-clock bound on open's return.
 */
internal class LanSessionAttempt(
  private val route: LanSessionRoute,
  selected: PairedMac,
  private val isCurrent: () -> Boolean,
  private val identityIfPresent: () -> DeviceIdentity?,
  private val schedule: DeadlineScheduler = DeadlineScheduler.default,
  private val observeRevocation: ((() -> Unit) -> (() -> Unit)?)? = null,
  beforeRawAbort: () -> Unit = {},
) : AutoCloseable {
  private companion object {
    // An abort may wait for the socket provider. Keep that work and joins off
    // the shared deadline thread and off other attempts' abort workers.
    val expirationAborts = Executors.newCachedThreadPool { work ->
      Thread(work, "appshare-lan-abort").apply { isDaemon = true }
    }
  }

  private val selected = selected.copy(
    fingerprint = selected.fingerprint.copyOf(),
    recognitionKey = selected.recognitionKey?.copyOf(),
  )
  private val lock = Any()
  private val raw = LanTcpSocket({ source -> checkCurrent(source) }, beforeRawAbort)
  private val aborted = CompletableFuture<Unit>()
  private var started = false
  private var stopped: Reason? = null
  private var tlsSocket: SSLSocket? = null
  private var ready = false
  private var unobserve: (() -> Unit)? = null

  fun open(): LanAuthenticatedSession {
    synchronized(lock) {
      check(!started)
      started = true
    }
    val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(Tls.DIAL_TIMEOUT_MS.toLong())
    val timer = schedule.schedule(Tls.DIAL_TIMEOUT_MS.toLong(), ::expire)
    try {
      observeRevocation?.let { observe ->
        val cleanup = observe { stop(Reason.STALE) } ?: throw LanSessionOpenError(Reason.STALE)
        val attached = synchronized(lock) {
          if (stopped == null) {
            unobserve = cleanup
            true
          } else false
        }
        if (!attached) cleanup()
      }
      checkCurrent()
      val identity = identityIfPresent() ?: throw LanSessionOpenError(Reason.IDENTITY_UNAVAILABLE)
      checkCurrent()
      route.bind(raw)
      checkCurrent()
      val remaining = deadline - System.nanoTime()
      if (remaining <= 0) throw LanSessionOpenError(Reason.TIMEOUT)
      val timeoutMs = TimeUnit.NANOSECONDS.toMillis(remaining).toInt().coerceAtLeast(1)
      raw.setSoLinger(false, 0)
      raw.tcpNoDelay = true
      raw.connect(route.endpoint, timeoutMs)
      val handshakeBudget = deadline - System.nanoTime()
      if (handshakeBudget <= 0) throw LanSessionOpenError(Reason.TIMEOUT)
      raw.soTimeout = TimeUnit.NANOSECONDS.toMillis(handshakeBudget).toInt().coerceAtLeast(1)
      val tls = LanPinnedTls.handshake(raw, identity, selected.fingerprint)
      val alreadyStopped = synchronized(lock) {
        stopped.also { if (it == null) tlsSocket = tls }
      }
      if (alreadyStopped != null) {
        closeQuietly(raw)
        closeQuietly(tls)
        throw LanSessionOpenError(alreadyStopped)
      }

      val session = LanAuthenticatedSession(tls, {
        synchronized(lock) { stopped == null } && currentOwner() && route.isCurrent(tls.localAddress) &&
          synchronized(lock) { stopped == null }
      }, ::close)
      checkCurrent(tls.localAddress)
      synchronized(lock) {
        stopped?.let { throw LanSessionOpenError(it) }
        if (deadline - System.nanoTime() <= 0) throw LanSessionOpenError(Reason.TIMEOUT)
        ready = true
      }
      return session
    } catch (error: Exception) {
      val reason = when (error) {
        is LanSessionOpenError -> error.reason
        else -> Reason.TRANSPORT
      }
      stop(reason)
      throw LanSessionOpenError(synchronized(lock) { stopped ?: reason })
    } finally {
      timer.close()
    }
  }

  override fun close() = stop(Reason.CANCELLED)

  private data class Abort(val tls: SSLSocket?, val unobserve: (() -> Unit)?)

  private fun claimAbort(reason: Reason, pendingOnly: Boolean = false): Abort? = synchronized(lock) {
    if (stopped != null || (pendingOnly && ready)) return@synchronized null
    stopped = reason
    Abort(tlsSocket, unobserve).also {
      tlsSocket = null
      unobserve = null
    }
  }

  private fun expire() {
    val owned = claimAbort(Reason.TIMEOUT, pendingOnly = true) ?: return
    expirationAborts.execute { abort(owned) }
  }

  private fun stop(reason: Reason) {
    val owned = claimAbort(reason)
    if (owned == null) aborted.join() else abort(owned)
  }

  private fun abort(closing: Abort) {
    val (socket, cleanup) = closing
    try {
      closeQuietly(raw)
      socket?.let(::closeQuietly)
    } finally {
      try { cleanup?.invoke() } finally { aborted.complete(Unit) }
    }
  }

  private fun checkCurrent(source: InetAddress? = null) {
    synchronized(lock) { stopped?.let { throw LanSessionOpenError(it) } }
    if (!currentOwner()) throw LanSessionOpenError(Reason.STALE)
    if (!route.isCurrent(source)) throw LanSessionOpenError(Reason.NO_PATH)
    synchronized(lock) { stopped?.let { throw LanSessionOpenError(it) } }
  }

  private fun currentOwner(): Boolean =
    selected.fingerprint.size == 32 && selected.recognitionKey?.size == 32 &&
      selected.macID == MacId.make(selected.fingerprint) && isCurrent()

  private class LanTcpSocket(
    private val checkRoute: (InetAddress) -> Unit,
    private val beforeAbort: () -> Unit,
  ) : Socket(Proxy.NO_PROXY) {
    private var closedOnce = false

    override fun connect(endpoint: SocketAddress, timeout: Int) {
      super.connect(endpoint, timeout)
      checkRoute(localAddress)
    }

    @Synchronized
    override fun close() {
      if (closedOnce) return
      closedOnce = true
      try { beforeAbort() } finally { super.close() }
    }
  }

  private fun closeQuietly(socket: Socket) {
    try { socket.close() } catch (_: IOException) {}
  }
}
