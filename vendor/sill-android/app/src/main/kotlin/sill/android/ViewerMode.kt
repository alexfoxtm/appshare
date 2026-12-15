package sill.android

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Typeface
import android.graphics.drawable.RippleDrawable
import android.view.Gravity
import android.view.Menu
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.Button
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.PopupMenu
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
    val palette = context.viewerPalette()
    fun dp(value: Int) = GalaxyChrome.dp(context, value)
    fun label(value: CharSequence, size: Float, color: Int, bold: Boolean = false) = TextView(context).apply {
        text = value
        textSize = size
        setTextColor(color)
        if (bold) setTypeface(typeface, Typeface.BOLD)
    }
    fun icon(glyph: ViewerGlyph, size: Int) = ImageView(context).apply {
        setImageDrawable(ViewerIcon(glyph, dp(size), palette.textPrimary))
        scaleType = ImageView.ScaleType.CENTER
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }
    val title = context.getText(if (landing) R.string.viewer_choose_view else R.string.viewer_change_view)
    val touchSize = dp(DesignTokens.MinTarget.ANDROID)
    val layoutButton = ImageButton(context).apply {
        contentDescription = context.getText(R.string.viewer_view_layout)
        tooltipText = contentDescription
        setImageDrawable(ViewerIcon(ViewerGlyph.MORE, dp(DesignTokens.Space.XL_DP), palette.textPrimary))
        scaleType = ImageView.ScaleType.CENTER
        setPadding(0, 0, 0, 0)
        background = RippleDrawable(ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY), null,
            GalaxyChrome.surface(context, radiusDp = DesignTokens.MinTarget.ANDROID / 2))
    }
    val column = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        val gutter = dp(DesignTokens.Layout.GUTTER_DP)
        setPaddingRelative(gutter, dp(DesignTokens.Space.XL_DP), gutter, dp(DesignTokens.Space.XL_DP))
        addView(LinearLayout(context).apply {
            gravity = Gravity.CENTER_VERTICAL
            isBaselineAligned = false
            addView(label(title, if (landing) 28f else 22f, palette.textPrimary, bold = true).apply {
                isAccessibilityHeading = true
            }, LinearLayout.LayoutParams(0, WRAP_CONTENT, 1f))
            addView(layoutButton, LinearLayout.LayoutParams(touchSize, touchSize).apply {
                marginStart = dp(DesignTokens.Space.SM_DP)
            })
        }, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
        host?.let { addView(label(it, 14f, palette.textSecondary)) }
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
                background = GalaxyChrome.surface(context, palette.bgControl,
                    radiusDp = DesignTokens.Layout.CONTROL_RADIUS_DP)
            }, LinearLayout.LayoutParams(dp(44), dp(44)))
            val copy = LinearLayout(context).apply {
                orientation = LinearLayout.VERTICAL
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
                addView(label(name, 16f, palette.textPrimary, bold = true))
                addView(label(detail, 13f, palette.textSecondary))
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

    val layoutMenu = PopupMenu(context, layoutButton, Gravity.END).apply {
        menu.add(Menu.NONE, R.string.viewer_layout_tiles, Menu.NONE, R.string.viewer_layout_tiles)
        menu.add(Menu.NONE, R.string.viewer_layout_list, Menu.NONE, R.string.viewer_layout_list)
        menu.setGroupCheckable(Menu.NONE, true, true)
        setOnMenuItemClickListener { item ->
            if (!layoutButton.isAttachedToWindow) return@setOnMenuItemClickListener false
            val useTiles = item.itemId == R.string.viewer_layout_tiles
            if (useTiles != store.viewerModeTiles) {
                store.viewerModeTiles = useTiles
                renderModes(useTiles)
            }
            true
        }
    }
    layoutButton.setOnClickListener {
        val selected = if (store.viewerModeTiles) R.string.viewer_layout_tiles else R.string.viewer_layout_list
        layoutMenu.menu.findItem(selected).isChecked = true
        layoutMenu.show()
    }
    layoutButton.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
        override fun onViewAttachedToWindow(view: View) = Unit
        override fun onViewDetachedFromWindow(view: View) = layoutMenu.dismiss()
    })
    renderModes(store.viewerModeTiles)
    column.addView(modeHost, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply {
        topMargin = dp(DesignTokens.Space.MD_DP)
    })
    val message = choices.pending?.let { context.getString(R.string.viewer_mode_opening, context.getText(it.title)) }
        ?: choices.note
    if (message != null) {
        column.addView(label(message, 14f, palette.textSecondary).apply {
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
        setBackgroundColor(palette.bgCanvas)
        addView(column, FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.WRAP_CONTENT))
    }
}
