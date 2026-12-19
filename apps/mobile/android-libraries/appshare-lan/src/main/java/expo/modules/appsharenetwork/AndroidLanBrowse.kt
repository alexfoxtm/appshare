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
import android.os.Looper
import sill.protocol.B64u
import java.net.Inet6Address
import java.util.concurrent.Executor

/** Explicitly started native browse. All listener ownership lives on the supplied handler. */
internal object AndroidLanBrowse {
  enum class State { IDLE, BROWSING, PLATFORM_UNAVAILABLE, NETWORK_UNAVAILABLE, LOCAL_DENIED, CLOSED }

  // NsdManager.FAILURE_PERMISSION_DENIED is absent from the API 36 compile stubs.
  private const val FAILURE_PERMISSION_DENIED = 7
  // A service name can never hold NUL, so this key never collides with NSD.
  private const val HOST_KEY = "\u0000host-route"

  fun nsdFailure(errorCode: Int) =
    if (errorCode == FAILURE_PERMISSION_DENIED) State.LOCAL_DENIED else State.PLATFORM_UNAVAILABLE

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
    private val store: LanOwnerSource,
    private val wifiOnly: Boolean = false,
    private val enrolling: Boolean = false,
    /** Debug emulator only; null everywhere else (see EmulatorHostRoute). */
    private val hostRoute: () -> EmulatorHostRoute.Route? = { null },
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
    private var seenOwners = emptyList<LanOwner>()

    private class Row(val request: ResolveRequest) {
      var accepted: LanBrowseHit? = null
      var owned: OwnedLease? = null
      var nearby: LanEnrollment.Service? = null
      val retryBudget = LanNsdRetryBudget()
      var parked = false
      var expiry: Runnable? = null
      var retry: Runnable? = null
    }

    private data class OwnedLease(val lease: RouteLease, val lifetime: LanRouteLifetime)

    /** Immutable authorization constructed only from this browser's own rows. */
    class RouteLease private constructor(
      val candidate: LanMatchedCandidate,
      val connectivity: ConnectivityManager,
      val network: Network,
      val interfaceIndex: Int,
      val generation: Int,
      val saved: LanOwner,
      private val kind: String,
      private val lifetime: LanRouteLifetime,
    ) {
      fun isCurrent(): Boolean = saved.isCurrent && lifetime.isCurrent &&
        currentNetwork(connectivity) == network &&
        observe(connectivity, network) == ObservedNet(network, candidate.interfaceName, interfaceIndex, kind) &&
        lifetime.isCurrent && saved.isCurrent

      fun observeRevocation(close: () -> Unit): (() -> Unit)? {
        val unwatchRoute = lifetime.observe(close) ?: return null
        val unwatchSaved = saved.observeRevocation(close)
        if (unwatchSaved == null) {
          unwatchRoute()
          return null
        }
        return { unwatchRoute(); unwatchSaved() }
      }

      companion object {
        @TargetApi(34)
        fun snapshot(browser: Browser, deliver: (List<RouteLease>) -> Unit) {
          browser.handler.post {
            val observed = browser.observed
            if (observed == null || !browser.routeIsCurrent(observed)) {
              deliver(emptyList())
              return@post
            }
            val owners = browser.store.currentOwners().filter { it.isCurrent }
            browser.updateOwners(owners, observed)
            deliver(browser.session.snapshotPairedCandidates(owners).mapNotNull { candidate ->
              val row = browser.rows[candidate.serviceName]
                ?: browser.rows[HOST_KEY]?.takeIf { it.accepted?.serviceName == candidate.serviceName }
                ?: return@mapNotNull null
              val hit = row.accepted ?: return@mapNotNull null
              val owner = LanDiscoverySeam.matchSaved(hit.tag, owners) ?: return@mapNotNull null
              if (candidate.interfaceIndex != observed.interfaceIndex ||
                !LanBrowseSeam.ownerMatches(candidate, hit.tag, owner, observed.interfaceName, observed.interfaceIndex)
              ) return@mapNotNull null
              row.owned?.let { previous ->
                if (previous.lease.isCurrent() && previous.lease.saved === owner) {
                  return@mapNotNull previous.lease
                }
                previous.lifetime.revoke()
              }
              val lifetime = LanRouteLifetime()
              RouteLease(candidate, browser.connectivity, observed.network, observed.interfaceIndex,
                browser.generation, owner, observed.kind, lifetime).also {
                row.owned = OwnedLease(it, lifetime)
              }
            })
          }
        }
      }
    }

    fun services(): List<LanEnrollment.Service> {
      check(Looper.myLooper() == handler.looper && enrolling)
      val all = rows.values.mapNotNull { it.nearby?.takeIf { service -> service.isCurrent } }
      // The host route and NSD can describe the same Mac; one row per Mac.
      val host = rows[HOST_KEY]?.nearby?.takeIf { it.isCurrent } ?: return all
      return listOf(host) + all.filter { it === host || it.hit.tag != host.hit.tag }
    }

