package sill.protocol

/**
 * AppShare's Mac Dock (kind 218, the Mac's Sources/StreamProtocol/MacDock.swift; owner, 2026-12-06): the Mac's own Dock
 * applications in the Mac's Dock order, pinned apps that are closed as well as running ones, each with its own icon.
 * One tap opens or brings up that app: in Full Screen Mirror the Mac shows it in the live picture, in App Windows it
 * shares that app's window through the window picker's grant.
 *
 * The Mac advertises [WindowList.macDock] 1 only to a paired, encrypted, local session that has a viewer mode and the
 * window picker, while unlocked; the phone sends kind 218 only then. Ids are opaque lowercase UUIDs, new for each
 * catalog and bound by the Mac to the session and paired key that asked: no path, bundle, URL or command crosses the
 * wire, and the Mac opens only the Dock entry it verified itself.
 */
object MacDock {
    const val VERSION = 1
    const val MAX_APPS = 64
    const val MAX_NAME = 64
    const val MAX_NOTE = 160
    const val MAX_REQUEST_BYTES = 256
    /** Running copies one chooser may list. */
    const val MAX_COPIES = 8
    /** The Mac read its Dock's own list, running apps included in their places. */
    const val LIVE_ORDER = "live"
    /** The Mac could only read the Dock's saved pinned apps: running apps that are not pinned are missing. */
    const val SAVED_ORDER = "saved"

    /** One Dock app as the phone sees it. [icon] is the validated base64 PNG in the picker's icon format. */
    data class App(val id: String, val name: String, val running: Boolean, val icon: String?) {
        fun iconPng(): ByteArray? = WindowPicker.iconPng(icon)
    }

    data class Catalog(val offer: String, val apps: List<App>, val order: String, val note: String?)

    /** One running copy. [detail] is the front window title, "No open window", or "Hidden". [launched] is Unix seconds. */
    data class Copy(val id: String, val label: String, val detail: String?, val launched: Long)

    /** The copy list on a result that opened nothing. */
    data class Copies(val offer: String, val copies: List<Copy>)

    data class Result(
        val offer: String,
        val id: String,
        val opened: Boolean,
        val note: String?,
        val choose: Copies? = null,
    )

    sealed interface Message {
        data class CatalogMessage(val catalog: Catalog) : Message
        data class ResultMessage(val result: Result) : Message
    }

    fun advertised(list: WindowList?): Boolean = list?.macDock == VERSION && list.locked != true

    fun requestBody(): ByteArray = Json.bytes(mapOf("action" to "request"))

    /**
     * One tap. In Full Screen Mirror [control] is the Mirror control grant's scope the phone showed at the tap, so the
     * Mac refuses a tap made before Stop Control; in App Windows it is null. [choose] is true when this phone can
     * show a copy chooser. Omitted when false, so an older host sees the open it already understands.
     */
    fun openBody(offer: String, id: String, control: String? = null, choose: Boolean = false): ByteArray? {
        if (!ScopedField.validToken(offer) || !ScopedField.validToken(id) ||
            (control != null && !ScopedField.validToken(control))) return null
        val body = linkedMapOf<String, Any>("action" to "open", "offer" to offer, "id" to id)
        if (control != null) body["control"] = control
        if (choose) body["choose"] = true
        val bytes = Json.bytes(body)
        return if (bytes.size <= MAX_REQUEST_BYTES) bytes else null
    }

    /** The pick from a copy list. No `choose` key. [control] is read fresh, as [openBody] reads it. */
    fun openCopyBody(offer: String, id: String, control: String? = null): ByteArray? {
        if (!ScopedField.validToken(offer) || !ScopedField.validToken(id) ||
            (control != null && !ScopedField.validToken(control))) return null
        val body = linkedMapOf<String, Any>("action" to "openCopy", "offer" to offer, "id" to id)
        if (control != null) body["control"] = control
        val bytes = Json.bytes(body)
        return if (bytes.size <= MAX_REQUEST_BYTES) bytes else null
    }

