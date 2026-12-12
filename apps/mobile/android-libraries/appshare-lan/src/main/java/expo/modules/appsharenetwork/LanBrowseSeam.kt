package expo.modules.appsharenetwork

/**
 * AppShare 0.7 native LAN browse/resolve seam, R2/3: bounded, cancelable,
 * inert adapter over the platform NSD callbacks.
 *
 * No live NSD browsing, resolving, sockets, dialing, or route activation on
 * this machine. This file is pure Kotlin over caller-supplied synthetic
 * events; the thin platform adapter (AndroidLanBrowse.kt) feeds it from
 * NsdManager and must keep every check below. Pins, fingerprints, and
 * recognition keys never cross to JS; TXT/name/address prove nothing until
 * the later verified pin/ALPN/hello dial re-reads the exact saved record,
 * pins its fingerprint on ALPN appshare/1, binds the socket to the observed
 * network, proves on-link egress, and sends kind 23 hello first
 * (viewerModes 1, no mirrorAutomaticControl). Trust/pin checks below are
 * the downstream seam's duty (pinned LAN TLS writer: LanAuthenticatedSession
 * / AndroidLanSession take LANMatchedCandidate plus the exact LanOwner with
 * readSaved() recheck); this file only produces inert candidate evidence and
 * never converts labels to authority.
 *
 * Ported boundaries from the pinned host 612a9efd (Apache-2.0):
 * - vendor/sill-android/.../Discovery.kt: SERVICE_TYPE "_appshare._tcp"
 *   braid — browse generation, found/lost, single resolve slot on older
 *   APIs, FAILURE_ALREADY_ACTIVE retry, address pick (IPv4 first, then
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
 * - Raw TXT provenance: txtEntries == null means the platform exposed no
 *   raw record (unavailable: the lossy txtMap fallback applies).
 *   txtEntries == [] means the platform delivered an authoritative empty
 *   record (no TXT bytes at all: reads plain door, never a candidate — the
 *   map beside it is ignored). The two states are distinct and tested.
 *
 * API floor / wait / tag limits (real platform behavior, offline here):
 * - Android floor: discoverServices + ResolveListener since API 16;
 *   registerServiceInfoCallback + hostAddresses + scopedInterface since
 *   API 34. Below 34 there is one resolve slot: the bridge serializes
 *   resolves, and FAILURE_ALREADY_ACTIVE retries once after 250 ms. The
 *   minSdk of this module pins the floor; the pure-JVM lane here compiles
 *   without android.net.nsd on purpose (see AndroidLanBrowse.kt, which is
 *   typechecked against android-36 stubs and never runs on the JVM).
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
 *   the endpoint, and the production adapter reports the row unavailable
 *   when it cannot prove scope. On-link egress is still unproven here — the
 *   downstream dial binds the socket to the observed network/interface and
 *   verifies the path before reporting "nearby".
 *
 * Ownership: this file + AndroidLanBrowse.kt + LanDiscoverySeam (+ tests)
 * only. No edits to NetworkRuntime, SessionDialer, paired storage, Mirror
 * socket, the pinned TLS writer's files, JS, or app config. Result types are
 * native-only (never returned to JS). Callbacks must be serialized by the
 * caller (single executor/queue); the session itself is not thread-safe.
 */

/** Observed interface/network identity. Empty name or unknown kind rejects. */
internal data class LanInterfaceIdentity(
  val name: String,
  /** "wifi" or "wiredEthernet" — the only kinds that can carry a LAN route. */
  val kind: String,
  /** Android Network handle (see AndroidLanBrowse) when the caller knows it. */
  val networkId: Long? = null,
  /** OS interface index (if_nametoindex / NetworkInterface.getIndex()). */
  val interfaceIndex: Int? = null,
)

/** One raw TXT entry as the platform delivered it (case preserved). */
internal data class LanTxtEntry(
  val key: String,
  /** "" models a bare/valueless p as NsdManager/NWTXTRecord surface it. */
  val value: String,
)

