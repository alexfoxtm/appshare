package sill.protocol

import java.util.Base64

/**
 * Kind 202, device to host, and the phone's memory of one window choice.
 *
 * The Mac publishes [WindowList.windowPicker] only to a paired session. A paired device asks with
 * `{"action":"request"}` and the host answers `ready` without another approval. A fresh request adds
 * `allApps:true` only when the host advertised `allApps:1` and the body has no offer. Page 0 may be
 * present; any other page or an offer makes that flag illegal. Running omits it and sends
 * `previews:true` on a fresh request to a host that advertised `previews:1`, plus
 * `windowPreviews:true` if the host also advertised `windowPreviews:1`, and
 * `offscreenPreviews:true` if the host advertised that capability too. A later page is
 * `{"action":"request","page":N,"offer":"<current token>"}`, and only while that token is still the
 * list on screen. A filter of that same offer adds `"query"` (an empty string clears it). Omitting
 * `query` leaves the host's current filter. A choose is `{"action":"choose","offer":…,"id":…}` and
 * never carries `query`. These offers select apps independently of the scoped, same-connection
 * window list below.
 *
 * Kind 203 (inline text) is a different owner's messages. This type does not send it.
 */
object WindowPicker {
    const val VERSION = 1
    const val SCOPED_SWITCH_GENERATION = 1
    const val SCOPED_SWITCH_KEY = "scopedWindowSwitch"

    fun scopedWindows(list: WindowList?): List<WindowInfo> =
        if (list?.scopedWindow == true && list.locked != true && list.active is Source.Window &&
            list.scopedWindowSwitch != null) list.windows else emptyList()

    data class Tab(val id: Long, val title: String, val selected: Boolean)

    fun scopedTabs(list: WindowList?): List<Tab> =
        scopedWindows(list).sortedBy { it.id }.map { window ->
            val title = SafeText.label(window.title, MAX_TITLE).ifBlank { "Untitled Window" }
            Tab(window.id, title, list?.active == Source.Window(window.id))
        }

    fun isScopedSwitchPending(target: Long, scope: String?, list: WindowList): Boolean =
        scope != null && scope == list.scopedWindowSwitch && !list.scopedWindowSwitchFailed &&
            list.active != Source.Window(target) && scopedWindows(list).any { it.id == target }

    fun scopedSelection(list: WindowList?, id: Long): Map<String, Any?>? {
        val source = Source.Window(id)
        if (list?.active == source || scopedWindows(list).none { it.id == id }) return null
        return scopedPayload(source.toJson(), list?.scopedWindowSwitch)
    }

    fun scopedPayload(payload: Map<String, Any?>, scope: String?): Map<String, Any?> =
        if (scope == null) payload else payload + (SCOPED_SWITCH_KEY to scope)

    const val MAX_CHOICES = 48
    /** A ready list may name this many pages. Page indexes are 0-based. */
    const val MAX_PAGES = 32
    const val MAX_APP = 128
    const val MAX_TITLE = 256
    /** Host cap for the optional choice detail (`WindowPickerState.maxDetail`). */
    const val MAX_DETAIL = 32
    const val MAX_PAYLOAD = 512
    private const val ICON_VERSION = 1L
    private const val REOPEN_LAST_VERSION = 1L
    private const val ALL_APPS_VERSION = 1L
    private const val SEARCH_VERSION = 1L
    /** Host cap for one search, in UTF-8 bytes (`WindowPickerMessage.maxQueryBytes`). */
    const val MAX_QUERY_BYTES = 128
    const val INSTALLED_CATALOG = "installed"
    private const val ICON_PIXELS = 56
    private const val MAX_ICON_BYTES = 13 * 1024
    private const val MAX_ENCODED_ICON_BYTES = ((MAX_ICON_BYTES + 2) / 3) * 4
    // PNG signature, IHDR length and chunk type, then width and height.
    private val iconHeader = byteArrayOf(
        -119, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82,
        0, 0, 0, ICON_PIXELS.toByte(), 0, 0, 0, ICON_PIXELS.toByte(),
    )
    const val APP_KIND = "app"
    const val WINDOW_KIND = "window"
    const val REOPEN_KIND = "reopen"
    const val INSTALLED_KIND = "installed"
    const val REOPEN_DETAIL = "Closed · Open & share"
    const val INSTALLED_DETAIL = "Open & share"

    /** The negotiated marker is the integer 1. A fractional number is not that value. */
    fun exactOne(value: Any?): Int? {
        val number = value as? Number ?: return null
        val exact = number.toDouble()
        return if (exact.isFinite() && exact == 1.0) 1 else null
    }
    const val PENDING_MS = 60_000L
    /** The installed-catalog host abandons a lookup after 15 s. Leave time for its reply to arrive. */
    const val CATALOG_PENDING_MS = 18_000L
    const val READY_MS = 120_000L
    const val DENIED_MS = 3_000L
    const val HANDOFF_MS = 20_000L
    /** From the tap until the new window is granted, including any reconnect. */
    const val GRANT_MS = 20_000L
    /** Fresh lookups, one clock per catalog. Leave room for jitter above the host's 1 s limit. */
    const val CATALOG_SPACING_MS = 1_500L

    const val SWITCHING = "Switching window…"
    /** A waiting choose was queued. The picture is not up yet. */
    const val OPENING = "Opening app…"
    /** The choose never joined the send queue. The offer stays consumed; nothing is sent again. */
    const val NOT_SENT = "That choice didn’t leave this phone."
    /** A waiting choose got no window before the grant ran out. Nothing is sent again. */
    const val TIMED_OUT = "The Mac didn’t open that app."
    const val PENDING_TEXT = "Loading apps…"
    const val DENIED_TEXT = "The Mac didn’t provide its app list. Try again."
    const val EMPTY_TEXT = "Open an app window on the Mac, then try again."
    const val EMPTY_INSTALLED_TEXT = "AppShare couldn’t find any apps it can open on this Mac."
    const val BUSY_TEXT = "The connection is busy. Try again."
    const val RUNNING_SECTION = "Running Apps"
    const val SEARCHING = "Searching…"
    const val NO_MATCH_TEXT = "No matching apps. Try another app or window name."
    const val SEARCH_FAILED = "The Mac didn’t return search results. Try again."
    const val SEARCH_INVALID = "Use a search up to 128 bytes without line breaks."
    /** How long a named-offer filter may stay unanswered before the list on screen stands. */
    const val SEARCH_MS = 8_000L

    enum class Phase { AVAILABLE, PENDING, READY, DENIED }

