package expo.modules.appsharenetwork

import android.content.Context
import android.util.AtomicFile
import java.io.File
import java.io.FileOutputStream
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermission

/**
 * The paired-Mac records in `noBackupFilesDir`, so a backup restore brings
 * back neither the records nor a key that did not travel.
 *
 * Reads go through [AtomicFile], which recovers its backup file after a crash;
 * a file that exists but cannot be read throws [StorageUnreadable] instead of
 * looking absent. Writes are atomic, synced, and read back: [putString]
 * returns true only after the published bytes match the value.
 */
class NoBackupStore(context: Context) : KeyValueStore {
  private val file = File(File(context.applicationContext.noBackupFilesDir, "appshare-network"), "paired-macs.json")
  private val atomic get() = AtomicFile(file)

  override fun getString(key: String): String? {
    if (key != PairedMacs.KEY) return null
    if (!file.exists() && !File(file.path + ".bak").exists()) return null
    return try {
      String(atomic.readFully(), Charsets.UTF_8)
    } catch (error: Exception) {
      throw StorageUnreadable(cause = error)
    }
  }

  override fun putString(key: String, value: String?): Boolean {
    if (key != PairedMacs.KEY) return false
    if (value == null) return !file.exists() || file.delete()
    val parent = file.parentFile
    parent?.mkdirs()
    try {
      if (parent != null) {
        Files.setPosixFilePermissions(
          parent.toPath(),
          setOf(
            PosixFilePermission.OWNER_READ,
            PosixFilePermission.OWNER_WRITE,
            PosixFilePermission.OWNER_EXECUTE,
          ),
        )
      }
    } catch (_: Exception) {
      // Private app storage is already inaccessible to other apps.
    }
    val store = atomic
    var out: FileOutputStream? = null
    return try {
      out = store.startWrite()
      out.write(value.toByteArray(Charsets.UTF_8))
      out.fd.sync()
      store.finishWrite(out)
      out = null
      // Publication, not just the call: the bytes that a later read sees must be the value.
      String(store.readFully(), Charsets.UTF_8) == value
    } catch (_: Exception) {
      if (out != null) store.failWrite(out)
      false
    }
  }
}
