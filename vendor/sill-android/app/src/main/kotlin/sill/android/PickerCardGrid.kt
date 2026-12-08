package sill.android

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.os.SystemClock
import android.text.TextPaint
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import sill.protocol.DesignTokens
import sill.protocol.PickerPreviews
import sill.protocol.WindowPicker
import kotlin.math.roundToInt

/**
 * Live thumbnail cards for the phone picker. Titles are drawn, not [TextView]s, so the
 * list under the grid keeps the row text the fold tests look up. The window grid asks
 * for fresh shots about every four seconds while it is on screen.
 */
internal class PickerCardGrid(context: Context) : LinearLayout(context) {
    private var segment = PickerCardBoard.Segment.WINDOWS
    private var wantedApps: Boolean? = null
    private var input: PickerCardBoard.Input? = null
    private var cards: Map<String, PickerPreviews.Card> = emptyMap()
    private var heldWindows: List<PickerCardBoard.Item> = emptyList()
    private var armedAt = 0L
    private var onChoose: (String) -> Unit = {}
    private var onRefresh: (Boolean) -> Unit = {}
    private var onCatalog: (Boolean) -> Unit = {}
    private val windowsButton = segmentButton(PickerCardBoard.WINDOWS)
    private val appsButton = segmentButton(PickerCardBoard.APPS)
    private val refreshButton = Button(context).apply {
        text = PickerCardBoard.REFRESH
        contentDescription = PickerCardBoard.REFRESH
        isAllCaps = false
        setOnClickListener { onRefresh(true) }
    }
    private val tiles = PickerCardTiles(context)
    private val message = TextView(context).apply {
        setTextColor(DesignTokens.Neutral.SUPPORTING)
        textSize = 16f
        gravity = Gravity.CENTER_HORIZONTAL
    }
    private val detail = TextView(context).apply {
        setTextColor(DesignTokens.Neutral.SUPPORTING)
        textSize = 14f
        gravity = Gravity.CENTER_HORIZONTAL
    }
    private val tick = Runnable {
        val now = SystemClock.uptimeMillis()
        if (PickerCardBoard.refreshDue(windowsOnScreen(), now, armedAt)) {
            armedAt = now
            onRefresh(false)
        }
        schedule()
    }

