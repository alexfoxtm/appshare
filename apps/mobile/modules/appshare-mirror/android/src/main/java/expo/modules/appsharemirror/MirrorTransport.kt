package expo.modules.appsharemirror

import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.roundToInt

/**
 * Wire kinds the module speaks (from `StreamMessage.Kind` on the host).
 * The module invents no second wire protocol: every outbound message uses
 * one of these kinds, with the host's own field names.
 */
enum class MirrorWireKind(val value: Int) {
  PARAMETER_SETS(0), // in: HEVC parameter sets
  FRAME(1), // in: one HEVC access unit, length-prefixed NALs (hvcC style)
  WINDOW_LIST(2), // in: windows, the offer, lock state
  SELECT_SOURCE(6), // out: what to stream
  INPUT(8), // out: pointer, scroll, text or key aimed at the stream
  VIEWPORT(9), // out: the pane size and wanted rate — §6 rules it
  PING(10), // out: link probe on the ordinary Mirror route; the host echoes it
  PONG(11), // in: the host's echo of one ping payload
  CURSOR_SHAPE(14), // in: the Mac's current cursor image
  WINDOW_COMMAND(15), // never sent by this contract
  HOST_SETTINGS(16), // in: settings state
  CHANGE_SETTINGS(17), // out: one control's fields plus a token
  MAC_INFO(18), // in: who this Mac is, signed
  PAIR_RESULT(20), // in: the answer to the pairing code
  PAIRING_WANTED(21), // out: "show your pairing code"
  GOODBYE(22), // in: why the host is closing this session
  HELLO(23), // out, first: who this device is
  MAC_POINTER(26), // in: where the Mac's pointer is
  /** Out: one exact Space gesture, the Mac's `TrackpadGesture` (kind 28). */
  TRACKPAD_GESTURE(28),
  NEXT_DISPLAY(47), // out: move the Desktop to the next display
  KEYFRAME_REQUEST(44), // out: this picture was interrupted, send a keyframe
  SCOPED_FIELD_FOCUS(207), // in: Mac reply to a tagged desktop tap
  AUDIO(43), // in: scoped desktop AAC-ELD
  MICROPHONE(48), // out: scoped mic claim, PCM and end
  AUDIO_LISTEN(204),
  MIRROR_AUDIO(223),
  WINDOW_PICKER(202), // out: ask for / choose from the window list
  WINDOW_ARTWORK(215), // in: one app icon for a published window choice
  VIEWER_MODE_REQUEST(216), // out: screen selection or Mac approval request
  TERMINAL(210), // in/out: Mac Terminal attachment on the dedicated channel
  FILE(209), // in/out: file transfer on the dedicated Files channel
}

/**
 * A kind 9 `Viewport` as this module sends it (§6). `scale`,
 * `fitSharedWindow` and `virtualDesktopCustom` are never carried: nothing in
 * this contract resizes a Mac window. The pane goes out when it changes
 * size, when the stream caps change, and when the local pointer flag
 * changes — never from `fit`, `setZoom`, `zoomBy`, a pinch or a pan, and
 * never a kind 15 alongside it.
 */
data class MirrorViewportMessage(
  val width: Double,
  val height: Double,
  val localCursor: Boolean?,
  val fps: Int?,
  val maxStreamLongEdge: Int?,
  /** A manual rate equal to the display ceiling still differs from Auto. */
  val autoFPS: Boolean = false,
)

/** Composes the kind 9 the module sends. Null while the pane has no size. */
fun mirrorViewportMessage(
  pane: MirrorGeometry.Size,
  localCursor: Boolean,
  fps: Int,
  maxStreamLongEdge: Int = 0,
  autoFPS: Boolean = false,
): MirrorViewportMessage? {
  if (!pane.width.isFinite() || !pane.height.isFinite() || pane.width <= 0 || pane.height <= 0) {
    return null
  }
  return MirrorViewportMessage(
    width = pane.width.coerceIn(1.0, 16384.0),
    height = pane.height.coerceIn(1.0, 16384.0),
    localCursor = localCursor,
    fps = fps.coerceIn(24, 120),
    maxStreamLongEdge = when (maxStreamLongEdge) {
      1280, 1920, 2560, 3840 -> maxStreamLongEdge
      else -> null
    },
    autoFPS = autoFPS,
  )
}

/** One on-screen Mac window, as kind 2 lists it. */
data class MirrorWindow(
  val id: Long,
  val title: String,
  val appName: String,
  val bundleID: String,
  val width: Int,
  val height: Int,
)

/** The host's top-level `active` selection, in the part this module reads. */
sealed interface MirrorActiveSource {
  data object None : MirrorActiveSource
  data object Desktop : MirrorActiveSource
  data class Window(val id: Long) : MirrorActiveSource
}

/**
 * A kind 2 `WindowList`, in the part Mirror reads: the viewer-mode offer,
 * the Mirror grant inside it, and the lock flags. A subset of the host's
 * `sill.protocol.WindowList`; other keys are ignored, so a newer host never
 * breaks an older module.
 */
data class MirrorWindowList(
  /**
   * The host always sends these two (`WindowList`, Messages.kt). They are
   * required so `{}` is a withdrawal, never a legacy offer.
   */
  val macName: String,
  val windows: List<MirrorWindow>,
  val viewerModes: MirrorViewerModeState?,
  /** The Mac shows a placeholder, not its windows; no share can start. */
  val locked: Boolean?,
  /** With [locked]: another user's session owns the Mac's console. */
  val offConsole: Boolean?,
  /**
   * The host chose the one window. A list with this and no viewer modes is
   * not a legacy host: kind 6 needs the recipient's current grant.
   */
  val scopedWindow: Boolean?,
  val isPreOfferWaitingList: Boolean = false,
  val singleWindow: MirrorSingleWindow? = null,
  /** The installed-app section, when this catalog carries one; never part of [singleWindow]. */
  val installedApps: MirrorInstalledCatalog? = null,
  val launchID: String? = null,
  /** Null when absent or not one exact known shape: control then never admits it. */
  val active: MirrorActiveSource? = null,
  /** The Mac's advertised CFBundleShortVersionString; null when it sends none. */
  val hostVersion: String? = null,
  val mirrorAudio: MirrorAudioOffer? = null,
)

