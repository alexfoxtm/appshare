package expo.modules.appsharenetwork

import expo.modules.appsharenetwork.LanSessionOpenError.Reason
import sill.protocol.Crypto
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
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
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

/** Create once, open off the UI thread, and close to cancel pending TLS or a live session. */
internal class LanSessionAttempt(
  private val route: LanSessionRoute,
  selected: PairedMac,
  private val readSaved: () -> PairedMac?,
  private val isCurrent: () -> Boolean,
  private val identityIfPresent: () -> DeviceIdentity?,
  private val schedule: DeadlineScheduler = DeadlineScheduler.default,
  private val observeRevocation: ((() -> Unit) -> (() -> Unit)?)? = null,
) : AutoCloseable {
  private val selected = selected.copy(
    fingerprint = selected.fingerprint.copyOf(),
    recognitionKey = selected.recognitionKey?.copyOf(),
  )
  private val lock = Any()
  private val raw = LanTcpSocket { source -> checkCurrent(source) }
  private var started = false
  private var stopped: Reason? = null
  private var tlsSocket: SSLSocket? = null
  private var ready = false
  private var unobserve: (() -> Unit)? = null

  fun open(): LanAuthenticatedSession {
    synchronized(lock) {
      check(!started)
      started = true
      stopped?.let { throw LanSessionOpenError(it) }
    }
    val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(Tls.DIAL_TIMEOUT_MS.toLong())
    val timer = schedule.schedule(Tls.DIAL_TIMEOUT_MS.toLong()) {
      stop(Reason.TIMEOUT, pendingOnly = true)
    }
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

  private fun stop(reason: Reason, pendingOnly: Boolean = false) {
    val (socket, cleanup) = synchronized(lock) {
      if (stopped != null || (pendingOnly && ready)) return
      stopped = reason
      val detached = tlsSocket to unobserve
      tlsSocket = null
      unobserve = null
      detached
    }
    cleanup?.invoke()
    closeQuietly(raw)
    socket?.let(::closeQuietly)
  }

  private fun checkCurrent(source: InetAddress? = null) {
    synchronized(lock) { stopped?.let { throw LanSessionOpenError(it) } }
    if (!currentOwner()) throw LanSessionOpenError(Reason.STALE)
    if (!route.isCurrent(source)) throw LanSessionOpenError(Reason.NO_PATH)
    synchronized(lock) { stopped?.let { throw LanSessionOpenError(it) } }
  }

  private fun currentOwner(): Boolean {
    if (!isCurrent() || selected.fingerprint.size != 32 || selected.recognitionKey?.size != 32 ||
      selected.macID != MacId.make(selected.fingerprint)) return false
    val current = readSaved() ?: return false
    return selected.exactlyMatches(current) && isCurrent()
  }

  private class LanTcpSocket(private val checkRoute: (InetAddress) -> Unit) : Socket(Proxy.NO_PROXY) {
    private val closedOnce = AtomicBoolean()

    override fun connect(endpoint: SocketAddress, timeout: Int) {
      super.connect(endpoint, timeout)
      checkRoute(localAddress)
    }

    override fun close() {
      if (closedOnce.compareAndSet(false, true)) super.close()
    }
  }

  private fun closeQuietly(socket: Socket) {
    try { socket.close() } catch (_: IOException) {}
  }
}


// PairedMac.equals compares the short Mac ID only.
internal fun PairedMac.exactlyMatches(other: PairedMac): Boolean =
  macID == other.macID && nodeID == other.nodeID && name == other.name &&
    lastHost == other.lastHost && lastPort == other.lastPort &&
    Crypto.equal(fingerprint, other.fingerprint) && recognitionKey.contentEquals(other.recognitionKey)
