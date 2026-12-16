package expo.modules.appsharenetwork

import sill.protocol.DeviceIdentity
import sill.protocol.EmbeddedIds
import sill.protocol.LoopbackDial
import sill.protocol.NetBridge
import sill.protocol.NetError
import sill.protocol.Tls
import java.net.Socket
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean

/** A live `appshare/1` socket to one authenticated Mac, released exactly once. */
class DialedSession internal constructor(
  val socket: Socket,
  private val onRelease: () -> Unit,
) : AutoCloseable {
  private val released = AtomicBoolean(false)

  fun release() {
    if (released.compareAndSet(false, true)) onRelease()
  }

  override fun close() = release()
}

/**
 * The one seam Mirror uses: a TLS `appshare/1` connection to a saved Mac,
 * pinned to the fingerprint saved at pairing, over a fresh engine bridge.
 *
 * Reads an existing device identity only: a missing key (a restore from
 * backup) is `identity-unavailable`, never a newly minted key. One attempt is
 * active per peer; a newer dial for the same peer cancels the older pending
 * one, and a stop/logout/reset cancels all. The engine dial is bounded by this
 * attempt's deadline, so a replacement never waits on an unbounded
 * `Future.get`. The bridge proof, the Mac pin and the socket never cross into
 * JavaScript. The caller owns the returned session and must release it.
 */
