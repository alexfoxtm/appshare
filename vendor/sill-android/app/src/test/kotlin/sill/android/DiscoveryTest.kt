package sill.android

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.ArrayDeque
import java.util.concurrent.Executor

/**
 * Drives [Discovery] through a fake NSD transport. Android's NsdManager is final and its unit-test
 * stubs throw, so the browse lifecycle lives in [DiscoveryLoop] and the test delivers callbacks.
 */
class DiscoveryTest {
    private val mac = FoundMac("Mac", "192.0.2.10", 47000, Door.PAIRING_REQUIRED, "tag")
    private val other = FoundMac("Other", "192.0.2.11", 47001, Door.OPEN, "other")
    private val ghost = FoundMac("Ghost", "192.0.2.12", 47002, Door.PLAIN, null)

    private val posts = ManualPosts()
    private val nsd = FakeNsd()
    private var now = 0L
    private val published = mutableListOf<List<FoundMac>>()
    private val executor: Executor = Executor { it.run() }
    private val discovery = Discovery(nsd, posts, { now }, { published.add(it.toList()) }, executor)

    @After fun closeDiscovery() {
        discovery.close()
    }

    @Test fun longSessionResumesAtTheInitialRetryDelay() {
        discovery.start()
        var generation = nsd.browsed.last()
        repeat(5) {
            now += 10
            discovery.nsdFailed(generation, "Couldn't look for Macs.")
            posts.runAll()
            generation = nsd.browsed.last()
        }
        now += 10
        discovery.nsdFailed(generation, "Couldn't look for Macs.")
        assertEquals(listOf(30_000L), posts.delays())
        assertEquals(DiscoveryRetry.delay(6), posts.delays().single())

        discovery.setSessionActive(true)
        now += 3_600_000
        assertTrue(posts.delays().isEmpty())
        val browsed = nsd.browsed.size
        discovery.setSessionActive(false)
        assertEquals(browsed, nsd.browsed.size)
        assertEquals(listOf(DiscoveryRetry.delay(1)), posts.delays())
        assertEquals(1_000L, posts.delays().single())
        posts.runAll()
        assertEquals(browsed + 1, nsd.browsed.size)
    }

    @Test fun pauseStopsTheRetryAndStillExpiresUnconfirmedRows() {
        discovery.start()
        val generation = nsd.browsed.single()
        discovery.nsdFound(generation, "Mac")
        discovery.nsdResolved(generation, "Mac", mac)
        assertEquals(listOf(mac), published.last())

        now += 10
        discovery.nsdFailed(generation, "Nearby Mac search stopped.")
        assertEquals(listOf(mac), published.last())
        assertTrue(posts.delays().contains(DiscoveryLoop.REBUILD_SETTLE_MS))

        discovery.setSessionActive(true)
        assertEquals(listOf(DiscoveryLoop.REBUILD_SETTLE_MS), posts.delays())
        assertEquals(1, nsd.browsed.size)
        posts.runAll()
        assertTrue(published.last().isEmpty())
        assertEquals(1, nsd.browsed.size)
        assertEquals(1, nsd.retired.size)
    }

    @Test fun pauseLeavesALiveBrowseAndItsResolvedMacInPlace() {
        discovery.start()
        val generation = nsd.browsed.single()
        discovery.nsdFound(generation, "Mac")
        discovery.nsdResolved(generation, "Mac", mac)
        val emissions = published.size

        discovery.setSessionActive(true)
        assertEquals(emissions, published.size)
        assertEquals(listOf(mac), published.last())
        assertTrue(nsd.retired.isEmpty())
        assertEquals(1, nsd.browsed.size)

        discovery.setSessionActive(false)
        assertEquals(1, nsd.browsed.size)
        assertTrue(posts.delays().isEmpty())
    }

    @Test fun resumeAfterTheBrowserIsGoneStartsOneBrowse() {
        discovery.start()
        val generation = nsd.browsed.single()
        now += 10
        discovery.nsdFailed(generation, "Couldn't look for Macs.")
        discovery.setSessionActive(true)
        assertEquals(1, nsd.browsed.size)

        discovery.setSessionActive(false)
        assertEquals(1, nsd.browsed.size)
        posts.runAll()
        assertEquals(2, nsd.browsed.size)
        posts.runAll()
        assertEquals(2, nsd.browsed.size)
    }

