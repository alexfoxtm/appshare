package sill.android

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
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
 * Live thumbnail cards for the phone picker, and compact rows for Apps and for a window
 * with no thumbnail. Titles are drawn, not [TextView]s, so the list under the grid keeps
 * the row text the fold tests look up. The window grid asks for fresh shots about every
 * four seconds while it is on screen.
 * UI design reference: Porthole by iamngoni (github.com/alexfoxtm/porthole).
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
    private var onCancel: () -> Unit = {}
    private var catalogChoice = false
    private var catalogAll = false
    private var catalogOffer: String? = null
    private var runningChoices: List<WindowPicker.Choice> = emptyList()
    private var installedChoices: List<WindowPicker.Choice> = emptyList()
    private var inlineOverride: Boolean? = null
    private val windowsButton = segmentButton(PickerCardBoard.WINDOWS)
    private val appsButton = segmentButton(PickerCardBoard.APPS)
    private val cancelButton = pickerTextAction(context, PickerCardBoard.CANCEL).apply {
        setOnClickListener {
            val host = rootView.findViewById<Button>(android.R.id.button2)
            if (host != null && host !== this) host.performClick() else onCancel()
        }
    }
    private val refreshButton = pickerTextAction(context, PickerCardBoard.REFRESH).apply {
        setOnClickListener { onRefresh(true) }
    }
    private val emptyRefresh = pickerTextAction(context, PickerCardBoard.REFRESH).apply {
        setOnClickListener { onRefresh(true) }
        visibility = GONE
    }
    private val runningChoice = catalogButton(PickerCardBoard.RUNNING, "catalog:running", false)
    private val allChoice = catalogButton(PickerCardBoard.ALL_APPS_CHOICE, "catalog:all", true)
    private val catalogRow = LinearLayout(context).apply {
        orientation = HORIZONTAL
        visibility = GONE
        // Running | All Apps: the same neutral C6 track as Windows | Apps. Neither is a primary.
        background = segmentDrawable(DesignTokens.Bg.CONTROL)
        val inset = dp(PickerCardBoard.Chrome.SEGMENT_INSET_DP)
        setPadding(inset, inset, inset, inset)
        val height = dp(PickerCardBoard.Chrome.SEGMENT_MIN_HEIGHT_DP)
        addView(runningChoice, LayoutParams(0, height, 1f))
        addView(allChoice, LayoutParams(0, height, 1f).apply {
            marginStart = inset
        })
    }
    private val tiles = PickerCardTiles(context)
    private val message = TextView(context).apply {
        setTextColor(DesignTokens.Text.PRIMARY)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, PickerCardBoard.Chrome.TITLE_SP.toFloat())
        typeface = Typeface.create(Typeface.DEFAULT, 600, false)
        gravity = Gravity.CENTER_HORIZONTAL
    }
    private val detail = TextView(context).apply {
        setTextColor(DesignTokens.Text.SECONDARY)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, PickerCardBoard.Chrome.DETAIL_SP.toFloat())
        typeface = Typeface.create(Typeface.DEFAULT, 500, false)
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
            // C6 segmented, neutral: bg.control track, radius.sm. Brand stays off the tabs.
            background = segmentDrawable(DesignTokens.Bg.CONTROL)
            val inset = dp(PickerCardBoard.Chrome.SEGMENT_INSET_DP)
            setPadding(inset, inset, inset, inset)
            val segmentHeight = dp(PickerCardBoard.Chrome.SEGMENT_MIN_HEIGHT_DP)
            addView(windowsButton, LayoutParams(0, segmentHeight, 1f))
            addView(appsButton, LayoutParams(0, segmentHeight, 1f).apply {
                marginStart = inset
            })
        }
        val actionHeight = dp(PickerCardBoard.Chrome.ACTION_MIN_DP)
        val headerGap = dp(PickerCardBoard.Chrome.HEADER_GAP_DP)
        val header = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            addView(track, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
            addView(cancelButton, LayoutParams(LayoutParams.WRAP_CONTENT, actionHeight).apply {
                marginStart = headerGap
            })
            addView(refreshButton, LayoutParams(LayoutParams.WRAP_CONTENT, actionHeight).apply {
                marginStart = headerGap
            })
        }
        addView(header, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        addView(message, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(DesignTokens.Space.SM_DP)
        })
        addView(detail, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        addView(emptyRefresh, LayoutParams(LayoutParams.WRAP_CONTENT, actionHeight).apply {
            gravity = Gravity.CENTER_HORIZONTAL
            topMargin = dp(DesignTokens.Space.SM_DP)
        })
        addView(catalogRow, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(DesignTokens.Space.SM_DP)
        })
        addView(tiles, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(DesignTokens.Space.SM_DP)
        })
        paintSelection()
        applyHeaderActions()
    }

    /** The dialog does not pass this. Call it when a host already knows the inline flag. */
    internal fun setInline(inline: Boolean) {
        inlineOverride = inline
        applyHeaderActions()
    }

    internal fun setOnCancel(action: () -> Unit) {
        onCancel = action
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
        catalogChoice: Boolean = false,
    ) {
        input = next
        cards = shots
        onChoose = choose
        onRefresh = refresh
        onCatalog = catalog
        this.catalogChoice = catalogChoice
        if (next.phase == WindowPicker.Phase.READY) {
            if (next.installed) installedChoices = next.choices else runningChoices = next.choices
        }
        if (next.offer != catalogOffer) {
            catalogOffer = next.offer
            catalogAll = next.installed
        }
        val wanted = wantedApps
        segment = when {
            wanted == null -> if (next.installed) PickerCardBoard.Segment.APPS else PickerCardBoard.Segment.WINDOWS
            next.installed == wanted -> {
                wantedApps = null
                if (next.installed) PickerCardBoard.Segment.APPS else PickerCardBoard.Segment.WINDOWS
            }
            else -> if (wanted) PickerCardBoard.Segment.APPS else PickerCardBoard.Segment.WINDOWS
        }
        val arranged = if (catalogChoice) {
            val side = if (segment == PickerCardBoard.Segment.WINDOWS || !catalogAll) runningChoices else installedChoices
            next.copy(choices = side)
        } else {
            next
        }
        var board = PickerCardBoard.arrange(segment, arranged)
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
        val choice = catalogChoice && !windows
        message.text = board.emptyTitle
        message.visibility = if (board.emptyTitle.isNullOrEmpty()) GONE else VISIBLE
        detail.text = board.emptyDetail
        detail.visibility = if (board.emptyDetail.isNullOrEmpty()) GONE else VISIBLE
        emptyRefresh.visibility = detail.visibility
        catalogRow.visibility = if (choice) VISIBLE else GONE
        styleSegment(runningChoice, !catalogAll)
        styleSegment(allChoice, catalogAll)
        tiles.show(
            if (windows) board.windows else emptyList(),
            if (windows || (choice && catalogAll)) emptyList() else board.openNow,
            if (windows || (choice && !catalogAll)) emptyList() else board.allApps,
            cards,
            offer,
            onChoose,
            appsMode = !windows,
            showOpen = !choice || !catalogAll,
            showInstalled = !choice || catalogAll,
            refresh = { onRefresh(true) },
        )
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        applyHeaderActions()
        schedule()
    }

    private fun paintSelection() {
        val windows = segment == PickerCardBoard.Segment.WINDOWS
        styleSegment(windowsButton, windows)
        styleSegment(appsButton, !windows)
    }

    private fun styleSegment(button: Button, selected: Boolean) {
        button.isSelected = selected
        button.isAllCaps = false
        button.stateListAnimator = null
        button.backgroundTintList = null
        button.minHeight = dp(PickerCardBoard.Chrome.SEGMENT_MIN_HEIGHT_DP)
        button.minimumHeight = button.minHeight
        button.setTextSize(TypedValue.COMPLEX_UNIT_SP, PickerCardBoard.Chrome.TITLE_SP.toFloat())
        button.typeface = Typeface.create(Typeface.DEFAULT, if (selected) 600 else DesignTokens.TypeRole.CALLOUT_WEIGHT, false)
        button.setTextColor(if (selected) DesignTokens.Text.PRIMARY else DesignTokens.Text.SECONDARY)
        button.background = segmentDrawable(if (selected) DesignTokens.Bg.CONTROL_OPEN else Color.TRANSPARENT)
        button.setPadding(dp(DesignTokens.Space.SM_DP), 0, dp(DesignTokens.Space.SM_DP), 0)
    }

    private fun applyHeaderActions() {
        cancelButton.visibility = if (PickerCardBoard.showsCancel(inlineNow())) VISIBLE else GONE
    }

    private fun inlineNow(): Boolean {
        inlineOverride?.let { return it }
        val activity = generateSequence(context) { (it as? ContextWrapper)?.baseContext }
            .filterIsInstance<Activity>()
            .firstOrNull()
        return PickerCardBoard.hostedInline(windowToken, activity?.window?.decorView?.windowToken)
    }

    private fun segmentDrawable(fill: Int): GradientDrawable = GradientDrawable().apply {
        shape = GradientDrawable.RECTANGLE
        cornerRadius = dp(DesignTokens.Radius.SM_DP).toFloat()
        setColor(fill)
    }

    private fun segmentButton(label: String) = Button(context).apply {
        text = label
        contentDescription = label
        tag = "segment:$label"
        isAllCaps = false
        setOnClickListener {
            val apps = label == PickerCardBoard.APPS
            val current = input ?: return@setOnClickListener
            val selected = if (apps) PickerCardBoard.Segment.APPS else PickerCardBoard.Segment.WINDOWS
            if (segment == selected) return@setOnClickListener
            wantedApps = apps
            if (catalogChoice) {
                if (!apps && current.installed) onCatalog(false)
            } else if (current.supportsAllApps && current.installed != apps) {
                onCatalog(apps)
            }
            render(current, cards, onChoose, onRefresh, onCatalog, catalogChoice)
        }
    }

    private fun catalogButton(label: String, token: String, all: Boolean) = Button(context).apply {
        text = label
        contentDescription = label
        tag = token
        isAllCaps = false
        setOnClickListener {
            val current = input ?: return@setOnClickListener
            if (!catalogChoice || segment != PickerCardBoard.Segment.APPS || catalogAll == all) return@setOnClickListener
            catalogAll = all
            if (current.supportsAllApps && current.installed != all) onCatalog(all)
            render(current, cards, onChoose, onRefresh, onCatalog, catalogChoice)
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
    private val openEmpty = note(context, PickerCardBoard.EMPTY_OPEN_NOW)
    private val allHeader = heading(context, PickerCardBoard.ALL_APPS)
    private val allApps = CardWrap(context)
    private val allEmpty = note(context, PickerCardBoard.EMPTY_APPS)
    private val allRefresh = pickerTextAction(context, PickerCardBoard.REFRESH).apply {
        visibility = GONE
    }

    init {
        orientation = VERTICAL
        addView(windows)
        addView(openHeader)
        addView(openNow)
        addView(openEmpty)
        addView(allHeader)
        addView(allApps)
        addView(allEmpty)
        addView(allRefresh, LayoutParams(
            LayoutParams.WRAP_CONTENT,
            GalaxyChrome.dp(context, PickerCardBoard.Chrome.ACTION_MIN_DP),
        ).apply { topMargin = GalaxyChrome.dp(context, DesignTokens.Space.SM_DP) })
    }

    fun show(
        windowItems: List<PickerCardBoard.Item>,
        openItems: List<PickerCardBoard.Item>,
        appItems: List<PickerCardBoard.Item>,
        cards: Map<String, PickerPreviews.Card>,
        offer: String?,
        onChoose: (String) -> Unit,
        appsMode: Boolean,
        showOpen: Boolean = true,
        showInstalled: Boolean = true,
        refresh: () -> Unit = {},
    ) {
        windows.visibility = if (windowItems.isNotEmpty()) VISIBLE else GONE
        windows.bind(windowItems, cards, offer, onChoose, compactRows = false)
        val open = appsMode && showOpen
        val installed = appsMode && showInstalled
        openHeader.visibility = if (open) VISIBLE else GONE
        openNow.visibility = if (openItems.isNotEmpty()) VISIBLE else GONE
        openNow.bind(openItems, cards, offer, onChoose, compactRows = true)
        openEmpty.visibility = if (open && openItems.isEmpty()) VISIBLE else GONE
        allHeader.visibility = if (installed) VISIBLE else GONE
        allApps.visibility = if (appItems.isNotEmpty()) VISIBLE else GONE
        allApps.bind(appItems, cards, offer, onChoose, compactRows = true)
        val appsEmpty = installed && appItems.isEmpty()
        allEmpty.visibility = if (appsEmpty) VISIBLE else GONE
        allRefresh.visibility = if (appsEmpty) VISIBLE else GONE
        allRefresh.setOnClickListener { refresh() }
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
        setTextColor(DesignTokens.Text.SECONDARY)
        GalaxyType.FOOTNOTE.style(this)
        isAccessibilityHeading = true
        visibility = GONE
        val pad = (4 * resources.displayMetrics.density).roundToInt()
        setPadding(0, pad * 2, 0, pad)
    }

    private fun note(context: Context, label: String) = TextView(context).apply {
        text = label
        setTextColor(DesignTokens.Text.SECONDARY)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, PickerCardBoard.Chrome.DETAIL_SP.toFloat())
        typeface = Typeface.create(Typeface.DEFAULT, 500, false)
        visibility = GONE
    }
}

