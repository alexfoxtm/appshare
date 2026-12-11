package expo.modules.appsharenetwork

import sill.protocol.B64u
import sill.protocol.NetAddress
import sill.protocol.PairedMac
import sill.protocol.RecognitionTag

/**
 * AppShare 0.7 native LAN discovery activation slice, round 1/3: paired-Mac
 * candidate seam only. No live NSD browse/resolve/scan, no sockets, no route
 * activation, no host changes, no fallback to embedded Desktop.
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
 *   anything else -> pairing-required TLS). TXT keys case-insensitive.
 * - The advertisement is a HINT only. A candidate exists only when "r"
 *   matches a saved record's 32-byte recognitionKey AND that record is
 *   complete (fingerprint 32B, macID == MacId of the pin, recognitionKey
 *   32B). The later dial pins the saved fingerprint on ALPN appshare/1 and
 *   sends kind 23 hello first; pins/secrets never cross to JS.
 * - Host policy (fixture literals only, no InetAddress.getAllByName here):
 *   private IPv4, ULA/link-local IPv6 via [NetAddress.allowsDirect] (which
 *   already refuses tailnet 100.64/10, fd7a:115c:a1e0::/48, .ts.net and
 *   loopback); plus explicit loopback allowance only when allowLoopback
 *   (DEBUG simulator). Interface wifi/wired only; port 1..65535.
 * - Saved-record shape: macID, name, fingerprint 32B, recognitionKey 32B,
 *   optional lastHost/lastPort (only direct hosts persist), optional stable
 *   nodeID. An embedded-paired key (same saved fingerprint) authorizes the
 *   local door too: trust is the pinned key alone, never the route. The
 *   recognition key only selects the row; TLS still verifies the pin.
 */

/** One validated server advertisement as observed (fixture in this round). */
data class LanAdvertisement(
  val serviceName: String,
  val serviceType: String = LanDiscoverySeam.SERVICE_TYPE,
  val domain: String = "local.",
  /** Raw TXT keys/values as observed (case preserved; lookup is case-insensitive). */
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
  val hostHint: String,
  val port: Int,
  val interfaceName: String,
  val door: LanDoor,
)

enum class LanDoor { PLAIN, PAIRING_REQUIRED, OPEN }

object LanDiscoverySeam {
  const val SERVICE_TYPE = "_appshare._tcp"
  const val SESSION_ALPN = "appshare/1"
  const val MAX_CANDIDATES = 16

  /** TXT door: absent -> plain (never paired); "0" -> open; else pairing-required. */
  fun door(txt: Map<String, String>): LanDoor {
    val lowered = txt.entries.associate { it.key.lowercase() to it.value }
    val value = lowered["p"] ?: return LanDoor.PLAIN
    return if (value == "0") LanDoor.OPEN else LanDoor.PAIRING_REQUIRED
  }

  fun tag(txt: Map<String, String>): String? {
    val lowered = txt.entries.associate { it.key.lowercase() to it.value }
    return lowered["r"]
  }

  fun isWifiOrWired(kind: String): Boolean = kind == "wifi" || kind == "wiredEthernet"

  fun validLinkLiteral(host: String, port: Int, allowLoopback: Boolean): Boolean {
    if (port !in 1..65535 || host.isEmpty()) return false
    // Loopback is the DEBUG-simulator path: NetAddress.allowsDirect refuses it
    // unconditionally, so gate it here before the direct-route check.
    if (isLoopbackLiteral(host)) return allowLoopback
    if (!NetAddress.allowsDirect(host)) return false
    return isPrivateLiteral(host, allowLoopback = allowLoopback)
  }

  /**
   * Pure candidate selection over fixtures. No DNS, no sockets, no NSD.
   * Each advertisement must: exact service type, local. domain, wifi/wired
   * interface, valid LAN literal + port, non-plain door, and a tag matching
   * exactly one complete saved record. Ambiguous or unmatched tags yield
   * nothing; the hint never overrides the saved pin.
   */
  fun select(
    advertisements: List<LanAdvertisement>,
    saved: List<PairedMac>,
    allowLoopback: Boolean = false,
  ): List<LanMatchedCandidate> {
    val out = ArrayList<LanMatchedCandidate>()
    for (advert in advertisements) {
      if (out.size >= MAX_CANDIDATES) break
      if (advert.serviceType != SERVICE_TYPE) continue
      val domain = advert.domain.lowercase()
      if (domain != "local." && domain != "local") continue
      if (advert.serviceName.isEmpty()) continue
      if (!isWifiOrWired(advert.interfaceKind)) continue
      if (!validLinkLiteral(advert.hostLiteral, advert.port, allowLoopback)) continue
      val doorValue = door(advert.txt)
      if (doorValue == LanDoor.PLAIN) continue
      val tagValue = tag(advert.txt)?.takeIf { it.isNotEmpty() } ?: continue
      val match = matchSaved(tagValue, saved) ?: continue
      out.add(
        LanMatchedCandidate(
          nodeID = match.nodeID,
          macID = match.macID,
          name = match.name,
          serviceName = advert.serviceName,
          hostHint = advert.hostLiteral,
          port = advert.port,
          interfaceName = advert.interfaceName,
          door = doorValue,
        ),
      )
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

  private fun isLoopbackLiteral(host: String): Boolean {
    val bare = host.substringBefore("%").trim().trimEnd('.')
    if (bare.equals("localhost", ignoreCase = true)) return true
    val v4 = parseIPv4(bare) ?: return bare == "::1"
    return v4[0] == 127.toByte()
  }

  private fun isPrivateLiteral(host: String, allowLoopback: Boolean): Boolean {
    val bare = host.substringBefore("%").trim().trimEnd('.').lowercase()
    parseIPv4(bare)?.let { v4 ->
      val b0 = v4[0].toInt() and 0xff
      val b1 = v4[1].toInt() and 0xff
      return b0 == 10 ||
        (b0 == 172 && b1 and 0xf0 == 16) ||
        (b0 == 192 && b1 == 168) ||
        (b0 == 169 && b1 == 254) ||
        (allowLoopback && b0 == 127)
    }
    if (!bare.contains(":")) {
      // A .local name is not a literal: no candidate from a name in this slice.
      return false
    }
    // IPv6: ULA fc00::/7, link-local fe80::/10, loopback only when allowed.
    // NetAddress.allowsDirect already removed tailnet/loopback-as-route;
    // re-check the private shape without resolving names.
    val normalized = bare.substringBefore("%")
    if (normalized == "::1") return allowLoopback
    return normalized.startsWith("fc") || normalized.startsWith("fd") ||
      normalized.startsWith("fe8") || normalized.startsWith("fe9") ||
      normalized.startsWith("fea") || normalized.startsWith("feb")
  }

  private fun parseIPv4(host: String): ByteArray? {
    val parts = host.split('.')
    if (parts.size != 4) return null
    val out = ByteArray(4)
    for (i in 0..3) {
      val part = parts[i]
      if (part.isEmpty() || part.length > 3) return null
      if (part.length > 1 && part[0] == '0') return null
      val n = part.toIntOrNull() ?: return null
      if (n !in 0..255) return null
      out[i] = n.toByte()
    }
    return out
  }

  /** Canonical base64url check for logs/tests (B64u itself is lenient). */
  fun isCanonicalTag(tag: String): Boolean {
    if (tag.length != 16) return false
    if (!tag.all { it.isLetterOrDigit() || it == '-' || it == '_' }) return false
    return B64u.decode(tag)?.size == 12
  }
}
