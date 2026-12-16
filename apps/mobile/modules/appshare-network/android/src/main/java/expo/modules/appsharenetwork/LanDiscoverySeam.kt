package expo.modules.appsharenetwork

import sill.protocol.B64u
import sill.protocol.PairedMac
import sill.protocol.RecognitionTag

/**
 * AppShare 0.7 native LAN discovery selector (rounds 2/3 + browse R1/3
 * hardening). Paired-Mac candidate seam only. No live NSD browse/resolve/scan,
 * no sockets, no route activation, no host changes, no fallback to embedded
 * Desktop.
 *
 * Ported pure logic from the pinned Mac at
 * 612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02 (Apache-2.0):
 * - vendor/sill-android/app/src/main/kotlin/sill/android/Discovery.kt
 *   (SERVICE_TYPE "_appshare._tcp", TXT r/p, FoundMac address pick,
 *   recognition-tag match)
 * - vendor/sill-android/app/src/main/kotlin/sill/android/MainActivity.kt
 *   (matchPaired: tag match only, never name/address; nearby route pins the
 *   saved fingerprint)
 * - vendor/sill/Sources/StreamProtocol/Pairing.swift (RecognitionTag tag
 *   shape, HomeDoorTXT p semantics) via sill.protocol.RecognitionTag
 * - vendor/sill/Sources/StreamProtocol/RemoteTLS.swift (trust model:
 *   pin-only verify, ALPN appshare/1; the advertisement proves nothing)
 *
 * Ownership: this file only. It does not edit Android B1
 * (NetworkRuntime/SessionDialer/PairedMacs/PairingCoordinator), W1/session,
 * config/JS/host files. Pure Kotlin over caller-supplied fixtures; the
 * platform NSD layer stays untouched in this round.
 *
 * Contract (exact home/LAN service/door):
 * - Service "_appshare._tcp", domain "local."; TXT "r" (12-byte tag) and "p"
 *   (absent -> plain/test host, never a paired candidate; "0" -> open TLS;
 *   any other present value, including a bare p, -> pairing-required TLS).
 *   TXT keys case-insensitive; a case-variant duplicate (r/R, p/P) is
 *   ambiguous and rejects the advertisement; unrelated keys are ignored.
 * - The advertisement is a HINT only. A candidate exists only when "r"
 *   matches a saved record's 32-byte recognitionKey AND that record is
 *   complete (fingerprint 32B, macID == MacId of the pin, recognitionKey
 *   32B, non-blank name). The later dial pins the saved fingerprint on ALPN
 *   appshare/1 and sends kind 23 hello first; pins/secrets never cross to JS.
 * - Host policy (fixture literals only, strictly DNS-free: no InetAddress,
 *   no NetAddress, no resolver anywhere in this file): private IPv4,
 *   ULA/link-local IPv6; loopback numerics only when allowLoopback (DEBUG
 *   simulator).
 *   Signed/hex/leading-zero/overlong IPv4 forms rejected; malformed IPv6
 *   rejected by a manual strict parser (stray single colons, triple colons
 *   and trailing colons rejected, not filtered). Embedded NUL rejects
 *   everywhere. A zone (%) is rejected on IPv4 and on any non-link-local
 *   IPv6; a link-local literal must scope to the observed interface (present
 *   zone must equal it, absent zone is materialized from it, which must be
 *   non-empty). Never tailnet, never public/external, never "localhost" or
 *   any name. Interface wifi/wired only with a non-empty observed name; port
 *   1..65535. The result carries the normalized (canonical compressed
 *   IPv6, scope-materialized) literal plus the observed interface.
 * - Eligibility on a private/link-local literal observed on wifi/wired is
 *   necessary but not sufficient: a separate next layer must still prove
 *   on-link egress and the pin + ALPN handshake.
 * - Saved-record shape: macID, name, fingerprint 32B, recognitionKey 32B,
 *   optional lastHost/lastPort (only direct hosts persist), optional stable
 *   nodeID. An embedded-paired key (same saved fingerprint) authorizes the
 *   local door too: trust is the pinned key alone, never the route. The
 *   recognition key only selects the row; TLS still verifies the pin.
 * - 0.7 keeps negotiated local Mirror as the objective
 *   (mirror-live-activation receipt, D1(b) home route): viewerModes 1 over
 *   an encrypted, paired local route with a kind 23 hello carrying no
 *   mirrorAutomaticControl. This slice enables no Mirror/Control/picture.
 */

