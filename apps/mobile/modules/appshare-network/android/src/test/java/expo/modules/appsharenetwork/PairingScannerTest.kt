package expo.modules.appsharenetwork

import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.nio.ByteBuffer
import java.util.concurrent.Executor
import java.util.concurrent.RejectedExecutionException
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

  private class Fixture {
    val owner = Any()
    val admissions = Queue()
    val exchanges = Queue()
    val admission = PairingScanAdmission(admissions)
    var deadline: (() -> Unit)? = null
    var now = System.currentTimeMillis()
    var preparations = 0
    var writes = 0
    var exchangeStarts = 0
    var allowWrite = true
    var votes: () -> Unit = {}
    var afterSave: () -> Unit = {}
    var duringPrepare: (() -> Unit)? = null
    var lastPersisted: PairedMac? = null

    val store = PairedMacs(object : KeyValueStore {
      private val values = mutableMapOf<String, String>()

      override fun getString(key: String): String? = values[key]

      override fun putString(key: String, value: String?): Boolean {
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
        compare(PairComparison("012345", ByteArrayOutputStream(), Closeable {}))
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

    fun open(module: Any = owner): Scan = Scan(admission.provider(module) { peer ->
      preparations++
      duringPrepare?.also { duringPrepare = null }?.invoke()
      PairingScanAdmission.Target(coordinator, store.find(peer)?.name)
    })

    fun start(): Scan {
      val scan = open()
      scan.camera.scan(PEER)
      scan.session.consent()
      admissions.drain()
      return scan
    }
  }

  private class Scan(provider: PairingScanProvider) {
    val camera = FakeCamera()
    val prompts = mutableListOf<PairingScanPrompt>()
    val replies = mutableListOf<String>()
    val updates = mutableListOf<PairingScanUpdate>()
    var dismissed = 0
    private val ui = Queue()
    val session = PairingScanSession(
      checkNotNull(PairingScanPolicy.options(mapOf(
        "anchorTag" to 42.0, "mountToken" to "pairing-mount-1", "selectedPeer" to PEER,
      ))),
      { true },
      { ui.execute(it) },
      { dismissed++ },
      { replies.add(it) },
    )

    init {
      session.open { notify -> provider.open { update -> updates += update; notify(update) } }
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
    private val tasks = ArrayDeque<Runnable>()
    var reject = false

    override fun execute(command: Runnable) {
      if (reject) throw RejectedExecutionException()
      tasks.addLast(command)
    }

    fun drain() {
      while (tasks.isNotEmpty()) tasks.removeFirst().run()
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
