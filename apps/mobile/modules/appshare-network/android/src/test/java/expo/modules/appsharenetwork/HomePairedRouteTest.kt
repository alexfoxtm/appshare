package expo.modules.appsharenetwork

import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.DeviceIdentity
import sill.protocol.MacId
import sill.protocol.NetBridge
import sill.protocol.NetPeer
import sill.protocol.NetStatus
import sill.protocol.Tls

/** The saved node is a hint: tried first, then the bounded pin-verified search. */
class HomePairedRouteTest {
  private val phone = DeviceIdentity.generate()
  private val peers = (1..9).map { "peer-$it" }

  private class Peers(
    private val ids: List<String>,
    private val ports: Map<String, Int>,
  ) : PairingEngine {
    val dialed = mutableListOf<String>()

    override fun status() = NetStatus("running", null, null, null,
      ids.map { NetPeer(it, "Mac $it", true) }, null, false)

    override fun dial(peerId: String, timeoutMs: Long): NetBridge {
      dialed += peerId
      // Port 0 has no path, so a peer that is not the fixture fails at once.
      return NetBridge(ports[peerId] ?: 0, "handle-$peerId", ByteArray(32) { 1 })
    }

    override fun release(handle: String) {}
  }

  private class TestScheduler : DeadlineScheduler {
    override fun schedule(delayMs: Long, task: () -> Unit): AutoCloseable = AutoCloseable { }
  }

  private fun owner(mac: DeviceIdentity, node: String?) =
    LanOwner(MacId.make(mac.fingerprint), "Studio", mac.fingerprint, ByteArray(32) { 5 }, node)

  private fun route(engine: PairingEngine) =
    HomePairedRoute(engine, SessionDialer(PairedMacs(MapStore()), { phone }, engine, TestScheduler()), { 0L })

  private fun HomePairedRoute.open(mac: DeviceIdentity, node: String?): HomePairedFallback.PairedSession? =
    begin(owner(mac, node), mac.fingerprint, node, phone,
      System.nanoTime() + TimeUnit.SECONDS.toNanos(30), { true }).open()

  @Test fun theSavedNodeReachesTheNinthOnlinePeer() {
    val mac = DeviceIdentity.generate()
    TlsFixture(mac, phone, Tls.SESSION_ALPN).use { fixture ->
      val engine = Peers(peers, mapOf("peer-9" to fixture.port))
      val done = CountDownLatch(1)
      val arrived = fixture.serve { done.await(20, TimeUnit.SECONDS) }

      val session = route(engine).open(mac, "peer-9")

      assertNotNull(session)
      assertEquals(listOf("peer-9"), engine.dialed)
      session!!.close()
      done.countDown()
      arrived.get(20, TimeUnit.SECONDS)
    }
  }

  @Test fun withoutTheHintTheNinthPeerIsOutOfReach() {
    val mac = DeviceIdentity.generate()
    TlsFixture(mac, phone, Tls.SESSION_ALPN).use { fixture ->
      val engine = Peers(peers, mapOf("peer-9" to fixture.port))

      assertNull(route(engine).open(mac, null))
      assertEquals(peers.take(8), engine.dialed)
    }
  }

  @Test fun aStaleNodeFallsBackToTheBoundedSearch() {
    val mac = DeviceIdentity.generate()
    TlsFixture(mac, phone, Tls.SESSION_ALPN).use { fixture ->
      val engine = Peers(peers, mapOf("peer-3" to fixture.port))
      val done = CountDownLatch(1)
      val arrived = fixture.serve { done.await(20, TimeUnit.SECONDS) }

      val session = route(engine).open(mac, "peer-1")

      assertNotNull(session)
      assertEquals(listOf("peer-1", "peer-2", "peer-3"), engine.dialed)
      session!!.close()
      done.countDown()
      arrived.get(20, TimeUnit.SECONDS)
    }
  }

  @Test fun aWrongPinIsNeverAcceptedOnTheFallback() {
    val mac = DeviceIdentity.generate()
    val other = DeviceIdentity.generate()
    TlsFixture(mac, phone, Tls.SESSION_ALPN).use { fixture ->
      val engine = Peers(peers, mapOf("peer-3" to fixture.port))
      val arrived = fixture.serve { }

      assertNull(route(engine).open(other, "peer-1"))
      assertTrue(engine.dialed.contains("peer-3"))
      runCatching { arrived.get(20, TimeUnit.SECONDS) }
    }
  }

  @Test fun aWrongPinIsNeverAcceptedOnTheSavedNode() {
    val mac = DeviceIdentity.generate()
    val other = DeviceIdentity.generate()
    TlsFixture(mac, phone, Tls.SESSION_ALPN).use { fixture ->
      val engine = Peers(peers, mapOf("peer-9" to fixture.port))
      val arrived = fixture.serve { }

      assertNull(route(engine).open(other, "peer-9"))
      assertEquals(listOf("peer-9") + peers.take(7), engine.dialed)
      runCatching { arrived.get(20, TimeUnit.SECONDS) }
    }
  }
}
