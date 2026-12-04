package sill.android

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Typeface
import android.graphics.drawable.RippleDrawable
import android.view.Gravity
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.Button
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.RadioButton
import android.widget.RadioGroup
import android.widget.ScrollView
import android.widget.TextView
import sill.protocol.DesignTokens
import sill.protocol.Source
import sill.protocol.WindowList
import kotlin.math.roundToInt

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

internal fun viewerModeTileWidth(railWidth: Int, minimum: Int, gap: Int): Int {
    val count = ViewerMode.entries.size
    return maxOf(minimum, (railWidth - (count - 1) * gap) / count)
}

/** The connected landing and the switch sheet share the same choices and layout preference. */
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
    fun modeCard(mode: ViewerMode, tiles: Boolean): LinearLayout {
        val current = mode == choices.active
        val available = mode in choices.offered
        val name = context.getText(mode.title)
        val detail = context.getText(when {
            current -> R.string.viewer_current_view
            !available -> R.string.viewer_mode_unavailable
            else -> mode.summary
        })
        return LinearLayout(context).apply {
            orientation = if (tiles) LinearLayout.VERTICAL else LinearLayout.HORIZONTAL
            gravity = if (tiles) Gravity.START else Gravity.CENTER_VERTICAL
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
            if (tiles) {
                addView(copy, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(DesignTokens.Space.SM_DP) })
            } else {
                addView(copy, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
                    marginStart = inset
                    marginEnd = inset
                })
                if (available && !current) addView(icon(ViewerGlyph.NEXT, 16), LinearLayout.LayoutParams(dp(20), dp(24)))
            }
            if (isEnabled) setOnClickListener { if (isAttachedToWindow && isEnabled) onChoose(mode) }
        }
    }

    val store = Store(context)
    val modeHost = FrameLayout(context)
    val gap = dp(DesignTokens.Space.SM_DP)
    fun renderModes(tiles: Boolean) {
        modeHost.removeAllViews()
        val entries = ViewerMode.entries
        val cards = LinearLayout(context).apply {
            orientation = if (tiles) LinearLayout.HORIZONTAL else LinearLayout.VERTICAL
            isBaselineAligned = false
            entries.forEachIndexed { index, mode ->
                val params = if (tiles) {
                    LinearLayout.LayoutParams(WRAP_CONTENT, MATCH_PARENT).apply {
                        if (index != entries.lastIndex) marginEnd = gap
                    }
                } else LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply {
                    if (index != 0) topMargin = gap
                }
                addView(modeCard(mode, tiles), params)
            }
        }
        if (!tiles) {
            modeHost.addView(cards, FrameLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
            return
        }
        val minimum = (dp(132) * context.resources.configuration.fontScale.coerceAtLeast(1f)).roundToInt()
        val rail = object : HorizontalScrollView(context) {
            override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
                val width = viewerModeTileWidth(MeasureSpec.getSize(widthMeasureSpec), minimum, gap)
                for (index in 0 until cards.childCount) cards.getChildAt(index).layoutParams.width = width
                super.onMeasure(widthMeasureSpec, heightMeasureSpec)
            }
        }.apply {
            isFocusable = false
            addView(cards, FrameLayout.LayoutParams(WRAP_CONTENT, WRAP_CONTENT))
        }
        modeHost.addView(rail, FrameLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
    }

    fun layoutOption(title: Int) = RadioButton(context).apply {
        id = View.generateViewId()
        setText(title)
        buttonDrawable = null
    }
    val tiles = layoutOption(R.string.viewer_layout_tiles)
    val list = layoutOption(R.string.viewer_layout_list)
    fun highlightLayout(useTiles: Boolean) {
        GalaxyChrome.action(tiles, if (useTiles) GalaxyChrome.Tone.TONAL else GalaxyChrome.Tone.TEXT)
        GalaxyChrome.action(list, if (useTiles) GalaxyChrome.Tone.TEXT else GalaxyChrome.Tone.TONAL)
    }
    val layoutControl = RadioGroup(context).apply {
        orientation = LinearLayout.HORIZONTAL
        background = GalaxyChrome.surface(context, outlined = true)
        val inset = dp(DesignTokens.Space.XS_DP)
        setPaddingRelative(inset, inset, inset, inset)
        addView(tiles)
        addView(list)
        check(if (store.viewerModeTiles) tiles.id else list.id)
        setOnCheckedChangeListener { _, id ->
            val useTiles = id == tiles.id
            store.viewerModeTiles = useTiles
            highlightLayout(useTiles)
            renderModes(useTiles)
        }
    }
    highlightLayout(store.viewerModeTiles)
    renderModes(store.viewerModeTiles)
    column.addView(layoutControl, LinearLayout.LayoutParams(WRAP_CONTENT, WRAP_CONTENT).apply {
        topMargin = dp(DesignTokens.Space.MD_DP)
    })
    column.addView(modeHost, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply {
        topMargin = dp(DesignTokens.Space.MD_DP)
    })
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
