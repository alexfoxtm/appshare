package expo.modules.appsharenetwork

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.MacId
import sill.protocol.PairComparison
import sill.protocol.PairResult
import sill.protocol.PairedMac
import sill.protocol.Pairing
import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.io.IOException
import java.util.concurrent.Executor
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/** Attempt ownership, comparison, deadline and durable-save boundaries. */
class PairingCoordinatorTest {
  private val fingerprint = ByteArray(32) { (it + 3).toByte() }

  private fun mac(node: String = "node-1") = PairedMac(
    macID = MacId.make(fingerprint),
    name = "Studio",
    fingerprint = fingerprint,
    recognitionKey = ByteArray(32) { 1 },
    nodeID = node,
  )

  private fun invite(secretHex: String = "aa".repeat(32), node: String = "node-1", now: Long = System.currentTimeMillis()) =
    requireNotNull(
      NetworkPairInvite.parse(
        "appshare://network-pair?v=1&node=$node&pin=${"ab".repeat(32)}&secret=$secretHex",
        now,
      ),
    )

  private class RecordingScheduler : DeadlineScheduler {
    var task: (() -> Unit)? = null
    var closed = 0
      private set

    override fun schedule(delayMs: Long, task: () -> Unit): AutoCloseable {
      this.task = task
      return AutoCloseable { closed += 1 }
    }

    fun fire() {
      task?.invoke()
    }
  }

  private class QueuedExecutor : Executor {
    val queue = ArrayDeque<Runnable>()
    override fun execute(command: Runnable) {
      queue.addLast(command)
    }

    fun runNext() = queue.removeFirst().run()
  }

  private fun comparison(closed: AtomicBoolean = AtomicBoolean(false)): PairComparison =
    PairComparison("123456", ByteArrayOutputStream(), Closeable { closed.set(true) })

  @Test
  fun aComparedGrantSavesInsideTheFence() {
    val saved = mutableListOf<PairedMac>()
    val states = mutableListOf<PairingState>()
    val scheduler = RecordingScheduler()
    val coordinator = PairingCoordinator(
      executor = Executor { it.run() },
      exchange = { _, compare, persist ->
        val line = comparison()
        compare(line)
        line.accept()
        persist(mac())
        PairResult(mapOf("ok" to true, "compared" to true))
      },
      persist = { saved += it },
      publish = { states += it },
      schedule = scheduler,
    )

    assertTrue(coordinator.start(invite(), "node-1", "Studio"))

    assertEquals(PairingState.SUCCEEDED, coordinator.snapshot().phase)
    assertEquals(1, saved.size)
    assertEquals(1, scheduler.closed)
    assertTrue(states.any { it.phase == PairingState.COMPARING && it.code == "123456" })
  }

  @Test
  fun anEarlyDeclineSettlesOnceAndSavesNothing() {
    val saved = mutableListOf<PairedMac>()
    val closed = AtomicBoolean(false)
    val coordinator = PairingCoordinator(
      executor = Executor { it.run() },
      exchange = { _, compare, _ ->
        compare(comparison(closed))
        throw Pairing.Declined()
      },
      persist = { saved += it },
      publish = {},
      schedule = RecordingScheduler(),
    )

    assertTrue(coordinator.start(invite(), "node-1", "Studio"))

    assertEquals(PairingState.FAILED, coordinator.snapshot().phase)
    assertEquals("declined", coordinator.snapshot().error)
    assertTrue(saved.isEmpty())
    assertTrue(closed.get())
  }

  @Test
  fun aCancelBeforeTheSaveWinsAndSavesNothing() {
    val saved = mutableListOf<PairedMac>()
    val ref = AtomicReference<PairingCoordinator>()
    val coordinator = PairingCoordinator(
      executor = Executor { it.run() },
      exchange = { _, compare, persist ->
        compare(comparison())
        ref.get().cancel()
        persist(mac())
        PairResult(mapOf("ok" to true))
      },
      persist = { saved += it },
      publish = {},
      schedule = RecordingScheduler(),
    )
    ref.set(coordinator)

    assertTrue(coordinator.start(invite(), "node-1", "Studio"))

    assertEquals(PairingState.FAILED, coordinator.snapshot().phase)
    assertEquals("cancelled", coordinator.snapshot().error)
    assertTrue(saved.isEmpty())
  }