    data class Choice(
        val id: String,
        val app: String,
        val title: String,
        val appID: String? = null,
        val kind: String? = null,
        /** Optional host state. Absent on a name-only fallback and on a window that is on screen. */
        val detail: String? = null,
        /** One icon on the first choice of the app on this page. */
        val iconPNG: String? = null,
        /** Optional stable macOS bundle identifier for recent-app suggestions. */
        val bundleID: String? = null,
        /** 1 when this row opens on the host's Virtual Desktop. It does not replace detail. */
        val virtualDesktop: Int? = null,
        /** Exact preview markers must not be created by cleaning a display label. */
        val detailMatchesWire: Boolean = true,
        val mirrorFocusable: Boolean? = null,
    ) {
        /** The native row. The id stays off the screen; it is not a window id. */
        fun row(): String = when {
            app.isEmpty() && title.isEmpty() -> "Window"
            title.isEmpty() || title == app -> app.ifEmpty { title }
            app.isEmpty() -> title
            else -> "$app — $title"
        }

        /**
         * Title of one window inside an app. A real window keeps the host title, including a document
         * literally named "No open window". An app-only row has no window title: the legacy fallback
         * labels are not documents.
         */
        /** The row's own detail, with the Virtual Desktop marker beside it. */
        fun actionDetail(): String? {
            val base = detail?.takeIf { it.isNotEmpty() }
            if (virtualDesktop != 1) return base
            return if (base.isNullOrEmpty()) "Virtual Desktop" else "$base · Virtual Desktop"
        }

        fun rowTitle(): String = when {
            kind == REOPEN_KIND || kind == INSTALLED_KIND -> app.ifEmpty { "Open App" }
            kind == APP_KIND && (title.isEmpty() || title == NO_WINDOW || title == HIDDEN_LABEL) ->
                app.ifEmpty { "Open App" }
            title.isEmpty() -> UNTITLED
            else -> title
        }

        /**
         * Second line under an app name for this one choice.
         *
         * A name-only row (`kind` app, no truthful detail) gets nothing: not "Untitled Window" and not
         * the legacy "No open window" label. Hidden stays "Hidden", because that does not depend on
         * window inventory. A window keeps its exact title when that title adds something to the app name.
         */
        fun controlDetail(appName: String): String? {
            if (kind == REOPEN_KIND) {
                return detail?.takeIf { it.isNotEmpty() } ?: REOPEN_DETAIL
            }
            if (kind == INSTALLED_KIND) {
                return detail?.takeIf { it.isNotEmpty() } ?: INSTALLED_DETAIL
            }
            if (kind == APP_KIND) {
                if (detail == HIDDEN_DETAIL || title == HIDDEN_LABEL) {
                    return HIDDEN_DETAIL.takeUnless { it == appName }
                }
                return null
            }
            if (title.isEmpty()) {
                if (detail == MINIMIZED) return MINIMIZED
                return UNTITLED.takeUnless { appName == "Mac App" }
            }
            if (title == appName) {
                return detail?.takeUnless { it.isEmpty() || it == title || it == NO_WINDOW }
            }
            return title
        }
    }

    /** One running app. [key] is the process id when the host sent one, otherwise the app name. */
    data class AppGroup(val key: String, val name: String, val windows: List<Choice>) {
        val iconPNG: String? get() = windows.firstNotNullOfOrNull(Choice::iconPNG)
    }

    data class Advertised(
        val phase: Phase,
        val offer: String?,
        val choices: List<Choice>,
        val page: Int = 0,
        val pageCount: Int = 1,
        val note: String? = null,
        val supportsIcons: Boolean = false,
        val supportsReopenLast: Boolean = false,
        /** Host advertised `allApps:1`. Running stays the default until a fresh request opts in. */
        val supportsAllApps: Boolean = false,
        /** True only for a pending or ready installed catalog. Missing catalog is Running. */
        val installedCatalog: Boolean = false,
        /** A catalog field that is not the installed lookup. The phone keeps the list it already has. */
        val ignored: Boolean = false,
        /** Host advertised `search:1` on this ready offer. Older lists omit it. */
        val supportsSearch: Boolean = false,
        /** Echo of the host filter. Null means unset. An empty string is a clear. */
        val query: String? = null,
        val supportsPreviews: Boolean = false,
        val supportsWindowPreviews: Boolean = false,
        val supportsOffscreenPreviews: Boolean = false,
        val supportsMirrorFocus: Boolean = false,
    )

    /** A version-1 advertisement, or null when the key is absent or not this version. */
    fun parse(raw: Map<String, Any?>?): Advertised? = parseAdvertisement(raw)?.copy(
        supportsMirrorFocus = raw?.get("mirrorFocus") == 1L,
    )

    private fun parseAdvertisement(raw: Map<String, Any?>?): Advertised? {
        if (raw == null) return null
        if (raw.long("version")?.toInt() != VERSION) return null
        val phase = when (raw.str("state")) {
            "available" -> Phase.AVAILABLE
            "pending" -> Phase.PENDING
            "ready" -> Phase.READY
            "denied" -> Phase.DENIED
            else -> return null
        }
        val supportsIcons = raw["icons"] == ICON_VERSION
        val supportsReopenLast = raw["reopenLast"] == REOPEN_LAST_VERSION
        val supportsAllApps = raw["allApps"] == ALL_APPS_VERSION
        val supportsSearch = raw["search"] == SEARCH_VERSION
        val supportsPreviews = raw["previews"] == 1L
        val supportsWindowPreviews = supportsPreviews && raw["windowPreviews"] == 1L
        val supportsOffscreenPreviews = supportsWindowPreviews && raw["offscreenPreviews"] == 1L
        val catalog = raw.str("catalog")
        val installedCatalog = catalog == INSTALLED_CATALOG
        val catalogLegal = catalog == null || (
            installedCatalog && supportsAllApps && (phase == Phase.PENDING || phase == Phase.READY)
            )
        if (catalogLegal && phase == Phase.READY) {
            ready(raw, supportsIcons, supportsReopenLast, supportsAllApps, installedCatalog, supportsSearch,
                supportsPreviews, supportsWindowPreviews, supportsOffscreenPreviews)?.let { return it }
        }
        val reportedPhase = if (catalogLegal && phase != Phase.READY) phase else Phase.AVAILABLE
        val note = if (reportedPhase == Phase.DENIED) raw.str("note")?.let { cleanLabel(it, 160) } else null
        return Advertised(reportedPhase, null, emptyList(), note = note, supportsIcons = supportsIcons,
            supportsReopenLast = supportsReopenLast, supportsAllApps = supportsAllApps,
            installedCatalog = installedCatalog && reportedPhase == Phase.PENDING,
            supportsSearch = supportsSearch, supportsPreviews = supportsPreviews,
            supportsWindowPreviews = supportsWindowPreviews, supportsOffscreenPreviews = supportsOffscreenPreviews,
            ignored = !catalogLegal)
    }

    fun requestBody(
        icons: Boolean = false,
        reopenLast: Boolean = false,
        allApps: Boolean = false,
        previews: Boolean = false,
        windowPreviews: Boolean = false,
        offscreenPreviews: Boolean = false,
    ): ByteArray {
        val body = linkedMapOf<String, Any?>("action" to "request")
        if (icons) body["icons"] = true
        if (reopenLast) body["reopenLast"] = true
        if (allApps) body["allApps"] = true
        if (previews && !allApps) {
            body["previews"] = true
            if (windowPreviews) {
                body["windowPreviews"] = true
                if (offscreenPreviews) body["offscreenPreviews"] = true
            }
        }
        return Json.bytes(body)
    }

    /**
     * A different page of the list still on screen. [offer] is that list's token, not a saved one.
     * Page is 0-based. The first request uses [requestBody] and carries neither field.
     */
    fun requestPageBody(page: Int, offer: String): ByteArray? {
        if (page < 0 || page >= MAX_PAGES || !ScopedField.validToken(offer)) return null
        val bytes = Json.bytes(linkedMapOf("action" to "request", "page" to page, "offer" to offer))
        return if (bytes.size <= MAX_PAYLOAD) bytes else null
    }

