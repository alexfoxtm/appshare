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
 * Thin live NSD browse/resolve adapter, R3/3: guarded entry objects over
 * the tested LanBrowseSeam event layer. No caller in this slice: nothing in
 * the module instantiates this object, starts discovery, or opens a socket
 * here. It exists so the wiring round has exact, SDK-checked platform
 * boundaries instead of another claims-only seam.
 *
 * Live mapping (pinned host 612a9efd, Apache-2.0,
 * vendor/sill-android/.../Discovery.kt):
 * - browse: the ACTIVE network is observed at start (actual reported
 *   network, never caller-supplied). API 33+: network-scoped
 *   discoverServices(type, PROTOCOL_DNS_SD, network, executor, listener);
 *   below 33: unscoped discoverServices (as the reference does) plus a
 *   per-resolve active-network stability check (same Network object,
 *   same interface) — weaker proof, documented, with dial-time BoundRoute
 *   re-proof mandatory downstream either way. Unsupported scope is refused
 *   (row dropped / browser unavailable), never faked.
 * - resolve: API 34+ registerServiceInfoCallback + onServiceUpdated
 *   (ServiceInfoCallback); below 34 a single serialized resolve slot with a
 *   BOUNDED retry (at most 2 retries, 250 ms apart, cancellable) on
 *   FAILURE_ALREADY_ACTIVE. Resolve requests carry the ACTUAL discovered
 *   service name + verified service type — never a reconstructed constant.
 * - address: first IPv4, then non-link-local IPv6, then scoped link-local
 *   IPv6 (hostAddresses on 34+, legacy host below; scopedInterface name
 *   appended as "%iface"), via normalizeFirst (full eligibility per
 *   address, so a leading VPN/public literal cannot mask a usable ULA).
 * - TXT: the attributes map is LOSSYNESS-DOCUMENTED, never raw proof:
 *   identical wire keys collapse before getAttributes(); the map is passed
 *   as the map fallback (txtEntries == null) with case preserved. Raw
 *   occurrence truth exists only where the resolving API exposes wire
 *   bytes (iOS DNSService path); case-variant r/R keys both survive as
 *   distinct map keys and still reject via the seam's case-insensitive
 *   scan. The adapter never pre-folds keys case-insensitively.
 * - service name: decimal escapes unescaped for display only via
 *   LanBrowseSeam.unescapeServiceName; matching keys on the raw name.
 * - DNS-SD presentation is validated at ingress: non-empty service name,
 *   serviceType == "_appshare._tcp" verbatim from the DISCOVERED info
 *   (the callback's actual type, not a constant), valid port at resolve.
 *   Domain is mDNS-implicit ("local."); anything else never validates.
 *
 * Observed network proof (never substituted): the adapter observes ONE
 * network — connectivity.activeNetwork at start — and snapshots
 * NetworkCapabilities + LinkProperties per resolve. The interface kind is
 * derived by LanBrowseSeam.interfaceKindOf (exactly one of
 * TRANSPORT_WIFI/ETHERNET, no TRANSPORT_VPN, no TRANSPORT_CELLULAR,
 * NET_CAPABILITY_NOT_VPN present); the name/index come from the
 * LinkProperties + NetworkInterface and must agree with the row or the row
 * is dropped (reported unavailable — no stand-in interface is ever chosen).
 * A NetworkCallback loss/change (owner-driven) calls onConnectivityLost(),
 * which cancels all pending work and retires the session. Dial-time egress
 * re-proof stays with the downstream TLS opener
 * (AndroidLanSession.BoundRoute).
 *
 * Ownership: one owner per actual service/interface and generation. Repeat
 * start() retires the predecessor browser/listeners first; every callback
 * carries its generation and stale callbacks never touch the session nor
 * close a replacement. Loss unregisters the EXACT callback/registration
 * (API 34 onServiceLost unregisters; legacy forgets + cancels the retry).
 * Per-key resolve owners are bounded (64, oldest-first, session mirror) and
 * cancelled on eviction-equivalent loss/close. All session touches happen
 * on the caller-supplied handler; adapter state uses one lock plus a
 * volatile closed flag so a stale callback can die before touching the
 * session.
 *
 * API floor: NsdManager since API 16; Network-scoped discovery since 33;
 * hostAddresses + ServiceInfoCallback since 34. All newer calls are
 * SDK_INT-guarded; the module minSdk is untouched (24 per app config).
 * Callbacks are serialized onto the caller-supplied handler.
 *
 * Ownership of this file only (plus LanBrowseSeam/LanDiscoverySeam). No
 * NetworkRuntime/SessionDialer/paired-storage/JS/Mirror edits, no
 * activation on this machine — construction happens in the wiring round.
 */
object AndroidLanBrowse {
  const val SERVICE_TYPE = LanBrowseSeam.SERVICE_TYPE

  /** Legacy resolve budget: the initial attempt plus ONE 250 ms retry on
   *  FAILURE_ALREADY_ACTIVE (reference parity), cancellable while pending. */
  const val LEGACY_MAX_ATTEMPTS = 2
  const val RESOLVE_RETRY_MILLIS = LanBrowseSeam.RESOLVE_RETRY_MILLIS

  /** One observed network snapshot, or null when scope is unprovable. */
  data class ObservedNet(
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
  fun observe(
    connectivity: ConnectivityManager,
    network: Network,
  ): ObservedNet? {
    try {
      val capabilities = connectivity.getNetworkCapabilities(network) ?: return null
      val kind = LanBrowseSeam.interfaceKindOf(
        wifi = capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI),
        ethernet = capabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET),
        vpn = capabilities.hasTransport(NetworkCapabilities.TRANSPORT_VPN),
        cellular = capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR),
        notVpn = capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN),
      ) ?: return null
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

  /**
   * Whether a discovered/resolved service belongs to the observed network.
   * API 33+ reports NsdServiceInfo.getNetwork(): a non-null report must
   * equal the observed network, or the row is refused (mismatched scope is
   * never relabeled). A null report (below 33, or a stack that withholds
   * it) falls back to the active-network stability check at delivery —
   * weaker, documented, and still gated by the dial-time BoundRoute proof.
   */
  fun networkMatches(info: NsdServiceInfo, observed: Network): Boolean {
    if (Build.VERSION.SDK_INT < 33) return true
    return try {
      val reported = info.network ?: return true
      reported == observed
    } catch (_: Exception) {
      false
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
   * Lossy attributes map as the seam's map fallback (case preserved; values
   * as UTF-8, NUL surfaced for downstream rejection). Null map stays null
   * (unavailable); an empty map becomes an authoritative empty record. This
   * map is NEVER raw proof: identical wire keys already collapsed inside
   * NsdManager.
   */
  fun txtMap(info: NsdServiceInfo): Map<String, String>? {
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
  data class ResolveRequest(val serviceName: String, val serviceType: String)

  fun resolveRequest(discoveredName: String, discoveredType: String): ResolveRequest? {
    if (discoveredName.isEmpty() || LanDiscoverySeam.hasNul(discoveredName)) return null
    if (!LanBrowseSeam.isOurServiceType(discoveredType)) return null
    return ResolveRequest(discoveredName, discoveredType)
  }

  /**
   * Whether a candidate, its hint tag, and one exact saved record may be
   * bound to the observed network for the downstream opener. Pure predicate
   * over strings + the saved record (no Network object needed): interface
   * equality, non-plain door, exact macID/nodeID, tag re-match. The Network
   * object itself travels out-of-band to the dial (the opener binds it);
   * freshness, pin, and egress stay downstream. Never authorizes a dial.
   */
  fun ownerMatches(
    candidate: LanMatchedCandidate,
    tag: String,
    saved: sill.protocol.PairedMac,
    observed: ObservedNet,
  ): Boolean {
    if (candidate.interfaceName != observed.interfaceName) return false
    return LanBrowseSeam.ownerMatches(candidate, tag, saved, observed.interfaceName)
  }

  /**
   * Cancellable handoff owner for T4's verified dial: the exact selected
   * saved record plus the observed OS route (Network handle, interface
   * name/index/kind) at bind time, with a thread-safe current token. The
   * opener rechecks owner.isCurrent() (generation alive, network object
   * identical, interface still observed, readSaved() still equal) plus the
   * full pin and on-link egress before any byte. This object never dials.
   */
  class LanBrowseOwner internal constructor(
    val candidate: LanMatchedCandidate,
    val tag: String,
    val saved: sill.protocol.PairedMac,
    val network: Network,
    val interfaceName: String,
    val interfaceIndex: Int,
    val interfaceKind: String,
    private val isCurrent: () -> Boolean,
  ) {
    /** Revalidate route + generation + owner without touching the network. */
    fun current(): Boolean = try {
      isCurrent()
    } catch (_: Exception) {
      false
    }
  }

  /**
   * Bind one paired candidate to its exact saved record and the observed
   * network. Null unless the pure predicate holds AND the network object is
   * the observed one (identity, not reconstructable from labels). No
   * sockets are opened here; activation belongs to the wiring round.
   */
  fun bindOwner(
    candidate: LanMatchedCandidate,
    tag: String,
    saved: sill.protocol.PairedMac,
    observed: ObservedNet,
    network: Network,
    isCurrent: () -> Boolean,
  ): LanBrowseOwner? {
    if (!ownerMatches(candidate, tag, saved, observed)) return null
    if (!network.equals(observed.network)) return null
    return LanBrowseOwner(candidate, tag, saved, network,
      observed.interfaceName, observed.interfaceIndex, observed.kind, isCurrent)
  }

  /**
   * Live browser: owns one DiscoveryListener per generation plus the
   * resolve machinery, feeding a LanBrowseSeam.BrowseSession. Construct and
   * start only in the wiring round; close() unregisters everything and
   * retires the session, and onConnectivityLost() does the same on network
   * loss/change. All session touches happen on [handler]; adapter
   * bookkeeping is lock-guarded with a volatile closed flag.
   */
  class Browser(
    private val connectivity: ConnectivityManager,
    private val nsd: NsdManager,
    private val session: LanBrowseSeam.BrowseSession,
    private val handler: Handler,
  ) {
    private val lock = Any()
    @Volatile private var closed = false
    private var generation: Int = -1
    private var browser: NsdManager.DiscoveryListener? = null
    private val executor = Executor { handler.post(it) }
    private var api34: Api34Bridge? = null
    private var legacy: LegacyResolver? = null
    private var nextResolveId: Long = 0
    /** Per service/interface resolve owner (bounded, oldest-first). */
    private val owners = LinkedHashMap<String, ResolveRequest>()
    private var activeNetwork: Network? = null

    private fun ownerKey(name: String, iface: String): String = "$name\u001F$iface"

    private fun admitOwner(key: String, request: ResolveRequest) {
      var evicted: String? = null
      synchronized(lock) {
        owners.remove(key)
        owners[key] = request
        while (owners.size > LanBrowseSeam.MAX_PENDING) {
          evicted = owners.keys.firstOrNull()
          owners.remove(evicted)
        }
      }
      // An evicted owner can no longer deliver: unregister its exact
      // platform registration and drop its backlog, so a late callback
      // cannot resurrect it.
      if (evicted != null && evicted != key) {
        api34?.unregisterKey(evicted)
        legacy?.dropKey(evicted)
      }
    }

    private fun forgetOwner(key: String) {
      synchronized(lock) { owners.remove(key) }
    }

    /** Start browsing on a fresh session generation, retiring any
     *  predecessor browser/listeners first. Safe to call repeatedly: the
     *  previous generation's callbacks can never close the replacement. */
    fun start() {
      handler.post {
        retireLocked(reason = "restart")
        val net = try {
          connectivity.activeNetwork
        } catch (_: Exception) {
          null
        }
        if (net == null) {
          // No reported network: stay inactive with zero rows rather than
          // browse on a fabricated scope. The owner retries on network
          // availability.
          return@post
        }
        val observed = observe(connectivity, net)
        if (observed == null) {
          // Scope unprovable (unsupported transports, VPN, missing link
          // properties): report unavailable, do not browse blind.
          return@post
        }
        synchronized(lock) {
          if (closed) return@post
          activeNetwork = net
          val gen = session.start()
          generation = gen
          val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(serviceType: String?) = Unit
            override fun onStartDiscoveryFailed(serviceType: String?, errorCode: Int) {
              handler.post { if (gen == generation) close() }
            }
            override fun onDiscoveryStopped(serviceType: String?) {
              // Normal shutdown also lands here; only the owning
              // generation acts, so a stale browser never closes a
              // replacement.
              handler.post { if (gen == generation) close() }
            }
            override fun onStopDiscoveryFailed(serviceType: String?, errorCode: Int) = Unit
            override fun onServiceFound(info: NsdServiceInfo) {
              handler.post { if (gen == generation) found(gen, info) }
            }
            override fun onServiceLost(info: NsdServiceInfo) {
              handler.post { if (gen == generation) lost(gen, info) }
            }
          }
          browser = listener
          try {
            if (Build.VERSION.SDK_INT >= 33) {
              nsd.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, net, executor, listener)
            } else {
              @Suppress("DEPRECATION")
              nsd.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, listener)
            }
          } catch (_: RuntimeException) {
            handler.post { if (gen == generation) close() }
            return@post
          }
          if (Build.VERSION.SDK_INT >= 34) {
            api34 = Api34Bridge()
          } else {
            legacy = LegacyResolver()
          }
        }
      }
    }

    private fun retireLocked(reason: String) {
      synchronized(lock) {
        try {
          browser?.let { nsd.stopServiceDiscovery(it) }
        } catch (_: RuntimeException) {
        }
        browser = null
        api34?.close()
        api34 = null
        legacy?.close()
        legacy = null
        owners.clear()
        activeNetwork = null
      }
      sessionCloseQuietly()
    }

    private fun sessionCloseQuietly() {
      // Called with generation retired; session clears unconditionally.
      try {
        session.close()
      } catch (_: Exception) {
      }
    }

    private fun observedNow(): ObservedNet? {
      val net = synchronized(lock) { activeNetwork } ?: return null
      return observe(connectivity, net)
    }

    private fun found(gen: Int, info: NsdServiceInfo) {
      if (closed || gen != generation) return
      val rawName = try {
        info.serviceName
      } catch (_: Exception) {
        null
      } ?: return
      // Actual reported type — validated, never defaulted.
      val reportedType = try {
        info.serviceType
      } catch (_: Exception) {
        null
      } ?: return
      val request = resolveRequest(rawName, reportedType) ?: return
      val observed = observedNow() ?: return
      // Attribution at ingress: the discovered service must belong to the
      // observed network (API 33+ reports it; below 33 the stability check
      // at delivery covers, and the dial-time BoundRoute re-proves).
      if (!networkMatches(info, observed.network)) return
      val key = ownerKey(rawName, observed.interfaceName)
      admitOwner(key, request)
      val endpoint = LanResolvedEndpoint(
        serviceName = rawName,
        serviceType = reportedType,
        domain = "local.",
        hostLiteral = "",
        port = 0,
        iface = LanInterfaceIdentity(observed.interfaceName, observed.kind, null, observed.interfaceIndex),
        txtEntries = null,
        resolveId = 0,
      )
      if (session.onFound(gen, endpoint)) {
        resolve(gen, key, request, observed)
      } else {
        forgetOwner(key)
      }
    }

    private fun lost(gen: Int, info: NsdServiceInfo) {
      if (closed || gen != generation) return
      val rawName = try {
        info.serviceName
      } catch (_: Exception) {
        null
      } ?: return
      // Tombstone every interface row we may have announced for this name:
      // the session keys per service/interface, and losing one never
      // removes the survivor — but an unknown-interface loss still unregisters
      // the exact callback/registration by name below.
      val observed = observedNow()
      if (observed != null) {
        val key = ownerKey(rawName, observed.interfaceName)
        forgetOwner(key)
        session.onLost(gen, rawName, observed.interfaceName)
      }
      api34?.forget(rawName)
      legacy?.forget(rawName)
    }

    private fun resolve(gen: Int, key: String, request: ResolveRequest, observed: ObservedNet) {
      if (Build.VERSION.SDK_INT >= 34) {
        api34?.resolve(gen, key, request, observed)
      } else {
        val id = synchronized(lock) { ++nextResolveId }
        legacy?.resolve(gen, key, request, observed, id)
      }
    }

    /** Stop platform listeners/deadlines and retire the session. */
    fun close() {
      closed = true
      handler.post {
        synchronized(lock) {
          try {
            browser?.let { nsd.stopServiceDiscovery(it) }
          } catch (_: RuntimeException) {
          }
          browser = null
          api34?.close()
          api34 = null
          legacy?.close()
          legacy = null
          owners.clear()
          activeNetwork = null
        }
        session.close()
      }
    }

    /** Connectivity loss/change: cancel all pending, retire the session. */
    fun onConnectivityLost() {
      close()
      handler.post { session.onNetworkLoss() }
    }

    private fun deliverResolved(
      gen: Int,
      rawName: String,
      info: NsdServiceInfo,
      observed: ObservedNet,
      resolveId: Long,
    ) {
      if (closed || gen != generation) return
      // Re-verify scope at delivery: same Network object still active, same
      // interface, same kind — else the answer belongs to another scope.
      val rechecked = observedNow() ?: return
      val net = synchronized(lock) { activeNetwork }
      if (net == null || !net.equals(observed.network) || !net.equals(rechecked.network)) return
      if (rechecked.interfaceName != observed.interfaceName ||
        rechecked.interfaceIndex != observed.interfaceIndex ||
        rechecked.kind != observed.kind
      ) return
      // The resolved info must still name the service we asked about, with
      // an observed (normalized-checked) type — never a reconstructed one.
      val resolvedName = try {
        info.serviceName
      } catch (_: Exception) {
        null
      }
      if (resolvedName != rawName) return
      val resolvedType = try {
        info.serviceType
      } catch (_: Exception) {
        null
      } ?: return
      if (!LanBrowseSeam.isOurServiceType(resolvedType)) return
      if (!networkMatches(info, rechecked.network)) return
      // Legacy stacks (below 34) report no platform scope for link-local:
      // refuse bare link-local literals instead of materializing a zone
      // from a weakly-attributed interface. Scoped literals, IPv4 and ULA
      // still flow; API 34+ carries the platform scope on hostAddresses.
      val literals = numericLiterals(info).filter { raw ->
        if (Build.VERSION.SDK_INT >= 34) return@filter true
        if ('%' in raw) return@filter true
        val parsed = LanDiscoverySeam.parseIPv6Strict(raw) ?: return@filter true
        !(parsed.size == 16 && parsed[0] == 0xfe.toByte() && (parsed[1].toInt() and 0xC0) == 0x80)
      }
      val map = txtMap(info) ?: emptyMap()
      // Raw TXT is unavailable on Android (lossy map only) — pass null so
      // the seam uses the map fallback honestly labeled, never as proof.
      val port = try {
        info.port
      } catch (_: Exception) {
        0
      }
      val base = LanResolvedEndpoint(
        serviceName = rawName,
        serviceType = resolvedType,
        domain = "local.",
        hostLiteral = "",
        port = port,
        iface = LanInterfaceIdentity(rechecked.interfaceName, rechecked.kind, null, rechecked.interfaceIndex),
        txtEntries = null,
        txtMap = map,
        resolveId = resolveId,
      )
      // Preference + full eligibility per address (normalizeFirst): a
      // leading VPN/public literal cannot mask a usable ULA behind it.
      val (winner, _) = LanBrowseSeam.normalizeFirst(literals, base) ?: return
      session.onResolved(gen, winner)
    }

    private inner class Api34Bridge {
      private val callbacks = HashMap<String, NsdManager.ServiceInfoCallback>()
      /** Per-registration owner token: a replaced registration's late
       *  delivery dies on identity mismatch, before the session fence. */
      private val regTokens = HashMap<String, Any>()

      fun resolve(
        gen: Int,
        key: String,
        request: ResolveRequest,
        observed: ObservedNet,
      ) {
        if (Build.VERSION.SDK_INT < 34) return
        val info = NsdServiceInfo().apply {
          serviceName = request.serviceName
          serviceType = request.serviceType
        }
        // A live predecessor for this key is unregistered first: blind
        // overwrite would leak the registration.
        synchronized(lock) {
          callbacks.remove(key)?.let { old ->
            try {
              nsd.unregisterServiceInfoCallback(old)
            } catch (_: RuntimeException) {
            }
          }
          regTokens.remove(key)
        }
        val token = Any()
        val callback = object : NsdManager.ServiceInfoCallback {
          override fun onServiceInfoCallbackRegistrationFailed(errorCode: Int) {
            handler.post {
              if (gen != generation) return@post
              callbacks.remove(key)
              forgetOwner(key)
              session.onLost(gen, request.serviceName, observed.interfaceName)
            }
          }

          override fun onServiceUpdated(updated: NsdServiceInfo) {
            handler.post {
              if (gen != generation) return@post
              // Registration token: only the currently registered callback
              // delivers (a replaced registration's late update dies here,
              // before the session tombstone fence).
              val current = synchronized(lock) { regTokens[key] }
              if (current !== token) return@post
              // Stamp at delivery from the fresh monotonic clock: every
              // update (DHCP renewal, new IPv6 address) carries a strictly
              // newer ID than the last accepted one for this key.
              val id = synchronized(lock) { ++nextResolveId }
              deliverResolved(gen, request.serviceName, updated, observed, id)
            }
          }

          override fun onServiceLost() {
            handler.post {
              if (gen != generation) return@post
              // Unregister the EXACT callback: dropping the handle without
              // unregistering would leak the registration.
              val cb = synchronized(lock) {
                regTokens.remove(key)
                callbacks.remove(key)
              }
              if (cb != null) {
                try {
                  nsd.unregisterServiceInfoCallback(cb)
                } catch (_: RuntimeException) {
                }
              }
              forgetOwner(key)
              session.onLost(gen, request.serviceName, observed.interfaceName)
            }
          }

          override fun onServiceInfoCallbackUnregistered() {}
        }
        synchronized(lock) {
          // Bounded owners: evicting the oldest unregisters it first.
          if (!callbacks.containsKey(key) && callbacks.size >= LanBrowseSeam.MAX_PENDING) {
            callbacks.keys.firstOrNull()?.let { oldest ->
              callbacks.remove(oldest)?.let {
                try {
                  nsd.unregisterServiceInfoCallback(it)
                } catch (_: RuntimeException) {
                }
              }
              forgetOwner(oldest)
            }
          }
          callbacks[key] = callback
          regTokens[key] = token
        }
        try {
          nsd.registerServiceInfoCallback(info, executor, callback)
        } catch (_: RuntimeException) {
          synchronized(lock) {
            callbacks.remove(key)
            regTokens.remove(key)
          }
          forgetOwner(key)
          handler.post {
            if (gen != generation) return@post
            session.onLost(gen, request.serviceName, observed.interfaceName)
          }
        }
      }

      /** Unregister one exact registration (eviction path). */
      fun unregisterKey(key: String) {
        val callback = synchronized(lock) {
          regTokens.remove(key)
          callbacks.remove(key)
        } ?: return
        try {
          nsd.unregisterServiceInfoCallback(callback)
        } catch (_: RuntimeException) {
        }
      }

      fun forget(rawName: String) {
        if (Build.VERSION.SDK_INT < 34) return
        val doomed = synchronized(lock) {
          callbacks.keys.filter { it.substringBefore('\u001F') == rawName }
        }
        for (key in doomed) {
          val callback = synchronized(lock) {
            regTokens.remove(key)
            callbacks.remove(key)
          } ?: continue
          try {
            nsd.unregisterServiceInfoCallback(callback)
          } catch (_: RuntimeException) {
          }
          forgetOwner(key)
        }
      }

      fun close() {
        val pending = synchronized(lock) {
          regTokens.clear()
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

    /** One queued legacy resolve (object scope: static context). */
    private data class LegacyJob(val key: String, val request: ResolveRequest, val observed: ObservedNet, val id: Long)

    @Suppress("DEPRECATION")
    private inner class LegacyResolver {
      private val pending = ArrayDeque<LegacyJob>()
      private val retries = HashMap<String, Int>()
      private val retryRunnables = HashMap<String, Runnable>()
      private var resolving = false
      private var inFlight: NsdManager.ResolveListener? = null
      private var inFlightKey: String? = null

      fun resolve(gen: Int, key: String, request: ResolveRequest, observed: ObservedNet, resolveId: Long) {
        synchronized(lock) {
          pending.removeAll { it.key == key }
          pending.addLast(LegacyJob(key, request, observed, resolveId))
          while (pending.size > LanBrowseSeam.MAX_PENDING) {
            pending.removeFirstOrNull()
          }
        }
        next(gen)
      }

      /** Drop one exact backlog entry (eviction path). */
      fun dropKey(key: String) {
        val cancelled: Runnable? = synchronized(lock) {
          pending.removeAll { it.key == key }
          retries.remove(key)
          retryRunnables.remove(key)
        }
        if (cancelled != null) {
          try {
            handler.removeCallbacks(cancelled)
          } catch (_: Exception) {
          }
        }
        stopInFlightIf(key)
      }

      /** Best-effort stop of the in-flight platform resolve for one key.
       *  stopServiceResolution exists since API 33; older stacks cannot
       *  cancel an issued resolve, so the delivery fence (generation +
       *  tombstone + present-row check) drops its late callback instead. */
      private fun stopInFlightIf(key: String?) {
        if (Build.VERSION.SDK_INT < 33) return
        val listener = synchronized(lock) {
          if (key != null && inFlightKey != key) return
          inFlight.also {
            inFlight = null
            inFlightKey = null
          }
        } ?: return
        try {
          nsd.stopServiceResolution(listener)
        } catch (_: RuntimeException) {
        }
      }

      fun forget(rawName: String) {
        val cancelled: List<Runnable> = synchronized(lock) {
          pending.removeAll { it.key.substringBefore('\u001F') == rawName }
          val doomed = retryRunnables.keys.filter { it.substringBefore('\u001F') == rawName }
          doomed.mapNotNull { retryRunnables.remove(it) }
        }
        for (runnable in cancelled) {
          try {
            handler.removeCallbacks(runnable)
          } catch (_: Exception) {
          }
        }
        // Stop an in-flight resolve whose key belongs to this name.
        val flying: String? = synchronized(lock) { inFlightKey }
        if (flying != null && flying.substringBefore('\u001F') == rawName) {
          stopInFlightIf(flying)
          forgetOwner(flying)
        }
      }

      fun close() {
        val cancelled: List<Runnable> = synchronized(lock) {
          pending.clear()
          retries.clear()
          resolving = false
          retryRunnables.values.toList().also { retryRunnables.clear() }
        }
        stopInFlightIf(null)
        for (runnable in cancelled) {
          try {
            handler.removeCallbacks(runnable)
          } catch (_: Exception) {
          }
        }
      }

      private fun next(gen: Int) {
        val job: LegacyJob = synchronized(lock) {
          if (resolving) return
          val head = pending.removeFirstOrNull() ?: return
          resolving = true
          head
        }
        val info = NsdServiceInfo().apply {
          serviceName = job.request.serviceName
          serviceType = job.request.serviceType
        }
        val listener = trackedListener(job, gen)
        synchronized(lock) {
          inFlight = listener
          inFlightKey = job.key
        }
        try {
          nsd.resolveService(info, listener)
        } catch (_: RuntimeException) {
          synchronized(lock) {
            inFlight = null
            inFlightKey = null
            resolving = false
            retries.remove(job.key)
          }
          handler.post {
            if (gen != generation) return@post
            forgetOwner(job.key)
            session.onLost(gen, job.request.serviceName, job.observed.interfaceName)
            next(gen)
          }
        }
      }

      /** Resolve listener tracked as the in-flight owner job, so forget,
       *  close, and eviction can stop exactly this platform call (API 33+).
       *  Every terminal path clears the slot; delivery still honors the
       *  generation + tombstone + present-row fences. */
      private fun trackedListener(job: LegacyJob, gen: Int): NsdManager.ResolveListener {
        return object : NsdManager.ResolveListener {
          private fun settled() {
            synchronized(lock) {
              if (inFlightKey == job.key) {
                inFlight = null
                inFlightKey = null
              }
              resolving = false
            }
          }

          override fun onResolveFailed(serviceInfo: NsdServiceInfo?, errorCode: Int) {
            val attemptsLeft = synchronized(lock) {
              val used = (retries[job.key] ?: 0) + 1
              retries[job.key] = used
              AndroidLanBrowse.LEGACY_MAX_ATTEMPTS - used
            }
            if (errorCode == NsdManager.FAILURE_ALREADY_ACTIVE && attemptsLeft > 0) {
              settled()
              val retry = Runnable {
                synchronized(lock) {
                  retryRunnables.remove(job.key)
                  pending.addLast(job)
                  while (pending.size > LanBrowseSeam.MAX_PENDING) {
                    pending.removeFirstOrNull()
                  }
                }
                next(gen)
              }
              synchronized(lock) {
                // Supersede any older retry for this key (one live
                // timer per owner; re-announce replaces it).
                retryRunnables.remove(job.key)?.let {
                  try {
                    handler.removeCallbacks(it)
                  } catch (_: Exception) {
                  }
                }
                retryRunnables[job.key] = retry
              }
              try {
                handler.postDelayed(retry, RESOLVE_RETRY_MILLIS)
              } catch (_: Exception) {
                synchronized(lock) {
                  retryRunnables.remove(job.key)
                }
                handler.post {
                  if (gen != generation) return@post
                  session.onLost(gen, job.request.serviceName, job.observed.interfaceName)
                  next(gen)
                }
              }
            } else {
              settled()
              synchronized(lock) {
                retries.remove(job.key)
                retryRunnables.remove(job.key)?.let {
                  try {
                    handler.removeCallbacks(it)
                  } catch (_: Exception) {
                  }
                }
              }
              handler.post {
                if (gen != generation) return@post
                forgetOwner(job.key)
                session.onLost(gen, job.request.serviceName, job.observed.interfaceName)
                next(gen)
              }
            }
          }

          override fun onServiceResolved(resolved: NsdServiceInfo) {
            settled()
            synchronized(lock) {
              retries.remove(job.key)
              retryRunnables.remove(job.key)?.let {
                try {
                  handler.removeCallbacks(it)
                } catch (_: Exception) {
                }
              }
            }
            handler.post {
              if (gen != generation) return@post
              deliverResolved(gen, job.request.serviceName, resolved, job.observed, job.id)
              next(gen)
            }
          }
        }
      }
    }
  }
}
