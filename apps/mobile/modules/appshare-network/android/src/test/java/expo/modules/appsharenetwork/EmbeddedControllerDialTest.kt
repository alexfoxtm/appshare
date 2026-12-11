package expo.modules.appsharenetwork

import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionStage
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.EmbeddedController
import sill.protocol.Json
import sill.protocol.NetBridge
import sill.protocol.NetPeer
import sill.protocol.NetStatus
import sill.protocol.NodeLinks

class EmbeddedControllerDialTest {
  @Test
  fun aSuccessfulDialTransfersTheLeaseToItsCaller() = withEngine { engine ->
    val settlement = CompletableFuture<Unit>()
    val bridge = requireNotNull(engine.controller.dial("active", 5_000, settlement))
    settlement.complete(Unit)
    assertEquals("bridge-active", bridge.handle)
    assertTrue(bridge.proof.all { it == 0xab.toByte() })
    assertTrue(engine.closed.isEmpty())

    engine.controller.release(bridge.handle)
    engine.assertClosed(bridge.handle)
  }

  @Test
  fun anAbandonedDialReleasesOnlyItsOwnLease() = withEngine { engine ->
    val active = engine.dial("active")
    try {
      assertNull(engine.controller.dial("late") {
        assertTrue(engine.lateEntered.await(5, TimeUnit.SECONDS))
        throw TimeoutException()
      })
    } finally {
      engine.finishLate.countDown()
    }
    engine.assertClosed("bridge-late")

    for (interrupt in listOf(false, true)) {
      val peer = if (interrupt) "interrupted" else "timed-out"
      lateinit var abandoned: NetBridge
      try {
        assertNull(engine.controller.dial(peer) { result ->
          abandoned = requireNotNull(result.get(5, TimeUnit.SECONDS))
          assertTrue(abandoned.proof.all { it == 0xab.toByte() })
          if (interrupt) throw InterruptedException()
          throw TimeoutException()
        })
        assertEquals(interrupt, Thread.currentThread().isInterrupted)
      } finally {
        Thread.interrupted()
      }
      assertTrue(abandoned.proof.all { it == 0.toByte() })
      engine.assertClosed("bridge-$peer")
    }

    assertTrue(active.proof.all { it == 0xab.toByte() })
    engine.controller.release(active.handle)
    engine.assertClosed(active.handle)
  }

  @Test
  fun cancellingAHeldPairingDialFreesTheWorkerAndPreservesTheReplacementDeadline() = withEngine { engine ->
    val worker = Executors.newSingleThreadExecutor()
    val now = AtomicLong(1_000)
    val allowReplacement = CountDownLatch(1)
    val replacementDial = LinkedBlockingQueue<Long>()
    val states = ConcurrentLinkedQueue<PairingState>()
    val mints = AtomicInteger()
    val saves = AtomicInteger()
    val pairingEngine = object : PairingEngine {
      override fun status() = NetStatus(
        state = "running",
        name = null,
        account = null,
        tailnet = null,
        peers = listOf(NetPeer("late", "Old Mac", true), NetPeer("replacement", "New Mac", true)),
        authURL = null,
        remoteRevoked = false,
      )

      override fun dial(peerId: String, timeoutMs: Long): NetBridge? = error("Missing settlement")

      override fun dial(peerId: String, timeoutMs: Long, settlement: CompletionStage<*>): NetBridge? {
        if (peerId == "replacement") replacementDial.add(timeoutMs)
        return engine.controller.dial(peerId, timeoutMs, settlement)
      }

      override fun release(handle: String) = engine.controller.release(handle)
    }
    val coordinator = PairingCoordinator(
      executor = worker,
      exchange = PairingExchange(pairingEngine, "Fixture", null)::redeem,
      persist = { saves.incrementAndGet() },
      identity = {
        mints.incrementAndGet()
        error("Unexpected identity")
      },
      publish = { states.add(it) },
      now = now::get,
      schedule = DeadlineScheduler { _, _ -> AutoCloseable {} },
    )
    fun invite(peer: String) = requireNotNull(
      NetworkPairInvite.parse(
        "appshare://network-pair?v=1&node=$peer&pin=${"ab".repeat(32)}&secret=${"cd".repeat(32)}",
        now.get(),
      ),
    )

    try {
      assertTrue(coordinator.start(invite("late"), "late", null))
      val retired = requireNotNull(coordinator.snapshot().attempt)
      assertTrue(engine.lateEntered.await(5, TimeUnit.SECONDS))

      worker.execute { check(allowReplacement.await(5, TimeUnit.SECONDS)) }
      assertTrue(coordinator.cancel(retired))
      assertTrue(coordinator.start(invite("replacement"), "replacement", null))
      assertFalse(coordinator.cancel(retired))
      now.addAndGet(5_000)
      allowReplacement.countDown()

      assertEquals(PairingCoordinator.ATTEMPT_DEADLINE_MS - 5_000, replacementDial.poll(2, TimeUnit.SECONDS))
      assertEquals(listOf("dial:late"), engine.operations.toList())

      engine.finishLate.countDown()
      worker.submit {}.get(5, TimeUnit.SECONDS)
      assertEquals(listOf("dial:late", "close:bridge-late", "dial:replacement"), engine.operations.toList())
      engine.assertClosed("bridge-late")
      assertEquals(listOf("cancelled"), states.filter { it.attempt == retired }.mapNotNull { it.error })
      assertEquals("no-path", coordinator.snapshot().error)
      assertEquals(0, mints.get())
      assertEquals(0, saves.get())
    } finally {
      allowReplacement.countDown()
      engine.finishLate.countDown()
      worker.shutdown()
      assertTrue(worker.awaitTermination(5, TimeUnit.SECONDS))
    }
  }