    init {
        orientation = VERTICAL
        contentDescription = "Window picker cards"
        val track = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = GalaxyChrome.surface(context, radiusDp = DesignTokens.Space.XL_DP, outlined = true)
            val inset = dp(DesignTokens.Space.XS_DP)
            setPadding(inset, inset, inset, inset)
            addView(windowsButton, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
            addView(appsButton, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f).apply {
                marginStart = dp(DesignTokens.Space.XS_DP)
            })
        }
        val header = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            addView(track, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
            addView(refreshButton, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
                marginStart = dp(DesignTokens.Space.SM_DP)
            })
        }
        addView(header, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        addView(message, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(DesignTokens.Space.SM_DP)
        })
        addView(detail, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        addView(tiles, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(DesignTokens.Space.SM_DP)
        })
        GalaxyChrome.action(refreshButton, GalaxyChrome.Tone.TEXT)
    }

    fun stopRefresh() {
        armedAt = 0L
        removeCallbacks(tick)
    }

    fun updateShots(next: Map<String, PickerPreviews.Card>) {
        cards = next
        tiles.updateShots(next)
    }

    fun render(
        next: PickerCardBoard.Input,
        shots: Map<String, PickerPreviews.Card>,
        choose: (String) -> Unit,
        refresh: (Boolean) -> Unit,
        catalog: (Boolean) -> Unit,
    ) {
        input = next
        cards = shots
        onChoose = choose
        onRefresh = refresh
        onCatalog = catalog
        val wanted = wantedApps
        segment = when {
            wanted == null -> if (next.installed) PickerCardBoard.Segment.APPS else PickerCardBoard.Segment.WINDOWS
            next.installed == wanted -> {
                wantedApps = null
                if (next.installed) PickerCardBoard.Segment.APPS else PickerCardBoard.Segment.WINDOWS
            }
            else -> if (wanted) PickerCardBoard.Segment.APPS else PickerCardBoard.Segment.WINDOWS
        }
        var board = PickerCardBoard.arrange(segment, next)
        if (segment == PickerCardBoard.Segment.WINDOWS && next.phase == WindowPicker.Phase.PENDING &&
            board.windows.isEmpty() && heldWindows.isNotEmpty()
        ) {
            board = board.copy(windows = heldWindows, emptyTitle = null, emptyDetail = null)
        }
        if (next.phase == WindowPicker.Phase.READY && segment == PickerCardBoard.Segment.WINDOWS) {
            heldWindows = board.windows
        }
        paintSelection()
        bind(board, next.offer)
        schedule()
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        schedule()
    }

    override fun onDetachedFromWindow() {
        removeCallbacks(tick)
        super.onDetachedFromWindow()
    }

    override fun onVisibilityAggregated(isVisible: Boolean) {
        super.onVisibilityAggregated(isVisible)
        if (isVisible) schedule() else removeCallbacks(tick)
    }

    private fun bind(board: PickerCardBoard.Board, offer: String?) {
        val windows = segment == PickerCardBoard.Segment.WINDOWS
        message.text = board.emptyTitle
        message.visibility = if (board.emptyTitle.isNullOrEmpty()) GONE else VISIBLE
        detail.text = board.emptyDetail
        detail.visibility = if (board.emptyDetail.isNullOrEmpty()) GONE else VISIBLE
        tiles.show(
            if (windows) board.windows else emptyList(),
            if (windows) emptyList() else board.openNow,
            if (windows) emptyList() else board.allApps,
            cards,
            offer,
            onChoose,
            appsMode = !windows,
        )
    }

    private fun paintSelection() {
        val windows = segment == PickerCardBoard.Segment.WINDOWS
        styleSegment(windowsButton, windows)
        styleSegment(appsButton, !windows)
    }

    private fun styleSegment(button: Button, selected: Boolean) {
        button.isSelected = selected
        GalaxyChrome.action(button, if (selected) GalaxyChrome.Tone.TONAL else GalaxyChrome.Tone.TEXT)
    }

    private fun segmentButton(label: String) = Button(context).apply {
        text = label
        contentDescription = label
        isAllCaps = false
        setOnClickListener {
            val apps = label == PickerCardBoard.APPS
            val current = input ?: return@setOnClickListener
            val selected = if (apps) PickerCardBoard.Segment.APPS else PickerCardBoard.Segment.WINDOWS
            if (segment == selected) return@setOnClickListener
            wantedApps = apps
            if (current.supportsAllApps && current.installed != apps) onCatalog(apps)
            render(current, cards, onChoose, onRefresh, onCatalog)
        }
    }

    private fun windowsOnScreen(): Boolean =
        segment == PickerCardBoard.Segment.WINDOWS && isShown

    private fun schedule() {
        removeCallbacks(tick)
        if (!isAttachedToWindow || segment != PickerCardBoard.Segment.WINDOWS) return
        val now = SystemClock.uptimeMillis()
        if (armedAt == 0L) armedAt = now
        val wait = (PickerCardBoard.REFRESH_MS - (now - armedAt)).coerceAtLeast(0L)
        postDelayed(tick, wait)
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).roundToInt().coerceAtLeast(1)
}

/** Columns of drawn thumbnail cards, plus the Apps section headings. */
internal class PickerCardTiles(context: Context) : LinearLayout(context) {
    private val windows = CardWrap(context)
    private val openHeader = heading(context, PickerCardBoard.OPEN_NOW)
    private val openNow = CardWrap(context)
    private val openEmpty = note(context, "No apps are open right now.")
    private val allHeader = heading(context, PickerCardBoard.ALL_APPS)
    private val allApps = CardWrap(context)
    private val allEmpty = note(context, "No other apps are in this list.")

    init {
        orientation = VERTICAL
        addView(windows)
        addView(openHeader)
        addView(openNow)
        addView(openEmpty)
        addView(allHeader)
        addView(allApps)
        addView(allEmpty)
    }