    /**
     * Filters the named offer already on screen. [query] is sent unchanged, including `""` to clear.
     * The host pages that filtered snapshot; this phone does not filter one local page itself.
     */
    fun requestQueryBody(offer: String, query: String): ByteArray? {
        if (!ScopedField.validToken(offer) || !boundedQuery(query)) return null
        val bytes = Json.bytes(linkedMapOf(
            "action" to "request",
            "page" to 0,
            "offer" to offer,
            "query" to query,
        ))
        return if (bytes.size <= MAX_PAYLOAD) bytes else null
    }

    /** At most [MAX_QUERY_BYTES] UTF-8 bytes, with no control or bidi characters the host strips. */
    fun boundedQuery(text: String): Boolean {
        if (text.toByteArray(Charsets.UTF_8).size > MAX_QUERY_BYTES) return false
        var i = 0
        while (i < text.length) {
            val cp = Character.codePointAt(text, i)
            val type = Character.getType(cp)
            if (type == Character.CONTROL.toInt() || cp in 0x2028..0x202E || cp in 0x2066..0x2069) return false
            i += Character.charCount(cp)
        }
        return true
    }

    fun chooseBody(offer: String, id: String): ByteArray? {
        if (!ScopedField.validToken(offer) || !ScopedField.validToken(id)) return null
        val bytes = Json.bytes(linkedMapOf("action" to "choose", "offer" to offer, "id" to id))
        return if (bytes.size <= MAX_PAYLOAD) bytes else null
    }

    fun cancelPreviewsBody(): ByteArray = Json.bytes(mapOf("action" to "cancelPreviews"))

    /** The command this phone is about to send, or null when the bytes are not a kind 202 body. */
    fun readCommand(payload: ByteArray): String? =
        readCommand(payload, supportsPreviews = true, supportsWindowPreviews = true, supportsOffscreenPreviews = true)

    internal fun readCommand(
        payload: ByteArray,
        supportsPreviews: Boolean,
        supportsWindowPreviews: Boolean = false,
        supportsOffscreenPreviews: Boolean = false,
    ): String? {
        if (payload.size > MAX_PAYLOAD) return null
        val m = Json.parseObject(payload) ?: return null
        return when (m.str("action")) {
            "request" -> when {
                "icons" in m && m.bool("icons") == null -> null
                "reopenLast" in m && m.bool("reopenLast") == null -> null
                "allApps" in m && m.bool("allApps") == null -> null
                "previews" in m && (!supportsPreviews || m.bool("previews") != true || "offer" in m ||
                    "query" in m || m.bool("allApps") == true || ("page" in m && intField(m, "page") != 0)) -> null
                "windowPreviews" in m && (!supportsWindowPreviews || m.bool("windowPreviews") != true ||
                    m.bool("previews") != true) -> null
                "offscreenPreviews" in m && (!supportsOffscreenPreviews || m.bool("offscreenPreviews") != true ||
                    m.bool("windowPreviews") != true) -> null
                "query" in m && !queryLegal(m) -> null
                "query" in m && m.str("offer") == null -> null
                "page" !in m && "offer" !in m -> "request"
                ("allApps" in m || "previews" in m) && "offer" !in m && "page" in m -> {
                    val page = intField(m, "page") ?: return null
                    if (page == 0) "request" else null
                }
                "page" in m && "offer" in m -> {
                    if ("allApps" in m) return null
                    val page = intField(m, "page") ?: return null
                    val offer = m.str("offer") ?: return null
                    if (page < 0 || page >= MAX_PAGES || !ScopedField.validToken(offer)) null else "request"
                }
                "query" in m && "offer" in m -> {
                    val offer = m.str("offer") ?: return null
                    if (!ScopedField.validToken(offer)) null else "request"
                }
                else -> null
            }
            "choose" -> {
                if ("reopenLast" in m || "allApps" in m || "query" in m || "previews" in m ||
                    "windowPreviews" in m || "offscreenPreviews" in m) return null
                val offer = m.str("offer") ?: return null
                val id = m.str("id") ?: return null
                if (!ScopedField.validToken(offer) || !ScopedField.validToken(id)) null else "choose"
            }
            "cancelPreviews" -> if (supportsPreviews && m.keys == setOf("action")) "cancelPreviews" else null
            else -> null
        }
    }

    private fun ready(
        raw: Map<String, Any?>,
        supportsIcons: Boolean,
        supportsReopenLast: Boolean,
        supportsAllApps: Boolean,
        installedCatalog: Boolean,
        supportsSearch: Boolean,
        supportsPreviews: Boolean,
        supportsWindowPreviews: Boolean,
        supportsOffscreenPreviews: Boolean,
    ): Advertised? {
        val offer = raw.str("offer") ?: return null
        if (!ScopedField.validToken(offer)) return null
        val listed = raw.list("choices") ?: return null
        if (listed.size > MAX_CHOICES) return null
        val page = if ("page" in raw) intField(raw, "page") ?: return null else 0
        val pageCount = if ("pageCount" in raw) intField(raw, "pageCount") ?: return null else 1
        if (page < 0 || pageCount < 1 || page >= pageCount || pageCount > MAX_PAGES) return null
        val query = if ("query" !in raw || raw["query"] == null) null else {
            val text = raw["query"] as? String ?: return null
            if (!boundedQuery(text)) return null
            text
        }
        val choices = ArrayList<Choice>(listed.size)
        var reopenCount = 0
        for (entry in listed) {
            @Suppress("UNCHECKED_CAST") val row = entry as? Map<String, Any?> ?: return null
            val id = row.str("id") ?: return null
            val app = row.str("app") ?: return null
            val title = row.str("title") ?: return null
            val cleanApp = cleanLabel(app, MAX_APP) ?: return null
            val cleanTitle = cleanLabel(title, MAX_TITLE) ?: return null
            if (!ScopedField.validToken(id) || choices.any { it.id == id }) return null
            val kind = marker(row.str("kind"), 64)
            if (kind == REOPEN_KIND) {
                reopenCount += 1
                if (installedCatalog || !supportsReopenLast || page != 0 || reopenCount > 1) return null
            }
            if (kind == INSTALLED_KIND && (!installedCatalog || !supportsAllApps)) return null
            val rawDetail = row.str("detail")
            val detail = rawDetail?.let { cleanLabel(it, MAX_DETAIL) }?.takeIf { it.isNotEmpty() }
            choices.add(Choice(
                id, cleanApp, cleanTitle,
                marker(row.str("appID"), 256),
                kind,
                detail = detail,
                iconPNG = row.str("iconPNG")?.takeIf {
                    supportsIcons && it.length <= MAX_ENCODED_ICON_BYTES
                },
                bundleID = row.str("bundleID")?.takeIf(RecentSharedApp::validBundleID),
                virtualDesktop = exactOne(row["virtualDesktop"]),
                detailMatchesWire = rawDetail == detail,
                mirrorFocusable = row.bool("mirrorFocusable"),
            ))
        }
        return Advertised(Phase.READY, offer, choices, page, pageCount, supportsIcons = supportsIcons,
            supportsReopenLast = supportsReopenLast, supportsAllApps = supportsAllApps,
            installedCatalog = installedCatalog, supportsSearch = supportsSearch, query = query,
            supportsPreviews = supportsPreviews, supportsWindowPreviews = supportsWindowPreviews,
            supportsOffscreenPreviews = supportsOffscreenPreviews)
    }

