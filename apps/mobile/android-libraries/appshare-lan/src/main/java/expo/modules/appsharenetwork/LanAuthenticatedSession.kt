package expo.modules.appsharenetwork

import expo.modules.appsharenetwork.LanSessionOpenError.Reason
import sill.protocol.DeviceIdentity
import sill.protocol.MacId
import sill.protocol.LanTlsConstants
import sill.protocol.Spki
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
internal class LanAuthenticatedSession internal constructor(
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

  /** The Mac's P-256 key fingerprint, as the pinned TLS session proved it. */
  fun peerFingerprint(): ByteArray? = try {
    (socket.session.peerCertificates.firstOrNull() as? java.security.cert.X509Certificate)
      ?.let { Spki.fromCertificate(it.encoded) }?.let(Spki::fingerprint)
  } catch (_: Exception) {
    null
  }

  override fun close() = release()
}

internal interface LanSessionRoute {
  val endpoint: InetSocketAddress
  fun bind(socket: Socket)
  fun isCurrent(source: InetAddress? = null): Boolean

  /** Observed facts for the Settings projection; no address is ever a name or port. */
  val path: HomePathFacts get() = HomePathFacts.UNKNOWN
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
  private val selected: LanOwner?,
  private val isCurrent: () -> Boolean,
  private val identityIfPresent: () -> DeviceIdentity?,
  private val schedule: DeadlineScheduler = DeadlineScheduler.default,
  private val observeRevocation: ((() -> Unit) -> (() -> Unit)?)? = null,
  beforeRawAbort: () -> Unit = {},
  private val pairingPin: ByteArray? = null,
  /** The typed code's first dial: a pairing TLS session with no pin yet. */
  private val pairingUnpinned: Boolean = false,
  private val pairingDeadline: Long? = null,
) : AutoCloseable {
  private companion object {
    // An abort may wait for the socket provider. Keep that work and joins off
    // the shared deadline thread and off other attempts' abort workers.
    val expirationAborts = Executors.newCachedThreadPool { work ->
      Thread(work, "appshare-lan-abort").apply { isDaemon = true }
    }
  }

  private val lock = Any()
  private val raw = LanTcpSocket({ source -> checkCurrent(source) }, beforeRawAbort)
  private val aborted = CompletableFuture<Unit>()
  private var started = false
  private var stopped: Reason? = null
  private var tlsSocket: SSLSocket? = null
  private var ready = false
  private var unobserve: (() -> Unit)? = null

  /** Observed route facts for the path projection; meaningful once the route is bound. */
  val path: HomePathFacts get() = route.path

  fun open(): LanAuthenticatedSession {
    synchronized(lock) {
      check(!started)
      started = true
    }
    check((selected == null) == (pairingPin != null || pairingUnpinned))
    val now = System.nanoTime()
    val budget = minOf(TimeUnit.MILLISECONDS.toNanos(LanTlsConstants.DIAL_TIMEOUT_MS.toLong()),
      pairingDeadline?.minus(now) ?: Long.MAX_VALUE)
    if (budget <= 0) throw LanSessionOpenError(Reason.TIMEOUT)
    val deadline = now + budget
    val timer = schedule.schedule((budget + 999_999) / 1_000_000, ::expire)
    try {
      observeRevocation?.let { observe ->
        val cleanup = observe {
          val closing = claimAbort(Reason.STALE)
          if (closing != null) expirationAborts.execute { abort(closing) }
        } ?: throw LanSessionOpenError(Reason.STALE)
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
      // Reads stay unbounded because an idle Mirror link is healthy; bounded
      // keepalive is what errors a peer that silently stops answering.
      LanKeepalive.enable(raw)
      raw.connect(route.endpoint, timeoutMs)
      val handshakeBudget = deadline - System.nanoTime()
      if (handshakeBudget <= 0) throw LanSessionOpenError(Reason.TIMEOUT)
      raw.soTimeout = TimeUnit.NANOSECONDS.toMillis(handshakeBudget).toInt().coerceAtLeast(1)
      val tls = LanPinnedTls.handshake(raw, identity, pairingPin ?: selected?.fingerprint, selected == null)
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
    if (selected == null) (pairingUnpinned || pairingPin?.size == 32) && isCurrent() else
    selected.isCurrent && selected.fingerprint.size == 32 && selected.recognitionKey.size == 32 &&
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
