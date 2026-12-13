package sill.protocol

import java.util.Collections

/** Presentation modes advertised by the paired Mac for this connection. */
object ViewerModes {
    internal const val KEY = "viewerModes"
    internal const val AUTOMATIC_CONTROL_KEY = "mirrorAutomaticControl"
    internal const val VERSION = 1
    private const val MAX_REQUEST_BYTES = 256
    private const val MAX_SPACES = 32
    internal const val MAX_MIRROR_INPUT_EVENTS = 32
    private const val ZERO_UUID = "00000000-0000-0000-0000-000000000000"
    private const val KEY_MODIFIERS = Modifiers.SHIFT or Modifiers.CONTROL or Modifiers.OPTION or Modifiers.COMMAND
    private val modes = setOf("mirror", "windows", "terminal")

    data class Display(val id: String, val name: String, val role: String? = null)
    data class Spaces(val revision: String, val current: String, val ids: List<String>)
    data class WorkspaceDisplay(val display: String, val current: String, val ids: List<String>)
    data class Workspaces(val revision: String, val displays: List<WorkspaceDisplay>)

    /** [canControl] permits requesting Control. Only [controlScope] permits sending input. */
    data class Mirror(
        val displays: List<Display>, val display: String, val canControl: Boolean, val controlScope: String?,
        val spaces: Spaces? = null,
        val inputPaused: Boolean = false,
        val pictureScope: String? = null,
        val automaticControl: Boolean = false,
        val workspaces: Workspaces? = null,
        /** The host echoes this viewer's tagged releases for [controlScope] (`ScopedFieldTap.MIRROR_GENERATION`). */
        val fieldTap: Boolean = false,
    )

    data class State(
        val generation: String,
        val offered: Set<String>,
        val active: String?,
        val note: String?,
        val mirror: Mirror? = null,
    ) {
        val mirrorPictureScope: String?
            get() = if (active == "mirror") mirror?.pictureScope ?: generation else null
    }

    internal fun parse(value: Map<String, Any?>?): State? {
        val offer = value ?: return null
        val generation = offer.str("generation")?.takeIf(ScopedField::validToken) ?: return null
        val offered = offer.list("offered") ?: return null
        if (offered.size > modes.size) return null
        val recognized = modes.filterTo(linkedSetOf()) { it in offered }
        if (recognized.size != offered.size) return null
        val active = offer["active"]
        if (active != null && (active !is String || active !in modes)) return null
        val note = offer["note"]
        if (note != null && note !is String) return null
        return State(generation, Collections.unmodifiableSet(recognized), active,
            note?.let { SafeText.label(it, 160) }?.takeIf { it.isNotEmpty() },
            if (active == "mirror" && "mirror" in recognized) parseMirror(offer.obj("mirror"), generation) else null)
    }

    private fun validMirrorID(id: String): Boolean = id != ZERO_UUID && ScopedField.validToken(id)

    private fun parseMirror(value: Map<String, Any?>?, generation: String): Mirror? {
        val mirror = value ?: return null
        val selected = mirror.str("display")?.takeIf(::validMirrorID) ?: return null
        val canControl = mirror.bool("canControl") ?: return null
        val controlScope = if ("controlScope" in mirror) {
            if (!canControl) return null
            mirror.str("controlScope")?.takeIf(::validMirrorID) ?: return null
        } else null
        val pictureScope = if ("pictureScope" in mirror) {
            mirror.str("pictureScope")?.takeIf(::validMirrorID) ?: return null
        } else null
        val displays = mirror.list("displays") ?: return null
        val parsed = linkedMapOf<String, Display>()
        for (entry in displays) {
            val display = entry as? Map<*, *> ?: return null
            val id = (display["id"] as? String)?.takeIf(::validMirrorID) ?: return null
            val name = (display["name"] as? String)?.let { SafeText.label(it) }?.takeIf { it.isNotEmpty() } ?: return null
            val role = if ("role" in display) (display["role"] as? String ?: return null) else null
            if (parsed.put(id, Display(id, name, role)) != null) return null
        }
        if (selected !in parsed || controlScope == generation || controlScope in parsed ||
            (pictureScope != null && (pictureScope == controlScope || pictureScope in parsed))) return null
        return Mirror(Collections.unmodifiableList(parsed.values.toList()), selected, canControl, controlScope,
            parseSpaces(mirror.obj("spaces")), inputPaused = "inputPaused" in mirror && mirror.bool("inputPaused") != false,
            pictureScope = pictureScope, automaticControl = mirror.bool("automaticControl") == true,
            workspaces = parseWorkspaces(mirror.obj("workspaces"), parsed.keys),
            fieldTap = controlScope != null && mirror["fieldTap"] == ScopedFieldTap.MIRROR_GENERATION.toLong())
    }