    private fun queryLegal(raw: Map<String, Any?>): Boolean {
        val text = raw["query"] as? String ?: return false
        return boundedQuery(text)
    }

    /** Refuse oversized or differently sized images before handing bytes to the bitmap decoder. */
    fun iconPng(encoded: String?): ByteArray? {
        if (encoded == null || encoded.length > MAX_ENCODED_ICON_BYTES) return null
        val bytes = try {
            Base64.getDecoder().decode(encoded)
        } catch (_: IllegalArgumentException) {
            return null
        }
        if (bytes.size !in iconHeader.size..MAX_ICON_BYTES || iconHeader.indices.any { bytes[it] != iconHeader[it] }) {
            return null
        }
        return bytes
    }

    /**
     * Running apps. A host that sends [Choice.appID] is grouped by that process. Rows without one,
     * and a whole list from an older host, group by the app name.
     */
    fun groups(choices: List<Choice>): List<AppGroup> {
        val byProcess = choices.any { !it.appID.isNullOrEmpty() }
        val ordered = LinkedHashMap<String, MutableList<Choice>>()
        for (choice in choices) {
            val key = when {
                choice.kind == REOPEN_KIND -> "reopen:${choice.id}"
                choice.kind == INSTALLED_KIND -> "installed:${choice.bundleID ?: choice.id}"
                byProcess && !choice.appID.isNullOrEmpty() -> "id:${choice.appID}"
                else -> "name:${choice.app}"
            }
            ordered.getOrPut(key) { ArrayList() }.add(choice)
        }
        return ordered.map { (key, windows) ->
            val name = windows.firstNotNullOfOrNull { it.app.takeIf { app -> app.isNotEmpty() } } ?: "Mac App"
            AppGroup(key, name, windows)
        }.sortedWith(compareBy(String.CASE_INSENSITIVE_ORDER) { it.name })
    }

    /**
     * Subtitle of one app row. Several windows stay a count. One window uses [Choice.controlDetail].
     * The row title is the app name; this never replaces it.
     */
    fun rowDetail(group: AppGroup): String? {
        val base = when (group.windows.size) {
            1 -> group.windows[0].controlDetail(group.name)
            else -> "${group.windows.size} windows"
        }
        val mode = if (group.windows.any { it.virtualDesktop == 1 }) "Virtual Desktop" else null
        return when {
            mode == null -> base
            base.isNullOrEmpty() -> mode
            base == mode -> base
            else -> "$base · $mode"
        }
    }

    private fun intField(raw: Map<String, Any?>, key: String): Int? = when (val v = raw[key]) {
        is Long -> v.takeIf { it in 0..MAX_PAGES.toLong() }?.toInt()
        is Double -> v.takeIf { v >= 0 && v <= MAX_PAGES && v % 1.0 == 0.0 }?.toInt()
        else -> null
    }

    /** A process id or kind. Whitespace and control characters drop the marker, not the row. */
    private fun marker(raw: String?, max: Int): String? {
        if (raw.isNullOrEmpty() || raw.codePointCount(0, raw.length) > max) return null
        var i = 0
        while (i < raw.length) {
            val cp = Character.codePointAt(raw, i)
            if (dropped(cp) || Character.isWhitespace(cp)) return null
            i += Character.charCount(cp)
        }
        return raw
    }

    /**
     * A window label the host capped by Unicode scalar, not UTF-16 unit. Bidirectional and other
     * line-breaking controls are removed so the row cannot be reordered. Too many scalars is not a
     * label: the ready list is dropped rather than cut in the phone.
     */
    internal fun cleanLabel(raw: String, max: Int): String? {
        if (raw.codePointCount(0, raw.length) > max) return null
        val kept = StringBuilder()
        var i = 0
        var space = false
        while (i < raw.length) {
            val cp = Character.codePointAt(raw, i)
            i += Character.charCount(cp)
            if (Character.isWhitespace(cp)) {
                space = kept.isNotEmpty()
                continue
            }
            if (dropped(cp)) continue
            if (space) {
                kept.append(' ')
                space = false
            }
            kept.appendCodePoint(cp)
        }
        var end = kept.length
        while (end > 0 && kept[end - 1] == ' ') end--
        return kept.substring(0, end)
    }

    private const val HIDDEN_DETAIL = "Hidden"
    private const val HIDDEN_LABEL = "Hidden app"
    private const val NO_WINDOW = "No open window"
    private const val MINIMIZED = "Minimized"
    private const val UNTITLED = "Untitled Window"

    private fun dropped(cp: Int): Boolean = cp < 0x20 || cp == 0x7F || cp in 0x80..0x9F ||
        cp in 0x200B..0x200C || cp == 0x200E || cp == 0x200F || cp == 0xFEFF ||
        cp in 0x202A..0x202E || cp in 0x2060..0x2064 || cp in 0x2066..0x2069

    /** A waiting scoped window counts. A scoped Desktop requires a session-authorized mirror gallery. */
    fun canSend(list: WindowList?, mirrorGallery: Boolean = false): Boolean =
        list != null && list.windowPicker != null && list.locked != true && list.scopedWindow == true &&
            (list.active != Source.Desktop ||
                (mirrorGallery && list.offConsole != true && list.viewerModes?.active == "mirror"))
}

/**
 * What this phone remembers between window lists.
 *
 * Times are supplied by the caller. Pending lasts 60s, a ready list 120s, a denial 10s, and the
 * reserved window 20s after the Mac says `windowSwitch`. Any other goodbye, a dropped socket
 * before that goodbye, or [cancel] leaves nothing to reconnect for.
 */
class WindowChoice {
    data class Pin(val macID: String, val launchID: String?)

    sealed class Ending {
        data class Switch(val pin: Pin, val untilMs: Long) : Ending()
        data class RetrySame(val pin: Pin, val untilMs: Long) : Ending()
        object Stop : Ending()
        object Continue : Ending()
    }

    enum class Arrival { IGNORED, CONFIRMED, FOREIGN, EXPIRED }

    var handoffPin: Pin? = null
        private set
    var switchingUntil: Long = 0L
        private set
    /** True only after a scoped window is confirmed for this choose. The choose itself does not set it. */
    var succeeded: Boolean = false
        private set

    private var advertised: WindowPicker.Advertised? = null
    /** Pages of the offer on screen. A later page is added. A new offer, query, or catalog replaces them. */
    private val listedPages = mutableMapOf<Int, List<WindowPicker.Choice>>()
    private var listedOffer: String? = null
    private var listedQuery: String? = null
    private var listedInstalled = false
    private var paired = false
    private var locked = false
    private var macID: String? = null
    private var launchID: String? = null
    private var activeWindow = false
    private var mirrorGalleryScope: Pair<String?, String>? = null
    private var phaseAt = 0L
    private var deniedUntil = 0L
    private var runningFreshAt = Long.MIN_VALUE
    private var installedFreshAt = Long.MIN_VALUE
    /** Catalog of a fresh lookup that has not been answered. Null when no fresh lookup is in flight. */
    private var pendingFresh: Boolean? = null
    /** Page turned down by dismiss, lock, or revocation. A late copy of that page is not applied. */
    private var droppedPage: Pair<String, Int>? = null
    private var closedInput = false
    private var seenOffer: String? = null
    private var sent: Sent? = null
    private var latched = Arrival.IGNORED

