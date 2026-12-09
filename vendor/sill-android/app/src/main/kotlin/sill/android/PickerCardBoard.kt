package sill.android

import sill.protocol.DesignTokens
import sill.protocol.PickerPreviews
import sill.protocol.WindowPicker

/**
 * Phone layout for the Galaxy window picker: a Windows / Apps switch, thumbnail cards,
 * compact app rows, Open now, All apps, an empty state, and a refresh while the window
 * grid is on screen.
 *
 * Spoken names are prefixed so the existing app and window rows keep the descriptions
 * fold and focus tests look up.
 * UI design reference: Porthole by iamngoni (github.com/alexfoxtm/porthole).
 */
internal object PickerCardBoard {
    const val REFRESH_MS = 4_000L
    /** Picker JPEGs are shown up to this long side. A larger shot is not decoded. */
    const val THUMBNAIL_LONG_SIDE = 720
    const val WINDOWS = "Windows"
    const val APPS = "Apps"
    const val RUNNING = "Running"
    const val ALL_APPS_CHOICE = "All Apps"
    const val OPEN_NOW = "Open now"
    const val ALL_APPS = "All apps"
    const val REFRESH = "Refresh"
    const val CANCEL = "Cancel"
    const val EMPTY_TITLE = "No windows to show"
    const val EMPTY_DETAIL = "Allow Screen Recording for AppShare on the Mac, then tap Refresh."
    const val EMPTY_OPEN_NOW = "Nothing is open right now."
    const val EMPTY_APPS = "No apps to show"

    /**
     * iPhone picker measurements from PickerCardGrid / PickerCardModel.
     * Lengths are dp. Alphas are fractions of white, except the named fills.
     */
    object Chrome {
        const val GRID_GAP_DP = 12
        const val COMPACT_ROW_DP = 44
        const val PAGE_INSET_DP = 16
        const val CARD_RADIUS_DP = 16
        const val CARD_STROKE_DP = 1
        const val CARD_PADDING_DP = 8
        const val THUMB_RADIUS_DP = 10
        const val THUMB_WIDTH = 160
        const val THUMB_HEIGHT = 104
        const val TITLE_SP = 15
        const val DETAIL_SP = 12
        const val SEGMENT_MIN_HEIGHT_DP = 36
        const val SEGMENT_INSET_DP = 4
        const val HEADER_GAP_DP = 12
        const val ACTION_MIN_DP = 44
        const val TRACK_RGB = 0x0A0A0C
        const val TRACK_ALPHA = 0.45f
        const val SELECTED_RGB = 0x78A8FF
        const val SELECTED_ALPHA = 0.28f
        const val CARD_FILL_ALPHA = 0.08f
        const val STROKE_ALPHA = 0.16f
        const val TITLE_ALPHA = 0.95f
        const val DETAIL_ALPHA = 0.36f
    }

    enum class Segment { WINDOWS, APPS }

    data class Item(
        val id: String,
        val title: String,
        val subtitle: String,
        val spoken: String,
        val hidden: Boolean,
        val placeholder: String,
        val windowCount: Int = 0,
        val marker: String? = null,
        val acceptsThumbnail: Boolean = false,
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

    /**
     * Window cards. Breaks match the iPhone grid: 6/5/4/3/2/1 at 1200/980/740/520/340.
     * A 520 to 600 dp pane is three columns.
     */
    fun columnCount(widthDp: Int): Int = when {
        widthDp >= 1200 -> 6
        widthDp >= 980 -> 5
        widthDp >= 740 -> 4
        widthDp >= 520 -> 3
        widthDp >= 340 -> 2
        else -> 1
    }

    /** Cancel sits beside Refresh only when the picker is a sheet, not the inline stream grid. */
    fun showsCancel(inline: Boolean): Boolean = !inline

    /** The inline grid shares the activity window. A dialog window does not. Unattached stays a sheet. */
    fun hostedInline(viewToken: Any?, activityToken: Any?): Boolean =
        viewToken != null && viewToken === activityToken

    /** Compact rows. A phone is one list. A wide pane wraps the rows. */
    fun rowColumns(widthDp: Int): Int = when {
        widthDp >= 980 -> 3
        widthDp >= 740 -> 2
        else -> 1
    }

    /**
     * Apps rows are measured inside the chooser gutters. Add both 16 dp gutters
     * back so the 740 break sees the pane width. 752 is two columns. 360 stays one.
     */
    fun compactRowColumns(contentWidthDp: Int): Int =
        rowColumns(contentWidthDp + DesignTokens.Layout.GUTTER_DP * 2)

    /**
     * Windows with a thumbnail are cards. Apps, and a window with no thumbnail, are compact rows.
     * The returned words are what the layout test asserts.
     */
    fun placement(segment: Segment, hasThumbnail: Boolean): String = when {
        segment == Segment.WINDOWS && hasThumbnail -> "window-card"
        else -> "compact-row"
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
                openNow += appItem(pick, group.name, windowChoices)
                windowChoices.forEach { choice -> windows += windowItem(group.name, choice) }
            } else {
                shown.firstOrNull { it.kind == WindowPicker.APP_KIND }?.let { pick ->
                    openNow += appItem(pick, group.name, windowChoices)
                }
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
        val (title, detail) = emptyCopy(segment, input, query, windows.isEmpty())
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
        val marker = when {
            !hidden -> null
            choice.detail == "Minimized" -> "Minimized"
            else -> "Hidden"
        }
        val title = choice.rowTitle()
        return Item(
            id = choice.id,
            title = title,
            subtitle = if (marker != null) "$marker · $app" else app,
            spoken = "Window card $title, $app",
            hidden = hidden,
            placeholder = marker ?: mark(app),
            windowCount = 1,
            marker = marker,
            acceptsThumbnail = true,
        )
    }

    private fun appItem(pick: WindowPicker.Choice, name: String, windows: List<WindowPicker.Choice>): Item {
        val count = windows.size
        val subtitle = when (count) {
            0 -> pick.controlDetail(name).orEmpty()
            1 -> "1 window"
            else -> "$count windows"
        }
        return Item(
            id = pick.id,
            title = name,
            subtitle = subtitle,
            spoken = "Open now $name",
            hidden = if (count == 0) pick.detail == "Hidden" || subtitle.isNotEmpty() else {
                windows.all { it.detailMatchesWire && (it.detail == "Minimized" || it.detail == "Off-screen") }
            },
            placeholder = mark(name),
            windowCount = count,
            acceptsThumbnail = false,
        )
    }

    private fun mark(name: String): String =
        name.trim().firstOrNull()?.uppercaseChar()?.toString() ?: "App"
}