/**
 * A resolved numeric endpoint with its observed interface (no trust yet).
 * serviceType/domain are the OBSERVED advertised values, checked verbatim —
 * never defaulted by the caller. found-only rows carry an empty hostLiteral
 * and port 0 with resolveId 0; they stay pending until a resolve refreshes
 * them and never normalize.
 */
internal data class LanResolvedEndpoint(
  val serviceName: String,
  /** OBSERVED service type, verbatim from the platform discovery result.
   *  No default: a caller-supplied constant would make the check vacuous. */
  val serviceType: String,
  /** OBSERVED domain where the platform reports one. Android NsdManager
   *  exposes no domain (mDNS-implicit "local."); pass "local." there and
   *  see the header note. No default: callers state what was observed. */
  val domain: String,
  /** Numeric literal, no brackets; link-local keeps "%iface" after normalize. */
  val hostLiteral: String,
  val port: Int,
  val iface: LanInterfaceIdentity,
  /**
   * Raw TXT entries (case preserved, occurrence-counted), or null when the
   * platform exposed no raw record. An empty list is an authoritative empty
   * record, NOT a fallback to txtMap.
   */
  val txtEntries: List<LanTxtEntry>? = null,
  /** Lossy platform Map path (attributes dictionary); used only when
   *  txtEntries == null. */
  val txtMap: Map<String, String> = emptyMap(),
  /** Per-service/interface resolve token, assigned by the session's driver:
   *  0 for found-only rows, strictly increasing per key afterwards. */
  val resolveId: Long = 0,
)

/** A normalized browse hit: canonical hint + observed interface + TXT hint. */
internal data class LanBrowseHit(
  val serviceName: String,
  /** Canonical scoped literal (IPv6 compressed lowercase). */
  val hostHint: String,
  val port: Int,
  val interfaceName: String,
  val interfaceKind: String,
  val door: LanDoor,
  val tag: String,
)

internal object LanBrowseSeam {
  const val SERVICE_TYPE = LanDiscoverySeam.SERVICE_TYPE
  const val SESSION_ALPN = LanDiscoverySeam.SESSION_ALPN
  const val MAX_ENDPOINTS = LanDiscoverySeam.MAX_CANDIDATES

  /** Ingress bound: at most this many pending rows are retained; the oldest
   *  key is evicted first. Invalid rows count: bounding runs at ingress,
   *  before normalization. */
  const val MAX_PENDING = 64

  /** Tombstone bound: retained lost-key state stays bounded under churn. */
  const val MAX_TOMBSTONES = MAX_PENDING * 2

  /** Resolve batch budget the reference dial honors (RemoteDialPolicy). */
  const val RESOLVE_TIMEOUT_SECONDS = 3.0
  /** Whole-dial budget the reference dial honors. */
  const val WHOLE_DIAL_SECONDS = 20.0
  /** Android pre-34 resolve retry after FAILURE_ALREADY_ACTIVE. */
  const val RESOLVE_RETRY_MILLIS = 250L

  fun isWifiOrWired(kind: String): Boolean =
    kind == "wifi" || kind == "wiredEthernet"

  /**
   * Whether a platform-reported DNS-SD service type denotes
   * "_appshare._tcp", tolerating the presentation variants stacks use
   * (leading/trailing dots, case). The OBSERVED string stays on the
   * endpoint for evidence; only this predicate decides the match.
   */
  fun isOurServiceType(reported: String): Boolean {
    if (LanDiscoverySeam.hasNul(reported)) return false
    val trimmed = reported.trim().trim('.')
    if (trimmed.isEmpty() || trimmed.length > 64) return false
    return trimmed.lowercase() == SERVICE_TYPE
  }

  /**
   * Pure transport-kind core, unit-testable off device: exactly one of
   * Wi-Fi/Ethernet, no VPN, no cellular, and the platform's not-VPN
   * capability. The thin adapter feeds these booleans from live
   * NetworkCapabilities; this function owns the truth table.
   */
  fun interfaceKindOf(
    wifi: Boolean,
    ethernet: Boolean,
    vpn: Boolean,
    cellular: Boolean,
    notVpn: Boolean,
  ): String? {
    if (wifi == ethernet) return null
    if (vpn || cellular || !notVpn) return null
    return if (wifi) "wifi" else "wiredEthernet"
  }