    private data class Sent(val pin: Pin, val offer: String, val id: String, val waiting: Boolean, val at: Long)

    val offered: Boolean
        get() = paired && !locked && advertised != null && sent == null && handoffPin == null

    val supportsReopenLast: Boolean
        get() = offered && advertised?.supportsReopenLast == true

    val supportsAllApps: Boolean
        get() = offered && advertised?.supportsAllApps == true

    val supportsPreviews: Boolean
        get() = offered && advertised?.supportsPreviews == true

    val supportsWindowPreviews: Boolean
        get() = supportsPreviews && advertised?.supportsWindowPreviews == true

    val supportsOffscreenPreviews: Boolean
        get() = supportsWindowPreviews && advertised?.supportsOffscreenPreviews == true

    /** The host offered search on a list this phone is still allowed to show. */
    val supportsSearch: Boolean
        get() = offered && advertised?.supportsSearch == true

    /** The filter echoed by the ready list. Empty when the host has not set one. */
    fun echoedQuery(now: Long): String =
        if (phase(now) == WindowPicker.Phase.READY) advertised?.query.orEmpty() else ""

    /** A named-offer filter has been sent and the matching echo has not arrived. */
    fun searchOutstanding(): Boolean = pendingQuery != null

    /** Phone-local search failure. Distinct from the host's [denialNote]. */
    val searchFailure: String?
        get() = searchNote

    /** The catalog of the list on screen, or of the lookup this phone is waiting on. */
    fun showsInstalled(now: Long): Boolean {
        val phase = phase(now)
        return (phase == WindowPicker.Phase.READY || phase == WindowPicker.Phase.PENDING) &&
            advertised?.installedCatalog == true
    }

    /** A choice was queued on this socket and the Mac has yet to act on it. */
    val opening: Boolean
        get() = sent != null

    /**
     * Phone-local text for a choose that never left, or that waited out its grant.
     * The host's [denialNote] is a different string and is not stored here.
     */
    var localNote: String? = null
        private set

    val denialNote: String? get() = advertised?.note

    /** The waiting screen has been seen. Does not request or choose again. */
    fun acknowledgeNotice() {
        localNote = null
    }

    fun phase(now: Long): WindowPicker.Phase? {
        if (!offered) return null
        val ad = advertised ?: return null
        if (now < deniedUntil && ad.phase != WindowPicker.Phase.READY && ad.phase != WindowPicker.Phase.PENDING) {
            return WindowPicker.Phase.DENIED
        }
        return when (ad.phase) {
            WindowPicker.Phase.PENDING -> {
                val timeout = if (ad.supportsAllApps) WindowPicker.CATALOG_PENDING_MS else WindowPicker.PENDING_MS
                val elapsed = now - phaseAt
                when {
                    elapsed >= timeout + WindowPicker.DENIED_MS -> WindowPicker.Phase.AVAILABLE
                    elapsed >= timeout -> WindowPicker.Phase.DENIED
                    else -> WindowPicker.Phase.PENDING
                }
            }
            WindowPicker.Phase.READY ->
                if (now - phaseAt >= WindowPicker.READY_MS) WindowPicker.Phase.AVAILABLE else WindowPicker.Phase.READY
            WindowPicker.Phase.DENIED ->
                if (now < deniedUntil) WindowPicker.Phase.DENIED else WindowPicker.Phase.AVAILABLE
            WindowPicker.Phase.AVAILABLE -> WindowPicker.Phase.AVAILABLE
        }
    }

    /**
     * Every received page of the ready offer, in page order. The iPhone client walks the pages and
     * concatenates them before display. [page] stays the latest page so the next one can be requested.
     */
    fun choices(now: Long): List<WindowPicker.Choice> {
        if (phase(now) != WindowPicker.Phase.READY) return emptyList()
        val ad = advertised ?: return emptyList()
        if (listedPages.isEmpty()) return ad.choices
        return (0 until ad.pageCount.coerceAtLeast(1)).flatMap { listedPages[it].orEmpty() }
    }

    private fun assignAdvertised(next: WindowPicker.Advertised?) {
        advertised = next
        val ready = next?.takeIf { it.phase == WindowPicker.Phase.READY && !it.offer.isNullOrEmpty() }
        if (ready == null) {
            listedPages.clear()
            listedOffer = null
            listedQuery = null
            listedInstalled = false
            return
        }
        val query = ready.query.orEmpty()
        if (ready.offer != listedOffer || query != listedQuery || ready.installedCatalog != listedInstalled) {
            listedPages.clear()
            listedOffer = ready.offer
            listedQuery = query
            listedInstalled = ready.installedCatalog
        }
        listedPages[ready.page] = ready.choices
        val count = ready.pageCount
        listedPages.keys.filter { it < 0 || it >= count }.toList().forEach { listedPages.remove(it) }
    }

    fun page(now: Long): Int = if (phase(now) == WindowPicker.Phase.READY) advertised?.page ?: 0 else 0

    fun pageCount(now: Long): Int = if (phase(now) == WindowPicker.Phase.READY) advertised?.pageCount ?: 1 else 1

    /** The offer on screen now. A page request has to echo this token, not an older one. */
    fun offer(now: Long): String? = if (phase(now) == WindowPicker.Phase.READY) advertised?.offer else null

    var requestedPage: Int? = null
        private set

    /** Exact query sent for the live offer, including "" after a clear. */
    private var pendingQuery: String? = null
    private var searchedOffer: String? = null
    private var queryAskedAt = 0L
    private var searchNote: String? = null

