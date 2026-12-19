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
import sill.protocol.EmbeddedIds
import sill.protocol.Json
import sill.protocol.MacId
import java.io.File
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

internal class HomeFailure(val code: String) : Exception()

internal data class HomeRecord(
  val macID: String, val pin: String, val name: String, val recognition: String, val device: String,
  val node: String? = null,
  val version: String = UUID.randomUUID().toString(), val retired: Boolean = false,
) {
  fun fields(): Map<String, Any> {
    val fields = linkedMapOf<String, Any>("macID" to macID, "pin" to pin, "name" to name,
      "recognition" to recognition, "device" to device)
    // Absent, not null, so a row saved before the hint existed stays canonical.
    if (node != null) fields["node"] = node
    fields["version"] = version
    fields["retired"] = retired
    return fields
  }

  companion object {
    fun parse(value: Any?): HomeRecord {
      val fields = value as Map<*, *>
      val row = HomeRecord(fields["macID"] as String, fields["pin"] as String, fields["name"] as String,
        fields["recognition"] as String, fields["device"] as String, fields["node"] as String?,
        fields["version"] as String, fields["retired"] as Boolean)
      require(fields == row.fields() && token.matches(row.version) &&
        MacId.make(canonicalBytes(row.pin, 32)) == row.macID && row.name.isNotBlank() &&
        row.name.length <= 64 && !unsafeText.containsMatchIn(row.name))
      canonicalBytes(row.recognition, 32)
      canonicalBytes(row.device, 32)
      row.node?.let { require(EmbeddedIds.isStable(it)) }
      return row
    }
  }
}

/** What the store needs from this phone. Read lazily: the store exists before its storage does. */
internal interface HomeDevice {
  val file: File
  val unlocked: Boolean
  /**
   * This phone's key. Creating it is allowed only while [allowed] says the attempt still runs;
   * the check runs under the same lock that creates the key.
   */
  fun identity(createIfAbsent: Boolean = false, allowed: () -> Boolean = { true }): DeviceIdentity?
}

private class AndroidHomeDevice(private val context: Context) : HomeDevice {
  private val keys by lazy { DeviceKeyStore(context) }
  override val file by lazy { File(context.noBackupFilesDir, "appshare-home/paired-macs-v1.json") }
  override val unlocked get() = context.getSystemService(UserManager::class.java)?.isUserUnlocked == true
  override fun identity(createIfAbsent: Boolean, allowed: () -> Boolean) =
    keys.checkedHomeIdentity(createIfAbsent, allowed)
}

/** Why this Mac can't be added to [rows], or null. [device] is this phone's key, if it has one. */
internal fun admissionRefusal(
  rows: List<HomeRecord>, macID: String, pin: String, node: String?, device: String?,
): String? {
  val old = rows.singleOrNull { it.macID == macID }
  return when {
    old != null -> if (old.retired || old.pin != pin || old.device != device) "re-pair-required" else "duplicate"
    // The Mac at this peer has a new key. The row it left behind must be forgotten first.
    node != null && rows.any { it.node == node } -> "re-pair-required"
    rows.size >= 16 -> "unavailable"
    // Rows without the key they were made with: a new key would not revive them.
    device == null && rows.isNotEmpty() -> "re-pair-required"
    else -> null
  }
}

internal class HomePairingStore(private val phone: HomeDevice) : WifiHomeOwners {
  constructor(context: Context) : this(AndroidHomeDevice(context))

  private val file get() = phone.file
  private val io = CoroutineScope(SupervisorJob() + Dispatchers.IO)
  private class Published(val record: HomeRecord) {
    val revision = UUID.randomUUID().toString()
    val owner = if (record.retired) null else LanOwner(record.macID, record.name,
      canonicalBytes(record.pin, 32), canonicalBytes(record.recognition, 32), record.node)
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

  /** Under the store lock: recovery must never race another read or write. */
  @Synchronized private fun read(): List<HomeRecord> {
    check(!uncertain)
    return HomePairingFiles(file).read(rows.map { it.record })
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
    if (!phone.unlocked) throw HomeFailure("locked")
  }

  private fun refresh(): DeviceIdentity? {
    unlocked()
    val records = read()
    val identity = phone.identity()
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

  /** The refusals [prepare] would give now. Makes no key and changes no saved Mac. */
  @Synchronized fun check(macID: String, pin: ByteArray, node: String?) {
    unlocked()
    val device = phone.identity()?.fingerprint?.let(B64u::encode)
    admissionRefusal(read(), macID, B64u.encode(pin), node, device)?.let { throw HomeFailure(it) }
  }

  /** The typed code's first step: this phone's key, before the Mac's pin is known. */
  @Synchronized fun identityForPairing(current: () -> Boolean): DeviceIdentity {
    val identity = checked()
    return identity ?: phone.identity(createIfAbsent = true, allowed = current)
      ?: throw HomeFailure("route-lost")
  }

  @Synchronized fun prepare(macID: String, pin: ByteArray, node: String?, current: () -> Boolean): Admission {
    val identity = checked()
    val device = identity?.fingerprint?.let(B64u::encode)
    admissionRefusal(rows.map { it.record }, macID, B64u.encode(pin), node, device)?.let { throw HomeFailure(it) }
    if (!current()) throw HomeFailure("route-lost")
    // A cancel or Forget may land between the check above and the key: ask again under the lock
    // that would create it, so an ended attempt makes no key.
    val admitted = identity ?: phone.identity(createIfAbsent = true, allowed = current)
      ?: throw HomeFailure("route-lost")
    return Admission(admitted, generation)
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
        phone.identity()?.let { Crypto.equal(it.fingerprint, device.fingerprint) } == true && admit()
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
