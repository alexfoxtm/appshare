package expo.modules.appsharenetwork

import sill.protocol.B64u
import sill.protocol.MacId
import sill.protocol.NetBridge
import sill.protocol.NetError
import sill.protocol.NetStatus
import sill.protocol.PairComparison
import sill.protocol.PairLink
import sill.protocol.PairResult
import sill.protocol.PairedMac
import sill.protocol.Pairing
import sill.protocol.Tls
import sill.protocol.TokenProof
import java.net.SocketTimeoutException
import java.util.concurrent.CompletionStage

/**
 * The engine operations pairing and dialing need. It is deliberately
 * narrower than the JSON ABI: no request, reply, token or handle crosses it
 * into JavaScript.
 */
interface PairingEngine {
  fun status(): NetStatus

  /**
   * One loopback bridge to [peerId], or null when no path exists or
   * [timeoutMs] elapsed. A bridge that arrives after the deadline is closed
   * by the engine itself.
   */
  fun dial(peerId: String, timeoutMs: Long = 0L): NetBridge?

  /** Also ends the wait when the owning attempt settles. */
  fun dial(peerId: String, timeoutMs: Long, settlement: CompletionStage<*>): NetBridge? =
    dial(peerId, timeoutMs)

  /** Closes the bridge's handle. Idempotent in the engine. */
  fun release(handle: String)
}

/** A pairing attempt lost its ownership before its outcome could be kept. */
class AttemptCancelled : Exception("cancelled")

/**
 * One scanned `appshare://network-pair` invitation: the Mac's node id, its
 * pinned TLS key, the one-use secret and the moment the held offer expires.
 * Ported from the native client's `NetworkPairQr` (612a9efd,
 * `app/.../embedded/NetworkPairQr.kt`) with the same canonical-field rules.
 * No address is ever taken from it.
 */
class NetworkPairInvite private constructor(
  val nodeID: String,
  val fingerprint: ByteArray,
  private var secret: ByteArray?,
  val expiresAt: Long,
) : AutoCloseable {
  val macID: String = MacId.make(fingerprint)

  fun isExpired(now: Long): Boolean = now >= expiresAt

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

    /** The native client holds a scanned offer this long (MainActivity.OFFER_MS). */
    const val OFFER_MS = 90_000L

    private val nodeFormat = Regex("[A-Za-z0-9_-]{1,128}")
    private val fields = setOf("v", "node", "pin", "secret")

    fun parse(text: String, now: Long = System.currentTimeMillis()): NetworkPairInvite? {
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
      return NetworkPairInvite(nodeID, fingerprint, secret, now + OFFER_MS)
    }
  }
}

/**
 * One QR redemption over a fresh engine bridge. The Mac's proof is checked
 * inside [Pairing.pairWithLink]; [persist] runs after that check and before
 * the one-use secret is finished. The bridge is released in `finally`.
 */
class PairingExchange(
  private val engine: PairingEngine,
  /** A generic name. The Mac sees it before anyone has compared anything, so no model either. */
  private val deviceName: String,
  private val handshakeTimeoutMs: Int = Tls.EMBEDDED_HANDSHAKE_MS,
) {
  fun redeem(
    invite: NetworkPairInvite,
    compare: (PairComparison) -> Unit,
    persist: (PairedMac) -> Unit,
    io: AttemptIo,
  ): PairResult {
    val status = engine.status()
    if (status.state != "running") throw NetError("not-running")
    val peer = status.peers.singleOrNull { it.id == invite.nodeID }
    if (peer == null || !peer.online) throw NetError("peer-offline")
    io.requireActive()
    val bridge = engine.dial(invite.nodeID, io.dialTimeoutMs(), io.settlement) ?: throw NetError("no-path")
    io.attachBridge(bridge)
    // Admitted here, after the bridge is held and before a byte is sent, so
    // an invalid invite, an offline peer or a retired attempt makes no key.
    val device = io.mintIdentity()
    val link = PairLink(
      invite.macID,
      invite.fingerprint,
      invite.secretForPairing(),
      peer.name,
      bridge.port,
      emptyList(),
    )
    val (_, result) = Pairing.pairWithLink(
      bridge = bridge,
      identity = device,
      deviceName = deviceName,
      model = null,
      link = link,
      compare = compare,
      persist = { mac -> persist(mac.copy(nodeID = invite.nodeID)) },
      beforeSend = { io.requireActive() },
      onGrant = { io.macGranted() },
      answer = io::answer,
      onRawSocket = { raw -> io.attachSocket(raw) },
      handshakeTimeoutMs = handshakeTimeoutMs,
    )
    return result
  }
}

/** What the Mac calls this device. It is sent before the codes are compared. */
internal fun pairingDeviceName(smallestWidthDp: Int): String =
  if (smallestWidthDp >= 600) "Android tablet" else "Android phone"

/** Safe codes for a pairing outcome. No Mac message, path or token passes through. */
object PairingCodes {
  private val format = Regex("[a-z0-9-]{1,32}")

  fun isSafe(code: String): Boolean = format.matches(code)

  fun refusal(result: PairResult): String = when (result.reason) {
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

  fun failure(error: Throwable): String = when (error) {
    is AttemptCancelled -> "cancelled"
    is StorageUnreadable -> "storage"
    is PairingRefused -> error.code
    // The phone's own Don't Match (or its person never accepted): never the Mac's refusal.
    is Pairing.Declined -> "denied"
    is Tls.PinRefused -> "identity-mismatch"
    is Tls.AlpnRefused -> "alpn-refused"
    is SocketTimeoutException -> "timeout"
    is Pairing.Failed -> when (error.message) {
      "That code was already used." -> "already-used"
      // A dropped connection: a real refusal arrives as an answer with a reason.
      "The Mac closed the connection." -> "closed"
      else -> "refused"
    }
    is NetError -> error.code.takeIf(::isSafe) ?: "no-path"
    else -> "pairing-failed"
  }

  fun failureMap(code: String): Map<String, Any?> =
    linkedMapOf("ok" to false, "error" to if (isSafe(code)) code else "error")
}

/**
 * The cross-platform environment id rule shared with A1: one Mac environment
 * per stable peer, `appshare-<peer>`. Kept here so the Android and Apple
 * surfaces cannot drift.
 */
object EnvironmentIdentity {
  fun environmentId(peer: String): String = "appshare-$peer"
}
