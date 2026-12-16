package expo.modules.appsharenetwork

import expo.modules.appsharenetwork.HomePairedFallback.PairedSession
import sill.protocol.DeviceIdentity
import sill.protocol.EmbeddedIds
import java.net.Socket
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * The embedded-network fallback for a saved Home Mac.
 *
 * It observes the running engine only: no sign-in, no start, no key creation
 * and no separate saved-Mac store. A peer is chosen by completing native TLS
 * pinned to the exact captured Home owner with the current saved device key
 * and ALPN `appshare/1`; its name, address and being the only peer are never
 * authority. The verified socket goes back to HomeMirrorRoute, which sends the
 * one existing Hello for Mirror or Terminal.
 */
internal class HomePairedRoute(
  private val engine: PairingEngine,
  private val dialer: SessionDialer,
  private val currentGeneration: () -> Long,
  private val nowNanos: () -> Long = System::nanoTime,
) : HomePairedFallback {
  override val generation: Long get() = currentGeneration()
  override val running: Boolean get() = runCatching { engine.status().state == "running" }.getOrDefault(false)

  override fun begin(
    owner: LanOwner,
    pin: ByteArray,
    nodeID: String?,
    identity: DeviceIdentity,
    deadlineNanos: Long,
    isCurrent: () -> Boolean,
  ): HomePairedFallback.Attempt =
    Attempt(owner, pin.copyOf(), nodeID, identity, deadlineNanos, isCurrent)

  private inner class Attempt(
    private val owner: LanOwner,
    private val pin: ByteArray,
    private val nodeID: String?,
    private val identity: DeviceIdentity,
    private val deadlineNanos: Long,
    private val isCurrent: () -> Boolean,
  ) : HomePairedFallback.Attempt {
    private val cancel = AtomicReference<AutoCloseable?>()
    @Volatile private var closed = false

    override fun open(): PairedSession? {
      if (pin.size != 32 || !owner.isCurrent) return null
      val status = try { engine.status() } catch (_: Exception) { return null }
      if (status.state != "running") return null
      val online = status.peers.filter { it.online && EmbeddedIds.isStable(it.id) }.distinctBy { it.id }
      // The saved peer goes first, but only as a hint: a stale or rotated
      // node must fall back to the bounded search, and every candidate is
      // still authenticated by the pin.
      val hint = nodeID?.let { id -> online.firstOrNull { it.id == id } }
      val candidates = (listOfNotNull(hint) + online.filter { it.id != hint?.id }).take(MAX_PEERS)
      for (peer in candidates) {
        if (closed || !isCurrent()) return null
        val remaining = deadlineNanos - nowNanos()
        if (remaining <= 0) return null
        val remainingMs = TimeUnit.NANOSECONDS.toMillis(remaining).coerceAtLeast(1)
        // With more than one candidate an unreachable Mac must not consume the
        // whole remaining deadline; the attempt's own deadline still bounds all.
        val attemptMs = if (candidates.size > 1) {
          minOf(remainingMs, MULTI_PEER_CAP_MILLIS)
        } else {
          remainingMs
        }
        val session = try {
          dialer.dialPaired(
            peer.id,
            pin,
            identity,
            attemptMs,
            isCurrent,
            ::install,
          )
        } catch (failure: Exception) {
          if (failure is sill.protocol.NetError) {
            // Cancellation (stop, logout, reset, stale owner) ends the attempt.
            if (failure.code == "cancelled") return null
            // A capped peer attempt timing out is not the overall deadline:
            // keep the remaining peers while the original deadline holds.
            if (failure.code == "timeout" && deadlineNanos - nowNanos() <= 0) return null
          }
          continue
        }
        if (closed || !isCurrent()) {
          session.release()
          return null
        }
        return Handoff(session, isCurrent)
      }
      return null
    }

    private fun install(handle: AutoCloseable) {
      while (true) {
        val previous = cancel.get()
        if (cancel.compareAndSet(previous, handle)) {
          // A previous peer's attempt has already ended; its handle is inert.
          previous?.close()
          break
        }
      }
      if (closed && cancel.compareAndSet(handle, null)) handle.close()
    }

    override fun close() {
      closed = true
      cancel.getAndSet(null)?.close()
    }
  }

  private class Handoff(
    private val session: DialedSession,
    private val isCurrent: () -> Boolean,
  ) : PairedSession {
    override fun socketIfCurrent(): Socket? {
      val socket = session.socket
      if (!socket.isClosed && isCurrent()) return socket
      close()
      return null
    }

    override fun close() = session.release()
  }

  private companion object {
    /** Online peers tried in one bounded search. */
    const val MAX_PEERS = 8

    /** Per-peer bound when more than one peer could answer. */
    const val MULTI_PEER_CAP_MILLIS = 4_000L
  }
}
