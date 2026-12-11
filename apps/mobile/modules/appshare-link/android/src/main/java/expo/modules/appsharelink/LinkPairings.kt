package expo.modules.appsharelink

import android.content.Context
import java.io.File
import java.security.KeyStore
import org.json.JSONObject

/** One paired Mac: its stable peer id, pinned key fingerprint and this device's key alias. */
data class LinkPairingRecord(
  val peer: String,
  val fingerprint: String,
  val alias: String,
)

/**
 * Reads and writes pairing records. Round 4 ships the reader and an internal
 * `save`; no JavaScript call reaches the writer yet.
 */
object LinkPairings {
  private const val directory = "appshare-link"

  fun load(context: Context, appId: String): LinkPairingRecord? {
    val file = File(File(context.noBackupFilesDir, directory), "$appId.json")
    if (!file.exists()) return null
    return try {
      val json = JSONObject(file.readText())
      LinkPairingRecord(
        peer = json.getString("peer"),
        fingerprint = json.getString("fingerprint"),
        alias = json.getString("alias"),
      )
    } catch (_: Exception) {
      null
    }
  }

  internal fun save(context: Context, appId: String, record: LinkPairingRecord) {
    val directoryFile = File(context.noBackupFilesDir, directory)
    directoryFile.mkdirs()
    val json = JSONObject()
      .put("peer", record.peer)
      .put("fingerprint", record.fingerprint)
      .put("alias", record.alias)
    File(directoryFile, "$appId.json").writeText(json.toString())
  }

  fun identity(record: LinkPairingRecord): KeyStore.PrivateKeyEntry? {
    val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
    return store.getEntry(record.alias, null) as? KeyStore.PrivateKeyEntry
  }
}
