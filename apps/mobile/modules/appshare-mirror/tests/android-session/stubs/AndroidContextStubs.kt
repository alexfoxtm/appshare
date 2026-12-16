package android.content

/**
 * Only the shape MirrorHomeBinding's Context-taking overload compiles
 * against. No test drives that overload: the session tests use the pure
 * createSession(enabled, version, build, device, source, timeout, decoder).
 */
class Context {
  val packageName: String get() = "fixture"
  val packageManager: PackageManager get() = PackageManager()
  val applicationContext: Context get() = this
}

class PackageManager {
  fun getPackageInfo(packageName: String, flags: Int): PackageInfo = PackageInfo()
}

class PackageInfo {
  val versionName: String get() = "0.7.0"
  val longVersionCode: Long get() = 317
}
