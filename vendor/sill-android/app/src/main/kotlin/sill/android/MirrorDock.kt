package sill.android

import sill.protocol.MacDock
import sill.protocol.SafeText
import sill.protocol.Source
import sill.protocol.ViewerModes
import sill.protocol.WindowList
import sill.protocol.WindowPicker
import kotlin.math.abs
import kotlin.math.max

/*
 * The Dock (owner, 2026-12-05): rounded tiles on a translucent bar that floats over the bottom of the picture,
 * with a small dot under the current tile. In Full Screen Mirror its tiles switch the shown display's desktops,
 * after one tile per display when the Mac has more than one; in windows mode they switch the shared app's
 * windows, and the last tile opens the window picker. It replaces the desktop pictures. This file is the part
 * with no drawing, the same rules as the Apple viewer's MirrorDock.swift; DockBar.kt draws it.
 *
 * With a Mac that serves its Dock (kind 218, owner, 2026-12-06), the Dock opens on the Mac's own Dock apps, in the
 * Mac's order, in both modes: one tap opens or brings up that app ([DockModel.apps]), with the dot under a running
 * app as on the Mac. The desktops and displays (Mirror) or the shared app's windows (windows mode) move to the Dock's
 * second page, behind its Display or Windows button ([DockPresence.secondary]). An older Mac keeps the tiles above.
 *
 * The floating capsule, the separate handle that fades when idle and comes back on a touch, and keeping to the
 * picture's page of a folded screen follow Marionette's ControlStrip (github.com/TuringSoftware/Marionette,
 * App/, GPL-3.0): ideas only, none of its code.
 */

internal sealed interface DockAction {
    /** Show this display, as the display picks do. */
    data class Display(val id: String) : DockAction
    /** Switch the shown display to this desktop (a Space), by its Mission Control id. */
    data class Desktop(val display: String, val space: String) : DockAction
    /** Show this window of the shared app, as its header tab does. */
    data class Window(val id: Long) : DockAction
    /** Open the window picker for other apps. */
    data object OtherApps : DockAction
    /** Open or bring up this app of the Mac's Dock, by its catalog id (kind 218). */
    data class App(val id: String) : DockAction
}

internal data class DockTile(
    val action: DockAction,
    /** The face: a desktop's number, "Display 2", a window's short title, "Other Apps". */
    val label: String,
    /** What TalkBack reads. */
    val description: String,
    /** The app whose icon a window tile shows. */
    val bundleID: String?,
    val current: Boolean,
    /** False while the tile cannot act: it is current, or the Mac does not allow the change now. */
    val enabled: Boolean,
    /** An app of the Mac's Dock that is running: the dot under it, as on the Mac. */
    val running: Boolean = false,
) {
    val key: String get() = when (action) {
        is DockAction.Display -> "display:${action.id}"
        is DockAction.Desktop -> "desktop:${action.display}:${action.space}"
        is DockAction.Window -> "window:${action.id}"
        DockAction.OtherApps -> "otherApps"
        is DockAction.App -> "app:${action.id}"
    }
}

internal data class DockItems(
    /** Displays in Mirror (only with more than one), the shared app's windows in windows mode. */
    val leading: List<DockTile>,
    /** The shown display's desktops in Mirror; the tile that opens the picker in windows mode. */
    val trailing: List<DockTile>,
) {
    /** A divider sits between the two groups when both have tiles. */
    val divided get() = leading.isNotEmpty() && trailing.isNotEmpty()
    val tiles get() = leading + trailing
    val isEmpty get() = leading.isEmpty() && trailing.isEmpty()
    val current get() = trailing.firstOrNull { it.current } ?: leading.firstOrNull { it.current }

    /**
     * Whether the Dock is there to open: it has tiles, or a shortcut after them that can act now. One display with
     * no Spaces (an older Mac, or a host that cannot read them) still gets the Mirror toolbar's actions from it.
     */
    fun offered(shortcuts: List<DockShortcut>) = !isEmpty || shortcuts.any { it.enabled }

    companion object {
        val NONE = DockItems(emptyList(), emptyList())
    }
}

internal object DockModel {
    /** A window tile's title is cut to this many characters; TalkBack reads all of it. */
    const val SHORT_TITLE = 24