    fun routeLeases(deliver: (List<RouteLease>) -> Unit) {
      if (!supportsAttribution(Build.VERSION.SDK_INT)) {
        handler.post { deliver(emptyList()) }
        return
      }
      store.refreshOwners()
      RouteLease.snapshot(this, deliver)
    }

    fun start(localAccessDenied: () -> Boolean = { false }) {
      if (supportsAttribution(Build.VERSION.SDK_INT)) store.refreshOwners()
      handler.post {
        if (state == State.CLOSED) return@post
        if (!supportsAttribution(Build.VERSION.SDK_INT)) {
          state = State.PLATFORM_UNAVAILABLE
          return@post
        }
        startScoped(localAccessDenied)
      }
    }

    @TargetApi(34)
    private fun startScoped(localAccessDenied: () -> Boolean) {
      retire(State.NETWORK_UNAVAILABLE)
      val network = currentNetwork(connectivity) ?: return
      val route = observe(connectivity, network) ?: return
      if (wifiOnly && route.kind != "wifi") return
      if (!routeIsCurrent(route)) return
      if (localAccessDenied()) {
        state = State.LOCAL_DENIED
        return
      }
      observed = route
      val gen = session.start()
      generation = gen
      seenOwners = store.currentOwners().filter { it.isCurrent }
      val listener = object : NsdManager.DiscoveryListener {
        override fun onDiscoveryStarted(serviceType: String?) = Unit
        override fun onStartDiscoveryFailed(serviceType: String?, errorCode: Int) {
          if (gen == generation) retire(nsdFailure(errorCode))
        }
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
      } catch (_: RuntimeException) {
        return retire(State.PLATFORM_UNAVAILABLE)
      }
      try {
        nsd.discoverServices(LanBrowseSeam.SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, network, executor, listener)
        discovery = listener
        state = State.BROWSING
        injectHostRoute(route)
      } catch (_: SecurityException) {
        retire(State.LOCAL_DENIED)
      } catch (_: RuntimeException) {
        retire(State.PLATFORM_UNAVAILABLE)
      }
    }

