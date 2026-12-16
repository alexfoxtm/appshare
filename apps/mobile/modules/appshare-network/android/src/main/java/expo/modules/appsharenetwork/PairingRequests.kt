package expo.modules.appsharenetwork

/**
 * JavaScript's cancels, by request ID. The JS thread cancels while the main thread presents, so a
 * cancel that arrives first is remembered, and one that arrives later ends the pairing before it
 * returns instead of waiting for the main thread.
 */
internal class PairingRequests {
  private val cancelled = HashSet<String>()
  private var live: Pair<String, () -> Unit>? = null

  /** False when this request was cancelled before it got here. */
  @Synchronized
  fun admit(id: String, revoke: () -> Unit): Boolean {
    if (id in cancelled) return false
    live = id to revoke
    return true
  }

  fun cancel(id: String) {
    val revoke = synchronized(this) {
      cancelled.add(id)
      live?.takeIf { it.first == id }?.second
    }
    revoke?.invoke()
  }

  @Synchronized
  fun release(id: String) {
    if (live?.first == id) live = null
  }
}