private fun pickerTextAction(context: Context, label: String) = Button(context).apply {
    text = label
    contentDescription = label
    isAllCaps = false
    stateListAnimator = null
    backgroundTintList = null
    setBackgroundColor(Color.TRANSPARENT)
    val min = GalaxyChrome.dp(context, PickerCardBoard.Chrome.ACTION_MIN_DP)
    minimumWidth = min
    minimumHeight = min
    minWidth = min
    minHeight = min
    setTextSize(TypedValue.COMPLEX_UNIT_SP, PickerCardBoard.Chrome.DETAIL_SP.toFloat())
    typeface = Typeface.create(Typeface.DEFAULT, 600, false)
    setTextColor(DesignTokens.Text.PRIMARY)
}

private class CardWrap(context: Context) : ViewGroup(context) {
    private var items: List<PickerCardBoard.Item> = emptyList()
    private var cards: Map<String, PickerPreviews.Card> = emptyMap()
    private var offer: String? = null
    private var onChoose: (String) -> Unit = {}
    private var compactRows = false

    fun bind(
        next: List<PickerCardBoard.Item>,
        shots: Map<String, PickerPreviews.Card>,
        token: String?,
        choose: (String) -> Unit,
        compactRows: Boolean,
    ) {
        items = next
        cards = shots
        offer = token
        onChoose = choose
        this.compactRows = compactRows
        rebuild()
    }

