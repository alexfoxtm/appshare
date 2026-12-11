package expo.modules.appsharenetwork

import sill.protocol.DeviceIdentity
import sill.protocol.EmbeddedIds
import sill.protocol.LoopbackDial
import sill.protocol.NetBridge
import sill.protocol.NetError
import sill.protocol.PairedMac
import sill.protocol.Tls
import java.net.Socket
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
 * The bridge proof, the Mac pin and the socket never cross into
 * JavaScript. The caller owns the returned session and must release it.
 */
class SessionDialer(
  private val store: PairedMacs,
  private val identity: DeviceIdentity,
  private val engine: PairingEngine,
) {
  fun dial(macID: String): DialedSession {
    val mac: PairedMac = store.find(macID) ?: throw NetError("not-paired")
    val nodeID = mac.nodeID?.takeIf { EmbeddedIds.isStable(it) } ?: throw NetError("no-path")
    val bridge: NetBridge = engine.dial(nodeID) ?: throw NetError("no-path")
    var socket: Socket? = null
    val released = AtomicBoolean(false)
    fun release() {
      if (!released.compareAndSet(false, true)) return
      try { socket?.close() } catch (_: Exception) {}
      bridge.wipe()
      engine.release(bridge.handle)
    }
    try {
      val raw = LoopbackDial.open(bridge.port, bridge.proof, Tls.EMBEDDED_HANDSHAKE_MS)
      val connection = Tls.handshake(
        raw,
        identity,
        Tls.SESSION_ALPN,
        mac.fingerprint,
        Tls.EMBEDDED_HANDSHAKE_MS,
      )
      socket = connection.socket
      return DialedSession(connection.socket, ::release)
    } catch (e: Exception) {
      release()
      throw e
    }
  }
}