    private fun parseWorkspaces(value: Map<String, Any?>?, displays: Set<String>): Workspaces? {
        val catalog = value ?: return null
        val revision = catalog.str("revision")?.takeIf(ScopedField::validToken) ?: return null
        val rows = catalog.list("displays")?.takeIf { it.size in 1..32 } ?: return null
        val seen = hashSetOf<String>()
        val parsed = rows.map { raw ->
            val row = raw as? Map<*, *> ?: return null
            val display = (row["display"] as? String)?.takeIf { it in displays && seen.add(it) } ?: return null
            val values = mapOf("revision" to revision, "current" to row["current"], "ids" to row["ids"])
            val spaces = parseSpaces(values) ?: return null
            WorkspaceDisplay(display, spaces.current, spaces.ids)
        }
        return Workspaces(revision, Collections.unmodifiableList(parsed))
    }

    internal fun selectWorkspace(mirror: Mirror, display: String, id: String, revision: String): ByteArray? {
        val scope = mirror.controlScope?.takeIf { mirror.canControl && !mirror.inputPaused } ?: return null
        val catalog = mirror.workspaces?.takeIf { it.revision == revision } ?: return null
        val target = catalog.displays.singleOrNull { it.display == display && id in it.ids } ?: return null
        if (display == mirror.display && id == target.current) return null
        return Json.bytes(WindowPicker.scopedPayload(mapOf("gesture" to "selectWorkspace",
            "workspaceDisplay" to display, "space" to id, "spaceRevision" to revision), scope))
    }

    private fun parseSpaces(value: Map<String, Any?>?): Spaces? {
        val spaces = value ?: return null
        val revision = spaces.str("revision")?.takeIf(ScopedField::validToken) ?: return null
        val current = spaces.str("current") ?: return null
        val raw = spaces.list("ids")?.takeIf { it.size in 1..MAX_SPACES } ?: return null
        val ids = raw.map { value ->
            val id = value as? String ?: return null
            val number = id.toULongOrNull() ?: return null
            if (number == 0uL || number.toString() != id) return null
            id
        }
        if (current !in ids || ids.toSet().size != ids.size) return null
        return Spaces(revision, current, Collections.unmodifiableList(ids))
    }

    internal fun selectSpace(mirror: Mirror, id: String): ByteArray? {
        val scope = mirror.controlScope?.takeIf { mirror.canControl } ?: return null
        val spaces = mirror.spaces ?: return null
        if (id == spaces.current || id !in spaces.ids) return null
        return Json.bytes(WindowPicker.scopedPayload(mapOf("gesture" to "selectSpace", "space" to id,
            "spaceRevision" to spaces.revision), scope))
    }

    internal fun focusMirrorWindow(mirror: Mirror, offer: String, choice: String): ByteArray? {
        val scope = mirror.controlScope?.takeIf { mirror.canControl && !mirror.inputPaused } ?: return null
        if (!ScopedField.validToken(offer) || !ScopedField.validToken(choice)) return null
        return Json.bytes(WindowPicker.scopedPayload(mapOf("gesture" to "focusMirrorWindow",
            "pickerOffer" to offer, "pickerChoice" to choice), scope))
    }

    internal fun request(generation: String, mode: String, display: String? = null, control: Boolean? = null): ByteArray? {
        if (!ScopedField.validToken(generation) || mode !in modes) return null
        if ((display != null || control != null) && mode != "mirror") return null
        if (display != null && !validMirrorID(display)) return null
        val body = buildMap<String, Any?> {
            put("generation", generation)
            put("mode", mode)
            if (display != null) put("display", display)
            if (control != null) put("control", control)
        }
        return Json.bytes(body).takeIf { it.size <= MAX_REQUEST_BYTES }
    }

    internal fun mirrorInput(event: Map<String, Any?>, controlScope: String): ByteArray? {
        val kind = event.keys.singleOrNull() ?: return null
        val body = event[kind] as? Map<*, *> ?: return null
        val valid = when (kind) {
            "pointer" -> (body.keys == setOf("_0", "x", "y") && PointerAction.entries.any { it.wire == body["_0"] } ||
                body.keys == setOf("_0", "x", "y", "fieldTap", "fieldTapScope") && body["_0"] == PointerAction.LEFT_UP.wire &&
                (body["fieldTap"] as? String)?.let(ScopedField::validToken) == true &&
                body["fieldTapScope"] == controlScope) &&
                normalized(body["x"]) && normalized(body["y"])
            "scroll" -> body.keys == setOf("x", "y", "dx", "dy") && PictureScroll.allowed(event)
            "scrollGesture" -> body.keys == setOf("_0", "x", "y") && PictureScroll.allowed(event)
            "key" -> body.keys == setOf("hidUsage", "down", "modifiers") && body["down"] is Boolean &&
                integer(body["hidUsage"])?.let { it in 1L..0xffffL } == true && integer(body["modifiers"])?.let {
                    it and KEY_MODIFIERS == it
                } == true
            "text" -> body.keys == setOf("_0") && (body["_0"] as? String)?.let(ScopedField::validText) == true
            else -> false
        }
        return if (valid) Json.bytes(WindowPicker.scopedPayload(event, controlScope)) else null
    }

    private fun normalized(value: Any?): Boolean {
        val coordinate = when (value) {
            is Double -> value
            is Float -> value.toDouble()
            else -> integer(value)?.toDouble() ?: return false
        }
        return coordinate >= 0.0 && coordinate < 1.0
    }

    private fun integer(value: Any?): Long? = when (value) {
        is Int -> value.toLong()
        is Long -> value
        else -> null
    }
}
