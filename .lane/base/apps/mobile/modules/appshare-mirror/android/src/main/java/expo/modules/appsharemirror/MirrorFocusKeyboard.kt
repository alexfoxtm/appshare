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

  fun decode(text: String): MirrorFocusMessage? {
    val json = try {
      JSONObject(text)
    } catch (_: Exception) {
      return null
    }
    // org.json keeps the last of a repeated key silently. An ambiguous payload
    // is rejected instead of activating whichever value happened to win.
    if (hasDuplicateKeys(text)) return null
    return decode(json)
  }

  /**
   * True when the top-level JSON object repeats a key. Keys are compared after
   * unescaping, the way JSONObject would collapse them.
   */
  private fun hasDuplicateKeys(text: String): Boolean {
    var depth = 0
    var index = 0
    var expectKey = false
    val keys = mutableSetOf<String>()
    while (index < text.length) {
      val c = text[index]
      when {
        c == '"' -> {
          val (value, next) = readString(text, index) ?: return false
          index = next
          if (depth == 1 && expectKey) {
            if (!keys.add(value)) return true
            expectKey = false
          }
          continue
        }
        c == '{' || c == '[' -> {
          depth += 1
          if (depth == 1) expectKey = true
        }
        c == '}' || c == ']' -> depth -= 1
        c == ',' && depth == 1 -> expectKey = true
        c == ':' && depth == 1 -> expectKey = false
      }
      index += 1
    }
    return false
  }

  /** Reads one JSON string, decoding its escapes; null when malformed. */
  private fun readString(text: String, start: Int): Pair<String, Int>? {
    val out = StringBuilder()
    var index = start + 1
    while (index < text.length) {
      val c = text[index]
      when {
        c == '"' -> return out.toString() to index + 1
        c == '\\' -> {
          index += 1
          if (index >= text.length) return null
          when (val escape = text[index]) {
            '"', '\\', '/' -> out.append(escape)
            'b' -> out.append('\b')
            'f' -> out.append('\u000C')
            'n' -> out.append('\n')
            'r' -> out.append('\r')
            't' -> out.append('\t')
            'u' -> {
              if (index + 4 >= text.length) return null
              val code = text.substring(index + 1, index + 5).toIntOrNull(16) ?: return null
              out.append(code.toChar())
              index += 4
            }
            else -> return null
          }
        }
        else -> out.append(c)
      }
      index += 1
    }
    return null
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

  /** Whether the host advertised focus metadata for this connection. */
  var isEngaged: Boolean = false
    private set

  /** The authorized scope this bridge is mounted for; null once unmounted. */
  val scope: MirrorFocusScope? get() = adapter.policy.scope

  /**
   * Retirement is final for one connection: a late message, manual action or
   * re-subscription from it must never revive the reducer or publish an IME
   * intent. A reconnect is a new connection with a new bridge.
   */
  private var retired = false

  val keyboardVisible: Boolean get() = adapter.keyboardVisible
  val suppressed: Boolean get() = adapter.policy.suppressed

  /** The host advertised focus metadata. A retired connection cannot re-engage. */
  fun engage() {
    if (!retired) isEngaged = true
  }

  /**
   * Mount one authorized scope. A lease replacement is an unmount followed
   * by a mount, never an in-place adopt.
   */
  fun mount(scope: MirrorFocusScope) {
    if (retired) return
    apply(adapter.mount(scope))
  }

  fun unmount() {
    if (retired) return
    retired = true
    apply(adapter.unmount())
  }

  /** The session already matched the grant, sequence and tap. A tap token never identifies an editor. */
  fun receiveFieldHint(hint: MirrorFieldFocus) {
    if (retired) return
    val mounted = scope ?: return
    engage()
    val kind = if (hint.state == "text") MirrorFocusKind.EDITABLE else MirrorFocusKind.NOT_EDITABLE
    apply(adapter.receive(MirrorFocusEvent(mounted, hint.seq.toULong(), editor = null, kind)))
  }

  /** One host focus report. Malformed, foreign, stale or inert input changes nothing. */
  fun receive(message: Map<String, Any?>): MirrorFocusDecision =
    deliver(MirrorFocusMessageDecoder.decode(message))

  fun receive(json: JSONObject): MirrorFocusDecision =
    deliver(MirrorFocusMessageDecoder.decode(json))

  private fun deliver(decoded: MirrorFocusMessage?): MirrorFocusDecision {
    if (retired || !isEngaged || decoded == null) return MirrorFocusDecision.NONE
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
    if (retired || !isEngaged) return
    adapter.manualHide()
  }

  /**
   * The person pressed Show: suppression clears. The caller shows the
   * keyboard; the policy records only the visibility it can confirm.
   */
  fun recordExplicitShow() {
    if (retired || !isEngaged) return
    adapter.explicitShow()
  }

  /**
   * The responder ended on its own (system dismissal or focus loss). The
   * keyboard is already gone, so this clears the lifetime without acting.
   */
  fun recordBlur() {
    if (retired || !isEngaged) return
    adapter.blur()
  }

  /**
   * The grant changed outside an event: a revoke hides now, a restored grant
   * opens nothing by itself. A new lease is a new scope instead.
   */
  fun permissionChanged(): MirrorFocusDecision {
    if (retired || !isEngaged) return MirrorFocusDecision.NONE
    return apply(adapter.permissionChanged())
  }

  private fun apply(decision: MirrorFocusDecision): MirrorFocusDecision {
    if (decision != MirrorFocusDecision.NONE) perform(decision)
    return decision
  }
}