/** One validated server advertisement as observed (fixture in this round). */
data class LanAdvertisement(
  val serviceName: String,
  val serviceType: String = LanDiscoverySeam.SERVICE_TYPE,
  val domain: String = "local.",
  /** Raw TXT keys/values as observed (case preserved; a bare p arrives as ""). */
  val txt: Map<String, String> = emptyMap(),
  /** Numeric literal hint (no brackets, zone after % kept). Empty = none. */
  val hostLiteral: String = "",
  val port: Int = 0,
  val interfaceName: String = "",
  /** "wifi", "wiredEthernet", or anything else the platform reports. */
  val interfaceKind: String = "",
)

/** A bounded candidate for a later verified TLS/ALPN dial. No pin inside. */
data class LanMatchedCandidate(
  val nodeID: String?,
  val macID: String,
  val name: String,
  val serviceName: String,
  /** Normalized scoped literal; on-link egress still unproven (see above). */
  val hostHint: String,
  val port: Int,
  val interfaceName: String,
  /** Observed OS interface index at resolve time (browse path only; null
   *  from the pure selector). T4 compares it again at dial: a renumbered
   *  or replaced interface never matches on the name alone. */
  val interfaceIndex: Int? = null,
  val door: LanDoor,
)

enum class LanDoor { PLAIN, PAIRING_REQUIRED, OPEN }

object LanDiscoverySeam {
  const val SERVICE_TYPE = "_appshare._tcp"
  const val SESSION_ALPN = "appshare/1"
  const val MAX_CANDIDATES = 16

  fun hasNul(s: String): Boolean = '\u0000' in s

  /**
   * All values advertised under a case-insensitive key. More than one entry
   * for r/R or p/P is ambiguous (even with equal values); unrelated keys are
   * never consulted. No last-wins collapsing here. Any key or value holding
   * an embedded NUL makes the whole map suspect (C-string truncation would
   * hide a suffix); callers treat that as ambiguous via door()/tag().
   */
  fun txtValues(txt: Map<String, String>, key: String): List<String> =
    txt.entries.filter { it.key.lowercase() == key }.map { it.value }

  fun hasNulTxt(txt: Map<String, String>): Boolean =
    txt.any { hasNul(it.key) || hasNul(it.value) }

  /** TXT door, or null when p/P is ambiguous or any TXT key/value holds NUL.
   *  Absent p reads plain; "0" reads open; any other present value — including
   *  a bare p ("") — reads pairing-required. */
  fun door(txt: Map<String, String>): LanDoor? {
    if (hasNulTxt(txt)) return null
    val values = txtValues(txt, "p")
    if (values.size > 1) return null
    val value = values.firstOrNull() ?: return LanDoor.PLAIN
    return if (value == "0") LanDoor.OPEN else LanDoor.PAIRING_REQUIRED
  }

  /** The single advertised tag, or null when absent, empty, ambiguous, or
   *  NUL-bearing. */
  fun tag(txt: Map<String, String>): String? {
    if (hasNulTxt(txt)) return null
    val values = txtValues(txt, "r")
    if (values.size != 1 || values[0].isEmpty()) return null
    return values[0]
  }

  fun isWifiOrWired(kind: String): Boolean = kind == "wifi" || kind == "wiredEthernet"

  /** Tailscale shapes: 100.64/10, fd7a:115c:a1e0::/48, .ts.net. Whatever a
   *  record claims, these are never a LAN candidate. Strict, DNS-free. */
  fun isVpnAddress(host: String): Boolean {
    if (hasNul(host)) return false
    val bare = host.substringBefore("%")
    parseIPv4(bare)?.let { v4 ->
      return (v4[0].toInt() and 0xff) == 100 && (v4[1].toInt() and 0xff) and 0xC0 == 64
    }
    if (bare.contains(":")) {
      val raw = parseIPv6Strict(bare) ?: return false
      return raw[0] == 0xfd.toByte() && raw[1] == 0x7a.toByte() && raw[2] == 0x11.toByte() &&
        raw[3] == 0x5c.toByte() && raw[4] == 0xa1.toByte() && raw[5] == 0xe0.toByte()
    }
    val lower = bare.lowercase()
    return lower == "ts.net" || lower.endsWith(".ts.net") || lower.endsWith(".ts.net.")
  }

  private fun splitZone(host: String): Pair<String, String?>? {
    if (host.isEmpty() || hasNul(host)) return null
    val parts = host.split('%')
    if (parts.size > 2 || parts[0].isEmpty()) return null
    if (parts.size == 2 && parts[1].isEmpty()) return null
    return if (parts.size == 2) parts[0] to parts[1] else parts[0] to null
  }

