package expo.modules.appsharenetwork

/**
 * AppShare 0.7 native LAN browse/resolve seam, R1/3: bounded, cancelable,
 * inert adapter over the platform NSD callbacks.
 *
 * No live NSD browsing, resolving, sockets, dialing, or route activation on
 * this machine. This file is pure Kotlin over caller-supplied synthetic
 * events; the future live layer will feed it from NsdManager and must keep
 * every check below. Pins, fingerprints, and recognition keys never cross to
 * JS; TXT/name/address prove nothing until the later verified pin/ALPN/hello
 * dial re-reads the saved record, pins its fingerprint on ALPN appshare/1,
 * and sends kind 23 hello first (viewerModes 1, no mirrorAutomaticControl).
 *
 * Ported boundaries from the pinned host 612a9efd (Apache-2.0):
 * - vendor/sill-android/.../Discovery.kt: SERVICE_TYPE "_appshare._tcp" braid
 *   — browse generation, found/lost, single resolve slot on older APIs,
 *   FAILURE_ALREADY_ACTIVE retry, address pick (IPv4 first, then
 *   non-link-local IPv6, then link-local with scoped interface), decimal
 *   TXT-escape unescape, door/tag read.
 * - vendor/sill/Sources/.../RemoteConnector.swift BonjourRoute + resolve():
 *   wifi/wiredEthernet only, local. domain, interface-bound resolve
 *   (if_nametoindex), ForceMulticast, per-route deadline, numeric-only
 *   literals via getnameinfo(NI_NUMERICHOST), checked link literals.
 * - vendor/sill/Sources/.../RemoteDialPolicy.swift: resolveLinkRoutes
 *   timeout 3s, wholeDial 20s, LinkAddressBatch dedup, literal-only dial.
 *
 * Platform lossiness (documented, not fixed here — no platform API exposes
 * the collapsed bytes):
 * - Android NsdManager.ServiceInfo.getAttributes(): Map<String, ByteArray?>.
 *   Identical duplicate wire keys ("r" twice) collapse before this seam ever
 *   sees them; whichever value the stack keeps is the value that gets
 *   tag-checked (fails closed on mismatch). Case-variant duplicates ("r" vs
 *   "R") both survive in the Map as distinct keys on current Android, so the
 *   seam still rejects the row as ambiguous. A future live layer MUST NOT
 *   pre-fold TXT keys case-insensitively (e.g. TreeMap<String, ...>
 *   with CASE_INSENSITIVE_ORDER): that would hide the r/R ambiguity the
 *   selector rejects. Keep occurrence counts where the platform exposes them
 *   (API 34+ ServiceInfoCallback onServiceUpdated) and reject ambiguity
 *   where detectable.
 * - iOS NWTXTRecord / DNSService TXT: same shape — a dictionary collapses
 *   identical wire keys; case-variant r/R pairs stay visible and reject.
 *   First-wins on the wire per RFC 6763 6.4; the seam never assumes which
 *   copy survived.
 *
 * API floor / wait / tag limits (real platform behavior, offline here):
 * - Android floor: discoverServices + ResolveListener since API 16;
 *   registerServiceInfoCallback + hostAddresses + scopedInterface since
 *   API 34. Below 34 there is one resolve slot: the bridge serializes
 *   resolves, and FAILURE_ALREADY_ACTIVE retries once after 250 ms. The
 *   minSdk of this module pins the floor; the pure-JVM lane here compiles
 *   without android.net.nsd on purpose.
 * - Apple floor: Network.framework NWBrowser/NWConnection needs iOS 12+;
 *   this pod targets iOS 17. The reference resolve path uses DNSServiceResolve
 *   + DNSServiceGetAddrInfo with ForceMulticast on the advertising interface
 *   index, polled to a per-route deadline (3 s batch in resolveLinkRoutes,
 *   20 s whole dial, 1 s stagger). TXT via NWTXTRecord is lossy as above.
 * - Tag: 12-byte recognition tag (6-byte nonce || 6-byte HMAC, base64url).
 *   Replayable hint, changes at each Mac registration. Never authentication.
 * - Zone proof: a link-local numeric is meaningless without its scope. This
 *   seam requires the observed interface name (non-empty) and binds the zone
 *   to it; an absent zone is materialized from the observed interface. No
 *   stand-in interface is ever chosen: a missing/unknown interface rejects
 *   the endpoint. On-link egress is still unproven here — the future dial
 *   must bind the socket to the reporting interface/network
 *   (Android: Network.bindSocket / requiredInterface; Apple: NWInterface
 *   + bound NWConnection) and verify the path before reporting "nearby".
 *
 * Ownership: this file + LanDiscoverySeam (+ tests) only. No edits to
 * NetworkRuntime, SessionDialer, paired storage, Mirror socket, JS, or app
 * config. Result types are native-only (never returned to JS).
 */