/**
 * The exact identity one queued host-focus call acts on: the connection epoch
 * and the mounted session/lease scope. It is minted with the bridge and passed
 * back with every engage or report, so a call queued for an earlier lease is
 * revalidated against this identity instead of reaching whatever is mounted
 * when it runs.
 */
internal data class MirrorHostFocusSubscription(val epoch: Int, val scope: MirrorFocusScope)

/**
 * Admission for the editor-identity fixture. Kind 207 instead carries a tap token
 * and enters through the live desktop lease in MirrorSession.
 */
internal fun interface MirrorHostFocusTransport {
  fun accepts(): Boolean

  companion object {
    val Closed: MirrorHostFocusTransport = MirrorHostFocusTransport { false }
  }
}

/**
 * Owns the one focus bridge host-focus calls may reach and the subscription
 * that names it. A mount replaces both; retirement latches the old bridge
 * unmounted. A call for any other subscription is refused, never redirected
 * to a replacement, and an epoch advance alone is enough to refuse it.
 */
internal class MirrorHostFocusGate(private val currentEpoch: () -> Int) {
  private data class Mounted(
    val subscription: MirrorHostFocusSubscription,
    val bridge: MirrorFocusKeyboard,
  )

  private var mounted: Mounted? = null

  /** The identity of the mounted bridge, or null when none is mounted. */
  val subscription: MirrorHostFocusSubscription? get() = mounted?.subscription

  /** The mounted bridge, for paths that already own the session mutex. */
  val bridge: MirrorFocusKeyboard? get() = mounted?.bridge

  /** The bridge only when [subscription] names it under the current epoch. */
  fun bridge(subscription: MirrorHostFocusSubscription): MirrorFocusKeyboard? {
    val mounted = mounted ?: return null
    if (subscription.epoch != currentEpoch()) return null
    if (subscription != mounted.subscription) return null
    return mounted.bridge
  }

  /**
   * Registers an already mounted bridge. Returns the exact subscription a
   * caller must carry back, or null when the bridge is not mounted.
   */
  fun mount(bridge: MirrorFocusKeyboard): MirrorHostFocusSubscription? {
    retire()
    val scope = bridge.scope ?: return null
    val subscription = MirrorHostFocusSubscription(currentEpoch(), scope)
    mounted = Mounted(subscription, bridge)
    return subscription
  }

  /** Engages only the exact current bridge; a stale subscription engages nothing. */
  fun engage(subscription: MirrorHostFocusSubscription): Boolean {
    val bridge = bridge(subscription) ?: return false
    bridge.engage()
    return true
  }

  /** Delivers only to the exact current bridge; a stale report is dropped. */
  fun receive(subscription: MirrorHostFocusSubscription, message: Map<String, Any?>): MirrorFocusDecision =
    bridge(subscription)?.receive(message) ?: MirrorFocusDecision.NONE

  /** Retires the mounted bridge exactly once; it can never be mounted again. */
  fun retire() {
    val mounted = mounted ?: return
    this.mounted = null
    mounted.bridge.unmount()
  }
}
