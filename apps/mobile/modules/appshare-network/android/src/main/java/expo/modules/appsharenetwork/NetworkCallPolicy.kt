package expo.modules.appsharenetwork

/**
 * The only engine operations JavaScript may ask for, and the only request
 * fields each one may carry.
 *
 * `dial`, `close`, `serve`, `claimIngress` and `unserve` move tokens,
 * handles, sockets or host ingress, so they stay native-only: the bridge
 * owns them and JavaScript never sees one. `dir`, `role`, ports and handles in
 * a caller request are never honored; `start`/`logout` keep them only because
 * the TypeScript ABI sends them, and the native side replaces them.
 */
object NetworkCallPolicy {
  val ALLOWED: Set<String> = setOf("start", "status", "login", "stop", "logout")

  const val NOT_ALLOWED = "not-allowed"
  const val INVALID_REQUEST = "invalid-request"

  private val fields: Map<String, Set<String>> = mapOf(
    "start" to setOf("op", "dir", "role", "displayName"),
    "status" to setOf("op"),
    "login" to setOf("op"),
    "stop" to setOf("op"),
    "logout" to setOf("op", "dir", "role"),
  )

  /** Null when the request may run; else the safe code to answer with. */
  fun refusal(op: String?, present: Set<String>): String? {
    if (op == null || op !in ALLOWED) return NOT_ALLOWED
    val allowed = fields.getValue(op)
    return if (allowed.containsAll(present)) null else INVALID_REQUEST
  }
}