/** Observed interface/network identity. Empty name or unknown kind rejects. */
data class LanInterfaceIdentity(
  val name: String,
  /** "wifi" or "wiredEthernet" — the only kinds that can carry a LAN route. */
  val kind: String,
  /** Android Network handle / iOS if_index when the caller knows it; proof only. */
  val networkId: Long? = null,
  val interfaceIndex: Int? = null,
)

/** One raw TXT entry as the platform delivered it (case preserved). */
data class LanTxtEntry(
  val key: String,
  /** "" models a bare/valueless p as NsdManager/NWTXTRecord surface it. */
  val value: String,
)

/** A resolved numeric endpoint with its observed interface (no trust yet). */
data class LanResolvedEndpoint(
  val serviceName: String,
  /** Numeric literal, no brackets; link-local keeps "%iface" after normalize. */
  val hostLiteral: String,
  val port: Int,
  val iface: LanInterfaceIdentity,
  val txtEntries: List<LanTxtEntry> = emptyList(),
  /** Lossy platform Map path (attributes dictionary). Kept for compat; the
   *  raw entry list above is authoritative when both are present. */
  val txtMap: Map<String, String> = emptyMap(),
)

/** A normalized browse hit: canonical hint + observed interface + TXT hint. */
data class LanBrowseHit(
  val serviceName: String,
  /** Canonical scoped literal (IPv6 compressed lowercase). */
  val hostHint: String,
  val port: Int,
  val interfaceName: String,
  val interfaceKind: String,
  val door: LanDoor,
  val tag: String,
)

/** Minimal native-only target for the later saved-pin recheck + bound dial.
 *  No pin, no key, no fallback: plain doors, names, and embedded peer IDs
 *  never validate here. */
data class LanBoundDialTarget(
  val macID: String,
  val nodeID: String?,
  val name: String,
  val serviceName: String,
  val hostHint: String,
  val port: Int,
  val interfaceName: String,
  val interfaceKind: String,
  val door: LanDoor,
  /** Preserved local route marker: the future dial binds to interfaceName
   *  and proves on-link egress; it never falls back to plain/name/embedded. */
  val route: String = "local",
)

object LanBrowseSeam {
  const val SERVICE_TYPE = LanDiscoverySeam.SERVICE_TYPE
  const val SESSION_ALPN = LanDiscoverySeam.SESSION_ALPN
  const val MAX_ENDPOINTS = LanDiscoverySeam.MAX_CANDIDATES

  /** Resolve batch budget the reference dial honors (RemoteDialPolicy). */
  const val RESOLVE_TIMEOUT_SECONDS = 3.0
  /** Whole-dial budget the reference dial honors. */
  const val WHOLE_DIAL_SECONDS = 20.0
  /** Android pre-34 resolve retry after FAILURE_ALREADY_ACTIVE. */
  const val RESOLVE_RETRY_MILLIS = 250L

  fun isWifiOrWired(kind: String): Boolean =
    kind == "wifi" || kind == "wiredEthernet"

