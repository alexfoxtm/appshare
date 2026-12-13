package sill.android

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import java.net.Inet4Address
import java.net.Inet6Address
import java.net.InetAddress
import java.util.concurrent.Executor

/** How a Mac's home door speaks, from its TXT record's `p` (Pairing.swift's HomeDoorTXT). */
enum class Door { PLAIN, PAIRING_REQUIRED, OPEN }

/** A Mac the network lists: its Bonjour service, resolved. */
data class FoundMac(
    val serviceName: String,
    val host: String,
    val port: Int,
    val door: Door,
    /** The recognition tag, `r`. */
    val tag: String?,
)

/**
 * Browses `_appshare._tcp` with NsdManager and resolves each service. Callbacks arrive on the main
 * thread. Services come and go as Macs register; a resolve follows the TXT record, whose tag
 * changes at each registration.
 */
class Discovery private constructor(
    private val posts: DiscoveryPosts,
    now: () -> Long,
    onChange: (List<FoundMac>) -> Unit,
    private val executor: Executor,
    nsd: NsdManager?,
    transport: DiscoveryTransport?,
) {
    private val bridge: DiscoveryTransport = transport ?: NsdBridge(requireNotNull(nsd))
    private val loop = DiscoveryLoop(posts, now, bridge, onChange)

    constructor(context: Context, onChange: (List<FoundMac>) -> Unit) : this(
        HandlerPosts(Handler(Looper.getMainLooper())),
        { SystemClock.elapsedRealtime() },
        onChange,
        // Service-info callbacks only post to the main thread, so they run inline.
        // A pool rejects NsdManager's unregister acknowledgement after it is shut down.
        Executor { it.run() },
        context.getSystemService(Context.NSD_SERVICE) as NsdManager,
        null,
    )

    internal constructor(
        transport: DiscoveryTransport,
        posts: DiscoveryPosts,
        now: () -> Long,
        onChange: (List<FoundMac>) -> Unit,
        executor: Executor,
    ) : this(posts, now, onChange, executor, null, transport)

    val failed: String? get() = loop.failed

    internal val nearbySearch get() = loop.nearbySearch

    internal fun searchNearby() = loop.searchNearby()

    internal fun stopNearbySearch() = loop.stopNearbySearch()

    fun start(userRequested: Boolean = false) = loop.start(userRequested)

    fun setSessionActive(active: Boolean) = loop.setSessionActive(active)

    fun stop() = loop.stop()

    /** A fresh search retires callbacks from the old browser and resolves every service afresh. */
    fun restart() = loop.restart()

    /** Stop discovery. A later NSD callback, including one run on the service-info executor, does nothing. */
    fun close() {
        loop.close()
    }

    internal fun nsdFailed(generation: Int, message: String) = loop.onBrowserFailed(generation, message)

    internal fun nsdFound(generation: Int, rawName: String) = loop.onServiceFound(generation, rawName)

    internal fun nsdLost(generation: Int, rawName: String) = loop.onServiceLost(generation, rawName)

    internal fun nsdResolved(generation: Int, rawName: String, mac: FoundMac) = loop.onResolved(generation, rawName, mac)

    internal fun nsdInfoLost(rawName: String) = loop.onRegisteredServiceLost(rawName)

    private inner class NsdBridge(private val nsd: NsdManager) : DiscoveryTransport {
        private val browsers = HashMap<Int, NsdManager.DiscoveryListener>()
        private val announced = HashMap<String, NsdServiceInfo>()
        private val pending = ArrayDeque<NsdServiceInfo>()
        private val retriedResolves = HashSet<String>()
        private val infoCallbacks = HashMap<String, NsdManager.ServiceInfoCallback>()
        private var resolving = false

        override fun browse(generation: Int) {
            val browser = object : NsdManager.DiscoveryListener {
                override fun onStartDiscoveryFailed(serviceType: String?, errorCode: Int) {
                    posts.post { loop.onBrowserFailed(generation, "Couldn't look for Macs (error $errorCode).") }
                }

                override fun onDiscoveryStopped(serviceType: String?) {
                    posts.post { loop.onBrowserFailed(generation, "Nearby Mac search stopped.") }
                }

                override fun onStopDiscoveryFailed(serviceType: String?, errorCode: Int) = Unit

                override fun onDiscoveryStarted(serviceType: String?) {
                    posts.post { loop.onDiscoveryStarted(generation) }
                }

                override fun onServiceFound(info: NsdServiceInfo) {
                    posts.post { found(generation, info) }
                }

                override fun onServiceLost(info: NsdServiceInfo) {
                    posts.post { lost(generation, info) }
                }
            }
            browsers[generation] = browser
            nsd.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, browser)
        }

        override fun retire(generation: Int) {
            val browser = browsers.remove(generation)
            announced.clear()
            retriedResolves.clear()
            pending.clear()
            if (browser != null) {
                try { nsd.stopServiceDiscovery(browser) } catch (_: RuntimeException) {}
            }
            for (name in infoCallbacks.keys.toList()) unregisterInfo(name)
        }

        private fun found(generation: Int, info: NsdServiceInfo) {
            val name = info.serviceName ?: return
            if (!loop.onServiceFound(generation, name)) return
            announced[name] = info
            resolve(generation, info)
        }

        private fun lost(generation: Int, info: NsdServiceInfo) {
            val name = info.serviceName ?: return
            if (!loop.onServiceLost(generation, name)) return
            announced.remove(name)
            pending.removeAll { it.serviceName == name }
            retriedResolves.remove(name)
            unregisterInfo(name)
        }

        private fun resolve(generation: Int, info: NsdServiceInfo) {
            val name = info.serviceName ?: return
            if (Build.VERSION.SDK_INT >= 34) {
                val cb = object : NsdManager.ServiceInfoCallback {
                    override fun onServiceInfoCallbackRegistrationFailed(errorCode: Int) {
                        posts.post {
                            if (loop.isClosed || infoCallbacks[name] !== this) return@post
                            infoCallbacks.remove(name)
                            announced.remove(name)
                            loop.onResolveRegistrationFailed(name)
                        }
                    }

                    override fun onServiceUpdated(updated: NsdServiceInfo) {
                        posts.post {
                            if (loop.isClosed || infoCallbacks[name] !== this) return@post
                            macFrom(updated)?.let { (raw, mac) -> loop.onServiceUpdated(raw, mac) }
                        }
                    }

                    override fun onServiceLost() {
                        posts.post {
                            if (loop.isClosed || infoCallbacks[name] !== this) return@post
                            loop.onRegisteredServiceLost(name)
                        }
                    }

                    override fun onServiceInfoCallbackUnregistered() {}
                }
                infoCallbacks[name] = cb
                try {
                    nsd.registerServiceInfoCallback(info, executor, cb)
                } catch (_: RuntimeException) {
                    infoCallbacks.remove(name)
                    announced.remove(name)
                    loop.onResolveRegistrationFailed(name)
                    Log.w(TAG, "Couldn't register nearby Mac service callback")
                }
            } else {
                pending.addLast(info)
                next()
            }
        }

        private fun unregisterInfo(name: String) {
            if (Build.VERSION.SDK_INT >= 34) {
                val cb = infoCallbacks.remove(name) ?: return
                try { nsd.unregisterServiceInfoCallback(cb) } catch (_: RuntimeException) {}
            }
        }

        // Older Android versions give NSD one resolve slot. Retiring the browser leaves that slot
        // occupied until its callback runs, but the result can only reach the browser that asked.
        @Suppress("DEPRECATION")
        private fun next() {
            if (resolving || !loop.hasBrowser()) return
            val generation = loop.currentGeneration
            val info = pending.removeFirstOrNull() ?: return
            val name = info.serviceName ?: return
            resolving = true
            fun current() = loop.isCurrent(generation, name) && announced[name] === info
            try {
                nsd.resolveService(info, object : NsdManager.ResolveListener {
                    override fun onResolveFailed(serviceInfo: NsdServiceInfo?, errorCode: Int) {
                        posts.post {
                            resolving = false
                            if (!loop.isClosed && current()) {
                                if (errorCode == NsdManager.FAILURE_ALREADY_ACTIVE && retriedResolves.add(name)) {
                                    posts.postDelayed({ if (!loop.isClosed && current()) resolve(generation, info) }, 250)
                                } else {
                                    announced.remove(name)
                                    loop.onResolveRegistrationFailed(name)
                                }
                            }
                            if (!loop.isClosed) next()
                        }
                    }

                    override fun onServiceResolved(resolved: NsdServiceInfo) {
                        posts.post {
                            resolving = false
                            if (!loop.isClosed && current()) {
                                macFrom(resolved)?.let { (_, mac) -> loop.onResolved(generation, name, mac) }
                            }
                            if (!loop.isClosed) next()
                        }
                    }
                })
            } catch (_: RuntimeException) {
                resolving = false
                announced.remove(name)
                loop.onResolveRegistrationFailed(name)
                posts.post { if (!loop.isClosed) next() }
            }
        }
    }

    private class HandlerPosts(private val main: Handler) : DiscoveryPosts {
        override fun post(runnable: Runnable) {
            main.post(runnable)
        }

        override fun postDelayed(runnable: Runnable, delayMillis: Long) {
            main.postDelayed(runnable, delayMillis)
        }

        override fun removeCallbacks(runnable: Runnable) {
            main.removeCallbacks(runnable)
        }

        override fun hasCallbacks(runnable: Runnable) = main.hasCallbacks(runnable)
    }

    companion object {
        const val SERVICE_TYPE = "_appshare._tcp"
        private const val TAG = "AppShareDiscovery"

        private fun macFrom(info: NsdServiceInfo): Pair<String, FoundMac>? {
            val raw = info.serviceName ?: return null
            val address = address(info) ?: return null
            if (info.port <= 0) return null
            val txt = info.attributes ?: emptyMap()
            fun value(k: String): ByteArray? = txt[k] ?: txt[k.uppercase()]
            val door = when {
                !txt.containsKey("p") && !txt.containsKey("P") -> Door.PLAIN
                value("p")?.let { String(it) } == "0" -> Door.OPEN
                else -> Door.PAIRING_REQUIRED
            }
            val tag = value("r")?.let { String(it) }
            return raw to FoundMac(unescape(raw), address, info.port, door, tag)
        }

        @Suppress("DEPRECATION")
        private fun address(info: NsdServiceInfo): String? {
            val all: List<InetAddress> = if (Build.VERSION.SDK_INT >= 34) info.hostAddresses else listOfNotNull(info.host)
            val pick = all.firstOrNull { it is Inet4Address } ?: all.firstOrNull { it is Inet6Address && !it.isLinkLocalAddress }
                ?: all.firstOrNull() ?: return null
            return pick.hostAddress?.let { a ->
                // A link-local IPv6 address needs its scope; the platform gives it as %iface.
                if (pick is Inet6Address && pick.isLinkLocalAddress && pick.scopedInterface != null && !a.contains('%'))
                    "$a%${pick.scopedInterface!!.name}" else a
            }
        }

        /** DNS-SD's decimal escapes ("\\032" for a space), which some NsdManager versions pass through. */
        private fun unescape(name: String): String {
            if (!name.contains('\\')) return name
            val bytes = java.io.ByteArrayOutputStream()
            var i = 0
            while (i < name.length) {
                val c = name[i]
                if (c == '\\' && i + 3 < name.length && name.substring(i + 1, i + 4).all { it in '0'..'9' }) {
                    bytes.write(name.substring(i + 1, i + 4).toInt()); i += 4
                } else if (c == '\\' && i + 1 < name.length) {
                    bytes.write(name[i + 1].toString().toByteArray()); i += 2
                } else { bytes.write(c.toString().toByteArray()); i++ }
            }
            return String(bytes.toByteArray(), Charsets.UTF_8)
        }
    }
}