    fun show(
        windowItems: List<PickerCardBoard.Item>,
        openItems: List<PickerCardBoard.Item>,
        appItems: List<PickerCardBoard.Item>,
        cards: Map<String, PickerPreviews.Card>,
        offer: String?,
        onChoose: (String) -> Unit,
        appsMode: Boolean,
    ) {
        windows.visibility = if (windowItems.isNotEmpty()) VISIBLE else GONE
        windows.bind(windowItems, cards, offer, onChoose)
        openHeader.visibility = if (appsMode) VISIBLE else GONE
        openNow.visibility = if (openItems.isNotEmpty()) VISIBLE else GONE
        openNow.bind(openItems, cards, offer, onChoose)
        openEmpty.visibility = if (appsMode && openItems.isEmpty()) VISIBLE else GONE
        allHeader.visibility = if (appsMode) VISIBLE else GONE
        allApps.visibility = if (appItems.isNotEmpty()) VISIBLE else GONE
        allApps.bind(appItems, cards, offer, onChoose)
        allEmpty.visibility = if (appsMode && appItems.isEmpty()) VISIBLE else GONE
        visibility = if (!appsMode && windowItems.isEmpty()) GONE else VISIBLE
    }

    fun updateShots(cards: Map<String, PickerPreviews.Card>) {
        windows.updateShots(cards)
        openNow.updateShots(cards)
        allApps.updateShots(cards)
    }

    private fun heading(context: Context, label: String) = TextView(context).apply {
        text = label
        contentDescription = label
        setTextColor(DesignTokens.Neutral.SUPPORTING)
        textSize = 13f
        isAccessibilityHeading = true
        visibility = GONE
        val pad = (4 * resources.displayMetrics.density).roundToInt()
        setPadding(0, pad * 2, 0, pad)
    }

    private fun note(context: Context, label: String) = TextView(context).apply {
        text = label
        setTextColor(DesignTokens.Neutral.SUPPORTING)
        textSize = 14f
        visibility = GONE
    }
}

private class CardWrap(context: Context) : ViewGroup(context) {
    private var items: List<PickerCardBoard.Item> = emptyList()
    private var cards: Map<String, PickerPreviews.Card> = emptyMap()
    private var offer: String? = null
    private var onChoose: (String) -> Unit = {}

    fun bind(
        next: List<PickerCardBoard.Item>,
        shots: Map<String, PickerPreviews.Card>,
        token: String?,
        choose: (String) -> Unit,
    ) {
        items = next
        cards = shots
        offer = token
        onChoose = choose
        rebuild()
    }

    fun updateShots(shots: Map<String, PickerPreviews.Card>) {
        cards = shots
        for (index in 0 until childCount) {
            (getChildAt(index) as? ThumbCard)?.applyShot(cards)
        }
    }

    private fun rebuild() {
        val keep = ArrayList<ThumbCard>(childCount)
        for (index in 0 until childCount) {
            (getChildAt(index) as? ThumbCard)?.let(keep::add)
        }
        removeAllViews()
        for ((position, item) in items.withIndex()) {
            val view = keep.firstOrNull { it.itemId == item.id }?.also { keep.remove(it) } ?: ThumbCard(context)
            view.bind(item, cards[item.id], offer, onChoose)
            addView(view, position)
        }
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec).coerceAtLeast(0)
        val columns = PickerCardBoard.columnCount(widthDp(width)).coerceAtLeast(1)
        val gap = dp(DesignTokens.Space.SM_DP)
        val cell = ((width - gap * (columns - 1)) / columns).coerceAtLeast(1)
        var rowHeight = 0
        var total = 0
        for (index in 0 until childCount) {
            val child = getChildAt(index)
            child.measure(
                MeasureSpec.makeMeasureSpec(cell, MeasureSpec.EXACTLY),
                MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED),
            )
            if (index % columns == 0 && index > 0) {
                total += rowHeight + gap
                rowHeight = 0
            }
            rowHeight = maxOf(rowHeight, child.measuredHeight)
        }
        if (childCount > 0) total += rowHeight
        setMeasuredDimension(width, total)
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        val columns = PickerCardBoard.columnCount(widthDp(width)).coerceAtLeast(1)
        val gap = dp(DesignTokens.Space.SM_DP)
        var x = 0
        var y = 0
        var rowHeight = 0
        for (index in 0 until childCount) {
            if (index > 0 && index % columns == 0) {
                x = 0
                y += rowHeight + gap
                rowHeight = 0
            }
            val child = getChildAt(index)
            child.layout(x, y, x + child.measuredWidth, y + child.measuredHeight)
            x += child.measuredWidth + gap
            rowHeight = maxOf(rowHeight, child.measuredHeight)
        }
    }

    private fun widthDp(widthPx: Int): Int {
        val density = resources.displayMetrics.density
        return if (density > 0f) (widthPx / density).toInt() else widthPx
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).roundToInt().coerceAtLeast(1)
}