  /** Door over a raw entry list: preserves occurrence counts, so a case-
   *  variant p/P pair rejects even when the platform Map would keep both
   *  keys visible. NUL in any key/value rejects. */
  fun doorFromEntries(entries: List<LanTxtEntry>): LanDoor? {
    if (entries.any { LanDiscoverySeam.hasNul(it.key) || LanDiscoverySeam.hasNul(it.value) }) return null
    val values = entries.filter { it.key.lowercase() == "p" }.map { it.value }
    if (values.size > 1) return null
    val value = values.firstOrNull() ?: return LanDoor.PLAIN
    return if (value == "0") LanDoor.OPEN else LanDoor.PAIRING_REQUIRED
  }

  /** Tag over a raw entry list (same ambiguity/NUL rules as door). */
  fun tagFromEntries(entries: List<LanTxtEntry>): String? {
    if (entries.any { LanDiscoverySeam.hasNul(it.key) || LanDiscoverySeam.hasNul(it.value) }) return null
    val values = entries.filter { it.key.lowercase() == "r" }.map { it.value }
    if (values.size != 1 || values[0].isEmpty()) return null
    return values[0]
  }

  /** Effective door/tag: raw entries win when present (occurrence-count
   *  path); otherwise the lossy Map path. Documents which ingress applied. */
  fun doorFor(endpoint: LanResolvedEndpoint): LanDoor? =
    if (endpoint.txtEntries.isNotEmpty()) doorFromEntries(endpoint.txtEntries)
    else LanDiscoverySeam.door(endpoint.txtMap)

  fun tagFor(endpoint: LanResolvedEndpoint): String? =
    if (endpoint.txtEntries.isNotEmpty()) tagFromEntries(endpoint.txtEntries)
    else LanDiscoverySeam.tag(endpoint.txtMap)

  /**
   * Numeric address pick from one resolved service, mirroring Discovery.kt:
   * IPv4 first, then non-link-local IPv6, then link-local IPv6 with its
   * scoped interface. Names never pass; resolution never runs. Returns the
   * literal to feed normalize (link-local keeps/adds "%iface" there).
   */
  fun pickNumericHost(candidates: List<String>): String? {
    for (raw in candidates) {
      val bare = raw.substringBefore("%")
      if (LanDiscoverySeam.parseIPv4(bare) != null) return raw
    }
    for (raw in candidates) {
      val bare = raw.substringBefore("%")
      if (!bare.contains(":")) continue
      val parsed = LanDiscoverySeam.parseIPv6Strict(bare) ?: continue
      val link = parsed.size == 16 && parsed[0] == 0xfe.toByte() && (parsed[1].toInt() and 0xC0) == 0x80
      if (!link) return raw
    }
    for (raw in candidates) {
      val bare = raw.substringBefore("%")
      if (!bare.contains(":")) continue
      if (LanDiscoverySeam.parseIPv6Strict(bare) != null) return raw
    }
    return null
  }

  /** Normalize one resolved endpoint: exact service/domain, numeric literal,
   *  observed wifi/wired interface (no stand-in), valid port, non-plain door,
   *  single tag. Returns the inert browse hit; matching to saved records
   *  stays in LanDiscoverySeam.select / matchSaved. */
  fun normalizeEndpoint(
    endpoint: LanResolvedEndpoint,
    serviceType: String = SERVICE_TYPE,
    domain: String = "local.",
  ): LanBrowseHit? {
    if (LanDiscoverySeam.hasNul(endpoint.serviceName) ||
      LanDiscoverySeam.hasNul(endpoint.hostLiteral) ||
      LanDiscoverySeam.hasNul(endpoint.iface.name)) return null
    if (endpoint.serviceName.isEmpty()) return null
    if (serviceType != SERVICE_TYPE) return null
    val d = domain.lowercase()
    if (d != "local." && d != "local") return null
    if (!isWifiOrWired(endpoint.iface.kind) || endpoint.iface.name.isEmpty()) return null
    if (endpoint.port !in 1..65535) return null
    if (endpoint.hostLiteral.isEmpty()) return null
    val normalized = LanDiscoverySeam.normalizedLinkLiteral(
      endpoint.hostLiteral, endpoint.iface.name, allowLoopback = false,
    ) ?: return null
    val door = doorFor(endpoint) ?: return null
    if (door == LanDoor.PLAIN) return null
    val tag = tagFor(endpoint) ?: return null
    return LanBrowseHit(
      serviceName = endpoint.serviceName,
      hostHint = normalized,
      port = endpoint.port,
      interfaceName = endpoint.iface.name,
      interfaceKind = endpoint.iface.kind,
      door = door,
      tag = tag,
    )
  }