    fun updateShots(shots: Map<String, PickerPreviews.Card>) {
        cards = shots
        for (index in 0 until childCount) {
            (getChildAt(index) as? ThumbCard)?.applyShot(cards)
        }
        requestLayout()
    }

    private fun rebuild() {
        val keep = ArrayList<ThumbCard>(childCount)
        for (index in 0 until childCount) {
            (getChildAt(index) as? ThumbCard)?.let(keep::add)
        }
        removeAllViews()
        for ((position, item) in items.withIndex()) {
            val view = keep.firstOrNull { it.itemId == item.id }?.also { keep.remove(it) } ?: ThumbCard(context)
            val shot = if (compactRows) null else cards[item.id]
            view.bind(item, shot, offer, onChoose, compactRows)
            addView(view, position)
        }
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec).coerceAtLeast(0)
        val columns = columnsFor(width)
        val gap = dp(PickerCardBoard.Chrome.GRID_GAP_DP)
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
        val columns = columnsFor(width)
        val gap = dp(PickerCardBoard.Chrome.GRID_GAP_DP)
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

    private fun columnsFor(widthPx: Int): Int {
        val dp = widthDp(widthPx)
        val count = when {
            usesCards() -> PickerCardBoard.columnCount(dp)
            compactRows -> PickerCardBoard.compactRowColumns(dp)
            else -> PickerCardBoard.rowColumns(dp)
        }
        return count.coerceAtLeast(1)
    }

