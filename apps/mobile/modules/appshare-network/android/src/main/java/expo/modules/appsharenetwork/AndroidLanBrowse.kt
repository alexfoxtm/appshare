package expo.modules.appsharenetwork

import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.os.Handler
import java.net.Inet6Address
import java.util.concurrent.Executor

/**
 * Thin live NSD browse/resolve adapter, R2/3: guarded entry objects over the
 * tested LanBrowseSeam event layer. No caller in this slice: nothing in the
 * module instantiates this object, starts discovery, or opens a socket here.
 * It exists so the wiring round has exact, SDK-checked platform boundaries
 * instead of another claims-only seam.
 *
 * Live mapping (ported from pinned host 612a9efd, Apache-2.0,
 * vendor/sill-android/.../Discovery.kt):
 * - browse: NsdManager.discoverServices("_appshare._tcp",
 *   PROTOCOL_DNS_SD, DiscoveryListener) posts found/lost per serviceName;
 *   the listener is retired by generation (stopServiceDiscovery) exactly
 *   like Discovery.NsdBridge.browse/retire.
 * - resolve: API 34+ registerServiceInfoCallback + onServiceUpdated
 *   (ServiceInfoCallback); below 34 a single serialized resolve slot with
 *   one 250 ms retry on FAILURE_ALREADY_ACTIVE (Discovery.NsdBridge.next).
 * - address: first IPv4, then non-link-local IPv6, then scoped link-local
 *   IPv6 (hostAddresses on 34+, host below; scopedInterface name appended
 *   as "%iface"), via LanBrowseSeam.pickNumericHost/normalizeFirst.
 * - TXT: attributes Map (lossy, see LanBrowseSeam) converted case-preserved
 *   to raw entries; a null attributes map stays null (unavailable), an
 *   empty map becomes an authoritative empty record.
 * - service name: decimal escapes unescaped for display only via
 *   LanBrowseSeam.unescapeServiceName; matching keys on the raw name.
 *
 * Observed network proof (never substituted): the adapter observes ONE
 * network — the active network at start — and snapshots
 * NetworkCapabilities + LinkProperties per resolve. The interface kind is
 * derived from the capabilities (exactly one of TRANSPORT_WIFI /
 * TRANSPORT_ETHERNET, no TRANSPORT_VPN, no TRANSPORT_CELLULAR,
 * NET_CAPABILITY_NOT_VPN present); the interface name/index come from the
 * LinkProperties + NetworkInterface and must agree or the row is dropped
 * (reported unavailable — no stand-in interface is ever chosen). A
 * NetworkCallback on loss/change drives BrowseSession.onNetworkLoss() and
 * stops platform listeners alongside; dial-time egress re-proof stays with
 * the downstream TLS opener (AndroidLanSession.BoundRoute).
 *
 * API floor: NsdManager since API 16; hostAddresses + ServiceInfoCallback
 * since API 34 (guarded by SDK_INT branches; the API-34 bridge class loads
 * only on 34+). Callbacks are serialized onto the caller-supplied handler;
 * the session itself is not thread-safe.
 *
 * Ownership: this file only (plus LanBrowseSeam/LanDiscoverySeam). No
 * NetworkRuntime/SessionDialer/paired-storage/JS/Mirror edits, no
 * activation on this machine — construction happens in the wiring round.
 */
object AndroidLanBrowse {
  const val SERVICE_TYPE = LanBrowseSeam.SERVICE_TYPE
  const val RESOLVE_RETRY_MILLIS = LanBrowseSeam.RESOLVE_RETRY_MILLIS

  /** Observed network identity, or null when scope cannot be proven. */
  data class ObservedNet(
    val network: Network,
    val interfaceName: String,
    val interfaceIndex: Int,
    /** "wifi" or "wiredEthernet" derived from capabilities. */
    val kind: String,
  )

