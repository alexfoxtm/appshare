package sill.android

import org.junit.Assert.assertEquals
import org.junit.Test

class DiscoveryRetryTest {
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