  private fun isLinkLocal(raw: ByteArray): Boolean =
    raw.size == 16 && raw[0] == 0xfe.toByte() && (raw[1].toInt() and 0xC0) == 0x80

  private fun isUniqueLocal(raw: ByteArray): Boolean =
    raw.size == 16 && (raw[0].toInt() and 0xFE) == 0xFC

  private fun isLoopbackV6(raw: ByteArray): Boolean =
    raw.size == 16 && raw.slice(0..14).all { it == 0.toByte() } && raw[15] == 1.toByte()

  private fun isPrivateIPv4(v4: ByteArray, allowLoopback: Boolean): Boolean {
    val b0 = v4[0].toInt() and 0xff
    val b1 = v4[1].toInt() and 0xff
    return b0 == 10 ||
      (b0 == 172 && b1 and 0xf0 == 16) ||
      (b0 == 192 && b1 == 168) ||
      (b0 == 169 && b1 == 254) ||
      (allowLoopback && b0 == 127)
  }

  /**
   * Canonical IPv6 text from 16 address bytes: lowercase hex, longest run of
   * zero 16-bit groups (>= 2) compressed to "::" (first run wins), single
   * zero groups left uncompressed. "::" itself never reaches here (rejected
   * as unspecified). Two spellings of one address ("fd00:0:0:0:0:0:0:5" vs
   * "fd00::5") canonicalize identically, so dedup keys stay stable.
   */
  fun canonicalIPv6(raw: ByteArray): String {
    require(raw.size == 16)
    val groups = IntArray(8) { ((raw[2 * it].toInt() and 0xff) shl 8) or (raw[2 * it + 1].toInt() and 0xff) }
    var bestStart = -1
    var bestLen = 0
    var curStart = -1
    var curLen = 0
    for (i in 0..8) {
      val zero = i < 8 && groups[i] == 0
      if (zero) {
        if (curStart < 0) { curStart = i; curLen = 1 } else curLen++
      } else {
        if (curLen > bestLen) { bestStart = curStart; bestLen = curLen }
        curStart = -1; curLen = 0
      }
    }
    if (bestLen < 2) {
      return groups.joinToString(":") { it.toString(16) }
    }
    if (bestLen == 8) return "::"
    val head = (0 until bestStart).joinToString(":") { groups[it].toString(16) }
    val tail = ((bestStart + bestLen) until 8).joinToString(":") { groups[it].toString(16) }
    return when {
      bestStart == 0 -> "::$tail"
      tail.isEmpty() -> "$head::"
      else -> "$head::$tail"
    }
  }

  /**
   * Strict DNS-free validation + normalization. Returns the canonical hint
   * (IPv4 as-is; IPv6 in compressed lowercase form; a link-local literal
   * scoped to interfaceName, materialized when the advertisement carries no
   * zone), or null. Never consults a resolver: no InetAddress, no
   * NetAddress.allowsDirect (which can reach InetAddress.getByName and, on
   * Android libcore, the system resolver for malformed input). VPN shapes are
   * refused by value above; loopback numerics only pass with allowLoopback.
   */
  fun normalizedLinkLiteral(host: String, interfaceName: String, allowLoopback: Boolean): String? {
    if (hasNul(host) || hasNul(interfaceName)) return null
    val (bare, zone) = splitZone(host) ?: return null
    if (hasNul(bare) || (zone != null && hasNul(zone))) return null
    if (isVpnAddress(bare)) return null
    // Loopback is the DEBUG-simulator path: numeric loopback is gated here,
    // never by name ("localhost" never validates).
    parseIPv4(bare)?.let { v4 ->
      if (zone != null) return null
      if (v4[0].toInt() and 0xff == 127) return if (allowLoopback) bare else null
      return if (isPrivateIPv4(v4, allowLoopback = false)) bare else null
    }
    val raw = parseIPv6Strict(bare) ?: return null
    if (isLoopbackV6(raw)) return if (allowLoopback && zone == null) canonicalIPv6(raw) else null
    val canonical = canonicalIPv6(raw)
    if (isLinkLocal(raw)) {
      if (interfaceName.isEmpty()) return null
      if (zone != null) return if (zone == interfaceName) "$canonical%$zone" else null
      return "$canonical%$interfaceName"
    }
    if (zone != null) return null
    return if (isUniqueLocal(raw)) canonical else null
  }

