package expo.modules.appsharenetwork

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class NetworkCallPolicyTest {
  @Test
  fun onlyEngineManagementIsAllowed() {
    listOf("start", "status", "login", "stop", "logout").forEach { op ->
      assertNull(op, NetworkCallPolicy.refusal(op))
    }
  }

  @Test
  fun dialAndCloseAreNotInTheAllowlist() {
    listOf("dial", "close", "serve", "claimIngress", "unserve", "", "START").forEach { op ->
      assertEquals(op, NetworkCallPolicy.NOT_ALLOWED, NetworkCallPolicy.refusal(op))
    }
    assertEquals(NetworkCallPolicy.NOT_ALLOWED, NetworkCallPolicy.refusal(null))
  }
}