    /**
     * Full Screen Mirror: with more than one display, one tile per display (the shown one current), then one tile
     * per desktop of the shown display in Mission Control order, numbered from 1. The host's per-display catalog
     * wins over the single-display list. A full-screen app's Space is a numbered desktop too: the host sends no
     * app icon or name for it.
     */
    fun mirror(mirror: ViewerModes.Mirror?, canPickDisplay: Boolean, canSwitchDesktop: Boolean): DockItems {
        if (mirror == null || mirror.displays.none { it.id == mirror.display }) return DockItems.NONE
        val displays = if (mirror.displays.size < 2) emptyList() else mirror.displays.mapIndexed { index, display ->
            val current = display.id == mirror.display
            val name = SafeText.label(display.name)
            DockTile(DockAction.Display(display.id), "Display ${index + 1}",
                if (name.isEmpty()) "Display ${index + 1}" else "Display ${index + 1}, $name",
                null, current, canPickDisplay && !current)
        }
        val group = mirror.workspaces?.displays?.firstOrNull { it.display == mirror.display }
        val (currentSpace, ids) = when {
            group != null -> group.current to group.ids
            mirror.spaces != null -> mirror.spaces!!.current to mirror.spaces!!.ids
            else -> null to emptyList()
        }
        val desktops = ids.mapIndexed { index, id ->
            val current = id == currentSpace
            DockTile(DockAction.Desktop(mirror.display, id), "${index + 1}", "Desktop ${index + 1}", null,
                current, canSwitchDesktop && !current)
        }
        return DockItems(displays, desktops)
    }

    /**
     * Windows mode: one tile per window of the shared app, in the header tabs' order, the shown one current, then
     * the tile that opens the picker for other apps. A Mac too old to switch windows in place still lists them,
     * without letting a tap act, and still offers the picker.
     */
    fun windows(list: WindowList?, canSwitch: Boolean, canPick: Boolean): DockItems {
        if (list == null || list.scopedWindow != true || list.locked == true) return DockItems.NONE
        val active = list.active as? Source.Window ?: return DockItems.NONE
        if (list.windows.none { it.id == active.id }) return DockItems.NONE
        val windows = list.windows.sortedBy { it.id }.map { window ->
            val title = SafeText.label(window.title, WindowPicker.MAX_TITLE).ifBlank { "Untitled Window" }
            val app = SafeText.label(window.appName)
            val current = window.id == active.id
            DockTile(DockAction.Window(window.id), short(title), if (app.isEmpty()) title else "$app, $title",
                window.bundleID, current, canSwitch && !current)
        }
        return DockItems(windows, listOf(otherApps(canPick)))
    }

    /** The tile that opens the window picker, the last of the windows-mode Dock. */
    fun otherApps(canPick: Boolean) =
        DockTile(DockAction.OtherApps, "Other Apps", "Choose another app or window", null, false, canPick)

    /**
     * The Mac's Dock (kind 218) in the Mac's own order: one tile per app with its name and icon, the dot under a
     * running one, none current. [enabled]: whether a tap can act now (Mirror: its live control grant; windows mode:
     * no other choice under way).
     */
    fun apps(catalog: MacDock.Catalog?, enabled: Boolean): List<DockTile> = catalog?.apps.orEmpty().map { app ->
        DockTile(DockAction.App(app.id), app.name, if (app.running) "${app.name}, open" else app.name, null,
            current = false, enabled = enabled, running = app.running)
    }

    /**
     * Whether the Dock has a second page for this mode: Mirror's displays and desktops, or more than one window of
     * the shared app in windows mode.
     */
    fun hasSecondPage(navigation: DockItems, windows: Boolean) =
        if (windows) navigation.leading.size > 1 else !navigation.isEmpty