    /**
     * Takes the latest list. Returns true when an open choice list must close.
     *
     * A choose made while a window is already up ignores later ready lists on that socket: the Mac
     * retires it. A choose made from the waiting `.none` list stays on the socket. Denial, or the
     * picker key disappearing, ends either one immediately. An active window on that same list
     * confirms it. `available` and `pending` on a waiting list do not.
     */
    fun observe(list: WindowList?, now: Long, isPaired: Boolean, id: String?, mirrorGallery: Boolean = false): Boolean {
        val gallery = list?.takeIf {
            mirrorGallery && isPaired && !id.isNullOrBlank() && it.active == Source.Desktop &&
                WindowPicker.canSend(it, mirrorGallery = true)
        }?.let { current -> current.viewerModes?.mirrorPictureScope?.let { current.launchID to it } }
        val galleryChanged = gallery != mirrorGalleryScope
        val closeGallery = galleryChanged && advertised != null
        if (galleryChanged) cancel()
        mirrorGalleryScope = gallery
        paired = isPaired && !id.isNullOrBlank()
        locked = list?.locked == true
        if (paired) macID = id
        if (list == null) return closeGallery || advertised != null || sent != null
        val eligible = gallery != null || pickerEligible(list)
        val choice = sent
        if (choice != null && choice.waiting && !sameStream(list, choice.pin, id)) {
            endSelection(list, now)
            return true
        }
        if (choice != null && choice.waiting && eligible && list.active is Source.Window &&
            sameStream(list, choice.pin, id)) {
            sent = null
            succeeded = true
            localNote = null
            activeWindow = true
            launchID = list.launchID
            if (list.windowPicker != null) applyIncoming(list.windowPicker, now) else {
                assignAdvertised(null)
                seenOffer = null
            }
            latched = Arrival.CONFIRMED
            return true
        }
        if (choice != null && selectionEnded(list, eligible)) {
            endSelection(list, now)
            return true
        }
        if (choice != null) {
            if (grantExpired(now) && eligible && list.windowPicker != null) applyIncoming(list.windowPicker, now)
            return true
        }
        launchID = list.launchID
        activeWindow = eligible && list.active is Source.Window
        if (!eligible) {
            val close = closeGallery || advertised != null || locked
            clearOutstandingInput()
            assignAdvertised(null)
            seenOffer = null
            return close
        }
        if (list.windowPicker == null &&
            (advertised?.phase == WindowPicker.Phase.PENDING || advertised?.phase == WindowPicker.Phase.READY)) {
            assignAdvertised(null)
            seenOffer = null
            latched = Arrival.EXPIRED
            return true
        }
        return applyIncoming(list.windowPicker, now) || closeGallery
    }

    /**
     * A fresh list. [installed] is sent only to a host that advertised `allApps:1`, and only as
     * `allApps:true` with no offer. Running omits that flag and may opt into the closed last-shared row.
     * The other catalog's in-flight lookup, and a page turn, block this until they settle. Each catalog
     * waits [WindowPicker.CATALOG_SPACING_MS] after its own fresh request.
     * [refreshReadyPreviews] is the viewer's explicit request to add previews to a ready Running list.
     */
    fun request(
        now: Long,
        installed: Boolean = false,
        previews: Boolean = false,
        refreshReadyPreviews: Boolean = false,
    ): ByteArray? {
        if (installed && advertised?.supportsAllApps != true) return null
        val current = phase(now) ?: return null
        if (current == WindowPicker.Phase.PENDING && pendingFresh != null && pendingFresh != installed) return null
        val switching = (current == WindowPicker.Phase.READY || current == WindowPicker.Phase.PENDING) &&
            (advertised?.installedCatalog == true) != installed
        if (requestedPage != null) {
            if (!switching) return null
            abandonPage()
        }
        val previewReload = refreshReadyPreviews && previews && !installed && advertised?.supportsPreviews == true
        val reload = current == WindowPicker.Phase.AVAILABLE ||
            (current == WindowPicker.Phase.READY && (choices(now).isEmpty() || switching || previewReload))
        if (!reload || current == WindowPicker.Phase.PENDING) return null
        val last = if (installed) installedFreshAt else runningFreshAt
        if (last != Long.MIN_VALUE && now - last < WindowPicker.CATALOG_SPACING_MS) return null
        localNote = null
        closedInput = false
        if (installed) installedFreshAt = now else runningFreshAt = now
        val supportsIcons = advertised?.supportsIcons == true
        val supportsReopenLast = advertised?.supportsReopenLast == true
        val supportsAllApps = advertised?.supportsAllApps == true
        val supportsSearch = advertised?.supportsSearch == true
        val supportsPreviews = advertised?.supportsPreviews == true
        val supportsWindowPreviews = supportsPreviews && advertised?.supportsWindowPreviews == true
        val supportsOffscreenPreviews = supportsWindowPreviews && advertised?.supportsOffscreenPreviews == true
        pendingFresh = installed
        pendingQuery = null
        searchedOffer = null
        searchNote = null
        droppedPage = null
        assignAdvertised(WindowPicker.Advertised(WindowPicker.Phase.PENDING, null, emptyList(),
            supportsIcons = supportsIcons, supportsReopenLast = supportsReopenLast,
            supportsAllApps = supportsAllApps, installedCatalog = installed,
            supportsSearch = supportsSearch, supportsPreviews = supportsPreviews,
            supportsWindowPreviews = supportsWindowPreviews, supportsOffscreenPreviews = supportsOffscreenPreviews))
        seenOffer = null
        phaseAt = now
        requestedPage = null
        return WindowPicker.requestBody(
            icons = supportsIcons,
            reopenLast = supportsReopenLast && !installed,
            allApps = installed,
            previews = previews && supportsPreviews,
            windowPreviews = supportsWindowPreviews,
            offscreenPreviews = supportsOffscreenPreviews,
        )
    }

    /**
     * Asks for another page of the list still on screen. Refuses a token that is not the current
     * offer, a page outside that list, and the page already shown.
     */
    fun requestPage(page: Int, offer: String, now: Long): ByteArray? {
        if (phase(now) != WindowPicker.Phase.READY) return null
        val current = advertised?.offer ?: return null
        if (offer != current || !ScopedField.validToken(current)) return null
        val count = advertised?.pageCount ?: return null
        val showing = advertised?.page ?: return null
        if (page < 0 || page >= count || page == showing) return null
        if (requestedPage != null || pendingFresh != null || pendingQuery != null) return null
        val body = WindowPicker.requestPageBody(page, current) ?: return null
        requestedPage = page
        droppedPage = null
        return body
    }

    /**
     * Asks the host to filter the ready offer on screen. Does not start a catalog lookup.
     * Null when search was not negotiated, the query is illegal, or another list request is in flight.
     * An illegal query is reported on [searchFailure] and leaves the list in place.
     */
    fun requestQuery(query: String, now: Long): ByteArray? {
        if (phase(now) != WindowPicker.Phase.READY || advertised?.supportsSearch != true) return null
        val offer = advertised?.offer ?: return null
        if (requestedPage != null || pendingFresh != null || pendingQuery != null) return null
        if (!WindowPicker.boundedQuery(query)) {
            searchNote = WindowPicker.SEARCH_INVALID
            return null
        }
        val body = WindowPicker.requestQueryBody(offer, query) ?: return null
        pendingQuery = query
        searchedOffer = offer
        queryAskedAt = now
        searchNote = null
        return body
    }

    /** The filter request never left the phone. The list on screen stays. */
    fun abandonQuery() {
        pendingQuery = null
        searchedOffer = null
    }

    /** The filter request never left the phone. */
    fun failUnsentQuery() {
        if (pendingQuery == null) return
        abandonQuery()
        searchNote = WindowPicker.SEARCH_FAILED
    }

    /** The host did not echo this filter in time. The previous list stays choosable. */
    fun expireSearch(now: Long): Boolean {
        if (pendingQuery == null || now - queryAskedAt < WindowPicker.SEARCH_MS) return false
        pendingQuery = null
        searchedOffer = null
        searchNote = WindowPicker.SEARCH_FAILED
        return true
    }

    /** The page request never left the phone, or the user left that page. The list on screen stays. */
    fun abandonPage() {
        val page = requestedPage
        val offer = advertised?.offer
        if (page != null && offer != null) droppedPage = offer to page
        requestedPage = null
    }