  /**
   * Whether a dial candidate, its hint tag, and one exact saved record may
   * be bound to an observed interface for the downstream opener: the
   * candidate names the observed interface, its door is not plain, its
   * macID/nodeID equal the saved record's, and the tag re-matches that
   * exact saved record (complete: 32 B fingerprint + key, derived macID).
   * Freshness (readSaved recheck), pin comparison, and on-link egress stay
   * with the opener at dial time — this predicate never authorizes a dial.
   */
  fun ownerMatches(
    candidate: LanMatchedCandidate,
    tag: String,
    saved: LanOwner,
    interfaceName: String,
    interfaceIndex: Int? = null,
  ): Boolean {
    if (candidate.interfaceName != interfaceName || interfaceName.isEmpty()) return false
    if (candidate.door == LanDoor.PLAIN) return false
    if (candidate.macID != saved.macID) return false
    if (candidate.nodeID != saved.nodeID) return false
    if (tag.isEmpty() || LanDiscoverySeam.hasNul(tag)) return false
    val bindIndex = interfaceIndex
    if (candidate.interfaceIndex != null && bindIndex != null &&
      candidate.interfaceIndex != bindIndex
    ) return false
    return LanDiscoverySeam.matchSaved(tag, listOf(saved))?.macID == saved.macID
  }

  /** Door over a raw entry list: preserves occurrence counts, so a case-
   *  variant p/P pair rejects even when the platform Map would keep both
   *  keys visible. NUL in any key/value rejects. An empty list is an
   *  authoritative empty record and reads plain (never a candidate). */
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

  /**
   * Effective door: the raw entry list wins whenever the platform exposed
   * it. A present-but-rejected raw record (NUL, ambiguity, empty) NEVER
   * falls back to the Map — rejection is authoritative. The lossy Map
   * applies only when raw TXT is unavailable (null), and a lossy Map can
   * never establish wire uniqueness (documented, not fixed here).
   */
  fun doorFor(endpoint: LanResolvedEndpoint): LanDoor? {
    val raw = endpoint.txtEntries
    if (raw != null) return doorFromEntries(raw)
    return LanDiscoverySeam.door(endpoint.txtMap)
  }

  fun tagFor(endpoint: LanResolvedEndpoint): String? {
    val raw = endpoint.txtEntries
    if (raw != null) return tagFromEntries(raw)
    return LanDiscoverySeam.tag(endpoint.txtMap)
  }

  /**
   * Numeric address pick from one resolved service, mirroring Discovery.kt:
   * IPv4 first, then non-link-local IPv6, then link-local IPv6 with its
   * scoped interface. Names, NUL-bearing strings and unparseable literals
   * never win; resolution never runs. Fail-closed: a leading VPN/public
   * literal is skipped only by normalizeFirst below (this pick is
   * order-only; prefer normalizeFirst for the eligible pick).
   */
  fun pickNumericHost(candidates: List<String>): String? {
    for (raw in candidates) {
      if (LanDiscoverySeam.hasNul(raw)) continue
      val bare = raw.substringBefore("%")
      if (LanDiscoverySeam.hasNul(bare)) continue
      if (LanDiscoverySeam.parseIPv4(bare) != null) return raw
    }
    for (raw in candidates) {
      if (LanDiscoverySeam.hasNul(raw)) continue
      val bare = raw.substringBefore("%")
      if (!bare.contains(":")) continue
      val parsed = LanDiscoverySeam.parseIPv6Strict(bare) ?: continue
      val link = parsed.size == 16 && parsed[0] == 0xfe.toByte() && (parsed[1].toInt() and 0xC0) == 0x80
      if (!link) return raw
    }
    for (raw in candidates) {
      if (LanDiscoverySeam.hasNul(raw)) continue
      val bare = raw.substringBefore("%")
      if (!bare.contains(":")) continue
      if (LanDiscoverySeam.parseIPv6Strict(bare) != null) return raw
    }
    return null
  }

