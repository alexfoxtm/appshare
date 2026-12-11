package expo.modules.appsharenetwork

import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import java.nio.ByteBuffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.MacId
import sill.protocol.PairedMac

class PairingScannerTest {
  @Test
  fun syntheticQrNeedsConsentAndTheExactSavedRecord() {
    assertNull(PairingScanPolicy.gate(30, { true }, { true }, { true }))
    val options = checkNotNull(PairingScanPolicy.options(mapOf(
      "anchorTag" to 42.0, "mountToken" to "pairing-mount-1", "selectedPeer" to PEER,
    )))
    assertEquals(42, options.tag)
    val f = Fixture(options)
    val invite = f.camera.scan(PEER)
    assertEquals(PairingScanPrompt.Consent(MacId.make(pin)), f.prompts.last())
    assertEquals(1, f.camera.stops)
    assertNull(f.started)
    f.session.consent()
    assertTrue(f.started === invite)
    f.update(PairingScanUpdate.Admitted(7))
    f.update(PairingScanUpdate.Compare(8, "123456"))
    assertEquals(PairingScanPrompt.Waiting, f.prompts.last())
    assertEquals(emptyList<String>(), f.replies)
    f.update(PairingScanUpdate.Compare(7, "012345"))
    assertEquals(PairingScanPrompt.Compare("012345"), f.prompts.last())
    f.session.answer(true)
    assertEquals(listOf(7L to true), f.answers)
    f.update(PairingScanUpdate.Saved(8, record))
    assertEquals(emptyList<String>(), f.replies)
    f.update(PairingScanUpdate.Saved(7, record))
    f.session.close()
    assertEquals(0, f.cancels)
    assertEquals(1, f.dismissed)
    assertEquals(listOf(
      """{"ok":true,"peer":"fixture-mac","appId":"000G40R40M30E209","macKey":"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8","environmentId":"appshare-fixture-mac"}""",
    ), f.replies)
    assertEquals(
      mapOf("phase" to PairingState.COMPARING),
      PairingScanPolicy.observable(PairingState(PairingState.COMPARING, "012345", "Mac", attempt = 7)),
    )
  }

  @Test
  fun retiredPresentationWipesInvitesAndIgnoresForeignTerminalResults() {
    assertEquals("pairing-unavailable", PairingScanPolicy.gate(
      29, { error("enabled") }, { error("camera") }, { error("feature") },
    ))
    assertEquals("pairing-unavailable", PairingScanPolicy.gate(
      30, { false }, { error("camera") }, { error("feature") },
    ))
    assertNull(PairingScanPolicy.options(mapOf("anchorTag" to 42.5)))
    assertNull(PairingScanPolicy.options(mapOf("mountToken" to "mount/invalid")))

    val options = PairingScanOptions(42, "pairing-mount-1", PEER, emptyMap())
    val beforeConsent = Fixture(options)
    val wrong = beforeConsent.camera.scan("other-mac")
    assertNull(wrong.secretSnapshot())
    assertEquals(PairingScanPrompt.Scan("wrong-mac"), beforeConsent.prompts.last())
    val pending = beforeConsent.camera.scan(PEER)
    val held = pending.secretForPairing()
    beforeConsent.owns = false
    beforeConsent.session.consent()
    assertTrue(held.all { it == 0.toByte() })
    assertNull(beforeConsent.camera.scan(PEER).secretSnapshot())
    assertEquals(listOf("""{"ok":false,"error":"cancelled"}"""), beforeConsent.replies)
    assertEquals(1, beforeConsent.cancels)

    val afterConsent = Fixture(options)
    afterConsent.camera.scan(PEER)
    afterConsent.session.consent()
    afterConsent.update(PairingScanUpdate.Admitted(3))
    afterConsent.session.close()
    afterConsent.session.close()
    afterConsent.update(PairingScanUpdate.Failed(4, "stopped"))
    assertTrue(afterConsent.replies.isEmpty())
    afterConsent.update(PairingScanUpdate.Failed(3, "storage"))
    assertEquals(listOf("""{"ok":false,"error":"refused"}"""), afterConsent.replies)
    assertEquals(1, afterConsent.cancels)
    assertEquals(1, afterConsent.dismissed)
  }

  private class Fixture(options: PairingScanOptions) : PairingScanAttempt {
    val camera = FakeCamera()
    val prompts = mutableListOf<PairingScanPrompt>()
    val replies = mutableListOf<String>()
    val answers = mutableListOf<Pair<Long, Boolean>>()
    var owns = true
    var cancels = 0
    var dismissed = 0
    var started: NetworkPairInvite? = null
    lateinit var update: (PairingScanUpdate) -> Unit
    val session = PairingScanSession(
      options, { owns }, { it() }, { dismissed++ }, { replies.add(it) },
    )

    init {
      session.open { sink -> update = sink; this }
      session.attach(camera) { prompts.add(it) }
      session.startCamera()
    }

    override fun start(invite: NetworkPairInvite) {
      started = invite
      invite.close()
    }

    override fun answer(attempt: Long, matches: Boolean) {
      answers.add(attempt to matches)
    }

    override fun cancel() {
      cancels++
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
    val record = PairedMac(MacId.make(pin), "Synthetic Mac", pin, null, nodeID = PEER)
  }
}
