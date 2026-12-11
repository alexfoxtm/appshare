package expo.modules.appsharemirror

/** One foreground lifetime per current Expo module instance. */
internal class MirrorModuleLifetime(private val retire: (Foreground) -> Unit) {
  class Foreground {
    @Volatile var isCurrent = true
      private set

    @Synchronized
    fun revoke() { isCurrent = false }

    @Synchronized
    fun submitIfCurrent(submit: () -> Boolean): Boolean = isCurrent && submit()
  }

  private var module: Any? = null
  private var foreground: Foreground? = null

  @Synchronized
  fun create(owner: Any, resumed: Boolean) {
    retireForeground()
    module = owner
    if (resumed) foreground = Foreground()
  }

  @Synchronized
  fun resume(owner: Any) {
    if (module === owner && foreground == null) foreground = Foreground()
  }

  @Synchronized
  fun pause(owner: Any) {
    if (module === owner) retireForeground()
  }

  @Synchronized
  fun destroy(owner: Any) {
    if (module !== owner) return
    module = null
    retireForeground()
  }

  @Synchronized
  fun isModule(owner: Any): Boolean = module === owner

  @Synchronized
  fun foreground(owner: Any): Foreground = foreground?.takeIf { module === owner }
    ?: throw MirrorModuleError("cancelled", "Mirror requires the app to be in the foreground.")

  private fun retireForeground() {
    val previous = foreground ?: return
    previous.revoke()
    foreground = null
    retire(previous)
  }
}
