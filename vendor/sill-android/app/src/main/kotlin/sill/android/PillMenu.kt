package sill.android

import android.app.AlertDialog
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Rect
import android.graphics.Typeface
import android.graphics.drawable.RippleDrawable
import android.view.Gravity
import android.view.View
import android.view.View.MeasureSpec
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.view.WindowInsets
import android.view.WindowManager
import android.widget.Button
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.Switch
import android.widget.TextView
import sill.protocol.DesignTokens
import sill.protocol.DesignTokens.Layout
import sill.protocol.DesignTokens.MinTarget
import sill.protocol.DesignTokens.Neutral
import sill.protocol.DesignTokens.Space
import kotlin.math.max

/**
 * The pill's overflow menu. Height is the rows, not the pane: the scroller has no layout weight,
 * so a short list cannot stretch into the empty card that covered the picture.
 * Every row uses one leading inset. The destructive rows stay outside the scroller.
 */
internal class PillMenu(context: Context) : LinearLayout(context) {
    private fun dp(value: Int) = GalaxyChrome.dp(context, value)
    private val gutter = dp(Layout.GUTTER_DP)
    private val textRail = dp(Layout.TEXT_RAIL_DP)

    private val body = LinearLayout(context).apply {
        orientation = VERTICAL
        setPadding(0, dp(Space.SM_DP), 0, dp(Space.SM_DP))
    }
    private val scroll = ScrollView(context).apply {
        isFillViewport = false
        isVerticalScrollBarEnabled = false
        addView(body, LayoutParams(MATCH_PARENT, WRAP_CONTENT))
    }
    private val footer = LinearLayout(context).apply {
        orientation = VERTICAL
        setPadding(0, 0, 0, dp(Space.SM_DP))
    }

    init {
        orientation = VERTICAL
        background = GalaxyChrome.surface(context, Neutral.SURFACE, Space.XL_DP, outlined = true)
        clipToOutline = true
        // Weight 0 is required. A weighted scroller is remeasured up to the pane and leaves an empty box.
        addView(scroll, LayoutParams(MATCH_PARENT, WRAP_CONTENT, 0f))
        addView(footer, LayoutParams(MATCH_PARENT, WRAP_CONTENT, 0f))
    }

    fun section(title: String): Section {
        val section = Section(title)
        body.addView(section, LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply {
            if (body.childCount > 0) topMargin = dp(Space.SM_DP)
        })
        return section
    }

    fun footerRow(label: String, icon: ViewerGlyph, action: () -> Unit): Button {
        footer.addView(hairline(), LayoutParams(MATCH_PARENT, dp(Layout.HAIRLINE_DP)).apply {
            marginStart = textRail
            marginEnd = gutter
            if (footer.childCount == 0) topMargin = dp(Space.XS_DP)
        })
        val button = rowButton(label, icon, nav = false, destructive = true, action = action)
        footer.addView(button, LayoutParams(MATCH_PARENT, WRAP_CONTENT))
        return button
    }

