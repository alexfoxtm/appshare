package android.content

/**
 * Offline-soak stub: only the members MirrorHomeBinding reads. The soak
 * never takes the live path (see SoakAndroidSeam), so these values are
 * never consulted at runtime.
 */
open class Context {
  open val packageName: String get() = "soak"
  open val packageManager: PackageManager get() = PackageManager()
}

class PackageManager {
  fun getPackageInfo(packageName: String, flags: Int): PackageInfo = PackageInfo()
}

class PackageInfo {
  val versionName: String? = "soak"
  val longVersionCode: Long = 1L
}
