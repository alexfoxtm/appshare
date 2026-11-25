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
import java.util.concurrent.Executors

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
class Discovery(context: Context, private val onChange: (List<FoundMac>) -> Unit) {
    private val nsd = context.getSystemService(Context.NSD_SERVICE) as NsdManager
    private val main = Handler(Looper.getMainLooper())
    private val found = LinkedHashMap<String, FoundMac>()
    private val pending = ArrayDeque<NsdServiceInfo>()
    private val announced = HashMap<String, NsdServiceInfo>()
    private val retriedResolves = HashSet<String>()
    private var resolving = false
    private var wanted = false
    private var sessionActive = false
    private var startedAt = 0L
    private var failures = 0
    private val retryBrowser = Runnable {
        if (wanted && !sessionActive && listener == null) browse()
    }
    private val stale = HashSet<String>()
    private val expireStale = Runnable {
        found.keys.removeAll(stale)
        stale.clear()
        publish()
    }
    private var listener: NsdManager.DiscoveryListener? = null
    private val infoCallbacks = HashMap<String, NsdManager.ServiceInfoCallback>()
    private val executor = Executors.newSingleThreadExecutor()

    var failed: String? = null
        private set

    fun start(userRequested: Boolean = false) {
        if (wanted) return
        wanted = true
        failures = 0
        if (userRequested || !sessionActive) browse()
    }

    fun setSessionActive(active: Boolean) {
        if (sessionActive == active) return
        sessionActive = active
        if (active) main.removeCallbacks(retryBrowser) else scheduleRetry()
    }

    private fun scheduleRetry() {
        if (wanted && !sessionActive && listener == null) {
            main.postDelayed(retryBrowser, DiscoveryRetry.delay(failures))
        }
    }

    private fun browse() {
        val browser = object : NsdManager.DiscoveryListener {
            override fun onStartDiscoveryFailed(serviceType: String?, errorCode: Int) {
                main.post { browserFailed(this, "Couldn't look for Macs (error $errorCode).") }
            }

            override fun onDiscoveryStopped(serviceType: String?) {
                main.post { browserFailed(this, "Nearby Mac search stopped.") }
            }

            override fun onStopDiscoveryFailed(serviceType: String?, errorCode: Int) = Unit

            override fun onDiscoveryStarted(serviceType: String?) {
                main.post {
                    if (listener === this && failed != null) {
                        failed = null
                        publish()
                    }
                }
            }

            override fun onServiceFound(info: NsdServiceInfo) {
                main.post {
                    if (listener !== this || announced.containsKey(info.serviceName)) return@post
                    announced[info.serviceName] = info
                    resolve(info)
                }
            }

            override fun onServiceLost(info: NsdServiceInfo) {
                main.post {
                    if (listener !== this) return@post
                    announced.remove(info.serviceName)
                    pending.removeAll { it.serviceName == info.serviceName }
                    retriedResolves.remove(info.serviceName)
                    found.remove(info.serviceName)
                    stale.remove(info.serviceName)
                    unregisterInfo(info.serviceName)
                    publish()
                }
            }
        }
        listener = browser
        startedAt = SystemClock.elapsedRealtime()
        try {
            nsd.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, browser)
        } catch (_: RuntimeException) {
            browserFailed(browser, "Couldn't look for Macs.")
        }
    }

    private fun browserFailed(browser: NsdManager.DiscoveryListener, message: String) {
        if (!wanted || listener !== browser) return
        failures = DiscoveryRetry.nextFailure(failures, SystemClock.elapsedRealtime() - startedAt)
        failed = message
        retireBrowser()
        // Give the replacement browser time to resolve the old rows. Repeated failures cannot
        // keep unconfirmed rows around by extending the same settle window.
        if (found.isNotEmpty()) {
            stale.addAll(found.keys)
            if (!main.hasCallbacks(expireStale)) main.postDelayed(expireStale, REBUILD_SETTLE_MS)
        }
        scheduleRetry()
        publish()
    }

    fun stop() {
        wanted = false
        main.removeCallbacks(retryBrowser)
        main.removeCallbacks(expireStale)
        retireBrowser()
        found.clear()
        stale.clear()
        failed = null
    }

    private fun retireBrowser() {
        val browser = listener
        listener = null
        announced.clear()
        retriedResolves.clear()
        pending.clear()
        if (browser != null) {
            try { nsd.stopServiceDiscovery(browser) } catch (_: RuntimeException) {}
        }
        for (name in infoCallbacks.keys.toList()) unregisterInfo(name)
    }

    /** An explicit search retires callbacks from the old browser and resolves every service afresh. */
    fun restart() {
        stop()
        publish()
        start(userRequested = true)
    }

    private fun resolve(info: NsdServiceInfo) {
        val name = info.serviceName
        if (Build.VERSION.SDK_INT >= 34) {
            val cb = object : NsdManager.ServiceInfoCallback {
                override fun onServiceInfoCallbackRegistrationFailed(errorCode: Int) {
                    main.post {
                        if (infoCallbacks[name] === this) {
                            infoCallbacks.remove(name)
                            announced.remove(name)
                        }
                    }
                }

                override fun onServiceUpdated(updated: NsdServiceInfo) {
                    main.post { if (infoCallbacks[name] === this) record(updated) }
                }

                override fun onServiceLost() {
                    main.post {
                        if (infoCallbacks[name] === this) {
                            found.remove(name)
                            publish()
                        }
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
        if (resolving) return
        val browser = listener ?: return
        val info = pending.removeFirstOrNull() ?: return
        val name = info.serviceName
        resolving = true
        fun current() = listener === browser && announced[name] === info
        try {
            nsd.resolveService(info, object : NsdManager.ResolveListener {
                override fun onResolveFailed(serviceInfo: NsdServiceInfo?, errorCode: Int) {
                    main.post {
                        resolving = false
                        if (current()) {
                            if (errorCode == NsdManager.FAILURE_ALREADY_ACTIVE && retriedResolves.add(name)) {
                                main.postDelayed({ if (current()) resolve(info) }, 250)
                            } else {
                                announced.remove(name)
                            }
                        }
                        next()
                    }
                }

                override fun onServiceResolved(resolved: NsdServiceInfo) {
                    main.post {
                        resolving = false
                        if (current()) record(resolved)
                        next()
                    }
                }
            })
        } catch (_: RuntimeException) {
            resolving = false
            announced.remove(name)
            main.post { next() }
        }
    }

    private fun record(info: NsdServiceInfo) {
        val address = address(info) ?: return
        if (info.port <= 0) return
        val txt = info.attributes ?: emptyMap()
        fun value(k: String): ByteArray? = txt[k] ?: txt[k.uppercase()]
        val door = when {
            !txt.containsKey("p") && !txt.containsKey("P") -> Door.PLAIN
            value("p")?.let { String(it) } == "0" -> Door.OPEN
            else -> Door.PAIRING_REQUIRED
        }
        val tag = value("r")?.let { String(it) }
        stale.remove(info.serviceName)
        found[info.serviceName] = FoundMac(unescape(info.serviceName), address, info.port, door, tag)
        publish()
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

    private fun publish() = onChange(found.values.sortedBy { it.serviceName.lowercase() })

    companion object {
        const val SERVICE_TYPE = "_appshare._tcp"
        private const val REBUILD_SETTLE_MS = 3_000L
        private const val TAG = "AppShareDiscovery"
    }
}
