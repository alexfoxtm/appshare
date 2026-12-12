package expo.modules.appsharehome

import android.content.Context
import android.os.UserManager
import android.util.AtomicFile
import expo.modules.appsharenetwork.DeviceKeyStore
import expo.modules.appsharenetwork.LanOwner
import expo.modules.appsharenetwork.WifiHomeOwners
import sill.protocol.B64u
import sill.protocol.Crypto
import sill.protocol.DeviceIdentity
import sill.protocol.Json
import sill.protocol.MacId
import java.io.File
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

internal class HomeFailure(val code: String) : Exception()

internal data class HomeRecord(
  val macID: String, val pin: String, val name: String, val recognition: String, val device: String,
  val version: String = UUID.randomUUID().toString(), val retired: Boolean = false,
) {
  fun fields() = mapOf("macID" to macID, "pin" to pin, "name" to name,
    "recognition" to recognition, "device" to device, "version" to version, "retired" to retired)

  companion object {
    fun parse(value: Any?): HomeRecord {
      val fields = value as Map<*, *>
      val row = HomeRecord(fields["macID"] as String, fields["pin"] as String, fields["name"] as String,
        fields["recognition"] as String, fields["device"] as String, fields["version"] as String,
        fields["retired"] as Boolean)
      require(fields == row.fields() && token.matches(row.version) &&
        MacId.make(canonicalBytes(row.pin, 32)) == row.macID && row.name.isNotBlank() &&
        row.name.length <= 64 && !unsafeText.containsMatchIn(row.name))
      canonicalBytes(row.recognition, 32)
      canonicalBytes(row.device, 32)
      return row
    }
  }
}

internal class HomePairingStore(private val context: Context) : WifiHomeOwners {
  private val keys by lazy { DeviceKeyStore(context) }
  private val file by lazy { File(context.noBackupFilesDir, "appshare-home/paired-macs-v1.json") }
  private val io = CoroutineScope(SupervisorJob() + Dispatchers.IO)
  private class Published(val record: HomeRecord) {
    val revision = UUID.randomUUID().toString()
    val owner = if (record.retired) null else LanOwner(record.macID, record.name,
      canonicalBytes(record.pin, 32), canonicalBytes(record.recognition, 32))
  }
  @Volatile private var rows = emptyList<Published>()
  private val removedVersions = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
  private var generation = 0L
  private var uncertain = false

  override fun currentOwners() = rows.mapNotNull { it.owner?.takeIf { owner -> owner.isCurrent } }
  override fun lookup(macId: String, revision: String) =
    rows.singleOrNull { it.record.macID == macId && it.revision == revision }?.owner?.takeIf { it.isCurrent }

  override fun removed(owner: LanOwner) {
    val old = rows.singleOrNull { it.owner === owner } ?: return
    removedVersions.add(old.record.version)
    owner.revoke()
    io.launch { refreshOwners() }
  }

  private fun publish(records: List<HomeRecord>) {
    val before = rows
    val next = records.map { record ->
      before.singleOrNull { it.record == record && it.owner?.isCurrent != false } ?: Published(record)
    }
    if (next != before) generation++
    before.filterNot(next::contains).forEach { it.owner?.revoke() }
    rows = next
  }

  private fun read(): List<HomeRecord> {
    val path = file.toPath()
    check(!uncertain && Files.notExists(File("$file.bak").toPath(), NOFOLLOW_LINKS) &&
      Files.notExists(File("$file.new").toPath(), NOFOLLOW_LINKS))
    if (Files.notExists(path, NOFOLLOW_LINKS)) {
      check(rows.isEmpty())
      return emptyList()
    }
    check(Files.isRegularFile(path, NOFOLLOW_LINKS) && file.length() in 1..32768)
    val bytes = file.inputStream().use { it.readNBytes(32769) }
    require(bytes.size in 1..32768)
    val root = Json.parse(bytes.decodeToString(throwOnInvalidSequence = true)) as Map<*, *>
    require(root.keys == setOf("schema", "rows") && root["schema"] == 1L)
    val all = (root["rows"] as List<*>).map(HomeRecord::parse)
    require(all.size <= 16 && all.distinctBy { it.macID }.size == all.size &&
      all.distinctBy { it.version }.size == all.size && all.distinctBy { it.recognition }.size == all.size)
    require(bytes.contentEquals(Json.bytes(mapOf("schema" to 1, "rows" to all.map { it.fields() }))))
    return all
  }