    /**
     * Exactly a catalog or a result, as the Mac's parser takes them: version 1, lowercase UUIDs, unique app ids, at
     * most [MAX_APPS], a known order, names and notes cleaned and bounded. A malformed icon drops only the icon; an
     * app with no usable id or name drops the catalog, so the phone never shows a Dock other than the Mac's.
     */
    fun parse(payload: ByteArray): Message? {
        val m = Json.parseObject(payload) ?: return null
        val catalog = m.obj("catalog")
        val result = m.obj("result")
        if ((catalog == null) == (result == null)) return null
        if (catalog != null) {
            if (WindowPicker.exactOne(catalog["version"]) == null) return null
            val offer = catalog.str("offer")?.takeIf(ScopedField::validToken) ?: return null
            val order = catalog.str("order")?.takeIf { it == LIVE_ORDER || it == SAVED_ORDER } ?: return null
            val raw = catalog.list("apps") ?: return null
            if (raw.size > MAX_APPS) return null
            val seen = HashSet<String>()
            val apps = raw.map { element ->
                @Suppress("UNCHECKED_CAST") val app = element as? Map<String, Any?> ?: return null
                val id = app.str("id")?.takeIf { ScopedField.validToken(it) && seen.add(it) } ?: return null
                val name = bounded(app.str("name") ?: return null, MAX_NAME).takeIf { it.isNotEmpty() } ?: return null
                val running = app.bool("running") ?: return null
                App(id, name, running, app.str("iconPNG")?.takeIf { WindowPicker.iconPng(it) != null })
            }
            return Message.CatalogMessage(Catalog(offer, apps, order, catalog.str("note")?.let { bounded(it, MAX_NOTE) }))
        }
        val r = result!!
        if (WindowPicker.exactOne(r["version"]) == null) return null
        val offer = r.str("offer")?.takeIf(ScopedField::validToken) ?: return null
        val id = r.str("id")?.takeIf(ScopedField::validToken) ?: return null
        val opened = r.bool("opened") ?: return null
        val choose = r.obj("choose")
        if (choose != null) {
            if (opened || r["note"] != null) return null
            val copies = parseCopies(choose) ?: return null
            return Message.ResultMessage(Result(offer, id, false, null, copies))
        }
        return Message.ResultMessage(Result(offer, id, opened, r.str("note")?.let { bounded(it, MAX_NOTE) }))
    }

    /** 2…[MAX_COPIES] copies, unique lowercase ids, cleaned non-empty labels, a bounded detail. Else the result drops. */
    private fun parseCopies(raw: Map<String, Any?>): Copies? {
        val offer = raw.str("offer")?.takeIf(ScopedField::validToken) ?: return null
        val list = raw.list("copies") ?: return null
        if (list.size !in 2..MAX_COPIES) return null
        val seen = HashSet<String>()
        val copies = list.map { element ->
            @Suppress("UNCHECKED_CAST") val copy = element as? Map<String, Any?> ?: return null
            val id = copy.str("id")?.takeIf { ScopedField.validToken(it) && seen.add(it) } ?: return null
            val label = bounded(copy.str("label") ?: return null, MAX_NAME).takeIf { it.isNotEmpty() } ?: return null
            val launched = copy["launched"] as? Long ?: return null
            val detail = copy.str("detail")?.let { bounded(it, MAX_NOTE) }
            Copy(id, label, detail, launched)
        }
        return Copies(offer, copies)
    }

    /** At most [max] code points, then the picker's cleaning (no controls, no reordering marks, spaces folded). */
    internal fun bounded(raw: String, max: Int): String {
        val cut = if (raw.codePointCount(0, raw.length) > max) raw.substring(0, raw.offsetByCodePoints(0, max)) else raw
        return WindowPicker.cleanLabel(cut, max) ?: ""
    }
}
