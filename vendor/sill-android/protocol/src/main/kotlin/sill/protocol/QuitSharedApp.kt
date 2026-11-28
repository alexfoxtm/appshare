package sill.protocol

/**
 * Galaxy opt-in for quitting the shared app from Menus → Shared Window.
 *
 * A fresh kind 27 for that menu carries `quitSharedApp: true` only while this viewer is the
 * authorized, unlocked, foreground controller of the live scope. Older viewers omit the key.
 * An older host ignores it. The host may then add a kind 24 row whose `action` is
 * [ACTION] and whose title is [ITEM_TITLE]. The press is still kind 25: version, id, title,
 * token, and the live scope. Nothing here is a key command or a forced termination.
 */
object QuitSharedApp {
    const val ACTION = "quitSharedApp"
    const val WINDOW_MENU = "Shared Window"
    const val ITEM_TITLE = "Quit Shared App…"
    const val CONFIRM_TITLE = "Quit Shared App?"
    const val CONFIRM_BUTTON = "Quit Shared App"

    data class Row(val id: String, val title: String, val version: Int, val quitEpoch: Long)

    /** Facts captured when the person asks to quit, and checked again before the press is sent. */
    data class Capture(
        val session: Any,
        val scope: String,
        val launchID: String,
        val windowId: Long,
        val app: String,
        val menuApp: String?,
        val row: Row,
    )

    data class Live(
        val session: Any?,
        val ended: Boolean,
        val paired: Boolean,
        val foreground: Boolean,
        val locked: Boolean,
        val scope: String?,
        val launchID: String?,
        val windowId: Long?,
        val app: String?,
        val menuApp: String?,
        val menuVersion: Int?,
        val stale: Boolean,
        val authorized: Boolean,
    )

    fun isWindowMenu(row: MenuRow): Boolean =
        row.submenu && !row.separator && !row.id.isNullOrEmpty() && row.title == WINDOW_MENU

    fun isQuit(row: MenuRow): Boolean =
        row.action == ACTION && row.quitEpoch != null && !row.separator && !row.submenu && row.enabled &&
            !row.id.isNullOrEmpty() && row.title.isNotEmpty()

    /** True only for a fresh fetch of the scoped window menu while control of that scope is live. */
    fun optIn(menu: MenuRow, live: Live): Boolean {
        if (!isWindowMenu(menu)) return false
        val version = menu.version ?: return false
        return version == live.menuVersion && controlReady(live)
    }

    fun capture(row: MenuRow, live: Live): Capture? {
        if (!isQuit(row) || !controlReady(live)) return null
        val session = live.session ?: return null
        val scope = live.scope ?: return null
        val launchID = live.launchID ?: return null
        val windowId = live.windowId ?: return null
        val app = live.app ?: return null
        val version = row.version ?: return null
        val id = row.id ?: return null
        val quitEpoch = row.quitEpoch ?: return null
        if (version != live.menuVersion) return null
        return Capture(session, scope, launchID, windowId, app, live.menuApp, Row(id, row.title, version, quitEpoch))
    }

    fun stillCurrent(captured: Capture, live: Live, row: MenuRow): Boolean {
        if (live.session !== captured.session || !controlReady(live)) return false
        if (live.scope != captured.scope || live.launchID != captured.launchID) return false
        if (live.windowId != captured.windowId || live.app != captured.app || live.menuApp != captured.menuApp) return false
        if (live.menuVersion != captured.row.version) return false
        return row.id == captured.row.id && row.title == captured.row.title && row.version == captured.row.version &&
            row.quitEpoch == captured.row.quitEpoch &&
            row.action == ACTION && row.enabled && !row.separator && !row.submenu
    }

    /** The queued kind 25 is dropped when the share it was checked against is no longer that share. */
    fun wireStill(captured: Capture, list: WindowList?, paired: Boolean): Boolean {
        if (!paired || list == null || list.scopedWindow != true || list.locked == true || list.offConsole == true) return false
        if (list.scopedWindowSwitchFailed || list.scopedWindowSwitch != captured.scope || list.launchID != captured.launchID) return false
        val window = list.active as? Source.Window ?: return false
        return window.id == captured.windowId && appKey(list) == captured.app
    }

    fun confirmMessage(menuApp: String?): String {
        val name = menuApp?.takeIf { it.isNotBlank() } ?: "the shared app"
        return "Quitting closes all windows of $name. macOS may ask to save."
    }

    /**
     * This paired list is the live scoped window this viewer may control.
     * A lock, the Desktop, a failed switch, or a missing scope is not.
     */
    fun authorized(list: WindowList?, paired: Boolean): Boolean {
        if (!paired || list == null || list.scopedWindow != true || list.locked == true || list.offConsole == true) return false
        if (list.scopedWindowSwitchFailed || list.launchID.isNullOrEmpty()) return false
        val scope = list.scopedWindowSwitch ?: return false
        if (!ScopedField.validToken(scope) || list.active !is Source.Window) return false
        return !appKey(list).isNullOrEmpty()
    }

    fun appKey(list: WindowList?): String? {
        val window = list?.active as? Source.Window ?: return null
        val info = list.windows.firstOrNull { it.id == window.id } ?: return null
        return appKey(info.bundleID, info.appName)
    }

    fun appKey(bundleID: String?, appName: String?): String? =
        bundleID?.takeIf { it.isNotEmpty() } ?: appName?.takeIf { it.isNotEmpty() }

    private fun controlReady(live: Live): Boolean {
        val scope = live.scope ?: return false
        if (live.session == null || live.ended || !live.paired || !live.foreground || live.locked || live.stale) return false
        if (!live.authorized || live.windowId == null || live.app.isNullOrEmpty() || live.launchID.isNullOrEmpty()) return false
        return ScopedField.validToken(scope)
    }
}
