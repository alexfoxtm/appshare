package expo.modules.appsharenetwork

import sill.protocol.B64u
import sill.protocol.DeviceIdentity
import sill.protocol.EmbeddedIds
import sill.protocol.MacId
import sill.protocol.NetBridge
import sill.protocol.NetError
import sill.protocol.NetStatus
import sill.protocol.PairLink
import sill.protocol.PairResult
import sill.protocol.PairedMac
import sill.protocol.Pairing
import sill.protocol.Tls
import sill.protocol.TokenProof
import java.net.SocketTimeoutException

/**
 * The engine operations pairing and dialing need. It is deliberately
 * narrower than the JSON ABI: no request, reply, token or handle crosses it
 * into JavaScript.
 */
interface PairingEngine {
  fun status(): NetStatus

  /** One loopback bridge to [peerId], or null when no path exists. */
  fun dial(peerId: String): NetBridge?

  /** Closes the bridge's handle. Idempotent in the engine. */
  fun release(handle: String)
}

/**
 * One scanned `appshare://network-pair` invitation: the Mac's node id, its
 * pinned TLS key and the one-use secret. Ported from the native client's
 * `NetworkPairQr` (612a9efd, `app/.../embedded/NetworkPairQr.kt`), with the
 * same canonical-field rules. No address is ever taken from it.
 */
class NetworkPairInvite private constructor(
  val nodeID: String,
  val fingerprint: ByteArray,
  private var secret: ByteArray?,
) : AutoCloseable {
  val macID: String = MacId.make(fingerprint)

  internal fun secretForPairing(): ByteArray = synchronized(this) {
    secret ?: throw IllegalStateException("the invitation was already closed")
  }

  /** A copy for tests; never exposed to JavaScript. */
  internal fun secretSnapshot(): ByteArray? = synchronized(this) { secret?.copyOf() }

  override fun close() {
    synchronized(this) {
      secret?.fill(0)
      secret = null
    }
  }

  companion object {
    private const val PREFIX = "appshare://network-pair?"
    private const val MAX_LENGTH = 302
    private val nodeFormat = Regex("[A-Za-z0-9_-]{1,128}")
    private val fields = setOf("v", "node", "pin", "secret")

    fun parse(text: String): NetworkPairInvite? {
      if (text.length > MAX_LENGTH || !text.startsWith(PREFIX)) return null
      val query = mutableMapOf<String, String>()
      for (part in text.substring(PREFIX.length).split('&')) {
        val separator = part.indexOf('=')
        if (separator < 1) return null
        val name = part.substring(0, separator)
        if (name !in fields || query.put(name, part.substring(separator + 1)) != null) return null
      }
      if (query["v"] != "1") return null
      val nodeID = query["node"]?.takeIf(nodeFormat::matches) ?: return null
      val fingerprint = TokenProof.decode(query["pin"]) ?: return null
      val secret = TokenProof.decode(query["secret"]) ?: return null
      return NetworkPairInvite(nodeID, fingerprint, secret)
    }
  }
}

/**
 * Native QR redemption. The Mac's proof is checked inside
 * [Pairing.pairWithLink] before anything is saved; the save is in-process and
 * the JavaScript reply carries only the Mac's public identity.
 */
class NetworkPairing(
  private val engine: PairingEngine,
  private val identity: DeviceIdentity,
  private val deviceName: String,
  private val model: String?,
  private val store: PairedMacs,
) {
  fun pair(pairingUrl: String): Map<String, Any?> {
    val invite = NetworkPairInvite.parse(pairingUrl) ?: return failure("invalid-code")
    return invite.use { redeem(it) }
  }

  private fun redeem(invite: NetworkPairInvite): Map<String, Any?> {
    val status = try { engine.status() } catch (_: Exception) { return failure("unavailable") }
    if (status.state != "running") return failure("not-running")
    val peer = status.peers.singleOrNull { it.id == invite.nodeID }
    if (peer == null || !peer.online) return failure("peer-offline")
    val bridge = engine.dial(invite.nodeID) ?: return failure("no-path")
    try {
      val link = PairLink(
        invite.macID,
        invite.fingerprint,
        invite.secretForPairing(),
        peer.name,
        bridge.port,
        emptyList(),
      )
      val (paired, result) = Pairing.pairWithLink(bridge, identity, deviceName, model, link)
      if (paired == null) return failure(refusalCode(result))
      val saved = paired.copy(nodeID = invite.nodeID)
      store.save(saved, verifiedNode = true, newPairing = true)
      return linkedMapOf(
        "ok" to true,
        "peer" to invite.nodeID,
        "appId" to saved.macID,
        "macKey" to B64u.encode(saved.fingerprint),
        "environmentId" to saved.macID,
      )
    } catch (e: Tls.PinRefused) {
      return failure("identity-mismatch")
    } catch (e: Tls.AlpnRefused) {
      return failure("alpn-refused")
    } catch (e: SocketTimeoutException) {
      return failure("timeout")
    } catch (e: Pairing.Failed) {
      return failure(if (e.message == "That code was already used.") "already-used" else "refused")
    } catch (e: Pairing.Declined) {
      return failure("declined")
    } catch (e: NetError) {
      return failure(e.code.takeIf(::safeCode) ?: "no-path")
    } catch (_: Exception) {
      return failure("pairing-failed")
    } finally {
      bridge.wipe()
      engine.release(bridge.handle)
    }
  }

  private fun refusalCode(result: PairResult): String = when (result.reason) {
    PairResult.DECLINED -> "declined"
    PairResult.CODE -> "code"
    PairResult.CLOSED -> "closed"
    PairResult.EXPIRED -> "expired"
    PairResult.STOPPED -> "stopped"
    PairResult.BUSY -> "busy"
    PairResult.OPEN_ON_MAC -> "open-on-mac"
    PairResult.LOCKED -> "locked"
    PairResult.PAKE -> "pake"
    else -> "refused"
  }

  companion object {
    private val safeCodeFormat = Regex("[a-z0-9-]{1,32}")

    fun safeCode(code: String): Boolean = safeCodeFormat.matches(code)

    fun failure(code: String): Map<String, Any?> =
      linkedMapOf("ok" to false, "error" to if (safeCode(code)) code else "error")
  }
}
