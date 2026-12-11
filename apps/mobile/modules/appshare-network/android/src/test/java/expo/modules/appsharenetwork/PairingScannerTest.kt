package expo.modules.appsharenetwork

import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.nio.ByteBuffer
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.MacId
import sill.protocol.PairComparison
import sill.protocol.PairResult
import sill.protocol.PairedMac

class PairingScannerTest {
  @Test
  fun syntheticQrRequiresConsentAndReturnsTheRecordThatWonTheSaveFence() {
    assertNull(PairingScanPolicy.gate(30, { true }, { true }, { true }))
    val fixture = Fixture()
    val scan = fixture.open()
    val scanned = scan.camera.scan(PEER)
    assertEquals(PairingScanPrompt.Consent(MacId.make(pin)), scan.prompts.last())
    assertEquals(1, scan.camera.stops)
    assertEquals(0, fixture.preparations)
    assertEquals(0, fixture.writes)
    scan.session.consent()
    fixture.admissions.drain()
    fixture.votes = {
      scan.drain()
      assertEquals(PairingScanPrompt.Compare(1, "012345"), scan.prompts.last())
      scan.session.answer(99, true)
      assertEquals(PairingScanPrompt.Compare(1, "012345"), scan.prompts.last())
      scan.session.answer(1, true)
      fixture.actions.drain()
      assertEquals(emptyList<String>(), scan.replies)
    }
    fixture.afterSave = {
      assertEquals(1, fixture.writes)
      assertEquals(scanned.macID, fixture.store.find(PEER)?.macID)
      fixture.admission.cancelAll(fixture.coordinator, "stopped")
      scan.session.close()
      // The native caller must receive the saved record even if it is undone before UI delivery.
      assertTrue(fixture.store.forget(PEER))
    }
    fixture.exchanges.drain()
    scan.drain()

    assertEquals(listOf(
      PairingScanUpdate.Admitted(1), PairingScanUpdate.Compare(1, "012345"),
      PairingScanUpdate.Saved(1, record),
    ), scan.updates)
    assertTrue((scan.updates.last() as PairingScanUpdate.Saved).record === fixture.lastPersisted)
    assertEquals(1, scan.dismissed)
    assertEquals(listOf(
      """{"ok":true,"peer":"fixture-mac","appId":"000G40R40M30E209","macKey":"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8","environmentId":"appshare-fixture-mac"}""",
    ), scan.replies)
    assertEquals(
      mapOf("phase" to PairingState.COMPARING),
      PairingScanPolicy.observable(PairingState(PairingState.COMPARING, "012345", "Mac", attempt = 1)),
    )
  }

