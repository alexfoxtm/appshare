package sill.android

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.res.ColorStateList
import android.graphics.drawable.ColorDrawable
import android.os.Build
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.view.ViewTreeObserver
import android.view.Window
import android.view.WindowInsets
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.SeekBar
import android.widget.Switch
import android.widget.TextView
import androidx.window.layout.FoldingFeature
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import java.util.concurrent.Executor
import sill.protocol.DesignTokens
import sill.protocol.DesignTokens.Layout
import sill.protocol.DesignTokens.MinTarget
import sill.protocol.DesignTokens.Neutral
import sill.protocol.DesignTokens.Space
import sill.protocol.HingeBand

/** Native controls shared by the two session sheets. The caller owns capability and dismissal. */
internal class SessionSheet(context: Context) : LinearLayout(context) {
    private fun dp(value: Int) = GalaxyChrome.dp(context, value)
    private val gutter = dp(Layout.GUTTER_DP)
    val body = LinearLayout(context).apply {
        orientation = VERTICAL
        setPadding(gutter, dp(Space.MD_DP), gutter, dp(Space.MD_DP))
    }
    private val scroller = ScrollView(context).apply {
        isFillViewport = true
        isHorizontalScrollBarEnabled = false
        addView(body, LayoutParams(MATCH_PARENT, WRAP_CONTENT))
    }
    private var settingsPane = false
    private var settingsTopInset = 0
    private var headerView: View? = null
    private var footerView: View? = null
    private var foldFeature: FoldingFeature? = null
    private var foldWatch: FoldWatch? = null
    private var screenWatcher: ViewTreeObserver.OnGlobalLayoutListener? = null
    private var placed: SettingsPaneLayout.Pane? = null
    private var slidUp = false

    /** Set by the layout test. Production reads the window's folding feature. */
    internal var settingsHinge: HingeBand? = null

    init {
        orientation = VERTICAL
        background = GalaxyChrome.surface(context, DesignTokens.Bg.CANVAS, Space.XL_DP, outlined = true)
        clipToOutline = true
        addView(scroller, LayoutParams(MATCH_PARENT, WRAP_CONTENT, 1f))
    }

    fun settingsHeader(host: String, done: () -> Unit) {
        // Whole-screen pane. GalaxyChrome still caps the dialog; the sheet fills the window once it is attached.
        settingsPane = true
        background = ColorDrawable(DesignTokens.Bg.CANVAS)
        clipToOutline = false
        body.setPadding(0, dp(Space.MD_DP), 0, dp(Space.MD_DP))
        header("Settings", host, done)
    }

