package expo.modules.appsharenetwork

import android.annotation.TargetApi
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.os.Handler
import sill.protocol.PairedMac
import java.net.Inet6Address
import java.util.concurrent.Executor

/** Explicitly started native browse. All listener ownership lives on the supplied handler. */
internal object AndroidLanBrowse {
  enum class State { IDLE, BROWSING, PLATFORM_UNAVAILABLE, NETWORK_UNAVAILABLE, CLOSED }

  // Scoped discovery and Network attribution are API 33. The callback registration,
  // unregister and address list need API 34 or extension 7. R1 uses platform API 34.
  fun supportsAttribution(sdk: Int): Boolean = sdk >= 34

  /** One observed network snapshot, or null when scope is unprovable. */
  private data class ObservedNet(
    val network: Network,
    val interfaceName: String,
    val interfaceIndex: Int,
    /** "wifi" or "wiredEthernet" derived from live capabilities. */
    val kind: String,
  )

  /**
   * Snapshot the observed network proof for the ACTUAL reported network.
   * Null when anything is missing or disagrees: no network, no
   * capabilities, no link properties, name/index mismatch, or unprovable
   * kind. Never returns a default/fake network.
   */
  private fun observe(
    connectivity: ConnectivityManager,
    network: Network,
  ): ObservedNet? {
    try {
      val capabilities = connectivity.getNetworkCapabilities(network) ?: return null
      val kind = kind(capabilities) ?: return null
      val link: LinkProperties = connectivity.getLinkProperties(network) ?: return null
      val name = link.interfaceName ?: return null
      if (name.isEmpty()) return null
      val index = try {
        java.net.NetworkInterface.getByName(name)?.index ?: 0
      } catch (_: Exception) {
        0
      }
      if (index <= 0) return null
      return ObservedNet(network, name, index, kind)
    } catch (_: Exception) {
      return null
    }
  }

  /**
   * Lossy attributes map as the seam's map fallback (case preserved; values
   * as UTF-8, NUL surfaced for downstream rejection). Null map stays null
   * (unavailable); an empty map becomes an authoritative empty record. This
   * map is NEVER raw proof: identical wire keys already collapsed inside
   * NsdManager.
   */
  private fun txtMap(info: NsdServiceInfo): Map<String, String>? {
    val attributes: Map<String, ByteArray?> = try {
      info.attributes ?: return null
    } catch (_: Exception) {
      return null
    }
    return attributes.entries.associate { (key, bytes) ->
      key to (bytes?.toString(Charsets.UTF_8) ?: "")
    }
  }

  /**
   * Resolve-request descriptor built from the ACTUAL discovered info
   * (reported name + verified type). Lets the wiring round — and the
   * offline tests — pin that the resolve carries discovery truth, not a
   * reconstructed constant.
   */
  private data class ResolveRequest(val serviceName: String, val serviceType: String)

  private fun resolveRequest(discoveredName: String, discoveredType: String): ResolveRequest? {
    if (discoveredName.isEmpty() || LanDiscoverySeam.hasNul(discoveredName)) return null
    if (!LanBrowseSeam.isOurServiceType(discoveredType)) return null
    return ResolveRequest(discoveredName, discoveredType)
  }

