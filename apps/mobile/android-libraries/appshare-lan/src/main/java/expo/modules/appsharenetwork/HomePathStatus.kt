package expo.modules.appsharenetwork

/**
 * One measured sample of the path to the paired Mac.
 *
 * [rttMs] is the round trip the session open actually measured, and
 * [sampledAtNanos] is on the monotonic clock so the age never depends on wall
 * time. [transport] is present only when native truly knows it.
 */
internal data class HomePathSample(
  val rttMs: Long,
  val transport: String?,
  val sampledAtNanos: Long,
) {
  override fun toString(): String =
    "HomePathSample(rttMs=$rttMs, transport=${transport ?: "unknown"})"
}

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
  val sample: HomePathSample? = null,
) {
  override fun toString(): String =
    "HomePathFacts(kind=$kind, interface=$interfaceKind, addresses=${if (localAddress == null && peerAddress == null) "none" else "present"}, sample=${if (sample == null) "none" else "present"})"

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
 * Process-wide record of the path in use. The record is owned by exactly one
 * connection attempt: its token. [begin] replaces the previous record whole
 * (addresses, sample and transport never survive into the next attempt), a
 * token clears or feeds only its own record, and the projection below reads
 * only the record whose generation is still current. A retired record is
 * dropped whole and reads as no record, so Settings shows the active session
 * only, or Unknown — never another attempt's values.
 *
 * Measured samples are owned by the same token and accepted only when they are
 * newer than the last one: a late sample from an old route can never feed the
 * new one, and the reported age is clamped so it never regresses.
 */
object HomePathStatus {
  private data class Record(
    val token: Long,
    val facts: HomePathFacts,
    val generation: Long,
    val lastSampleAtNanos: Long = Long.MIN_VALUE,
    val lastAgeMs: Long = 0L,
  )

  private val lock = Any()
  private var sequence = 0L
  private var active: Record? = null

  internal fun begin(facts: HomePathFacts, generation: Long): Long = synchronized(lock) {
    sequence += 1
    active = Record(
      sequence,
      facts,
      generation,
      lastSampleAtNanos = facts.sample?.sampledAtNanos ?: Long.MIN_VALUE,
    )
    sequence
  }

  /**
   * Attach one measured sample to exactly [token]. A sample from another
   * route, or one measured before the accepted sample, is dropped.
   */
  internal fun noteSample(
    token: Long,
    rttMs: Long,
    transport: String?,
    sampledAtNanos: Long = System.nanoTime(),
  ) {
    if (rttMs < 0) return
    synchronized(lock) {
      val record = active ?: return
      if (record.token != token) return
      if (sampledAtNanos < record.lastSampleAtNanos) return
      active = record.copy(
        facts = record.facts.copy(
          sample = HomePathSample(rttMs, transport?.takeIf { it == "tcp" || it == "udp" }, sampledAtNanos),
        ),
        lastSampleAtNanos = sampledAtNanos,
        lastAgeMs = 0,
      )
    }
  }

  internal fun clear(token: Long) {
    synchronized(lock) {
      if (active?.token == token) active = null
    }
  }

  /**
   * The safe status projection: the record of the active session only. A
   * record from a retired engine generation is dropped whole — kind,
   * interface, addresses and measured sample alike — and reads as no record,
   * so Settings shows Unknown rather than another attempt's values.
   * Otherwise addresses survive only for the local path actually in use, and
   * the sample age is monotonic. Null when nothing is connected.
   */
  fun payload(currentGeneration: Long, nowNanos: Long = System.nanoTime()): Map<String, Any?>? =
    synchronized(lock) {
      val record = active ?: return null
      if (record.generation != currentGeneration) return null
      val output = linkedMapOf<String, Any?>(
        "kind" to record.facts.kind,
        "interface" to record.facts.interfaceKind,
        "stale" to false,
      )
      if (record.facts.kind == "local") {
        record.facts.localAddress?.let { output.put("localAddress", it) }
        record.facts.peerAddress?.let { output.put("peerAddress", it) }
      }
      val sample = record.facts.sample
      if (sample != null) {
        val age = ((nowNanos - sample.sampledAtNanos).coerceAtLeast(0) / 1_000_000)
          .coerceAtLeast(record.lastAgeMs)
        if (age != record.lastAgeMs) active = record.copy(lastAgeMs = age)
        output.put("rttMs", sample.rttMs)
        output.put("sampleAgeMs", age)
        sample.transport?.let { output.put("transport", it) }
      }
      output
    }

  /** Proof-only reset between synthetic cases. */
  internal fun resetForProof() {
    synchronized(lock) { active = null }
  }
}
