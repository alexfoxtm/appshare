package sill.android

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.drawable.RippleDrawable
import android.text.TextUtils
import android.view.View
import android.widget.Button
import android.widget.HorizontalScrollView
import android.widget.ImageButton
import android.widget.LinearLayout
import android.widget.TextView
import sill.protocol.DesignTokens
import sill.protocol.WindowPicker

/**
 * Local window filters for the Galaxy picker.
 *
 * The dialog already narrows the page on the phone as the draft changes. An explicit Search still
 * asks the Mac for matches beyond that page. This type does not send that search. The dialog can
 * place [rail], [clearButton], and [noMatch] in place of its own chip row, clear control, and empty line.
 */
internal object WindowSearchChips {
    data class Chip(
        /** Null is the All chip. Any other value is [WindowPicker.AppGroup.key]. */
        val key: String?,
        val name: String,
        val count: Int,
    ) {
        val label: String get() = "$name $count"
        val focusId: String get() = "filter:${key.orEmpty()}"
        val contentDescription: String
            get() {
                val who = if (key == null) "All apps" else "Filter by $name"
                val noun = if (count == 1) "window" else "windows"
                return "$who, $count $noun"
            }
    }

    /** The clear control is shown while the field holds any draft, including spaces. */
    fun showsClear(draft: String): Boolean = draft.isNotEmpty()

    /**
     * Empty search state. A blank query is "No windows match". A draft is quoted, for example
     * `No windows match "Safari"`.
     */
    fun noMatchText(query: String): String {
        val trimmed = query.trim()
        return if (trimmed.isEmpty()) "No windows match" else "No windows match \"$trimmed\""
    }

    /**
     * Windows from [group] that the draft still shows.
     *
     * A blank draft, a gallery, or a draft equal to the Mac's echoed query keeps the page the phone
     * already has. The echoed query is compared after trim, and the comparison is case-sensitive, so
     * a Mac result is not filtered a second time. Any other draft keeps the whole group when the app
     * name contains it, and otherwise keeps windows whose own title contains it.
     */
    fun matchedWindows(
        group: WindowPicker.AppGroup,
        draft: String,
        echoedQuery: String = "",
        galleryOnly: Boolean = false,
    ): List<WindowPicker.Choice> {
        val local = draft.trim()
        if (galleryOnly || local.isEmpty() || local == echoedQuery.trim() ||
            group.name.contains(local, ignoreCase = true)) {
            return group.windows
        }
        return group.windows.filter { it.rowTitle().contains(local, ignoreCase = true) }
    }

    /**
     * All, then one chip per app that still has at least one window. Counts are window rows only.
     * An app-only row does not add a chip. Gallery mode has no chips.
     */
    fun chips(
        groups: List<WindowPicker.AppGroup>,
        draft: String,
        echoedQuery: String = "",
        galleryOnly: Boolean = false,
    ): List<Chip> {
        if (galleryOnly) return emptyList()
        val apps = groups.mapNotNull { group ->
            if (group.windows.none { it.kind == WindowPicker.WINDOW_KIND }) return@mapNotNull null
            val count = matchedWindows(group, draft, echoedQuery).count { it.kind == WindowPicker.WINDOW_KIND }
            if (count == 0) null else Chip(group.key, group.name, count)
        }
        if (apps.isEmpty()) return emptyList()
        return listOf(Chip(null, "All", apps.sumOf { it.count })) + apps
    }

    /** Window rows still on screen after the draft and the selected app chip. */
    fun windowCount(
        groups: List<WindowPicker.AppGroup>,
        draft: String,
        echoedQuery: String = "",
        galleryOnly: Boolean = false,
        selectedKey: String? = null,
    ): Int = groups.asSequence()
        .filter { selectedKey == null || it.key == selectedKey }
        .flatMap { matchedWindows(it, draft, echoedQuery, galleryOnly).asSequence() }
        .count { it.kind == WindowPicker.WINDOW_KIND }

    /** True when a draft or a selected app chip leaves no window rows. */
    fun showsNoMatch(
        groups: List<WindowPicker.AppGroup>,
        draft: String,
        echoedQuery: String = "",
        galleryOnly: Boolean = false,
        selectedKey: String? = null,
    ): Boolean {
        if (galleryOnly) return false
        val filtering = draft.trim().isNotEmpty() || selectedKey != null
        return filtering && windowCount(groups, draft, echoedQuery, galleryOnly, selectedKey) == 0
    }

    fun rail(
        context: Context,
        chips: List<Chip>,
        selectedKey: String?,
        enabled: Boolean = true,
        scrollOffset: Int = 0,
        onSelect: (String?) -> Unit,
    ): HorizontalScrollView? {
        if (chips.isEmpty()) return null
        val row = LinearLayout(context).apply { orientation = LinearLayout.HORIZONTAL }
        for (chip in chips) {
            val button = Button(context).apply {
                tag = chip.focusId
                text = chip.label
                contentDescription = chip.contentDescription
                isSelected = chip.key == selectedKey
                isEnabled = enabled
                GalaxyChrome.action(this, if (isSelected) GalaxyChrome.Tone.TONAL else GalaxyChrome.Tone.TEXT)
                maxWidth = GalaxyChrome.dp(context, 240)
                maxLines = 2
                ellipsize = TextUtils.TruncateAt.END
                setOnClickListener {
                    if (!isEnabled || chip.key == selectedKey) return@setOnClickListener
                    onSelect(chip.key)
                }
            }
            row.addView(button, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply { marginEnd = GalaxyChrome.dp(context, DesignTokens.Space.SM_DP) })
        }
        return HorizontalScrollView(context).apply {
            isHorizontalScrollBarEnabled = false
            addView(row)
            if (scrollOffset != 0) post { scrollTo(scrollOffset, 0) }
        }
    }

    fun clearButton(context: Context, draft: String, onClear: () -> Unit): ImageButton =
        iconButton(context, android.R.drawable.ic_menu_close_clear_cancel, "Clear search", onClear).apply {
            visibility = if (showsClear(draft)) View.VISIBLE else View.GONE
        }

    fun noMatch(context: Context, query: String): TextView {
        val message = noMatchText(query)
        return TextView(context).apply {
            text = message
            contentDescription = message
            setTextColor(DesignTokens.Neutral.SUPPORTING)
            textSize = 16f
            val pad = GalaxyChrome.dp(context, DesignTokens.Space.XS_DP)
            setPadding(0, pad, 0, pad)
        }
    }

    private fun iconButton(context: Context, image: Int, label: String, action: () -> Unit): ImageButton =
        ImageButton(context).apply {
            setImageResource(image)
            imageTintList = ColorStateList.valueOf(DesignTokens.Neutral.TEXT)
            contentDescription = label
            tooltipText = label
            background = RippleDrawable(
                ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY),
                null,
                GalaxyChrome.surface(context, radiusDp = DesignTokens.Space.XL_DP),
            )
            val padding = GalaxyChrome.dp(context, DesignTokens.Space.MD_DP)
            setPadding(padding, padding, padding, padding)
            setOnClickListener { action() }
        }
}