  /**
   * Eligible pick: same preference order as pickNumericHost, but only a
   * candidate that fully normalizes on the observed interface wins, so a
   * leading VPN/public literal cannot mask a usable ULA behind it. Returns
   * the winning endpoint (hostLiteral set) with its normalized hit, or null
   * when nothing is eligible.
   */
  fun normalizeFirst(
    hosts: List<String>,
    base: LanResolvedEndpoint,
  ): Pair<LanResolvedEndpoint, LanBrowseHit>? {
    val v4 = ArrayList<String>()
    val v6 = ArrayList<String>()
    val ll = ArrayList<String>()
    for (raw in hosts) {
      if (LanDiscoverySeam.hasNul(raw)) continue
      val bare = raw.substringBefore("%")
      if (LanDiscoverySeam.parseIPv4(bare) != null) { v4.add(raw); continue }
      if (!bare.contains(":")) continue
      val parsed = LanDiscoverySeam.parseIPv6Strict(bare) ?: continue
      val link = parsed.size == 16 && parsed[0] == 0xfe.toByte() && (parsed[1].toInt() and 0xC0) == 0x80
      if (link) ll.add(raw) else v6.add(raw)
    }
    for (raw in v4 + v6 + ll) {
      val test = base.copy(hostLiteral = raw)
      val hit = normalizeEndpoint(test) ?: continue
      return test to hit
    }
    return null
  }