    @Test fun retiredBrowserCallbacksAreIgnored() {
        discovery.start()
        val first = nsd.browsed.single()
        now += 10
        discovery.nsdFailed(first, "Couldn't look for Macs.")
        posts.runAll()
        val second = nsd.browsed.last()
        assertTrue(second != first)

        discovery.nsdFound(second, "Mac")
        discovery.nsdResolved(second, "Mac", mac)
        val live = published.size

        assertFalse(discovery.nsdFound(first, "Ghost"))
        discovery.nsdResolved(first, "Ghost", ghost)
        discovery.nsdLost(first, "Mac")
        discovery.nsdFailed(first, "Couldn't look for Macs.")
        assertEquals(live, published.size)
        assertEquals(listOf(mac), published.last())

        discovery.nsdFound(second, "Other")
        discovery.nsdResolved(second, "Other", other)
        assertEquals(listOf(mac, other), published.last())
    }

    @Test fun stopDropsFoundAndIgnoresTheRetiredBrowser() {
        discovery.start()
        val generation = nsd.browsed.single()
        discovery.nsdFound(generation, "Mac")
        discovery.nsdResolved(generation, "Mac", mac)
        val emissions = published.size

        discovery.stop()
        assertEquals(listOf(generation), nsd.retired)
        assertEquals(emissions, published.size)
        discovery.nsdFound(generation, "Mac")
        discovery.nsdResolved(generation, "Mac", mac)
        discovery.nsdInfoLost("Mac")
        assertEquals(emissions, published.size)

        discovery.restart()
        assertTrue(published.last().isEmpty())
        assertEquals(2, nsd.browsed.size)
    }

    @Test fun resolvingTheLastStaleRowDropsTheExpireCallback() {
        assertEquals(3_000L, DiscoveryLoop.REBUILD_SETTLE_MS)
        discovery.start()
        val first = nsd.browsed.single()
        discovery.nsdFound(first, "Mac")
        discovery.nsdResolved(first, "Mac", mac)
        discovery.nsdFound(first, "Other")
        discovery.nsdResolved(first, "Other", other)
        now += 10
        discovery.nsdFailed(first, "Couldn't look for Macs.")
        val queued = posts.delayedRunnables().filter { posts.delayOf(it) == DiscoveryLoop.REBUILD_SETTLE_MS }
        assertEquals(1, queued.size)

        posts.runDelaysOtherThan(DiscoveryLoop.REBUILD_SETTLE_MS)
        val second = nsd.browsed.last()
        discovery.nsdFound(second, "Mac")
        discovery.nsdResolved(second, "Mac", mac)
        assertEquals(queued, posts.delayedRunnables().filter { posts.delayOf(it) == DiscoveryLoop.REBUILD_SETTLE_MS })

        discovery.nsdFound(second, "Other")
        discovery.nsdResolved(second, "Other", other)
        assertTrue(posts.delayedRunnables().none { it === queued.single() })
        assertFalse(posts.delays().contains(DiscoveryLoop.REBUILD_SETTLE_MS))

        now += 10
        discovery.nsdFailed(second, "Couldn't look for Macs.")
        val fresh = posts.delayedRunnables().filter { posts.delayOf(it) == DiscoveryLoop.REBUILD_SETTLE_MS }
        assertEquals(1, fresh.size)
        posts.runAll()
        assertTrue(published.last().isEmpty())
    }

    @Test fun closeIgnoresLaterNsdCallbacks() {
        discovery.start()
        val generation = nsd.browsed.single()
        discovery.nsdFound(generation, "Mac")
        discovery.nsdResolved(generation, "Mac", mac)
        val emissions = published.size

        discovery.close()
        assertEquals(listOf(generation), nsd.retired)
        assertFalse(discovery.nsdFound(generation, "Ghost"))
        discovery.nsdResolved(generation, "Ghost", ghost)
        discovery.nsdLost(generation, "Mac")
        discovery.nsdFailed(generation, "Couldn't look for Macs.")
        discovery.nsdInfoLost("Mac")
        discovery.start()
        discovery.setSessionActive(false)
        posts.runAll()
        assertEquals(emissions, published.size)
        assertEquals(1, nsd.browsed.size)
    }