private class ThumbCard(context: Context) : View(context) {
    var itemId: String? = null
        private set
    private var title = ""
    private var subtitle = ""
    private var placeholder = ""
    private var bitmap: Bitmap? = null
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = DesignTokens.Neutral.SURFACE }
    private val well = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = DesignTokens.Neutral.CONTROL }
    private val titlePaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        color = DesignTokens.Neutral.TEXT
        textSize = sp(14f)
        typeface = android.graphics.Typeface.create(android.graphics.Typeface.DEFAULT, 600, false)
    }
    private val subPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        color = DesignTokens.Neutral.SUPPORTING
        textSize = sp(12f)
    }
    private val markPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        color = DesignTokens.Neutral.TEXT
        textSize = sp(18f)
        textAlign = Paint.Align.CENTER
    }
    private val rect = RectF()
    private val path = Path()

    fun bind(item: PickerCardBoard.Item, shot: PickerPreviews.Card?, offer: String?, onChoose: (String) -> Unit) {
        itemId = item.id
        title = item.title
        subtitle = item.subtitle
        contentDescription = item.spoken
        isClickable = offer != null
        isFocusable = false
        minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
        setOnClickListener(if (offer == null) null else OnClickListener { onChoose(item.id) })
        val decoded = shot?.jpeg?.let(::decode)
        when {
            decoded != null -> bitmap = decoded
            shot == null || shot.loading -> Unit
            else -> bitmap = null
        }
        placeholder = if (shot?.loading == true && bitmap == null) "Loading preview" else item.placeholder
        invalidate()
    }

    fun applyShot(cards: Map<String, PickerPreviews.Card>) {
        val id = itemId ?: return
        val shot = cards[id] ?: return
        val decoded = shot.jpeg?.let(::decode)
        if (decoded != null) bitmap = decoded
        if (shot.loading && bitmap == null) placeholder = "Loading preview"
        invalidate()
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec).coerceAtLeast(dp(1))
        val image = (width * 10f / 16f).roundToInt()
        setMeasuredDimension(width, image + dp(56))
    }

    override fun onDraw(canvas: Canvas) {
        val radius = dp(DesignTokens.Layout.CARD_RADIUS_DP).toFloat()
        rect.set(0f, 0f, width.toFloat(), height.toFloat())
        canvas.drawRoundRect(rect, radius, radius, fill)
        val inset = dp(DesignTokens.Space.SM_DP).toFloat()
        val imageBottom = width * 10f / 16f
        rect.set(inset, inset, width - inset, imageBottom)
        path.reset()
        path.addRoundRect(rect, dp(10).toFloat(), dp(10).toFloat(), Path.Direction.CW)
        val checkpoint = canvas.save()
        canvas.clipPath(path)
        canvas.drawRect(rect, well)
        val picture = bitmap
        if (picture != null) canvas.drawBitmap(picture, null, rect, null)
        else {
            val mark = placeholder.ifEmpty { "App" }
            canvas.drawText(
                mark, rect.centerX(),
                rect.centerY() - (markPaint.ascent() + markPaint.descent()) / 2f, markPaint,
            )
        }
        canvas.restoreToCount(checkpoint)
        var baseline = imageBottom + dp(DesignTokens.Space.SM_DP) - titlePaint.ascent()
        drawLine(canvas, title, inset, baseline, titlePaint)
        baseline += dp(18)
        drawLine(canvas, subtitle, inset, baseline, subPaint)
    }

    private fun drawLine(canvas: Canvas, text: String, x: Float, baseline: Float, paint: TextPaint) {
        val max = (width - 2 * dp(DesignTokens.Space.SM_DP)).toFloat().coerceAtLeast(0f)
        val shown = TextUtils.ellipsize(text, paint, max, TextUtils.TruncateAt.END).toString()
        canvas.drawText(shown, x, baseline, paint)
    }

    private fun decode(bytes: ByteArray): Bitmap? {
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
        if (options.outWidth !in 1..720 || options.outHeight !in 1..720) return null
        options.inJustDecodeBounds = false
        options.inPreferredConfig = Bitmap.Config.RGB_565
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).roundToInt().coerceAtLeast(1)

    private fun sp(value: Float) = TypedValue.applyDimension(
        TypedValue.COMPLEX_UNIT_SP, value, resources.displayMetrics,
    )
}
