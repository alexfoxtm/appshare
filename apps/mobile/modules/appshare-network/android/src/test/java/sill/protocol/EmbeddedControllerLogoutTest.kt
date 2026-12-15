package sill.protocol

import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * The logout contract: terminal evidence is tied to the exact request's
 * generation, a removal reconciles its own durable consent even after a later
 * operation, a later authorization is never stripped by an older removal, and
 * a failed removal keeps the account for recovery.
 */
class EmbeddedControllerLogoutTest {
  private class Durable {
    @Volatile var consent = false
    @Volatile var marker: String? = null
    val evidence get() = marker == ACCOUNT_SAVED
    val saved = CopyOnWriteArrayList<Boolean>()
    val evidenceSaved = CopyOnWriteArrayList<Boolean>()
  }

  private fun controller(
    reply: (String) -> String,
    durable: Durable = Durable(),
    statuses: MutableList<AccountSnapshot> = CopyOnWriteArrayList(),
  ): EmbeddedController {
    val links = object : NodeLinks {
      override fun start() = true
      override fun stop() {}
    }
    return EmbeddedController(
      prepare = {},
      transport = reply,
      links = links,
      accountEnabled = { durable.consent },
      saveAccountEnabled = { enabled ->
        durable.saved.add(enabled)
        durable.consent = enabled
      },
      readAccountEvidence = { durable.marker },
      saveAccountEvidence = { saved ->
        durable.evidenceSaved.add(saved)
        durable.marker = if (saved) ACCOUNT_SAVED else ACCOUNT_REMOVED
      },
    ).also { controller -> controller.onStatus = { snapshot -> statuses.add(snapshot) } }
  }

  private fun awaitTrue(what: String, condition: () -> Boolean) {
    val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
    while (System.nanoTime() < deadline) {
      if (condition()) return
      Thread.sleep(10)
    }
    error("timed out waiting for $what")
  }

  @Test
  fun aRejectedStopNeedsAnotherEngineAcknowledgement() {
    val running = CountDownLatch(1)
    var stops = 0
    val controller = controller(reply = { request ->
      when {
        request.contains("\"op\":\"status\"") -> """{"ok":true,"state":"running"}"""
        request.contains("\"op\":\"stop\"") && ++stops == 1 -> """{"ok":false,"error":"engine-error"}"""
        else -> """{"ok":true}"""
      }
    })
    controller.onStatus = { if (it.state == "running") running.countDown() }
    try {
      controller.foreground("/lane/account", authorized = true)
      assertTrue(running.await(5, TimeUnit.SECONDS))
      assertFalse(runBlocking { controller.stopAndWait() })
      assertEquals("running", controller.snapshot.state)
      assertTrue(runBlocking { controller.stopAndWait() })
      assertEquals(2, stops)
      assertEquals("stopped", controller.snapshot.state)
    } finally {
      controller.shutdown()
    }
  }

  @Test
  fun freshProcessLogoutUsesDurableStateWithoutForeground() {
    val durable = Durable()
    // Process A signs in; only its durable files survive.
    val first = controller(
      reply = { request ->
        when {
          request.contains("\"op\":\"start\"") -> """{"ok":true}"""
          request.contains("\"op\":\"status\"") ->
            """{"ok":true,"state":"running","account":"alex@example.com"}"""
          else -> """{"ok":true}"""
        }
      },
      durable = durable,
    )
    first.foreground("/lane/account", authorized = true)
    awaitTrue("first sign-in") { durable.consent && durable.evidence }
    first.shutdown()

    // Process B starts cold: no configured dir, no prior snapshot, no Start.
    val second = controller(
      reply = { request ->
        if (request.contains("\"op\":\"logout\"")) """{"ok":true,"remoteRevoked":true}"""
        else """{"ok":true,"state":"stopped"}"""
      },
      durable = durable,
    )
    try {
      val outcome = runBlocking { second.logout("/lane/account", 5_000L) }
      val removed = outcome as? LogoutOutcome.Removed ?: error("expected Removed, got $outcome")
      assertEquals("signed-out", removed.failure)
      assertTrue(removed.remoteRevoked)
      assertFalse(durable.consent)
      assertFalse(durable.evidence)
      assertEquals(false, durable.saved.last())
      assertEquals(false, durable.evidenceSaved.last())

      val facts = second.managementStatus()
      assertEquals(removed.generation, facts.generation)
      assertEquals("signed-out", facts.failure)
      assertFalse(facts.canSignOut)
      assertEquals(false, facts.accountSaved)
      assertFalse(facts.autoStartConsent)
      assertEquals("stopped", facts.snapshot.state)

      val payload = removed.toPayload()
      assertEquals(true, payload["ok"])
      assertEquals(true, payload["completed"])
      assertEquals(removed.generation, payload["generation"])
      assertFalse(payload.containsKey("pending"))
    } finally {
      second.shutdown()
    }
  }

