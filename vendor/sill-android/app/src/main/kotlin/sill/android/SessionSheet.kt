package sill.android

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.res.ColorStateList
import android.graphics.Typeface
import android.graphics.drawable.ColorDrawable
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
import android.widget.Switch
import android.widget.TextView
import androidx.window.layout.FoldingFeature
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import java.util.concurrent.Executor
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
        background = GalaxyChrome.surface(context, Neutral.CANVAS, Space.XL_DP, outlined = true)
        clipToOutline = true
        addView(scroller, LayoutParams(MATCH_PARENT, WRAP_CONTENT, 1f))
    }

    fun settingsHeader(host: String, done: () -> Unit) {
        // Whole-screen pane. GalaxyChrome still caps the dialog; the sheet fills the window once it is attached.
        settingsPane = true
        background = ColorDrawable(Neutral.CANVAS)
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
                textSize = 24f
                typeface = Typeface.create(Typeface.DEFAULT, 600, false)
                setTextColor(Neutral.TEXT)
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
            addView(heading, LayoutParams(0, WRAP_CONTENT, 1f))
            addView(command("Done", tone = GalaxyChrome.Tone.TONAL, action = done).apply {
                gravity = Gravity.CENTER
            })
        }
        headerView = bar
        addView(bar, 0)
    }

    fun disconnectFooter(label: String, action: () -> Unit) {
        val footer = command(label, ViewerGlyph.DISCONNECT, tone = GalaxyChrome.Tone.TONAL, action = action)
        footer.typeface = Typeface.create(Typeface.DEFAULT, 600, false)
        footerView = footer
        addView(footer, LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply {
            if (!settingsPane) setMargins(gutter, 0, gutter, dp(Space.MD_DP))
        })
    }

    fun caption(label: String) = TextView(context).apply {
        text = label
        textSize = 13f
        setTextColor(Neutral.SUPPORTING)
    }

    fun group(label: String? = null): LinearLayout {
        if (label != null) body.addView(caption(label).apply {
            isAccessibilityHeading = true
            setPaddingRelative(gutter, dp(Space.SM_DP), gutter, 0)
        })
        return LinearLayout(context).apply {
            orientation = VERTICAL
            background = GalaxyChrome.surface(context)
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
            setBackgroundColor(Neutral.DIVIDER)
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
        typeface = Typeface.create(Typeface.DEFAULT, if (primary) 600 else 400, false)
        textSize = if (tile) 14f else 16f
        gravity = if (tile) Gravity.CENTER else Gravity.START or Gravity.CENTER_VERTICAL
        val glyph = icon?.let { glyph(it, ink) }
        val end = if (nav) glyph(ViewerGlyph.NEXT, if (primary) ink else Neutral.SUPPORTING) else null
        setCompoundDrawablesRelative(if (tile) null else glyph, if (tile) glyph else null, end, null)
        compoundDrawablePadding = dp(if (tile) Space.XS_DP else Layout.ICON_GAP_DP)
        val inset = if (tile) dp(Space.XS_DP) else gutter
        setPaddingRelative(inset, dp(Space.SM_DP), inset, dp(Space.SM_DP))
        setOnClickListener { action() }
    }

    fun toggle(label: String, checked: Boolean, icon: ViewerGlyph? = null, action: (Boolean) -> Unit) =
        Switch(context).apply {
            text = label
            textSize = 16f
            setTextColor(Neutral.TEXT)
            minimumHeight = dp(MinTarget.ANDROID)
            setPaddingRelative(gutter, dp(Space.SM_DP), gutter, dp(Space.SM_DP))
            switchPadding = dp(Layout.ICON_GAP_DP)
            compoundDrawablePadding = dp(Layout.ICON_GAP_DP)
            setCompoundDrawablesRelative(icon?.let { glyph(it, Neutral.TEXT) }, null, null, null)
            styleSwitch(this)
            isChecked = checked
            setOnCheckedChangeListener { _, on -> action(on) }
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
            layoutDirection == LAYOUT_DIRECTION_RTL,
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
            window.setBackgroundDrawable(ColorDrawable(Neutral.CANVAS))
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

        fun styleSwitch(view: Switch) {
            val states = arrayOf(intArrayOf(-android.R.attr.state_enabled), intArrayOf(android.R.attr.state_checked), intArrayOf())
            view.thumbTintList = ColorStateList(states, intArrayOf(Neutral.SUPPORTING, Neutral.ACTION, Neutral.SUPPORTING))
            view.trackTintList = ColorStateList(states, intArrayOf(Neutral.CONTROL, Neutral.SUPPORTING, Neutral.DIVIDER))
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
        val bottom = bottomInsetPx.coerceAtLeast(0)
        fun physical(leadingX: Int, span: Int) = if (rightToLeft) width - leadingX - span else leadingX

        if (hinge != null && !hinge.vertical) {
            val bandTop = hinge.top.coerceIn(0, height)
            val bandBottom = hinge.bottom.coerceIn(bandTop, height)
            if (bandTop >= minPage && height - bandBottom - bottom >= minPage) {
                val column = min(maxColumn, max(0, width - 2 * margin))
                val leadingX = (width - column) / 2
                val left = physical(leadingX, column)
                return Pane(
                    Arrangement.TWO_PAGES, left, 0, column, bandTop,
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
                    physical(macLeading, first), 0, first, height,
                    physical(deviceLeading, second), 0, second, height,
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
            Arrangement.ONE_COLUMN, left, 0, column, height,
            left, 0, column, height,
            0, width, left, column, left, column, (height - gap).coerceAtLeast(0),
        )
    }
}
