package expo.modules.appsharenetwork

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Test
import sill.protocol.EmbeddedController
import sill.protocol.NodeLinks
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit

/**
 * Stop is acknowledged only when the engine accepted it: a saved preference
 * and a matching generation alone are not a stop. A rejected or unreachable
 * engine answers with the existing stop-failed code.
 */
class StopAcknowledgementTest {
  private class Engine {
    @Volatile var stop: () -> String = { """{"ok":true}""" }
  }

  private fun controller(
    engine: Engine,
    saved: MutableList<Boolean> = CopyOnWriteArrayList(),
  ): EmbeddedController {
    val links = object : NodeLinks {
      override fun start() = true
      override fun stop() {}
    }
    return EmbeddedController(
      prepare = {},
      transport = { request ->
        when {
          request.contains("\"op\":\"start\"") -> """{"ok":true}"""
          request.contains("\"op\":\"status\"") ->
            """{"ok":true,"state":"running","account":"alex@example.com"}"""
          request.contains("\"op\":\"stop\"") -> engine.stop()
          else -> """{"ok":true}"""
        }
      },
      links = links,
      accountEnabled = { true },
      saveAccountEnabled = { saved.add(it) },
    )
  }

  private fun awaitTrue(what: String, condition: () -> Boolean) {
    val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
    while (System.nanoTime() < deadline) {
      if (condition()) return
      Thread.sleep(10)
    }
    error("timed out waiting for $what")
  }

  private fun running(engine: Engine, saved: MutableList<Boolean> = CopyOnWriteArrayList()): EmbeddedController =
    controller(engine, saved).also { controller ->
      controller.foreground("/lane/account", authorized = true)
      awaitTrue("running") { controller.snapshot.state == "running" }
    }

  @Test
  fun engineRejectionIsTheExistingStopFailed() {
    val engine = Engine().apply { stop = { """{"ok":false,"error":"engine-error"}""" } }
    val saved = CopyOnWriteArrayList<Boolean>()
    val controller = running(engine, saved)
    try {
      val reply = NetworkCallPolicy.stopReply(runBlocking { controller.stopAndWait() })
      assertEquals(mapOf("ok" to false, "error" to "stop-failed"), reply)
      // The user's Stop still survives another launch, but the node is not claimed stopped.
      assertEquals(listOf(false), saved)
      assertEquals("running", controller.snapshot.state)
    } finally {
      controller.shutdown()
    }
  }

  @Test
  fun engineAcceptanceIsSuccess() {
    val controller = running(Engine())
    try {
      val reply = NetworkCallPolicy.stopReply(runBlocking { controller.stopAndWait() })
      assertEquals(mapOf("ok" to true, "acknowledged" to true), reply)
      assertEquals("stopped", controller.snapshot.state)
    } finally {
      controller.shutdown()
    }
  }

  @Test
  fun unreachableEngineIsNotAnAcknowledgement() {
    val engine = Engine().apply { stop = { throw IllegalStateException("transport") } }
    val controller = running(engine)
    try {
      val reply = NetworkCallPolicy.stopReply(runBlocking { controller.stopAndWait() })
      assertEquals(mapOf("ok" to false, "error" to "stop-failed"), reply)
    } finally {
      controller.shutdown()
    }
  }

  @Test
  fun nothingToStopStillCounts() {
    val controller = controller(Engine())
    try {
      val reply = NetworkCallPolicy.stopReply(runBlocking { controller.stopAndWait() })
      assertEquals(mapOf("ok" to true, "acknowledged" to true), reply)
    } finally {
      controller.shutdown()
    }
  }
}