  @Test
  fun aSettledQueuedDialSkipsTheNativeTransport() = withEngine { engine ->
    val worker = Executors.newSingleThreadExecutor()
    val settlement = CompletableFuture<Unit>()
    try {
      val held = worker.submit<NetBridge> { engine.dial("late") }
      assertTrue(engine.lateEntered.await(5, TimeUnit.SECONDS))
      assertNull(engine.controller.dial("queued", settlement) { result ->
        settlement.complete(Unit)
        assertTrue(result.isDone)
        result.getNow(null)
      })
      assertNull(engine.controller.dial("already-settled", 2_000, settlement))

      engine.finishLate.countDown()
      engine.controller.release(held.get(5, TimeUnit.SECONDS).handle)
      engine.assertClosed("bridge-late")
      assertEquals(listOf("dial:late", "close:bridge-late"), engine.operations.toList())
    } finally {
      engine.finishLate.countDown()
      worker.shutdown()
      assertTrue(worker.awaitTermination(5, TimeUnit.SECONDS))
    }
  }

  private fun withEngine(test: (FakeEngine) -> Unit) {
    val engine = FakeEngine()
    try {
      engine.controller.foreground("fixture")
      test(engine)
    } finally {
      engine.controller.shutdown()
    }
    assertTrue(engine.stopped.await(5, TimeUnit.SECONDS))
    assertTrue(engine.closed.isEmpty())
  }

  private class FakeEngine {
    val closed = LinkedBlockingQueue<String>()
    val operations = ConcurrentLinkedQueue<String>()
    val stopped = CountDownLatch(1)
    val lateEntered = CountDownLatch(1)
    val finishLate = CountDownLatch(1)

    val controller = EmbeddedController(
      prepare = {},
      transport = ::request,
      links = object : NodeLinks {
        override fun start() = true
        override fun stop() = stopped.countDown()
      },
      intervalMs = TimeUnit.HOURS.toMillis(1),
      accountEnabled = { true },
    )

    fun dial(peer: String) = requireNotNull(controller.dial(peer, 5_000))

    fun assertClosed(handle: String) = assertEquals(handle, closed.poll(5, TimeUnit.SECONDS))

    private fun request(request: String): String {
      val body = Json.parse(request) as Map<*, *>
      val reply = when (body["op"]) {
        "start", "stop" -> mapOf("ok" to true)
        "status" -> mapOf("ok" to true, "state" to "running")
        "dial" -> {
          val peer = body["peer"]
          operations.add("dial:$peer")
          if (peer == "late") {
            lateEntered.countDown()
            check(finishLate.await(5, TimeUnit.SECONDS))
          }
          if (peer == "replacement") {
            mapOf("ok" to false, "error" to "no-path")
          } else {
            mapOf("ok" to true, "port" to 12345, "handle" to "bridge-$peer", "token" to "ab".repeat(32))
          }
        }
        "close" -> {
          val handle = body["handle"] as String
          operations.add("close:$handle")
          closed.add(handle)
          mapOf("ok" to true)
        }
        else -> error("Unexpected engine operation")
      }
      return Json.write(reply)
    }
  }
}
