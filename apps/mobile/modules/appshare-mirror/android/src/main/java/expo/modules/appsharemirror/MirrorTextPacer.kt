package expo.modules.appsharemirror

/**
 * Paces one committed string onto a bounded write queue: a few units in
 * flight at once, the next handed over only as an earlier one settles, and
 * never the queue's last places, so keys and releases still fit. A unit is one
 * text run or one key tap (down then up), handed over whole, so a pressed key
 * always has its release queued behind it. [drop] discards what is left (a
 * press, Stop, lease change, background, lock or keyboard close); units
 * already handed over are not recalled.
 */
internal class MirrorTextPacer(
  private val maxInFlight: Int = MAX_IN_FLIGHT,
  private val reserve: Int = RESERVE,
) {
  private val units = ArrayDeque<List<MirrorControlEvent>>()
  private var inFlight = 0
  private var pumping = false
  // The newest pump's view of the world. A unit that settles late re-enters
  // through these, never through the closures of the pump that handed it: an
  // old lease's check must not drop the replacement lease's text.
  private var liveCheck: () -> Boolean = { true }
  private var liveHand: (MirrorControlEvent, (Boolean) -> Unit) -> Unit = { _, settle ->
    settle(true)
  }
  // Bumped by every [drop]. A unit settles against the queue it was handed
  // from: a refusal of an older lease's piece must not drop a newer one's.
  private var generation = 0

  val isEmpty: Boolean get() = units.isEmpty()
  val inFlightUnits: Int get() = inFlight

  /** Adds one committed string's events as ordered units. */
  fun enqueue(events: List<MirrorControlEvent>) {
    var index = 0
    while (index < events.size) {
      val down = events[index] as? MirrorControlEvent.Key
      val up = events.getOrNull(index + 1) as? MirrorControlEvent.Key
      if (down != null && down.down && up != null && !up.down && down.hidUsage == up.hidUsage) {
        units.addLast(listOf(down, up))
        index += 2
      } else {
        units.addLast(listOf(events[index]))
        index += 1
      }
    }
  }

  fun drop() {
    units.clear()
    generation += 1
  }

  /**
   * Joins [up] to the unit that still holds its down, so the pair is handed
   * over together and a drop removes both or neither. False once that unit is
   * already on the wire; the up then balances it by its own write.
   */
  fun pairRelease(up: MirrorControlEvent.Key): Boolean {
    for (index in units.indices.reversed()) {
      val unit = units[index]
      val last = unit.lastOrNull() as? MirrorControlEvent.Key ?: continue
      if (last.down && last.hidUsage == up.hidUsage) {
        units[index] = unit + up
        return true
      }
    }
    return false
  }

  /**
   * Hands over as many units as [freeWrites] allows. [isCurrent] is read
   * before each hand: when it turns false the rest is dropped. [hand] gets one
   * event and the settle callback for it, which the caller must run exactly
   * once with whether that write committed: a refused text run or key down
   * drops what is left, so a paste can lose its tail but never its middle.
   */
  fun pump(
    freeWrites: () -> Int,
    isCurrent: () -> Boolean,
    hand: (MirrorControlEvent, (Boolean) -> Unit) -> Unit,
  ) {
    if (pumping) return
    liveCheck = isCurrent
    liveHand = hand
    pumping = true
    try {
      while (true) {
        if (!liveCheck()) {
          drop()
          break
        }
        val unit = units.firstOrNull() ?: break
        if (inFlight >= maxInFlight || unit.size > freeWrites() - reserve) break
        units.removeFirst()
        inFlight += 1
        var remaining = unit.size
        var lost = false
        val mine = generation
        for (event in unit) {
          liveHand(event) { committed ->
            remaining -= 1
            if (!committed && (event is MirrorControlEvent.Text ||
                (event is MirrorControlEvent.Key && event.down))
            ) {
              lost = true
            }
            if (remaining == 0) {
              inFlight -= 1
              if (lost && generation == mine) drop()
              pump(freeWrites, liveCheck, liveHand)
            }
          }
        }
      }
    } finally {
      pumping = false
    }
  }

  companion object {
    /** At most this many units of one committed string are on the wire at once. */
    const val MAX_IN_FLIGHT = 2
    /** Writes the pacer leaves free for keys, releases and control messages. */
    const val RESERVE = 4
  }
}
