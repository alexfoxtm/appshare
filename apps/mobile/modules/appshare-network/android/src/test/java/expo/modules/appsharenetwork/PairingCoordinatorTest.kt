package expo.modules.appsharenetwork

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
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
  private val fingerprint = ByteArray(32) { 0xab.toByte() }
  private val home = FakePairingHome()

  /** What a real exchange does around the two votes: admission first, then the Mac's yes. */
  private fun grant(io: AttemptIo, persist: (PairedMac) -> Unit, mac: PairedMac = mac()) {
    io.mintIdentity()
    io.macGranted()
    persist(mac)
  }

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

  private fun comparison(
    closed: AtomicBoolean = AtomicBoolean(false),
    sent: ByteArrayOutputStream = ByteArrayOutputStream(),
  ): PairComparison = PairComparison("123456", sent, Closeable { closed.set(true) })

  private fun coordinator(
    executor: Executor = Executor { it.run() },
    exchange: (NetworkPairInvite, (PairComparison) -> Unit, (PairedMac) -> Unit, AttemptIo) -> PairResult,
    home: NetworkPairingHome? = this.home,
    publish: (PairingState) -> Unit = {},
    releaseBridge: (NetBridge) -> Unit = {},
    schedule: DeadlineScheduler = RecordingScheduler(),
    answers: Executor = Executor { it.run() },
    now: () -> Long = System::currentTimeMillis,
  ) = PairingCoordinator(
    executor = executor,
    exchange = exchange,
    home = { home },
    publish = publish,
    releaseBridge = releaseBridge,
    now = now,
    schedule = schedule,
    answers = answers,
  )

  @Test
  fun aComparedGrantSavesInTheHomeList() {
    val states = mutableListOf<PairingState>()
    val scheduler = RecordingScheduler()
    val ref = AtomicReference<PairingCoordinator>()
    val coordinator = coordinator(
      exchange = { _, compare, persist, io ->
        compare(comparison())
        assertTrue(ref.get().accept(ref.get().snapshot().attempt!!))
        grant(io, persist)
        PairResult(mapOf("ok" to true, "compared" to true))
      },
      publish = { states += it },
      schedule = scheduler,
    )
    ref.set(coordinator)

    assertTrue(coordinator.start(invite(), "node-1", "Studio"))

    assertEquals(PairingState.SUCCEEDED, coordinator.snapshot().phase)
    assertEquals(listOf(FakePairingHome.Row(mac().macID, "node-1", "Studio")), home.rows)
    assertEquals(1, scheduler.closed)
    assertTrue(states.any { it.phase == PairingState.COMPARING && it.code == "123456" && it.attempt != null })
  }

  @Test
  fun anEarlyDeclineSettlesOnceAndSavesNothing() {
    val closed = AtomicBoolean(false)
    val ref = AtomicReference<PairingCoordinator>()
    val coordinator = coordinator(
      exchange = { _, compare, _, _ ->
        compare(comparison(closed))
        assertTrue(ref.get().decline(ref.get().snapshot().attempt!!))
        throw Pairing.Declined()
      },
    )
    ref.set(coordinator)

    assertTrue(coordinator.start(invite(), "node-1", "Studio"))

    assertEquals(PairingState.FAILED, coordinator.snapshot().phase)
    assertEquals("declined", coordinator.snapshot().error)
    assertTrue(home.rows.isEmpty())
    assertTrue(closed.get())
  }

  @Test
  fun aCancelBeforeTheSaveWinsAndSavesNothing() {
    val ref = AtomicReference<PairingCoordinator>()
    val coordinator = coordinator(
      exchange = { _, compare, persist, io ->
        io.mintIdentity()
        compare(comparison())
        ref.get().cancel()
        io.macGranted()
        persist(mac())
        PairResult(mapOf("ok" to true))
      },
    )
    ref.set(coordinator)

    assertTrue(coordinator.start(invite(), "node-1", "Studio"))

    assertEquals(PairingState.FAILED, coordinator.snapshot().phase)
    assertEquals("cancelled", coordinator.snapshot().error)
    assertTrue(home.rows.isEmpty())
  }

  @Test
  fun aCancelWhileTheMacsAnswerIsReadIsReportedByTheAnswer() {
    val scheduler = RecordingScheduler()
    val coordinator = coordinator(
      schedule = scheduler,
      exchange = { _, compare, _, io ->
        compare(comparison())
        // The Mac's ok is in the bytes just read; the phone has not recorded it when the deadline lands.
        io.answer {
          scheduler.fire()
          io.macGranted()
          PairResult(mapOf("ok" to true))
        }
      },
    )

    assertTrue(coordinator.start(invite(), "node-1", null))

    assertEquals(PairingState.FAILED, coordinator.snapshot().phase)
    assertEquals("unconfirmed", coordinator.snapshot().error)
  }

  @Test
  fun aCancelWhileTheAnswerIsReadWithoutAGrantStaysPlain() {
    val scheduler = RecordingScheduler()
    val coordinator = coordinator(
      schedule = scheduler,
      exchange = { _, compare, _, io ->
        compare(comparison())
        io.answer {
          scheduler.fire()
          PairResult(emptyMap())
        }
      },
    )

    assertTrue(coordinator.start(invite(), "node-1", null))

    assertEquals(PairingState.FAILED, coordinator.snapshot().phase)
    assertEquals("timeout", coordinator.snapshot().error)
  }

  @Test
  fun aFailedDurableWriteIsNotASuccess() {
    val states = mutableListOf<PairingState>()
    val ref = AtomicReference<PairingCoordinator>()
    home.afterCommit = { throw IOException("disk full") }
    val coordinator = coordinator(
      exchange = { _, compare, persist, io ->
        compare(comparison())
        assertTrue(ref.get().accept(ref.get().snapshot().attempt!!))
        grant(io, persist)
        PairResult(mapOf("ok" to true))
      },
      publish = { states += it },
    )
    ref.set(coordinator)

    assertTrue(coordinator.start(invite(), "node-1", "Studio"))

    assertEquals(PairingState.FAILED, coordinator.snapshot().phase)
    assertEquals("unconfirmed", coordinator.snapshot().error)
    assertFalse(states.any { it.phase == PairingState.SUCCEEDED })
  }

  @Test
  fun theDeadlineClosesTheAttemptOnce() {
    val scheduler = RecordingScheduler()
    val coordinator = coordinator(
      exchange = { _, compare, _, _ ->
        compare(comparison())
        scheduler.fire()
        PairResult(mapOf("ok" to true))
      },
      schedule = scheduler,
    )

    assertTrue(coordinator.start(invite(), "node-1", "Studio"))

    assertEquals(PairingState.FAILED, coordinator.snapshot().phase)
    assertEquals("timeout", coordinator.snapshot().error)
    assertTrue(home.rows.isEmpty())
  }

  @Test
  fun aBlockedOpenIsSettledByTheDeadlineAndMintsNothing() {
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
          grant(io, persist)
          PairResult(mapOf("ok" to true))
        },
        schedule = scheduler,
      )
      assertTrue(coordinator.start(invite(), "node-1", "Studio"))
      assertTrue(entered.await(5, TimeUnit.SECONDS))
      scheduler.fire()
      assertEquals("timeout", coordinator.snapshot().error)
      release.countDown()
      pool.shutdown()
      assertTrue(pool.awaitTermination(5, TimeUnit.SECONDS))
      assertEquals(0, home.admissions)
      assertTrue(home.rows.isEmpty())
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
    val ref = AtomicReference<PairingCoordinator>()
    val superseded = AtomicBoolean(false)
    val coordinator = coordinator(
      exchange = { _, compare, persist, io ->
        io.mintIdentity()
        compare(comparison())
        assertTrue(ref.get().accept(ref.get().snapshot().attempt!!))
        if (superseded.compareAndSet(false, true)) {
          ref.get().start(invite("cc".repeat(32)), "node-1", null)
        }
        io.macGranted()
        persist(mac())
        PairResult(mapOf("ok" to true))
      },
    )
    ref.set(coordinator)

    coordinator.start(invite("dd".repeat(32)), "node-1", null)

    assertEquals(1, home.rows.size)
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

  @Test
  fun withoutASavedMacListNothingIsContactedOrAdmitted() {
    val coordinator = coordinator(home = null, exchange = { _, _, _, _ -> error("must not run") })

    assertTrue(coordinator.start(invite(), "node-1", null))

    assertEquals("unavailable", coordinator.snapshot().error)
  }

  @Test
  fun aSavedMacIsRefusedBeforeTheNetworkIsAsked() {
    for (code in listOf("duplicate", "re-pair-required", "unavailable")) {
      home.duringCheck = { throw PairingRefused(code) }
      val coordinator = coordinator(exchange = { _, _, _, _ -> error("must not run") })

      assertTrue(coordinator.start(invite(), "node-1", null))

      assertEquals(code, coordinator.snapshot().error)
      assertEquals(code, PairingScanPolicy.safeFailure(code))
      assertEquals(0, home.admissions)
    }
  }

  @Test
  fun anAttemptIsAdmittedOnce() {
    var second: Result<Any>? = null
    val coordinator = coordinator(exchange = { _, _, _, io ->
      io.mintIdentity()
      second = runCatching { io.mintIdentity() }
      PairResult(emptyMap())
    })

    assertTrue(coordinator.start(invite(), "node-1", null))
    assertTrue(second!!.isFailure)
  }

  @Test
  fun codesMatchIsNotSentOnceTheAttemptEnded() {
    val answers = QueuedExecutor()
    val sent = ByteArrayOutputStream()
    val ref = AtomicReference<PairingCoordinator>()
    val coordinator = coordinator(
      answers = answers,
      exchange = { _, compare, _, _ ->
        compare(comparison(sent = sent))
        val id = ref.get().snapshot().attempt!!
        assertTrue(ref.get().accept(id))
        assertTrue(ref.get().cancel(id))
        answers.runNext()
        PairResult(emptyMap())
      },
    )
    ref.set(coordinator)

    assertTrue(coordinator.start(invite(), "node-1", null))

    // Nothing left the phone, so the Mac cannot trust it and the plain reason is true.
    assertEquals(0, sent.size())
    assertEquals("cancelled", coordinator.snapshot().error)
  }

  @Test
  fun aLostResultAfterCodesMatchIsUnconfirmedAndARefusalIsNot() {
    fun outcome(after: (PairingCoordinator, RecordingScheduler, AttemptIo) -> PairResult): String? {
      val scheduler = RecordingScheduler()
      val ref = AtomicReference<PairingCoordinator>()
      val coordinator = coordinator(
        schedule = scheduler,
        exchange = { _, compare, _, io ->
          compare(comparison())
          assertTrue(ref.get().accept(ref.get().snapshot().attempt!!))
          after(ref.get(), scheduler, io)
        },
      )
      ref.set(coordinator)
      assertTrue(coordinator.start(invite(), "node-1", null))
      return coordinator.snapshot().error
    }

    assertEquals("unconfirmed", outcome { it, _, _ -> it.cancel(); throw IOException("closed") })
    assertEquals("unconfirmed", outcome { _, timer, _ -> timer.fire(); throw IOException("closed") })
    assertEquals("unconfirmed", outcome { _, _, _ -> throw IOException("connection reset") })
    assertEquals("declined", outcome { _, _, _ -> PairResult(mapOf("ok" to false, "reason" to "declined")) })
  }

  @Test
  fun aMacThatPairedWithoutOurYesIsUnconfirmedAndNeverSaved() {
    val coordinator = coordinator(exchange = { _, compare, persist, io ->
      compare(comparison())
      grant(io, persist)
      PairResult(mapOf("ok" to true))
    })

    assertTrue(coordinator.start(invite(), "node-1", null))

    assertEquals("unconfirmed", coordinator.snapshot().error)
    assertTrue(home.rows.isEmpty())
  }

  @Test
  fun aGrantForAnotherMacIsNeverSaved() {
    val ref = AtomicReference<PairingCoordinator>()
    val coordinator = coordinator(exchange = { _, compare, persist, io ->
      compare(comparison())
      assertTrue(ref.get().accept(ref.get().snapshot().attempt!!))
      val other = ByteArray(32) { 5 }
      grant(io, persist, PairedMac(MacId.make(other), "Other", other, ByteArray(32) { 1 }, nodeID = "node-1"))
      PairResult(mapOf("ok" to true))
    })
    ref.set(coordinator)

    assertTrue(coordinator.start(invite(), "node-1", null))

    assertEquals("unconfirmed", coordinator.snapshot().error)
    assertTrue(home.rows.isEmpty())
  }

  @Test
  fun theOwnershipLockIsFreeWhileTheListAndTheTransportBlock() {
    val ref = AtomicReference<PairingCoordinator>()
    val other = Executors.newSingleThreadExecutor()
    var probes = 0
    val probe = {
      probes++
      other.submit { ref.get().snapshot() }.get(5, TimeUnit.SECONDS)
      Unit
    }
    try {
      home.duringCheck = probe
      home.duringAdmit = probe
      home.beforeCommit = probe
      home.afterCommit = probe
      val coordinator = coordinator(
        releaseBridge = { probe() },
        exchange = { _, compare, persist, io ->
          io.attachBridge(NetBridge(9, "handle", ByteArray(32) { 1 }))
          compare(comparison())
          assertTrue(ref.get().accept(ref.get().snapshot().attempt!!))
          grant(io, persist)
          PairResult(mapOf("ok" to true))
        },
      )
      ref.set(coordinator)

      assertTrue(coordinator.start(invite(), "node-1", null))

      assertEquals(PairingState.SUCCEEDED, coordinator.snapshot().phase)
      assertEquals(5, probes)
    } finally {
      other.shutdownNow()
    }
  }

  @Test
  fun whateverLosesToTheCommitChangesNothing() {
    val states = mutableListOf<PairingState>()
    val scheduler = RecordingScheduler()
    val ref = AtomicReference<PairingCoordinator>()
    home.afterCommit = {
      assertFalse(ref.get().cancel())
      assertFalse(ref.get().cancelAll("stopped"))
      scheduler.fire()
      assertFalse(ref.get().start(invite("bb".repeat(32)), "node-1", null))
    }
    val coordinator = coordinator(
      schedule = scheduler,
      publish = { states += it },
      exchange = { _, compare, persist, io ->
        compare(comparison())
        assertTrue(ref.get().accept(ref.get().snapshot().attempt!!))
        grant(io, persist)
        PairResult(mapOf("ok" to true))
      },
    )
    ref.set(coordinator)

    assertTrue(coordinator.start(invite(), "node-1", null))

    assertEquals(1, home.rows.size)
    assertEquals(
      listOf(PairingState.WAITING, PairingState.COMPARING, PairingState.SUCCEEDED),
      states.map { it.phase },
    )
  }
}