  @Test
  fun retiredRefusedAndTimedOutLeasesSettleOnceWithoutAnUnauthorizedSave() {
    assertEquals("pairing-unavailable", PairingScanPolicy.gate(
      29, { error("enabled") }, { error("camera") }, { error("feature") },
    ))
    assertEquals("pairing-unavailable", PairingScanPolicy.gate(
      30, { false }, { error("camera") }, { error("feature") },
    ))

    for (reason in listOf("stopped", "logged-out")) {
      val fixture = Fixture()
      val idle = fixture.open()
      val wrong = idle.camera.scan("other-mac")
      assertNull(wrong.secretSnapshot())
      val held = idle.camera.scan(PEER).secretForPairing()
      fixture.admission.cancelAll(fixture.coordinator, reason)
      idle.drain()
      idle.assertFailed(null, reason, "cancelled")
      assertTrue(held.all { it == 0.toByte() })

      val pending = fixture.open()
      val queued = pending.camera.scan(PEER).secretForPairing()
      pending.session.consent()
      fixture.admission.cancelAll(fixture.coordinator, reason)
      fixture.admissions.drain()
      pending.drain()
      pending.assertFailed(null, reason, "cancelled")
      assertTrue(queued.all { it == 0.toByte() })
      assertEquals(0, fixture.preparations)
    }

    val replacing = Fixture()
    val retired = replacing.open()
    val abandoned = retired.camera.scan(PEER).secretForPairing()
    retired.session.consent()
    // Replace the Expo module while the old admission is already preparing a runtime.
    val successorOwner = Any()
    replacing.duringPrepare = { replacing.admission.replaceModule(successorOwner) }
    replacing.admissions.drain()
    val successor = replacing.open(successorOwner)
    replacing.admission.removeModule(replacing.owner)
    retired.session.close()
    retired.drain()
    retired.assertFailed(null, "superseded", "cancelled")
    assertTrue(abandoned.all { it == 0.toByte() })
    successor.camera.scan(PEER)
    successor.session.consent()
    replacing.admissions.drain()
    successor.drain()
    assertEquals(listOf(PairingScanUpdate.Admitted(1)), successor.updates)
    replacing.deadline?.invoke()
    replacing.exchanges.drain()
    successor.drain()
    successor.assertFailed(1, "timeout", "timeout")
    assertEquals(0, replacing.exchangeStarts)

    val cancelWins = Fixture()
    val cancelled = cancelWins.start()
    cancelWins.votes = {
      cancelled.drain()
      cancelled.session.answer(1, true)
      cancelled.session.close()
      cancelled.session.close()
      cancelWins.actions.drain()
    }
    cancelWins.exchanges.drain()
    cancelled.drain()
    cancelled.assertFailed(1, "cancelled", "cancelled")
    assertEquals(0, cancelWins.writes)

    val noVote = Fixture()
    val refused = noVote.start()
    noVote.exchanges.drain()
    refused.drain()
    refused.assertFailed(1, "declined", "refused-declined")
    assertEquals(0, noVote.writes)

    val storage = Fixture()
    storage.allowWrite = false
    val unsaved = storage.start()
    storage.votes = {
      unsaved.drain()
      unsaved.session.answer(1, true)
      storage.actions.drain()
    }
    storage.exchanges.drain()
    unsaved.drain()
    unsaved.assertFailed(1, "storage", "refused")
    assertNull(storage.store.find(PEER))

    val expired = Fixture()
    val expiredScan = expired.open()
    val expiredSecret = expiredScan.camera.scan(PEER).secretForPairing()
    expiredScan.session.consent()
    expired.now += NetworkPairInvite.OFFER_MS + 1_000
    expired.admissions.drain()
    expiredScan.drain()
    expiredScan.assertFailed(null, "expired", "refused-expired")
    assertTrue(expiredSecret.all { it == 0.toByte() })

    val blockedAdmission = Fixture()
    blockedAdmission.admissions.reject = true
    val blocked = blockedAdmission.start()
    blocked.drain()
    blocked.assertFailed(null, "pairing-unavailable", "pairing-unavailable")
    assertEquals(0, blockedAdmission.preparations)

    val rejected = Fixture()
    rejected.exchanges.reject = true
    val rejectedScan = rejected.start()
    rejectedScan.drain()
    assertEquals(PairingScanUpdate.Admitted(1), rejectedScan.updates.first())
    rejectedScan.assertFailed(1, "pairing-failed", "refused")

    val deniedActivity = Fixture()
    val denied = deniedActivity.open()
    denied.session.close("camera-unconfigured")
    denied.drain()
    assertEquals(listOf("""{"ok":false,"error":"camera-unconfigured"}"""), denied.replies)
    assertEquals(0, deniedActivity.preparations)
  }

  @Test
  fun resetAndMatchingForgetRetireOriginalLeasesBeforeTheirWrites() {
    for (reason in listOf("reset", "forgotten")) {
      for (admitted in listOf(false, true)) {
        val f = Fixture()
        val original = f.open(selectedPeer = null)
        val secret = original.camera.scan(PEER).secretForPairing()
        original.session.consent()
        if (admitted) f.admissions.drain()
        val id = if (admitted) 1L else null
        val remove = {
          assertEquals(PairingScanUpdate.Failed(id, reason), original.updates.last())
          assertTrue(secret.all { it == 0.toByte() })
          f.store.forgetAll()
        }
        val result = if (reason == "reset") {
          f.admission.reset(f.coordinator, remove) { true }
        } else f.admission.forget(f.coordinator, PEER, remove)
        assertEquals(mapOf("ok" to true), result)

        val successor = f.open()
        successor.camera.scan(PEER)
        successor.session.consent()
        original.session.close()
        f.admissions.drain()
        f.actions.drain()
        original.drain()
        original.assertFailed(id, reason, "cancelled")
        val successorId = if (admitted) 2L else 1L
        assertEquals(listOf(PairingScanUpdate.Admitted(successorId)), successor.updates)
        assertEquals(successorId, f.coordinator.snapshot().attempt)
        assertEquals(0, f.exchangeStarts)
        assertEquals(1, f.writes)
        successor.session.close()
        f.actions.drain()
      }
    }
  }

