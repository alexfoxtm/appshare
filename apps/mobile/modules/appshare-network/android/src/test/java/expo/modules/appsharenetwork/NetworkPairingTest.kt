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
import sill.protocol.NetBridge
import sill.protocol.NetError
import sill.protocol.PairResult
import sill.protocol.PairedMac
import sill.protocol.Pairing
import sill.protocol.PairingCompareCode
import sill.protocol.PairingProof
import sill.protocol.Tls
import sill.protocol.TokenProof
import sill.protocol.Wire
import java.net.Socket
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * The exchange boundary against a loopback TLS door: comparison requested,
 * early refusal, legacy grant, decline and a retired blocked open. No real
 * Mac, key or device.
 */
class NetworkPairingTest {
  @Test
  fun theEnvironmentIdRuleMatchesA1() {
    assertEquals("appshare-node-1", EnvironmentIdentity.environmentId("node-1"))
  }

  private val node = "Mac-_" + "7".repeat(120)
  private val bridgeProofHex = "12".repeat(32)
  private val recognition = B64u.encode(ByteArray(32) { 7 })

  private fun pinHex(mac: DeviceIdentity): String =
    mac.fingerprint.joinToString("") { "%02x".format(it) }

  private fun invitation(mac: DeviceIdentity, secretHex: String): NetworkPairInvite =
    requireNotNull(NetworkPairInvite.parse("appshare://network-pair?v=1&node=$node&pin=${pinHex(mac)}&secret=$secretHex"))

  private fun engine(port: Int): FixtureEngine =
    FixtureEngine(port, TokenProof.decode(bridgeProofHex)!!, runningStatus(node))

  /** A generous handshake bound: the shared machine may be busy during an offline run. */
  private fun exchange(port: Int) =
    PairingExchange(engine(port), pairingDeviceName(320), handshakeTimeoutMs = 120_000)

