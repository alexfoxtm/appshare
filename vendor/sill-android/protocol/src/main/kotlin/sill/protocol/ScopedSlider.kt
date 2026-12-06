package sill.protocol

import java.util.Locale
import java.util.UUID
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * Kind 219, both ways: a native adjustment of one Mac slider in the shared App Windows window (the host's
 * `ScopedSlider`). The hello says `scopedSlider` 1 with `scopedFieldTap` 1; once the list carries `scopedSlider` 1
 * beside `fieldTapScope`, the Mac may answer a tagged release on a slider with `open` instead of a click. The device
 * previews a drag locally and sends one `set` on release; the Mac writes once and answers `result` with its readback.
 *
 * Wire: `{"op":"open","scope","target","tap","value","min","max","allowed"?,"label"?}` (host → device),
 * `{"op":"set","scope","target","edit","value"}` (device → host),
 * `{"op":"result","scope","target","edit","status":"set|unchanged|refused","value"?}` (host → device).
 * A message whose keys do not fit its op is dropped whole.
 */
data class ScopedSlider(
    val op: Op,
    val scope: String,
    val target: String,
    val tap: String? = null,
    val edit: String? = null,
    val value: Double? = null,
    val min: Double? = null,
    val max: Double? = null,
    val allowed: List<Double>? = null,
    val label: String? = null,
    val status: Status? = null,
) {
    enum class Op(val wire: String) { OPEN("open"), SET("set"), RESULT("result") }
    enum class Status(val wire: String) { SET("set"), UNCHANGED("unchanged"), REFUSED("refused") }

    val isValid: Boolean
        get() {
            if (!ScopedField.validToken(scope) || !ScopedField.validToken(target) || value?.isFinite() == false) return false
            return when (op) {
                Op.OPEN -> {
                    val v = value
                    val lo = min
                    val hi = max
                    if (edit != null || status != null || tap == null || !ScopedField.validToken(tap) ||
                        v == null || lo == null || hi == null || !lo.isFinite() || !hi.isFinite() || lo >= hi || v < lo || v > hi) {
                        return false
                    }
                    val list = allowed
                    if (list != null && (list.size !in 2..MAX_ALLOWED || list.any { !it.isFinite() || it < lo || it > hi } ||
                            list.zipWithNext().any { (a, b) -> a >= b })) return false
                    label?.let { it.isNotEmpty() && it.codePointCount(0, it.length) <= MAX_LABEL } ?: true
                }
                Op.SET -> tap == null && status == null && min == null && max == null && allowed == null && label == null &&
                    edit != null && ScopedField.validToken(edit) && value != null
                Op.RESULT -> tap == null && min == null && max == null && allowed == null && label == null &&
                    edit != null && ScopedField.validToken(edit) && status != null
            }
        }

    fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>("op" to op.wire, "scope" to scope, "target" to target).apply {
        tap?.let { put("tap", it) }
        edit?.let { put("edit", it) }
        value?.let { put("value", it) }
        min?.let { put("min", it) }
        max?.let { put("max", it) }
        allowed?.let { put("allowed", it) }
        label?.let { put("label", it) }
        status?.let { put("status", it.wire) }
    }

    companion object {
        const val GENERATION = 1
        const val MAX_PAYLOAD_BYTES = 2048
        const val MAX_ALLOWED = 64
        const val MAX_LABEL = 80

        private val KEYS = setOf("op", "scope", "target", "tap", "edit", "value", "min", "max", "allowed", "label", "status")

        fun parse(payload: ByteArray): ScopedSlider? {
            if (payload.size > MAX_PAYLOAD_BYTES) return null
            val m = Json.parseObject(payload) ?: return null
            val op = Op.entries.firstOrNull { it.wire == m["op"] } ?: return null
            fun number(key: String): Double? = when (val v = m[key]) {
                null -> null
                is Long -> v.toDouble()
                is Int -> v.toDouble()
                is Double -> v
                else -> Double.NaN
            }
            val allowed = when (val raw = m["allowed"]) {
                null -> null
                is List<*> -> raw.map { (it as? Number)?.toDouble() ?: return null }
                else -> return null
            }
            val status = m["status"]?.let { s -> Status.entries.firstOrNull { it.wire == s } ?: return null }
            for (key in KEYS) if (m.containsKey(key) && m[key] == null) return null
            val message = ScopedSlider(
                op = op,
                scope = m["scope"] as? String ?: return null,
                target = m["target"] as? String ?: return null,
                tap = m["tap"]?.let { it as? String ?: return null },
                edit = m["edit"]?.let { it as? String ?: return null },
                value = number("value"),
                min = number("min"),
                max = number("max"),
                allowed = allowed,
                label = m["label"]?.let { it as? String ?: return null },
                status = status,
            )
            return message.takeIf { it.isValid }
        }

        fun set(scope: String, target: String, edit: String, value: Double) =
            ScopedSlider(Op.SET, scope, target, edit = edit, value = value)

        /** The scope kind 219 is live for in [list], or null: a paired scoped window with `scopedSlider` 1. */
        fun scope(list: WindowList?): String? =
            ScopedFieldTap.scope(list)?.takeIf { list?.scopedSlider == GENERATION }
    }
}