  /**
   * DNS-SD decimal escapes ("\\032" for a space), which some NsdManager
   * versions pass through (612a9efd Discovery.kt unescape, display only:
   * matching keys on the raw name).
   */
  fun unescapeServiceName(name: String): String {
    if ('\\' !in name) return name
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

  /**
   * Normalize one resolved endpoint: the OBSERVED service type/domain must
   * match exactly (serviceType verbatim, domain local./local
   * case-insensitive), plus a numeric literal, an observed wifi/wired
   * interface (no stand-in), a valid port, a non-plain door and a single
   * tag. Returns the inert browse hit; matching to saved records stays in
   * LanDiscoverySeam.matchSaved / snapshotPairedCandidates.
   */
  fun normalizeEndpoint(endpoint: LanResolvedEndpoint): LanBrowseHit? {
    if (LanDiscoverySeam.hasNul(endpoint.serviceName) ||
      LanDiscoverySeam.hasNul(endpoint.serviceType) ||
      LanDiscoverySeam.hasNul(endpoint.domain) ||
      LanDiscoverySeam.hasNul(endpoint.hostLiteral) ||
      LanDiscoverySeam.hasNul(endpoint.iface.name)) return null
    if (endpoint.serviceName.isEmpty()) return null
    if (!isOurServiceType(endpoint.serviceType)) return null
    val d = endpoint.domain.lowercase()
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

  /**
   * Bounded, cancelable browse session over synthetic events. No NSD calls:
   * the thin platform adapter (AndroidLanBrowse) feeds found/lost/resolved
   * and honors close()/onNetworkLoss(). All callbacks must be serialized by
   * the caller (single executor); the session itself is not thread-safe.
   *
   * - Generation + active fence: events carry the generation returned by
   *   start(); generation 0 and any stale generation are rejected, as is
   *   everything after close()/onNetworkLoss() until the next start().
   * - Keys are per service/interface (serviceName + interfaceName): one Mac
   *   seen on Wi-Fi and wired is two rows, and losing one never removes the
   *   survivor (R1 keyed by name alone and could do both).
   * - Lost-service tombstones: onLost records a tombstone per key and drops
   *   the row plus its pending resolve. A delayed resolve for a tombstoned
   *   key in the same generation is rejected (found → lost → late resolve
   *   no longer resurrects the row). A fresh onFound for the key clears the
   *   tombstone (re-announce wins). Tombstones are capped oldest-first.
   * - Resolve IDs: onResolved requires resolveId > 0, strictly greater than
   *   the last accepted resolve for that key, AND a currently tracked row
   *   (found first): resolutions for absent keys are rejected, so an evicted
   *   key's late resolve can never resurrect it. Stale/duplicate resolves
   *   are rejected.
   * - Ingress bound: at most MAX_PENDING rows are retained; the oldest key
   *   is evicted first, before normalization (invalid rows count). Eviction
   *   clears the key's pending resolve and resolve IDs.
   * - close()/cancel() and onNetworkLoss() retire everything: rows,
   *   tombstones, pending resolves and resolve IDs are cleared and the
   *   session goes inactive. The live adapter stops platform listeners and
   *   deadlines alongside and must re-browse (start()) to resume. Carry the
   *   same ownership through dial cancellation downstream.
   * - snapshotHits() is diagnostics only (normalized, deduped, bounded — no
   *   saved match). Dial evidence comes from snapshotPairedCandidates(),
   *   which matches each normalized row against exactly one complete saved
   *   record BEFORE dedup and the 16 paired cap, in deterministic insertion
   *   order (LinkedHashMap). Unmatched rows (junk tags) can never displace
   *   the valid Mac.
   */
  class BrowseSession(val maxEndpoints: Int = MAX_ENDPOINTS) {
    private var generation: Int = 0
    private var active: Boolean = false
    private var closed: Boolean = false
    private val endpoints = LinkedHashMap<String, LanResolvedEndpoint>()
    /** Insertion-ordered lost keys; capped so churn cannot grow state. */
    private val tombstones = LinkedHashSet<String>()
    private val pendingResolves = HashSet<String>()
    /** Per-key resolve clocks; persist across loss within a generation so an
     *  old resolve cannot win after re-announce. Cleared on eviction (with
     *  the row), restart, close, and loss-overflow. Capped oldest-first. */
    private val lastResolveId = LinkedHashMap<String, Long>()

    fun generation(): Int = generation

    fun isActive(): Boolean = active && !closed

    fun isClosed(): Boolean = closed

    /** Whether the key is currently tracked (found, not lost/evicted). */
    fun isTracked(serviceName: String, interfaceName: String): Boolean =
      endpoints.containsKey(keyOf(serviceName, interfaceName))

    private fun keyOf(serviceName: String, interfaceName: String): String =
      "$serviceName\u001F$interfaceName"

    private fun dropKey(key: String) {
      endpoints.remove(key)
      pendingResolves.remove(key)
      lastResolveId.remove(key)
    }

    private fun plantTombstone(key: String) {
      tombstones.remove(key)
      tombstones.add(key)
      while (tombstones.size > MAX_TOMBSTONES) {
        val oldest = tombstones.firstOrNull() ?: break
        tombstones.remove(oldest)
      }
    }

    private fun boundIngress(key: String) {
      if (endpoints.containsKey(key)) return
      while (endpoints.size >= MAX_PENDING) {
        val oldest = endpoints.keys.firstOrNull() ?: break
        dropKey(oldest)
      }
    }

    /** Start (or restart) browsing: retires prior callbacks, clears state. */
    fun start(): Int {
      generation++
      endpoints.clear()
      tombstones.clear()
      pendingResolves.clear()
      lastResolveId.clear()
      active = true
      closed = false
      return generation
    }

    /** A fresh search retires callbacks from the old browser. */
    fun restart(): Int = start()

    /** Stop discovery. Later callbacks for any generation do nothing. */
    fun close() {
      active = false
      closed = true
      endpoints.clear()
      tombstones.clear()
      pendingResolves.clear()
      lastResolveId.clear()
    }

    fun cancel() = close()

    /** Network loss/change: cancel all pending, drop rows and resolve IDs.
     *  The live adapter stops platform listeners/deadlines alongside; a new
     *  start() is required to resume. */
    fun onNetworkLoss() = close()

    fun onFound(gen: Int, endpoint: LanResolvedEndpoint): Boolean {
      if (!isActive() || gen != generation) return false
      if (endpoint.serviceName.isEmpty() || endpoint.iface.name.isEmpty()) return false
      val key = keyOf(endpoint.serviceName, endpoint.iface.name)
      boundIngress(key)
      tombstones.remove(key)
      endpoints[key] = endpoint.copy(resolveId = 0)
      pendingResolves.add(key)
      return true
    }

    fun onLost(gen: Int, serviceName: String, interfaceName: String): Boolean {
      if (!isActive() || gen != generation) return false
      if (serviceName.isEmpty() || interfaceName.isEmpty()) return false
      val key = keyOf(serviceName, interfaceName)
      endpoints.remove(key)
      pendingResolves.remove(key)
      // The resolve clock persists across loss within this generation, so an
      // old resolve cannot win after re-announce (only a strictly newer ID
      // lands). Clocks are bounded below. Tombstone even an unknown row: a
      // late resolve for it must still die.
      while (lastResolveId.size > MAX_TOMBSTONES) {
        lastResolveId.keys.firstOrNull()?.let { lastResolveId.remove(it) }
      }
      plantTombstone(key)
      return true
    }

    fun onResolved(gen: Int, endpoint: LanResolvedEndpoint): Boolean {
      if (!isActive() || gen != generation) return false
      if (endpoint.serviceName.isEmpty() || endpoint.iface.name.isEmpty()) return false
      if (endpoint.resolveId <= 0) return false
      val key = keyOf(endpoint.serviceName, endpoint.iface.name)
      if (key in tombstones) return false
      // No owner was admitted for this key (never found, or evicted): a
      // resolution alone cannot resurrect it.
      if (!endpoints.containsKey(key)) return false
      val last = lastResolveId[key] ?: 0
      if (endpoint.resolveId <= last) return false
      boundIngress(key)
      endpoints[key] = endpoint
      lastResolveId[key] = endpoint.resolveId
      pendingResolves.remove(key)
      return true
    }

    /** Current normalized hits (diagnostics only: no saved match). Bounded,
     *  deduped on the canonical dial key, deterministic insertion order. */
    fun snapshotHits(): List<LanBrowseHit> {
      if (!isActive()) return emptyList()
      val out = ArrayList<LanBrowseHit>()
      val seen = HashSet<String>()
      for (endpoint in endpoints.values) {
        if (out.size >= maxEndpoints) break
        val hit = normalizeEndpoint(endpoint) ?: continue
        val key = "${hit.hostHint.lowercase()}|${hit.port}|${hit.interfaceName}"
        if (!seen.add(key)) continue
        out.add(hit)
      }
      return out
    }

    /**
     * Dial evidence: each normalized row is matched against exactly one
     * complete saved record (LanDiscoverySeam.matchSaved) BEFORE dedup and
     * the 16 paired cap, in deterministic insertion order. Returns the
     * matched LANMatchedCandidate rows; the caller pairs each with its
     * exact saved LanOwner and lets the downstream TLS opener recheck
     * readSaved() + peer/macID + validity + on-link egress at open. No pin
     * is carried here.
     */
    fun snapshotPairedCandidates(saved: List<LanOwner>): List<LanMatchedCandidate> {
      if (!isActive()) return emptyList()
      val out = ArrayList<LanMatchedCandidate>()
      val seen = HashSet<String>()
      for (endpoint in endpoints.values) {
        if (out.size >= maxEndpoints) break
        val hit = normalizeEndpoint(endpoint) ?: continue
        val match = LanDiscoverySeam.matchSaved(hit.tag, saved) ?: continue
        val candidate = LanMatchedCandidate(
          nodeID = match.nodeID,
          macID = match.macID,
          name = match.name,
          serviceName = endpoint.serviceName,
          hostHint = hit.hostHint,
          port = endpoint.port,
          interfaceName = endpoint.iface.name,
          interfaceIndex = endpoint.iface.interfaceIndex,
          door = hit.door,
        )
        val key = listOf(
          candidate.nodeID ?: "", candidate.macID,
          candidate.hostHint.lowercase(), candidate.port.toString(),
          candidate.interfaceName,
        ).joinToString("|")
        if (!seen.add(key)) continue
        out.add(candidate)
      }
      return out
    }

    fun pendingCount(): Int = endpoints.size
  }
}
