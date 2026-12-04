package sill.android

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Typeface
import android.graphics.drawable.RippleDrawable
import android.view.Gravity
import android.view.View
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.Button
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import sill.protocol.DesignTokens
import sill.protocol.Source
import sill.protocol.WindowList

internal enum class ViewerMode(val id: String, val title: Int, val summary: Int, val icon: ViewerGlyph) {
    WINDOWS("windows", R.string.viewer_mode_windows, R.string.viewer_mode_windows_summary, ViewerGlyph.WINDOW),
    MIRROR("mirror", R.string.viewer_mode_mirror, R.string.viewer_mode_mirror_summary, ViewerGlyph.MIRROR),
    TERMINAL("terminal", R.string.viewer_mode_terminal, R.string.viewer_mode_terminal_summary, ViewerGlyph.TERMINAL);

    companion object {
        fun fromId(id: String?) = entries.firstOrNull { it.id == id }
    }
}

internal data class ViewerModeChoices(
    val active: ViewerMode?,
    val offered: Set<ViewerMode>,
    val pending: ViewerMode? = null,
    val note: String? = null,
)

/** The only local fallback is an already scoped App Windows host. */
internal fun offeredViewerModes(list: WindowList?, paired: Boolean, negotiated: Boolean): Set<ViewerMode> {
    if (!paired || list == null || list.scopedWindow != true || list.locked == true || list.offConsole == true) return emptySet()
    list.viewerModes?.let { state -> return state.offered.mapNotNull { ViewerMode.fromId(it) }.toSet() }
    if (negotiated || (list.windowPicker == null && list.active !is Source.Window)) {
        return emptySet()
    }
    return setOf(ViewerMode.WINDOWS)
}

internal fun permitsAppWindowInput(
    active: ViewerMode?, list: WindowList, pending: Boolean, negotiated: Boolean,
): Boolean {
    if (active != ViewerMode.WINDOWS || pending || list.scopedWindow != true ||
        list.locked == true || list.offConsole == true || list.active !is Source.Window) return false
    val mode = list.viewerModes ?: return !negotiated
    return mode.active == ViewerMode.WINDOWS.id
}

/** The connected landing and the switch sheet use the same native mode rows. */
internal fun viewerModePicker(
    context: Context,
    choices: ViewerModeChoices,
    landing: Boolean,
    host: String? = null,
    onDisconnect: (() -> Unit)? = null,
    onChoose: (ViewerMode) -> Unit,
): ScrollView {
    fun dp(value: Int) = GalaxyChrome.dp(context, value)
    fun label(value: CharSequence, size: Float, color: Int, bold: Boolean = false) = TextView(context).apply {
        text = value
        textSize = size
        setTextColor(color)
        if (bold) setTypeface(typeface, Typeface.BOLD)
    }
    fun icon(glyph: ViewerGlyph, size: Int) = ImageView(context).apply {
        setImageDrawable(ViewerIcon(glyph, dp(size)))
        scaleType = ImageView.ScaleType.CENTER
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }
    val title = context.getText(if (landing) R.string.viewer_choose_view else R.string.viewer_change_view)
    val column = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        val gutter = dp(DesignTokens.Layout.GUTTER_DP)
        setPaddingRelative(gutter, dp(DesignTokens.Space.XL_DP), gutter, dp(DesignTokens.Space.XL_DP))
        addView(label(title, if (landing) 28f else 22f, DesignTokens.Neutral.TEXT, bold = true).apply {
            isAccessibilityHeading = true
        })
        host?.let { addView(label(it, 14f, DesignTokens.Neutral.SUPPORTING)) }
    }
    for (mode in ViewerMode.entries) {
        val current = mode == choices.active
        val available = mode in choices.offered
        val name = context.getText(mode.title)
        val detail = context.getText(when {
            current -> R.string.viewer_current_view
            !available -> R.string.viewer_mode_unavailable
            else -> mode.summary
        })
        val row = LinearLayout(context).apply {
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
            isEnabled = available && choices.pending == null
            isSelected = current
            isFocusable = true
            isClickable = isEnabled
            contentDescription = "$name, $detail"
            background = GalaxyChrome.surface(context, outlined = current)
            foreground = RippleDrawable(ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY), null,
                GalaxyChrome.surface(context))
            accessibilityDelegate = object : View.AccessibilityDelegate() {
                override fun onInitializeAccessibilityNodeInfo(host: View, info: AccessibilityNodeInfo) {
                    super.onInitializeAccessibilityNodeInfo(host, info)
                    info.className = Button::class.java.name
                }
            }
            val inset = dp(DesignTokens.Space.MD_DP)
            setPaddingRelative(inset, inset, inset, inset)
            addView(icon(mode.icon, 24).apply {
                background = GalaxyChrome.surface(context, DesignTokens.Neutral.CONTROL,
                    radiusDp = DesignTokens.Layout.CONTROL_RADIUS_DP)
            }, LinearLayout.LayoutParams(dp(44), dp(44)))
            val copy = LinearLayout(context).apply {
                orientation = LinearLayout.VERTICAL
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
                addView(label(name, 16f, DesignTokens.Neutral.TEXT, bold = true))
                addView(label(detail, 13f, DesignTokens.Neutral.SUPPORTING))
            }
            addView(copy, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
                marginStart = inset
                marginEnd = inset
            })
            if (available && !current) addView(icon(ViewerGlyph.NEXT, 16), LinearLayout.LayoutParams(dp(20), dp(24)))
            if (isEnabled) setOnClickListener { onChoose(mode) }
        }
        column.addView(row, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(if (mode == ViewerMode.entries.first()) DesignTokens.Space.LG_DP else DesignTokens.Space.SM_DP)
        })
    }
    val message = choices.pending?.let { context.getString(R.string.viewer_mode_opening, context.getText(it.title)) }
        ?: choices.note
    if (message != null) {
        column.addView(label(message, 14f, DesignTokens.Neutral.SUPPORTING).apply {
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        }, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(DesignTokens.Space.MD_DP) })
    }
    if (onDisconnect != null) {
        column.addView(Button(context).apply {
            setText(R.string.viewer_mode_disconnect)
            minHeight = dp(DesignTokens.MinTarget.ANDROID)
            GalaxyChrome.action(this, GalaxyChrome.Tone.TEXT)
            setOnClickListener { onDisconnect() }
        }, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(DesignTokens.Space.MD_DP) })
    }
    return ScrollView(context).apply {
        isFocusable = false
        accessibilityPaneTitle = title
        setBackgroundColor(DesignTokens.Neutral.CANVAS)
        addView(column, FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.WRAP_CONTENT))
    }
}