  @Test
  fun failedRemovalStillFencesItsPeerAndLeavesUnrelatedLeasesAlone() {
    val f = Fixture()
    val scan = f.open()
    assertEquals(mapOf("ok" to true), f.admission.forget(f.coordinator, "unrelated") { true })
    assertTrue(scan.updates.isEmpty())
    val held = scan.camera.scan(PEER).secretForPairing()
    scan.session.consent()
    f.duringPrepare = {
      assertEquals(mapOf("ok" to false, "error" to "storage"), f.admission.forget(f.coordinator, PEER) { false })
    }
    f.admissions.drain()
    scan.drain()
    scan.assertFailed(null, "forgotten", "cancelled")
    assertTrue(held.all { it == 0.toByte() })
    assertEquals(0, f.exchangeStarts)
    assertEquals(0, f.writes)

    val idle = f.open(selectedPeer = null)
    assertEquals(mapOf("ok" to false, "error" to "storage"), f.admission.reset(f.coordinator, { false }) {
      error("a failed clear must keep the key")
    })
    idle.drain()
    idle.assertFailed(null, "reset", "cancelled")
  }

  @Test
  fun handoffDropsQueuedEventsFromTheOldListenerAndLateRemovalKeepsTheSuccessor() {
    val queue = Queue()
    val events = PairingModuleEvents { queue.execute(it) }
    val old = Any()
    val next = Any()
    val delivered = mutableListOf<Pair<Any, Map<String, Any?>>>()
    events.replace(old, { delivered.add(old to it) }) {}
    queue.drain()
    events.publish(PairingState(PairingState.WAITING))
    events.replace(next, { delivered.add(next to it) }) {}
    events.publish(PairingState(PairingState.FAILED, error = "storage"))
    queue.drain()
    events.remove(old) { error("the old owner must not retire the new listener") }
    events.publish(PairingState(PairingState.COMPARING, "123456", "Mac", attempt = 1))
    queue.drain()
    events.remove(next) {}
    events.publish(PairingState(PairingState.SUCCEEDED))
    queue.drain()
    assertEquals(listOf(old to mapOf("phase" to "waiting"), next to mapOf("phase" to "comparing")), delivered)
  }

  @Test
  fun mainActionsReturnWhileSaveOrTransportCloseHoldsTheCoordinator() {
    val main = Executors.newSingleThreadExecutor()
    val exchange = Executors.newSingleThreadExecutor()
    val nativeActions = Executors.newSingleThreadExecutor()
    val voting = Hold()
    val beforeVote = Hold()
    val save = Hold()
    val closing = Hold()
    val exchanging = Hold()
    try {
      val saving = Fixture()
      val scan = saving.start()
      saving.votes = voting::block
      saving.beforeWrite = save::block
      val queuedSave = exchange.submit { saving.exchanges.drain() }
      voting.await()
      val heldVote = nativeActions.submit { synchronized(saving.admission.lock) { beforeVote.block() } }
      beforeVote.await()
      main.submit {
        scan.drain()
        scan.session.answer(1, true)
        assertEquals(PairingScanPrompt.Waiting, scan.prompts.last())
      }.get(2, TimeUnit.SECONDS)
      beforeVote.release()
      heldVote.get(2, TimeUnit.SECONDS)
      saving.actions.drain()
      voting.release()
      save.await()
      main.submit {
        scan.session.close()
        assertEquals(1, scan.dismissed)
        assertTrue(scan.replies.isEmpty())
      }.get(2, TimeUnit.SECONDS)
      val queuedCancel = nativeActions.submit { saving.actions.drain() }
      save.release()
      queuedSave.get(2, TimeUnit.SECONDS)
      queuedCancel.get(2, TimeUnit.SECONDS)
      scan.drain()
      assertEquals(1, scan.updates.filterIsInstance<PairingScanUpdate.Saved>().size)
      assertEquals(1, saving.writes)
      assertEquals(1, scan.replies.size)

      val cancelling = Fixture()
      val retiring = cancelling.start()
      cancelling.votes = exchanging::block
      cancelling.closeTransport = closing::block
      val queuedExchange = exchange.submit { cancelling.exchanges.drain() }
      exchanging.await()
      retiring.drain()
      retiring.session.close()
      val queuedClose = nativeActions.submit { cancelling.actions.drain() }
      closing.await()
      main.submit {
        assertEquals(1, retiring.dismissed)
        assertTrue(retiring.replies.isEmpty())
        val another = cancelling.open()
        assertEquals(listOf("""{"ok":false,"error":"refused-busy"}"""), another.replies)
      }.get(2, TimeUnit.SECONDS)
      closing.release()
      queuedClose.get(2, TimeUnit.SECONDS)
      exchanging.release()
      queuedExchange.get(2, TimeUnit.SECONDS)
      retiring.drain()
      retiring.assertFailed(1, "cancelled", "cancelled")
      assertEquals(0, cancelling.writes)
    } finally {
      listOf(voting, beforeVote, save, closing, exchanging).forEach(Hold::release)
      listOf(main, exchange, nativeActions).forEach { it.shutdownNow() }
    }
  }

