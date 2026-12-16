package expo.modules.appsharenetwork

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class NetworkCallPolicyTest {
  @Test
  fun onlyEngineManagementIsAllowed() {
    listOf("start", "status", "login", "stop", "logout").forEach { op ->
      assertNull(op, NetworkCallPolicy.refusal(op, setOf("op")))
    }
    assertNull(NetworkCallPolicy.refusal("start", setOf("op", "dir", "role", "displayName")))
    assertNull(NetworkCallPolicy.refusal("logout", setOf("op", "dir", "role")))
  }

  @Test
  fun dialAndCloseAreNotInTheAllowlist() {
    listOf("dial", "close", "serve", "claimIngress", "unserve", "", "START").forEach { op ->
      assertEquals(op, NetworkCallPolicy.NOT_ALLOWED, NetworkCallPolicy.refusal(op, setOf("op")))
    }
    assertEquals(NetworkCallPolicy.NOT_ALLOWED, NetworkCallPolicy.refusal(null, emptySet()))
  }

  @Test
  fun unexpectedFieldsAreRejected() {
    assertEquals(
      NetworkCallPolicy.INVALID_REQUEST,
      NetworkCallPolicy.refusal("status", setOf("op", "peer")),
    )
    assertEquals(
      NetworkCallPolicy.INVALID_REQUEST,
      NetworkCallPolicy.refusal("stop", setOf("op", "handle")),
    )
    // A dial-shaped request always answers not-allowed, whatever else it carries.
    assertEquals(
      NetworkCallPolicy.NOT_ALLOWED,
      NetworkCallPolicy.refusal("dial", setOf("op", "peer")),
    )
  }
}