    fun header(title: String, detail: String, done: () -> Unit) {
        val side = if (settingsPane) dp(SettingsPaneLayout.HEADER_INSET_DP) else gutter
        val heading = LinearLayout(context).apply {
            orientation = VERTICAL
            addView(TextView(context).apply {
                text = title
                // Settings is a screen title; the session sheet takes the sheet title role.
                (if (settingsPane) GalaxyType.SCREEN_TITLE else GalaxyType.TITLE).style(this)
                setTextColor(DesignTokens.Text.PRIMARY)
                isAccessibilityHeading = true
            })
            addView(caption(detail).apply {
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
            })
        }
        val bar = LinearLayout(context).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(side, dp(Space.MD_DP), side, dp(Space.SM_DP))
            addView(
                GalaxyStyles.featuredIcon(
                    context,
                    ViewerIcon(ViewerGlyph.SETTINGS, dp(DesignTokens.Component.FeaturedIcon.GLYPH_MD_DP)),
                    GalaxyStyles.FeaturedSize.MD,
                ),
                LayoutParams(WRAP_CONTENT, WRAP_CONTENT).apply { marginEnd = dp(Space.SM_DP) },
            )
            addView(heading, LayoutParams(0, WRAP_CONTENT, 1f))
            addView(Button(context).apply {
                text = "Done"
                GalaxyStyles.button(this, ButtonHierarchy.SECONDARY, ButtonSize.SM)
                setOnClickListener { done() }
            })
        }
        headerView = bar
        addView(bar, 0)
    }

    fun disconnectFooter(label: String, action: () -> Unit) {
        // The sheet's destructive action: destructiveSecondary, so the error hue rides on a word.
        val footer = Button(context).apply {
            text = label
            GalaxyStyles.button(this, ButtonHierarchy.DESTRUCTIVE_SECONDARY,
                icon = glyph(ViewerGlyph.DISCONNECT, DesignTokens.Text.ERROR))
            setOnClickListener { action() }
        }
        footerView = footer
        addView(footer, LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply {
            if (!settingsPane) setMargins(gutter, 0, gutter, dp(Space.MD_DP))
        })
    }

    /** Section headers, details and footers: the footnote role in text.secondary, never uppercased. */
    fun caption(label: String) = TextView(context).apply {
        text = label
        GalaxyType.FOOTNOTE.style(this)
        isAllCaps = false
        setTextColor(DesignTokens.Text.SECONDARY)
    }

    fun group(label: String? = null): LinearLayout {
        if (label != null) body.addView(caption(label).apply {
            isAccessibilityHeading = true
            setPaddingRelative(gutter, dp(Space.SM_DP), gutter, 0)
        })
        return LinearLayout(context).apply {
            orientation = VERTICAL
            // Grouped card: bg.surface at radius.md.
            background = GalaxyChrome.surface(context, DesignTokens.Bg.SURFACE, DesignTokens.Radius.MD_DP)
            clipToOutline = true
            body.addView(this, LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply {
                if (body.childCount > 0) topMargin = dp(Space.SM_DP)
            })
        }
    }

    fun divider(group: LinearLayout, inset: Int = Layout.GUTTER_DP) {
        if (group.childCount == 0) return
        group.addView(View(context).apply {
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
            setBackgroundColor(DesignTokens.Border.PRIMARY)
        }, LayoutParams(MATCH_PARENT, dp(Layout.HAIRLINE_DP)).apply {
            marginStart = dp(inset)
            marginEnd = gutter
        })
    }

    /** Reflow at the actual pane width and font scale, including when the fold moves. */
    fun commandStrip(group: LinearLayout): LinearLayout = object : LinearLayout(context) {
        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val column = View.MeasureSpec.getSize(widthMeasureSpec) /
                (resources.displayMetrics.density * resources.configuration.fontScale) < childCount * 96
            orientation = if (column) VERTICAL else HORIZONTAL
            for (i in 0 until childCount) {
                val params = getChildAt(i).layoutParams as LayoutParams
                params.width = if (column) MATCH_PARENT else 0
                params.weight = if (column) 0f else 1f
            }
            super.onMeasure(widthMeasureSpec, heightMeasureSpec)
        }
    }.also { group.addView(it, LayoutParams(MATCH_PARENT, WRAP_CONTENT)) }

    fun command(label: String, icon: ViewerGlyph? = null, nav: Boolean = false,
                tone: GalaxyChrome.Tone = GalaxyChrome.Tone.TEXT, tile: Boolean = false,
                action: () -> Unit) = Button(context, null, android.R.attr.borderlessButtonStyle).apply {
        text = label
        GalaxyChrome.action(this, tone)
        val primary = tone == GalaxyChrome.Tone.FILLED
        val ink = if (primary) Neutral.ON_ACTION else Neutral.TEXT
        if (tile) GalaxyType.CALLOUT.style(this, weight = if (primary) 600 else GalaxyType.CALLOUT.weight)
        else GalaxyType.BODY.style(this, weight = if (primary) 600 else GalaxyType.BODY.weight)
        gravity = if (tile) Gravity.CENTER else Gravity.START or Gravity.CENTER_VERTICAL
        val glyph = icon?.let { glyph(it, ink) }
        val end = if (nav) glyph(ViewerGlyph.NEXT, if (primary) ink else DesignTokens.Fg.SECONDARY) else null
        setCompoundDrawablesRelative(if (tile) null else glyph, if (tile) glyph else null, end, null)
        compoundDrawablePadding = dp(if (tile) Space.XS_DP else Layout.ICON_GAP_DP)
        val inset = if (tile) dp(Space.XS_DP) else gutter
        setPaddingRelative(inset, dp(Space.SM_DP), inset, dp(Space.SM_DP))
        setOnClickListener { action() }
    }

    fun toggle(label: String, checked: Boolean, icon: ViewerGlyph? = null, action: (Boolean) -> Unit) =
        Switch(context).apply {
            text = label
            GalaxyType.BODY.style(this)
            setTextColor(ColorStateList(
                arrayOf(intArrayOf(-android.R.attr.state_enabled), intArrayOf()),
                intArrayOf(DesignTokens.Text.DISABLED, DesignTokens.Text.PRIMARY),
            ))
            minimumHeight = dp(MinTarget.ANDROID)
            setPaddingRelative(gutter, dp(Space.SM_DP), gutter, dp(Space.SM_DP))
            switchPadding = dp(Layout.ICON_GAP_DP)
            compoundDrawablePadding = dp(Layout.ICON_GAP_DP)
            setCompoundDrawablesRelative(icon?.let { glyph(it, Neutral.TEXT) }, null, null, null)
            styleSwitch(this)
            isChecked = checked
            setOnCheckedChangeListener { _, on -> action(on) }
        }

    fun touchScrollSpeed(quarters: Int, action: (Int) -> Unit) = LinearLayout(context).apply {
        val label = "Touch scroll speed"
        val minimum = Store.MIN_TOUCH_SCROLL_QUARTERS
        orientation = VERTICAL
        setPaddingRelative(gutter, dp(Space.SM_DP), gutter, 0)
        val title = TextView(context).apply {
            GalaxyType.BODY.style(this)
            setTextColor(DesignTokens.Text.PRIMARY)
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        addView(title)
        addView(SeekBar(context).apply {
            max = Store.MAX_TOUCH_SCROLL_QUARTERS - minimum
            progress = quarters - minimum
            keyProgressIncrement = 1
            minimumHeight = dp(MinTarget.ANDROID)
            progressTintList = ColorStateList.valueOf(Neutral.TEXT)
            thumbTintList = ColorStateList.valueOf(Neutral.TEXT)
            setPaddingRelative(dp(Space.SM_DP), 0, dp(Space.SM_DP), 0)
            fun showSpeed(value: Int) {
                val speed = "${value * 25}%"
                title.text = "$label · $speed"
                if (Build.VERSION.SDK_INT >= 30) {
                    contentDescription = label
                    stateDescription = speed
                } else contentDescription = "$label, $speed"
            }
            showSpeed(quarters)
            setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
                override fun onProgressChanged(bar: SeekBar, progress: Int, fromUser: Boolean) {
                    val value = progress + minimum
                    showSpeed(value)
                    if (fromUser) action(value)
                }
                override fun onStartTrackingTouch(bar: SeekBar) = Unit
                override fun onStopTrackingTouch(bar: SeekBar) = Unit
            })
        }, LayoutParams(MATCH_PARENT, WRAP_CONTENT))
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        if (!settingsPane) return
        watchScreen()
        startFold()
    }

    override fun onDetachedFromWindow() {
        screenWatcher?.let { listener ->
            val observer = viewTreeObserver
            if (observer.isAlive) observer.removeOnGlobalLayoutListener(listener)
        }
        screenWatcher = null
        foldWatch?.stop()
        foldWatch = null
        super.onDetachedFromWindow()
    }

    override fun onApplyWindowInsets(insets: WindowInsets): WindowInsets {
        if (settingsPane) {
            // Use the inset left after the dialog decor has fitted the window.
            val top = insets.getInsets(
                WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout(),
            ).top
            if (settingsTopInset != top) {
                settingsTopInset = top
                requestLayout()
            }
        }
        return super.onApplyWindowInsets(insets)
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        if (!settingsPane) {
            super.onMeasure(widthMeasureSpec, heightMeasureSpec)
            return
        }
        val width = View.MeasureSpec.getSize(widthMeasureSpec).coerceAtLeast(0)
        val height = when (View.MeasureSpec.getMode(heightMeasureSpec)) {
            View.MeasureSpec.UNSPECIFIED -> resources.displayMetrics.heightPixels
            else -> View.MeasureSpec.getSize(heightMeasureSpec)
        }.coerceAtLeast(0)
        val place = SettingsPaneLayout.place(
            width, height, resources.displayMetrics.density, bottomInsetPx(), hinge(),
            layoutDirection == LAYOUT_DIRECTION_RTL, topInsetPx = settingsTopInset,
        )
        placed = place
        val insetLeft = (place.columnLeft - place.scrollLeft).coerceAtLeast(0)
        val insetRight = (place.scrollLeft + place.scrollWidth - place.columnLeft - place.columnWidth).coerceAtLeast(0)
        scroller.setPadding(insetLeft, 0, insetRight, 0)
        headerView?.measure(exactly(place.headerWidth), atMost(height))
        footerView?.measure(exactly(place.disconnectWidth), atMost(height))
        val headerH = headerView?.measuredHeight ?: 0
        val footerH = footerView?.measuredHeight ?: 0
        val scrollH = (place.disconnectBottom - place.columnTop - headerH - footerH).coerceAtLeast(0)
        scroller.measure(exactly(place.scrollWidth), exactly(scrollH))
        setMeasuredDimension(width, height)
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        if (!settingsPane) {
            super.onLayout(changed, left, top, right, bottom)
            return
        }
        val place = placed ?: return
        val headerH = headerView?.measuredHeight ?: 0
        val footerH = footerView?.measuredHeight ?: 0
        headerView?.layout(
            place.headerLeft, place.columnTop,
            place.headerLeft + place.headerWidth, place.columnTop + headerH,
        )
        val footerTop = place.disconnectBottom - footerH
        footerView?.layout(
            place.disconnectLeft, footerTop,
            place.disconnectLeft + place.disconnectWidth, place.disconnectBottom,
        )
        val scrollTop = place.columnTop + headerH
        scroller.layout(
            place.scrollLeft, scrollTop,
            place.scrollLeft + place.scrollWidth, footerTop.coerceAtLeast(scrollTop),
        )
    }

    private fun exactly(px: Int) = View.MeasureSpec.makeMeasureSpec(px.coerceAtLeast(0), View.MeasureSpec.EXACTLY)
    private fun atMost(px: Int) = View.MeasureSpec.makeMeasureSpec(px.coerceAtLeast(0), View.MeasureSpec.AT_MOST)

    private fun hinge(): HingeBand? = settingsHinge ?: FoldWatch.hingeIn(this, foldFeature)

    private fun bottomInsetPx(): Int {
        val insets = rootWindowInsets ?: return 0
        return insets.getInsets(
            WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout(),
        ).bottom
    }

    private fun watchScreen() {
        if (screenWatcher != null) return
        val listener = ViewTreeObserver.OnGlobalLayoutListener { post { expandToScreen() } }
        screenWatcher = listener
        viewTreeObserver.addOnGlobalLayoutListener(listener)
        post { expandToScreen() }
    }

    private fun startFold() {
        if (foldWatch != null) return
        val activity = activityContext() ?: return
        try {
            foldWatch = FoldWatch(activity) { next ->
                if (foldFeature != next) {
                    foldFeature = next
                    requestLayout()
                }
            }.also { it.start() }
        } catch (_: RuntimeException) {
            foldWatch = null
        }
    }

    /** GalaxyChrome sizes the dialog as a card. The settings pane replaces that with the screen. */
    private fun expandToScreen() {
        val window = dialogWindow() ?: return
        if (window === activityContext()?.window) return
        var view: View? = this
        val decor = window.decorView
        while (view != null && view !== decor) {
            if (view.paddingLeft != 0 || view.paddingTop != 0 || view.paddingRight != 0 || view.paddingBottom != 0) {
                view.setPadding(0, 0, 0, 0)
            }
            val params = view.layoutParams
            if (params != null && (params.width != MATCH_PARENT || params.height != MATCH_PARENT)) {
                params.width = MATCH_PARENT
                params.height = MATCH_PARENT
                view.layoutParams = params
            }
            view = view.parent as? View
        }
        val params = window.attributes
        val full = params.width == MATCH_PARENT && params.height == MATCH_PARENT && params.x == 0 && params.y == 0
        if (!full) {
            params.width = MATCH_PARENT
            params.height = MATCH_PARENT
            params.x = 0
            params.y = 0
            params.gravity = Gravity.TOP or Gravity.LEFT
            window.attributes = params
            window.setDimAmount(0f)
            window.setBackgroundDrawable(ColorDrawable(DesignTokens.Bg.CANVAS))
        }
        if (slidUp) return
        slidUp = true
        val distance = resources.displayMetrics.heightPixels.toFloat()
        decor.translationY = distance
        decor.animate().translationY(0f).setDuration(350L).start()
    }

    private fun dialogWindow(): Window? {
        var type: Class<*>? = rootView.javaClass
        while (type != null) {
            try {
                val field = type.getDeclaredField("mWindow")
                field.isAccessible = true
                return field.get(rootView) as? Window
            } catch (_: NoSuchFieldException) {
                type = type.superclass
            }
        }
        return null
    }

    private fun activityContext(): Activity? {
        var current: Context? = context
        while (current is ContextWrapper) {
            if (current is Activity) return current
            current = current.baseContext
        }
        return null
    }

    private fun glyph(icon: ViewerGlyph, ink: Int) = ViewerIcon(icon, dp(Space.XL_DP), ink).apply {
        val width = dp(if (icon == ViewerGlyph.NEXT) Space.LG_DP else Layout.ICON_SLOT_DP)
        setBounds(0, 0, width, dp(Space.XL_DP))
        isAutoMirrored = icon == ViewerGlyph.NEXT
    }

    companion object {
        /** Presents the sudo sheet. The reply is a signature or a decline. The Mac password is not typed. */
        fun presentApproval(
            activity: Activity,
            comparison: String,
            challenge: ByteArray,
            macID: String,
            executor: Executor,
            onApprove: (ByteArray) -> Unit,
            onDecline: () -> Unit,
        ) {
            ApprovalSheet(activity).show(comparison, challenge, macID, executor, onApprove, onDecline)
        }

        /** The C5 toggle role: on is an fg.brand track with a white thumb; off and disabled are the off look. */
        internal fun toggleColors(checked: Boolean, enabled: Boolean): Pair<Int, Int> =
            if (checked && enabled) DesignTokens.Fg.BRAND to DesignTokens.Fg.PRIMARY
            else DesignTokens.Bg.CONTROL_OPEN to DesignTokens.Gray.S200

        fun styleSwitch(view: Switch) {
            val states = arrayOf(intArrayOf(-android.R.attr.state_enabled), intArrayOf(android.R.attr.state_checked), intArrayOf())
            val looks = listOf(toggleColors(checked = false, enabled = false),
                toggleColors(checked = true, enabled = true), toggleColors(checked = false, enabled = true))
            view.trackTintList = ColorStateList(states, looks.map { it.first }.toIntArray())
            view.thumbTintList = ColorStateList(states, looks.map { it.second }.toIntArray())
        }
    }
}

