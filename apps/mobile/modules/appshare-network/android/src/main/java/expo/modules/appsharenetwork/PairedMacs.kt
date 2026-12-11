package expo.modules.appsharenetwork

import sill.protocol.EmbeddedIds
import sill.protocol.Json
import sill.protocol.MacId
import sill.protocol.PairedMac
import java.io.IOException

/** The smallest storage seam: a no-backup file in the app, a map in tests. */
interface KeyValueStore {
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
 */
class PairedMacs(private val prefs: KeyValueStore) {
  private val lock = Any()

  @Synchronized
  fun list(): List<PairedMac> {
    val text = prefs.getString(KEY) ?: return emptyList()
    val raw = try { Json.parse(text) as? List<*> } catch (_: Exception) { null } ?: return emptyList()
    return raw.mapNotNull { entry ->
      @Suppress("UNCHECKED_CAST")
      val map = entry as? Map<String, Any?> ?: return@mapNotNull null
      val mac = PairedMac.fromJson(map) ?: return@mapNotNull null
      // Legacy or damaged records without a recognition key cannot be recognized.
      if (mac.recognitionKey?.size != 32) return@mapNotNull null
      mac.takeIf { it.macID == MacId.make(it.fingerprint) }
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
   * incomplete record and [IOException] when storage did not accept it.
   */
  @Synchronized
  fun save(mac: PairedMac) {
    require(mac.fingerprint.size == 32) { "fingerprint must be 32 bytes" }
    require(mac.macID == MacId.make(mac.fingerprint)) { "mac id must match the key" }
    require(mac.name.isNotBlank()) { "the Mac needs a name" }
    require(mac.recognitionKey?.size == 32) { "the Mac needs a recognition key" }
    require(mac.nodeID == null || EmbeddedIds.isStable(mac.nodeID!!)) { "unstable node id" }
    if (conflicts(mac.nodeID, mac.fingerprint)) throw IllegalArgumentException("identity-mismatch")
    // Upstream upsert: this Mac replaces its own record and any other record
    // that claimed the same node loses the claim.
    val records = PairedMac.upsert(list(), mac, verifiedNode = mac.nodeID != null)
    if (!write(records)) throw IOException("the pairing record could not be saved")
  }

  @Synchronized
  fun forget(peer: String): Boolean = write(list().filter { it.nodeID != peer })

  @Synchronized
  fun forgetAll(): Boolean = write(emptyList())

  private fun write(records: List<PairedMac>): Boolean =
    prefs.putString(KEY, Json.write(records.map { it.toJson() }))

  companion object {
    const val KEY = "pairedMacs"
  }
}
