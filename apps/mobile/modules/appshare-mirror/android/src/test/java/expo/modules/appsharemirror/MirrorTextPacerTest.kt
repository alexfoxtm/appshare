package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The pacer on a slow fake link: a few units in flight, the queue's reserve
 * never taken, everything in order, and the link never closed by the paste.
 */
class MirrorTextPacerTest {
  private val paste = (0..<200).joinToString("") { "line $it\n" }

  /** A link with the control write budget (MirrorSession.MAX_CONTROL_WRITES) that settles only when told to. */
  private class SlowLink(private val budget: Int = 16) {
    val handed = mutableListOf<MirrorControlEvent>()
    private val settling = ArrayDeque<(Boolean) -> Unit>()
    var writes = 0
      private set
    var closed = false
      private set
    var minFree = budget
      private set

    val free: Int get() = budget - writes

    fun hand(event: MirrorControlEvent, settle: (Boolean) -> Unit) {
      if (writes >= budget) {
        closed = true
        return
      }
      writes += 1
      minFree = minOf(minFree, budget - writes)
      handed += event
      settling.addLast { committed ->
        writes -= 1
        settle(committed)
      }
    }

    fun settleOne(committed: Boolean = true) {
      settling.removeFirst().invoke(committed)
    }

    fun settleAll(committed: Boolean = true) {
      while (settling.isNotEmpty()) settleOne(committed)
    }
  }

  private fun pump(pacer: MirrorTextPacer, link: SlowLink, current: () -> Boolean = { true }) {
    pacer.pump(freeWrites = { link.free }, isCurrent = current, hand = link::hand)
  }

  private fun textOf(events: List<MirrorControlEvent>): String =
    events.filterIsInstance<MirrorControlEvent.Text>().joinToString("") { it.value }

  @Test
  fun twoHundredLinesArePacedWithinTheBudgetAndInOrder() {
    val pacer = MirrorTextPacer()
    val link = SlowLink()
    val events = MirrorCommittedText.events(paste)
    pacer.enqueue(events)
    pump(pacer, link)
    assertFalse("the paste never closes the link", link.closed)
    assertTrue("only a few units in flight: ${link.writes}", link.writes <= 4)
    assertTrue("the last places stay free: ${link.minFree}", link.minFree >= MirrorTextPacer.RESERVE)
    link.settleAll()
    assertEquals("every piece arrives", events.size, link.handed.size)
    assertEquals("in order", events.map(::tag), link.handed.map(::tag))
    assertFalse(link.closed)
  }

  @Test
  fun sixtyFourKibibytesWithLineBreaksAllArrive() {
    val pacer = MirrorTextPacer()
    val link = SlowLink()
    val big = ("a".repeat(8_191) + "\n").repeat(8)
    assertTrue("the 64 KiB text is exact", big.toByteArray(Charsets.UTF_8).size == 64 shl 10)
    val events = MirrorCommittedText.events(big)
    pacer.enqueue(events)
    pump(pacer, link)
    assertFalse(link.closed)
    link.settleAll()
    assertEquals(events.size, link.handed.size)
    assertEquals("a".repeat(8 * 8_191), textOf(link.handed))
    assertEquals(8, link.handed.count { it is MirrorControlEvent.Key && it.down })
    assertEquals(8, link.handed.count { it is MirrorControlEvent.Key && !it.down })
    assertFalse(link.closed)
  }

  @Test
  fun laterTypingWaitsBehindThePaste() {
    val pacer = MirrorTextPacer()
    val link = SlowLink()
    pacer.enqueue(MirrorCommittedText.events(paste))
    pump(pacer, link)
    repeat(30) { link.settleOne() }
    pacer.enqueue(MirrorCommittedText.events("typed"))
    link.settleAll()
    val typed = link.handed.indexOfLast { it is MirrorControlEvent.Text && it.value == "typed" }
    assertTrue("typed last", typed == link.handed.size - 1)
    assertFalse(link.closed)
  }

  @Test
  fun aPressDropsWhatIsLeft() {
    val pacer = MirrorTextPacer()
    val link = SlowLink()
    pacer.enqueue(MirrorCommittedText.events(paste))
    pump(pacer, link)
    repeat(20) { link.settleOne() }
    val before = link.handed.size
    pacer.drop()
    link.settleAll()
    assertTrue("nothing after the drop: ${link.handed.size} vs $before", link.handed.size - before <= 4)
    assertFalse(link.closed)
  }

