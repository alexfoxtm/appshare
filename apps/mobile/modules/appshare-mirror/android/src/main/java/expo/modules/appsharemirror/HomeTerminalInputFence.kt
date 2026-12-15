package expo.modules.appsharemirror

import java.util.concurrent.atomic.AtomicReference

/** User input belongs to one continuous foreground episode of one attachment. */
internal class HomeTerminalInputFence {
  data class State(val generation: Long, val active: Boolean)

  private val state = AtomicReference(State(INITIAL_GENERATION, true))

  fun snapshot(): State = state.get()

  fun setActive(active: Boolean): State = state.updateAndGet { previous ->
    if (previous.active == active) previous else State(previous.generation + 1, active)
  }

  fun allows(generation: Long): Boolean =
    snapshot().let { it.active && it.generation == generation }

  /** Legacy JS cannot prove it belongs to any resumed presentation. */
  fun allowsToolbar(generation: Long?): Boolean = allows(generation ?: INITIAL_GENERATION)

  /**
   * Do not adopt queued bytes into a later foreground episode. [send] must use
   * the supplied predicate at the final transport authorization as well.
   */
  suspend fun sendChunks(
    bytes: ByteArray,
    generation: Long,
    limit: Int,
    send: suspend (ByteArray, () -> Boolean) -> Boolean,
  ) {
    require(limit > 0)
    val current = { allows(generation) }
    var offset = 0
    while (offset < bytes.size && current()) {
      val next = offset + minOf(limit, bytes.size - offset)
      if (!send(bytes.copyOfRange(offset, next), current)) return
      offset = next
    }
  }

  companion object {
    const val INITIAL_GENERATION = 1L
  }
}