  @Test
  fun pendingCancellationDoesNotWaitForPreparationOrTheCoordinator() {
    val prepare = Hold()
    val worker = Executors.newSingleThreadExecutor()
    val main = Executors.newSingleThreadExecutor()
    try {
      val f = Fixture()
      f.duringPrepare = prepare::block
      val queued = synchronized(f.admission.lock) {
        val (scan, held) = main.submit<Pair<Scan, ByteArray>> {
          val scan = f.open()
          val held = scan.camera.scan(PEER).secretForPairing()
          scan.session.consent()
          assertEquals(PairingScanPrompt.Waiting, scan.prompts.last())
          scan to held
        }.get(2, TimeUnit.SECONDS)
        val queued = worker.submit { f.admissions.drain() }
        prepare.await()
        main.submit {
          scan.session.close()
          scan.drain()
          scan.assertFailed(null, "cancelled", "cancelled")
        }.get(2, TimeUnit.SECONDS)
        assertTrue(held.all { it == 0.toByte() })
        queued
      }
      prepare.release()
      queued.get(2, TimeUnit.SECONDS)
      assertEquals(0, f.exchangeStarts)
    } finally {
      prepare.release()
      worker.shutdownNow()
      main.shutdownNow()
    }
  }

  private class Hold {
    private val entered = CountDownLatch(1)
    private val resume = CountDownLatch(1)

    fun block() {
      entered.countDown()
      check(resume.await(10, TimeUnit.SECONDS)) { "the test did not release the hold" }
    }

    fun await() = assertTrue(entered.await(2, TimeUnit.SECONDS))
    fun release() = resume.countDown()
  }

  private class Fixture {
    val owner = Any()
    val admissions = Queue()
    val exchanges = Queue()
    val actions = Queue()
    val admission = PairingScanAdmission(admissions, actions)
    var deadline: (() -> Unit)? = null
    var now = System.currentTimeMillis()
    var preparations = 0
    var writes = 0
    var exchangeStarts = 0
    var allowWrite = true
    var votes: () -> Unit = {}
    var afterSave: () -> Unit = {}
    var beforeWrite: () -> Unit = {}
    var closeTransport: () -> Unit = {}
    var duringPrepare: (() -> Unit)? = null
    var lastPersisted: PairedMac? = null

    val store = PairedMacs(object : KeyValueStore {
      private val values = mutableMapOf<String, String>()

      override fun getString(key: String): String? = values[key]

      override fun putString(key: String, value: String?): Boolean {
        beforeWrite()
        if (!allowWrite) return false
        writes++
        if (value == null) values.remove(key) else values[key] = value
        return true
      }
    })
    val coordinator = PairingCoordinator(
      executor = exchanges,
      exchange = { _, compare, persist, _ ->
        exchangeStarts++
        compare(PairComparison("012345", ByteArrayOutputStream(), Closeable { closeTransport() }))
        votes()
        persist(record)
        afterSave()
        PairResult(mapOf("ok" to true, "compared" to true))
      },
      persist = {
        store.save(it)
        lastPersisted = it
      },
      identity = { error("must not mint a key") },
      publish = {},
      now = { now },
      schedule = DeadlineScheduler { _, fire ->
        deadline = fire
        AutoCloseable { deadline = null }
      },
      lock = admission.lock,
    )

