package sill.protocol

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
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
    @Volatile var evidence = false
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
      hasAccountEvidence = { durable.evidence },
      saveAccountEvidence = { saved ->
        durable.evidenceSaved.add(saved)
        durable.evidence = saved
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
      val outcome = second.logout("/lane/account", 5_000L)
      val removed = outcome as? LogoutOutcome.Removed ?: error("expected Removed, got $outcome")
      assertEquals("signed-out", removed.failure)
      assertTrue(removed.remoteRevoked)
      assertFalse(durable.consent)
      assertFalse(durable.evidence)
      assertEquals(false, durable.saved.last())
      assertEquals(false, durable.evidenceSaved.last())

      val facts = second.managementStatus(durable.evidence, durable.consent)
      assertEquals(removed.generation, facts.generation)
      assertEquals("signed-out", facts.failure)
      assertFalse(facts.canSignOut)
      assertFalse(facts.accountSaved)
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
  fun consentAloneIsNotAccountEvidence() {
    val durable = Durable().apply { consent = true }
    val controller = controller(reply = { """{"ok":true,"state":"stopped"}""" }, durable = durable)
    try {
      val facts = controller.managementStatus(durable.evidence, durable.consent)
      assertFalse(facts.accountSaved)
      assertTrue(facts.autoStartConsent)
    } finally {
      controller.shutdown()
    }
  }

  @Test
  fun heldTimeoutReconcilesAfterALaterStop() {
    val gate = CountDownLatch(1)
    val durable = Durable().apply {
      consent = true
      evidence = true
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
      var outcome: LogoutOutcome? = null
      val worker = Thread { outcome = controller.logout("/lane/account", 100L) }
      worker.start()
      worker.join(5_000)
      assertTrue("expected a held timeout, got $outcome", outcome is LogoutOutcome.Pending)

      // A later Stop advances the epoch while the removal is still held.
      controller.background()
      gate.countDown()

      // The actual removal still owns its durable cleanup.
      awaitTrue("durable sign-out") { !durable.consent && !durable.evidence }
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
      evidence = true
    }
    val controller = controller(
      reply = { request ->
        when {
          request.contains("\"op\":\"logout\"") -> {
            gate.await()
            """{"ok":true,"remoteRevoked":true}"""
          }
          request.contains("\"op\":\"start\"") -> """{"ok":true}"""
          request.contains("\"op\":\"status\"") -> """{"ok":true,"state":"running","account":"alex@example.com"}"""
          else -> """{"ok":true}"""
        }
      },
      durable = durable,
    )
    try {
      var outcome: LogoutOutcome? = null
      val worker = Thread { outcome = controller.logout("/lane/account", 100L) }
      worker.start()
      worker.join(5_000)
      assertTrue("expected a held timeout, got $outcome", outcome is LogoutOutcome.Pending)

      // A later explicit Start is queued behind the held removal.
      controller.foreground("/lane/account", authorized = true)
      gate.countDown()

      // The older removal must not strip the newer authorization's state.
      awaitTrue("later sign-in") {
        durable.saved.contains(true) && durable.evidenceSaved.contains(true)
      }
      assertTrue(durable.consent)
      assertTrue(durable.evidence)
    } finally {
      gate.countDown()
      controller.shutdown()
    }
  }

  @Test
  fun failedRemovalKeepsTheAccountAndARecoveryClearsIt() {
    val durable = Durable().apply {
      consent = true
      evidence = true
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
      val failed = controller.logout("/lane/account", 5_000L) as? LogoutOutcome.Failed
        ?: error("expected Failed")
      assertTrue(durable.consent)
      assertTrue(durable.evidence)
      val facts = controller.managementStatus(durable.evidence, durable.consent)
      assertEquals(failed.generation, facts.generation)
      assertEquals("logout-state", facts.failure)
      assertTrue(facts.canSignOut)

      val recovered = controller.logout("/lane/account", 5_000L) as? LogoutOutcome.Removed
        ?: error("expected Removed on recovery")
      assertEquals("remote-revocation-unconfirmed", recovered.failure)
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