    /**
     * The page a Dock shows with a Mac that serves its Dock: the second page only while it was asked for and still
     * has tiles (a page that empties falls back to the apps, with its button gone); an older Mac's Dock is its
     * navigation alone. Windows mode's second page holds the shared app's windows without the picker tile; [picker]
     * ends the apps page, also before any window is shared.
     */
    fun page(apps: List<DockTile>, navigation: DockItems, picker: DockTile?, served: Boolean, secondary: Boolean,
             windows: Boolean): DockItems {
        if (!served) return navigation
        if (secondary && hasSecondPage(navigation, windows)) {
            return if (windows) DockItems(navigation.leading, emptyList()) else navigation
        }
        return DockItems(apps, listOfNotNull(picker))
    }

    fun short(title: String): String =
        if (title.length <= SHORT_TITLE) title else title.take(SHORT_TITLE - 1).trimEnd() + "…"
}

/**
 * When the Dock and its handle show. Times are milliseconds on one monotonic clock.
 *
 * The Dock is hidden at first. The handle, or the toolbar's desktop control, shows it; it hides 3 s after the last
 * touch on it, right after a pick, or on a tap outside it. The handle fades a few seconds after the last touch
 * anywhere on the picture and comes back on the next one; with TalkBack on it never fades.
 */
internal data class DockPresence(
    val shown: Boolean = false,
    val hideAt: Long? = null,
    val handleUntil: Long = 0L,
    /**
     * The Dock shows its second page (desktops and displays, or the shared app's windows) instead of the Mac's apps.
     * Hiding turns back to the apps ([hidden] starts afresh), so every reveal starts on them.
     */
    val secondary: Boolean = false,
) {
    fun reveal(now: Long) = copy(shown = true, hideAt = now + HIDE_AFTER_MS)

    /** The Display or Windows button, and Apps to come back: a touch on the Dock, so its 3 s restart. */
    fun flipPage(now: Long) = if (shown) copy(secondary = !secondary, hideAt = now + HIDE_AFTER_MS) else this

    /** The toolbar's desktop control. */
    fun toggled(now: Long) = if (shown) hidden(now) else reveal(now)

    /** A finger on the Dock, its scroll included, restarts its 3 s; the Dock's own scroll to its current tile does not. */
    fun touchedDock(now: Long) = if (shown) copy(hideAt = now + HIDE_AFTER_MS) else this

    /** Whether a touch on the Dock must be recorded now: a scroll reports every frame, a quarter second is enough. */
    fun wantsDockTouch(now: Long) = shown && (hideAt ?: 0L) - now < HIDE_AFTER_MS - 250L

    fun picked(now: Long) = hidden(now)
    fun tappedOutside(now: Long) = hidden(now)

    /** Any touch on the picture brings the handle back. */
    fun touchedScreen(now: Long) = copy(handleUntil = max(handleUntil, now + HANDLE_FADES_AFTER_MS))

    /** Nothing left to show (the Mac stopped offering desktops, the session ended). */
    fun emptied(now: Long) = if (shown) hidden(now) else this

    fun tick(now: Long) = if (shown && hideAt != null && now >= hideAt) hidden(now) else this

    fun hidden(now: Long) = DockPresence(shown = false, hideAt = null, handleUntil = now + HANDLE_FADES_AFTER_MS)

    fun handleVisible(now: Long, assistive: Boolean) = !shown && (assistive || now < handleUntil)

    /**
     * The next deadline that matters to what is visible, if any: the shown Dock's 3 s, or the shown handle's fade.
     * A handle the Dock covers has none, so its old deadline never stands in for the Dock's.
     */
    fun nextChange(now: Long): Long? = if (shown) hideAt else handleUntil.takeIf { it > now }

    /** Whether a touch on the picture must be recorded now: once a second is enough for a 4 s fade. */
    fun wantsScreenTouch(now: Long) = handleUntil - now < HANDLE_FADES_AFTER_MS - 1_000L

    companion object {
        const val HIDE_AFTER_MS = 3_000L
        const val HANDLE_FADES_AFTER_MS = 4_000L
    }
}

/**
 * The handle shows the Dock on a tap or on a swipe upward that starts on it. The screen's own edge is left to the
 * system's gestures: the handle sits above it.
 */
internal object DockHandle {
    fun reveals(dx: Float, dy: Float, slop: Float): Boolean {
        val tap = abs(dx) <= slop && abs(dy) <= slop
        val upward = -dy >= slop && -dy > abs(dx)
        return tap || upward
    }
}
