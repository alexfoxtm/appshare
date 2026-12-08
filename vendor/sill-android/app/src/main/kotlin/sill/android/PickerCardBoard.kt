package sill.android

import sill.protocol.PickerPreviews
import sill.protocol.WindowPicker

/**
 * Phone layout for the Galaxy window picker: a Windows / Apps switch, thumbnail cards,
 * Open now, All apps, an empty state, and a refresh while the window grid is on screen.
 *
 * Spoken names are prefixed so the existing app and window rows keep the descriptions
 * fold and focus tests look up.
 */
internal object PickerCardBoard {
    const val REFRESH_MS = 4_000L
    const val WINDOWS = "Windows"
    const val APPS = "Apps"
    const val OPEN_NOW = "Open now"
    const val ALL_APPS = "All apps"
    const val REFRESH = "Refresh"
    const val EMPTY_TITLE = "No windows to show"
    const val EMPTY_DETAIL = "Open an app window on the Mac, then try again."

    enum class Segment { WINDOWS, APPS }

    data class Item(
        val id: String,
        val title: String,
        val subtitle: String,
        val spoken: String,
        val hidden: Boolean,
        val placeholder: String,
    )

    data class Board(
        val segment: Segment,
        val windows: List<Item>,
        val openNow: List<Item>,
        val allApps: List<Item>,
        val emptyTitle: String?,
        val emptyDetail: String?,
    )

    data class Input(
        val phase: WindowPicker.Phase,
        val choices: List<WindowPicker.Choice>,
        val query: String,
        val installed: Boolean,
        val searching: Boolean,
        val failure: String?,
        val offer: String?,
        val note: String?,
        val supportsAllApps: Boolean = true,
    )

    /** Two cards across a phone. Wider panes gain a column at 600 dp and another at 840 dp. */
    fun columnCount(widthDp: Int): Int = when {
        widthDp >= 840 -> 4
        widthDp >= 600 -> 3
        else -> 2
    }

    /** True once the window grid has been on screen for about four seconds. */
    fun refreshDue(windowsVisible: Boolean, nowMs: Long, armedAtMs: Long): Boolean =
        windowsVisible && armedAtMs > 0L && nowMs - armedAtMs >= REFRESH_MS

    fun arrange(segment: Segment, input: Input): Board {
        val query = input.query.trim()
        val windows = ArrayList<Item>()
        val openNow = ArrayList<Item>()
        val allApps = ArrayList<Item>()
        for (group in WindowPicker.groups(input.choices)) {
            val shown = group.windows.filter { choice ->
                query.isEmpty() || group.name.contains(query, ignoreCase = true) ||
                    choice.rowTitle().contains(query, ignoreCase = true)
            }
            if (shown.isEmpty()) continue
            val windowChoices = shown.filter(::windowLike)
            if (windowChoices.isNotEmpty()) {
                val pick = PickerPreviews.representative(group.copy(windows = windowChoices))
                openNow += appItem(pick.id, group.name, windowChoices, openNow = true)
                windowChoices.forEach { choice -> windows += windowItem(group.name, choice) }
            }
            shown.filter { it.kind == WindowPicker.INSTALLED_KIND }.forEach { choice ->
                allApps += Item(
                    id = choice.id,
                    title = choice.rowTitle(),
                    subtitle = choice.controlDetail(group.name) ?: WindowPicker.INSTALLED_DETAIL,
                    spoken = "All apps ${choice.rowTitle()}",
                    hidden = false,
                    placeholder = mark(group.name),
                )
            }
        }
        val (title, detail) = emptyCopy(segment, input, query, windows.isEmpty() && openNow.isEmpty())
        return Board(segment, windows, openNow, allApps, title, detail)
    }

    private fun emptyCopy(
        segment: Segment,
        input: Input,
        query: String,
        nothing: Boolean,
    ): Pair<String?, String?> {
        if (segment != Segment.WINDOWS || !nothing) return null to null
        if (input.searching) return WindowPicker.SEARCHING to null
        if (input.phase == WindowPicker.Phase.PENDING) return (input.note ?: WindowPicker.PENDING_TEXT) to null
        if (input.phase == WindowPicker.Phase.DENIED) return (input.note ?: WindowPicker.DENIED_TEXT) to null
        if (!input.failure.isNullOrEmpty()) return input.failure to null
        if (input.phase != WindowPicker.Phase.READY) return (input.note ?: WindowPicker.BUSY_TEXT) to null
        if (query.isNotEmpty()) return "No windows match “$query”" to null
        val detail = input.note?.takeIf { it.isNotBlank() } ?: EMPTY_DETAIL
        return EMPTY_TITLE to detail
    }

    private fun windowLike(choice: WindowPicker.Choice): Boolean =
        choice.kind == null || choice.kind == WindowPicker.WINDOW_KIND

    private fun windowItem(app: String, choice: WindowPicker.Choice): Item {
        val hidden = choice.detailMatchesWire && (choice.detail == "Minimized" || choice.detail == "Off-screen")
        val title = choice.rowTitle()
        return Item(
            id = choice.id,
            title = title,
            subtitle = if (hidden) "Hidden · $app" else app,
            spoken = "Window card $title, $app",
            hidden = hidden,
            placeholder = if (hidden) "Hidden" else mark(app),
        )
    }

    private fun appItem(id: String, name: String, windows: List<WindowPicker.Choice>, openNow: Boolean): Item {
        val count = windows.size
        val subtitle = if (count == 1) windows[0].rowTitle() else "$count windows"
        val title = if (openNow) name else name
        return Item(
            id = id,
            title = title,
            subtitle = subtitle,
            spoken = "Open now $name",
            hidden = windows.all { it.detailMatchesWire && (it.detail == "Minimized" || it.detail == "Off-screen") },
            placeholder = mark(name),
        )
    }

    private fun mark(name: String): String =
        name.trim().firstOrNull()?.uppercaseChar()?.toString() ?: "App"
}