  /** Bind one browse hit to exactly one complete saved record. Re-reads the
   *  saved list at dial time (caller passes the current store snapshot);
   *  the advertisement never supplies the pin. Null on zero/ambiguous
   *  matches, damaged records, or blank names. */
  fun bindToSaved(hit: LanBrowseHit, saved: List<sill.protocol.PairedMac>): LanBoundDialTarget? {
    val match = LanDiscoverySeam.matchSaved(hit.tag, saved) ?: return null
    return LanBoundDialTarget(
      macID = match.macID,
      nodeID = match.nodeID,
      name = match.name,
      serviceName = hit.serviceName,
      hostHint = hit.hostHint,
      port = hit.port,
      interfaceName = hit.interfaceName,
      interfaceKind = hit.interfaceKind,
      door = hit.door,
    )
  }

  /**
   * Bounded, cancelable browse session over synthetic events. No NSD calls:
   * the future live layer feeds found/lost/resolved and honors close().
   * Generation retires stale callbacks; close() drops everything after it.
   * At most MAX_ENDPOINTS normalized hits are kept; repeats collapse on the
   * canonical dial key (serviceName stays presentation-only).
   */
  class BrowseSession(val maxEndpoints: Int = MAX_ENDPOINTS) {
    private var generation: Int = 0
    private var closed: Boolean = false
    private val endpoints = LinkedHashMap<String, LanResolvedEndpoint>()
    private val seenKeys = HashSet<String>()

    fun generation(): Int = generation

    fun isClosed(): Boolean = closed

    /** Start (or restart) browsing: retires prior callbacks, clears state. */
    fun start(): Int {
      generation++
      endpoints.clear()
      seenKeys.clear()
      closed = false
      return generation
    }

    /** A fresh search retires callbacks from the old browser. */
    fun restart(): Int = start()

    /** Stop discovery. Later callbacks for any generation do nothing. */
    fun close() {
      closed = true
      endpoints.clear()
      seenKeys.clear()
    }

    fun cancel() = close()

    fun onFound(gen: Int, endpoint: LanResolvedEndpoint): Boolean {
      if (closed || gen != generation) return false
      if (endpoint.serviceName.isEmpty()) return false
      endpoints[endpoint.serviceName] = endpoint
      return true
    }

    fun onLost(gen: Int, serviceName: String): Boolean {
      if (closed || gen != generation) return false
      return endpoints.remove(serviceName) != null
    }

    fun onResolved(gen: Int, endpoint: LanResolvedEndpoint): Boolean {
      if (closed || gen != generation) return false
      if (endpoint.serviceName.isEmpty()) return false
      endpoints[endpoint.serviceName] = endpoint
      return true
    }

    /** Current normalized hits, bounded, deduped on canonical dial key. */
    fun snapshotHits(): List<LanBrowseHit> {
      if (closed) return emptyList()
      val out = ArrayList<LanBrowseHit>()
      seenKeys.clear()
      for (endpoint in endpoints.values) {
        if (out.size >= maxEndpoints) break
        val hit = normalizeEndpoint(endpoint) ?: continue
        val key = "${hit.hostHint.lowercase()}|${hit.port}|${hit.interfaceName}"
        if (!seenKeys.add(key)) continue
        out.add(hit)
      }
      return out
    }

    fun pendingCount(): Int = endpoints.size
  }
}