  private fun replace(expected: List<HomeRecord>, next: List<HomeRecord>, admit: () -> Boolean) {
    check(read() == expected)
    val bytes = Json.bytes(mapOf("schema" to 1, "rows" to next.map { it.fields() }))
    require(bytes.size in 1..32768)
    val atomic = AtomicFile(file)
    val stream = atomic.startWrite()
    var admitted = false
    try {
      stream.write(bytes)
      stream.fd.sync()
      if (!admit()) throw HomeFailure("unconfirmed")
      admitted = true
      atomic.finishWrite(stream)
      check(read() == next && file.readBytes().contentEquals(bytes))
    } catch (error: Exception) {
      if (!admitted) atomic.failWrite(stream) else uncertain = true
      throw error
    }
  }

  private fun unlocked() {
    if (context.getSystemService(UserManager::class.java)?.isUserUnlocked != true) throw HomeFailure("locked")
  }

  private fun refresh(): DeviceIdentity? {
    unlocked()
    val records = read()
    val identity = keys.checkedHomeIdentity()
    val digest = identity?.fingerprint?.let(B64u::encode)
    val next = records.map {
      if (!it.retired && (it.device != digest || it.version in removedVersions)) it.copy(retired = true)
      else it
    }
    if (next != records) {
      records.zip(next).filter { it.first != it.second }.forEach { removedVersions.add(it.first.version) }
      replace(records, next) { unlocked(); true }
    }
    publish(next)
    return identity
  }

  @Synchronized private fun checked(): DeviceIdentity? = try {
    refresh()
  } catch (error: Exception) {
    generation++
    publish(emptyList())
    throw error
  }

  override fun refreshOwners() { runCatching { checked() } }
  fun identityIfPresent() = checked()

  @Synchronized fun snapshot(): Map<String, Any> = try {
    checked()
    mapOf("status" to "ready", "rows" to rows.map {
      mapOf("macId" to it.record.macID, "name" to it.record.name, "source" to "wifi",
        "state" to if (it.record.retired) "re-pair-required" else "saved", "revision" to it.revision)
    })
  } catch (error: Exception) {
    mapOf("status" to if (error is HomeFailure && error.code == "locked") "locked" else "unreadable")
  }

  class Admission(val identity: DeviceIdentity, val generation: Long)

  @Synchronized fun prepare(link: HomePairLink, current: () -> Boolean): Admission {
    val identity = checked()
    val old = rows.singleOrNull { it.record.macID == link.id }
    if (old != null) throw HomeFailure(if (old.record.retired || old.record.pin != B64u.encode(link.pin))
      "re-pair-required" else "duplicate")
    if (rows.size >= 16) throw HomeFailure("unavailable")
    if (!current()) throw HomeFailure("route-lost")
    if (identity == null && rows.isNotEmpty()) throw HomeFailure("re-pair-required")
    return Admission(identity ?: checkNotNull(keys.checkedHomeIdentity(createIfAbsent = true)), generation)
  }

  @Synchronized fun save(admission: Admission, record: HomeRecord, admit: () -> Boolean) {
    val device = checked() ?: throw HomeFailure("locked")
    check(generation == admission.generation && record.device == B64u.encode(device.fingerprint) &&
      Crypto.equal(device.fingerprint, admission.identity.fingerprint))
    val old = rows.map { it.record }
    check(old.size < 16 && old.none { it.macID == record.macID || it.recognition == record.recognition })
    try {
      replace(old, old + record) {
        unlocked()
        keys.checkedHomeIdentity()?.let { Crypto.equal(it.fingerprint, device.fingerprint) } == true && admit()
      }
      checked()
      check(rows.singleOrNull { it.record == record }?.owner?.isCurrent == true)
    } catch (error: Exception) {
      publish(emptyList())
      generation++
      throw error
    }
  }

  @Synchronized fun forget(id: String, revision: String, cancelPrevious: () -> Boolean): String {
    return try {
      checked()
      val target = rows.singleOrNull { it.record.macID == id && it.revision == revision } ?: return "stale"
      if (!cancelPrevious()) return "stale"
      val old = rows.map { it.record }
      generation++
      target.owner?.revoke()
      replace(old, old - target.record) { unlocked(); true }
      checked()
      check(rows.none { it.record.macID == id })
      "forgotten"
    } catch (_: Exception) {
      publish(emptyList())
      "storage-failure"
    }
  }
}
