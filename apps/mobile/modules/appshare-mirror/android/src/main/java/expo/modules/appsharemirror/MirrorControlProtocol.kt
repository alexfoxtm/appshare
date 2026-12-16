package expo.modules.appsharemirror

import org.json.JSONObject

/**
 * `viewerModes.mirror.controlConsent` for a connection whose Hello carried
 * `mirrorControlConsent` 1. It describes what the Mac offers or decided; it
 * never grants anything by itself. A `Granted` is usable only when this
 * connection sent the ask it names and a frame admitted after the grant
 * reached the visible surface.
 */
sealed interface MirrorControlConsent {
  val version: Int

  data class Offered(override val version: Int = MirrorControlConsent.VERSION) : MirrorControlConsent

  data class Pending(override val version: Int = MirrorControlConsent.VERSION, val request: String) : MirrorControlConsent

  data class Granted(override val version: Int = MirrorControlConsent.VERSION, val request: String) : MirrorControlConsent

  companion object {
    const val VERSION = 1
    const val KEY = "controlConsent"

    /**
     * Strict: exactly the keys of one phase, version 1 as an integer, and a
     * canonical lowercase UUID request. Null for anything else, so a newer or
     * malformed shape is a withdrawal, never an offer.
     */
    fun parse(value: Any?): MirrorControlConsent? {
      val obj = value as? JSONObject ?: return null
      val version = obj.opt("version") as? Int ?: return null
      if (version != VERSION) return null
      val phase = obj.opt("phase") as? String ?: return null
      return when (phase) {
        "offered" -> if (obj.length() == 2) Offered(version) else null
        "pending", "granted" -> {
          if (obj.length() != 3) return null
          val request = obj.opt("request") as? String ?: return null
          if (!MirrorMirrorGrant.isDisplayID(request)) return null
          if (phase == "pending") Pending(version, request) else Granted(version, request)
        }
        else -> null
      }
    }
  }
}

/** `viewerModes.mirror.controlHold`: why a live picture has no control offer. */
internal object MirrorControlHold {
  /** Another paired device has control; this device's own touch may claim it. */
  const val TAKEN = "taken"

  /** The person at the Mac stopped control for this connection. */
  const val STOPPED = "stopped"

  /** A hold means something only without a decision; an unknown code is no hold. */
  fun of(mirror: MirrorMirrorGrant?): String? =
    mirror?.controlHold?.takeIf {
      (it == TAKEN || it == STOPPED) && mirror.controlScope == null && mirror.controlConsent == null
    }
}

/**
 * One kind 216 that asks the Mac for control of the shown full display. The
 * marker means ask: `control` stays false, so an older parser that ignores
 * the marker keeps the session view-only. The generation is the offer the
 * ask is made against, not a nonce the Mac echoes.
 */
internal data class MirrorControlAsk(val generation: String, val display: String) {
  fun payload(): ByteArray {
    require(MirrorMirrorGrant.isDisplayID(generation))
    require(MirrorMirrorGrant.isDisplayID(display))
    require(generation != display)
    return JSONObject()
      .put("generation", generation)
      .put("mode", "mirror")
      .put("display", display)
      .put("control", false)
      .put("mirrorControlConsent", MirrorControlConsent.VERSION)
      .toString()
      .toByteArray(Charsets.UTF_8)
  }
}

/**
 * One kind 216 that withdraws control. No marker: it is the host's ordinary
 * request shape. [generation] is the pending offer N while a request waits,
 * or the approved offer A once granted.
 */
internal data class MirrorControlStop(val generation: String, val display: String) {
  fun payload(): ByteArray {
    require(MirrorMirrorGrant.isDisplayID(generation))
    require(MirrorMirrorGrant.isDisplayID(display))
    require(generation != display)
    return JSONObject()
      .put("generation", generation)
      .put("mode", "mirror")
      .put("display", display)
      .put("control", false)
      .toString()
      .toByteArray(Charsets.UTF_8)
  }
}

/**
 * One authorized kind 8 event. Every payload carries the live input scope as
 * the top-level `scopedWindowSwitch` stamp, never a picture, offer or JS
 * owner. Positions are frame fractions; text is committed Unicode only and
 * key codes are USB HID usages, never Android or Mac virtual key codes.
 */
internal sealed interface MirrorControlEvent {
  data class Pointer(
    val action: String, val x: Double, val y: Double, val fieldTap: String? = null,
  ) : MirrorControlEvent
  data class Scroll(val x: Double, val y: Double, val dx: Double, val dy: Double) : MirrorControlEvent
  data class Text(val value: String) : MirrorControlEvent
  data class Key(val hidUsage: Int, val down: Boolean, val modifiers: Long) : MirrorControlEvent

