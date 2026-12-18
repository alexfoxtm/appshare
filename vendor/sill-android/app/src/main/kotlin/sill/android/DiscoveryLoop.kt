package sill.android

/**
 * NSD browse state for [Discovery], with no Android types, so a fake transport can drive it.
 * Callbacks are delivered on the main thread by the adapter that owns the real [android.os.Handler].
 */
internal class DiscoveryLoop(
    private val posts: DiscoveryPosts,
    private val now: () -> Long,
    private val transport: DiscoveryTransport,
    private val onChange: (List<FoundMac>) -> Unit,
) {
    private val found = LinkedHashMap<String, FoundMac>()
    private val announced = HashSet<String>()
    private val stale = HashSet<String>()
    private val resolveFailures = HashMap<String, Int>()
    private val resolveRetries = HashMap<String, Runnable>()
    private var wanted = false
    private var sessionActive = false
    private var nextGeneration = 0
    private var generation = 0
    private var startedAt = 0L
    private var failures = 0
    private var closed = false

    var failed: String? = null
        private set

    val isClosed: Boolean get() = closed
    val currentGeneration: Int get() = generation

    private val retryBrowser = Runnable {
        if (!closed && wanted && !sessionActive && generation == 0) browse()
    }
    private val expireStale = Runnable {
        if (stale.isEmpty()) return@Runnable
        found.keys.removeAll(stale)
        stale.clear()
        publish()
    }

    fun start(userRequested: Boolean = false) {
        if (closed || wanted) return
        wanted = true
        failures = 0
        if (userRequested || !sessionActive) browse()
    }

    fun setSessionActive(active: Boolean) {
        if (closed || sessionActive == active) return
        sessionActive = active
        if (active) {
            posts.removeCallbacks(retryBrowser)
        } else {
            // A session outlasts the backoff that built up before it, including one that
            // kept failing while retries were suspended. The next search starts at the first delay.
            failures = 0
            scheduleRetry()
        }
    }

    fun stop() {
        wanted = false
        posts.removeCallbacks(retryBrowser)
        posts.removeCallbacks(expireStale)
        retire()
        found.clear()
        stale.clear()
        failed = null
    }

    /** Stop browsing, then refuse every later NSD callback. */
    fun close() {
        if (closed) return
        stop()
        closed = true
    }

    fun restart() {
        if (closed) return
        stop()
        start(userRequested = true)
        publish()
    }

    fun onBrowserFailed(gen: Int, message: String) {
        if (closed || !wanted || generation != gen || gen == 0) return
        failures = DiscoveryRetry.nextFailure(failures, now() - startedAt)
        failed = message
        retire()
        // Give the replacement browser time to resolve the old rows. Repeated failures cannot
        // keep unconfirmed rows around by extending the same settle window.
        if (found.isNotEmpty()) {
            stale.addAll(found.keys)
            if (!posts.hasCallbacks(expireStale)) posts.postDelayed(expireStale, REBUILD_SETTLE_MS)
        }
        scheduleRetry()
        publish()
    }

    fun onDiscoveryStarted(gen: Int) {
        if (closed || generation != gen || failed == null) return
        failed = null
        publish()
    }

    /** @return true when this browse should resolve [rawName]. */
    fun onServiceFound(gen: Int, rawName: String): Boolean {
        if (closed || generation != gen || gen == 0) return false
        return announced.add(rawName)
    }

    /** @return true when the adapter should drop its resolve of [rawName]. */
    fun onServiceLost(gen: Int, rawName: String): Boolean {
        if (closed || generation != gen || gen == 0) return false
        announced.remove(rawName)
        clearResolveRetry(rawName)
        found.remove(rawName)
        noteFresh(rawName)
        publish()
        return true
    }

    fun onResolved(gen: Int, rawName: String, mac: FoundMac) {
        if (!isCurrent(gen, rawName)) return
        clearResolveRetry(rawName)
        noteFresh(rawName)
        found[rawName] = mac
        publish()
    }

    /** API 34 service-info updates. The adapter has already checked that the registration is live. */
    fun onServiceUpdated(rawName: String, mac: FoundMac) {
        if (closed || !wanted) return
        clearResolveRetry(rawName)
        noteFresh(rawName)
        found[rawName] = mac
        publish()
    }

    fun onRegisteredServiceLost(rawName: String) {
        // stop() already cleared the rows and unregistered the callback. A late delivery must not publish.
        if (closed || !wanted) return
        clearResolveRetry(rawName)
        found.remove(rawName)
        noteFresh(rawName)
        publish()
    }

    /**
     * A resolve of an announced Mac failed. Keep the name announced and retry it with a growing
     * wait. The retry does nothing once the Mac is lost or the search stops, restarts or closes.
     */
    fun onResolveRegistrationFailed(gen: Int, rawName: String) {
        if (!isCurrent(gen, rawName)) return
        val failures = (resolveFailures[rawName] ?: 0) + 1
        resolveFailures[rawName] = failures
        resolveRetries.remove(rawName)?.let { posts.removeCallbacks(it) }
        lateinit var retry: Runnable
        retry = Runnable {
            if (resolveRetries[rawName] !== retry) return@Runnable
            resolveRetries.remove(rawName)
            if (isCurrent(gen, rawName)) transport.resolve(gen, rawName)
        }
        resolveRetries[rawName] = retry
        posts.postDelayed(retry, DiscoveryRetry.resolveDelay(failures))
    }

    fun hasBrowser(): Boolean = !closed && generation != 0

    fun isCurrent(gen: Int, rawName: String): Boolean =
        !closed && generation == gen && gen != 0 && announced.contains(rawName)

    private fun scheduleRetry() {
        if (closed || !wanted || sessionActive || generation != 0) return
        posts.postDelayed(retryBrowser, DiscoveryRetry.delay(failures))
    }

    private fun browse() {
        val gen = ++nextGeneration
        generation = gen
        startedAt = now()
        try {
            transport.browse(gen)
        } catch (_: RuntimeException) {
            onBrowserFailed(gen, "Couldn't look for Macs.")
        }
    }

    private fun retire() {
        val gen = generation
        generation = 0
        announced.clear()
        clearResolveRetries()
        if (gen != 0) transport.retire(gen)
    }

    private fun clearResolveRetry(rawName: String) {
        resolveFailures.remove(rawName)
        resolveRetries.remove(rawName)?.let { posts.removeCallbacks(it) }
    }

    private fun clearResolveRetries() {
        resolveRetries.values.forEach { posts.removeCallbacks(it) }
        resolveRetries.clear()
        resolveFailures.clear()
    }

    private fun noteFresh(name: String) {
        stale.remove(name)
        if (stale.isEmpty()) posts.removeCallbacks(expireStale)
    }

    private fun publish() = onChange(found.values.sortedBy { it.serviceName.lowercase() })

    companion object {
        const val REBUILD_SETTLE_MS = 3_000L
    }
}

internal interface DiscoveryPosts {
    fun post(runnable: Runnable)
    fun postDelayed(runnable: Runnable, delayMillis: Long)
    fun removeCallbacks(runnable: Runnable)
    fun hasCallbacks(runnable: Runnable): Boolean
}

internal interface DiscoveryTransport {
    fun browse(generation: Int)
    fun resolve(generation: Int, rawName: String)
    fun retire(generation: Int)
}