  @Test
  fun coldAccountEvidenceDistinguishesUnknownFromRemoved() {
    val durable = Durable().apply { consent = true }
    val controller = controller(reply = { """{"ok":true,"state":"stopped"}""" }, durable = durable)
    try {
      for (marker in listOf(null, "", "damaged")) {
        durable.marker = marker
        val facts = controller.managementStatus()
        assertNull(facts.accountSaved)
        assertTrue(facts.autoStartConsent)
        assertTrue(facts.canSignOut)
      }
      durable.marker = ACCOUNT_SAVED
      assertEquals(true, controller.managementStatus().accountSaved)
      durable.marker = ACCOUNT_REMOVED
      assertEquals(false, controller.managementStatus().accountSaved)
      assertFalse(controller.managementStatus().canSignOut)
      durable.consent = false
      for (marker in listOf(null, ACCOUNT_SAVED, ACCOUNT_REMOVED)) {
        durable.marker = marker
        val facts = controller.managementStatus()
        assertEquals(marker == ACCOUNT_SAVED, facts.accountSaved)
        assertFalse(facts.autoStartConsent)
      }
    } finally {
      controller.shutdown()
    }
  }

  @Test
  fun heldTimeoutReconcilesAfterALaterStop() {
    val gate = CountDownLatch(1)
    val durable = Durable().apply {
      consent = true
      marker = ACCOUNT_SAVED
    }
    val controller = controller(
      reply = { request ->
        if (request.contains("\"op\":\"logout\"")) {
          gate.await()
          """{"ok":true,"remoteRevoked":true}"""
        } else {
          """{"ok":true,"state":"stopped"}"""
        }
      },
      durable = durable,
    )
    try {
      val pending = moduleQueueHandoff(controller) { controller.background() }
      gate.countDown()
      // A dial admitted after Stop drains the engine queue without calling the fake transport.
      assertNull(controller.dial("fixture-peer", 5_000L))
      val facts = controller.managementStatus()
      assertEquals(0L, facts.generation)
      assertEquals(LogoutOutcome.Removed(pending.generation, "signed-out", true), facts.lastLogout)
      assertEquals(false, facts.accountSaved)
      assertFalse(facts.autoStartConsent)
      assertEquals(listOf(false), durable.saved)
      assertEquals(listOf(false), durable.evidenceSaved)
    } finally {
      gate.countDown()
      controller.shutdown()
    }
  }