class SessionDialer(
  private val store: PairedMacs,
  private val identity: () -> DeviceIdentity?,
  private val engine: PairingEngine,
  private val schedule: DeadlineScheduler = DeadlineScheduler.default,
  private val deadlineMs: Long = DIAL_DEADLINE_MS,
  private val now: () -> Long = System::currentTimeMillis,
) {
  private val pending = ConcurrentHashMap<String, DialAttempt>()

  fun dial(peer: String): DialedSession {
    val mac = store.find(peer) ?: throw NetError("not-paired")
    val node = mac.nodeID?.takeIf { EmbeddedIds.isStable(it) } ?: throw NetError("no-path")
    val device = identity() ?: throw NetError("identity-unavailable")
    return open(
      key = peer,
      node = node,
      pin = mac.fingerprint,
      device = device,
      deadlineAt = now() + deadlineMs,
      handshakeMs = Tls.EMBEDDED_HANDSHAKE_MS.toLong(),
    )
  }

  /**
   * One paired dial using the exact captured Home owner's [pin] and the
   * current saved [device] key. It shares [pending] with [dial], so Stop and
   * Sign Out cancel it and a newer attempt for the same peer replaces it.
   * [onAttempt] receives an idempotent cancel handle before any blocking
   * work; once established it is inert because the session owns release.
   */
  internal fun dialPaired(
    peer: String,
    pin: ByteArray,
    device: DeviceIdentity,
    remainingMs: Long,
    isCurrent: () -> Boolean,
    onAttempt: (AutoCloseable) -> Unit,
  ): DialedSession {
    if (!EmbeddedIds.isStable(peer)) throw NetError("no-path")
    val left = minOf(remainingMs, deadlineMs).coerceAtLeast(1)
    return open(
      key = peer,
      node = peer,
      pin = pin,
      device = device,
      deadlineAt = now() + left,
      handshakeMs = minOf(Tls.EMBEDDED_HANDSHAKE_MS.toLong(), left),
      isCurrent = isCurrent,
      onAttempt = onAttempt,
      settleOnRelease = true,
    )
  }

  private fun open(
    key: String,
    node: String,
    pin: ByteArray,
    device: DeviceIdentity,
    deadlineAt: Long,
    handshakeMs: Long,
    isCurrent: () -> Boolean = { true },
    onAttempt: (AutoCloseable) -> Unit = { _ -> },
    settleOnRelease: Boolean = false,
  ): DialedSession {
    val attempt = DialAttempt(deadlineAt)
    pending.put(key, attempt)?.cancel()
    attempt.deadline = schedule.schedule((deadlineAt - now()).coerceAtLeast(1)) {
      attempt.deadlineReached()
    }
    try {
      onAttempt(AutoCloseable { if (pending.remove(key, attempt)) attempt.cancel() })
      if (attempt.cancelled.get()) throw NetError("cancelled")
      attempt.checkCurrent(isCurrent)
      val remaining = (attempt.deadlineAt - now()).coerceAtLeast(1)
      val dialed = if (settleOnRelease) engine.dial(node, remaining, attempt.settlement)
        else engine.dial(node, remaining)
      val bridge = dialed ?: throw NetError(if (attempt.timedOut.get()) "timeout" else "no-path")
      attempt.attachBridge(bridge)
      attempt.checkCurrent(isCurrent)
      val raw = LoopbackDial.open(bridge.port, bridge.proof, handshakeMs.toInt())
      attempt.attachSocket(raw)
      val connection = Tls.handshake(raw, device, Tls.SESSION_ALPN, pin, handshakeMs.toInt())
      attempt.replaceSocket(connection.socket)
      attempt.checkCurrent(isCurrent)
      // Claim the slot before going live: a newer dial that already replaced
      // this attempt must not receive a socket that attempt will close.
      if (!pending.remove(key, attempt)) {
        attempt.release()
        throw NetError("cancelled")
      }
      attempt.established()
      return DialedSession(connection.socket) { attempt.release() }
    } catch (error: Exception) {
      pending.remove(key, attempt)
      attempt.release()
      throw when {
        attempt.timedOut.get() -> NetError("timeout")
        attempt.cancelled.get() -> NetError("cancelled")
        else -> error
      }
    }
  }

  /** Cancels every pending dial (engine stop, logout or pairing reset). */
  fun cancelPending() {
    for (attempt in pending.values) attempt.cancel()
    pending.clear()
  }

  /**
   * One dial's resources. Every attach re-checks the released flag under the
   * lock, so a deadline that fired during a blocking step cannot leak the
   * bridge or the socket that arrived afterwards.
   */
  private inner class DialAttempt(val deadlineAt: Long) {
    private val lock = Any()
    val cancelled = AtomicBoolean(false)
    val timedOut = AtomicBoolean(false)
    val settlement = CompletableFuture<Unit>()
    private val released = AtomicBoolean(false)
    private var socket: Socket? = null
    private var bridge: NetBridge? = null

    @Volatile
    var deadline: AutoCloseable? = null

    fun checkCurrent(isCurrent: () -> Boolean) {
      if (!isCurrent()) {
        cancel()
        throw NetError("cancelled")
      }
    }

    fun attachBridge(next: NetBridge) {
      synchronized(lock) {
        if (released.get()) {
          next.wipe()
          engine.release(next.handle)
          throw NetError("cancelled")
        }
        bridge = next
      }
    }

    fun attachSocket(next: Socket) {
      synchronized(lock) {
        if (released.get()) {
          try { next.close() } catch (_: Exception) {}
          throw NetError("cancelled")
        }
        socket = next
      }
    }

    /** The TLS socket wraps the same connection; the raw handle is not closed here. */
    fun replaceSocket(next: Socket) {
      synchronized(lock) {
        if (released.get()) {
          try { next.close() } catch (_: Exception) {}
          throw NetError("cancelled")
        }
        socket = next
      }
    }

    /** The session is live: the deadline no longer applies and nothing may cancel it. */
    fun established() {
      synchronized(lock) {
        if (released.get()) throw NetError("cancelled")
        deadline?.close()
        deadline = null
      }
    }

    fun deadlineReached() {
      timedOut.set(true)
      cancel()
    }

    fun cancel() {
      cancelled.set(true)
      release()
    }

    fun release() {
      if (!released.compareAndSet(false, true)) return
      settlement.complete(Unit)
      synchronized(lock) {
        deadline?.close()
        deadline = null
        try { socket?.close() } catch (_: Exception) {}
        socket = null
        bridge?.let { held ->
          held.wipe()
          engine.release(held.handle)
        }
        bridge = null
      }
    }
  }

  companion object {
    /** Whole-dial bound: bridge wait plus TLS, shorter than the person's patience. */
    const val DIAL_DEADLINE_MS = 40_000L
  }
}
