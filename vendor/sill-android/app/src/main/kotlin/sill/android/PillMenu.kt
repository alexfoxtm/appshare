package sill.android

import android.app.AlertDialog
import android.content.res.ColorStateList
import android.graphics.Canvas
import android.graphics.ColorFilter
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.Rect
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.View.MeasureSpec
import android.view.ViewGroup
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.view.WindowInsets
import android.view.WindowManager
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import sill.protocol.DesignTokens
import sill.protocol.DesignTokens.Layout
import sill.protocol.DesignTokens.MinTarget
import sill.protocol.DesignTokens.Neutral
import sill.protocol.DesignTokens.Space
import kotlin.math.max

/**
 * One overflow row. `checked == null` is an ordinary row. A submenu is the nested page.
 * Actions stay on the buttons; this is the model the menu renders.
 */
internal data class PillMenuRow(
    val title: String,
    val symbol: ViewerGlyph,
    val destructive: Boolean = false,
    val checked: Boolean? = null,
    val submenu: List<PillMenuRow> = emptyList(),
)

/**
 * The pill's overflow menu. Groups are inline, like an iPhone `UIMenu`: system row height,
 * a symbol column, a divider only between groups, a check on a marked row, destructive red,
 * and a submenu page. Width is the widest row. Destructive rows scroll with the rest.
 */
internal class PillMenu(context: android.content.Context) : LinearLayout(context) {
    internal companion object {
        /** iOS dark-mode system red. Destructive titles and symbols use it. */
        val DESTRUCTIVE: Int = 0xFFFF453A.toInt()
        /** Opaque stand-in for the system menu chrome. No card stroke. */
        val FILL: Int = 0xFF2C2C2E.toInt()
        const val ROW_TEXT_SP = 17f
        /** Body-size SF symbol, inside the shared icon slot. */
        const val SYMBOL_DP = 17
    }

    private fun dp(value: Int) = GalaxyChrome.dp(context, value)
    private val gutter = dp(Layout.GUTTER_DP)
    private val groups = mutableListOf<MutableList<PillMenuRow>>()
    private val dividers = mutableSetOf<View>()

    private val body = LinearLayout(context).apply {
        orientation = VERTICAL
        setPadding(0, dp(Space.XS_DP), 0, dp(Space.XS_DP))
    }
    private val scroll = ScrollView(context).apply {
        isFillViewport = false
        isVerticalScrollBarEnabled = false
        addView(body, LayoutParams(MATCH_PARENT, WRAP_CONTENT))
    }
    private val submenuHost = LinearLayout(context).apply {
        orientation = VERTICAL
        visibility = GONE
        setPadding(0, dp(Space.XS_DP), 0, dp(Space.XS_DP))
    }
    private var submenuShown = false
    private val savedVisibility = mutableListOf<Int>()

    init {
        orientation = VERTICAL
        background = chrome()
        clipToOutline = true
        elevation = dp(Space.SM_DP).toFloat()
        addView(scroll, LayoutParams(MATCH_PARENT, WRAP_CONTENT, 0f))
    }

    /** Groups in menu order, empty groups dropped. */
    fun rowModel(): List<List<PillMenuRow>> = groups.map { it.toList() }.filter { it.isNotEmpty() }

    fun section(title: String): Section {
        val items = mutableListOf<PillMenuRow>()
        groups.add(items)
        if (body.childCount > 0) body.addView(divider())
        val section = Section(items)
        body.addView(section, LayoutParams(MATCH_PARENT, WRAP_CONTENT))
        return section
    }

    private var destructiveSection: Section? = null

    fun footerRow(label: String, icon: ViewerGlyph, action: () -> Unit): Button {
        val section = destructiveSection ?: run {
            val items = mutableListOf<PillMenuRow>()
            groups.add(items)
            val created = Section(items)
            body.addView(divider())
            body.addView(created, LayoutParams(MATCH_PARENT, WRAP_CONTENT))
            destructiveSection = created
            created
        }
        return section.destructive(label, icon, action)
    }

