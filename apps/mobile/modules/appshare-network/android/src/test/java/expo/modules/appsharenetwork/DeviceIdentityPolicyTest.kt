package expo.modules.appsharenetwork

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DeviceIdentityPolicyTest {
  @Test
  fun theNativeAliasIsReusedOnlyForTheNativeIdentity() {
    assertEquals(DeviceIdentityPolicy.NATIVE_ALIAS, DeviceIdentityPolicy.aliasFor("dev.appshare.android"))
    assertTrue(DeviceIdentityPolicy.reusesNativeIdentity("dev.appshare.android"))

    listOf("dev.appshare.android.dev", "com.example.appshare", "dev.appshare.ipad").forEach { name ->
      assertEquals(name, DeviceIdentityPolicy.FORK_ALIAS, DeviceIdentityPolicy.aliasFor(name))
      assertFalse(name, DeviceIdentityPolicy.reusesNativeIdentity(name))
    }
  }

  @Test
  fun savedMacsLiveInThisAppsOwnPreferences() {
    assertEquals("appshare-network", DeviceIdentityPolicy.PREFS)
    assertTrue(DeviceIdentityPolicy.PREFS != "sill")
  }
}