  /** Numeric LAN-literal shape only (no DNS, no interface binding). */
  fun isLocalLiteral(host: String, allowLoopback: Boolean): Boolean {
    val (bare, zone) = splitZone(host) ?: return false
    if (isVpnAddress(bare)) return false
    parseIPv4(bare)?.let { v4 ->
      if (zone != null) return false
      return isPrivateIPv4(v4, allowLoopback)
    }
    val raw = parseIPv6Strict(bare) ?: return false
    if (isLinkLocal(raw)) {
      return zone == null || zone.isNotEmpty()
    }
    if (zone != null) return false
    return isUniqueLocal(raw) || (allowLoopback && isLoopbackV6(raw))
  }

  fun validLinkLiteral(host: String, port: Int, allowLoopback: Boolean): Boolean {
    if (port !in 1..65535 || host.isEmpty()) return false
    return isLocalLiteral(host, allowLoopback)
  }

  /**
   * Pure candidate selection over fixtures. No DNS, no sockets, no NSD.
   * Results are deduplicated on the structured dial target
   * (saved identity + canonical address bytes + port + OS interface
   * identity), so alternate IPv6 spellings or Bonjour renames ("Mac (2)")
   * never occupy extra cap slots; serviceName stays presentation-only. The
   * hint never overrides the saved pin.
   */
  fun select(
    advertisements: List<LanAdvertisement>,
    saved: List<PairedMac>,
    allowLoopback: Boolean = false,
  ): List<LanMatchedCandidate> {
    val out = ArrayList<LanMatchedCandidate>()
    val seen = HashSet<String>()
    for (advert in advertisements) {
      if (out.size >= MAX_CANDIDATES) break
      if (hasNul(advert.serviceName) || hasNul(advert.hostLiteral) ||
        hasNul(advert.interfaceName) || hasNul(advert.serviceType) ||
        hasNul(advert.domain)) continue
      if (advert.serviceType != SERVICE_TYPE) continue
      val domain = advert.domain.lowercase()
      if (domain != "local." && domain != "local") continue
      if (advert.serviceName.isEmpty()) continue
      if (!isWifiOrWired(advert.interfaceKind) || advert.interfaceName.isEmpty()) continue
      if (advert.port !in 1..65535) continue
      val normalized = normalizedLinkLiteral(advert.hostLiteral, advert.interfaceName, allowLoopback) ?: continue
      val doorValue = door(advert.txt) ?: continue
      if (doorValue == LanDoor.PLAIN) continue
      val tagValue = tag(advert.txt) ?: continue
      val match = matchSaved(tagValue, saved) ?: continue
      val candidate = LanMatchedCandidate(
        nodeID = match.nodeID,
        macID = match.macID,
        name = match.name,
        serviceName = advert.serviceName,
        hostHint = normalized,
        port = advert.port,
        interfaceName = advert.interfaceName,
        door = doorValue,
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

  /** The single complete saved record whose recognitionKey made this tag. */
  fun matchSaved(tag: String, saved: List<PairedMac>): PairedMac? {
    var hit: PairedMac? = null
    var count = 0
    for (mac in saved) {
      val key = mac.recognitionKey?.takeIf { it.size == 32 } ?: continue
      if (mac.fingerprint.size != 32) continue
      if (!isCompleteRecord(mac)) continue
      if (!RecognitionTag.matches(tag, key)) continue
      count++
      if (count > 1) return null
      hit = mac
    }
    return hit
  }

  private fun isCompleteRecord(mac: PairedMac): Boolean {
    if (mac.macID.isEmpty() || mac.name.isBlank()) return false
    if (mac.recognitionKey?.size != 32) return false
    // macID must be the fingerprint's ID; MacId.make lives in sill.protocol.
    return try {
      mac.macID == sill.protocol.MacId.make(mac.fingerprint)
    } catch (_: Exception) {
      false
    }
  }

  /**
   * Four ASCII-digit parts, no signs, no hex, no leading zeros (beyond a lone
   * "0"), each 0..255. Strict and DNS-free.
   */
  fun parseIPv4(host: String): ByteArray? {
    val parts = host.split('.')
    if (parts.size != 4) return null
    val out = ByteArray(4)
    for (i in 0..3) {
      val part = parts[i]
      if (part.isEmpty() || part.length > 3) return null
      if (!part.all { it in '0'..'9' }) return null
      if (part.length > 1 && part[0] == '0') return null
      val n = part.toIntOrNull() ?: return null
      if (n !in 0..255) return null
      out[i] = n.toByte()
    }
    return out
  }

  /**
   * Strict DNS-free IPv6 parse (no InetAddress, never a resolver): hex
   * groups with one "::" compression at most, plus embedded dotted-decimal
   * IPv4 in the last 32 bits. Returns 16 bytes or null. Rejects "::"
   * (unspecified), brackets, zones (stripped by the caller), signs,
   * whitespace and any non-hex/non-colon/non-dot byte.
   */
  fun parseIPv6Strict(host: String): ByteArray? {
    if (host.isEmpty() || host.length > 45) return null
    if ('\u0000' in host) return null
    for (c in host) {
      if (!(c in '0'..'9' || c in 'a'..'f' || c in 'A'..'F' || c == ':' || c == '.')) return null
    }
    if ('%' in host || '[' in host || ']' in host || ' ' in host) return null
    var body = host
    var v4tail: ByteArray? = null
    if ('.' in body) {
      val lastColon = body.lastIndexOf(':')
      if (lastColon <= 0) return null
      val tail = body.substring(lastColon + 1)
      // The dotted part must be the whole tail (no ':' inside; parseIPv4
      // enforces ASCII digits and dots only).
      if (!tail.contains('.')) return null
      v4tail = parseIPv4(tail) ?: return null
      // Keep a "::" separator intact: "fd00::192.0.2.1" strips to "fd00::"
      // (head ["fd00"]), while "fd00:::192.0.2.1" leaves "fd00:::" and is
      // rejected below by the strict empty-piece rule (R2: valid dotted
      // tails no longer collapse, malformed triple-colon tails no longer
      // normalize).
      body = if (body.substring(0, lastColon).endsWith(':')) body.substring(0, lastColon + 1)
        else body.substring(0, lastColon)
      if (body.endsWith(':') && !body.endsWith("::")) return null
      // No dots may remain in the hex part: the dotted form owns the last
      // 32 bits only (whole-string validation).
      if ('.' in body) return null
    }
    if (!body.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' || it == ':' }) return null
    if (body.isEmpty() || body == ":") return null
    val out = ByteArray(16)
    val compression = body.indexOf("::")
    if (compression >= 0) {
      if (body.indexOf("::", compression + 2) >= 0) return null
      val headRaw = body.substring(0, compression)
      val tailRaw = body.substring(compression + 2)
      val head = if (headRaw.isEmpty()) emptyList() else headRaw.split(':')
      val tail = if (tailRaw.isEmpty()) emptyList() else tailRaw.split(':')
      // Strict: no empty pieces survive. A leading/trailing single colon or a
      // triple colon leaves an empty group here and is rejected (R2 N1:
      // ":fd00::5", "fd00:::5" and "fd00::5:" no longer collapse to fd00::5).
      for (g in head + tail) {
        if (g.isEmpty() || g.length > 4) return null
      }
      val tailGroups = tail.size + (if (v4tail != null) 2 else 0)
      val total = head.size + tailGroups
      if (total < 1 || total > 7) return null
      if (head.size * 2 + tailGroups * 2 == 16) return null
      var pos = 0
      for (g in head) {
        val v = g.toIntOrNull(16) ?: return null
        out[pos++] = (v shr 8).toByte()
        out[pos++] = v.toByte()
      }
      pos = 16 - tailGroups * 2
      for (g in tail) {
        val v = g.toIntOrNull(16) ?: return null
        out[pos++] = (v shr 8).toByte()
        out[pos++] = v.toByte()
      }
      v4tail?.copyInto(out, 12)
    } else {
      val groups = body.split(':')
      val want = if (v4tail != null) 6 else 8
      if (groups.size != want) return null
      for (g in groups) {
        if (g.isEmpty() || g.length > 4) return null
      }
      var pos = 0
      for (g in groups) {
        val v = g.toIntOrNull(16) ?: return null
        out[pos++] = (v shr 8).toByte()
        out[pos++] = v.toByte()
      }
      v4tail?.copyInto(out, 12)
    }
    // "::" alone is the unspecified address: not a LAN literal.
    if (out.all { it == 0.toByte() }) return null
    return out
  }

  /** Canonical base64url check for logs/tests (B64u itself is lenient). */
  fun isCanonicalTag(tag: String): Boolean {
    if (tag.length != 16) return false
    if (!tag.all { it.isLetterOrDigit() || it == '-' || it == '_' }) return false
    return B64u.decode(tag)?.size == 12
  }
}
