package sill.android

import org.junit.Assert.assertEquals
import org.junit.Test

class DiscoveryRetryTest {
    @Test fun resumeGraceKeepsTheAddressResolvedAfterForegrounding() {
        val stale = "192.0.2.1"
        val fresh = "192.0.2.2"
        val restart = DiscoveryRetry.refreshAfterDrop(wasLive = true, foreground = true, stopped = false, inResumeGrace = true)
        val found = listOf(fresh).filterNot { restart }
        assertEquals(fresh, found.firstOrNull() ?: stale)
        assertEquals(true, DiscoveryRetry.refreshAfterDrop(wasLive = true, foreground = true, stopped = false, inResumeGrace = false))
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
