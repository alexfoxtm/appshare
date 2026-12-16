package expo.modules.appsharenetwork

import android.view.MotionEvent
import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.io.File
import java.nio.ByteBuffer
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.MacId
import sill.protocol.PairComparison
import sill.protocol.PairResult
import sill.protocol.PairedMac

class PairingScannerTest {
  @Test
  fun oneScanGoesStraightToWaitingAndReturnsTheRecordThatWonTheSaveFence() {
    assertNull(PairingScanPolicy.gate(30, { true }, { true }, { true }, { true }))
    val fixture = Fixture()
    val scan = fixture.open()
    val scanned = scan.camera.scan(PEER)
    assertEquals(PairingScanPrompt.Waiting, scan.prompts.last())
    assertEquals(1, scan.camera.stops)
    assertEquals(0, fixture.preparations)
    assertEquals(0, fixture.home.checks)
    // The analyzer can deliver one more frame after the camera was told to stop.
    assertNull(scan.camera.scan(PEER).secretSnapshot())
    scan.camera.misread()
    assertEquals(PairingScanPrompt.Waiting, scan.prompts.last())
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
      assertEquals(scanned.macID, fixture.home.rows.single().macID)
      fixture.admission.cancelAll(fixture.coordinator, "stopped")
      scan.session.close()
      // The native caller must receive the saved record even if it is undone before UI delivery.
      fixture.home.rows.clear()
    }
    fixture.exchanges.drain()
    scan.drain()

