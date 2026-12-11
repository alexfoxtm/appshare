package expo.modules.appsharenetwork

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.B64u
import sill.protocol.DeviceIdentity
import sill.protocol.Json
import sill.protocol.Kind
import sill.protocol.MacId
import sill.protocol.MessageReader
import sill.protocol.PairingProof
import sill.protocol.Tls
import sill.protocol.TokenProof
import sill.protocol.Wire
import java.util.concurrent.TimeUnit

/**
 * Verified save, refused proof and one-use reset, against a loopback TLS
 * door. No real Mac, key or device is involved.
 */
class NetworkPairingTest {
  private val node = "Mac-_" + "7".repeat(120)
  private val proofHex = "12".repeat(32)

  private fun pinHex(mac: DeviceIdentity): String =
    mac.fingerprint.joinToString("") { "%02x".format(it) }

  private fun invitation(mac: DeviceIdentity, secretHex: String): String =
    "appshare://network-pair?v=1&node=$node&pin=${pinHex(mac)}&secret=$secretHex"

  private fun answer(socket: java.net.Socket, mac: DeviceIdentity, phone: DeviceIdentity, secretHex: String, goodProof: Boolean) {
    val request = requireNotNull(MessageReader(socket.getInputStream()).next())
    assertEquals(Kind.PAIR_REQUEST, request.kind)
    val fields = requireNotNull(Json.parseObject(request.payload))
    val key = requireNotNull(TokenProof.decode(secretHex))
    assertEquals("qr", fields["method"])
    assertEquals(B64u.encode(PairingProof.deviceProof(key, phone.fingerprint, mac.fingerprint)), fields["proof"])
    val proof = if (goodProof) {
      PairingProof.macProof(key, mac.fingerprint, phone.fingerprint)
    } else {
      ByteArray(32) { 1 }
    }
    socket.getOutputStream().write(Wire.encodeJson(Kind.PAIR_RESULT, linkedMapOf(
      "ok" to true,
      "macID" to MacId.make(mac.fingerprint),
      "name" to "Fixture Mac",
      "proof" to B64u.encode(proof),
    )))
  }

  @Test
  fun aVerifiedProofSavesTheMacNativelyAndReleasesTheBridge() {
    val phone = DeviceIdentity.generate()
    val mac = DeviceIdentity.generate()
    val secretHex = "cd".repeat(32)
    TlsFixture(mac, phone, Tls.PAIRING_ALPN).use { fixture ->
      val engine = FixtureEngine(fixture.port, TokenProof.decode(proofHex)!!, runningStatus(node))
      val store = PairedMacs(MapStore())
      val exchange = fixture.serve { socket -> answer(socket, mac, phone, secretHex, goodProof = true) }

      val reply = NetworkPairing(engine, phone, "Fixture Fold", null, store).pair(invitation(mac, secretHex))
      exchange.get(20, TimeUnit.SECONDS)

      assertEquals(true, reply["ok"])
      assertEquals(node, reply["peer"])
      assertEquals(B64u.encode(mac.fingerprint), reply["macKey"])
      assertEquals(MacId.make(mac.fingerprint), reply["appId"])
      assertEquals(MacId.make(mac.fingerprint), reply["environmentId"])
      val saved = store.list().single()
      assertEquals(node, saved.nodeID)
      assertArrayEquals(mac.fingerprint, saved.fingerprint)
      assertEquals(1, engine.releases)
      assertEquals(node, engine.lastPeer)
    }
  }

  @Test
  fun aRefusedProofSavesNothingAndReleasesTheBridge() {
    val phone = DeviceIdentity.generate()
    val mac = DeviceIdentity.generate()
    val secretHex = "ce".repeat(32)
    TlsFixture(mac, phone, Tls.PAIRING_ALPN).use { fixture ->
      val engine = FixtureEngine(fixture.port, TokenProof.decode(proofHex)!!, runningStatus(node))
      val store = PairedMacs(MapStore())
      val exchange = fixture.serve { socket -> answer(socket, mac, phone, secretHex, goodProof = false) }

      val reply = NetworkPairing(engine, phone, "Fixture Fold", null, store).pair(invitation(mac, secretHex))
      exchange.get(20, TimeUnit.SECONDS)

      assertEquals(false, reply["ok"])
      assertEquals("refused", reply["error"])
      assertTrue(store.list().isEmpty())
      assertEquals(1, engine.releases)
    }
  }

  @Test
  fun aFailedAttemptMayTryAgainButASavedPairIsSpent() {
    val phone = DeviceIdentity.generate()
    val mac = DeviceIdentity.generate()
    val secretHex = "cf".repeat(32)
    TlsFixture(mac, phone, Tls.PAIRING_ALPN).use { fixture ->
      val engine = FixtureEngine(fixture.port, TokenProof.decode(proofHex)!!, runningStatus(node))
      val store = PairedMacs(MapStore())
      val pairing = NetworkPairing(engine, phone, "Fixture Fold", null, store)
      val url = invitation(mac, secretHex)

      val refusedDoor = fixture.serve { socket -> answer(socket, mac, phone, secretHex, goodProof = false) }
      assertEquals("refused", pairing.pair(url)["error"])
      refusedDoor.get(20, TimeUnit.SECONDS)
      assertTrue(store.list().isEmpty())

      // A failed attempt released the one-use secret: the same code may try again.
      val goodDoor = fixture.serve { socket -> answer(socket, mac, phone, secretHex, goodProof = true) }
      assertEquals(true, pairing.pair(url)["ok"])
      goodDoor.get(20, TimeUnit.SECONDS)
      assertEquals(1, store.list().size)

      // A saved pair is spent: a second scan is refused before any new exchange.
      val replay = pairing.pair(url)
      assertEquals(false, replay["ok"])
      assertEquals("already-used", replay["error"])
      assertEquals(1, store.list().size)
      assertEquals(3, engine.releases)
    }
  }

  @Test
  fun anOfflinePeerIsRefusedWithoutADial() {
    val phone = DeviceIdentity.generate()
    val mac = DeviceIdentity.generate()
    val secretHex = "d0".repeat(32)
    val engine = FixtureEngine(9, TokenProof.decode(proofHex)!!, runningStatus("another-node"))
    val store = PairedMacs(MapStore())

    val reply = NetworkPairing(engine, phone, "Fixture Fold", null, store).pair(invitation(mac, secretHex))

    assertEquals(false, reply["ok"])
    assertEquals("peer-offline", reply["error"])
    assertEquals(0, engine.dials)
    assertTrue(store.list().isEmpty())
  }

  @Test
  fun anInvalidInvitationIsRefusedWithoutADial() {
    val engine = FixtureEngine(9, ByteArray(32), runningStatus(node))
    val reply = NetworkPairing(engine, DeviceIdentity.generate(), "Fold", null, PairedMacs(MapStore()))
      .pair("appshare://network-pair?v=1&node=n1")
    assertEquals(false, reply["ok"])
    assertEquals("invalid-code", reply["error"])
    assertEquals(0, engine.dials)
  }
}
