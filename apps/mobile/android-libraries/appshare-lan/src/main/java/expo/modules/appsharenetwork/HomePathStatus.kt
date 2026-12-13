package expo.modules.appsharenetwork

/**
 * One observed Home Mirror path, recorded at the route decision.
 *
 * Only facts the decision really observed are carried. Addresses are numeric
 * LAN literals for the local path; the overlay path is managed by AppShare
 * Network and carries none. This is display state: never a token, name, port
 * or overlay address, and it is never logged.
 */
internal data class HomePathFacts(
  val kind: String,
  val interfaceKind: String,
  val localAddress: String?,
  val peerAddress: String?,
) {
  override fun toString(): String =
    "HomePathFacts(kind=$kind, interface=$interfaceKind, addresses=${if (localAddress == null && peerAddress == null) "none" else "present"})"

  companion object {
    val UNKNOWN = HomePathFacts("unknown", "unknown", null, null)
    val OVERLAY = HomePathFacts("overlay", "unknown", null, null)

    fun local(interfaceKind: String, localAddress: String?, peerAddress: String?): HomePathFacts =
      HomePathFacts("local", interfaceKind, localAddress, peerAddress)

    /** Map an observed LAN interface kind to the shared vocabulary. */
    fun interfaceKind(lanKind: String): String = when (lanKind) {
      "wifi" -> "wifi"
      "wiredEthernet", "ethernet" -> "ethernet"
      else -> "unknown"
    }
  }
}

/**
 * Process-wide record of the path in use. A token makes close clear only its
 * own record, so a late close cannot erase a newer connection's path.
 */
object HomePathStatus {
  private data class Record(val token: Long, val facts: HomePathFacts, val generation: Long)

  private val lock = Any()
  private var sequence = 0L
  private var active: Record? = null

  internal fun begin(facts: HomePathFacts, generation: Long): Long = synchronized(lock) {
    sequence += 1
    active = Record(sequence, facts, generation)
    sequence
  }

  internal fun clear(token: Long) {
    synchronized(lock) {
      if (active?.token == token) active = null
    }
  }

  /**
   * The safe status projection. A record from a retired engine generation is
   * stale and carries no address; otherwise addresses survive only for the
   * local path actually in use. Null when nothing is connected.
   */
  fun payload(currentGeneration: Long): Map<String, Any?>? {
    val record = synchronized(lock) { active } ?: return null
    val facts = record.facts
    val stale = record.generation != currentGeneration
    return linkedMapOf<String, Any?>(
      "kind" to facts.kind,
      "interface" to facts.interfaceKind,
      "stale" to stale,
    ).apply {
      if (facts.kind == "local" && !stale) {
        facts.localAddress?.let { put("localAddress", it) }
        facts.peerAddress?.let { put("peerAddress", it) }
      }
    }
  }

  /** Proof-only reset between synthetic cases. */
  internal fun resetForProof() {
    synchronized(lock) { active = null }
  }
}