    /** Puts the menu under the pill when it fits, otherwise above it. A short menu stays short. */
    fun place(dialog: AlertDialog, anchor: View, workspace: () -> Rect?) {
        val screen = resources.displayMetrics.widthPixels
        val maxWidth = dp(320).coerceAtMost(screen - dp(Space.LG_DP) * 2).coerceAtLeast(1)
        measure(
            MeasureSpec.makeMeasureSpec(maxWidth, MeasureSpec.AT_MOST),
            MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED),
        )
        val minWidth = dp(200).coerceAtMost(maxWidth)
        var width = measuredWidth.coerceIn(minWidth, maxWidth)
        var height = measuredHeight.coerceAtLeast(dp(MinTarget.ANDROID))
        if (!dialog.isShowing) dialog.show()
        val window = dialog.window ?: return
        window.setDimAmount(0f)
        window.setBackgroundDrawable(GalaxyChrome.surface(context, Neutral.SURFACE, Space.XL_DP, outlined = true))
        val params = window.attributes
        params.gravity = Gravity.TOP or Gravity.START
        params.width = width
        // Wrap the rows. An exact pane height is what stretched the old sheet into an empty box.
        params.height = WRAP_CONTENT
        params.x = 0
        params.y = 0
        val manager = anchor.context.getSystemService(WindowManager::class.java)
        val metrics = manager?.currentWindowMetrics
        if (metrics != null) {
            val insets = metrics.windowInsets.getInsets(
                WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout(),
            )
            val safe = Rect(metrics.bounds).apply {
                left += insets.left
                right -= insets.right
                top += insets.top
                bottom -= insets.bottom
            }
            val region = Rect(safe)
            val pane = workspace()
            if (pane != null && !region.intersect(pane)) region.set(safe)
            val loc = IntArray(2)
            anchor.getLocationOnScreen(loc)
            val gap = dp(Space.SM_DP)
            val below = region.bottom - (loc[1] + anchor.height) - gap
            val above = loc[1] - region.top - gap
            if (height > below && height > above) {
                val room = max(below, above).coerceAtLeast(dp(MinTarget.ANDROID))
                val footerHeight = footer.measuredHeight
                scroll.layoutParams.height = (room - footerHeight).coerceAtLeast(dp(MinTarget.ANDROID))
                measure(
                    MeasureSpec.makeMeasureSpec(width, MeasureSpec.EXACTLY),
                    MeasureSpec.makeMeasureSpec(room, MeasureSpec.AT_MOST),
                )
                height = measuredHeight.coerceIn(1, room)
                params.height = height
            }
            val placeBelow = below >= height || below >= above
            val top = if (placeBelow) loc[1] + anchor.height + gap else loc[1] - gap - height
            var left = if (anchor.layoutDirection == LAYOUT_DIRECTION_RTL) loc[0]
            else loc[0] + anchor.width - width
            val minLeft = region.left + gap
            val maxLeft = region.right - gap - width
            if (maxLeft >= minLeft) left = left.coerceIn(minLeft, maxLeft)
            params.x = left
            params.y = top.coerceAtLeast(region.top)
        }
        window.attributes = params
    }

    private fun hairline() = View(context).apply {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        setBackgroundColor(Neutral.DIVIDER)
    }

    private fun glyph(icon: ViewerGlyph, ink: Int) = ViewerIcon(icon, dp(Space.XL_DP), ink).apply {
        val width = dp(if (icon == ViewerGlyph.NEXT) Space.LG_DP else Layout.ICON_SLOT_DP)
        setBounds(0, 0, width, dp(Space.XL_DP))
        isAutoMirrored = icon == ViewerGlyph.NEXT
    }

    private fun rowButton(label: String, icon: ViewerGlyph, nav: Boolean, destructive: Boolean, action: () -> Unit) =
        Button(context, null, android.R.attr.borderlessButtonStyle).apply {
            text = label
            contentDescription = label
            GalaxyChrome.action(this, if (destructive) GalaxyChrome.Tone.TONAL else GalaxyChrome.Tone.TEXT)
            val ink = Neutral.TEXT
            typeface = Typeface.create(Typeface.DEFAULT, if (destructive) 600 else 400, false)
            textSize = 16f
            gravity = Gravity.START or Gravity.CENTER_VERTICAL
            minimumHeight = dp(MinTarget.ANDROID)
            setCompoundDrawablesRelative(glyph(icon, ink), null, if (nav) glyph(ViewerGlyph.NEXT, Neutral.SUPPORTING) else null, null)
            compoundDrawablePadding = dp(Layout.ICON_GAP_DP)
            setPaddingRelative(gutter, dp(Space.SM_DP), gutter, dp(Space.SM_DP))
            setOnClickListener { action() }
        }

    inner class Section(title: String) : LinearLayout(context) {
        init {
            orientation = VERTICAL
            addView(TextView(context).apply {
                text = title
                contentDescription = title
                textSize = 13f
                typeface = Typeface.create(Typeface.DEFAULT, 600, false)
                setTextColor(Neutral.SUPPORTING)
                isAccessibilityHeading = true
                setPaddingRelative(gutter, dp(Space.SM_DP), gutter, dp(Space.XS_DP))
            })
        }

        fun row(label: String, icon: ViewerGlyph, nav: Boolean = false, action: () -> Unit): Button {
            val button = rowButton(label, icon, nav, destructive = false, action = action)
            addBlock(button)
            return button
        }

        fun toggle(label: String, checked: Boolean, icon: ViewerGlyph, action: (Boolean) -> Unit): Switch {
            val switch = Switch(context).apply {
                importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
                setPadding(0, 0, 0, 0)
                SessionSheet.styleSwitch(this)
                isChecked = checked
                setOnCheckedChangeListener { _, on -> action(on) }
            }
            val title = TextView(context).apply {
                text = label
                contentDescription = label
                textSize = 16f
                setTextColor(Neutral.TEXT)
            }
            val iconView = ImageView(context).apply {
                setImageDrawable(glyph(icon, Neutral.TEXT))
                importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
                scaleType = ImageView.ScaleType.CENTER
            }
            val row = LinearLayout(context).apply {
                orientation = HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                minimumHeight = dp(MinTarget.ANDROID)
                setPaddingRelative(gutter, dp(Space.SM_DP), gutter, dp(Space.SM_DP))
                isClickable = true
                background = RippleDrawable(
                    ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY),
                    null,
                    GalaxyChrome.surface(context, Neutral.TEXT, Space.SM_DP),
                )
                addView(iconView, LayoutParams(dp(Layout.ICON_SLOT_DP), dp(Space.XL_DP)))
                addView(title, LayoutParams(0, WRAP_CONTENT, 1f).apply { marginStart = dp(Layout.ICON_GAP_DP) })
                addView(switch, LayoutParams(WRAP_CONTENT, WRAP_CONTENT).apply { marginStart = dp(Layout.ICON_GAP_DP) })
                setOnClickListener { switch.toggle() }
            }
            addBlock(row)
            return switch
        }

        /** Hides a section whose rows are all gone, and keeps the first visible row's divider off. */
        fun sync() {
            var shown = false
            for (index in 1 until childCount) {
                val block = getChildAt(index) as LinearLayout
                val content = block.getChildAt(1)
                val visible = content.visibility == VISIBLE
                block.visibility = if (visible) VISIBLE else GONE
                if (!visible) continue
                block.getChildAt(0).visibility = if (shown) VISIBLE else GONE
                shown = true
            }
            visibility = if (shown) VISIBLE else GONE
        }

        private fun addBlock(content: View) {
            val block = LinearLayout(context).apply {
                orientation = VERTICAL
                addView(hairline(), LayoutParams(MATCH_PARENT, dp(Layout.HAIRLINE_DP)).apply {
                    marginStart = textRail
                    marginEnd = gutter
                })
                addView(content, LayoutParams(MATCH_PARENT, WRAP_CONTENT))
            }
            addView(block, LayoutParams(MATCH_PARENT, WRAP_CONTENT))
        }
    }
}