    /** Consumes a window picker offer for a current exact choice. Mirror galleries are view-only. */
    fun choose(id: String, now: Long): ByteArray? {
        if (mirrorGalleryScope != null || phase(now) != WindowPicker.Phase.READY || pendingQuery != null) return null
        val offer = advertised?.offer ?: return null
        if (choices(now).none { it.id == id }) return null
        val mac = macID ?: return null
        val body = WindowPicker.chooseBody(offer, id) ?: return null
        localNote = null
        sent = Sent(Pin(mac, launchID), offer, id, waiting = !activeWindow, at = now)
        assignAdvertised(capabilities(WindowPicker.Phase.AVAILABLE))
        seenOffer = null
        requestedPage = null
        pendingFresh = null
        pendingQuery = null
        searchedOffer = null
        searchNote = null
        succeeded = false
        return body
    }

    /** The local pending request never left the phone. The catalog spacing hold stays. */
    fun abandonRequest() {
        if (sent != null || advertised?.phase != WindowPicker.Phase.PENDING) return
        pendingFresh = null
        assignAdvertised(capabilities(WindowPicker.Phase.AVAILABLE))
        phaseAt = 0L
    }

    /**
     * Dismiss, revoke, or lock. Drops a page or lookup this phone was waiting on so a late list
     * cannot land as a choice. A choose already queued on the socket stays until the Mac answers it.
     */
    fun clearOutstandingInput() {
        abandonPage()
        pendingFresh = null
        pendingQuery = null
        searchedOffer = null
        searchNote = null
        closedInput = true
        if (sent != null || handoffPin != null) return
        if (advertised?.phase == WindowPicker.Phase.PENDING || advertised?.phase == WindowPicker.Phase.READY) {
            assignAdvertised(capabilities(WindowPicker.Phase.AVAILABLE))
            seenOffer = null
        }
    }

    /** The choose never left the phone. The offer stays consumed until the next list. Nothing is sent again. */
    fun releaseUnsent() {
        if (sent == null) return
        sent = null
        succeeded = false
        localNote = WindowPicker.NOT_SENT
    }

    fun onGoodbye(reason: String?, now: Long): Ending {
        val mac = macID
        if (reason == Goodbye.SIBLING_FOLLOW && sent == null && handoffPin == null &&
            paired && !locked && activeWindow && mac != null && launchID != null) {
            val pin = Pin(mac, launchID)
            handoffPin = pin
            switchingUntil = now + WindowPicker.HANDOFF_MS
            succeeded = false
            return Ending.Switch(pin, switchingUntil)
        }
        if (reason == Goodbye.WINDOW_SWITCH && sent != null) {
            val choice = sent ?: return Ending.Stop
            val deadline = choice.at + WindowPicker.GRANT_MS
            if (now >= deadline) {
                cancel()
                return Ending.Stop
            }
            val pin = choice.pin
            sent = null
            handoffPin = pin
            switchingUntil = minOf(deadline, now + WindowPicker.HANDOFF_MS)
            succeeded = false
            return Ending.Switch(pin, switchingUntil)
        }
        if (sent != null || handoffPin != null || reason == Goodbye.WINDOW_SWITCH || reason == Goodbye.SIBLING_FOLLOW) {
            cancel()
            return Ending.Stop
        }
        return Ending.Continue
    }

    /**
     * A socket that closed with no goodbye. A choose still waiting for `windowSwitch` stops.
     * A handoff already under way may dial the same Mac again until its 20s run out.
     */
    fun onSocketFailure(now: Long): Ending {
        if (sent != null) {
            cancel()
            return Ending.Stop
        }
        val pin = handoffPin ?: return Ending.Continue
        if (now >= switchingUntil) {
            cancel()
            return Ending.Stop
        }
        return Ending.RetrySame(pin, switchingUntil)
    }

    fun noteStream(list: WindowList, macID: String?, now: Long): Arrival {
        val choice = sent?.takeIf { it.waiting }
        if (choice != null && pickerEligible(list) && list.active is Source.Window &&
            sameStream(list, choice.pin, macID)) {
            sent = null
            succeeded = true
            localNote = null
            activeWindow = true
            launchID = list.launchID
            if (list.windowPicker != null) applyIncoming(list.windowPicker, now)
            return Arrival.CONFIRMED
        }
        if (latched == Arrival.CONFIRMED || latched == Arrival.EXPIRED) {
            val arrived = latched
            latched = Arrival.IGNORED
            return arrived
        }
        val pin = handoffPin ?: return Arrival.IGNORED
        if (now >= switchingUntil || macID == null || macID != pin.macID || list.launchID != pin.launchID ||
            list.scopedWindow != true || list.locked == true || list.active is Source.Desktop) {
            handoffPin = null
            switchingUntil = 0L
            return Arrival.FOREIGN
        }
        if (list.active is Source.Window) {
            handoffPin = null
            switchingUntil = 0L
            succeeded = true
            activeWindow = true
            return Arrival.CONFIRMED
        }
        if (list.windowPicker == null || list.windowPicker.phase == WindowPicker.Phase.DENIED) {
            handoffPin = null
            switchingUntil = 0L
            succeeded = false
            applyIncoming(list.windowPicker, now)
            return Arrival.EXPIRED
        }
        return Arrival.IGNORED
    }

    /** The Mac did not grant the first window or begin a switch before the deadline. */
    fun grantExpired(now: Long): Boolean {
        val choice = sent ?: return false
        if (now - choice.at < WindowPicker.GRANT_MS) return false
        sent = null
        succeeded = false
        localNote = WindowPicker.TIMED_OUT
        latched = Arrival.EXPIRED
        return true
    }

    fun handoffExpired(now: Long): Boolean {
        if (handoffPin == null || now < switchingUntil) return false
        handoffPin = null
        switchingUntil = 0L
        return true
    }

    fun cancel() {
        sent = null
        handoffPin = null
        switchingUntil = 0L
        assignAdvertised(null)
        seenOffer = null
        paired = false
        locked = false
        activeWindow = false
        mirrorGalleryScope = null
        succeeded = false
        localNote = null
        deniedUntil = 0L
        runningFreshAt = Long.MIN_VALUE
        installedFreshAt = Long.MIN_VALUE
        pendingFresh = null
        pendingQuery = null
        searchedOffer = null
        queryAskedAt = 0L
        searchNote = null
        droppedPage = null
        closedInput = false
        requestedPage = null
        latched = Arrival.IGNORED
    }

    private fun capabilities(phase: WindowPicker.Phase, installed: Boolean = false) = WindowPicker.Advertised(
        phase, null, emptyList(),
        supportsIcons = advertised?.supportsIcons == true,
        supportsReopenLast = advertised?.supportsReopenLast == true,
        supportsAllApps = advertised?.supportsAllApps == true,
        installedCatalog = installed && advertised?.supportsAllApps == true,
        supportsSearch = advertised?.supportsSearch == true,
        supportsPreviews = advertised?.supportsPreviews == true,
        supportsWindowPreviews = advertised?.supportsWindowPreviews == true,
        supportsOffscreenPreviews = advertised?.supportsOffscreenPreviews == true,
    )

    /** A missing launch id matches. Two different ids do not. */
    private fun sameStream(list: WindowList, pin: Pin, id: String?): Boolean {
        if (id != null && id != pin.macID) return false
        val pinned = pin.launchID
        val current = list.launchID
        return pinned == null || current == null || pinned == current
    }