    assertEquals(listOf(
      PairingScanUpdate.Admitted(1), PairingScanUpdate.Compare(1, "012345"),
      PairingScanUpdate.Saved(1, record),
    ), scan.updates)
    assertTrue((scan.updates.last() as PairingScanUpdate.Saved).record === record)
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
      29, { error("enabled") }, { error("home") }, { error("camera") }, { error("feature") },
    ))
    assertEquals("pairing-unavailable", PairingScanPolicy.gate(
      30, { false }, { error("home") }, { error("camera") }, { error("feature") },
    ))
    // A build or phone without the Home list has nowhere to save a Mac.
    assertEquals("pairing-unavailable", PairingScanPolicy.gate(
      34, { true }, { false }, { error("camera") }, { error("feature") },
    ))

    for (reason in listOf("stopped", "logged-out")) {
      val fixture = Fixture()
      val idle = fixture.open()
      val wrong = idle.camera.scan("other-mac")
      assertNull(wrong.secretSnapshot())
      fixture.admission.cancelAll(fixture.coordinator, reason)
      idle.drain()
      idle.assertFailed(null, reason, "cancelled")

      val pending = fixture.open()
      val queued = pending.camera.scan(PEER).secretForPairing()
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
    assertTrue(cancelWins.home.rows.isEmpty())

    val noVote = Fixture()
    val refused = noVote.start()
    noVote.exchanges.drain()
    refused.drain()
    // This Mac says it paired although nobody agreed here.
    refused.assertFailed(1, "unconfirmed", "unconfirmed")
    assertTrue(noVote.home.rows.isEmpty())

    val storage = Fixture()
    storage.home.afterCommit = { error("the disk is full") }
    val unsaved = storage.start()
    storage.votes = {
      unsaved.drain()
      unsaved.session.answer(1, true)
      storage.actions.drain()
    }
    storage.exchanges.drain()
    unsaved.drain()
    unsaved.assertFailed(1, "unconfirmed", "unconfirmed")
    assertTrue(storage.home.rows.isEmpty())

    val expired = Fixture()
    val expiredScan = expired.open()
    val expiredSecret = expiredScan.camera.scan(PEER).secretForPairing()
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
        val f = Fixture(linked = false)
        val original = f.open(selectedPeer = null)
        val secret = original.camera.scan(PEER).secretForPairing()
        if (admitted) f.admissions.drain()
        val id = if (admitted) 1L else null
        var removed = 0
        val remove = {
          assertEquals(PairingScanUpdate.Failed(id, reason), original.updates.last())
          assertTrue(secret.all { it == 0.toByte() })
          removed++
          true
        }
        val result = if (reason == "reset") {
          f.admission.reset(f.coordinator, remove) { true }
        } else f.admission.forget(f.coordinator, PEER, remove)
        assertEquals(mapOf("ok" to true), result)

        val successor = f.open()
        successor.camera.scan(PEER)
        original.session.close()
        f.admissions.drain()
        f.actions.drain()
        original.drain()
        original.assertFailed(id, reason, "cancelled")
        val successorId = if (admitted) 2L else 1L
        assertEquals(listOf(PairingScanUpdate.Admitted(successorId)), successor.updates)
        assertEquals(successorId, f.coordinator.snapshot().attempt)
        assertEquals(0, f.exchangeStarts)
        assertEquals(1, removed)
        successor.session.close()
        f.actions.drain()
      }
    }
  }

  @Test
  fun failedRemovalStillFencesItsPeerAndLeavesUnrelatedLeasesAlone() {
    val f = Fixture(linked = false)
    val scan = f.open()
    assertEquals(mapOf("ok" to true), f.admission.forget(f.coordinator, "unrelated") { true })
    assertTrue(scan.updates.isEmpty())
    val held = scan.camera.scan(PEER).secretForPairing()
    f.duringPrepare = {
      assertEquals(mapOf("ok" to false, "error" to "storage"), f.admission.forget(f.coordinator, PEER) { false })
    }
    f.admissions.drain()
    scan.drain()
    scan.assertFailed(null, "forgotten", "cancelled")
    assertTrue(held.all { it == 0.toByte() })
    assertEquals(0, f.exchangeStarts)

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
    events.replace(old) { delivered.add(old to it) }
    queue.drain()
    events.publish(PairingState(PairingState.WAITING))
    events.replace(next) { delivered.add(next to it) }
    events.publish(PairingState(PairingState.FAILED, error = "storage"))
    queue.drain()
    events.remove(old)
    events.publish(PairingState(PairingState.COMPARING, "123456", "Mac", attempt = 1))
    queue.drain()
    events.remove(next)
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
    val save = Hold()
    val closing = Hold()
    val exchanging = Hold()
    try {
      val saving = Fixture()
      val scan = saving.start()
      saving.votes = voting::block
      saving.home.afterCommit = save::block
      val queuedSave = exchange.submit { saving.exchanges.drain() }
      voting.await()
      main.submit {
        scan.drain()
        scan.session.answer(1, true)
        assertEquals(PairingScanPrompt.Waiting, scan.prompts.last())
      }.get(2, TimeUnit.SECONDS)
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
      assertEquals(1, saving.home.rows.size)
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
      assertTrue(cancelling.home.rows.isEmpty())
    } finally {
      listOf(voting, save, closing, exchanging).forEach(Hold::release)
      listOf(main, exchange, nativeActions).forEach { it.shutdownNow() }
    }
  }

  @Test
  fun pendingCancellationDoesNotWaitForPreparation() {
    val prepare = Hold()
    val worker = Executors.newSingleThreadExecutor()
    val main = Executors.newSingleThreadExecutor()
    try {
      val f = Fixture()
      f.duringPrepare = prepare::block
      val (scan, held) = main.submit<Pair<Scan, ByteArray>> {
        val scan = f.open()
        val held = scan.camera.scan(PEER).secretForPairing()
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
      prepare.release()
      queued.get(2, TimeUnit.SECONDS)
      assertEquals(0, f.exchangeStarts)
    } finally {
      prepare.release()
      worker.shutdownNow()
      main.shutdownNow()
    }
  }

  /** Each ends the pairing from its own thread while the queued clean-up has not run yet. */
  @Test
  fun everyWayOutRevokesTheSaveBeforeItReturns() {
    val exits = mapOf<String, (Fixture, Scan) -> Unit>(
      "blur, stop or a lost anchor" to { _, scan -> scan.session.close() },
      "a destroyed module" to { f, _ -> f.admission.removeModule(f.owner) },
      "a replaced module" to { f, _ -> f.admission.replaceModule(Any()) },
      "network stop" to { f, _ -> f.admission.cancelAll(f.coordinator, "stopped") },
      "Forget" to { f, _ -> f.admission.capture()() },
    )
    for ((name, leave) in exits) {
      val f = Fixture()
      val scan = f.start()
      f.votes = {
        scan.drain()
        scan.session.answer(1, true)
        f.actions.drain()
      }
      // The grant has arrived and the store is about to write.
      f.home.beforeCommit = { leave(f, scan) }
      f.exchanges.drain()
      assertTrue(name, f.home.rows.isEmpty())
      f.actions.drain()
      scan.drain()
      scan.assertFailed(1, "unconfirmed", "unconfirmed")
    }
  }

  @Test
  fun anEndedAttemptSendsNothingWhileItsCleanUpIsStillQueued() {
    val f = Fixture()
    val scan = f.start()
    var proof: Result<Any>? = null
    f.votes = {
      scan.session.close()
      proof = runCatching { f.io.requireActive() }
    }
    f.exchanges.drain()
    assertTrue(proof!!.exceptionOrNull() is AttemptCancelled)
  }

  @Test
  fun aForgetThatStartedBeforeThisPairingLeavesItAlone() {
    val f = Fixture()
    val first = f.open()
    val forget = f.admission.capture()
    first.session.close()
    val second = f.start()
    f.votes = {
      second.drain()
      second.session.answer(1, true)
      f.actions.drain()
      forget()
    }
    f.exchanges.drain()
    second.drain()
    assertEquals(1, f.home.rows.size)
    assertTrue(second.replies.single().startsWith("""{"ok":true"""))
  }

  @Test
  fun aForgetWhileTheMacIsStillBeingDialledEndsTheAttemptBeforeItsKey() {
    val f = Fixture()
    val scan = f.start()
    f.home.duringCheck = { f.admission.capture()() }
    f.exchanges.drain()
    f.actions.drain()
    scan.drain()
    scan.assertFailed(1, "forgotten", "cancelled")
    assertEquals(0, f.home.admissions)
  }

  @Test
  fun aCancelBetweenAdmissionAndRegistrationStillEndsTheAttempt() {
    val exits = mapOf<String, (Fixture, Scan) -> Unit>(
      "cancelled" to { _, scan -> scan.session.close() },
      "stopped" to { f, _ -> f.admission.cancelAll(f.coordinator, "stopped") },
    )
    for ((reason, leave) in exits) {
      val f = Fixture()
      val scan = f.open()
      scan.camera.scan(PEER)
      // The lease has handed the invite over; the coordinator has not registered it yet.
      f.onClock = {
        f.onClock = {}
        leave(f, scan)
        f.actions.drain()
      }
      f.admissions.drain()
      f.exchanges.drain()
      scan.drain()
      scan.assertFailed(1, reason, "cancelled")
      assertEquals(0, f.exchangeStarts)
    }
  }

  @Test
  fun aPausedWindowKeepsThePairingGoing() {
    val f = Fixture()
    val scan = f.start()
    // A shade or another window pauses us and takes focus; only leaving the screen ends pairing.
    scan.session.pauseCamera()
    assertEquals(0, scan.dismissed)
    f.votes = {
      scan.drain()
      scan.session.answer(1, true)
      f.actions.drain()
    }
    f.exchanges.drain()
    scan.drain()
    assertEquals(1, f.home.rows.size)
    assertEquals(1, scan.updates.filterIsInstance<PairingScanUpdate.Saved>().size)
  }

  @Test
  fun aBuildThatSavesToHomeNeverDeletesTheSharedKey() {
    val f = Fixture()
    val scan = f.open()
    assertEquals(
      mapOf("ok" to false, "error" to "not-allowed"),
      f.admission.reset(f.coordinator, { error("must not clear") }, { error("must not delete the key") }),
    )
    assertTrue(scan.updates.isEmpty())
  }

  @Test
  fun theRequestNamesTheScanAndCarriesEveryStringOfBothPlatforms() {
    fun options(id: Any?, strings: Int) = PairingScanPolicy.options(
      mapOf("requestId" to id, "copy" to (1..strings).associate { "key$it" to "text" }),
    )
    assertEquals(64, options(REQUEST, 64)?.copy?.size)
    assertNull(options(REQUEST, 65))
    for (bad in listOf(null, 7, "", "a b", "x".repeat(97))) assertNull("$bad", options(bad, 1))
    assertNull(PairingScanPolicy.options(null))
  }

  @Test
  fun aCancelFromJavaScriptEndsExactlyItsOwnScan() {
    val early = PairingRequests()
    early.cancel(REQUEST)
    assertFalse(early.admit(REQUEST) { error("must not be live") })
    assertTrue(early.admit("next") {})

    for ((id, saves) in listOf(REQUEST to false, "an-older-scan" to true)) {
      val requests = PairingRequests()
      val f = Fixture()
      val scan = f.start()
      assertTrue(requests.admit(REQUEST, scan.session.revoker()))
      f.votes = {
        scan.drain()
        scan.session.answer(1, true)
        f.actions.drain()
      }
      // The main thread has not run the close that follows; the cancel alone must stop the save.
      f.home.beforeCommit = { requests.cancel(id) }
      f.exchanges.drain()
      assertEquals(id, if (saves) 1 else 0, f.home.rows.size)
      f.actions.drain()
      scan.drain()
      if (!saves) scan.assertFailed(1, "unconfirmed", "unconfirmed")
    }

    val finished = PairingRequests()
    finished.admit(REQUEST) { error("a finished scan must not be ended again") }
    finished.release(REQUEST)
    finished.cancel(REQUEST)
  }

  @Test
  fun aTapCountsOnlyOnAnUncoveredFocusedScreen() {
    assertTrue(PairingTap.uncovered(0))
    assertFalse(PairingTap.uncovered(MotionEvent.FLAG_WINDOW_IS_OBSCURED))
    assertFalse(PairingTap.uncovered(MotionEvent.FLAG_WINDOW_IS_PARTIALLY_OBSCURED))
    assertTrue(PairingTap.live(resumed = true, focused = true))
    assertFalse(PairingTap.live(resumed = false, focused = true))
    assertFalse(PairingTap.live(resumed = true, focused = false))

    val manifest = File("src/main/AndroidManifest.xml").readText()
    assertTrue("setHideOverlayWindows throws without it", "android.permission.HIDE_OVERLAY_WINDOWS" in manifest)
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

  /** [linked] is false in a build without AppShareHome, where nothing can be paired or admitted. */
  private class Fixture(linked: Boolean = true) {
    val owner = Any()
    val admissions = Queue()
    val exchanges = Queue()
    val actions = Queue()
    val admission = PairingScanAdmission(admissions, actions)
    var deadline: (() -> Unit)? = null
    var now = System.currentTimeMillis()
    var preparations = 0
    var exchangeStarts = 0
    var votes: () -> Unit = {}
    var afterSave: () -> Unit = {}
    var closeTransport: () -> Unit = {}
    var duringPrepare: (() -> Unit)? = null
    var onClock: () -> Unit = {}
    val home = FakePairingHome()
    lateinit var io: AttemptIo
    val coordinator = PairingCoordinator(
      executor = exchanges,
      exchange = { _, compare, persist, io ->
        exchangeStarts++
        this.io = io
        io.mintIdentity()
        compare(PairComparison("012345", ByteArrayOutputStream(), Closeable { closeTransport() }))
        votes()
        io.macGranted()
        persist(record)
        afterSave()
        PairResult(mapOf("ok" to true, "compared" to true))
      },
      home = { home.takeIf { linked } },
      publish = {},
      now = { onClock(); now },
      schedule = DeadlineScheduler { _, fire ->
        deadline = fire
        AutoCloseable { deadline = null }
      },
    )

    init {
      admission.replaceModule(owner)
    }

    fun open(module: Any = owner, selectedPeer: String? = PEER): Scan = Scan(admission.provider(module) {
      preparations++
      duringPrepare?.also { duringPrepare = null }?.invoke()
      coordinator
    }, selectedPeer)

    fun start(): Scan {
      val scan = open()
      scan.camera.scan(PEER)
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
        put("requestId", REQUEST)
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

    fun misread() = frame(PairingScanFrame.Invalid)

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
    const val REQUEST = "scan_1-a"
    val pin = ByteArray(32) { it.toByte() }
    val record = PairedMac(MacId.make(pin), "Synthetic Mac", pin, ByteArray(32) { 1 }, nodeID = PEER)
  }
}