    init {
      admission.replaceModule(owner)
    }

    fun open(module: Any = owner, selectedPeer: String? = PEER): Scan = Scan(admission.provider(module) { peer ->
      preparations++
      duringPrepare?.also { duringPrepare = null }?.invoke()
      PairingScanAdmission.Target(coordinator, store.find(peer)?.name)
    }, selectedPeer)

    fun start(): Scan {
      val scan = open()
      scan.camera.scan(PEER)
      scan.session.consent()
      admissions.drain()
      return scan
    }
  }

  private class Scan(provider: PairingScanProvider, peer: String?) {
    val camera = FakeCamera()
    val prompts = mutableListOf<PairingScanPrompt>()
    val replies = mutableListOf<String>()
    val updates = mutableListOf<PairingScanUpdate>()
    var dismissed = 0
    private val ui = Queue()
    val session = PairingScanSession(
      checkNotNull(PairingScanPolicy.options(buildMap {
        put("anchorTag", 42.0)
        put("mountToken", "pairing-mount-1")
        if (peer != null) put("selectedPeer", peer)
      })),
      { true },
      { ui.execute(it) },
      { dismissed++ },
      { replies.add(it) },
    )

    init {
      session.open { selected, notify -> provider.open(selected) { update -> updates += update; notify(update) } }
      session.attach(camera) { prompts.add(it) }
      session.startCamera()
    }

    fun drain() = ui.drain()

    fun assertFailed(id: Long?, native: String, safe: String) {
      assertEquals(listOf(PairingScanUpdate.Failed(id, native)), updates.filterIsInstance<PairingScanUpdate.Failed>())
      assertEquals(emptyList<PairingScanUpdate.Saved>(), updates.filterIsInstance<PairingScanUpdate.Saved>())
      assertEquals(listOf("""{"ok":false,"error":"$safe"}"""), replies)
      assertEquals(1, dismissed)
    }
  }

  private class Queue : Executor {
    private val tasks = ConcurrentLinkedQueue<Runnable>()
    var reject = false

    override fun execute(command: Runnable) {
      if (reject) throw RejectedExecutionException()
      tasks.add(command)
    }

    fun drain() {
      while (true) (tasks.poll() ?: return).run()
    }
  }

  private class FakeCamera : PairingScanCamera {
    private lateinit var frame: (PairingScanFrame) -> Unit
    var stops = 0

    override fun start(onFrame: (PairingScanFrame) -> Unit, onFailure: () -> Unit) {
      frame = onFrame
    }

    override fun stop() {
      stops++
    }

    fun scan(peer: String): NetworkPairInvite {
      val hex = pin.joinToString("") { "%02x".format(it) }
      val secret = "ab".repeat(32)
      val qr = QRCodeWriter().encode(
        "appshare://network-pair?v=1&node=$peer&pin=$hex&secret=$secret", BarcodeFormat.QR_CODE, 192, 192,
      )
      val rowStride = qr.width + 8
      val y = ByteBuffer.allocate(2 + rowStride * qr.height).apply { position(2) }
      for (row in 0 until qr.height) {
        for (column in 0 until qr.width) {
          y.put(2 + row * rowStride + column, if (qr[column, row]) 0.toByte() else 255.toByte())
        }
      }
      val decoded = PairingQrDecode.read(y, qr.width, qr.height, rowStride, 1)
      check(decoded is PairingScanFrame.Invite)
      frame(decoded)
      return decoded.value
    }
  }

  private companion object {
    const val PEER = "fixture-mac"
    val pin = ByteArray(32) { it.toByte() }
    val record = PairedMac(MacId.make(pin), "Synthetic Mac", pin, ByteArray(32) { 1 }, nodeID = PEER)
  }
}