/**
 * Where the settings pane puts its column, matching the iPhone pane: 16 dp margin, 600 dp max,
 * Disconnect at the foot, and the Duo's book and laptop poses around a fold.
 */
internal object SettingsPaneLayout {
    const val MARGIN_DP = 16
    const val MAX_COLUMN_DP = 600
    const val MIN_COLUMN_DP = 300
    const val MIN_PAGE_DP = 200
    const val FOOT_GAP_DP = 16
    const val FOLD_GAP_DP = 12
    const val HEADER_INSET_DP = 4

    enum class Arrangement { ONE_COLUMN, TWO_COLUMNS, TWO_PAGES }

    data class Pane(
        val arrangement: Arrangement,
        val columnLeft: Int,
        val columnTop: Int,
        val columnWidth: Int,
        val columnBottom: Int,
        val deviceLeft: Int,
        val deviceTop: Int,
        val deviceWidth: Int,
        val deviceBottom: Int,
        val scrollLeft: Int,
        val scrollWidth: Int,
        val headerLeft: Int,
        val headerWidth: Int,
        val disconnectLeft: Int,
        val disconnectWidth: Int,
        val disconnectBottom: Int,
    )

    fun place(
        widthPx: Int,
        heightPx: Int,
        density: Float,
        bottomInsetPx: Int,
        hinge: HingeBand?,
        rightToLeft: Boolean,
        topInsetPx: Int = 0,
    ): Pane {
        val width = widthPx.coerceAtLeast(0)
        val height = heightPx.coerceAtLeast(0)
        val scale = if (density > 0f) density else 1f
        fun px(dp: Int) = (dp * scale).roundToInt()
        val margin = px(MARGIN_DP)
        val maxColumn = px(MAX_COLUMN_DP)
        val minColumn = px(MIN_COLUMN_DP)
        val minPage = px(MIN_PAGE_DP)
        val footGap = px(FOOT_GAP_DP)
        val foldGap = px(FOLD_GAP_DP)
        val top = topInsetPx.coerceIn(0, height)
        val bottom = bottomInsetPx.coerceAtLeast(0)
        fun physical(leadingX: Int, span: Int) = if (rightToLeft) width - leadingX - span else leadingX

        if (hinge != null && !hinge.vertical) {
            val bandTop = hinge.top.coerceIn(0, height)
            val bandBottom = hinge.bottom.coerceIn(bandTop, height)
            if (bandTop - top >= minPage && height - bandBottom - bottom >= minPage) {
                val column = min(maxColumn, max(0, width - 2 * margin))
                val leadingX = (width - column) / 2
                val left = physical(leadingX, column)
                return Pane(
                    Arrangement.TWO_PAGES, left, top, column, bandTop,
                    left, bandBottom, column, height,
                    0, width, left, column, left, column, (bandTop - foldGap).coerceAtLeast(0),
                )
            }
        }
        if (hinge != null && hinge.vertical) {
            val hingeLeft = hinge.left.coerceIn(0, width)
            val hingeRight = hinge.right.coerceIn(hingeLeft, width)
            val bandLeading = if (rightToLeft) width - hingeRight else hingeLeft
            val bandFar = if (rightToLeft) width - hingeLeft else hingeRight
            val leadingPage = bandLeading
            val trailingPage = width - bandFar
            val first = min(maxColumn, max(0, leadingPage - 2 * margin))
            val second = min(maxColumn, max(0, trailingPage - 2 * margin))
            if (first >= minColumn && second >= minColumn) {
                val macLeading = (leadingPage - first) / 2
                val deviceLeading = bandFar + (trailingPage - second) / 2
                val headerSpan = deviceLeading + second - macLeading
                val gap = max(bottom, footGap)
                return Pane(
                    Arrangement.TWO_COLUMNS,
                    physical(macLeading, first), top, first, height,
                    physical(deviceLeading, second), top, second, height,
                    physical(0, leadingPage), leadingPage,
                    physical(macLeading, headerSpan), headerSpan,
                    physical(macLeading, first), first, height - gap,
                )
            }
        }
        val column = min(maxColumn, max(0, width - 2 * margin))
        val leadingX = (width - column) / 2
        val left = physical(leadingX, column)
        val gap = max(bottom, footGap)
        return Pane(
            Arrangement.ONE_COLUMN, left, top, column, height,
            left, top, column, height,
            0, width, left, column, left, column, (height - gap).coerceAtLeast(0),
        )
    }
}
