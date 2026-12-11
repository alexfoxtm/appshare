package expo.modules.appsharenetwork

import android.content.Context
import android.util.AtomicFile
import java.io.File
import java.io.FileOutputStream
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermission

/**
 * The paired-Mac records in `noBackupFilesDir`, so a backup restore brings
 * back neither the records nor a key that did not travel. Writes are atomic
 * and synced: [putString] returns true only after the bytes reached the file.
 */
class NoBackupStore(context: Context) : KeyValueStore {
  private val file = File(File(context.applicationContext.noBackupFilesDir, "appshare-network"), "paired-macs.json")

  override fun getString(key: String): String? {
    if (key != PairedMacs.KEY || !file.exists()) return null
    return try { file.readText() } catch (_: Exception) { null }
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
    val atomic = AtomicFile(file)
    var out: FileOutputStream? = null
    return try {
      out = atomic.startWrite()
      out.write(value.toByteArray(Charsets.UTF_8))
      out.fd.sync()
      atomic.finishWrite(out)
      true
    } catch (_: Exception) {
      if (out != null) atomic.failWrite(out)
      false
    }
  }
}
