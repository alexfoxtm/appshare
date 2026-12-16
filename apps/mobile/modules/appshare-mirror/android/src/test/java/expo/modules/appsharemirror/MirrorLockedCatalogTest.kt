package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class MirrorLockedCatalogTest {
  private fun list(locked: Boolean? = null, offConsole: Boolean? = null) = MirrorWindowList(
    macName = "Fixture",
    windows = emptyList(),
    viewerModes = null,
    locked = locked,
    offConsole = offConsole,
    scopedWindow = null,
  )

  @Test
  fun pairedHomeRouteKeepsTheCatsOwnLockReason() {
    assertEquals(
      "macLocked",
      list(locked = true).lockedHomeReason(home = true, routeOwner = "route-1"),
    )
    assertEquals(
      "macSessionUnavailable",
      list(locked = true, offConsole = true).lockedHomeReason(home = true, routeOwner = "route-1"),
    )
  }

  @Test
  fun noLockDetailWithoutAPairedHomeRoute() {
    assertNull(list(locked = true).lockedHomeReason(home = false, routeOwner = "route-1"))
    assertNull(list(locked = true).lockedHomeReason(home = true, routeOwner = null))
  }

  @Test
  fun genericCatalogIsNeverALock() {
    assertNull(list().lockedHomeReason(home = true, routeOwner = "route-1"))
    assertNull(list(locked = false, offConsole = false).lockedHomeReason(home = true, routeOwner = "route-1"))
  }
}
