package expo.modules.appsharenetwork

/**
 * The only engine operations JavaScript may ask for, and the only request
 * fields each one may carry.
 *
 * `dial`, `close`, `serve`, `claimIngress` and `unserve` move tokens,
 * handles, sockets or host ingress, so they stay native-only: the bridge
 * owns them and JavaScript never sees one. `dir`, `role`, ports and handles in
 * a caller request are never honored. The existing logout ABI tolerates
 * dir and role, but only the canonical native values are used.
 */
object NetworkCallPolicy {
  val ALLOWED: Set<String> = setOf("status", "stop", "logout")

  const val NOT_ALLOWED = "not-allowed"
  const val INVALID_REQUEST = "invalid-request"
  const val STOP_FAILED = "stop-failed"

  /** A Stop or Sign out already owns the engine reset this request would join. */
  const val BUSY = "busy"

  private val fields: Map<String, Set<String>> = mapOf(
    "status" to setOf("op"),
    "stop" to setOf("op"),
    "logout" to setOf("op", "dir", "role"),
  )

  /** Null when the request may run; else the safe code to answer with. */
  fun refusal(op: String?, present: Set<String>): String? {
    if (op == null || op !in ALLOWED) return NOT_ALLOWED
    val allowed = fields.getValue(op)
    return if (allowed.containsAll(present)) null else INVALID_REQUEST
  }

  /**
   * The only Stop replies. Success is the engine's own acknowledgement, never
   * just a saved preference or a matching generation.
   */
  fun stopReply(acknowledged: Boolean): Map<String, Any?> =
    if (acknowledged) linkedMapOf("ok" to true, "acknowledged" to true)
    else PairingCodes.failureMap(STOP_FAILED)
}
