package sill.android

import sill.protocol.MacDock
import sill.protocol.WindowList

/**
 * The phone's side of the Mac's Dock (kind 218, sill.protocol.MacDock) for one session: the catalog the Mac last
 * sent, its icons decoded, when to ask again, and the one open waiting for its answer. No drawing and no sending:
 * MainActivity sends what this allows and [StreamView] draws the tiles.
 *
 * Icons are decoded once per distinct image and kept for the session ([ICON_CACHE]), so a new catalog with the same
 * apps redraws in place without decoding again. A catalog belongs to the viewer mode it was asked under: a new mode
 * drops it and asks again, as the Mac's ids for the old one no longer resolve.
 */
internal class MacDockState<Icon : Any>(private val decode: (ByteArray) -> Icon?) {
    data class Opening(val offer: String, val id: String, val name: String, val windows: Boolean, val at: Long)

    var catalog: MacDock.Catalog? = null
        private set
    var icons: Map<String, Icon> = emptyMap()
        private set
    var opening: Opening? = null
        private set

    private var served = false
    private var scope: String? = null
    private var requestedAt: Long? = null
    private val cache = object : LinkedHashMap<String, Icon>(16, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Icon>?) = size > ICON_CACHE
    }

    /**
     * A list from the Mac. True when a catalog must be asked for now: the Mac started serving its Dock, or the viewer
     * mode changed under it. A Mac that stops serving it (locked, older, not paired) drops everything.
     */
    fun observe(list: WindowList?): Boolean {
        if (!MacDock.advertised(list)) {
            if (served) clear()
            return false
        }
        val next = "${list?.viewerModes?.generation}:${list?.viewerModes?.active}"
        val changed = !served || next != scope
        served = true
        scope = next
        if (changed) {
            catalog = null
            icons = emptyMap()
            opening = null
            requestedAt = null
        }
        return changed
    }

    /** Whether to send a request now: at most one every [REQUEST_SPACING_MS] unless [force]d; records it. */
    fun request(now: Long, force: Boolean): Boolean {
        if (!served) return false
        val last = requestedAt
        if (!force && last != null && now - last < REQUEST_SPACING_MS) return false
        requestedAt = now
        return true
    }

    /** A request that could not be sent does not hold off the next one. */
    fun requestUnsent() { requestedAt = null }

    /** The Mac's catalog: shown as it is, each icon decoded or taken from the cache. */
    fun received(next: MacDock.Catalog) {
        if (!served) return
        catalog = next
        val decoded = LinkedHashMap<String, Icon>()
        for (app in next.apps) {
            val key = app.icon ?: continue
            val icon = cache[key] ?: app.iconPng()?.let(decode)?.also { cache[key] = it } ?: continue
            decoded[app.id] = icon
        }
        icons = decoded
    }

    /**
     * One tap on a Dock app: the open to wait for, or null when it names nothing in the current catalog or another
     * open is still waiting (one at a time, the Mac spaces them too).
     */
    fun open(offer: String, id: String, windows: Boolean, now: Long): Opening? {
        val shown = catalog ?: return null
        if (shown.offer != offer) return null
        val app = shown.apps.firstOrNull { it.id == id } ?: return null
        opening?.let { if (now - it.at < OPEN_WAIT_MS) return null }
        return Opening(offer, id, app.name, windows, now).also { opening = it }
    }

    /**
     * The pick from a copy list. [offer] and [id] are the copy offer's, not a catalog app's, so this does not look
     * them up. One open at a time, the same wait as [open].
     */
    fun openCopy(offer: String, id: String, name: String, windows: Boolean, now: Long): Opening? {
        if (!served || name.isBlank()) return null
        opening?.let { if (now - it.at < OPEN_WAIT_MS) return null }
        return Opening(offer, id, name, windows, now).also { opening = it }
    }

    /** The open was not sent, or its wait ran out: forget it. */
    fun abandon(which: Opening) { if (opening == which) opening = null }

    /** The Mac's answer: the open it answers, or null for an answer to nothing this phone waits for. */
    fun result(answer: MacDock.Result): Opening? {
        val waiting = opening ?: return null
        if (waiting.offer != answer.offer || waiting.id != answer.id) return null
        opening = null
        return waiting
    }

    fun clear() {
        served = false
        scope = null
        catalog = null
        icons = emptyMap()
        opening = null
        requestedAt = null
    }

    companion object {
        const val REQUEST_SPACING_MS = 2_000L
        /** The Mac waits up to 8 s for a launched app's window; the phone waits a little longer for the answer. */
        const val OPEN_WAIT_MS = 12_000L
        const val ICON_CACHE = 128
    }
}