  class Browser(
    private val connectivity: ConnectivityManager,
    private val nsd: NsdManager,
    private val handler: Handler,
  ) {
    @Volatile var state = State.IDLE
      private set
    private val session = LanBrowseSeam.BrowseSession()
    private val executor = Executor { handler.post(it) }
    private var discovery: NsdManager.DiscoveryListener? = null
    private var monitor: ConnectivityManager.NetworkCallback? = null
    private var observed: ObservedNet? = null
    private var generation = 0
    private var nextResolveId = 0L
    private val rows = LinkedHashMap<String, Row>()
    private val waiting = LinkedHashSet<String>()
    private val registrations = LanNsdRegistrations<NsdManager.ServiceInfoCallback>(8)

    private class Row(val request: ResolveRequest) {
      var accepted: LanBrowseHit? = null
      var owned: OwnedLease? = null
      var attempts = 0
    }

    private data class OwnedLease(val lease: RouteLease, val lifetime: LanRouteLifetime)

    /** Immutable authorization constructed only from this browser's own rows. */
    class RouteLease private constructor(
      val candidate: LanMatchedCandidate,
      val connectivity: ConnectivityManager,
      val network: Network,
      val interfaceIndex: Int,
      val generation: Int,
      selected: PairedMac,
      private val kind: String,
      private val lifetime: LanRouteLifetime,
    ) {
      private val selected = selected.snapshot()
      val saved: PairedMac get() = selected.snapshot()

      fun isCurrent(): Boolean = lifetime.isCurrent &&
        currentNetwork(connectivity) == network &&
        observe(connectivity, network) == ObservedNet(network, candidate.interfaceName, interfaceIndex, kind) &&
        lifetime.isCurrent

      fun observeRevocation(close: () -> Unit): (() -> Unit)? = lifetime.observe(close)

      companion object {
        fun snapshot(browser: Browser, saved: List<PairedMac>, deliver: (List<RouteLease>) -> Unit) {
          val records = saved.map { it.snapshot() }
          browser.handler.post {
            val observed = browser.observed
            if (observed == null || !browser.routeIsCurrent(observed)) {
              deliver(emptyList())
              return@post
            }
            deliver(browser.session.snapshotPairedCandidates(records).mapNotNull { candidate ->
              val row = browser.rows[candidate.serviceName] ?: return@mapNotNull null
              val hit = row.accepted ?: return@mapNotNull null
              val match = LanDiscoverySeam.matchSaved(hit.tag, records) ?: return@mapNotNull null
              if (candidate.interfaceIndex != observed.interfaceIndex ||
                !LanBrowseSeam.ownerMatches(candidate, hit.tag, match, observed.interfaceName, observed.interfaceIndex)
              ) return@mapNotNull null
              row.owned?.let { previous ->
                if (previous.lease.isCurrent() && previous.lease.selected.exactlyMatches(match)) {
                  return@mapNotNull previous.lease
                }
                previous.lifetime.revoke()
              }
              val lifetime = LanRouteLifetime()
              RouteLease(candidate, browser.connectivity, observed.network, observed.interfaceIndex,
                browser.generation, match, observed.kind, lifetime).also {
                row.owned = OwnedLease(it, lifetime)
              }
            })
          }
        }
      }
    }

    fun routeLeases(saved: List<PairedMac>, deliver: (List<RouteLease>) -> Unit) =
      RouteLease.snapshot(this, saved, deliver)

    fun revokeLeases(macID: String) {
      handler.post {
        rows.values.filter { it.owned?.lease?.candidate?.macID == macID }.forEach(::revoke)
      }
    }

    fun start() {
      handler.post {
        if (state == State.CLOSED) return@post
        if (!supportsAttribution(Build.VERSION.SDK_INT)) {
          state = State.PLATFORM_UNAVAILABLE
          return@post
        }
        startScoped()
      }
    }

    @TargetApi(34)
    private fun startScoped() {
      retire(State.NETWORK_UNAVAILABLE)
      val network = currentNetwork(connectivity) ?: return
      val route = observe(connectivity, network) ?: return
      observed = route
      val gen = session.start()
      generation = gen
      val listener = object : NsdManager.DiscoveryListener {
        override fun onDiscoveryStarted(serviceType: String?) = Unit
        override fun onStartDiscoveryFailed(serviceType: String?, errorCode: Int) = networkLost(gen)
        override fun onDiscoveryStopped(serviceType: String?) = networkLost(gen)
        override fun onStopDiscoveryFailed(serviceType: String?, errorCode: Int) = Unit

        override fun onServiceFound(info: NsdServiceInfo) {
          if (generation != gen || info.network != network) return
          if (!routeIsCurrent(route)) {
            networkLost(gen)
            return
          }
          val request = resolveRequest(info.serviceName ?: return, info.serviceType ?: return) ?: return
          found(request, route)
        }

        override fun onServiceLost(info: NsdServiceInfo) {
          if (generation != gen || (info.network != null && info.network != network)) return
          val key = info.serviceName ?: return
          if (key !in rows) return
          lose(key)
          pump()
        }
      }
      val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(current: Network) {
          if (current != network) networkLost(gen)
        }
        override fun onLost(lost: Network) {
          if (lost == network) networkLost(gen)
        }
        override fun onLinkPropertiesChanged(current: Network, properties: LinkProperties) {
          if (current == network && (properties.interfaceName != route.interfaceName ||
              !routeIsCurrent(route))) networkLost(gen)
        }
        override fun onCapabilitiesChanged(current: Network, capabilities: NetworkCapabilities) {
          if (current == network && (kind(capabilities) != route.kind ||
              !routeIsCurrent(route))) networkLost(gen)
        }
      }
      try {
        connectivity.registerDefaultNetworkCallback(callback, handler)
        monitor = callback
        nsd.discoverServices(LanBrowseSeam.SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, network, executor, listener)
        discovery = listener
        state = State.BROWSING
      } catch (_: RuntimeException) {
        networkLost(gen)
      }
    }

