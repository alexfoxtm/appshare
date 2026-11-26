package sill.android

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.ArrayDeque
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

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
    private val executor: ExecutorService = Executors.newSingleThreadExecutor()
    private val discovery = Discovery(nsd, posts, { now }, { published.add(it.toList()) }, executor)

    @After fun stopTheExecutor() {
        discovery.stop()
        executor.shutdownNow()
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

    private class FakeNsd : DiscoveryTransport {
        val browsed = mutableListOf<Int>()
        val retired = mutableListOf<Int>()

        override fun browse(generation: Int) {
            browsed.add(generation)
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
