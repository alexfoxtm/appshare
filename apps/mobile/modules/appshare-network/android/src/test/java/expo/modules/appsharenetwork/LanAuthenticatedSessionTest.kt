package expo.modules.appsharenetwork

import expo.modules.appsharenetwork.LanSessionOpenError.Reason
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.DeviceIdentity
import sill.protocol.MacId
import sill.protocol.PairedMac
import sill.protocol.Tls
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

class LanAuthenticatedSessionTest {
  private val phone = DeviceIdentity.generate()
  private val mac = DeviceIdentity.generate()
  private val pair = PairedMac(MacId.make(mac.fingerprint), "Fixture Mac", mac.fingerprint, ByteArray(32))
  private val loopback = InetAddress.getByAddress(byteArrayOf(127, 0, 0, 1))

  @Test fun transfersOnlyPinnedMutualTlsThenClosesOnSameIdPinChange() {
    TlsFixture(mac, phone, Tls.SESSION_ALPN, bridgePreamble = false).use { door ->
      val remote = door.serve { it.applicationProtocol }
      var saved = pair
      val attempt = LanSessionAttempt(route(door.port), pair, { saved }, { true }, { phone })
      attempt.use {
        attempt.open().use { session ->
          val socket = session.socketIfCurrent()
          assertNotNull(socket)
          val differentPin = pair.fingerprint.copyOf().apply { this[31] = (this[31].toInt() xor 1).toByte() }
          saved = saved.copy(fingerprint = differentPin)
          assertNull(session.socketIfCurrent())
          assertEquals(true, socket?.isClosed)
          assertEquals(Tls.SESSION_ALPN, remote.get(10, TimeUnit.SECONDS))
        }
      }
    }
  }

  @Test fun refusesWrongPinMissingAlpnStaleRouteAndCancelledAttempt() {
    val other = DeviceIdentity.generate()
    for ((server, protocol, reason) in listOf(
      Triple(other, Tls.SESSION_ALPN, Reason.PIN),
      Triple(mac, null, Reason.ALPN),
      Triple(mac, Tls.PAIRING_ALPN, Reason.TRANSPORT),
    )) {
      TlsFixture(server, phone, protocol, bridgePreamble = false).use { door ->
        door.serve { }
        LanSessionAttempt(route(door.port), pair, { pair }, { true }, { phone }).use { attempt ->
          assertEquals(reason, assertThrows(LanSessionOpenError::class.java) { attempt.open() }.reason)
        }
      }
    }

    // The observation expires during native preparation, before TCP.
    lateinit var attempt: LanSessionAttempt
    var bound: Socket? = null
    val route = route(1, bind = { socket -> bound = socket; attempt.close() })
    attempt = LanSessionAttempt(route, pair, { pair }, { true }, { phone })
    assertEquals(Reason.CANCELLED, assertThrows(LanSessionOpenError::class.java) { attempt.open() }.reason)
    assertEquals(true, bound?.isClosed)
    attempt.close()

    ServerSocket(0, 1, loopback).use { stalled ->
      LanSessionAttempt(route(stalled.localPort), pair, { pair }, { true }, { phone }).use { stalledAttempt ->
        val result = CompletableFuture.supplyAsync {
          assertThrows(LanSessionOpenError::class.java) { stalledAttempt.open() }.reason
        }
        stalled.accept().use {
          stalledAttempt.close()
          assertEquals(Reason.CANCELLED, result.get())
        }
      }
    }

    lateinit var expire: () -> Unit
    val timer = DeadlineScheduler { _, fire -> expire = fire; AutoCloseable {} }
    val timed = route(1, bind = { expire() })
    LanSessionAttempt(timed, pair, { pair }, { true }, { phone }, timer).use {
      assertEquals(Reason.TIMEOUT, assertThrows(LanSessionOpenError::class.java) { it.open() }.reason)
    }

    LanSessionAttempt(route(1, current = { false }), pair, { pair }, { true }, { phone }).use {
      assertEquals(Reason.NO_PATH, assertThrows(LanSessionOpenError::class.java) { it.open() }.reason)
    }
  }

  @Test fun deadlineClosesTheSocketWhileFinalSavedReadIsBlocked() {
    TlsFixture(mac, phone, Tls.SESSION_ALPN, bridgePreamble = false).use { door ->
      // Locate the final read through the public open path so this exercises
      // the same interleaving even when the earlier validation stages change.
      var finalRead = 0
      door.serve { }
      LanSessionAttempt(route(door.port), pair, { finalRead++; pair }, { true }, { phone })
        .open().close()

      door.serve { }
      val reading = CountDownLatch(1)
      val allowReturn = CountDownLatch(1)
      val deadline = CompletableFuture<() -> Unit>()
      val timer = DeadlineScheduler { _, fire -> deadline.complete(fire); AutoCloseable {} }
      var raw: Socket? = null
      val bound = route(door.port, bind = { raw = it })
      var reads = 0
      val readSaved = {
        if (++reads == finalRead) {
          reading.countDown()
          allowReturn.await()
        }
        pair
      }
      LanSessionAttempt(bound, pair, readSaved, { true }, { phone }, timer).use { attempt ->
        val result = CompletableFuture.supplyAsync {
          assertThrows(LanSessionOpenError::class.java) { attempt.open().close() }.reason
        }
        try {
          assertTrue("open reached its final saved-record read", reading.await(10, TimeUnit.SECONDS))
          deadline.get().invoke()
          assertEquals("deadline closed the pending TCP socket during the store read", true, raw?.isClosed)
        } finally {
          allowReturn.countDown()
        }
        assertEquals(Reason.TIMEOUT, result.get(10, TimeUnit.SECONDS))
      }
    }
  }

  @Test fun revocationClosesOnlyTheOwningPendingOrLiveAttempt() {
    val live = LanRouteLifetime()
    val pending = LanRouteLifetime()
    TlsFixture(mac, phone, Tls.SESSION_ALPN, bridgePreamble = false).use { door ->
      door.serve { it.applicationProtocol }
      LanSessionAttempt(route(door.port), pair, { pair }, { live.isCurrent }, { phone },
        observeRevocation = live::observe).use { liveAttempt ->
        liveAttempt.open().use { session ->
          val socket = session.socketIfCurrent()
          assertNotNull(socket)

          var raw: Socket? = null
          var reads = 0
          val readSaved = {
            if (++reads == 3) {
              pending.revoke()
              assertEquals(true, raw?.isClosed)
            }
            pair
          }
          LanSessionAttempt(route(1, bind = { raw = it }), pair, readSaved,
            { pending.isCurrent }, { phone }, observeRevocation = pending::observe).use { pendingAttempt ->
            assertEquals(Reason.STALE, assertThrows(LanSessionOpenError::class.java) {
              pendingAttempt.open()
            }.reason)
          }

          assertTrue(session.socketIfCurrent() === socket)
          live.revoke()
          assertEquals(true, socket?.isClosed)
          assertNull(session.socketIfCurrent())
        }
      }
    }
  }

  private fun route(port: Int, bind: (Socket) -> Unit = {}, current: () -> Boolean = { true }): LanSessionRoute =
    object : LanSessionRoute {
      override val endpoint = InetSocketAddress(loopback, port)
      override fun bind(socket: Socket) = bind(socket)
      override fun isCurrent(source: InetAddress?) = current() && (source == null || source == loopback)
    }
}