    private fun routeIsCurrent(route: ObservedNet): Boolean =
      currentNetwork(connectivity) == route.network && observe(connectivity, route.network) == route

    @TargetApi(34)
    private fun networkLost(gen: Int) {
      if (gen == generation) retire(State.NETWORK_UNAVAILABLE)
    }

    @TargetApi(34)
    private fun retire(next: State) {
      generation = 0
      state = next
      waiting.clear()
      rows.values.forEach(::revoke)
      rows.clear()
      observed = null
      session.close()
      monitor?.let { callback ->
        try { connectivity.unregisterNetworkCallback(callback) } catch (_: RuntimeException) {}
      }
      monitor = null
      discovery?.let { listener ->
        try { nsd.stopServiceDiscovery(listener) } catch (_: RuntimeException) {}
      }
      discovery = null
      registrations.keys().forEach(::unregister)
    }

    fun close() {
      handler.post {
        if (Build.VERSION.SDK_INT >= 34) retire(State.CLOSED)
        else state = State.CLOSED
      }
    }

    @TargetApi(34)
    private fun found(request: ResolveRequest, route: ObservedNet) {
      val key = request.serviceName
      if (rows.containsKey(key)) lose(key)
      // The adapter and seam admit the same keys at the same cap.
      if (rows.size >= LanBrowseSeam.MAX_PENDING) return
      if (!session.onFound(generation, endpoint(request, route))) return
      rows[key] = Row(request)
      waiting.add(key)
      pump()
    }

    private fun endpoint(request: ResolveRequest, route: ObservedNet) = LanResolvedEndpoint(
      serviceName = request.serviceName, serviceType = request.serviceType, domain = "local.",
      hostLiteral = "", port = 0,
      iface = LanInterfaceIdentity(route.interfaceName, route.kind, null, route.interfaceIndex),
      txtEntries = null, resolveId = 0,
    )

    private fun revoke(row: Row) {
      val owned = row.owned
      row.owned = null
      owned?.lifetime?.revoke()
    }

    @TargetApi(34)
    private fun lose(key: String) {
      waiting.remove(key)
      unregister(key)
      rows.remove(key)?.let(::revoke)
      observed?.let { session.onLost(generation, key, it.interfaceName) }
    }

    @TargetApi(34)
    private fun pump() {
      val route = observed ?: return
      while (registrations.hasCapacity && waiting.isNotEmpty()) {
        val key = waiting.first()
        waiting.remove(key)
        val row = rows[key] ?: continue
        row.attempts++
        register(key, row, route, generation)
      }
    }

    @TargetApi(34)
    private fun register(key: String, row: Row, route: ObservedNet, gen: Int) {
      val request = row.request
      val info = NsdServiceInfo().apply {
        serviceName = request.serviceName
        serviceType = request.serviceType
        network = route.network
      }
      val callback = object : NsdManager.ServiceInfoCallback {
        private fun owns() = gen == generation && registrations.owns(key, this)

        override fun onServiceInfoCallbackRegistrationFailed(errorCode: Int) {
          if (owns()) {
            registrations.finish(key, this)
            withdraw(row, route)
            if (row.attempts < 2) waiting.add(key)
          } else {
            registrations.finishRetiring(this)
          }
          pump()
        }

        override fun onServiceUpdated(info: NsdServiceInfo) {
          if (!owns()) return
          if (!routeIsCurrent(route)) {
            networkLost(gen)
            return
          }
          val resolved = resolvedEndpoint(info, request, route, ++nextResolveId)
          val hit = resolved?.let(LanBrowseSeam::normalizeEndpoint)
          if (resolved == null || hit == null || !session.onResolved(gen, resolved)) {
            withdraw(row, route)
            return
          }
          if (row.accepted != hit) revoke(row)
          row.accepted = hit
        }

        override fun onServiceLost() {
          if (!owns()) return
          lose(key)
          pump()
        }

        override fun onServiceInfoCallbackUnregistered() {
          if (owns()) {
            registrations.finish(key, this)
            lose(key)
          } else {
            registrations.finishRetiring(this)
          }
          pump()
        }
      }
      registrations.add(key, callback)
      try {
        nsd.registerServiceInfoCallback(info, executor, callback)
      } catch (_: RuntimeException) {
        registrations.finish(key, callback)
        withdraw(row, route)
      }
    }