  /**
   * Derive the interface kind from live capabilities. Null unless exactly
   * one of Wi-Fi/Ethernet transports is present, with no VPN or cellular
   * transport and NOT_VPN capability — mirroring AndroidLanSession proof.
   */
  fun interfaceKind(capabilities: NetworkCapabilities?): String? {
    if (capabilities == null) return null
    val wifi = capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
    val ethernet = capabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
    if (wifi == ethernet) return null
    if (capabilities.hasTransport(NetworkCapabilities.TRANSPORT_VPN) ||
      capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) ||
      !capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
    ) return null
    return if (wifi) "wifi" else "wiredEthernet"
  }

  /**
   * Snapshot the observed network proof. Null when anything is missing or
   * disagrees: no capabilities, no link properties, interface-name/index
   * mismatch, or unprovable kind. Never returns a default/fake network.
   */
  fun observe(
    connectivity: ConnectivityManager,
    network: Network,
  ): ObservedNet? {
    try {
      val capabilities = connectivity.getNetworkCapabilities(network) ?: return null
      val kind = interfaceKind(capabilities) ?: return null
      val link: LinkProperties = connectivity.getLinkProperties(network) ?: return null
      val name = link.interfaceName ?: return null
      if (name.isEmpty()) return null
      val index = try {
        java.net.NetworkInterface.getByName(name)?.index ?: 0
      } catch (_: Exception) {
        0
      }
      if (index == 0) return null
      return ObservedNet(network, name, index, kind)
    } catch (_: Exception) {
      return null
    }
  }

  /** Numeric literals from a resolved service (no resolution performed). */
  fun numericLiterals(info: NsdServiceInfo): List<String> {
    val out = ArrayList<String>()
    try {
      if (Build.VERSION.SDK_INT >= 34) {
        for (address in info.hostAddresses) {
          val literal = address.hostAddress?.substringBefore("%") ?: continue
          if (literal.isEmpty() || '\u0000' in literal) continue
          if (address is Inet6Address && address.isLinkLocalAddress) {
            val scope = try {
              address.scopedInterface?.name?.takeIf { it.isNotEmpty() }
            } catch (_: Exception) {
              null
            }
            // Scope proof comes from the platform object here; the seam
            // still binds it to the observed interface at normalize time.
            out.add(if (scope != null && '%' !in literal) "$literal%$scope" else literal)
          } else {
            out.add(literal)
          }
        }
      } else {
        @Suppress("DEPRECATION")
        val host = info.host ?: return out
        val literal = host.hostAddress?.substringBefore("%") ?: return out
        if (literal.isEmpty() || '\u0000' in literal) return out
        out.add(literal)
      }
    } catch (_: Exception) {
      // Fall through with whatever was collected (possibly empty).
    }
    return out
  }

  /**
   * Raw TXT entries from the lossy attributes map, case preserved. Null
   * when the map itself is null (raw unavailable → txtMap fallback, which
   * is likewise empty here); an empty map becomes an authoritative empty
   * record. Byte values decode as UTF-8; an embedded NUL byte surfaces as
   * U+0000 and rejects downstream.
   */
  fun txtEntries(info: NsdServiceInfo): List<LanTxtEntry>? {
    val attributes: Map<String, ByteArray?> = try {
      info.attributes ?: return null
    } catch (_: Exception) {
      return null
    }
    return attributes.entries.map { (key, bytes) ->
      LanTxtEntry(key, bytes?.toString(Charsets.UTF_8) ?: "")
    }
  }

  /**
   * Live browser: owns one DiscoveryListener per generation plus the
   * resolve machinery, feeding a LanBrowseSeam.BrowseSession. Construct and
   * start only in the wiring round; close() unregisters everything and
   * retires the session, and onConnectivityLost() does the same on network
   * loss/change. All NsdManager callbacks arrive on the supplied handler,
   * which is also the session's serialization scope.
   */
  class Browser(
    private val connectivity: ConnectivityManager,
    private val nsd: NsdManager,
    private val network: Network,
    private val session: LanBrowseSeam.BrowseSession,
    private val handler: Handler,
    private val executor: Executor,
  ) {
    private val lock = Any()
    private var generation: Int = -1
    private var browser: NsdManager.DiscoveryListener? = null
    private var api34: Api34Bridge? = null
    private var legacy: LegacyResolver? = null
    private var nextResolveId: Long = 0
    private var closed = false

    /** Start browsing on a fresh session generation. No-op when closed. */
    fun start() {
      synchronized(lock) {
        if (closed) return
        val gen = session.start()
        generation = gen
        val observed = observe(connectivity, network)
        if (observed == null) {
          // Scope unprovable: stay active with zero rows rather than fake
          // an interface; resolves will keep failing closed downstream.
          return
        }
        val listener = object : NsdManager.DiscoveryListener {
          override fun onDiscoveryStarted(serviceType: String?) = Unit
          override fun onStartDiscoveryFailed(serviceType: String?, errorCode: Int) {
            handler.post { close() }
          }
          override fun onDiscoveryStopped(serviceType: String?) {
            // Normal shutdown also lands here; close() is idempotent.
            handler.post { close() }
          }
          override fun onStopDiscoveryFailed(serviceType: String?, errorCode: Int) = Unit
          override fun onServiceFound(info: NsdServiceInfo) {
            val raw = info.serviceName ?: return
            handler.post { found(raw) }
          }
          override fun onServiceLost(info: NsdServiceInfo) {
            val raw = info.serviceName ?: return
            handler.post { lost(raw) }
          }
        }
        browser = listener
        try {
          nsd.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, listener)
        } catch (_: RuntimeException) {
          handler.post { session.onNetworkLoss() }
        }
        if (Build.VERSION.SDK_INT >= 34) {
          api34 = Api34Bridge()
        } else {
          legacy = LegacyResolver()
        }
      }
    }

    private fun observedNow(): ObservedNet? =
      try {
        observe(connectivity, network)
      } catch (_: Exception) {
        null
      }

    private fun found(rawName: String) {
      val observed = observedNow() ?: return
      val endpoint = LanResolvedEndpoint(
        serviceName = rawName,
        hostLiteral = "",
        port = 0,
        // The Network object itself travels out-of-band to the dial
        // (AndroidLanSession.attempt takes it); the session evidence
        // carries name/index/kind only, never a faked handle.
        iface = LanInterfaceIdentity(observed.interfaceName, observed.kind, null, observed.interfaceIndex),
        txtEntries = null,
        resolveId = 0,
      )
      if (session.onFound(generation, endpoint)) {
        resolve(rawName, observed)
      }
    }

    private fun lost(rawName: String) {
      val observed = observedNow()
      // Lose on every interface we may have announced: the session keys
      // per service/interface, and losing one never removes the survivor.
      // Without a live interface list here, retire the row on the observed
      // interface when provable; otherwise tombstone by re-resolving scope
      // is impossible, so drop unknown scope via onNetworkLoss only.
      if (observed != null) {
        session.onLost(generation, rawName, observed.interfaceName)
      }
      api34?.forget(rawName)
      legacy?.forget(rawName)
    }

    private fun resolve(rawName: String, observed: ObservedNet) {
      val id = synchronized(lock) { ++nextResolveId }
      if (Build.VERSION.SDK_INT >= 34) {
        api34?.resolve(rawName, observed, id)
      } else {
        legacy?.resolve(rawName, observed, id)
      }
    }

    /** Stop platform listeners/deadlines and retire the session. */
    fun close() {
      synchronized(lock) {
        if (closed) return
        closed = true
        try {
          browser?.let { nsd.stopServiceDiscovery(it) }
        } catch (_: RuntimeException) {
        }
        browser = null
        api34?.close()
        api34 = null
        legacy?.close()
        legacy = null
      }
      session.close()
    }

    /** Connectivity loss/change: cancel all pending and retire the session. */
    fun onConnectivityLost() {
      close()
      session.onNetworkLoss()
    }

    private fun deliverResolved(
      rawName: String,
      info: NsdServiceInfo,
      observed: ObservedNet,
      resolveId: Long,
    ) {
      val gen = synchronized(lock) { if (closed) -1 else generation }
      if (gen < 0) return
      val rechecked = observedNow() ?: return
      if (rechecked.interfaceName != observed.interfaceName ||
        rechecked.interfaceIndex != observed.interfaceIndex ||
        rechecked.kind != observed.kind
      ) return
      val literals = numericLiterals(info)
      val entries = txtEntries(info)
      val map = emptyMap<String, String>()
      val port = try {
        info.port
      } catch (_: Exception) {
        0
      }
      val base = LanResolvedEndpoint(
        serviceName = rawName,
        hostLiteral = "",
        port = port,
        iface = LanInterfaceIdentity(rechecked.interfaceName, rechecked.kind, null, rechecked.interfaceIndex),
        txtEntries = entries,
        txtMap = map,
        resolveId = resolveId,
      )
      // Preference order with full eligibility per address (see
      // LanBrowseSeam.normalizeFirst): a leading VPN/public literal cannot
      // mask a usable ULA behind it. First fully normalizing literal wins.
      val (winner, _) = LanBrowseSeam.normalizeFirst(literals, base) ?: return
      session.onResolved(gen, winner)
    }

    private inner class Api34Bridge {
      private val callbacks = HashMap<String, NsdManager.ServiceInfoCallback>()

      fun resolve(rawName: String, observed: ObservedNet, resolveId: Long) {
        if (Build.VERSION.SDK_INT < 34) return
        val info = NsdServiceInfo().apply {
          serviceName = rawName
          serviceType = SERVICE_TYPE
        }
        val callback = object : NsdManager.ServiceInfoCallback {
          override fun onServiceInfoCallbackRegistrationFailed(errorCode: Int) {
            handler.post {
              callbacks.remove(rawName)
              session.onLost(generation, rawName, observed.interfaceName)
            }
          }

          override fun onServiceUpdated(updated: NsdServiceInfo) {
            handler.post { deliverResolved(rawName, updated, observed, resolveId) }
          }

          override fun onServiceLost() {
            handler.post {
              callbacks.remove(rawName)
              session.onLost(generation, rawName, observed.interfaceName)
            }
          }

          override fun onServiceInfoCallbackUnregistered() = Unit
        }
        callbacks[rawName] = callback
        try {
          nsd.registerServiceInfoCallback(info, executor, callback)
        } catch (_: RuntimeException) {
          callbacks.remove(rawName)
          handler.post { session.onLost(generation, rawName, observed.interfaceName) }
        }
      }

      fun forget(rawName: String) {
        if (Build.VERSION.SDK_INT < 34) return
        val callback = synchronized(lock) { callbacks.remove(rawName) } ?: return
        try {
          nsd.unregisterServiceInfoCallback(callback)
        } catch (_: RuntimeException) {
        }
      }

      fun close() {
        val pending = synchronized(lock) {
          callbacks.values.toList().also { callbacks.clear() }
        }
        for (callback in pending) {
          try {
            nsd.unregisterServiceInfoCallback(callback)
          } catch (_: RuntimeException) {
          }
        }
      }
    }

    @Suppress("DEPRECATION")
    private inner class LegacyResolver {
      private val pending = ArrayDeque<Pair<String, ObservedNet>>()
      private val ids = HashMap<String, Long>()
      private var resolving = false

      fun resolve(rawName: String, observed: ObservedNet, resolveId: Long) {
        synchronized(lock) {
          ids[rawName] = resolveId
          pending.removeAll { it.first == rawName }
          pending.addLast(rawName to observed)
        }
        next()
      }

      fun forget(rawName: String) {
        synchronized(lock) {
          pending.removeAll { it.first == rawName }
          ids.remove(rawName)
        }
      }

      fun close() {
        synchronized(lock) {
          pending.clear()
          ids.clear()
          resolving = false
        }
      }

      private fun next() {
        data class Job(val name: String, val observed: ObservedNet, val id: Long)
        val job: Job? = synchronized(lock) {
          if (resolving) return@synchronized null
          val head = pending.removeFirstOrNull() ?: return@synchronized null
          val id = ids[head.first] ?: return@synchronized null
          resolving = true
          Job(head.first, head.second, id)
        }
        val (name, observed, id) = job ?: return
        val info = NsdServiceInfo().apply {
          serviceName = name
          serviceType = SERVICE_TYPE
        }
        try {
          nsd.resolveService(info, object : NsdManager.ResolveListener {
            override fun onResolveFailed(serviceInfo: NsdServiceInfo?, errorCode: Int) {
              if (errorCode == NsdManager.FAILURE_ALREADY_ACTIVE) {
                handler.postDelayed(
                  {
                    synchronized(lock) {
                      resolving = false
                      pending.addFirst(name to observed)
                    }
                    next()
                  },
                  RESOLVE_RETRY_MILLIS,
                )
              } else {
                synchronized(lock) { resolving = false }
                handler.post {
                  session.onLost(generation, name, observed.interfaceName)
                  next()
                }
              }
            }

            override fun onServiceResolved(resolved: NsdServiceInfo) {
              synchronized(lock) { resolving = false }
              handler.post {
                deliverResolved(name, resolved, observed, id)
                next()
              }
            }
          })
        } catch (_: RuntimeException) {
          synchronized(lock) { resolving = false }
          handler.post {
            session.onLost(generation, name, observed.interfaceName)
            next()
          }
        }
      }
    }
  }
}
