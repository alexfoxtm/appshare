package expo.modules.appsharenetwork

import sill.protocol.DeviceIdentity
import sill.protocol.EmbeddedIds
import sill.protocol.LoopbackDial
import sill.protocol.NetBridge
import sill.protocol.NetError
import sill.protocol.Tls
import java.net.Socket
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

    val attempt = DialAttempt()
    pending.put(peer, attempt)?.cancel()
    attempt.deadline = schedule.schedule(deadlineMs) { attempt.deadlineReached() }
    try {
      val remaining = (attempt.deadlineAt - now()).coerceAtLeast(1)
      val bridge = engine.dial(node, remaining)
        ?: throw NetError(if (attempt.timedOut.get()) "timeout" else "no-path")
      attempt.attachBridge(bridge)
      val raw = LoopbackDial.open(bridge.port, bridge.proof, Tls.EMBEDDED_HANDSHAKE_MS)
      attempt.attachSocket(raw)
      val connection = Tls.handshake(
        raw,
        device,
        Tls.SESSION_ALPN,
        mac.fingerprint,
        Tls.EMBEDDED_HANDSHAKE_MS,
      )
      attempt.replaceSocket(connection.socket)
      // Claim the slot before going live: a newer dial that already replaced
      // this attempt must not receive a socket that attempt will close.
      if (!pending.remove(peer, attempt)) {
        attempt.release()
        throw NetError("cancelled")
      }
      attempt.established()
      return DialedSession(connection.socket) { attempt.release() }
    } catch (error: Exception) {
      pending.remove(peer, attempt)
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
  private inner class DialAttempt {
    private val lock = Any()
    val cancelled = AtomicBoolean(false)
    val timedOut = AtomicBoolean(false)
    private val released = AtomicBoolean(false)
    val deadlineAt: Long = now() + deadlineMs
    private var socket: Socket? = null
    private var bridge: NetBridge? = null

    @Volatile
    var deadline: AutoCloseable? = null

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