    private fun withdraw(row: Row, route: ObservedNet) {
      revoke(row)
      row.accepted = null
      session.onFound(generation, endpoint(row.request, route))
    }

    @TargetApi(34)
    private fun unregister(key: String) {
      val callback = registrations.retire(key) ?: return
      try {
        nsd.unregisterServiceInfoCallback(callback)
      } catch (_: IllegalArgumentException) {
        registrations.finishRetiring(callback)
      } catch (_: RuntimeException) {
        // The platform may still hold the registration. Keep its slot fenced.
      }
    }

    @TargetApi(34)
    private fun resolvedEndpoint(
      info: NsdServiceInfo,
      request: ResolveRequest,
      route: ObservedNet,
      resolveId: Long,
    ): LanResolvedEndpoint? {
      if (info.network != route.network || info.serviceName != request.serviceName) return null
      val reported = resolveRequest(request.serviceName, info.serviceType ?: return null) ?: return null
      val literals = info.hostAddresses.mapNotNull { address ->
        val literal = address.hostAddress?.substringBefore('%') ?: return@mapNotNull null
        if (address !is Inet6Address || !address.isLinkLocalAddress) return@mapNotNull literal
        if (address.scopeId != route.interfaceIndex ||
          address.scopedInterface?.let { it.name != route.interfaceName || it.index != route.interfaceIndex } == true
        ) return@mapNotNull null
        "$literal%${route.interfaceName}"
      }
      val base = endpoint(reported, route).copy(
        port = info.port,
        txtMap = txtMap(info) ?: return null,
        resolveId = resolveId,
      )
      return LanBrowseSeam.normalizeFirst(literals, base)?.first
    }
  }

  private fun currentNetwork(connectivity: ConnectivityManager): Network? =
    try { connectivity.activeNetwork } catch (_: RuntimeException) { null }

  private fun kind(capabilities: NetworkCapabilities): String? = LanBrowseSeam.interfaceKindOf(
    wifi = capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI),
    ethernet = capabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET),
    vpn = capabilities.hasTransport(NetworkCapabilities.TRANSPORT_VPN),
    cellular = capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR),
    notVpn = capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN),
  )

  private fun PairedMac.snapshot() = copy(
    fingerprint = fingerprint.copyOf(),
    recognitionKey = recognitionKey?.copyOf(),
  )
}

internal class LanNsdRegistrations<T : Any>(private val capacity: Int) {
  private val active = LinkedHashMap<String, T>()
  private val retiring = mutableSetOf<T>()
  val hasCapacity get() = active.size + retiring.size < capacity

  fun keys() = active.keys.toList()
  fun owns(key: String, registration: T) = active[key] === registration

  fun add(key: String, registration: T) {
    check(hasCapacity && key !in active)
    active[key] = registration
  }

  fun retire(key: String): T? = active.remove(key)?.also { retiring.add(it) }
  fun finishRetiring(registration: T) { retiring.remove(registration) }

  fun finish(key: String, registration: T) {
    if (owns(key, registration)) active.remove(key)
  }
}

internal class LanRouteLifetime {
  private val lock = Any()
  private var revoked = false
  private val closers = mutableMapOf<Any, () -> Unit>()
  val isCurrent: Boolean get() = synchronized(lock) { !revoked }

  fun observe(close: () -> Unit): (() -> Unit)? {
    val id = Any()
    synchronized(lock) {
      if (revoked) return null
      closers[id] = close
    }
    return { synchronized(lock) { closers.remove(id) } }
  }

  fun revoke() {
    val callbacks = synchronized(lock) {
      revoked = true
      closers.values.toList().also { closers.clear() }
    }
    callbacks.forEach { it() }
  }
}