    @Test fun closeAcceptsALateExecutorCallbackWithoutChangingState() {
        discovery.start()
        val generation = nsd.browsed.single()
        discovery.nsdFound(generation, "Mac")
        discovery.nsdResolved(generation, "Mac", mac)
        val emissions = published.size

        discovery.close()
        discovery.close()
        // NsdManager delivers the unregister acknowledgement by calling executor.execute.
        executor.execute {
            posts.post { discovery.nsdInfoLost("Mac") }
        }
        posts.runAll()
        assertEquals(emissions, published.size)
        assertEquals(1, nsd.browsed.size)
    }

    @Test fun failedResolveRetriesTheStillAnnouncedMac() {
        discovery.start()
        val generation = nsd.browsed.single()
        assertTrue(discovery.nsdFound(generation, "Mac"))

        discovery.nsdResolveFailed(generation, "Mac")
        assertEquals(listOf(DiscoveryRetry.resolveDelay(1)), posts.delays())
        assertTrue(nsd.resolved.isEmpty())

        posts.runAll()
        assertEquals(listOf(generation to "Mac"), nsd.resolved)

        discovery.nsdResolved(generation, "Mac", mac)
        assertEquals(listOf(mac), published.last())
        assertTrue(posts.delays().isEmpty())
    }

    @Test fun failedResolveBacksOffAndStopsWhenTheMacIsLost() {
        discovery.start()
        val generation = nsd.browsed.single()
        discovery.nsdFound(generation, "Mac")

        discovery.nsdResolveFailed(generation, "Mac")
        posts.runAll()
        discovery.nsdResolveFailed(generation, "Mac")
        assertEquals(listOf(DiscoveryRetry.resolveDelay(2)), posts.delays())
        assertEquals(1, nsd.resolved.size)

        discovery.nsdLost(generation, "Mac")
        posts.runAll()
        assertEquals(1, nsd.resolved.size)
        assertTrue(posts.delays().isEmpty())
    }

    @Test fun failedResolveStopsWhenTheSearchStopsOrRestarts() {
        discovery.start()
        val generation = nsd.browsed.single()
        discovery.nsdFound(generation, "Mac")
        discovery.nsdResolveFailed(generation, "Mac")

        discovery.restart()
        posts.runAll()
        assertTrue(nsd.resolved.isEmpty())

        val second = nsd.browsed.last()
        discovery.nsdFound(second, "Other")
        discovery.nsdResolveFailed(second, "Other")
        discovery.close()
        posts.runAll()
        assertTrue(nsd.resolved.isEmpty())
    }

    private class FakeNsd : DiscoveryTransport {
        val browsed = mutableListOf<Int>()
        val retired = mutableListOf<Int>()
        val resolved = mutableListOf<Pair<Int, String>>()

        override fun browse(generation: Int) {
            browsed.add(generation)
        }

        override fun resolve(generation: Int, rawName: String) {
            resolved.add(generation to rawName)
        }

        override fun retire(generation: Int) {
            retired.add(generation)
        }
    }

    private class Delayed(val runnable: Runnable, val delay: Long)

    private class ManualPosts : DiscoveryPosts {
        private val queued = ArrayDeque<Runnable>()
        private val delayed = mutableListOf<Delayed>()

        override fun post(runnable: Runnable) {
            queued.addLast(runnable)
        }

        override fun postDelayed(runnable: Runnable, delayMillis: Long) {
            delayed.add(Delayed(runnable, delayMillis))
        }

        override fun removeCallbacks(runnable: Runnable) {
            queued.removeAll { it === runnable }
            delayed.removeAll { it.runnable === runnable }
        }

        override fun hasCallbacks(runnable: Runnable): Boolean =
            queued.any { it === runnable } || delayed.any { it.runnable === runnable }

        fun delays(): List<Long> = delayed.map { it.delay }

        fun delayOf(runnable: Runnable): Long? = delayed.firstOrNull { it.runnable === runnable }?.delay

        fun delayedRunnables(): List<Runnable> = delayed.map { it.runnable }

        fun runAll() {
            val due = delayed.toList()
            delayed.clear()
            due.forEach { it.runnable.run() }
            flush()
        }

        fun runDelaysOtherThan(delay: Long) {
            val due = delayed.filter { it.delay != delay }
            delayed.removeAll { it.delay != delay }
            due.forEach { it.runnable.run() }
            flush()
        }

        private fun flush() {
            while (queued.isNotEmpty()) queued.removeFirst().run()
        }
    }
}