sealed interface MirrorSingleWindow {
  /** The Mac offers its one-window path; [version] is the negotiated shape (1 or 2). */
  data class Offered(val version: Int = 1) : MirrorSingleWindow
  data class Pending(
    val request: String,
    val version: Int = 1,
    /**
     * Version 2 only: the Mac's frozen exact choices. Null while loading,
     * empty when no window is available, never replaced once published.
     */
    val choices: List<MirrorWindowChoice>? = null,
  ) : MirrorSingleWindow
  data class Granted(
    val request: String, val windowId: Long, val pictureScope: String, val bundleID: String,
    val version: Int = 1,
    /** Version 2 only: scoped input is actually available for this window. */
    val control: Boolean = false,
  ) : MirrorSingleWindow
}

/** One exact version 2 window choice, valid only inside its offer. */
data class MirrorWindowChoice(val id: String, val app: String, val title: String)

/**
 * One installed app the Mac offers for opening beside the exact windows. The
 * id is the Mac's per-offer opaque UUID; no bundle id, path or pid is kept.
 * [iconPNG] is the catalog's base64 icon when it fits the Mac's own bound.
 */
data class MirrorInstalledApp(val id: String, val app: String, val iconPNG: String? = null)

/**
 * The installed-app section of one exact catalog, read from the ordinary
 * picker's `windowPicker` object while its catalog is "installed". It stays
 * apart from [MirrorWindowChoice], which is exactly id, app and title.
 */
data class MirrorInstalledCatalog(val offer: String?, val apps: List<MirrorInstalledApp>)

/** The Mac's frozen version 2 window choices, published while they are available. */
data class MirrorWindowOffer(val offerId: String, val choices: List<MirrorWindowChoice>)

/** The host's `ViewerModes.State`: one offer generation and what it offers. */
data class MirrorViewerModeState(
  val generation: String,
  val offered: List<String>,
  val active: String?,
  val note: String?,
  val mirror: MirrorMirrorGrant?,
) {
  val offersMirror: Boolean get() = "mirror" in offered
  val deniedPermission: String? get() = when (note) {
    "permission:screenRecording" -> "screenRecording"
    "permission:accessibility" -> "accessibility"
    else -> null
  }

  /**
   * The Mac's own words for the person, when it has any. A permission token is
   * not words (Sources already names it) and a blank note says nothing.
   */
  val spokenNote: String? get() = note?.takeIf {
    it.isNotBlank() && !it.trim().startsWith("permission:")
  }
}

/** The host's `ViewerModes.Mirror`: the display offer and this connection's grants. */
data class MirrorMirrorGrant(
  val displays: List<Display>,
  val display: String,
  val canControl: Boolean,
  val controlScope: String?,
  val inputPaused: Boolean?,
  val pictureScope: String?,
  val automaticControl: Boolean?,
  /** mirrorControlConsent 1: the Mac's control offer or decision, never a grant by itself. */
  val controlConsent: MirrorControlConsent? = null,
  val fieldTap: Boolean = false,
  val onlyDisplay: Boolean? = null,
  /** Why this viewer has no control offer: "taken", "stopped" or a newer Mac's code. Never an offer. */
  val controlHold: String? = null,
  /** The Mac's Spaces offer for the shown display; a malformed one is no offer. */
  val spaces: MirrorSpacesOffer? = null,
) {
  data class Display(val id: String, val name: String, val role: String?)

  /**
   * The host's own validity rule (`ViewerMirrorState.valid`). The host also
   * checks `workspaces`, which this subtree does not decode (review L3): a
   * drift risk only, since the host never emits an invalid one. Identifiers
   * are nonzero and distinct: the input scope is never the display, the
   * picture or an offered display.
   */
  val valid: Boolean
    get() {
      val ids = displays.map { it.id }
      val scope = controlScope
      return ids.size <= MAX_DISPLAYS && ids.toSet().size == ids.size && display in ids &&
        ids.all { isDisplayID(it) } &&
        (scope == null ||
          (canControl && isDisplayID(scope) && scope != display && scope != pictureScope && scope !in ids)) &&
        (pictureScope == null ||
          (isDisplayID(pictureScope) && pictureScope != display && pictureScope != scope && pictureScope !in ids))
    }

  companion object {
    const val MAX_DISPLAYS = 32
    const val ZERO_UUID = "00000000-0000-0000-0000-000000000000"

    /** Lowercase 8-4-4-4-12 UUID, 36 ASCII bytes (`ScopedField.validToken`). */
    fun isLowercaseUUID(token: String): Boolean {
      if (token.length != 36 || token.toByteArray(Charsets.UTF_8).size != 36) return false
      return try {
        java.util.UUID.fromString(token).toString() == token
      } catch (_: IllegalArgumentException) {
        false
      }
    }

    fun isDisplayID(id: String): Boolean = isLowercaseUUID(id) && id != ZERO_UUID
  }
}

/**
 * Parses a kind 2 payload. Null when it is not the host's JSON.
 *
 * Strict like Swift's `Decodable`: a key that is present with the wrong type
 * rejects the whole list, rather than reading as absent and letting the
 * caller fall back to legacy. `org.json`'s `getString`/`getBoolean` coerce, so
 * the value is type-checked first.
 */