    /** Puts the menu under the pill when it fits, otherwise above it. A short menu stays short. */
    fun place(dialog: AlertDialog, anchor: View, workspace: () -> Rect?) {
        val screen = resources.displayMetrics.widthPixels
        val maxWidth = (screen - dp(Space.LG_DP) * 2).coerceAtLeast(1)
        measure(
            MeasureSpec.makeMeasureSpec(maxWidth, MeasureSpec.AT_MOST),
            MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED),
        )
        val minWidth = dp(200).coerceAtMost(maxWidth)
        var width = measuredWidth.coerceIn(minWidth, maxWidth)
        if (width != measuredWidth) {
            measure(
                MeasureSpec.makeMeasureSpec(width, MeasureSpec.EXACTLY),
                MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED),
            )
        }
        var height = measuredHeight.coerceAtLeast(dp(MinTarget.ANDROID))
        if (!dialog.isShowing) dialog.show()
        val window = dialog.window ?: return
        window.setDimAmount(0f)
        window.setBackgroundDrawable(chrome())
        val params = window.attributes
        params.gravity = Gravity.TOP or Gravity.START
        params.width = width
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
                scroll.layoutParams.height = room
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

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val mode = MeasureSpec.getMode(widthMeasureSpec)
        if (mode == MeasureSpec.EXACTLY) {
            super.onMeasure(widthMeasureSpec, heightMeasureSpec)
            return
        }
        val cap = if (mode == MeasureSpec.AT_MOST) MeasureSpec.getSize(widthMeasureSpec) else 1 shl 20
        val widest = widestRow(cap).coerceAtMost(cap).coerceAtLeast(1)
        super.onMeasure(MeasureSpec.makeMeasureSpec(widest, MeasureSpec.EXACTLY), heightMeasureSpec)
    }

    private fun widestRow(cap: Int): Int {
        var widest = 0
        fun walk(view: View) {
            if (view.visibility == GONE) return
            if (view is Button) {
                view.measure(
                    MeasureSpec.makeMeasureSpec(cap, MeasureSpec.AT_MOST),
                    MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED),
                )
                widest = max(widest, view.measuredWidth)
            }
            if (view is ViewGroup) {
                for (index in 0 until view.childCount) walk(view.getChildAt(index))
            }
        }
        walk(scroll)
        return widest
    }

    private fun chrome() = GradientDrawable().apply {
        setColor(FILL)
        cornerRadius = dp(Layout.CARD_RADIUS_DP).toFloat()
    }

    private fun divider(): View = View(context).apply {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        setBackgroundColor(Neutral.DIVIDER)
        visibility = GONE
        dividers.add(this)
        layoutParams = LayoutParams(MATCH_PARENT, dp(Layout.HAIRLINE_DP)).apply {
            topMargin = dp(Space.XS_DP)
            bottomMargin = dp(Space.XS_DP)
        }
    }

    private fun syncDividers() {
        if (submenuShown) return
        var previous = false
        for (index in 0 until body.childCount) {
            val child = body.getChildAt(index)
            if (child is Section) {
                previous = child.visibility == VISIBLE
            } else if (child in dividers) {
                var later = false
                for (next in index + 1 until body.childCount) {
                    val candidate = body.getChildAt(next)
                    if (candidate is Section && candidate.visibility == VISIBLE) later = true
                }
                child.visibility = if (previous && later) VISIBLE else GONE
            }
        }
    }

    private fun glyph(icon: ViewerGlyph, ink: Int) = ViewerIcon(icon, dp(SYMBOL_DP), ink).apply {
        val width = dp(if (icon == ViewerGlyph.NEXT) Space.LG_DP else Layout.ICON_SLOT_DP)
        setBounds(0, 0, width, dp(SYMBOL_DP))
        isAutoMirrored = icon == ViewerGlyph.NEXT
    }

    private fun checkMark(ink: Int) = CheckMark(ink).apply {
        setBounds(0, 0, dp(Layout.ACCESSORY_SLOT_DP), dp(SYMBOL_DP))
    }

    private fun rowButton(
        label: String,
        icon: ViewerGlyph,
        nav: Boolean,
        destructive: Boolean,
        checked: Boolean?,
        action: () -> Unit,
    ) = Button(context, null, android.R.attr.borderlessButtonStyle).apply {
        text = label
        contentDescription = label
        isAllCaps = false
        transformationMethod = null
        stateListAnimator = null
        backgroundTintList = null
        minWidth = 0
        minimumWidth = 0
        minHeight = dp(MinTarget.ANDROID)
        minimumHeight = dp(MinTarget.ANDROID)
        val ink = if (destructive) DESTRUCTIVE else Neutral.TEXT
        setTextColor(ColorStateList(
            arrayOf(intArrayOf(-android.R.attr.state_enabled), intArrayOf()),
            intArrayOf(Neutral.SUPPORTING, ink),
        ))
        typeface = Typeface.create(Typeface.DEFAULT, 400, false)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, ROW_TEXT_SP)
        gravity = Gravity.START or Gravity.CENTER_VERTICAL
        maxLines = 1
        ellipsize = TextUtils.TruncateAt.END
        val end = when {
            checked == true -> checkMark(ink)
            nav -> glyph(ViewerGlyph.NEXT, Neutral.SUPPORTING)
            else -> null
        }
        setCompoundDrawablesRelative(glyph(icon, ink), null, end, null)
        compoundDrawablePadding = dp(Layout.ICON_GAP_DP)
        setPaddingRelative(gutter, 0, gutter, 0)
        background = RippleDrawable(ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY), null, null)
        isSelected = checked == true
        if (android.os.Build.VERSION.SDK_INT >= 30 && checked != null) {
            stateDescription = if (checked) "checked" else "not checked"
        }
        setOnClickListener { action() }
    }

    private fun presentSubmenu(title: String, children: List<PillMenuRow>) {
        if (!submenuShown) {
            savedVisibility.clear()
            for (index in 0 until body.childCount) {
                val child = body.getChildAt(index)
                savedVisibility.add(child.visibility)
                if (child !== submenuHost) child.visibility = GONE
            }
            if (submenuHost.parent == null) {
                body.addView(submenuHost, LayoutParams(MATCH_PARENT, WRAP_CONTENT))
            }
            submenuShown = true
        }
        submenuHost.visibility = VISIBLE
        submenuHost.removeAllViews()
        submenuHost.addView(rowButton(title, ViewerGlyph.NEXT, nav = false, destructive = false, checked = null) {
            dismissSubmenu()
        }, LayoutParams(MATCH_PARENT, WRAP_CONTENT))
        for (child in children) {
            submenuHost.addView(nested(child), LayoutParams(MATCH_PARENT, WRAP_CONTENT))
        }
        requestLayout()
    }

    private fun dismissSubmenu() {
        if (!submenuShown) return
        submenuHost.visibility = GONE
        submenuHost.removeAllViews()
        for (index in savedVisibility.indices) {
            if (index < body.childCount) body.getChildAt(index).visibility = savedVisibility[index]
        }
        submenuShown = false
        syncDividers()
        requestLayout()
    }

    private fun nested(row: PillMenuRow): Button = rowButton(
        row.title,
        row.symbol,
        nav = row.submenu.isNotEmpty(),
        destructive = row.destructive,
        checked = row.checked,
    ) {
        if (row.submenu.isNotEmpty()) presentSubmenu(row.title, row.submenu)
    }

    inner class Section(private val items: MutableList<PillMenuRow>) : LinearLayout(context) {
        init {
            orientation = VERTICAL
        }

        fun row(label: String, icon: ViewerGlyph, nav: Boolean = false, action: () -> Unit): Button {
            items.add(PillMenuRow(label, icon))
            val button = rowButton(label, icon, nav, destructive = false, checked = null, action = action)
            addRow(button)
            return button
        }

        fun destructive(label: String, icon: ViewerGlyph, action: () -> Unit): Button {
            items.add(PillMenuRow(label, icon, destructive = true))
            val button = rowButton(label, icon, nav = false, destructive = true, checked = null, action = action)
            addRow(button)
            return button
        }

        fun toggle(label: String, checked: Boolean, icon: ViewerGlyph, action: (Boolean) -> Unit): Button {
            var on = checked
            val index = items.size
            items.add(PillMenuRow(label, icon, checked = on))
            lateinit var button: Button
            button = rowButton(label, icon, nav = false, destructive = false, checked = on) {
                on = !on
                items[index] = items[index].copy(checked = on)
                val ink = Neutral.TEXT
                val end = if (on) checkMark(ink) else null
                button.setCompoundDrawablesRelative(button.compoundDrawablesRelative[0], null, end, null)
                button.isSelected = on
                if (android.os.Build.VERSION.SDK_INT >= 30) {
                    button.stateDescription = if (on) "checked" else "not checked"
                }
                action(on)
            }
            addRow(button)
            return button
        }

        /** Nested rows for a Mac menu. The button opens that page instead of leaving the pill menu. */
        fun submenu(label: String, icon: ViewerGlyph, children: List<PillMenuRow>, action: () -> Unit = {}): Button {
            items.add(PillMenuRow(label, icon, submenu = children))
            val button = rowButton(label, icon, nav = true, destructive = false, checked = null) {
                if (children.isNotEmpty()) presentSubmenu(label, children)
                action()
            }
            addRow(button)
            return button
        }

        /** Hides a section whose rows are all gone. */
        fun sync() {
            var shown = false
            for (index in 0 until childCount) {
                if (getChildAt(index).visibility == VISIBLE) shown = true
            }
            visibility = if (shown) VISIBLE else GONE
            syncDividers()
        }

        fun addRow(button: Button) {
            addView(button, LayoutParams(MATCH_PARENT, WRAP_CONTENT))
        }
    }

    private class CheckMark(ink: Int) : Drawable() {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = ink
            style = Paint.Style.STROKE
            strokeCap = Paint.Cap.ROUND
            strokeJoin = Paint.Join.ROUND
        }

        override fun draw(canvas: Canvas) {
            val width = bounds.width().toFloat()
            val height = bounds.height().toFloat()
            if (width <= 0f || height <= 0f) return
            paint.strokeWidth = (height / 7f).coerceAtLeast(1f)
            canvas.drawLine(width * 0.22f, height * 0.52f, width * 0.42f, height * 0.74f, paint)
            canvas.drawLine(width * 0.42f, height * 0.74f, width * 0.80f, height * 0.28f, paint)
        }

        override fun getIntrinsicWidth() = bounds.width()
        override fun getIntrinsicHeight() = bounds.height()
        override fun setAlpha(alpha: Int) { paint.alpha = alpha }
        override fun setColorFilter(colorFilter: ColorFilter?) { paint.colorFilter = colorFilter }
        @Deprecated("Deprecated in Android")
        override fun getOpacity() = PixelFormat.TRANSLUCENT
    }
}
