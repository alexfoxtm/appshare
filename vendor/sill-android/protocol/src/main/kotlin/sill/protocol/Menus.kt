package sill.protocol

/**
 * Kinds 24, 25 and 27: the streamed app's menus (MacMenu.swift). The host sends the app that owns
 * the window the device selected. This device asks once per connection, with a kind 27 that has no
 * id, and then opens one menu at a time.
 *
 * Titles are shortened the way any text from the Mac is shown. State is the session's.
 */
data class MenuRow(
    val id: String?,
    val title: String,
    val keyLabel: String?,
    val enabled: Boolean,
    val submenu: Boolean,
    val separator: Boolean,
    val mark: String?,
    val version: Int?,
    /**
     * [QuitSharedApp.ACTION] when the host marked this row. Any other value is ignored.
     * [quitEpoch] is set only when this row answered the opted-in fetch that asked for it.
     */
    val action: String? = null,
    val quitEpoch: Long? = null,
)

data class MacMenuMessage(
    val version: Int?,
    val app: String?,
    val menus: List<MenuRow>?,
    val answering: Int?,
    val menu: String?,
    val items: List<MenuRow>?,
    val more: Int?,
    val pressed: Boolean?,
    val stale: Boolean,
    val note: String?,
)

object MacMenus {
    const val MAX_MENUS = 32
    const val CHANGED = "The menus changed. Open the menu again."
    const val NO_ITEMS = "No items"

    fun parse(payload: ByteArray): MacMenuMessage? {
        val m = Json.parseObject(payload) ?: return null
        val version = m.long("version")?.toInt()
        return MacMenuMessage(
            version = version,
            app = m.str("app")?.let { SafeText.label(it, 100) }?.takeIf { it.isNotEmpty() },
            menus = m.list("menus")?.let { rows(it, version) },
            answering = m.long("answering")?.toInt(),
            menu = m.str("menu"),
            items = m.list("items")?.let { rows(it, version) },
            more = m.long("more")?.toInt(),
            pressed = m.bool("pressed"),
            stale = m.bool("stale") == true,
            note = m.str("note")?.let { SafeText.label(it, 300) }?.takeIf { it.isNotEmpty() },
        )
    }

    private fun rows(list: List<Any?>, version: Int?): List<MenuRow> {
        val out = ArrayList<MenuRow>()
        for (e in list) {
            if (out.size >= 500) break
            @Suppress("UNCHECKED_CAST")
            val m = e as? Map<String, Any?> ?: continue
            val sep = m.bool("separator") == true
            val title = SafeText.label(m.str("title") ?: "", 100)
            if (!sep && title.isEmpty()) continue
            out.add(
                MenuRow(
                    id = m.str("id"),
                    title = if (sep) "" else title,
                    keyLabel = m.str("key")?.let { SafeText.label(it, 16) }?.takeIf { it.isNotEmpty() },
                    enabled = !sep && (m.bool("enabled") ?: true),
                    submenu = m.bool("submenu") == true,
                    separator = sep,
                    mark = m.str("mark")?.take(4),
                    version = version,
                    action = m.str("action")?.takeIf { it == QuitSharedApp.ACTION },
                )
            )
        }
        return out
    }

    fun subscribe(token: Int): Map<String, Any?> = linkedMapOf("token" to token)

    fun fetch(version: Int, id: String, title: String, token: Int, quitSharedApp: Boolean = false): Map<String, Any?> {
        val body = linkedMapOf<String, Any?>("version" to version, "id" to id, "title" to title, "token" to token)
        if (quitSharedApp) body["quitSharedApp"] = true
        return body
    }

    fun press(version: Int, id: String, title: String, token: Int): Map<String, Any?> =
        linkedMapOf("version" to version, "id" to id, "title" to title, "token" to token)
}

sealed class MenuPress {
    data class Send(val body: Map<String, Any?>) : MenuPress()
    data class Refused(val note: String) : MenuPress()
}

/** What [MacMenuModel.receive] settled. */
sealed class MenuUpdate {
    data class Top(val app: String?, val rows: List<MenuRow>, val note: String?, val stale: Boolean) : MenuUpdate()
    data class Items(val id: String, val rows: List<MenuRow>, val more: Int, val note: String?, val stale: Boolean) : MenuUpdate()
    data class Message(val text: String) : MenuUpdate()
    data class Pressed(val ok: Boolean, val note: String?) : MenuUpdate()
    object Ignored : MenuUpdate()
}

class MacMenuModel {
    var version: Int? = null
        private set
    var app: String? = null
        private set
    var rows: List<MenuRow> = emptyList()
        private set
    var note: String? = null
        private set
    var stale: Boolean = false
        private set
    var subscribed: Boolean = false
        private set

    private var nextToken = 0
    private var waitingId: String? = null
    private var waitingVersion: Int? = null
    private var waitingToken: Int? = null
    /** Epoch of the opted-in fetch waiting for items. Null means that answer cannot show Quit. */
    private var waitingQuitEpoch: Long? = null
    private var nextQuitEpoch = 1L
    private val choices = HashMap<Int, Pair<String, String>>()