fun parseMirrorWindowList(payload: ByteArray): MirrorWindowList? = try {
  val text = payload.decodeToString(throwOnInvalidSequence = true)
  // Depth is stack depth to org.json's recursive parser: refuse it on the raw
  // text before parsing, then match the exact shape back below.
  require(TerminalJson.depthWithin(text))
  val root = JSONObject(text)
  // Android's JSONObject collapses duplicate members, so the raw text is
  // matched back to the parsed shape for every list, not only singleWindow.
  requireWindowJson(text, root, maxDepth = MAX_WINDOW_JSON_DEPTH)
  val modes = root.strictObjectOrNull("viewerModes")
  val state = modes?.let(::parseMirrorViewerModeState)
  val single = if (modes != null && modes.has("singleWindow")) {
    parseSingleWindow(root, modes, requireNotNull(state))
  } else null
  val active = parseActiveSource(root)
  MirrorWindowList(
    macName = root.strictString("macName"),
    mirrorAudio = MirrorAudioOffer.parse(root),
    windows = parseMirrorWindows(root.getJSONArray("windows")),
    viewerModes = state,
    singleWindow = single,
    installedApps = parseInstalledCatalog(root),
    launchID = if (single != null && root.has("launchID")) root.uuid("launchID") else null,
    locked = root.strictBooleanOrNull("locked"),
    offConsole = root.strictBooleanOrNull("offConsole"),
    scopedWindow = root.strictBooleanOrNull("scopedWindow"),
    isPreOfferWaitingList = root.opt("scopedWindow") == true &&
      root.getJSONArray("windows").length() == 0 && !root.has("viewerModes") &&
      (!root.has("locked") || root.opt("locked") == false) &&
      (!root.has("offConsole") || root.opt("offConsole") == false) &&
      active == MirrorActiveSource.None,
    active = active,
    hostVersion = if (root.has("hostVersion")) root.strictString("hostVersion") else null,
  )
} catch (_: Exception) {
  null
}

/**
 * The top-level `active` object in its one exact known shape. Anything else
 * is null, which no control path admits: a malformed selection is not a
 * desktop.
 */
private fun parseActiveSource(root: JSONObject): MirrorActiveSource? {
  if (!root.has("active") || root.isNull("active")) return null
  val active = root.get("active") as? JSONObject ?: return null
  if (active.length() != 1) return null
  if (active.has("none")) {
    return if ((active.get("none") as? JSONObject)?.length() == 0) MirrorActiveSource.None else null
  }
  if (active.has("desktop")) {
    return if ((active.get("desktop") as? JSONObject)?.length() == 0) MirrorActiveSource.Desktop else null
  }
  if (active.has("window")) {
    val window = active.get("window") as? JSONObject ?: return null
    if (window.length() != 1) return null
    val id = window.opt("_0")
    return if (id is Int || id is Long) MirrorActiveSource.Window((id as Number).toLong()) else null
  }
  return null
}

