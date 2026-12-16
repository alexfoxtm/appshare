package expo.modules.appsharemirror

/** One foreground lifetime per current Expo module instance. */
internal class MirrorModuleLifetime(
  private val retireFocus: (RouteFocus) -> Unit = {},
  private val retire: (Foreground, String) -> Unit,
) {
  class RouteFocus(val id: String, val macId: String, val foreground: Foreground) {
    val isCurrent: Boolean get() = foreground.submitIfCurrent(focus = this) { true }
  }

  class Foreground {
    @Volatile var isCurrent = true
      private set

    @Volatile private var routeFocus: RouteFocus? = null

    // Decoder callbacks read this while holding the codec lock. Never acquire the submission lock here.
    fun ownsFocus(focus: RouteFocus): Boolean = isCurrent && routeFocus === focus

    @Synchronized
    fun revoke() {
      isCurrent = false
      routeFocus = null
    }

    @Synchronized
    fun replaceFocus(next: RouteFocus?, ending: String? = null): RouteFocus? {
      if (ending != null && routeFocus?.id != ending) return null
      val previous = routeFocus
      routeFocus = next
      return previous
    }

    fun currentFocus(): RouteFocus? = routeFocus?.takeIf { isCurrent }

    @Synchronized
    fun focus(id: String): RouteFocus? = routeFocus?.takeIf { it.id == id }

    @Synchronized
    fun submitIfCurrent(focus: RouteFocus? = null, submit: () -> Boolean): Boolean =
      isCurrent && (focus == null || routeFocus === focus) && submit()
  }

  private var focusSequence = 0L
  private var module: Any? = null
  private var foreground: Foreground? = null

  @Synchronized
  fun create(owner: Any, resumed: Boolean) {
    retireForeground("moduleReplaced")
    module = owner
    if (resumed) foreground = Foreground()
  }

  @Synchronized
  fun resume(owner: Any) {
    if (module === owner && foreground == null) foreground = Foreground()
  }

  @Synchronized
  fun pause(owner: Any) {
    if (module === owner) retireForeground("appBackgrounded")
  }

  @Synchronized
  fun destroy(owner: Any) {
    if (module !== owner) return
    module = null
    retireForeground("moduleDestroyed")
  }

  @Synchronized
  fun isModule(owner: Any): Boolean = module === owner

  @Synchronized
  fun foreground(owner: Any): Foreground = foreground?.takeIf { module === owner }
    ?: throw MirrorModuleError("cancelled", "Mirror requires the app to be in the foreground.")

  @Synchronized
  fun beginRouteFocus(owner: Any, macId: String): String? {
    val current = foreground?.takeIf { module === owner } ?: return null
    if (focusSequence == Long.MAX_VALUE) return null
    val focus = RouteFocus("focus-${++focusSequence}", macId, current)
    // A Files link holding the one Home route keeps this Mirror from opening;
    // with no Files link, Mirror admits exactly as before.
    if (!HomeTerminalAdmission.noteMirror(focus.id)) return null
    current.replaceFocus(focus)?.let { previous ->
      HomeTerminalAdmission.forgetMirror(previous.id)
      retireFocus(previous)
    }
    return focus.id
  }

  @Synchronized
  fun endRouteFocus(owner: Any, id: String) {
    if (module !== owner) return
    foreground?.replaceFocus(null, ending = id)?.let { previous ->
      HomeTerminalAdmission.forgetMirror(previous.id)
      retireFocus(previous)
    }
  }

  @Synchronized
  fun routeFocus(owner: Any, id: String): RouteFocus =
    foreground(owner).focus(id) ?: throw MirrorModuleError("cancelled", "Cancelled.")

  private fun retireForeground(reason: String) {
    val previous = foreground ?: return
    previous.currentFocus()?.let { HomeTerminalAdmission.forgetMirror(it.id) }
    previous.revoke()
    foreground = null
    retire(previous, reason)
  }
}
