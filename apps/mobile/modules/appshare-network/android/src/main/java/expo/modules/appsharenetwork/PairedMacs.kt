package expo.modules.appsharenetwork

import sill.protocol.EmbeddedIds
import sill.protocol.Json
import sill.protocol.MacId
import sill.protocol.PairedMac

/** The smallest storage seam: SharedPreferences in the app, a map in tests. */
interface KeyValueStore {
  fun getString(key: String): String?

  /** Null removes the key. */
  fun putString(key: String, value: String?)
}

/**
 * The Macs this app paired with, in this app's own private storage.
 *
 * There is no migration: the native AppShare app's `sill` preferences are
 * never read, so an upgraded install starts unpaired. A record is only
 * written after [sill.protocol.Pairing] verified the Mac's proof, and only
 * when its ID really is derived from the pinned key.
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
      mac.takeIf { it.macID == MacId.make(it.fingerprint) }
    }
  }

  fun find(macID: String): PairedMac? = list().firstOrNull { it.macID == macID }

  /**
   * Saves one verified Mac. Throws [IllegalArgumentException] for a record
   * whose ID is not its key's ID, or whose node id was not verified.
   */
  @Synchronized
  fun save(mac: PairedMac, verifiedNode: Boolean = false, newPairing: Boolean = false) {
    require(mac.fingerprint.size == 32) { "fingerprint must be 32 bytes" }
    require(mac.macID == MacId.make(mac.fingerprint)) { "mac id must match the key" }
    if (mac.nodeID != null) {
      require(verifiedNode && EmbeddedIds.isStable(mac.nodeID!!)) { "node id must be verified" }
    }
    val records = list().filter { it.macID != mac.macID }.toMutableList()
    if (newPairing) {
      // A fresh pairing of the same Mac replaces its old route, but never
      // another Mac's record.
      records.removeAll { it.macID == mac.macID }
    }
    records.add(mac)
    write(records)
  }

  @Synchronized
  fun forget(macID: String) {
    write(list().filter { it.macID != macID })
  }

  @Synchronized
  fun forgetAll() {
    prefs.putString(KEY, null)
  }

  private fun write(records: List<PairedMac>) {
    prefs.putString(KEY, Json.write(records.map { it.toJson() }))
  }

  companion object {
    const val KEY = "pairedMacs"
  }
}
