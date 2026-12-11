package expo.modules.appsharenetwork

import sill.protocol.Crypto
import sill.protocol.EmbeddedIds
import sill.protocol.Json
import sill.protocol.MacId
import sill.protocol.PairedMac
import java.io.IOException

/** The saved records exist but could not be read. Never treated as empty. */
class StorageUnreadable(
  message: String = "the saved Macs could not be read",
  cause: Throwable? = null,
) : Exception(message, cause)

/** The smallest storage seam: a no-backup file in the app, a map in tests. */
interface KeyValueStore {
  /** Throws [StorageUnreadable] when the value exists but cannot be read. */
  fun getString(key: String): String?

  /**
   * Writes (or removes, with null) durably. False means the value did not
   * reach storage; the caller must not report success.
   */
  fun putString(key: String, value: String?): Boolean
}

/**
 * The Macs this app paired with, in this app's own private storage.
 *
 * There is no migration: the native AppShare app's `sill` preferences are
 * never read, so an upgraded install starts unpaired. A record is only
 * written after [sill.protocol.Pairing] verified the Mac's proof, and only
 * when its ID really is derived from the pinned key and its identity fields
 * are complete.
 *
 * An unreadable or malformed store fails closed: [list] throws instead of
 * returning empty, so a later save cannot miss a pin conflict and overwrite
 * the records. Only an explicit reset clears it.
 */
class PairedMacs(private val prefs: KeyValueStore) {
  class Authorization internal constructor(record: PairedMac) {
    private val selected = record.snapshot()
    private val lifetime = LanRouteLifetime()
    val record: PairedMac get() = selected.snapshot()
    val isCurrent: Boolean get() = lifetime.isCurrent

    internal fun matches(record: PairedMac): Boolean = selected.exactlyMatches(record)
    internal fun observeRevocation(close: () -> Unit): (() -> Unit)? = lifetime.observe(close)
    internal fun revoke() = lifetime.revoke()
  }

  @Volatile
  private var authorizations = emptyList<Authorization>()

  internal fun currentAuthorizations(): List<Authorization> = authorizations

  @Synchronized
  internal fun refreshAuthorizations() {
    try { list() } catch (_: StorageUnreadable) { }
  }

  @Synchronized
  fun list(): List<PairedMac> {
    return try {
      read().also(::publish)
    } catch (error: Exception) {
      publish(emptyList())
      throw error
    }
  }

  private fun read(): List<PairedMac> {
    val text = prefs.getString(KEY) ?: return emptyList()
    val raw = try { Json.parse(text) as? List<*> } catch (error: Exception) {
      throw StorageUnreadable(cause = error)
    } ?: throw StorageUnreadable()
    return raw.map { entry ->
      @Suppress("UNCHECKED_CAST")
      val map = entry as? Map<String, Any?> ?: throw StorageUnreadable()
      val mac = PairedMac.fromJson(map) ?: throw StorageUnreadable()
      // Reject a supplied invalid node before it can erase the saved pin's peer association.
      if (map["nodeID"] != null && mac.nodeID == null) throw StorageUnreadable()
      if (mac.recognitionKey?.size != 32) throw StorageUnreadable()
      if (mac.macID != MacId.make(mac.fingerprint)) throw StorageUnreadable()
      mac
    }
  }

  @Synchronized
  fun find(peer: String): PairedMac? = list().firstOrNull { it.nodeID == peer }

  @Synchronized
  fun findByMacID(macID: String): PairedMac? = list().firstOrNull { it.macID == macID }

  /** A saved Mac on [peer] with another pin: re-pairing must not silently replace it. */
  @Synchronized
  fun conflicts(peer: String?, fingerprint: ByteArray): Boolean =
    peer != null && list().any { it.nodeID == peer && !it.fingerprint.contentEquals(fingerprint) }

  /**
   * Saves one verified Mac durably. Throws [IllegalArgumentException] for an
   * incomplete record, [IllegalStateException] for a pin conflict and
   * [IOException] (or [StorageUnreadable]) when storage did not accept it.
   */
  @Synchronized
  fun save(mac: PairedMac) {
    require(mac.fingerprint.size == 32) { "fingerprint must be 32 bytes" }
    require(mac.macID == MacId.make(mac.fingerprint)) { "mac id must match the key" }
    require(mac.name.isNotBlank()) { "the Mac needs a name" }
    require(mac.recognitionKey?.size == 32) { "the Mac needs a recognition key" }
    require(mac.nodeID == null || EmbeddedIds.isStable(mac.nodeID!!)) { "unstable node id" }
    if (conflicts(mac.nodeID, mac.fingerprint)) throw IllegalStateException("identity-mismatch")
    // Upstream upsert: this Mac replaces its own record and any other record
    // that claimed the same node loses the claim.
    val records = PairedMac.upsert(list(), mac, verifiedNode = mac.nodeID != null)
    if (!write(records)) throw IOException("the pairing record could not be saved")
  }

  @Synchronized
  fun forget(peer: String): Boolean = write(list().filter { it.nodeID != peer })

  /** Explicit reset: does not need to read the old records. */
  @Synchronized
  fun forgetAll(): Boolean = write(emptyList())

  private fun write(records: List<PairedMac>): Boolean {
    retainMatching(records)
    try {
      if (prefs.putString(KEY, Json.write(records.map { it.toJson() }))) {
        publish(records)
        return true
      }
    } catch (error: Exception) {
      publish(emptyList())
      throw error
    }
    publish(emptyList())
    return false
  }

  private fun retainMatching(records: List<PairedMac>) {
    val prior = authorizations
    val kept = prior.filter { owner -> records.any(owner::matches) }
    prior.filterNot { it in kept }.forEach(Authorization::revoke)
    authorizations = kept
  }

  private fun publish(records: List<PairedMac>) {
    retainMatching(records)
    val kept = authorizations
    authorizations = records.map { record ->
      kept.firstOrNull { it.matches(record) } ?: Authorization(record)
    }
  }

  companion object {
    const val KEY = "pairedMacs"
  }
}


// PairedMac.equals compares the short Mac ID only.
internal fun PairedMac.exactlyMatches(other: PairedMac): Boolean =
  macID == other.macID && nodeID == other.nodeID && name == other.name &&
    lastHost == other.lastHost && lastPort == other.lastPort &&
    Crypto.equal(fingerprint, other.fingerprint) && recognitionKey.contentEquals(other.recognitionKey)

private fun PairedMac.snapshot() = copy(
  fingerprint = fingerprint.copyOf(),
  recognitionKey = recognitionKey?.copyOf(),
)

internal class LanRouteLifetime {
  private val lock = Any()
  private var revoked = false
  private val closers = mutableMapOf<Any, () -> Unit>()
  val isCurrent: Boolean get() = synchronized(lock) { !revoked }

  fun observe(close: () -> Unit): (() -> Unit)? {
    val id = Any()
    synchronized(lock) {
      if (revoked) return null
      closers[id] = close
    }
    return { synchronized(lock) { closers.remove(id) } }
  }

  fun revoke() {
    val callbacks = synchronized(lock) {
      revoked = true
      closers.values.toList().also { closers.clear() }
    }
    callbacks.forEach { it() }
  }
}