  private fun firstRequest(socket: Socket, secretHex: String, phone: DeviceIdentity, mac: DeviceIdentity): Map<String, Any?> {
    val request = requireNotNull(MessageReader(socket.getInputStream()).next())
    assertEquals(Kind.PAIR_REQUEST, request.kind)
    val fields = requireNotNull(Json.parseObject(request.payload))
    val key = requireNotNull(TokenProof.decode(secretHex))
    assertEquals("qr", fields["method"])
    assertEquals(true, fields["compare"])
    // The Mac reads this before anyone compared anything: no personal name and no model.
    assertEquals(setOf("v", "method", "proof", "name", "compare"), fields.keys)
    assertEquals("Android phone", fields["name"])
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

  /** What the native scanner/confirmation seam supplies to the exchange. */
  private class FixtureIo(private val phone: DeviceIdentity) : AttemptIo {
    var settled = false
    var identityCalls = 0
      private set
    var grants = 0
      private set
    var answers = 0
      private set
    var duringHandshake: () -> Unit = {}
    val sockets = mutableListOf<Socket>()

    override val settlement = CompletableFuture<Unit>()

    override fun dialTimeoutMs(): Long = 5_000

    override fun attachBridge(bridge: NetBridge) {
      if (settled) {
        bridge.wipe()
        throw AttemptCancelled()
      }
    }

    override fun attachSocket(socket: Socket) {
      if (settled) {
        socket.close()
        throw AttemptCancelled()
      }
      sockets += socket
      duringHandshake()
    }

    override fun requireActive(): AttemptActive {
      if (settled) throw AttemptCancelled()
      return AttemptActive()
    }

    override fun mintIdentity(): DeviceIdentity {
      if (settled) throw AttemptCancelled()
      identityCalls += 1
      return phone
    }

    override fun macGranted() {
      grants += 1
    }

    override fun answer(read: () -> PairResult): PairResult {
      answers += 1
      return read()
    }
  }

  @Test
  fun anImmediateGrantWithoutComparisonCannotSave() {
    val phone = DeviceIdentity.generate()
    val mac = DeviceIdentity.generate()
    val secretHex = "cd".repeat(32)
    val saved = AtomicReference<PairedMac?>()
    TlsFixture(mac, phone, Tls.PAIRING_ALPN).use { fixture ->
      val door = fixture.serve { socket ->
        firstRequest(socket, secretHex, phone, mac)
        socket.getOutputStream().write(Wire.encodeJson(Kind.PAIR_RESULT, grant(mac, phone, secretHex, compared = false)))
      }
      val io = FixtureIo(phone)
      val refused = assertThrows(Pairing.Failed::class.java) {
        exchange(fixture.port)
          .redeem(invitation(mac, secretHex), compare = {}, persist = { saved.set(it) }, io = io)
      }
      door.get(20, TimeUnit.SECONDS)
      assertEquals(Pairing.UNCOMPARED, refused.message)
      // This Mac already trusts the phone, so the attempt must know it.
      assertEquals(1, io.grants)
      assertEquals(1, io.answers)
      assertEquals(null, saved.get())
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
      val result = exchange(fixture.port)
        .redeem(
          invitation(mac, secretHex),
          compare = { line ->
            shownCode.set(line.code)
            line.accept()
          },
          persist = { saved.set(it) },
          io = FixtureIo(phone),
        )
      door.get(20, TimeUnit.SECONDS)
      assertTrue(result.ok)
      val macRecord = saved.get()
      assertNotNull(macRecord)
      assertEquals(node, macRecord!!.nodeID)
      assertEquals(32, macRecord.recognitionKey?.size)
      val key = requireNotNull(TokenProof.decode(secretHex))
      assertEquals(
        PairingCompareCode.code(PairingProof.macProof(key, mac.fingerprint, phone.fingerprint)),
        shownCode.get(),
      )
    }
  }

  @Test
  fun anAttemptEndedDuringTheHandshakeNeverSendsItsProof() {
    val phone = DeviceIdentity.generate()
    val mac = DeviceIdentity.generate()
    TlsFixture(mac, phone, Tls.PAIRING_ALPN).use { fixture ->
      val door = fixture.serve { socket ->
        assertEquals(null, MessageReader(socket.getInputStream()).next())
      }
      val io = FixtureIo(phone).apply { duringHandshake = { settled = true } }
      assertThrows(AttemptCancelled::class.java) {
        exchange(fixture.port)
          .redeem(invitation(mac, "d5".repeat(32)), compare = {}, persist = { error("saved") }, io = io)
      }
      door.get(20, TimeUnit.SECONDS)
      assertEquals(1, io.identityCalls)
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
      val io = FixtureIo(phone)
      val result = exchange(fixture.port)
        .redeem(invitation(mac, secretHex), compare = { shown.set(it.code) }, persist = { error("saved") }, io = io)
      door.get(20, TimeUnit.SECONDS)
      assertFalse(result.ok)
      assertEquals(0, io.grants)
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
        exchange(fixture.port)
          .redeem(invitation(mac, secretHex), compare = { it.decline() }, persist = { error("saved") }, io = FixtureIo(phone))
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
        val vote = requireNotNull(MessageReader(socket.getInputStream()).next())
        assertEquals(true, requireNotNull(Json.parseObject(vote.payload))["accepted"])
        val answer = grant(mac, phone, secretHex, compared = true).toMutableMap()
        answer.remove("recognitionKey")
        socket.getOutputStream().write(Wire.encodeJson(Kind.PAIR_RESULT, answer))
      }
      assertThrows(Pairing.Failed::class.java) {
        exchange(fixture.port)
          .redeem(invitation(mac, secretHex), compare = { it.accept() }, persist = { error("saved") }, io = FixtureIo(phone))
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
      val pairing = exchange(fixture.port)
      val door = fixture.serve { socket ->
        firstRequest(socket, secretHex, phone, mac)
        val vote = requireNotNull(MessageReader(socket.getInputStream()).next())
        assertEquals(true, requireNotNull(Json.parseObject(vote.payload))["accepted"])
        socket.getOutputStream().write(Wire.encodeJson(Kind.PAIR_RESULT, grant(mac, phone, secretHex, compared = true)))
      }
      pairing.redeem(invitation(mac, secretHex), compare = { it.accept() }, persist = {}, io = FixtureIo(phone))
      door.get(20, TimeUnit.SECONDS)

      val refused = assertThrows(Pairing.Failed::class.java) {
        pairing.redeem(invitation(mac, secretHex), compare = {}, persist = { error("saved") }, io = FixtureIo(phone))
      }
      assertEquals("That code was already used.", refused.message)
    }
  }

  @Test
  fun aBlockedOpenThatWasRetiredNeverMintsOrSends() {
    val phone = DeviceIdentity.generate()
    val mac = DeviceIdentity.generate()
    val entered = CountDownLatch(1)
    val release = CountDownLatch(1)
    val engine = object : PairingEngine {
      override fun status() = runningStatus(node)
      override fun dial(peerId: String, timeoutMs: Long): NetBridge {
        entered.countDown()
        release.await(5, TimeUnit.SECONDS)
        return NetBridge(9, "blocked-handle", ByteArray(32) { 1 })
      }
      override fun release(handle: String) = Unit
    }
    val io = FixtureIo(phone)
    val pool = Executors.newSingleThreadExecutor()
    try {
      val future = pool.submit<PairResult> {
        PairingExchange(engine, pairingDeviceName(600), handshakeTimeoutMs = 120_000)
          .redeem(invitation(mac, "d4".repeat(32)), compare = {}, persist = { error("saved") }, io = io)
      }
      assertTrue(entered.await(5, TimeUnit.SECONDS))
      io.settled = true // the coordinator retired the attempt while dial was blocked
      release.countDown()
      val error = assertThrows(ExecutionException::class.java) { future.get(5, TimeUnit.SECONDS) }
      assertTrue(error.cause is AttemptCancelled)
      assertEquals(0, io.identityCalls)
    } finally {
      pool.shutdownNow()
    }
  }

  @Test
  fun anOfflinePeerIsRefusedWithoutADial() {
    val phone = DeviceIdentity.generate()
    val mac = DeviceIdentity.generate()
    val engine = FixtureEngine(9, TokenProof.decode(bridgeProofHex)!!, runningStatus("another-node"))
    val error = assertThrows(NetError::class.java) {
      PairingExchange(engine, pairingDeviceName(600), handshakeTimeoutMs = 120_000)
        .redeem(invitation(mac, "d2".repeat(32)), compare = {}, persist = { error("saved") }, io = FixtureIo(phone))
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

  @Test
  fun aDroppedConnectionIsNotTheMacsRefusal() {
    val closed = PairingCodes.failure(Pairing.Failed("The Mac closed the connection."))
    assertEquals("refused-closed", PairingScanPolicy.safeFailure(closed))
    assertEquals("refused", PairingCodes.failure(Pairing.Failed("Unexpected answer.")))
  }
}
