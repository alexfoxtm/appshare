package expo.modules.appsharemirror

import java.util.UUID

/**
 * The files of each drop, opened while the drop's URI grant is live and held
 * until a send run adopts them. An adopted or discarded token is gone for
 * good; the oldest is closed when too many drops are held at once.
 */
internal object MirrorDropStaging {
  private const val MAX_HELD = 4

  private val lock = Any()
  private val held = LinkedHashMap<String, List<HomeFileSource>>()

  /** Stages one drop and returns its token. */
  fun stage(sources: List<HomeFileSource>): String {
    require(sources.isNotEmpty())
    val token = UUID.randomUUID().toString()
    val overflow = ArrayList<HomeFileSource>()
    synchronized(lock) {
      held[token] = sources
      while (held.size > MAX_HELD) {
        val oldest = held.keys.first()
        held.remove(oldest)?.let { overflow.addAll(it) }
      }
    }
    overflow.forEach { runCatching { it.close() } }
    return token
  }

  /** Takes the sources of exactly this token; null when it was never held or is gone. */
  fun adopt(token: String): List<HomeFileSource>? = synchronized(lock) { held.remove(token) }

  /** Closes a drop nobody adopted. */
  fun discard(token: String) {
    val dropped = synchronized(lock) { held.remove(token) } ?: return
    dropped.forEach { runCatching { it.close() } }
  }
}