  @Test
  fun aStopDropsWhatIsLeft() {
    val pacer = MirrorTextPacer()
    val link = SlowLink()
    var current = true
    pacer.enqueue(MirrorCommittedText.events(paste))
    pump(pacer, link, current = { current })
    repeat(20) { link.settleOne() }
    val before = link.handed.size
    current = false
    link.settleAll()
    assertTrue("nothing after the stop: ${link.handed.size} vs $before", link.handed.size - before <= 4)
    assertFalse(link.closed)
  }

  @Test
  fun aRefusedPieceEndsThePasteAtItsTail() {
    val pacer = MirrorTextPacer()
    val link = SlowLink()
    pacer.enqueue((0..<40).map { MirrorControlEvent.Text("piece$it") })
    pump(pacer, link)
    val handed = link.handed.size
    assertTrue("a few pieces are on the wire", handed > 0 && !pacer.isEmpty)
    // The first piece is refused: nothing after it may be typed, or a gap
    // would open in the middle; the pieces already handed are not recalled.
    link.settleOne(committed = false)
    assertTrue("the rest is dropped", pacer.isEmpty)
    // A replacement lease's queue is not dropped by an older unit's refusal.
    val next1 = MirrorControlEvent.Text("next1")
    val next2 = MirrorControlEvent.Text("next2")
    pacer.enqueue(listOf(next1, next2))
    pump(pacer, link)
    link.settleOne(committed = false)
    assertEquals("the replacement survives", next2, link.handed.last())
    link.settleAll()
  }

  @Test
  fun oneCharacterStaysWhole() {
    val pacer = MirrorTextPacer()
    val link = SlowLink()
    pacer.enqueue(MirrorCommittedText.events("a"))
    pump(pacer, link)
    link.settleAll()
    assertEquals(1, link.handed.size)
    assertEquals("a", textOf(link.handed))
  }

  @Test
  fun aKeyPressedDuringAPasteKeepsItsReleaseInTheSameUnit() {
    val pacer = MirrorTextPacer()
    val link = SlowLink()
    pacer.enqueue(MirrorCommittedText.events(paste))
    pump(pacer, link)
    val down = MirrorControlEvent.Key(MirrorHid.BACKSPACE, true, 0L)
    val up = MirrorControlEvent.Key(MirrorHid.BACKSPACE, false, 0L)
    // The down waits behind the text; its up joins that same unit.
    pacer.enqueue(listOf(down))
    assertTrue("the up joins its queued down", pacer.pairRelease(up))
    assertFalse("a second up has no queued down", pacer.pairRelease(up))
    link.settleAll()
    val index = link.handed.indexOf(down)
    assertTrue("the down arrived", index >= 0)
    assertEquals("the up follows its down", up, link.handed[index + 1])
    assertEquals("one up after one down", 1, link.handed.count { it == up })
    assertFalse(link.closed)
  }

  @Test
  fun aLateSettleUsesTheNewestLeaseCheckNotTheOneThatHandedIt() {
    val pacer = MirrorTextPacer()
    val link = SlowLink()
    var lease = "old"
    val handedFor = mutableListOf<String>()
    fun pumpFor(tag: String) = pacer.pump(
      freeWrites = { link.free },
      isCurrent = { lease == tag },
      hand = { event, settle ->
        handedFor += tag
        link.hand(event, settle)
      },
    )
    pacer.enqueue(listOf(MirrorControlEvent.Text("old")))
    pumpFor("old")
    assertEquals(listOf("old"), handedFor)
    // A new lease replaces the queue while the old unit is still in flight.
    lease = "new"
    pacer.drop()
    pacer.enqueue(listOf(MirrorControlEvent.Text("new1"), MirrorControlEvent.Text("new2")))
    pumpFor("new")
    // The old unit settles: it must re-enter with the newest check and hand,
    // or it would drop the replacement lease's text.
    link.settleOne()
    assertEquals(listOf("old", "new", "new"), handedFor)
    assertEquals("new2", (link.handed.last() as MirrorControlEvent.Text).value)
  }

  private companion object {
    fun tag(event: MirrorControlEvent): String = when (event) {
      is MirrorControlEvent.Text -> "t:${event.value}"
      is MirrorControlEvent.Key -> "k:${event.hidUsage}:${event.down}"
      is MirrorControlEvent.Pointer -> "p:${event.action}"
      is MirrorControlEvent.Scroll -> "s"
    }
  }
}
