package sill.protocol

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicBoolean

/**
 * The logout contract: terminal evidence is tied to the exact request's
 * generation, a failed local removal keeps the account and its consent, and a
 * wait that ends early is never reported as a completed sign-out.
 */
class EmbeddedControllerLogoutTest {
  private fun controller(
    reply: (String) -> String,
    consent: AtomicBoolean,
    saved: MutableList<Boolean>,
  ): EmbeddedController {
    val links = object : NodeLinks {
      override fun start() = true
      override fun stop() {}
    }
    return EmbeddedController(
      prepare = {},
      transport = reply,
      links = links,
      accountEnabled = { consent.get() },
      saveAccountEnabled = { enabled ->
        saved.add(enabled)
        consent.set(enabled)
      },
    )
  }

  @Test
  fun completedLogoutRemovesTheAccountAndPinsItsGeneration() {
    val consent = AtomicBoolean(true)
    val saved = CopyOnWriteArrayList<Boolean>()
    val controller = controller(
      reply = { request ->
        if (request.contains("\"op\":\"logout\"")) """{"ok":true,"remoteRevoked":true}"""
        else """{"ok":true,"state":"stopped"}"""
      },
      consent = consent,
      saved = saved,
    )
    try {
      controller.foreground("/lane/account")
      val outcome = controller.logout(5_000L)
      val removed = outcome as? LogoutOutcome.Removed ?: error("expected Removed, got $outcome")
      assertEquals("signed-out", removed.failure)
      assertTrue(removed.remoteRevoked)
      assertEquals(listOf(false), saved)
      assertFalse(consent.get())

      val facts = controller.managementStatus(consent.get())
      assertEquals(removed.generation, facts.generation)
      assertEquals("signed-out", facts.failure)
      assertFalse(facts.canSignOut)
      assertFalse(facts.accountSaved)

      val payload = removed.toPayload()
      assertEquals(true, payload["ok"])
      assertEquals(true, payload["completed"])
      assertEquals(removed.generation, payload["generation"])
      assertFalse(payload.containsKey("pending"))
    } finally {
      controller.shutdown()
    }
  }

  @Test
  fun failedRemovalKeepsTheAccountAndItsConsent() {
    val consent = AtomicBoolean(true)
    val saved = CopyOnWriteArrayList<Boolean>()
    val controller = controller(
      reply = { """{"ok":false,"error":"engine-error"}""" },
      consent = consent,
      saved = saved,
    )
    try {
      controller.foreground("/lane/account")
      val outcome = controller.logout(5_000L)
      val failed = outcome as? LogoutOutcome.Failed ?: error("expected Failed, got $outcome")
      assertTrue(consent.get())
      assertEquals(emptyList<Boolean>(), saved)

      val facts = controller.managementStatus(consent.get())
      assertEquals(failed.generation, facts.generation)
      assertEquals("logout-state", facts.failure)
      assertTrue(facts.canSignOut)
      assertTrue(facts.accountSaved)
      assertEquals("error", controller.snapshot.state)

      val payload = failed.toPayload()
      assertEquals(false, payload["ok"])
      assertEquals("logout-state", payload["error"])
      assertEquals(true, payload["completed"])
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
