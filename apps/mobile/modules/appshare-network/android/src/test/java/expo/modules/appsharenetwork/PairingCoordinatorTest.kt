package expo.modules.appsharenetwork

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.DeviceIdentity
import sill.protocol.MacId
import sill.protocol.NetBridge
import sill.protocol.PairComparison
import sill.protocol.PairResult
import sill.protocol.PairedMac
import sill.protocol.Pairing
import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/** Attempt ownership, prompt binding, comparison, deadline and durable-save boundaries. */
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

  private fun coordinator(
    executor: Executor = Executor { it.run() },
    exchange: (NetworkPairInvite, (PairComparison) -> Unit, (PairedMac) -> Unit, AttemptIo) -> PairResult,
    persist: (PairedMac) -> Unit = {},
    identity: () -> DeviceIdentity = { error("must not mint") },
    publish: (PairingState) -> Unit = {},
    releaseBridge: (NetBridge) -> Unit = {},
    schedule: DeadlineScheduler = RecordingScheduler(),
    answers: Executor = Executor { it.run() },
    now: () -> Long = System::currentTimeMillis,
  ) = PairingCoordinator(
    executor = executor,
    exchange = exchange,
    persist = persist,
    identity = identity,
    publish = publish,
    releaseBridge = releaseBridge,
    now = now,
    schedule = schedule,
    answers = answers,
  )

  @Test
  fun aComparedGrantSavesInsideTheFence() {
    val saved = mutableListOf<PairedMac>()
    val states = mutableListOf<PairingState>()
    val scheduler = RecordingScheduler()
    val ref = AtomicReference<PairingCoordinator>()
    val coordinator = coordinator(
      exchange = { _, compare, persist, _ ->
        val line = comparison()
        compare(line)
        assertTrue(ref.get().accept(ref.get().snapshot().attempt!!))
        persist(mac())
        PairResult(mapOf("ok" to true, "compared" to true))
      },
      persist = { saved += it },
      publish = { states += it },
      schedule = scheduler,
    )
    ref.set(coordinator)

    assertTrue(coordinator.start(invite(), "node-1", "Studio"))

    assertEquals(PairingState.SUCCEEDED, coordinator.snapshot().phase)
    assertEquals(1, saved.size)
    assertEquals(1, scheduler.closed)
    assertTrue(states.any { it.phase == PairingState.COMPARING && it.code == "123456" && it.attempt != null })
  }

  @Test
  fun anEarlyDeclineSettlesOnceAndSavesNothing() {
    val saved = mutableListOf<PairedMac>()
    val closed = AtomicBoolean(false)
    val ref = AtomicReference<PairingCoordinator>()
    val coordinator = coordinator(
      exchange = { _, compare, _, _ ->
        compare(comparison(closed))
        assertTrue(ref.get().decline(ref.get().snapshot().attempt!!))
        throw Pairing.Declined()
      },
      persist = { saved += it },
    )
    ref.set(coordinator)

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
    val coordinator = coordinator(
      exchange = { _, compare, persist, _ ->
        compare(comparison())
        ref.get().cancel()
        persist(mac())
        PairResult(mapOf("ok" to true))
      },
      persist = { saved += it },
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
    val coordinator = coordinator(
      exchange = { _, compare, persist, _ ->
        val line = comparison()
        compare(line)
        persist(mac())
        PairResult(mapOf("ok" to true))
      },
      persist = { throw IOException("disk full") },
      publish = { states += it },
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
    val coordinator = coordinator(
      exchange = { _, compare, _, _ ->
        compare(comparison())
        scheduler.fire()
        PairResult(mapOf("ok" to true))
      },
      persist = { saved += it },
      schedule = scheduler,
    )

    assertTrue(coordinator.start(invite(), "node-1", "Studio"))

    assertEquals(PairingState.FAILED, coordinator.snapshot().phase)
    assertEquals("timeout", coordinator.snapshot().error)
    assertTrue(saved.isEmpty())
  }

  @Test
  fun aBlockedOpenIsSettledByTheDeadlineAndMintsNothing() {
    val saved = mutableListOf<PairedMac>()
    val entered = CountDownLatch(1)
    val release = CountDownLatch(1)
    val scheduler = RecordingScheduler()
    val pool = Executors.newSingleThreadExecutor()
    try {
      val coordinator = coordinator(
        executor = pool,
        exchange = { _, _, persist, io ->
          entered.countDown()
          release.await(5, TimeUnit.SECONDS)
          io.requireActive()
          persist(mac())
          PairResult(mapOf("ok" to true))
        },
        persist = { saved += it },
        schedule = scheduler,
      )
      assertTrue(coordinator.start(invite(), "node-1", "Studio"))
      assertTrue(entered.await(5, TimeUnit.SECONDS))
      scheduler.fire()
      assertEquals("timeout", coordinator.snapshot().error)
      release.countDown()
      pool.shutdown()
      assertTrue(pool.awaitTermination(5, TimeUnit.SECONDS))
      assertTrue(saved.isEmpty())
    } finally {
      pool.shutdownNow()
    }
  }

  @Test
  fun aBlockedOpenIsSettledByCancel() {
    val entered = CountDownLatch(1)
    val release = CountDownLatch(1)
    val pool = Executors.newSingleThreadExecutor()
    try {
      val coordinator = coordinator(
        executor = pool,
        exchange = { _, _, _, io ->
          entered.countDown()
          release.await(5, TimeUnit.SECONDS)
          io.requireActive()
          PairResult(mapOf("ok" to true))
        },
      )
      assertTrue(coordinator.start(invite(), "node-1", "Studio"))
      assertTrue(entered.await(5, TimeUnit.SECONDS))
      assertTrue(coordinator.cancel(reason = "stopped"))
      assertEquals("stopped", coordinator.snapshot().error)
      release.countDown()
      pool.shutdown()
      assertTrue(pool.awaitTermination(5, TimeUnit.SECONDS))
    } finally {
      pool.shutdownNow()
    }
  }

  @Test
  fun onlyTheNewestQueuedAttemptRuns() {
    val queued = QueuedExecutor()
    var now = 1_000L
    val retired = invite("aa".repeat(32), now = now)
    val replacement = invite("bb".repeat(32), now = now)
    val retiredSecret = retired.secretForPairing()
    val replacementSecret = replacement.secretForPairing()
    val exchanges = mutableListOf<NetworkPairInvite>()
    var remaining: Long? = null
    val coordinator = coordinator(
      executor = queued,
      exchange = { invite, _, _, io ->
        exchanges += invite
        remaining = io.dialTimeoutMs()
        PairResult(emptyMap())
      },
      now = { now },
    )

    assertTrue(coordinator.start(retired, "node-1", null))
    assertTrue(coordinator.start(replacement, "node-1", null))
    val waiting = coordinator.snapshot()
    assertTrue(retiredSecret.all { it == 0.toByte() })
    assertEquals(2, queued.queue.size)
    queued.runNext()
    assertEquals(waiting, coordinator.snapshot())
    assertTrue(replacementSecret.all { it == 0xbb.toByte() })
    now += 5_000
    queued.runNext()

    assertEquals(listOf(replacement), exchanges)
    assertEquals(PairingCoordinator.ATTEMPT_DEADLINE_MS - 5_000, remaining)
    assertTrue(replacementSecret.all { it == 0.toByte() })
  }

  @Test
  fun anExpiredOrMisaddressedInviteDoesNotChangeTheVisibleState() {
    val coordinator = coordinator(
      executor = Executor { error("must not run") },
      exchange = { _, _, _, _ -> error("must not run") },
      now = { 90_000 },
    )

    assertFalse(coordinator.start(invite(now = 0), "node-1", null))
    assertEquals(PairingState.IDLE, coordinator.snapshot().phase)
    assertEquals(null, coordinator.snapshot().error)

    assertFalse(coordinator.start(invite(now = 0), "node-2", null))
    assertEquals(PairingState.IDLE, coordinator.snapshot().phase)
    assertEquals(null, coordinator.snapshot().error)
  }

  @Test
  fun forgetAndResetReportTheirDurableOutcome() {
    val coordinator = coordinator(exchange = { _, _, _, _ -> PairResult(emptyMap()) })

    assertEquals(mapOf("ok" to true), coordinator.forget("node-1") { true })
    assertEquals(mapOf("ok" to false, "error" to "storage"), coordinator.forget("node-1") { false })
    assertEquals(mapOf("ok" to true), coordinator.reset(clear = { true }, forgetKey = { true }))
    assertEquals(mapOf("ok" to false, "error" to "storage"), coordinator.reset(clear = { true }, forgetKey = { false }))
    // A failed clear never deletes the key.
    var keyTouched = false
    assertEquals(
      mapOf("ok" to false, "error" to "storage"),
      coordinator.reset(clear = { false }, forgetKey = { keyTouched = true; true }),
    )
    assertFalse(keyTouched)
  }

  @Test
  fun aSupersededAttemptPublishesNoLateSuccess() {
    val saved = mutableListOf<PairedMac>()
    val ref = AtomicReference<PairingCoordinator>()
    val superseded = AtomicBoolean(false)
    val coordinator = coordinator(
      exchange = { _, compare, persist, _ ->
        compare(comparison())
        if (superseded.compareAndSet(false, true)) {
          ref.get().start(invite("cc".repeat(32)), "node-1", null)
        }
        persist(mac())
        PairResult(mapOf("ok" to true))
      },
      persist = { saved += it },
    )
    ref.set(coordinator)

    coordinator.start(invite("dd".repeat(32)), "node-1", null)

    assertEquals(1, saved.size)
    assertEquals(PairingState.SUCCEEDED, coordinator.snapshot().phase)
  }

  @Test
  fun aStalePromptCannotAcceptTheNewerAttempt() {
    val lines = mutableListOf<PairComparison>()
    val ref = AtomicReference<PairingCoordinator>()
    var first = true
    val coordinator = coordinator(
      exchange = { _, compare, _, _ ->
        val line = comparison()
        lines += line
        compare(line)
        val mine = ref.get().snapshot().attempt!!
        if (first) {
          first = false
          // A second scan supersedes this attempt while its card is up.
          ref.get().start(invite("ee".repeat(32)), "node-1", null)
          // The old card's tap carries the old id and must not reach the new attempt.
          assertFalse(ref.get().accept(mine))
        } else {
          // The new card's own tap is accepted.
          assertTrue(ref.get().accept(mine))
        }
        PairResult(emptyMap())
      },
    )
    ref.set(coordinator)

    coordinator.start(invite("ff".repeat(32)), "node-1", null)

    assertEquals(2, lines.size)
    assertFalse(lines[0].accepted)
    assertTrue(lines[0].declined)
  }
}