// Android's JSONObject accepts duplicate names, comments, unquoted strings and trailing data.
// Match the negotiated shape back to its wire tokens, including each object's exact member count.
private val windowString = Regex(""""(?:[^"\\\x00-\x1f]|\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4}))*+"""")

private val windowNumber = Regex("""-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?""")

/** Root plus five nested values: viewerModes → mirror → displays → one display entry. */
private const val MAX_WINDOW_JSON_DEPTH = 6

/** The host's own bounds for one version 2 pending choice. */
private const val MAX_WINDOW_CHOICES = 64
private const val MAX_WINDOW_APP_BYTES = 128
private const val MAX_WINDOW_TITLE_BYTES = 256

/** The picker's installed catalog: 48 choices on each of at most 10 pages. */
private const val MAX_INSTALLED_APPS = 48 * 10

/** The Mac's own icon bound: a 56 px PNG of at most 13 KiB, base64 encoded. */
private const val MAX_INSTALLED_ICON_BYTES = ((13 * 1024 + 2) / 3) * 4

internal fun requireWindowJson(text: String, root: JSONObject, maxDepth: Int) {
  var offset = 0
  fun whitespace() {
    while (offset < text.length && text[offset] in " \t\r\n") offset++
  }
  fun consume(token: String) {
    whitespace()
    require(text.startsWith(token, offset))
    offset += token.length
  }
  fun stringToken(): String {
    whitespace()
    val token = requireNotNull(windowString.matchAt(text, offset))
    offset = token.range.last + 1
    return token.value
  }
  fun numberToken() {
    whitespace()
    val token = requireNotNull(windowNumber.matchAt(text, offset))
    offset = token.range.last + 1
  }
  fun checkValue(value: Any, depth: Int) {
    require(depth <= maxDepth)
    when (value) {
      is JSONObject -> {
        consume("{")
        repeat(value.length()) {
          if (it > 0) consume(",")
          val key = org.json.JSONTokener(stringToken()).nextValue() as String
          consume(":")
          checkValue(value.get(key), depth + 1)
        }
        consume("}")
      }
      is JSONArray -> {
        consume("[")
        repeat(value.length()) {
          if (it > 0) consume(",")
          checkValue(value.get(it), depth + 1)
        }
        consume("]")
      }
      is String -> stringToken()
      is Boolean, JSONObject.NULL -> consume(value.toString())
      is Number -> numberToken()
      else -> throw IllegalArgumentException("window value")
    }
  }
  checkValue(root, 0)
  whitespace()
  require(offset == text.length)
}

private val singleWindowFields = setOf(
  "macName", "windows", "active", "scopedWindow", "viewerModes", "locked", "offConsole",
  "launchID", "hostVersion", "protocol", "windowPicker",
)

private fun JSONObject.uuid(key: String) = strictString(key).also { require(MirrorMirrorGrant.isDisplayID(it)) }

// Android's JSONObject.getLong also accepts strings and truncates floating point numbers.
private fun JSONObject.positiveInteger(key: String, maximum: Long): Long {
  val value = get(key)
  require(value is Int || value is Long)
  return (value as Number).toLong().also { require(it in 1L..maximum) }
}

internal data class MirrorFieldFocus(val scope: String, val seq: Long, val state: String, val tap: String?) {
  companion object {
    const val MAX_BYTES = 512

    fun parse(payload: ByteArray): MirrorFieldFocus? = try {
      require(payload.size <= MAX_BYTES)
      val text = payload.decodeToString(throwOnInvalidSequence = true)
      require(TerminalJson.depthWithin(text))
      val json = JSONObject(text)
      requireWindowJson(text, json, maxDepth = 2)
      val state = json.strictString("state")
      require(state == "text" || state == "secure" || state == "none")
      val tap = if (json.has("fieldTap")) json.uuid("fieldTap") else null
      require(tap == null || state == "text")
      if (json.has("frame")) {
        require(state == "text")
        val frame = json.getJSONObject("frame")
        fun number(key: String) = requireNotNull(frame.get(key) as? Number).toDouble()
        val x = number("x")
        val y = number("y")
        val width = number("width")
        val height = number("height")
        require(x >= 0 && y >= 0 && width > 0 && height > 0 && x + width <= 1 && y + height <= 1)
      }
      MirrorFieldFocus(json.uuid("scope"), json.positiveInteger("seq", Long.MAX_VALUE), state, tap)
    } catch (_: Exception) {
      null
    }
  }
}

private fun parseSingleWindow(root: JSONObject, modes: JSONObject, state: MirrorViewerModeState): MirrorSingleWindow {
  require(root.keys().asSequence().all { it in singleWindowFields })
  require(root.opt("scopedWindow") == true)
  for (flag in listOf("locked", "offConsole")) require(!root.has(flag) || root.get(flag) == false)
  if (root.has("protocol")) root.positiveInteger("protocol", Int.MAX_VALUE.toLong())
  if (root.has("hostVersion")) root.strictString("hostVersion")
  require(MirrorMirrorGrant.isDisplayID(state.generation))
  require("windows" in state.offered && state.offered.distinct() == state.offered)
  require(state.offered.all { it == "mirror" || it == "windows" })
  val single = modes.getJSONObject("singleWindow")
  val version = single.opt("version") as? Int ?: throw IllegalArgumentException("version")
  require(version == 1 || version == 2)
  val active = root.getJSONObject("active")
  val windows = root.getJSONArray("windows")
  require(active.length() == 1)
  val phase = single.strictString("phase")
  if (phase != "granted") {
    val refused = phase == "pending" && version == 2 && single.optJSONArray("choices")?.length() == 0 &&
      state.offered == listOf("windows") && state.deniedPermission == "screenRecording"
    require(modes.length() == (if (refused) 4 else 3) && windows.length() == 0 && active.getJSONObject("none").length() == 0)
    if (phase == "offered") {
      require(single.length() == 2)
      return MirrorSingleWindow.Offered(version)
    }
    val hasChoices = version == 2 && single.has("choices")
    require(phase == "pending" && single.length() == (if (hasChoices) 4 else 3))
    val request = single.uuid("request")
    require(request != state.generation)
    val choices = if (hasChoices) {
      parseWindowChoices(single.getJSONArray("choices"), request, state.generation)
    } else null
    return MirrorSingleWindow.Pending(request, version, choices)
  }
  // Choices belong to a pending offer only.
  require(!single.has("choices"))
  require(modes.length() == 4 && state.active == "windows")
  val hasControl = version == 2 && single.has("control")
  require(single.length() == (if (hasControl) 6 else 5))
  val request = single.uuid("request")
  val scope = single.uuid("pictureScope")
  require(request != state.generation && scope != request && scope != state.generation)
  val id = single.positiveInteger("windowId", 0xffff_ffffL)
  val source = active.getJSONObject("window")
  require(source.length() == 1 && source.positiveInteger("_0", 0xffff_ffffL) == id)
  require(windows.length() == 1)
  val info = windows.getJSONObject(0)
  require(info.length() == 6 && info.positiveInteger("id", 0xffff_ffffL) == id)
  info.positiveInteger("width", Int.MAX_VALUE.toLong())
  info.positiveInteger("height", Int.MAX_VALUE.toLong())
  // Present only when scoped input is actually available; a false is malformed.
  if (hasControl) require(single.get("control") == true)
  return MirrorSingleWindow.Granted(request, id, scope, info.strictString("bundleID"), version, hasControl)
}

/**
 * The Mac's version 2 choices: at most [MAX_WINDOW_CHOICES] exact objects,
 * fresh unique lowercase nonzero UUIDs distinct from the request and the
 * pending generation, a nonempty app, and a title within the wire bounds.
 */
private fun parseWindowChoices(
  array: JSONArray, request: String, generation: String,
): List<MirrorWindowChoice> {
  require(array.length() <= MAX_WINDOW_CHOICES)
  val ids = mutableSetOf<String>()
  return List(array.length()) { index ->
    val choice = array.get(index) as? JSONObject ?: throw IllegalArgumentException("choice")
    require(choice.length() == 3)
    val id = choice.uuid("id")
    require(id != request && id != generation && ids.add(id))
    val app = choice.strictString("app")
    require(app.toByteArray(Charsets.UTF_8).size in 1..MAX_WINDOW_APP_BYTES)
    val title = choice.strictString("title")
    require(title.toByteArray(Charsets.UTF_8).size <= MAX_WINDOW_TITLE_BYTES)
    MirrorWindowChoice(id, app, title)
  }
}

/** The picker's installed rows, or null when this catalog is not the installed one. */
private fun parseInstalledCatalog(root: JSONObject): MirrorInstalledCatalog? =
  root.optJSONObject("windowPicker")?.let(::parseInstalledPicker)

/** One picker object's installed section, whether nested in a list or sent on its own. */
private fun parseInstalledPicker(picker: JSONObject): MirrorInstalledCatalog? {
  if (picker.opt("catalog") != "installed") return null
  val offer = (picker.opt("offer") as? String)?.takeIf { MirrorMirrorGrant.isDisplayID(it) }
  if (!picker.has("choices") || picker.isNull("choices")) {
    return MirrorInstalledCatalog(offer, emptyList())
  }
  val choices = picker.optJSONArray("choices") ?: return null
  if (choices.length() > MAX_INSTALLED_APPS) return null
  val ids = mutableSetOf<String>()
  val apps = ArrayList<MirrorInstalledApp>(choices.length())
  for (index in 0 until choices.length()) {
    val choice = choices.opt(index) as? JSONObject ?: return null
    val id = choice.opt("id") as? String ?: return null
    if (!MirrorMirrorGrant.isDisplayID(id) || !ids.add(id)) return null
    val app = choice.opt("app") as? String ?: return null
    if (app.toByteArray(Charsets.UTF_8).size !in 1..MAX_WINDOW_APP_BYTES) return null
    val icon = (choice.opt("iconPNG") as? String)?.takeIf {
      it.toByteArray(Charsets.UTF_8).size <= MAX_INSTALLED_ICON_BYTES
    }
    apps += MirrorInstalledApp(id, app, icon)
  }
  return MirrorInstalledCatalog(offer, apps)
}

/**
 * Kind 202 `open`: exactly the three string keys `action`, `offer` and `id`,
 * with action "open". Both ids are canonical nonzero lowercase UUIDs and
 * differ; anything else composes nothing, so no ask is sent at all.
 */
fun mirrorInstalledOpenAsk(offer: String, id: String): ByteArray? {
  if (!MirrorMirrorGrant.isDisplayID(offer) || !MirrorMirrorGrant.isDisplayID(id)) return null
  if (offer == id) return null
  return JSONObject()
    .put("action", "open")
    .put("offer", offer)
    .put("id", id)
    .toString()
    .toByteArray(Charsets.UTF_8)
}

/**
 * Kind 202 `request`: exactly the two keys `action` and `allApps`, both values
 * fixed. No offer, id, page, icons or bundle id rides it.
 */
fun mirrorInstalledCatalogAsk(): ByteArray =
  JSONObject()
    .put("action", "request")
    .put("allApps", true)
    .toString()
    .toByteArray(Charsets.UTF_8)

/**
 * Kind 202, in: the Mac's one answer to an open ask. It echoes the offer and
 * row id of that ask, names one known result and may carry the Mac's bounded
 * sentence. It never carries a window, a grant or a picture.
 */
data class MirrorInstalledOpenReply(
  val offer: String,
  val id: String,
  val outcome: String,
  val note: String? = null,
)

/** The Mac's own reply bound and sentence bound (`InstalledChooserReply`). */
private const val MAX_INSTALLED_REPLY_BYTES = 512
private const val MAX_INSTALLED_NOTE_CHARS = 160

private fun parseInstalledOpenReply(root: JSONObject): MirrorInstalledOpenReply? {
  return try {
    require(root.get("version") == 1)
    require(root.keys().asSequence().all { it in setOf("version", "offer", "id", "result", "note") })
    val offer = root.get("offer") as? String ?: return null
    val id = root.get("id") as? String ?: return null
    require(MirrorMirrorGrant.isDisplayID(offer) && MirrorMirrorGrant.isDisplayID(id) && offer != id)
    val outcome = root.get("result") as? String ?: return null
    require(outcome == "opened" || outcome == "alreadyOpen" || outcome == "couldNotOpen")
    val note = if (root.has("note") && !root.isNull("note")) {
      (root.get("note") as? String ?: return null).take(MAX_INSTALLED_NOTE_CHARS)
    } else null
    MirrorInstalledOpenReply(offer, id, outcome, note)
  } catch (_: Exception) {
    null
  }
}

/** Kind 202, in: the installed catalog, the Mac's open answer, or neither. */
sealed interface MirrorInstalledInbound {
  data class Catalog(val catalog: MirrorInstalledCatalog) : MirrorInstalledInbound

  /** [reply] is null when the Mac's answer is malformed: the ask is couldNotOpen. */
  data class Open(val reply: MirrorInstalledOpenReply?) : MirrorInstalledInbound
}

/**
 * One kind 202 payload from the Mac. A catalog carries `catalog`; an open
 * answer carries `version` or `result` and is held to its own small bound.
 * Anything else is ignored, and a malformed answer stays an answer (null
 * reply) rather than silence, so the waiting call settles.
 */
fun parseInstalledInbound(payload: ByteArray): MirrorInstalledInbound? = try {
  val text = payload.decodeToString(throwOnInvalidSequence = true)
  require(TerminalJson.depthWithin(text))
  val root = JSONObject(text)
  requireWindowJson(text, root, maxDepth = 3)
  when {
    root.has("catalog") -> parseInstalledPicker(root)?.let { MirrorInstalledInbound.Catalog(it) }
    root.has("version") || root.has("result") -> {
      require(payload.size <= MAX_INSTALLED_REPLY_BYTES)
      MirrorInstalledInbound.Open(parseInstalledOpenReply(root))
    }
    else -> null
  }
} catch (_: Exception) {
  null
}

private fun parseMirrorWindows(array: JSONArray): List<MirrorWindow> =
  List(array.length()) { index ->
    val window = array.get(index) as? JSONObject ?: throw IllegalArgumentException("window")
    MirrorWindow(
      id = window.getLong("id"),
      title = window.strictString("title"),
      appName = window.strictString("appName"),
      bundleID = window.strictString("bundleID"),
      width = window.getInt("width"),
      height = window.getInt("height"),
    )
  }

private fun JSONObject.strictString(key: String): String {
  return get(key) as? String ?: throw IllegalArgumentException("not a string: $key")
}

private fun JSONObject.strictStringOrNull(key: String): String? {
  if (!has(key) || isNull(key)) return null
  return strictString(key)
}

private fun JSONObject.strictBooleanOrNull(key: String): Boolean? {
  if (!has(key) || isNull(key)) return null
  return get(key) as? Boolean ?: throw IllegalArgumentException("not a boolean: $key")
}

private fun JSONObject.strictObjectOrNull(key: String): JSONObject? {
  if (!has(key) || isNull(key)) return null
  return get(key) as? JSONObject ?: throw IllegalArgumentException("not an object: $key")
}

private fun parseMirrorViewerModeState(obj: JSONObject): MirrorViewerModeState {
  val offered = obj.getJSONArray("offered")
  return MirrorViewerModeState(
    generation = obj.strictString("generation"),
    offered = List(offered.length()) { index -> offered.get(index) as? String ?: throw IllegalArgumentException("mode") },
    active = obj.strictStringOrNull("active"),
    note = obj.strictStringOrNull("note"),
    mirror = obj.strictObjectOrNull("mirror")?.let(::parseMirrorMirrorGrant),
  )
}

private fun parseMirrorMirrorGrant(obj: JSONObject): MirrorMirrorGrant {
  val displays = obj.getJSONArray("displays")
  return MirrorMirrorGrant(
    displays = List(displays.length()) { index ->
      val display = displays.get(index) as? JSONObject ?: throw IllegalArgumentException("display")
      MirrorMirrorGrant.Display(
        id = display.strictString("id"),
        name = display.strictString("name"),
        role = display.strictStringOrNull("role"),
      )
    },
    display = obj.strictString("display"),
    canControl = obj.strictBooleanOrNull("canControl")
      ?: throw IllegalArgumentException("canControl"),
    controlScope = obj.strictStringOrNull("controlScope"),
    inputPaused = obj.strictBooleanOrNull("inputPaused"),
    pictureScope = obj.strictStringOrNull("pictureScope"),
    automaticControl = obj.strictBooleanOrNull("automaticControl"),
    fieldTap = obj.opt("fieldTap") == 1,
    onlyDisplay = obj.strictBooleanOrNull("onlyDisplay"),
    controlHold = obj.strictStringOrNull("controlHold"),
    // A malformed decision cannot confirm a pending withdrawal.
    controlConsent = if (obj.has(MirrorControlConsent.KEY)) {
      requireNotNull(MirrorControlConsent.parse(obj.opt(MirrorControlConsent.KEY)))
    } else null,
    // A bad Spaces offer is no offer, never a rejected list.
    spaces = MirrorSpacesOffer.parse(obj.optJSONObject("spaces")),
  )
}

internal const val VIRTUAL_DISPLAY_ID = "fbdc8d6e-97a2-4d23-9401-0d3a77bb7231"

/** Kind 216 `ViewerModeRequest` as the host parses it. */
data class MirrorViewerModeRequest(
  val generation: String,
  val mode: String,
  val display: String?,
  val control: Boolean?,
  /** The singleWindow marker: the negotiated version for a windows request. */
  val singleWindow: Int? = null,
) {
  internal fun payload(
    stream: MirrorStreamPreferences? = null,
    pane: MirrorGeometry.Size? = null,
    matchSize: MirrorGeometry.Size? = null,
  ): ByteArray {
    val json = JSONObject().put("generation", generation).put("mode", mode)
    if (stream != null && mode == "mirror" && control != true) {
      json.put("fps", stream.fps)
      if (stream.autoFPS) json.put("autoFPS", true)
      if (stream.maxStreamLongEdge > 0) json.put("maxStreamLongEdge", stream.maxStreamLongEdge)
      matchRequestSize(matchSize, pane, display)?.let { size ->
        json.put("w", size.width.roundToInt().coerceIn(1, 16384))
        json.put("h", size.height.roundToInt().coerceIn(1, 16384))
      }
    }
    if (mode == "windows") {
      require(display == null && control == null)
      json.put("singleWindow", singleWindow ?: 1)
    }
    if (display != null) json.put("display", display)
    if (control != null) json.put("control", control)
    return json.toString().toByteArray(Charsets.UTF_8)
  }
}

/**
 * The `w`/`h` one initial screen request carries: only "Match this device"
 * takes a size, the resting slot when JS laid one out and the live pane
 * otherwise. Null when there is nothing usable to send: the Mac refuses a
 * fresh Match without a size.
 */
internal fun matchRequestSize(
  match: MirrorGeometry.Size?,
  pane: MirrorGeometry.Size?,
  display: String?,
): MirrorGeometry.Size? {
  if (display != VIRTUAL_DISPLAY_ID) return null
  val size = match ?: pane ?: return null
  if (!size.width.isFinite() || !size.height.isFinite() || size.width <= 0 || size.height <= 0) {
    return null
  }
  return MirrorGeometry.Size(
    width = size.width.coerceIn(1.0, 16384.0),
    height = size.height.coerceIn(1.0, 16384.0),
  )
}

/**
 * Composes the kind 216 a screen share sends, or null when this list does
 * not let it. `displayId` null means the display the Mac already shows.
 */
fun mirrorViewerModeRequest(
  windowList: MirrorWindowList,
  displayId: String?,
  control: Boolean?,
): MirrorViewerModeRequest? {
  val modes = windowList.viewerModes ?: return null
  if (!modes.offersMirror || !MirrorMirrorGrant.isDisplayID(modes.generation)) return null
  val mirror = modes.mirror
  if (mirror == null) {
    // A mode switch before any Mirror grant: no display to name, and the
    // host cannot give Control without one. An explicit view-only is kept;
    // null alone lets the host's automatic Control decide
    // (`HostViewerModeSession.begin`).
    if (displayId != null || control == true) return null
    return MirrorViewerModeRequest(modes.generation, "mirror", null, control)
  }
  if (!mirror.valid) return null
  val display = displayId ?: mirror.display
  if (mirror.displays.none { it.id == display }) return null
  // One rule with what `getSources` publishes: Control needs the grant
  // and unpaused input.
  if (control == true && (!mirror.canControl || mirror.inputPaused == true)) return null
  return MirrorViewerModeRequest(modes.generation, "mirror", display, control)
}

/**
 * What one kind 2 lets this connection do, by a single rule for what
 * `getSources` publishes and what `shareScreen`/`stopSharing` send.
 */
data class MirrorEligibility(
  val share: Share = Share.NONE,
  val displayId: String? = null,
  val displays: List<MirrorMirrorGrant.Display> = emptyList(),
  val canControl: Boolean = false,
  val inputPaused: Boolean = false,
  val windowOffered: Boolean = false,
) {
  enum class Share { NONE, LEGACY_DESKTOP, VIEWER_MODE }
}

/**
 * Classifies the host catalog. Mirror sessions admit only the viewer-mode
 * result. A locked or off-console Mac offers nothing, and a scoped list
 * without viewer modes cannot be treated as a legacy Desktop offer.
 */
fun mirrorEligibility(list: MirrorWindowList): MirrorEligibility {
  if (list.locked == true || list.offConsole == true) return MirrorEligibility()
  val modes = list.viewerModes
  if (modes == null) {
    return if (list.scopedWindow == true) {
      MirrorEligibility()
    } else {
      MirrorEligibility(share = MirrorEligibility.Share.LEGACY_DESKTOP)
    }
  }
  if (!modes.offersMirror || !MirrorMirrorGrant.isDisplayID(modes.generation)) {
    return MirrorEligibility()
  }
  val mirror = modes.mirror
  if (mirror != null && !mirror.valid) return MirrorEligibility()
  return MirrorEligibility(
    share = MirrorEligibility.Share.VIEWER_MODE,
    displayId = mirror?.display,
    displays = mirror?.displays ?: emptyList(),
    canControl = mirror?.canControl == true && mirror?.inputPaused != true,
    inputPaused = mirror?.inputPaused == true,
    windowOffered = "windows" in modes.offered,
  )
}

/**
 * The one catalog shape that can carry Mac-approved control: an active full
 * Desktop Mirror selection, unlocked and on-console, with no window list and
 * no singleWindow grant, whose identifiers are all nonzero and distinct.
 * Null for anything else, including a top-level `none`, a missing `active`,
 * an automatic-control offer, or a request/scope that reuses another id.
 * Legacy viewing and singleWindow parsing never go through this.
 */
fun mirrorControlDesktop(list: MirrorWindowList): MirrorMirrorGrant? {
  if (list.scopedWindow != true) return null
  if (list.locked == true || list.offConsole == true) return null
  if (list.active != MirrorActiveSource.Desktop) return null
  if (list.windows.isNotEmpty() || list.singleWindow != null) return null
  val modes = list.viewerModes ?: return null
  if (modes.active != "mirror" || !modes.offersMirror) return null
  if (!MirrorMirrorGrant.isDisplayID(modes.generation)) return null
  val mirror = modes.mirror ?: return null
  if (!mirror.valid || mirror.inputPaused == true || mirror.automaticControl == true) return null
  if (mirror.display == modes.generation) return null
  // The offer generation is never the picture it offers.
  if (mirror.pictureScope == modes.generation) return null
  val scope = mirror.controlScope
  if (scope != null && (scope == modes.generation || scope == mirror.pictureScope)) return null
  val request = when (val consent = mirror.controlConsent) {
    is MirrorControlConsent.Pending -> consent.request
    is MirrorControlConsent.Granted -> consent.request
    is MirrorControlConsent.Offered, null -> null
  }
  if (request != null && (request == modes.generation || request == mirror.display ||
      request == mirror.pictureScope || request == scope)) return null
  // A granted decision needs its own distinct sibling scope.
  if (mirror.controlConsent is MirrorControlConsent.Granted && (scope == null || scope == request)) return null
  return mirror
}

/** The host's `Source` (kind 6), in the JSON the Kotlin protocol writes. */
sealed interface MirrorStreamSource {
  data object None : MirrorStreamSource
  data object Desktop : MirrorStreamSource
  data class Window(val id: Long) : MirrorStreamSource

  fun payload(): ByteArray {
    val json = when (this) {
      None -> JSONObject().put("none", JSONObject())
      Desktop -> JSONObject().put("desktop", JSONObject())
      is Window -> JSONObject().put("window", JSONObject().put("_0", id))
    }
    return json.toString().toByteArray(Charsets.UTF_8)
  }
}

/**
 * A touch aimed at the Mac, encoded as the host's `InputEvent` (kind 8).
 * Positions and deltas are fractions of the streamed frame (0…1), so the
 * host maps them onto the source wherever the Mac window sits (`Input.swift`).
 * The JSON matches the host decoder exactly: `{"pointer":{"_0":action,…}}`
 * and `{"scroll":{"x":…,"y":…,"dx":…,"dy":…}}`. A tap is leftDown + leftUp;
 * a hold sends nothing new — the down stays held. A later round binds the
 * offer-driven cases (text, key, gestures); pointer and scroll are fixed.
 */
sealed interface MirrorInput {
  data class Pointer(val action: String, val x: Double, val y: Double) : MirrorInput
  data class Scroll(val x: Double, val y: Double, val dx: Double, val dy: Double) : MirrorInput

  fun payload(): ByteArray {
    val json = JSONObject()
    when (this) {
      is Pointer -> json.put(
        "pointer",
        JSONObject().put("_0", action).put("x", x).put("y", y),
      )
      is Scroll -> json.put(
        "scroll",
        JSONObject().put("x", x).put("y", y).put("dx", dx).put("dy", dy),
      )
    }
    return json.toString().toByteArray()
  }
}

/**
 * One immutable connection handle. Closing it only revokes this socket.
 * Recheck authorization at write admission, after any adapter-side wait
 * and immediately before committing a packet. Call once per packet.
 * A closed link rejects writes and close is idempotent.
 */
interface MirrorLink {
  suspend fun send(kind: MirrorWireKind, payload: ByteArray?, authorize: suspend () -> Boolean)
  suspend fun sendMic(payload: ByteArray, sampleTime: Double, authorize: suspend () -> Boolean) =
    send(MirrorWireKind.MICROPHONE, payload, authorize)
  /**
   * Send with an absolute deadline instead of the link's ordinary write
   * timeout. A caller that already holds a shorter handshake deadline bounds
   * the write itself with it; links that do not carry deadlines fall back to
   * [send].
   */
  suspend fun sendBefore(
    kind: MirrorWireKind,
    payload: ByteArray?,
    deadline: Long,
    authorize: suspend () -> Boolean,
  ) {
    send(kind, payload, authorize)
  }
  /**
   * Revoke this link and cancel its queued writes before returning within
   * the adapter's bounded close deadline. Safe to call more than once.
   */
  suspend fun close()
}

interface MirrorTransport {
  /**
   * Open an authenticated, paired LAN session. Send hello first with Mirror
   * negotiation enabled and automatic Control omitted. Each bounded open binds
   * its callbacks to this socket and owner, in wire order. Success returns a new
   * link. A failed open cleans up its own socket.
   */
  suspend fun open(
    macId: String,
    owner: Int,
    onMessage: suspend (MirrorInbound) -> Unit,
    onClose: suspend (MirrorGoodbye) -> Unit,
  ): MirrorLink
}

/**
 * Optional link capability: each matched ping round trip, in monotonic
 * milliseconds, reported from the reader as it is measured. A link that never
 * probes (the dedicated Terminal) does not implement it.
 */
internal interface MirrorRoundTripLink {
  var onRoundTrip: ((at: Long, rttMillis: Long) -> Unit)?
}

/** Read by the adapter from the wire header of this link. */
data class MirrorInbound(
  val owner: Int,
  val kind: MirrorWireKind,
  val payload: ByteArray,
  val isKeyframe: Boolean = false,
)

data class MirrorGoodbye(
  /** The host's own line for the person, shown as written. */
  val message: String?,
  /**
   * Whether the module may reconnect by itself (sleep, restart, a route
   * change) or the close is final until the caller connects again.
   */
  val mayReconnect: Boolean,
  val removed: Boolean = false,
  /**
   * True when this link died before the host said anything (read failure,
   * EOF, protocol error). A host goodbye is always false.
   */
  val transportLost: Boolean = false,
  val windowClosed: Boolean = false,
  /** The Mac's reason code from kind 22, kept verbatim (Goodbye, StreamProtocol). */
  val hostReason: String? = null,
) {
  /**
   * The close reason this host goodbye names, for the reasons the phone has
   * copy for. Null keeps the generic close: an unknown reason is never guessed.
   */
  val closeReason: String?
    get() = when (hostReason) {
      "quit" -> "macQuit"
      "sleep" -> "macSleeping"
      "restarting" -> "macRestarting"
      "busy" -> "busy"
      "pairingRequired" -> "pairingRequired"
      "update" -> "updateRequired"
      "removed" -> "removed"
      "windowClosed" -> "windowClosed"
      // Remote Access or internet access was turned off: the Mac closed on
      // purpose. Keep it apart from `refused`, which is a missing Home route,
      // a blocked route retry or an offer timeout.
      "remoteOff", "internetOff" -> "remoteAccessOff"
      else -> null
    }
}

/**
 * The HEVC decoder seam. The native HEVC decoder is not in this repo: the
 * view draws through this interface, and a stub reports no picture until a
 * decoder lands. `requestKeyframe` sends kind 44, at most once a second per
 * interruption, when the picture was interrupted.
 */
interface MirrorFrameDecoder {
  /** The latest decoded picture's stream size in pixels. Null: draw nothing. */
  val pictureSize: MirrorGeometry.Size?

  /** Feed one kind 0/1 payload. True when a frame came out of it. */
  fun decode(data: ByteArray, kind: MirrorWireKind): Boolean

  /**
   * A later frame of the same share changed size. Not readiness: the view
   * applies §5.5 to its current zoom and pan.
   */
  var onPictureSizeChanged: ((MirrorGeometry.Size) -> Unit)?
  suspend fun requestKeyframe()
  var onFirstFrame: ((MirrorGeometry.Size) -> Unit)?
}

/**
 * Round 1 stand-in: no decoder, no picture, no drawing. `getViewport()`
 * reports the empty viewport and commands resolve against it, so the zoom
 * model is testable end to end before the decoder lands.
 */
class UnavailableFrameDecoder : MirrorFrameDecoder {
  override val pictureSize: MirrorGeometry.Size? = null
  override var onPictureSizeChanged: ((MirrorGeometry.Size) -> Unit)? = null
  override var onFirstFrame: ((MirrorGeometry.Size) -> Unit)? = null
  private val mutex = Mutex()
  private var lastKeyframeRequest = 0L
  var keyframeRequests = 0
    private set

  override fun decode(data: ByteArray, kind: MirrorWireKind): Boolean = false

  override suspend fun requestKeyframe() {
    mutex.withLock {
      // At most one kind 44 a second per interruption (§7.1).
      val now = System.currentTimeMillis()
      if (now - lastKeyframeRequest < 1000) return
      lastKeyframeRequest = now
      keyframeRequests += 1
    }
  }
}
