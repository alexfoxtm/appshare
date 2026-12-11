package expo.modules.appsharenetwork

/**
 * The only engine operations JavaScript may ask for.
 *
 * `dial`, `close`, `serve`, `claimIngress` and `unserve` move tokens,
 * handles, sockets or host ingress, so they stay native-only: the bridge
 * owns them and JavaScript never sees one. [ALLOWED] is the whole surface.
 */
object NetworkCallPolicy {
  val ALLOWED: Set<String> = setOf("start", "status", "login", "stop", "logout")

  const val NOT_ALLOWED = "not-allowed"

  /** Null when [op] may run, else the safe code to answer with. */
  fun refusal(op: String?): String? = if (op != null && op in ALLOWED) null else NOT_ALLOWED
}
