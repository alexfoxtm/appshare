package expo.modules.appsharemirror

import kotlin.math.floor
import org.json.JSONObject

/**
 * The minimal host focus metadata the keyboard reducer consumes. The host
 * never sends field text, geometry or content: [scope] names the mirror
 * session the report belongs to, [sequence] orders reports, [generation] is
 * an opaque editor identity (0 when the host cannot identify the editor), and
 * [state] is what the host could say about editability.
 *
 * The wire kind for this report is not assigned in this lane. The provisional
 * numbers 223/224 are unratified and the Mac golden-trace owner settles
 * collisions, so nothing here binds a number, and this module transmits
 * nothing for it. The decoder consumes the payload shape only.
 */
internal data class MirrorFocusMessage(
  val scope: String,
  val sequence: ULong,
  val generation: ULong,
  val state: MirrorFocusKind,
) {
  /**
   * The policy event for one mounted scope. The wire scope must name the
   * mounted session; the control lease stays local, so an editor identity is
   * never compared across a lease change. A zero generation is no identity.
   */
  fun event(mounted: MirrorFocusScope): MirrorFocusEvent? {
    if (scope != mounted.session) return null
    return MirrorFocusEvent(
      scope = mounted,
      sequence = sequence,
      editor = if (generation == 0uL) null else generation.toString(),
      kind = state,
    )
  }
}

/**
 * Decodes the four host fields. Unknown extra fields are ignored so a newer
 * host can add metadata, but every field used here must be present and well
 * typed: a malformed report is dropped, never guessed.
 */
internal object MirrorFocusMessageDecoder {
  fun decode(message: Map<String, Any?>): MirrorFocusMessage? {
    val scope = message["scope"] as? String
    if (scope.isNullOrEmpty()) return null
    val sequence = uint64(message["seq"]) ?: return null
    val generation = uint64(message["generation"]) ?: return null
    val state = kind(message["state"]) ?: return null
    return MirrorFocusMessage(scope, sequence, generation, state)
  }

  fun decode(json: JSONObject): MirrorFocusMessage? = decode(json.toPayload())

  fun decode(text: String): MirrorFocusMessage? =
    try {
      decode(JSONObject(text))
    } catch (_: Exception) {
      null
    }

  private fun JSONObject.toPayload(): Map<String, Any?> =
    keys().asSequence().associateWith { key -> opt(key) }

  private fun uint64(value: Any?): ULong? = when (value) {
    null, JSONObject.NULL -> null
    is Boolean -> null
    is Byte -> if (value >= 0) value.toULong() else null
    is Short -> if (value >= 0) value.toULong() else null
    is Int -> if (value >= 0) value.toULong() else null
    is Long -> if (value >= 0) value.toULong() else null
    is Float -> uint64(value.toDouble())
    is Double -> uint64(value)
    else -> null
  }

  /** JSON numbers bridge to Double too; only exact, in-range integers count. */
  private fun uint64(value: Double): ULong? {
    if (!value.isFinite() || value < 0.0 || value != floor(value)) return null
    if (value >= 18_446_744_073_709_551_616.0) return null
    return value.toULong()
  }

  private fun kind(value: Any?): MirrorFocusKind? = when (value) {
    "editable" -> MirrorFocusKind.EDITABLE
    "notEditable" -> MirrorFocusKind.NOT_EDITABLE
    "unknown" -> MirrorFocusKind.UNKNOWN
    else -> null
  }
}

/**
 * One mounted mirror surface's focus reducer. It owns the pure policy and the
 * permission-gated adapter; it never touches the IME, the focus or the
 * control lease. The session supplies the permission and executes the
 * decisions this returns.
 *
 * Host focus metadata is a negotiated capability, not an assumption. Until
 * [isEngaged] is set by the lane that negotiates it, every entry point is
 * inert: no message, manual action or permission change can alter the
 * keyboard, so a host that never sends focus metadata keeps today's manual
 * behavior.
 */
internal class MirrorFocusKeyboard(
  permits: () -> Boolean,
  private val perform: (MirrorFocusDecision) -> Unit,
) {
  private val permission = MirrorFocusPermission { permits() }
  private var adapter = MirrorFocusEventAdapter(permission)

  /** Whether the host advertised focus metadata for this session. */
  var isEngaged = false

  val keyboardVisible: Boolean get() = adapter.keyboardVisible
  val suppressed: Boolean get() = adapter.policy.suppressed

  /**
   * Mount one authorized scope. A lease replacement is an unmount followed
   * by a mount, never an in-place adopt.
   */
  fun mount(scope: MirrorFocusScope) {
    apply(adapter.mount(scope))
  }

  fun unmount() {
    apply(adapter.unmount())
  }

  /** One host focus report. Malformed, foreign, stale or inert input changes nothing. */
  fun receive(message: Map<String, Any?>): MirrorFocusDecision =
    deliver(MirrorFocusMessageDecoder.decode(message))

  fun receive(json: JSONObject): MirrorFocusDecision =
    deliver(MirrorFocusMessageDecoder.decode(json))

  private fun deliver(decoded: MirrorFocusMessage?): MirrorFocusDecision {
    if (!isEngaged || decoded == null) return MirrorFocusDecision.NONE
    val mounted = adapter.policy.scope ?: return MirrorFocusDecision.NONE
    val event = decoded.event(mounted) ?: return MirrorFocusDecision.NONE
    return apply(adapter.receive(event))
  }

  /**
   * The person pressed Hide: suppression binds to the confirmed editor. The
   * caller already owns the keyboard action, so the decision is recorded,
   * not executed here.
   */
  fun recordManualHide() {
    if (!isEngaged) return
    adapter.manualHide()
  }

  /**
   * The person pressed Show: suppression clears. The caller shows the
   * keyboard; the policy records only the visibility it can confirm.
   */
  fun recordExplicitShow() {
    if (!isEngaged) return
    adapter.explicitShow()
  }

  /**
   * The responder ended on its own (system dismissal or focus loss). The
   * keyboard is already gone, so this clears the lifetime without acting.
   */
  fun recordBlur() {
    if (!isEngaged) return
    adapter.blur()
  }

  /**
   * The grant changed outside an event: a revoke hides now, a restored grant
   * opens nothing by itself. A new lease is a new scope instead.
   */
  fun permissionChanged(): MirrorFocusDecision {
    if (!isEngaged) return MirrorFocusDecision.NONE
    return apply(adapter.permissionChanged())
  }

  private fun apply(decision: MirrorFocusDecision): MirrorFocusDecision {
    if (decision != MirrorFocusDecision.NONE) perform(decision)
    return decision
  }
}