/**
 * The device's side of one kind 219 adjustment, without views: which open it shows, what a release sends, and which
 * results move it. Only the open that echoes the latest tagged release for the current scope shows; a later open
 * replaces it. A release sends one `set` with a fresh edit, and nothing when the value is the confirmed one. Only the
 * result for the target shown and the latest edit sent moves it (`set` and `unchanged` show the Mac's value; `refused`
 * closes it). The tap's position never supplies a value.
 */
class ScopedSliderAdjuster(private val newToken: () -> String = { UUID.randomUUID().toString() }) {
    /** The adjustment shown: its open message, the value the Mac last confirmed, and the edit awaiting its result. */
    data class Shown(val open: ScopedSlider, val confirmed: Double, val pending: String?) {
        val steps: Int get() = open.allowed?.let { it.size - 1 } ?: CONTINUOUS_STEPS
        val discrete: Boolean get() = open.allowed != null

        /** The value at a control position (0…[steps]). */
        fun valueAt(position: Int): Double {
            val p = position.coerceIn(0, steps)
            open.allowed?.let { return it[p] }
            val lo = open.min!!
            val hi = open.max!!
            return if (p == steps) hi else lo + (hi - lo) * p / steps
        }

        /** The control position nearest a value. */
        fun positionOf(value: Double): Int {
            open.allowed?.let { list -> return list.indices.minBy { abs(list[it] - value) } }
            val lo = open.min!!
            val hi = open.max!!
            return (((value - lo) / (hi - lo)) * steps).roundToInt().coerceIn(0, steps)
        }

        fun same(a: Double, b: Double): Boolean = abs(a - b) <= (open.max!! - open.min!!) * 1e-9

        /** The value as the slider's own numbers suggest: whole numbers when its bounds and steps are whole. */
        fun format(value: Double): String {
            val lo = open.min!!
            val hi = open.max!!
            val whole = (listOf(lo, hi) + open.allowed.orEmpty()).all { it == Math.rint(it) } &&
                (open.allowed != null || hi - lo >= CONTINUOUS_STEPS / 10)
            return if (whole) value.roundToInt().toString()
            else String.format(Locale.getDefault(), "%.2f", value).trimEnd('0').trimEnd('.', ',')
        }
    }

    var shown: Shown? = null
        private set
    private var latestTap: Pair<String, String>? = null

    /** A tagged release went to the Mac ([scope], [token]), or an untagged tap (nulls). Closes any adjustment. */
    fun tapped(scope: String?, token: String?) {
        latestTap = if (scope != null && token != null) scope to token else null
        shown = null
    }

    /** The open for the latest tagged release in [scope] (the current list's), or null when it answers another. */
    fun open(message: ScopedSlider, scope: String?): Shown? {
        if (message.op != ScopedSlider.Op.OPEN || scope == null || message.scope != scope ||
            latestTap != (scope to message.tap)) return null
        latestTap = null
        return Shown(message, message.value!!, null).also { shown = it }
    }

    /** The person let go at [position]: the `set` to send, or null when it is the confirmed value. */
    fun release(position: Int): ScopedSlider? {
        val current = shown ?: return null
        val value = current.valueAt(position)
        if (current.same(value, current.confirmed)) return null
        val edit = newToken()
        shown = current.copy(pending = edit)
        return ScopedSlider.set(current.open.scope, current.open.target, edit, value)
    }

    /** A result: the adjustment it moves (its confirmed value updated), [Outcome.CLOSED], or [Outcome.IGNORED]. */
    fun result(message: ScopedSlider): Outcome {
        val current = shown ?: return Outcome.IGNORED
        if (message.op != ScopedSlider.Op.RESULT || message.scope != current.open.scope ||
            message.target != current.open.target || message.edit == null || message.edit != current.pending) return Outcome.IGNORED
        if (message.status == ScopedSlider.Status.REFUSED) {
            shown = null
            return Outcome.CLOSED
        }
        shown = current.copy(confirmed = message.value ?: current.confirmed, pending = null)
        return Outcome.MOVED
    }

    /** The share, picture, list or connection changed: no adjustment and no tap to answer. */
    fun forget() {
        shown = null
        latestTap = null
    }

    enum class Outcome { MOVED, CLOSED, IGNORED }

    companion object {
        /** A continuous slider's control positions. */
        const val CONTINUOUS_STEPS = 1000
    }
}