    private fun usesCards(): Boolean {
        if (compactRows) return false
        for (index in 0 until childCount) {
            if ((getChildAt(index) as? ThumbCard)?.hasThumbnail == true) return true
        }
        return false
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
    var hasThumbnail: Boolean = false
        private set
    private var title = ""
    private var subtitle = ""
    private var placeholder = ""
    private var marker: String? = null
    /** Gray C7 count badge on an app row ("3 windows"); its word replaces the matching subtitle. */
    private var countBadge: String? = null
    private var compactRows = false
    private var bitmap: Bitmap? = null
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = DesignTokens.Bg.SURFACE }
    private val cardFill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = DesignTokens.Bg.SURFACE }
    /** C15 thumbnail outline: border.secondary at rest, a border.focus ring while selected. */
    private val cardStroke = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = dp(PickerCardBoard.Chrome.CARD_STROKE_DP).toFloat()
        color = DesignTokens.Border.SECONDARY
    }
    private val plateFill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = DesignTokens.Bg.BRAND_SUBTLE }
    private val well = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = DesignTokens.Bg.CONTROL }
    private val badgeSwatch = AppShareTone.GRAY.badge
    private val badgeFill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = badgeSwatch.fill }
    private val badgeStroke = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = dp(DesignTokens.Layout.HAIRLINE_DP).toFloat()
        color = badgeSwatch.border
    }
    private val badgeText = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        color = badgeSwatch.label
        textSize = sp(DesignTokens.TypeRole.CAPTION_SP.toFloat())
        typeface = Typeface.create(Typeface.DEFAULT, 500, false)
    }
    private val cardTitle = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        color = DesignTokens.Text.PRIMARY
        textSize = sp(PickerCardBoard.Chrome.TITLE_SP.toFloat())
        typeface = Typeface.create(Typeface.DEFAULT, 600, false)
    }
    private val cardDetail = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        color = DesignTokens.Text.SECONDARY
        textSize = sp(PickerCardBoard.Chrome.DETAIL_SP.toFloat())
        typeface = Typeface.create(Typeface.DEFAULT, 500, false)
    }
    /** App row title in the headline role. */
    private val titlePaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        color = DesignTokens.Text.PRIMARY
        textSize = sp(DesignTokens.TypeRole.HEADLINE_SP.toFloat())
        typeface = Typeface.create(Typeface.DEFAULT, DesignTokens.TypeRole.HEADLINE_WEIGHT, false)
    }
    private val subPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        color = DesignTokens.Text.SECONDARY
        textSize = sp(12f)
    }
    private val markPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        color = DesignTokens.Text.PRIMARY
        textSize = sp(18f)
        textAlign = Paint.Align.CENTER
    }
    private val rect = RectF()
    private val path = Path()

    fun bind(
        item: PickerCardBoard.Item,
        shot: PickerPreviews.Card?,
        offer: String?,
        onChoose: (String) -> Unit,
        compactRows: Boolean,
    ) {
        itemId = item.id
        title = item.title
        subtitle = item.subtitle
        marker = item.marker
        countBadge = item.subtitle.takeIf { compactRows && item.windowCount > 1 && it.isNotEmpty() }
        this.compactRows = compactRows
        contentDescription = item.spoken
        isClickable = offer != null
        // Same contract as a list row: focus can survive a fold, and a touch-mode tap still activates.
        isFocusable = offer != null
        isFocusableInTouchMode = false
        tag = "card:${item.id}"
        minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
        setOnClickListener(if (offer == null) null else OnClickListener { onChoose(item.id) })
        if (compactRows) {
            bitmap = null
        } else {
            val decoded = shot?.jpeg?.let(::decode)
            when {
                decoded != null -> bitmap = decoded
                shot == null || shot.loading -> Unit
                else -> bitmap = null
            }
        }
        placeholder = if (!compactRows && shot?.loading == true && bitmap == null) "Loading preview" else item.placeholder
        refreshThumbnail()
        invalidate()
    }

    fun applyShot(cards: Map<String, PickerPreviews.Card>) {
        if (compactRows) return
        val id = itemId ?: return
        val shot = cards[id] ?: return
        val decoded = shot.jpeg?.let(::decode)
        if (decoded != null) bitmap = decoded
        if (shot.loading && bitmap == null) placeholder = "Loading preview"
        refreshThumbnail()
        requestLayout()
        invalidate()
    }

    private fun refreshThumbnail() {
        hasThumbnail = !compactRows && bitmap != null
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec).coerceAtLeast(dp(1))
        if (!hasThumbnail) {
            // The headline row grows with the font size rather than clipping its two lines.
            val sub = if (subtitle.isEmpty() || countBadge != null) 0f else dp(2) + subPaint.descent() - subPaint.ascent()
            val block = (titlePaint.descent() - titlePaint.ascent() + sub).roundToInt() + dp(DesignTokens.Space.SM_DP)
            setMeasuredDimension(width, maxOf(dp(PickerCardBoard.Chrome.COMPACT_ROW_DP), block))
            return
        }
        val pad = dp(PickerCardBoard.Chrome.CARD_PADDING_DP)
        val inner = (width - pad * 2).coerceAtLeast(dp(1))
        val image = (inner.toFloat() * PickerCardBoard.Chrome.THUMB_HEIGHT / PickerCardBoard.Chrome.THUMB_WIDTH).roundToInt()
        val gap = dp(6)
        val text = (cardTitle.descent() - cardTitle.ascent() + gap + cardDetail.descent() - cardDetail.ascent()).roundToInt()
        setMeasuredDimension(width, pad + image + gap + text + pad)
    }

    override fun onDraw(canvas: Canvas) {
        if (!hasThumbnail) {
            drawRow(canvas)
            return
        }
        val selected = isFocused || isSelected
        val radius = dp(PickerCardBoard.Chrome.CARD_RADIUS_DP).toFloat()
        rect.set(0f, 0f, width.toFloat(), height.toFloat())
        canvas.drawRoundRect(rect, radius, radius, cardFill)
        val inset = dp(PickerCardBoard.Chrome.CARD_PADDING_DP).toFloat()
        val imageHeight = (width - inset * 2f) * PickerCardBoard.Chrome.THUMB_HEIGHT / PickerCardBoard.Chrome.THUMB_WIDTH
        val imageBottom = inset + imageHeight
        if (selected) {
            // Brand caption plate under the thumbnail, inside the card's padding.
            val plateTop = imageBottom + dp(2)
            rect.set(inset / 2f, plateTop, width - inset / 2f, height - inset / 2f)
            val plateRadius = dp(DesignTokens.Radius.SM_DP).toFloat()
            canvas.drawRoundRect(rect, plateRadius, plateRadius, plateFill)
        }
        cardStroke.strokeWidth = dp(
            if (selected) DesignTokens.Component.Focus.RING_DP else PickerCardBoard.Chrome.CARD_STROKE_DP,
        ).toFloat()
        cardStroke.color = if (selected) DesignTokens.Border.FOCUS else DesignTokens.Border.SECONDARY
        val halfStroke = cardStroke.strokeWidth / 2f
        rect.set(halfStroke, halfStroke, width - halfStroke, height - halfStroke)
        canvas.drawRoundRect(rect, radius - halfStroke, radius - halfStroke, cardStroke)
        rect.set(inset, inset, width - inset, imageBottom)
        val thumbRadius = dp(PickerCardBoard.Chrome.THUMB_RADIUS_DP).toFloat()
        path.reset()
        path.addRoundRect(rect, thumbRadius, thumbRadius, Path.Direction.CW)
        val checkpoint = canvas.save()
        canvas.clipPath(path)
        canvas.drawRect(rect, well)
        val picture = bitmap
        if (picture != null) canvas.drawBitmap(picture, null, rect, null)
        canvas.restoreToCount(checkpoint)
        var baseline = imageBottom + dp(6) - cardTitle.ascent()
        val reserve = markerWidth()
        cardTitle.color = if (selected) DesignTokens.Text.BRAND else DesignTokens.Text.PRIMARY
        drawLine(canvas, title, inset, baseline, cardTitle, reserve)
        marker?.let { drawMarker(canvas, it, baseline + (cardTitle.ascent() + cardTitle.descent()) / 2f) }
        baseline += cardTitle.descent() + dp(4) - cardDetail.ascent()
        drawLine(canvas, subtitle, inset, baseline, cardDetail, 0f)
    }

    private fun drawRow(canvas: Canvas) {
        val radius = dp(12).toFloat()
        rect.set(0f, 0f, width.toFloat(), height.toFloat())
        canvas.drawRoundRect(rect, radius, radius, fill)
        val inset = dp(10).toFloat()
        val circle = dp(28).toFloat()
        val cy = height / 2f
        rect.set(inset, cy - circle / 2f, inset + circle, cy + circle / 2f)
        canvas.drawOval(rect, well)
        val mark = placeholder.ifEmpty { "App" }.take(1)
        canvas.drawText(
            mark, rect.centerX(),
            rect.centerY() - (markPaint.ascent() + markPaint.descent()) / 2f, markPaint,
        )
        val reserve = markerWidth()
        val textLeft = inset + circle + dp(10)
        val max = (width - textLeft - inset - reserve).coerceAtLeast(0f)
        val titleShown = TextUtils.ellipsize(title, titlePaint, max, TextUtils.TruncateAt.END).toString()
        val subShown = TextUtils.ellipsize(subtitle, subPaint, max, TextUtils.TruncateAt.END).toString()
        val gap = dp(2).toFloat()
        val titleHeight = titlePaint.descent() - titlePaint.ascent()
        val subHeight = if (subtitle.isEmpty() || countBadge != null) 0f else subPaint.descent() - subPaint.ascent()
        val block = titleHeight + if (subHeight == 0f) 0f else gap + subHeight
        val titleBaseline = cy - block / 2f - titlePaint.ascent()
        canvas.drawText(titleShown, textLeft, titleBaseline, titlePaint)
        if (subHeight > 0f) {
            val subBaseline = titleBaseline + titlePaint.descent() + gap - subPaint.ascent()
            canvas.drawText(subShown, textLeft, subBaseline, subPaint)
        }
        (marker ?: countBadge)?.let { drawMarker(canvas, it, cy) }
    }

    override fun onFocusChanged(gainFocus: Boolean, direction: Int, previouslyFocusedRect: android.graphics.Rect?) {
        super.onFocusChanged(gainFocus, direction, previouslyFocusedRect)
        invalidate()
    }

    override fun setSelected(selected: Boolean) {
        super.setSelected(selected)
        invalidate()
    }

    private fun markerWidth(): Float {
        val text = marker ?: countBadge ?: return 0f
        return badgeWidth(text) + dp(DesignTokens.Space.SM_DP)
    }

    private fun badgeWidth(text: String): Float =
        badgeText.measureText(text) + 2 * dp(DesignTokens.Component.Badge.PAD_X_DP)

    /** A gray C7 pill (Minimized, Hidden, a window count) that always carries its word, centred on [centerY]. */
    private fun drawMarker(canvas: Canvas, text: String, centerY: Float) {
        if (text.isEmpty()) return
        val w = badgeWidth(text)
        val h = dp(DesignTokens.Component.Badge.SM_DP).toFloat()
        val right = width - dp(DesignTokens.Space.SM_DP).toFloat()
        rect.set(right - w, centerY - h / 2f, right, centerY + h / 2f)
        canvas.drawRoundRect(rect, h / 2f, h / 2f, badgeFill)
        val half = badgeStroke.strokeWidth / 2f
        rect.inset(half, half)
        canvas.drawRoundRect(rect, h / 2f - half, h / 2f - half, badgeStroke)
        val baseline = centerY - (badgeText.ascent() + badgeText.descent()) / 2f
        canvas.drawText(text, right - w + dp(DesignTokens.Component.Badge.PAD_X_DP), baseline, badgeText)
    }

    private fun drawLine(
        canvas: Canvas,
        text: String,
        x: Float,
        baseline: Float,
        paint: TextPaint,
        reserve: Float,
    ) {
        val max = (width - 2 * dp(DesignTokens.Space.SM_DP) - reserve).coerceAtLeast(0f)
        val shown = TextUtils.ellipsize(text, paint, max, TextUtils.TruncateAt.END).toString()
        canvas.drawText(shown, x, baseline, paint)
    }

    private fun decode(bytes: ByteArray): Bitmap? {
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
        val cap = PickerCardBoard.THUMBNAIL_LONG_SIDE
        if (options.outWidth !in 1..cap || options.outHeight !in 1..cap) return null
        options.inJustDecodeBounds = false
        options.inPreferredConfig = Bitmap.Config.RGB_565
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).roundToInt().coerceAtLeast(1)

    private fun sp(value: Float) = TypedValue.applyDimension(
        TypedValue.COMPLEX_UNIT_SP, value, resources.displayMetrics,
    )
}
