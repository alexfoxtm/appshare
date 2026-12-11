package expo.modules.appsharenetwork

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NetworkPairInviteTest {
  private val pin = "ab".repeat(32)
  private val secret = "cd".repeat(32)

  @Test
  fun parsesTheCanonicalInvitation() {
    val invite = requireNotNull(NetworkPairInvite.parse("appshare://network-pair?v=1&node=n123&pin=$pin&secret=$secret", now = 1_000))
    assertEquals("n123", invite.nodeID)
    assertEquals(32, invite.fingerprint.size)
    assertNotNull(invite.secretSnapshot())
    assertFalse(invite.isExpired(1_000 + NetworkPairInvite.OFFER_MS - 1))
    assertTrue(invite.isExpired(1_000 + NetworkPairInvite.OFFER_MS))
    invite.close()
    assertNull(invite.secretSnapshot())
  }

  @Test
  fun rejectsAmbiguousOrNonCanonicalInvitations() {
    val valid = "appshare://network-pair?v=1&node=n123&pin=$pin&secret=$secret"
    val rejected = listOf(
      valid + "&node=n456",
      valid + "&a=127.0.0.1",
      valid + "#fragment",
      valid + "&",
      valid.replace("node=n123", "node=%6e123"),
      valid.replace("node=n123", "node=n.123"),
      valid.replace("node=n123", "node=n+123"),
      valid.replace("node=n123", "node=${"1".repeat(129)}"),
      valid.replace("secret=$secret", "secret=${secret.take(32)}"),
      valid.replace("pin=$pin", "pin=${pin.uppercase()}"),
      valid.replace("&pin=$pin", ""),
      valid.replace("v=1", "v=2"),
      valid.replace("network-pair?", "network-pair/?"),
      " $valid",
      "sill://pair?v=1&node=n123&pin=$pin&secret=$secret",
    )
    rejected.forEach { text -> assertNull(text, NetworkPairInvite.parse(text)) }
  }

  @Test
  fun theSecretIsZeroedOnCloseEvenAfterUse() {
    val invite = requireNotNull(NetworkPairInvite.parse("appshare://network-pair?v=1&node=n1&pin=$pin&secret=$secret"))
    val held = invite.secretForPairing()
    assertTrue(held.any { it != 0.toByte() })
    invite.close()
    assertTrue(held.all { it == 0.toByte() })
  }
}