  @Test
  fun heldTimeoutThenStartKeepsTheLaterAuthorization() {
    val gate = CountDownLatch(1)
    val durable = Durable().apply {
      consent = true
      marker = ACCOUNT_SAVED
    }
    val running = CountDownLatch(1)
    val commands = CopyOnWriteArrayList<String>()
    val controller = controller(
      reply = { request ->
        when {
          request.contains("\"op\":\"logout\"") -> {
            commands.add("logout")
            gate.await()
            """{"ok":true,"remoteRevoked":true}"""
          }
          request.contains("\"op\":\"start\"") -> {
            commands.add("start")
            """{"ok":true}"""
          }
          request.contains("\"op\":\"status\"") -> """{"ok":true,"state":"running","account":"alex@example.com"}"""
          else -> """{"ok":true}"""
        }
      },
      durable = durable,
    ).also { it.onStatus = { status -> if (status.state == "running") running.countDown() } }
    try {
      val pending = moduleQueueHandoff(controller) {
        controller.foreground("/lane/account", authorized = true)
      }
      gate.countDown()

      assertTrue("later Start did not reach running", running.await(5, TimeUnit.SECONDS))
      val facts = controller.managementStatus()
      assertEquals(listOf("logout", "start"), commands)
      assertEquals("running", facts.snapshot.state)
      assertNull(facts.failure)
      assertEquals(LogoutOutcome.Removed(pending.generation, "signed-out", true), facts.lastLogout)
      assertEquals(true, facts.accountSaved)
      assertTrue(facts.autoStartConsent)
      assertEquals(listOf(false, true), durable.saved)
      assertEquals(listOf(false, true), durable.evidenceSaved)
      assertTrue(runBlocking { controller.stopAndWait() })
      controller.foreground("/lane/account")
      assertNull(controller.dial("fixture-peer", 5_000L))
      val stopped = controller.managementStatus()
      assertEquals("stopped", stopped.snapshot.state)
      assertTrue(stopped.canSignOut)
      assertTrue(stopped.accountSaved == true)
      assertFalse(stopped.autoStartConsent)
      assertEquals(listOf("logout", "start"), commands)
    } finally {
      gate.countDown()
      controller.shutdown()
    }
  }

  private fun moduleQueueHandoff(
    controller: EmbeddedController,
    laterOperation: () -> Unit,
  ): LogoutOutcome.Pending = Executors.newSingleThreadExecutor().asCoroutineDispatcher().use { modulesQueue ->
    runBlocking {
      // Expo launches each call on the same dispatcher, which must accept the
      // next call while the engine is held and the logout coroutine is waiting.
      val reply = async(modulesQueue) { controller.logout("/lane/account", 500L) }
      val pending = withContext(modulesQueue) {
        val admitted = controller.managementStatus().lastLogout as? LogoutOutcome.Pending
          ?: error("logout did not reserve its ticket before yielding the module queue")
        assertFalse("logout finished before the later call", reply.isCompleted)
        laterOperation()
        admitted
      }
      assertEquals(pending, reply.await())
      pending
    }
  }

  @Test
  fun failedRemovalKeepsTheAccountAndARecoveryClearsIt() {
    val durable = Durable().apply {
      consent = true
      marker = ACCOUNT_SAVED
    }
    var attempts = 0
    val controller = controller(
      reply = { request ->
        if (request.contains("\"op\":\"logout\"")) {
          attempts += 1
          if (attempts == 1) """{"ok":false,"error":"engine-error"}"""
          else """{"ok":true,"remoteRevoked":false}"""
        } else {
          """{"ok":true,"state":"stopped"}"""
        }
      },
      durable = durable,
    )
    try {
      val failed = runBlocking { controller.logout("/lane/account", 5_000L) } as? LogoutOutcome.Failed
        ?: error("expected Failed")
      assertFalse(durable.consent)
      assertTrue(durable.evidence)
      controller.foreground("/lane/account")
      assertNull(controller.dial("fixture-peer", 5_000L))
      val facts = controller.managementStatus()
      assertFalse(facts.autoStartConsent)
      assertEquals(true, facts.accountSaved)
      assertEquals(failed.generation, facts.generation)
      assertEquals("logout-state", facts.failure)
      assertEquals(failed, facts.lastLogout)
      assertTrue(facts.canSignOut)

      val recovered = runBlocking { controller.logout("/lane/account", 5_000L) } as? LogoutOutcome.Removed
        ?: error("expected Removed on recovery")
      assertEquals("remote-revocation-unconfirmed", recovered.failure)
      assertTrue(recovered.generation > failed.generation)
      assertEquals(recovered, controller.managementStatus().lastLogout)
      assertFalse(durable.consent)
      assertFalse(durable.evidence)
    } finally {
      controller.shutdown()
    }
  }

  @Test
  fun pendingIsNeverASuccessClaim() {
    val payload = LogoutOutcome.Pending(7).toPayload()
    assertEquals(true, payload["ok"])
    assertEquals(true, payload["pending"])
    assertEquals(7L, payload["generation"])
    assertFalse(payload.containsKey("completed"))
    assertFalse(payload.containsKey("state"))
    assertFalse(payload.containsKey("failure"))
  }
}