    fun reset() {
        version = null
        app = null
        rows = emptyList()
        note = null
        stale = false
        subscribed = false
        nextToken = 0
        clearWait()
        choices.clear()
    }

    /** The one subscription for this connection. Null when it was already sent. */
    fun subscribe(): Map<String, Any?>? {
        if (subscribed) return null
        subscribed = true
        return MacMenus.subscribe(++nextToken)
    }

    fun open(row: MenuRow, quitSharedApp: Boolean = false): Map<String, Any?>? {
        val id = row.id ?: return null
        if (!row.submenu || stale) return null
        val v = row.version ?: version ?: return null
        if (version != null && v != version) return null
        val token = ++nextToken
        waitingId = id
        waitingVersion = v
        waitingToken = token
        val opted = quitSharedApp && QuitSharedApp.isWindowMenu(row)
        waitingQuitEpoch = if (opted) nextQuitEpoch++ else null
        return MacMenus.fetch(v, id, row.title, token, quitSharedApp = opted)
    }

    /** Retire only this fetch so its late reply cannot open or operate a newer menu. */
    fun cancelOpen(token: Int) {
        if (waitingToken == token) clearWait()
    }

    fun choose(row: MenuRow): MenuPress {
        if (row.separator || row.submenu) return MenuPress.Refused(MacMenus.NO_ITEMS)
        val id = row.id
        if (id == null || row.title.isEmpty()) return MenuPress.Refused(MacMenus.NO_ITEMS)
        if (stale) return MenuPress.Refused(note ?: "The menus aren't answering.")
        if (!row.enabled) return MenuPress.Refused("That item is disabled.")
        val v = row.version ?: version ?: return MenuPress.Refused(MacMenus.CHANGED)
        if (version != null && v != version) return MenuPress.Refused(MacMenus.CHANGED)
        val token = ++nextToken
        choices[token] = id to row.title
        if (choices.size > 16) choices.remove(choices.keys.minOrNull())
        return MenuPress.Send(MacMenus.press(v, id, row.title, token))
    }

    fun receive(payload: ByteArray): MenuUpdate {
        val msg = MacMenus.parse(payload) ?: return MenuUpdate.Ignored
        if (msg.menus != null) return top(msg)
        val token = msg.answering
        if (token != null && msg.items != null) return items(msg, token)
        if (token != null && msg.pressed != null) return pressed(msg, token)
        return MenuUpdate.Ignored
    }

    private fun top(msg: MacMenuMessage): MenuUpdate {
        val changed = version != null && msg.version != null && msg.version != version
        version = msg.version
        app = msg.app
        stale = msg.stale
        note = msg.note
        rows = (msg.menus ?: emptyList())
            .filter { it.action != QuitSharedApp.ACTION }
            .take(MacMenus.MAX_MENUS)
            .map { it.copy(enabled = it.enabled && !msg.stale) }
        if (changed && waitingToken != null) {
            clearWait()
            return MenuUpdate.Message(MacMenus.CHANGED)
        }
        return MenuUpdate.Top(app, rows, note, stale)
    }

    private fun items(msg: MacMenuMessage, token: Int): MenuUpdate {
        if (token != waitingToken) return MenuUpdate.Ignored
        val id = waitingId ?: return MenuUpdate.Ignored
        if (msg.version != null && waitingVersion != null && msg.version != waitingVersion) {
            clearWait()
            return MenuUpdate.Message(MacMenus.CHANGED)
        }
        val quitEpoch = waitingQuitEpoch
        clearWait()
        if (msg.stale) stale = true
        val shown = ArrayList<MenuRow>()
        for (row in msg.items ?: emptyList()) {
            val kept = acceptFetched(row, quitEpoch) ?: continue
            shown.add(if (msg.stale) kept.copy(enabled = false) else kept)
        }
        val more = (msg.more ?: 0).coerceAtLeast(0)
        return MenuUpdate.Items(id, shown, more, msg.note ?: note, msg.stale || stale)
    }

    private fun pressed(msg: MacMenuMessage, token: Int): MenuUpdate {
        if (choices.remove(token) == null) return MenuUpdate.Ignored
        return MenuUpdate.Pressed(msg.pressed == true, msg.note)
    }

    /** A quit row is kept only for the opted-in fetch that is being answered, with that fetch's epoch. */
    private fun acceptFetched(row: MenuRow, quitEpoch: Long?): MenuRow? {
        if (row.separator || row.action != QuitSharedApp.ACTION) return row
        if (row.submenu || quitEpoch == null) return null
        return row.copy(quitEpoch = quitEpoch)
    }

    private fun clearWait() {
        waitingId = null
        waitingVersion = null
        waitingToken = null
        waitingQuitEpoch = null
    }
}