  fun payload(scope: String): ByteArray {
    require(MirrorMirrorGrant.isDisplayID(scope))
    val json = JSONObject()
    when (this) {
      is Pointer -> {
        require(action in POINTER_ACTIONS)
        require(isFrameFraction(x) && isFrameFraction(y))
        val pointer = JSONObject().put("_0", action).put("x", x).put("y", y)
        if (fieldTap != null) {
          require(action == "leftUp" && MirrorMirrorGrant.isDisplayID(fieldTap))
          pointer.put("fieldTap", fieldTap).put("fieldTapScope", scope)
        }
        json.put("pointer", pointer)
      }
      is Scroll -> {
        require(isFrameFraction(x) && isFrameFraction(y))
        require(dx.isFinite() && dy.isFinite())
        json.put("scroll", JSONObject().put("x", x).put("y", y).put("dx", dx).put("dy", dy))
      }
      is Text -> {
        require(isValidText(value))
        json.put("text", JSONObject().put("_0", value))
      }
      is Key -> {
        require(hidUsage in 1..MirrorHid.MAX_USAGE)
        require((modifiers and MirrorHid.MODIFIER_MASK.inv()) == 0L)
        json.put(
          "key",
          JSONObject().put("hidUsage", hidUsage).put("down", down).put("modifiers", modifiers),
        )
      }
    }
    return json.put(SCOPED_WINDOW_SWITCH, scope).toString().toByteArray(Charsets.UTF_8)
  }

  companion object {
    const val SCOPED_WINDOW_SWITCH = "scopedWindowSwitch"
    const val MAX_TEXT_CODE_POINTS = 1024
    const val MAX_TEXT_BYTES = 4096
    private val POINTER_ACTIONS = setOf("move", "leftDown", "leftUp", "rightDown", "rightUp")

    /**
     * The last interior fraction: the host's `CGRect.contains` excludes 1.0,
     * so a point on the far edge is never sent as exactly one.
     */
    private fun isFrameFraction(value: Double): Boolean = value.isFinite() && value >= 0.0 && value < 1.0

    /**
     * Committed text this contract can carry: nonempty, no C0/C1 control or
     * line separator, whole code points (no unpaired surrogate), at most
     * [MAX_TEXT_CODE_POINTS] and [MAX_TEXT_BYTES] UTF-8 bytes. Callers split
     * longer commits; this never truncates.
     */
    fun isValidText(value: String): Boolean {
      if (value.isEmpty()) return false
      if (value.codePointCount(0, value.length) > MAX_TEXT_CODE_POINTS) return false
      if (value.toByteArray(Charsets.UTF_8).size > MAX_TEXT_BYTES) return false
      var index = 0
      while (index < value.length) {
        val codePoint = value.codePointAt(index)
        if (Character.isISOControl(codePoint) || Character.getType(codePoint) == Character.LINE_SEPARATOR.toInt() ||
          Character.getType(codePoint) == Character.PARAGRAPH_SEPARATOR.toInt()
        ) return false
        if (Character.isSurrogate(value[index]) && Character.charCount(codePoint) == 1) return false
        index += Character.charCount(codePoint)
      }
      return true
    }
  }
}

/**
 * The USB HID usages and UIKeyModifierFlags bit positions this contract uses.
 * The Mac translates the usage; the device never sends a Mac virtual key.
 */
internal object MirrorHid {
  const val RETURN = 40
  const val ESCAPE = 41
  const val BACKSPACE = 42
  const val TAB = 43
  const val HOME = 74
  const val PAGE_UP = 75
  const val DELETE_FORWARD = 76
  const val END = 77
  const val PAGE_DOWN = 78
  const val RIGHT = 79
  const val LEFT = 80
  const val DOWN = 81
  const val UP = 82
  const val F1 = 58
  const val F12 = 69
  const val MAX_USAGE = 0xFF

  const val SHIFT = 0x2_0000L
  const val CONTROL = 0x4_0000L
  const val OPTION = 0x8_0000L
  const val COMMAND = 0x10_0000L

  /** Bits 17..20: 0x20000, 0x40000, 0x80000 and 0x100000. */
  const val MODIFIER_MASK = 0x1E_0000L

  /**
   * The compact key row's fixed set: Esc, Tab, the four arrows, Return,
   * forward Delete, Home, End, Page Up and Page Down.
   */
  fun isKeyRowUsage(usage: Int): Boolean = usage == RETURN || usage == ESCAPE ||
    usage == TAB || usage == RIGHT || usage == LEFT || usage == DOWN || usage == UP ||
    usage == DELETE_FORWARD || usage == HOME || usage == END || usage == PAGE_UP || usage == PAGE_DOWN

  const val SPACE = 44

  /**
   * The strip's shortcut letters (C, V, X, Z, A, S, F, T, W, Q, N; HID a=4
   * through z=29) plus space. They ride only with a modifier: see [admitsKey].
   */
  private val SHORTCUT_USAGES = setOf(6, 25, 27, 29, 4, 22, 9, 23, 26, 20, 17, SPACE)

  fun isShortcutUsage(usage: Int): Boolean = usage in SHORTCUT_USAGES

  /**
   * The command strip's set: the row, F1-F12 and the shortcut letters.
   * Modifiers ride the event's bits.
   */
  fun isCommandUsage(usage: Int): Boolean =
    isKeyRowUsage(usage) || usage in F1..F12 || isShortcutUsage(usage)

  /** Whether a modifier field is exactly inside the schema's mask. */
  fun admitsModifiers(modifiers: Long): Boolean = (modifiers and MODIFIER_MASK.inv()) == 0L

  /**
   * One command key's full admission: a command usage, a modifier field inside
   * the mask, and at least one modifier on a shortcut key. A bare letter or
   * space is typing, which the keyboard owns.
   */
  fun admitsKey(usage: Int, modifiers: Long): Boolean =
    isCommandUsage(usage) && admitsModifiers(modifiers) &&
      (!isShortcutUsage(usage) || modifiers != 0L)
}
