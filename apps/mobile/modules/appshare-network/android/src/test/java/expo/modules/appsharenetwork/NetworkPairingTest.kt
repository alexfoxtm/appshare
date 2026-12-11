package expo.modules.appsharenetwork

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.B64u
import sill.protocol.DeviceIdentity
import sill.protocol.Json
import sill.protocol.Kind
import sill.protocol.MacId
import sill.protocol.MessageReader
import sill.protocol.PairResult
import sill.protocol.PairedMac
import sill.protocol.Pairing
import sill.protocol.PairingCompareCode
import sill.protocol.PairingProof
import sill.protocol.Tls
import sill.protocol.TokenProof
import sill.protocol.Wire
import java.net.Socket
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * The exchange boundary against a loopback TLS door: comparison requested,
 * early refusal, legacy grant and decline. No real Mac, key or device.
 */
class NetworkPairingTest {
  private val node = "Mac-_" + "7".repeat(120)
  private val bridgeProofHex = "12".repeat(32)
  private val recognition = B64u.encode(ByteArray(32) { 7 })

  private fun pinHex(mac: DeviceIdentity): String =
    mac.fingerprint.joinToString("") { "%02x".format(it) }

  private fun invitation(mac: DeviceIdentity, secretHex: String): NetworkPairInvite =
    requireNotNull(NetworkPairInvite.parse("appshare://network-pair?v=1&node=$node&pin=${pinHex(mac)}&secret=$secretHex"))

  private fun engine(port: Int): FixtureEngine =
    FixtureEngine(port, TokenProof.decode(bridgeProofHex)!!, runningStatus(node))

  private fun firstRequest(socket: Socket, secretHex: String, phone: DeviceIdentity, mac: DeviceIdentity): Map<String, Any?> {
    val request = requireNotNull(MessageReader(socket.getInputStream()).next())
    assertEquals(Kind.PAIR_REQUEST, request.kind)
    val fields = requireNotNull(Json.parseObject(request.payload))
    val key = requireNotNull(TokenProof.decode(secretHex))
    assertEquals("qr", fields["method"])
    assertEquals(true, fields["compare"])
    assertEquals(B64u.encode(PairingProof.deviceProof(key, phone.fingerprint, mac.fingerprint)), fields["proof"])
    return fields
  }

  private fun grant(mac: DeviceIdentity, phone: DeviceIdentity, secretHex: String, compared: Boolean): Map<String, Any?> {
    val key = requireNotNull(TokenProof.decode(secretHex))
    return linkedMapOf(
      "ok" to true,
      "macID" to MacId.make(mac.fingerprint),
      "name" to "Fixture Mac",
      "recognitionKey" to recognition,
      "proof" to B64u.encode(PairingProof.macProof(key, mac.fingerprint, phone.fingerprint)),
      "compared" to if (compared) true else null,
    )
  }

  @Test
  fun anOlderMacsImmediateGrantStillSaves() {
    val phone = DeviceIdentity.generate()
    val mac = DeviceIdentity.generate()
    val secretHex = "cd".repeat(32)
    val saved = AtomicReference<PairedMac?>()
    TlsFixture(mac, phone, Tls.PAIRING_ALPN).use { fixture ->
      val door = fixture.serve { socket ->
        firstRequest(socket, secretHex, phone, mac)
        socket.getOutputStream().write(Wire.encodeJson(Kind.PAIR_RESULT, grant(mac, phone, secretHex, compared = false)))
      }
      val result = PairingExchange(engine(fixture.port), { phone }, "Fixture Fold", null)
        .redeem(invitation(mac, secretHex), compare = {}, persist = { saved.set(it) })
      door.get(20, TimeUnit.SECONDS)
      assertTrue(result.ok)
      val macRecord = saved.get()
      assertNotNull(macRecord)
      assertEquals(node, macRecord!!.nodeID)
      assertEquals(32, macRecord.recognitionKey?.size)
    }
  }

  @Test
  fun aComparedGrantSavesOnlyAfterThePersonAccepts() {
    val phone = DeviceIdentity.generate()
    val mac = DeviceIdentity.generate()
    val secretHex = "ce".repeat(32)
    val saved = AtomicReference<PairedMac?>()
    val shownCode = AtomicReference<String?>()
    TlsFixture(mac, phone, Tls.PAIRING_ALPN).use { fixture ->
      val door = fixture.serve { socket ->
        firstRequest(socket, secretHex, phone, mac)
        val answer = requireNotNull(MessageReader(socket.getInputStream()).next())
        val fields = requireNotNull(Json.parseObject(answer.payload))
        assertEquals(true, fields["accepted"])
        socket.getOutputStream().write(Wire.encodeJson(Kind.PAIR_RESULT, grant(mac, phone, secretHex, compared = true)))
      }
      val result = PairingExchange(engine(fixture.port), { phone }, "Fixture Fold", null)
        .redeem(
          invitation(mac, secretHex),
          compare = { line ->
            shownCode.set(line.code)
            line.accept()
          },
          persist = { saved.set(it) },
        )
      door.get(20, TimeUnit.SECONDS)
      assertTrue(result.ok)
      assertNotNull(saved.get())
      val key = requireNotNull(TokenProof.decode(secretHex))
      assertEquals(
        PairingCompareCode.code(PairingProof.macProof(key, mac.fingerprint, phone.fingerprint)),
        shownCode.get(),
      )
    }
  }

