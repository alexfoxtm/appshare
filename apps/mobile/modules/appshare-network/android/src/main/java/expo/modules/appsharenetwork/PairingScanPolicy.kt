package expo.modules.appsharenetwork

import sill.protocol.B64u
import sill.protocol.Json
import sill.protocol.MacId
import sill.protocol.PairedMac

internal data class PairingScanOptions(
  /** Required, so that a later cancel can name this scan. */
  val requestId: String,
  val tag: Int?,
  val mountToken: String?,
  val selectedPeer: String?,
  val copy: Map<String, String>,
)

internal object PairingScanPolicy {
  private val peerFormat = Regex("[A-Za-z0-9_-]{1,128}")
  private val mountFormat = Regex("[A-Za-z0-9-]{1,64}")
  private val requestFormat = Regex("[A-Za-z0-9_-]{1,96}")

  /** Every string the sheet sends for both platforms, with room to grow. */
  const val MAX_COPY = 64

  fun gate(
    sdk: Int,
    enabled: () -> Boolean,
    savesMacs: () -> Boolean,
    cameraDeclared: () -> Boolean,
    hasCamera: () -> Boolean,
  ): String? = when {
    !AndroidSupport.isSupported(sdk) -> "pairing-unavailable"
    !enabled() || !savesMacs() -> "pairing-unavailable"
    !cameraDeclared() -> "camera-unconfigured"
    !hasCamera() -> "pairing-unavailable"
    else -> null
  }

  fun isRequest(id: String): Boolean = requestFormat.matches(id)

  fun options(value: Any?): PairingScanOptions? {
    val raw = value as? Map<*, *> ?: return null
    val request = (raw["requestId"] as? String)?.takeIf(::isRequest) ?: return null
    val tag = if ("anchorTag" in raw) {
      val number = (raw["anchorTag"] as? Number)?.toDouble() ?: return null
      number.toInt().takeIf { it > 0 && it.toDouble() == number } ?: return null
    } else null
    val token = if ("mountToken" in raw) {
      (raw["mountToken"] as? String)?.takeIf(mountFormat::matches) ?: return null
    } else null
    val peer = if ("selectedPeer" in raw) {
      (raw["selectedPeer"] as? String)?.takeIf(peerFormat::matches) ?: return null
    } else null
    val copy = mutableMapOf<String, String>()
    if ("copy" in raw) {
      val entries = raw["copy"] as? Map<*, *> ?: return null
      if (entries.size > MAX_COPY) return null
      for ((key, value) in entries) {
        if (key !is String || key.length > 64 || value !is String || value.length > 320) return null
        if (value.isNotBlank()) copy[key] = value
      }
    }
    return PairingScanOptions(request, tag, token, peer, copy)
  }

  fun observable(state: PairingState): Map<String, Any?> =
    linkedMapOf("phase" to state.phase, "error" to state.error?.let(::safeFailure))
      .filterValues { it != null }

  fun safeFailure(reason: String): String = when (reason) {
    "unsupported-os", "pairing-unavailable" -> "pairing-unavailable"
    "cancelled", "superseded", "stopped", "logged-out", "forgotten", "reset" -> "cancelled"
    "timeout", "identity-mismatch", "identity-unavailable", "not-paired", "unconfirmed", "denied",
    PairingRefused.DUPLICATE, PairingRefused.RE_PAIR_REQUIRED, PairingRefused.UNAVAILABLE -> reason
    "no-path", "not-running", "peer-offline" -> "bridge-unavailable"
    // The phone itself was already pairing; the Mac was never asked.
    "phone-busy" -> "busy"
    // The connection broke before the Mac could be identified.
    "pairing-failed" -> "not-paired"
    "code", "closed", "expired", "busy", "declined" -> "refused-$reason"
    "refused-stopped" -> reason
    "storage" -> "refused"
    else -> "refused"
  }

  fun failure(code: String): String = Json.write(PairingCodes.failureMap(code))

  fun saved(mac: PairedMac, peer: String, scannedPin: ByteArray): String {
    if (!peerFormat.matches(peer) || mac.nodeID != peer || mac.fingerprint.size != 32 ||
      !mac.fingerprint.contentEquals(scannedPin) || mac.macID != MacId.make(mac.fingerprint)
    ) return failure("identity-mismatch")
    return Json.write(linkedMapOf(
      "ok" to true,
      "peer" to peer,
      "appId" to mac.macID,
      "macKey" to B64u.encode(mac.fingerprint),
      "environmentId" to EnvironmentIdentity.environmentId(peer),
    ))
  }
}