  @Test
  fun aFailedDurableWriteIsNotASuccess() {
    val states = mutableListOf<PairingState>()
    val coordinator = PairingCoordinator(
      executor = Executor { it.run() },
      exchange = { _, compare, persist ->
        val line = comparison()
        compare(line)
        line.accept()
        persist(mac())
        PairResult(mapOf("ok" to true, "compared" to true))
      },
      persist = { throw IOException("disk full") },
      publish = { states += it },
      schedule = RecordingScheduler(),
    )

    assertTrue(coordinator.start(invite(), "node-1", "Studio"))

    assertEquals(PairingState.FAILED, coordinator.snapshot().phase)
    assertEquals("storage", coordinator.snapshot().error)
    assertFalse(states.any { it.phase == PairingState.SUCCEEDED })
  }

  @Test
  fun theDeadlineClosesTheAttemptOnce() {
    val saved = mutableListOf<PairedMac>()
    val scheduler = RecordingScheduler()
    val coordinator = PairingCoordinator(
      executor = Executor { it.run() },
      exchange = { _, compare, _ ->
        compare(comparison())
        scheduler.fire()
        PairResult(mapOf("ok" to true))
      },
      persist = { saved += it },
      publish = {},
      schedule = scheduler,
    )

    assertTrue(coordinator.start(invite(), "node-1", "Studio"))

    assertEquals(PairingState.FAILED, coordinator.snapshot().phase)
    assertEquals("timeout", coordinator.snapshot().error)
    assertTrue(saved.isEmpty())
  }

  @Test
  fun onlyTheNewestQueuedAttemptRuns() {
    val queued = QueuedExecutor()
    var exchanges = 0
    val coordinator = PairingCoordinator(
      executor = queued,
      exchange = { _, _, _ ->
        exchanges += 1
        PairResult(emptyMap())
      },
      persist = {},
      publish = {},
      schedule = RecordingScheduler(),
    )

    assertTrue(coordinator.start(invite("aa".repeat(32)), "node-1", null))
    assertTrue(coordinator.start(invite("bb".repeat(32)), "node-1", null))
    assertEquals(2, queued.queue.size)
    queued.runNext()
    queued.runNext()

    assertEquals(1, exchanges)
  }

  @Test
  fun anExpiredOrMisaddressedInviteIsRefusedBeforeAnyRun() {
    val scheduler = RecordingScheduler()
    val coordinator = PairingCoordinator(
      executor = Executor { error("must not run") },
      exchange = { _, _, _ -> error("must not run") },
      persist = {},
      publish = {},
      now = { 90_000 },
      schedule = scheduler,
    )

    assertFalse(coordinator.start(invite(now = 0), "node-1", null))
    assertEquals("expired", coordinator.snapshot().error)

    val other = invite(now = 0)
    assertFalse(PairingCoordinator(
      executor = Executor { error("must not run") },
      exchange = { _, _, _ -> error("must not run") },
      persist = {},
      publish = {},
      now = { 0 },
      schedule = scheduler,
    ).start(other, "node-2", null))
  }

  @Test
  fun forgetAndResetReportTheirDurableOutcome() {
    val coordinator = PairingCoordinator(
      executor = Executor { it.run() },
      exchange = { _, _, _ -> PairResult(emptyMap()) },
      persist = {},
      publish = {},
      schedule = RecordingScheduler(),
    )

    assertEquals(mapOf("ok" to true), coordinator.forget("node-1") { true })
    assertEquals(
      mapOf("ok" to false, "error" to "storage"),
      coordinator.forget("node-1") { false },
    )
    assertEquals(mapOf("ok" to true), coordinator.reset(clear = { true }, forgetKey = { true }))
    assertEquals(
      mapOf("ok" to false, "error" to "storage"),
      coordinator.reset(clear = { true }, forgetKey = { false }),
    )
  }

  @Test
  fun aSupersededAttemptPublishesNoLateSuccess() {
    val saved = mutableListOf<PairedMac>()
    val ref = AtomicReference<PairingCoordinator>()
    val superseded = AtomicBoolean(false)
    val coordinator = PairingCoordinator(
      executor = Executor { it.run() },
      exchange = { _, compare, persist ->
        compare(comparison())
        // A second scan arrives while this one is comparing. Only once:
        // the inner attempt runs recursively on this thread.
        if (superseded.compareAndSet(false, true)) {
          ref.get().start(invite("cc".repeat(32)), "node-1", null)
        }
        persist(mac())
        PairResult(mapOf("ok" to true))
      },
      persist = { saved += it },
      publish = {},
      schedule = RecordingScheduler(),
    )
    ref.set(coordinator)

    coordinator.start(invite("dd".repeat(32)), "node-1", null)

    // The inner attempt committed once; the superseded outer one saved nothing.
    assertEquals(1, saved.size)
    assertEquals(PairingState.SUCCEEDED, coordinator.snapshot().phase)
  }
}