    /** Scoped, unlocked, and not the Desktop. The waiting `none` source still qualifies. */
    private fun pickerEligible(list: WindowList?): Boolean =
        paired && list != null && list.locked != true && list.scopedWindow == true && list.active !is Source.Desktop

    /** Denial, a missing picker, or a list that is no longer this share. A present available/pending is not. */
    private fun selectionEnded(list: WindowList, eligible: Boolean): Boolean {
        if (!eligible) return true
        val incoming = list.windowPicker ?: return true
        return incoming.phase == WindowPicker.Phase.DENIED
    }

    private fun endSelection(list: WindowList, now: Long) {
        sent = null
        succeeded = false
        localNote = null
        activeWindow = pickerEligible(list) && list.active is Source.Window
        latched = Arrival.EXPIRED
        if (pickerEligible(list) && list.windowPicker != null) applyIncoming(list.windowPicker, now)
        else {
            assignAdvertised(null)
            seenOffer = null
        }
    }

    private fun applyIncoming(incoming: WindowPicker.Advertised?, now: Long): Boolean {
        if (incoming?.ignored == true) {
            if (advertised == null) {
                assignAdvertised(WindowPicker.Advertised(WindowPicker.Phase.AVAILABLE, null, emptyList(),
                    supportsIcons = incoming.supportsIcons, supportsReopenLast = incoming.supportsReopenLast,
                    supportsAllApps = incoming.supportsAllApps, supportsSearch = incoming.supportsSearch,
                    supportsPreviews = incoming.supportsPreviews, supportsWindowPreviews = incoming.supportsWindowPreviews,
                    supportsOffscreenPreviews = incoming.supportsOffscreenPreviews))
            } else {
                assignAdvertised(advertised?.copy(
                    supportsIcons = advertised?.supportsIcons == true || incoming.supportsIcons,
                    supportsReopenLast = advertised?.supportsReopenLast == true || incoming.supportsReopenLast,
                    supportsAllApps = advertised?.supportsAllApps == true || incoming.supportsAllApps,
                    supportsSearch = advertised?.supportsSearch == true || incoming.supportsSearch,
                    supportsPreviews = advertised?.supportsPreviews == true || incoming.supportsPreviews,
                    supportsWindowPreviews = advertised?.supportsWindowPreviews == true || incoming.supportsWindowPreviews,
                    supportsOffscreenPreviews = advertised?.supportsOffscreenPreviews == true || incoming.supportsOffscreenPreviews,
                ))
            }
            return false
        }
        if (incoming != null && (incoming.phase == WindowPicker.Phase.PENDING || incoming.phase == WindowPicker.Phase.READY)) {
            val lookup = pendingFresh
            if (lookup != null && incoming.installedCatalog != lookup) return false
            if (lookup != null && incoming.phase == WindowPicker.Phase.READY && !incoming.query.isNullOrEmpty()) {
                return false
            }
            if (closedInput && sent == null) {
                val previousPhase = advertised?.phase
                val close = previousPhase == WindowPicker.Phase.PENDING || previousPhase == WindowPicker.Phase.READY
                assignAdvertised(WindowPicker.Advertised(
                    WindowPicker.Phase.AVAILABLE, null, emptyList(),
                    supportsIcons = advertised?.supportsIcons == true || incoming.supportsIcons,
                    supportsReopenLast = advertised?.supportsReopenLast == true || incoming.supportsReopenLast,
                    supportsAllApps = advertised?.supportsAllApps == true || incoming.supportsAllApps,
                    supportsSearch = advertised?.supportsSearch == true || incoming.supportsSearch,
                    supportsPreviews = advertised?.supportsPreviews == true || incoming.supportsPreviews,
                    supportsWindowPreviews = advertised?.supportsWindowPreviews == true || incoming.supportsWindowPreviews,
                    supportsOffscreenPreviews = advertised?.supportsOffscreenPreviews == true || incoming.supportsOffscreenPreviews,
                ))
                seenOffer = null
                pendingFresh = null
                pendingQuery = null
                searchedOffer = null
                searchNote = null
                requestedPage = null
                return close
            }
        }
        if (incoming?.phase == WindowPicker.Phase.READY) {
            val dropped = droppedPage
            if (dropped != null && incoming.offer == dropped.first && incoming.page == dropped.second &&
                pendingFresh == null) return false
            val waiting = requestedPage
            // A new offer replaces the list. Only a late page of the offer still on screen is stale.
            if (waiting != null && pendingFresh == null && incoming.offer == advertised?.offer &&
                incoming.page != waiting) return false
            val echoed = incoming.query.orEmpty()
            val wanted = pendingQuery
            if (wanted != null) {
                if (incoming.offer != searchedOffer || echoed != wanted) return false
                pendingQuery = null
                searchedOffer = null
                searchNote = null
            } else if (incoming.offer != null && incoming.offer == advertised?.offer &&
                echoed != advertised?.query.orEmpty()) {
                return false
            }
        }
        if (incoming?.phase == WindowPicker.Phase.DENIED && incoming.note != null && localNote != null) {
            localNote = null
            latched = Arrival.EXPIRED
        }
        val previousPhase = advertised?.phase
        val previousOffer = seenOffer
        val nextOffer = incoming?.offer?.takeIf { incoming.phase == WindowPicker.Phase.READY }
        when {
            incoming?.phase == WindowPicker.Phase.PENDING && previousPhase == WindowPicker.Phase.PENDING -> Unit
            incoming?.phase == WindowPicker.Phase.PENDING -> phaseAt = now
            incoming?.phase == WindowPicker.Phase.READY && previousPhase == WindowPicker.Phase.READY && nextOffer == previousOffer -> Unit
            incoming?.phase == WindowPicker.Phase.READY -> phaseAt = now
            incoming?.phase == WindowPicker.Phase.DENIED && previousPhase != WindowPicker.Phase.DENIED -> {
                phaseAt = now
                deniedUntil = now + WindowPicker.DENIED_MS
            }
        }
        val close = incoming?.phase == WindowPicker.Phase.DENIED ||
            (previousPhase == WindowPicker.Phase.READY &&
                (incoming?.phase != WindowPicker.Phase.READY || nextOffer != previousOffer)) ||
            (incoming == null &&
                (previousPhase == WindowPicker.Phase.PENDING || previousPhase == WindowPicker.Phase.READY))
        if (incoming?.phase == WindowPicker.Phase.DENIED) {
            pendingQuery = null
            searchedOffer = null
        }
        val keepSearch = advertised?.supportsSearch == true || incoming?.supportsSearch == true
        assignAdvertised(incoming?.let { next ->
            if (next.supportsSearch || !keepSearch) next else next.copy(supportsSearch = true)
        })
        seenOffer = nextOffer
        requestedPage = null
        if (incoming?.phase != WindowPicker.Phase.PENDING) pendingFresh = null
        if (incoming?.phase == WindowPicker.Phase.READY && incoming.offer != droppedPage?.first) droppedPage = null
        if (incoming?.phase == WindowPicker.Phase.READY || incoming?.phase == WindowPicker.Phase.DENIED) {
            closedInput = false
        }
        return close
    }

}
