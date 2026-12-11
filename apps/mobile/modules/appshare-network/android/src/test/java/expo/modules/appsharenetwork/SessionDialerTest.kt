package expo.modules.appsharenetwork

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.DeviceIdentity
import sill.protocol.MacId
import sill.protocol.NetBridge
import sill.protocol.NetError
import sill.protocol.PairedMac
import sill.protocol.Tls
import sill.protocol.TokenProof
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/** The dial seam: existing identity only, pin, ALPN, and one release on success and failure. */
class SessionDialerTest {
  private val proofHex = "12".repeat(32)

  private class TestScheduler : DeadlineScheduler {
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

  private fun savedMac(identity: DeviceIdentity, nodeID: String? = "node-1"): PairedMac =
    PairedMac(
      macID = MacId.make(identity.fingerprint),
      name = "Studio",
      fingerprint = identity.fingerprint,
      recognitionKey = ByteArray(32) { 5 },
      nodeID = nodeID,
    )

  @Test
  fun dialsThePinnedMacOnTheSessionAlpnAndReleasesOnce() {
    val phone = DeviceIdentity.generate()
    val mac = DeviceIdentity.generate()
    val scheduler = TestScheduler()
    TlsFixture(mac, phone, Tls.SESSION_ALPN).use { fixture ->
      val engine = FixtureEngine(fixture.port, TokenProof.decode(proofHex)!!, runningStatus("node-1"))
      val store = PairedMacs(MapStore()).apply { save(savedMac(mac)) }
      val done = CountDownLatch(1)
      val arrived = fixture.serve { socket ->
        assertTrue(socket.applicationProtocol == Tls.SESSION_ALPN)
        done.await(20, TimeUnit.SECONDS)
      }

      val session = SessionDialer(store, { phone }, engine, scheduler).dial("node-1")
      assertFalse(session.socket.isClosed)
      assertEquals(0, engine.releases)
      assertTrue(scheduler.closed >= 1)
      session.release()
      assertTrue(session.socket.isClosed)
      assertEquals(1, engine.releases)
      session.release()
      assertEquals(1, engine.releases)
      done.countDown()
      arrived.get(20, TimeUnit.SECONDS)
    }
  }

  @Test
  fun aWrongPinIsRefusedAndTheBridgeIsReleased() {
    val phone = DeviceIdentity.generate()
    val mac = DeviceIdentity.generate()
    val other = DeviceIdentity.generate()
    TlsFixture(mac, phone, Tls.SESSION_ALPN).use { fixture ->
      val engine = FixtureEngine(fixture.port, TokenProof.decode(proofHex)!!, runningStatus("node-1"))
      val store = PairedMacs(MapStore()).apply { save(savedMac(other)) }
      val reachedApp = AtomicBoolean(false)
      val arrived = fixture.serve { reachedApp.set(true) }

      assertThrows(Tls.PinRefused::class.java) {
        SessionDialer(store, { phone }, engine, TestScheduler()).dial("node-1")
      }

      assertEquals(1, engine.releases)
      assertFalse(reachedApp.get())
      runCatching { arrived.get(20, TimeUnit.SECONDS) }
    }
  }

  @Test
  fun aDoorWithoutTheSessionAlpnIsRefusedAndTheBridgeIsReleased() {
    val phone = DeviceIdentity.generate()
    val mac = DeviceIdentity.generate()
    TlsFixture(mac, phone, alpn = null).use { fixture ->
      val engine = FixtureEngine(fixture.port, TokenProof.decode(proofHex)!!, runningStatus("node-1"))
      val store = PairedMacs(MapStore()).apply { save(savedMac(mac)) }
      val done = CountDownLatch(1)
      val held = fixture.serve { done.await(20, TimeUnit.SECONDS) }

      assertThrows(Tls.AlpnRefused::class.java) {
        SessionDialer(store, { phone }, engine, TestScheduler()).dial("node-1")
      }

      assertEquals(1, engine.releases)
      done.countDown()
      runCatching { held.get(20, TimeUnit.SECONDS) }
    }
  }

  @Test
  fun aMissingKeyNeverMintsOneForASession() {
    val mac = DeviceIdentity.generate()
    val engine = FixtureEngine(9, TokenProof.decode(proofHex)!!, runningStatus("node-1"))
    val store = PairedMacs(MapStore()).apply { save(savedMac(mac)) }

    val missing = assertThrows(NetError::class.java) {
      SessionDialer(store, { null }, engine, TestScheduler()).dial("node-1")
    }

    assertEquals("identity-unavailable", missing.code)
    assertEquals(0, engine.dials)
  }

  @Test
  fun aDeadlineDuringTheEngineDialIsATimeoutAndReleasesTheLateBridge() {
    val phone = DeviceIdentity.generate()
    val mac = DeviceIdentity.generate()
    val scheduler = TestScheduler()
    var releases = 0
    val engine = object : PairingEngine {
      override fun status() = runningStatus("node-1")

      override fun dial(peerId: String, timeoutMs: Long): NetBridge {
        scheduler.fire() // the deadline wins while the engine dial is still running
        return NetBridge(9, "late-handle", ByteArray(32) { 1 })
      }

      override fun release(handle: String) {
        releases += 1
      }
    }
    val store = PairedMacs(MapStore()).apply { save(savedMac(mac)) }

    val error = assertThrows(NetError::class.java) {
      SessionDialer(store, { phone }, engine, scheduler).dial("node-1")
    }

    assertEquals("timeout", error.code)
    assertEquals(1, releases)
  }

  @Test
  fun anUnknownPeerOrUnverifiedNodeHasNoPath() {
    val phone = DeviceIdentity.generate()
    val mac = DeviceIdentity.generate()
    val engine = FixtureEngine(9, TokenProof.decode(proofHex)!!, runningStatus("node-1"))
    val store = PairedMacs(MapStore())

    val unknown = assertThrows(NetError::class.java) {
      SessionDialer(store, { phone }, engine, TestScheduler()).dial("node-1")
    }
    assertEquals("not-paired", unknown.code)

    store.save(savedMac(mac, nodeID = null))
    val noNode = assertThrows(NetError::class.java) {
      SessionDialer(store, { phone }, engine, TestScheduler()).dial("node-1")
    }
    assertEquals("not-paired", noNode.code)
    assertEquals(0, engine.dials)
  }
}