    private fun routeIsCurrent(route: ObservedNet): Boolean =
      currentNetwork(connectivity) == route.network && observe(connectivity, route.network) == route &&
        (!wifiOnly || runCatching {
          val link = checkNotNull(connectivity.getLinkProperties(route.network))
          route.kind == "wifi" && link.httpProxy == null &&
            connectivity.getNetworkCapabilities(route.network)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI_AWARE) == false
        }.getOrDefault(false))

    @TargetApi(34)
    private fun networkLost(gen: Int) {
      if (gen == generation) retire(State.NETWORK_UNAVAILABLE)
    }

    @TargetApi(34)
    private fun retire(next: State) {
      generation = 0
      state = next
      waiting.clear()
      registrations.keys().forEach(::unregister)
      rows.values.forEach { row ->
        cancelRetry(row)
        revoke(row)
      }
      rows.clear()
      seenOwners = emptyList()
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
      // Discovery found carries no revision. Loss/found or an attributed
      // service-info change is evidence of replacement; repeated found is not.
      if (key in rows) return
      if (rows.size >= LanBrowseSeam.MAX_PENDING) {
        val evicted = rows.entries.firstOrNull { it.value.parked && it.value.retry == null }?.key
          ?: waiting.lastOrNull { rows[it]?.retryBudget?.isRetry == false }
          ?: return
        lose(evicted)
      }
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

    /**
     * Debug emulator only: one extra enrollment row for the host Mac at
     * 10.0.2.2, an address that is already on-link in the emulator's own
     * 10.0.2.0/24. It goes through the same endpoint normalization, tag
     * shape check, session bookkeeping and enrollment channel as an NSD row;
     * only its discovery is static. Nothing here runs on a real device or in
     * a release build (hostRoute() is null there).
     */
    @TargetApi(34)
    private fun injectHostRoute(route: ObservedNet) {
      val host = hostRoute() ?: return
      val request = ResolveRequest(host.name, LanBrowseSeam.SERVICE_TYPE)
      val resolved = endpoint(request, route).copy(
        hostLiteral = EmulatorHostRoute.HOST,
        port = host.port,
        txtMap = host.txt,
        resolveId = ++nextResolveId,
      )
      val hit = LanBrowseSeam.normalizeEndpoint(resolved)
      val canonical = hit != null && hit.tag.length == 16 &&
        B64u.decode(hit.tag)?.let { it.size == 12 && B64u.encode(it) == hit.tag } == true
      if (hit == null || !canonical) return
      // Enrollment may take any Mac that shows a code; a Saved Mac must be
      // recognized by the exact tag of one current saved owner.
      if (!EnrollmentPolicy.hostRouteAccepted(enrolling, hit.tag, store.currentOwners().filter { it.isCurrent })) return
      if (!session.onFound(generation, endpoint(request, route))) return
      if (!session.onResolved(generation, resolved)) return
      rows[HOST_KEY] = Row(request).also { row ->
        row.accepted = hit
        if (enrolling) {
          row.nearby = LanEnrollment.Service(hit, connectivity, route.network, route.interfaceIndex) {
            routeIsCurrent(route)
          }
        }
      }
    }

    private fun revoke(row: Row) {
      row.nearby?.retire()
      row.nearby = null
      val owned = row.owned
      row.owned = null
      owned?.lifetime?.revoke()
    }

    @TargetApi(34)
    private fun lose(key: String) {
      waiting.remove(key)
      unregister(key)
      rows.remove(key)?.let { row ->
        cancelRetry(row)
        revoke(row)
      }
      observed?.let { session.onLost(generation, key, it.interfaceName) }
    }

    @TargetApi(34)
    private fun updateOwners(owners: List<LanOwner>, route: ObservedNet) {
      if (owners == seenOwners) return
      seenOwners = owners
      for ((key, row) in rows) {
        val hit = row.accepted
        if (hit != null && LanDiscoverySeam.matchSaved(hit.tag, owners) == null) park(key, row, route)
        if (!row.parked) continue
        cancelRetry(row)
        if (owners.isNotEmpty()) {
          row.parked = false
          row.retryBudget.reset()
          waiting.add(key)
        }
      }
      pump()
    }

    @TargetApi(34)
    private fun park(key: String, row: Row, route: ObservedNet) {
      withdraw(row, route)
      row.parked = true
      unregister(key)
    }

    @TargetApi(34)
    private fun parkForRetry(key: String, row: Row, route: ObservedNet, gen: Int) {
      park(key, row, route)
      val delay = row.retryBudget.claim(enrolling || store.currentOwners().any { it.isCurrent }) ?: return
      val retry = object : Runnable {
        override fun run() {
          if (row.retry !== this || gen != generation || rows[key] !== row) return
          row.retry = null
          if (!enrolling && store.currentOwners().none { it.isCurrent }) return
          if (!routeIsCurrent(route)) {
            networkLost(gen)
            return
          }
          row.parked = false
          waiting.add(key)
          pump()
        }
      }
      row.retry = retry
      if (!handler.postDelayed(retry, delay)) row.retry = null
    }

    private fun cancelRetry(row: Row) {
      row.retry?.let(handler::removeCallbacks)
      row.retry = null
    }

    @TargetApi(34)
    private fun pump() {
      val route = observed ?: return
      while (registrations.hasCapacity && waiting.isNotEmpty()) {
        val key = waiting.first()
        waiting.remove(key)
        val row = rows[key] ?: continue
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
            if (nsdFailure(errorCode) == State.LOCAL_DENIED) {
              cancelExpiry(row)
              return retire(State.LOCAL_DENIED)
            }
            parkForRetry(key, row, route, gen)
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
          val hit = resolved?.let(LanBrowseSeam::normalizeEndpoint)?.takeIf { candidate ->
            !wifiOnly || (candidate.interfaceKind == "wifi" && candidate.tag.length == 16 &&
              B64u.decode(candidate.tag)?.let { it.size == 12 && B64u.encode(it) == candidate.tag } == true)
          }
          val saved = store.currentOwners().filter { it.isCurrent }
          val match = hit?.let { LanDiscoverySeam.matchSaved(it.tag, saved) }
          if (resolved == null || hit == null || (!enrolling && match == null) || !session.onResolved(gen, resolved)) {
            // A complete unrelated hit need not consume a second lookup.
            // A formerly matched or incomplete hit gets one fresh attempt.
            if (hit == null || match != null || row.accepted != null) parkForRetry(key, row, route, gen)
            else park(key, row, route)
            pump()
            return
          }
          cancelExpiry(row)
          row.retryBudget.reset()
          if (row.accepted != hit || enrolling) revoke(row)
          if (enrolling) {
            row.nearby = LanEnrollment.Service(hit, connectivity, route.network, route.interfaceIndex) {
              routeIsCurrent(route)
            }
          }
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
      } catch (_: SecurityException) {
        registrations.finish(key, callback)
        return retire(State.LOCAL_DENIED)
      } catch (_: RuntimeException) {
        registrations.finish(key, callback)
        return parkForRetry(key, row, route, gen)
      }
      row.expiry = Runnable {
        if (gen == generation && registrations.owns(key, callback)) {
          parkForRetry(key, row, route, gen)
          pump()
        }
      }.also { handler.postDelayed(it, row.retryBudget.timeoutMillis) }
    }

    private fun cancelExpiry(row: Row) {
      row.expiry?.let(handler::removeCallbacks)
      row.expiry = null
    }

    private fun withdraw(row: Row, route: ObservedNet) {
      revoke(row)
      row.accepted = null
      session.onFound(generation, endpoint(row.request, route))
    }

    @TargetApi(34)
    private fun unregister(key: String) {
      rows[key]?.let(::cancelExpiry)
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
}

internal class LanNsdRetryBudget {
  private var failures = 0
  val isRetry get() = failures > 0

  val timeoutMillis: Long get() = if (isRetry) 10_000 else 5_000

  /** Backoff 1 s, 2 s, 4 s, then 8 s for as long as the row stays announced. */
  fun claim(canRetry: Boolean): Long? {
    if (!canRetry) return null
    val delay = 1_000L shl failures.coerceAtMost(3)
    failures++
    return delay
  }

  fun reset() { failures = 0 }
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
