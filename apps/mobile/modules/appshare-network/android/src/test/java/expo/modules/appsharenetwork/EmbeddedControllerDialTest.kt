package expo.modules.appsharenetwork

import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.EmbeddedController
import sill.protocol.Json
import sill.protocol.NetBridge
import sill.protocol.NodeLinks

class EmbeddedControllerDialTest {
  @Test
  fun aSuccessfulDialTransfersTheLeaseToItsCaller() = withEngine { engine ->
    val bridge = engine.dial("active")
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
          if (peer == "late") {
            lateEntered.countDown()
            check(finishLate.await(5, TimeUnit.SECONDS))
          }
          mapOf("ok" to true, "port" to 12345, "handle" to "bridge-$peer", "token" to "ab".repeat(32))
        }
        "close" -> {
          closed.add(body["handle"] as String)
          mapOf("ok" to true)
        }
        else -> error("Unexpected engine operation")
      }
      return Json.write(reply)
    }
  }
}
