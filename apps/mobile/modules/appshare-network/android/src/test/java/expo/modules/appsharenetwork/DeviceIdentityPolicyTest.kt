package expo.modules.appsharenetwork

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DeviceIdentityPolicyTest {
  @Test
  fun theNativeAliasIsReusedOnlyForTheNativeIdentities() {
    assertEquals(DeviceIdentityPolicy.NATIVE_ALIAS, DeviceIdentityPolicy.aliasFor("dev.appshare.android", null))
    assertTrue(DeviceIdentityPolicy.usesNativeAlias("dev.appshare.android", null))

    // The genuine same-app 318 debug upgrade, inside its own keystore namespace.
    assertEquals(
      DeviceIdentityPolicy.NATIVE_ALIAS,
      DeviceIdentityPolicy.aliasFor("dev.appshare.android.debug", DeviceIdentityPolicy.SIGNER_318),
    )
  }

  @Test
  fun theEnvironmentIdRuleMatchesA1() {
    assertEquals("appshare-node-1", EnvironmentIdentity.environmentId("node-1"))
  }

  @Test
  fun unrelatedPreviewAndDevelopmentPackagesStayIsolated() {
    listOf(
      "dev.appshare.android.debug" to "another-signer",
      "dev.appshare.android.debug" to null,
      "dev.appshare.android.preview" to DeviceIdentityPolicy.SIGNER_318,
      "dev.appshare.android.dev" to DeviceIdentityPolicy.SIGNER_318,
      "com.example.appshare" to null,
    ).forEach { (name, signer) ->
      assertEquals(name, DeviceIdentityPolicy.FORK_ALIAS, DeviceIdentityPolicy.aliasFor(name, signer))
      assertFalse(name, DeviceIdentityPolicy.usesNativeAlias(name, signer))
    }
  }
}