  @Test
  fun anEarlyRefusalEndsWhileTheComparisonIsShown() {
    val phone = DeviceIdentity.generate()
    val mac = DeviceIdentity.generate()
    val secretHex = "cf".repeat(32)
    val shown = AtomicReference<String?>()
    TlsFixture(mac, phone, Tls.PAIRING_ALPN).use { fixture ->
      val door = fixture.serve { socket ->
        firstRequest(socket, secretHex, phone, mac)
        socket.getOutputStream().write(Wire.encodeJson(Kind.PAIR_RESULT, linkedMapOf("ok" to false, "reason" to "busy")))
      }
      val result = PairingExchange(engine(fixture.port), { phone }, "Fixture Fold", null)
        .redeem(invitation(mac, secretHex), compare = { shown.set(it.code) }, persist = { error("saved") })
      door.get(20, TimeUnit.SECONDS)
      assertFalse(result.ok)
      assertEquals("busy", result.reason)
      assertEquals(6, shown.get()!!.length)
    }
  }

  @Test
  fun dontMatchClosesTheDoorAndSavesNothing() {
    val phone = DeviceIdentity.generate()
    val mac = DeviceIdentity.generate()
    val secretHex = "d0".repeat(32)
    TlsFixture(mac, phone, Tls.PAIRING_ALPN).use { fixture ->
      val door = fixture.serve { socket ->
        firstRequest(socket, secretHex, phone, mac)
        // The device's Don't Match closes the connection instead of sending an answer.
        assertEquals(null, MessageReader(socket.getInputStream()).next())
      }
      assertThrows(Pairing.Declined::class.java) {
        PairingExchange(engine(fixture.port), { phone }, "Fixture Fold", null)
          .redeem(invitation(mac, secretHex), compare = { it.decline() }, persist = { error("saved") })
      }
      door.get(20, TimeUnit.SECONDS)
    }
  }

  @Test
  fun aGrantWithoutARecognitionKeyIsRefusedBeforeSaving() {
    val phone = DeviceIdentity.generate()
    val mac = DeviceIdentity.generate()
    val secretHex = "d1".repeat(32)
    TlsFixture(mac, phone, Tls.PAIRING_ALPN).use { fixture ->
      val door = fixture.serve { socket ->
        firstRequest(socket, secretHex, phone, mac)
        val answer = grant(mac, phone, secretHex, compared = false).toMutableMap()
        answer.remove("recognitionKey")
        socket.getOutputStream().write(Wire.encodeJson(Kind.PAIR_RESULT, answer))
      }
      assertThrows(Pairing.Failed::class.java) {
        PairingExchange(engine(fixture.port), { phone }, "Fixture Fold", null)
          .redeem(invitation(mac, secretHex), compare = {}, persist = { error("saved") })
      }
      door.get(20, TimeUnit.SECONDS)
    }
  }

  @Test
  fun aSavedPairIsSpentForTheNextScan() {
    val phone = DeviceIdentity.generate()
    val mac = DeviceIdentity.generate()
    val secretHex = "d3".repeat(32)
    TlsFixture(mac, phone, Tls.PAIRING_ALPN).use { fixture ->
      val exchange = PairingExchange(engine(fixture.port), { phone }, "Fixture Fold", null)
      val door = fixture.serve { socket ->
        firstRequest(socket, secretHex, phone, mac)
        socket.getOutputStream().write(Wire.encodeJson(Kind.PAIR_RESULT, grant(mac, phone, secretHex, compared = false)))
      }
      exchange.redeem(invitation(mac, secretHex), compare = {}, persist = {})
      door.get(20, TimeUnit.SECONDS)

      val refused = assertThrows(Pairing.Failed::class.java) {
        exchange.redeem(invitation(mac, secretHex), compare = {}, persist = { error("saved") })
      }
      assertEquals("That code was already used.", refused.message)
    }
  }

  @Test
  fun anOfflinePeerIsRefusedWithoutADial() {
    val phone = DeviceIdentity.generate()
    val mac = DeviceIdentity.generate()
    val engine = FixtureEngine(9, TokenProof.decode(bridgeProofHex)!!, runningStatus("another-node"))
    val error = assertThrows(sill.protocol.NetError::class.java) {
      PairingExchange(engine, { phone }, "Fixture Fold", null)
        .redeem(invitation(mac, "d2".repeat(32)), compare = {}, persist = { error("saved") })
    }
    assertEquals("peer-offline", error.code)
    assertEquals(0, engine.dials)
  }

  @Test
  fun aPairReplyStillCarriesNoSecret() {
    val result = PairResult(linkedMapOf("ok" to false, "reason" to "code", "triesLeft" to 4L))
    assertEquals("code", PairingCodes.refusal(result))
    assertEquals(
      linkedMapOf<String, Any?>("ok" to false, "error" to "code"),
      PairingCodes.failureMap(PairingCodes.refusal(result)),
    )
  }
}
