package sill.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.AccountSnapshot
import sill.protocol.AppShareRoute
import sill.protocol.NetPeer
import sill.protocol.Target

class DiscoveryRetryTest {
    private val found = FoundMac("Mac", "192.0.2.2", 7455, Door.PAIRING_REQUIRED, null)
    private val fresh = Target(found.host, found.port, byteArrayOf(1))

    @Test fun resumeGraceKeepsTheAddressResolvedAfterForegrounding() {
        val plan = DiscoveryRetry.lanResume(fresh, attempt = 0)
        assertEquals(fresh, plan.target)
        assertFalse(plan.refreshDiscovery)
    }

    @Test fun missingResumeRouteKeepsRetryArmedEvenIfTheSavedDialFails() {
        val plan = DiscoveryRetry.lanResume(fresh = null, attempt = 0)
        assertTrue(plan.refreshDiscovery)
        assertNull(plan.target)
        assertEquals(1, plan.attempt)
        assertEquals(3, DiscoveryRetry.lanResume(fresh = null, attempt = 3).attempt)
    }

    @Test fun resumeGracePreservesTheListedLanTlsBudget() {
        val plan = DiscoveryRetry.lanResume(fresh, attempt = 0)
        val listed = DiscoveryRetry.isListed(requireNotNull(plan.target), found.takeUnless { plan.refreshDiscovery })
        val net = AccountSnapshot("running", null, null, null, listOf(NetPeer("paired", "Mac", true)), null, false)
        assertEquals(4_000, AppShareRoute.directDialTimeout("paired", net, nearby = listed))
    }

    @Test fun consecutiveFailuresBackOffWithACap() {
        var failures = 0
        val waits = List(8) {
            failures = DiscoveryRetry.nextFailure(failures, ranForMillis = 0)
            DiscoveryRetry.delay(failures)
        }
        assertEquals(listOf(1_000L, 2_000L, 4_000L, 8_000L, 16_000L, 30_000L, 30_000L, 30_000L), waits)
    }

    @Test fun stableBrowserResetsTheWait() {
        assertEquals(6, DiscoveryRetry.nextFailure(6, ranForMillis = 29_999))
        val failures = DiscoveryRetry.nextFailure(6, ranForMillis = 30_000)
        assertEquals(1_000L, DiscoveryRetry.delay(failures))
    }
}
