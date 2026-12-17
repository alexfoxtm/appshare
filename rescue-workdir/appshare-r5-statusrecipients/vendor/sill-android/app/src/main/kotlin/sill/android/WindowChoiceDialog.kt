package sill.android

import android.app.Activity
import android.app.AlertDialog
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.graphics.drawable.StateListDrawable
import android.os.SystemClock
import android.text.Editable
import android.text.InputType
import android.text.TextUtils
import android.text.TextWatcher
import android.util.TypedValue
import android.os.Build
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.ViewOutlineProvider
import android.view.ViewTreeObserver
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.window.OnBackInvokedDispatcher
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.RadioButton
import android.widget.RadioGroup
import android.widget.ScrollView
import android.widget.TextView
import sill.protocol.DesignTokens
import sill.protocol.PickerArrangement
import sill.protocol.PickerPreviews
import sill.protocol.RecentSharedApp
import sill.protocol.Surfaces
import sill.protocol.WindowPicker

private const val PICKER_MAX_WIDTH_DP = 960 + 2 * DesignTokens.Layout.GUTTER_DP
/** C6: the selected segment reads semibold; the others keep the callout weight. */
private const val SEGMENT_SELECTED_WEIGHT = 600
private const val SEGMENT_WEIGHT = DesignTokens.TypeRole.CALLOUT_WEIGHT
private const val APP_SCROLL = "apps"
private const val WINDOW_SCROLL = "windows"
/** Decor tag for the non-inline picker: a full-screen sheet, not a card dialog. */
internal const val PICKER_FULL_SCREEN_SHEET = "picker-fullscreen-sheet"

/**
 * Native app list for a paired Mac. Opening it asks for the list; a row chooses that app.
 * One window chooses directly. Several windows show those exact titles. There is no approval step.
 * The Mac's opaque id never appears on screen.
 *
 * A host that advertised `allApps:1` shows Running and All Apps on a compact pane, either inline
 * under the session header or in a full-screen sheet over black with Cancel. A pane at least
 * 600×480 dp mounts the card grid's Apps | Windows segment instead of that list. An older host
 * keeps the sheet only.
 */
internal class WindowChoiceDialog(
    private val activity: Activity,
    private val dialogWorkspace: () -> android.graphics.Rect?,
) {
    private var dialog: AlertDialog? = null
    private var inlineHost: FrameLayout? = null
    private var inline = false
    private var galleryOnly = false
    var onMirrorFocus: ((String, String) -> Unit)? = null
    private var phase: WindowPicker.Phase? = null
    private var rows: List<WindowPicker.Choice> = emptyList()
    private var page = 0
    private var pageCount = 1
    private var requestedPage: Int? = null
    /** Next page already asked for this offer. A second present must not ask again before it arrives. */
    private var walkedTo: Pair<String, Int>? = null
    private var drill: String? = null
    private var appFilter: String? = null
    private var filterRail: HorizontalScrollView? = null
    private var offer: String? = null
    private var choose: (String, String) -> Unit = { _, _ -> }
    private var request: () -> Unit = {}
    private var requestPreviews: () -> Unit = {}
    private var onPage: (Int, String) -> Unit = { _, _ -> }
    private var note: String? = null
    private var recentBundleID: String? = null
    private var favoriteApps: Set<String> = emptySet()
    private var favoritesEnabled = false
    private var favoritesChanged = false
    private var toggleFavorite: (String, String) -> Unit = { _, _ -> }

    fun setFavorites(ids: Set<String>, enabled: Boolean, onToggle: (String, String) -> Unit) {
        favoritesChanged = favoritesChanged || favoriteApps != ids || favoritesEnabled != enabled
        favoriteApps = ids
        favoritesEnabled = enabled
        toggleFavorite = onToggle
    }
    private var supportsReopenLast = false
    private var installed = false
    private var supportsAllApps = false
    private var supportsSearch = false
    private var echoedQuery = ""
    /** The query last written into the field. A layout pass must not replace a draft. */
    private var appliedEcho = ""
    private var draftQuery = ""
    private var searching = false
    private var searchFailure: String? = null
    private var onCatalog: (Boolean) -> Unit = {}
    private var onQuery: (String) -> Unit = {}
    private var onCancel: () -> Unit = {}
    private var queryField: EditText? = null
    private var clearSearch: ImageButton? = null
    private var searchButton: ImageButton? = null
    private var searchRow: LinearLayout? = null
    private var dialogContainer: FrameLayout? = null
    private var chooserColumn: LinearLayout? = null
    private var chooserScroll: ScrollView? = null
    private var tabsHost: FrameLayout? = null
    private var searchHost: FrameLayout? = null
    private var listHost: FrameLayout? = null
    private val cards = mutableListOf<PickerCard>()
    private var viewportFitsTwoColumns = false
    /** Measured pane is at least 600×480 dp. That pane mounts the card grid, not the legacy two-pane list. */
    private var levelsBeside = false
    /** Height the pane offers before the dialog shrinks to its content. */
    private var offeredHeightPx = 0
    /** Item identity and viewport offset of the first visible app or window. Survives publishList replacing the rows. */
    private sealed class ScrollAnchor {
        data object Top : ScrollAnchor()
        data class Row(val tag: String, val offsetInViewport: Int) : ScrollAnchor()
    }
    /** Stable identity for focusable picker controls across fold and reflow rebuilds. */
    private data class FocusKey(val id: String)
    private data class SavedFocus(
        val view: View,
        val key: FocusKey?,
        val touchFocusable: Boolean,
        val wasVisible: Boolean,
        val fallbackWindowId: String? = null,
    )
    private var appAnchor: ScrollAnchor? = null
    private var windowAnchor: ScrollAnchor? = null
    private var anchorsCapturedForTransition = false
    private var pendingAppRestore = false
    private var pendingWindowRestore = false
    private var keepFocusedVisible = false
    private var revealWindowTop = false
    private var besideSplit: LinearLayout? = null
    private var previewCards: Map<String, PickerPreviews.Card>? = null
    private var previewAvailable = false
    private var previewBlock: LinearLayout? = null
    private var previewRail: PickerPreviewRail? = null
    private var pickerCardGrid: PickerCardGrid? = null

    fun updatePreviewCards(offer: String, cards: Map<String, PickerPreviews.Card>) {
        if (this.offer != offer || previewCards == null) return
        if (previewCards == cards) return
        previewCards = cards
        pickerCardGrid?.updateShots(cards)
        val block = previewBlock ?: return
        fillPreviewBlock(block, offer)
        if (!inline) {
            dialog?.takeIf { it.isShowing }?.let(::positionDialog)
        }
    }

    fun clearPreviews() {
        previewBlock?.let { (it.parent as? ViewGroup)?.removeView(it) }
        previewBlock = null
        previewRail = null
        previewCards = null
    }

    private val bodyTextScale: Float
        get() = activity.resources.displayMetrics.let { metrics ->
            (TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, 16f, metrics) / (16f * metrics.density))
                .coerceAtLeast(1f)
        }

    fun show(
        phase: WindowPicker.Phase,
        choices: List<WindowPicker.Choice>,
        page: Int,
        pageCount: Int,
        requestedPage: Int?,
        offer: String?,
        note: String?,
        onChoose: (String, String) -> Unit,
        onRequest: () -> Unit,
        onPage: (Int, String) -> Unit,
        onCancel: () -> Unit,
        recentBundleID: String? = null,
        supportsReopenLast: Boolean = false,
        installed: Boolean = false,
        supportsAllApps: Boolean = false,
        onCatalog: (Boolean) -> Unit = {},
        supportsSearch: Boolean = false,
        query: String = "",
        searching: Boolean = false,
        searchFailure: String? = null,
        onQuery: (String) -> Unit = {},
        previewCards: Map<String, PickerPreviews.Card>? = null,
        previewAvailable: Boolean = false,
        onPreview: () -> Unit = {},
        galleryOnly: Boolean = false,
    ) {
        bind(inline = false, host = null, phase, choices, page, pageCount, requestedPage, offer, note,
            onChoose, onRequest, onPage, onCancel, recentBundleID, supportsReopenLast, installed,
            supportsAllApps, onCatalog, supportsSearch, query, searching, searchFailure, onQuery, previewCards,
            previewAvailable, onPreview, galleryOnly)
    }

    /** The same list, directly under the session header. No dialog and no Cancel. */
    fun showInline(
        host: FrameLayout,
        phase: WindowPicker.Phase,
        choices: List<WindowPicker.Choice>,
        page: Int,
        pageCount: Int,
        requestedPage: Int?,
        offer: String?,
        note: String?,
        onChoose: (String, String) -> Unit,
        onRequest: () -> Unit,
        onPage: (Int, String) -> Unit,
        recentBundleID: String? = null,
        supportsReopenLast: Boolean = false,
        installed: Boolean = false,
        supportsAllApps: Boolean = false,
        onCatalog: (Boolean) -> Unit = {},
        supportsSearch: Boolean = false,
        query: String = "",
        searching: Boolean = false,
        searchFailure: String? = null,
        onQuery: (String) -> Unit = {},
        previewCards: Map<String, PickerPreviews.Card>? = null,
        previewAvailable: Boolean = false,
        onPreview: () -> Unit = {},
    ) {
        bind(inline = true, host = host, phase, choices, page, pageCount, requestedPage, offer, note,
            onChoose, onRequest, onPage, onCancel = {}, recentBundleID, supportsReopenLast, installed,
            supportsAllApps, onCatalog, supportsSearch, query, searching, searchFailure, onQuery, previewCards,
            previewAvailable, onPreview, galleryOnly = false)
    }

    /** The search field has focus, so a hardware key belongs to it rather than the shared Mac. */
    fun searchFocused(): Boolean = queryField?.isFocused == true

    /**
     * System Back pops the window list before it closes the dialog.
     * Inline drill-in and the beside layout both clear the selection first.
     * A modal that is already one column cancels, which is the drill-in Back.
     */
    fun navigateBack(): Boolean {
        val inlineBack = inline && inlineHost?.isShown == true && drill != null
        val besideBack = !inline && levelsBeside && drill != null && dialog?.isShowing == true
        if (!inlineBack && !besideBack) return false
        drill = null
        present()
        return true
    }

    fun clearInline() {
        if (!inline) return
        inlineHost?.removeAllViews()
        inline = false
        inlineHost = null
    }

    fun dismiss() {
        dismissView()
        inlineHost?.removeAllViews()
        pickerCardGrid?.stopRefresh()
        pickerCardGrid = null
        clearPreviews()
        inline = false
        galleryOnly = false
        inlineHost = null
        phase = null
        rows = emptyList()
        page = 0
        pageCount = 1
        requestedPage = null
        walkedTo = null
        offer = null
        note = null
        recentBundleID = null
        supportsReopenLast = false
        installed = false
        supportsAllApps = false
        supportsSearch = false
        echoedQuery = ""
        appliedEcho = ""
        draftQuery = ""
        searching = false
        searchFailure = null
        drill = null
        appFilter = null
        filterRail = null
        queryField = null
        clearSearch = null
        searchButton = null
        searchRow = null
        dialogContainer = null
        chooserColumn = null
        chooserScroll = null
        tabsHost = null
        searchHost = null
        listHost = null
        cards.clear()
        viewportFitsTwoColumns = false
        levelsBeside = false
        offeredHeightPx = 0
        appAnchor = null
        windowAnchor = null
        anchorsCapturedForTransition = false
        pendingAppRestore = false
        pendingWindowRestore = false
        keepFocusedVisible = false
        revealWindowTop = false
        besideSplit = null
        choose = { _, _ -> }
        request = {}
        requestPreviews = {}
        onPage = { _, _ -> }
        onCatalog = {}
        onQuery = {}
        onCancel = {}
    }

    private fun bind(
        inline: Boolean,
        host: FrameLayout?,
        phase: WindowPicker.Phase,
        choices: List<WindowPicker.Choice>,
        page: Int,
        pageCount: Int,
        requestedPage: Int?,
        offer: String?,
        note: String?,
        onChoose: (String, String) -> Unit,
        onRequest: () -> Unit,
        onPage: (Int, String) -> Unit,
        onCancel: () -> Unit,
        recentBundleID: String?,
        supportsReopenLast: Boolean,
        installed: Boolean,
        supportsAllApps: Boolean,
        onCatalog: (Boolean) -> Unit,
        supportsSearch: Boolean,
        query: String,
        searching: Boolean,
        searchFailure: String?,
        onQuery: (String) -> Unit,
        previewCards: Map<String, PickerPreviews.Card>?,
        previewAvailable: Boolean,
        onPreview: () -> Unit,
        galleryOnly: Boolean,
    ) {
        if (activity.isFinishing || activity.isDestroyed) return
        choose = onChoose
        request = onRequest
        requestPreviews = onPreview
        this.onPage = onPage
        this.onCancel = onCancel
        this.onCatalog = onCatalog
        this.onQuery = onQuery
        val next = choices.filter { choice ->
            when (choice.kind) {
                WindowPicker.REOPEN_KIND -> supportsReopenLast && !installed
                WindowPicker.INSTALLED_KIND -> installed && supportsAllApps
                else -> true
            }
        }
        val pinnedRecent = if (installed) null else recentBundleID
        val reopen = supportsReopenLast && !installed
        if (this.installed != installed) {
            drill = null
            draftQuery = ""
        }
        if (this.offer != offer || this.installed != installed ||
            this.page != page || this.galleryOnly != galleryOnly) {
            appFilter = null
        }
        val same = !favoritesChanged && this.inline == inline && this.galleryOnly == galleryOnly && this.phase == phase && rows == next &&
            this.offer == offer && this.page == page && this.pageCount == pageCount &&
            this.requestedPage == requestedPage && this.note == note &&
            this.recentBundleID == pinnedRecent && this.supportsReopenLast == reopen &&
            this.installed == installed && this.supportsAllApps == supportsAllApps &&
            this.supportsSearch == supportsSearch && this.echoedQuery == query &&
            this.searching == searching && this.searchFailure == searchFailure &&
            this.previewAvailable == previewAvailable &&
            (this.previewCards == null) == (previewCards == null) &&
            (if (inline) inlineHost === host && host?.childCount ?: 0 > 0 else dialog?.isShowing == true)
        if (this.page != page || this.pageCount != pageCount) drill = null
        if (this.offer != offer || this.page != page || this.pageCount != pageCount) walkedTo = null
        this.inline = inline
        this.galleryOnly = galleryOnly
        this.inlineHost = host
        this.phase = phase
        rows = next
        this.offer = offer
        this.page = page
        this.pageCount = pageCount
        this.requestedPage = requestedPage
        this.note = note
        this.recentBundleID = pinnedRecent
        this.supportsReopenLast = reopen
        this.installed = installed
        this.supportsAllApps = supportsAllApps
        this.supportsSearch = supportsSearch
        this.echoedQuery = query
        this.searching = searching
        this.searchFailure = searchFailure
        if (drill != null || appFilter != null) {
            val groups = WindowPicker.groups(rows)
            if (groups.none { it.key == drill }) drill = null
            if (groups.none { it.key == appFilter }) appFilter = null
        }
        favoritesChanged = false
        if (same) {
            if (offer != null && previewCards != null) updatePreviewCards(offer, previewCards)
            return
        }
        this.previewCards = previewCards
        this.previewAvailable = previewAvailable
        if (previewCards == null) clearPreviews()
        present()
    }

    private fun present() {
        val phase = phase ?: return
        ensureColumn()
        val column = chooserColumn ?: return
        val focusedInColumn = chooserScroll?.findFocus()
        val savedFocus = focusedInColumn?.let(::captureFocus)
        val blockColumnFocus = focusedInColumn != null && !isDescendant(focusedInColumn, searchHost)
        val previousFocusability = column.descendantFocusability
        if (blockColumnFocus) column.descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
        try {
            refreshTabs()
            refreshSearch()
            publishList(phase)
        } finally {
            if (blockColumnFocus) column.descendantFocusability = previousFocusability
        }
        val rootTitle = if (galleryOnly) activity.getString(R.string.viewer_window_gallery) else "Choose App"
        val title = if (searching || levelsBeside) rootTitle else {
            drill?.let { key -> WindowPicker.groups(rows).firstOrNull { it.key == key } }?.name ?: rootTitle
        }
        val scroll = chooserScroll ?: return
        if (inline) {
            mountInline(scroll)
        } else {
            mountDialog(scroll, title)
        }
        restoreFocus(savedFocus)
        walkWindowPages()
    }

    /**
     * The wide card grid has no pager. Ask for the next page of the offer on screen until the
     * host's page count is on the phone. [WindowChoice.choices] keeps the earlier pages.
     */
    private fun walkWindowPages() {
        if (phase != WindowPicker.Phase.READY || searching) return
        val token = offer ?: return
        val next = page + 1
        if (requestedPage != null || next >= pageCount) return
        val key = token to next
        if (walkedTo == key) return
        walkedTo = key
        onPage(next, token)
    }

    /** Keep the controls and reflowing cards on the same measured rail. */
    private fun ensureColumn() {
        if (chooserColumn != null) return
        val column = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            val gutter = dp(DesignTokens.Layout.GUTTER_DP)
            setPadding(gutter, dp(DesignTokens.Space.SM_DP), gutter, 0)
        }
        val tabs = FrameLayout(activity)
        val search = FrameLayout(activity)
        val list = FrameLayout(activity)
        column.addView(tabs, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT,
        ))
        column.addView(search, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT,
        ))
        column.addView(list, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT,
        ))
        val scroll = PickerScroll().apply {
            isFillViewport = true
            addView(column, FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.CENTER_HORIZONTAL,
            ))
        }
        chooserColumn = column
        chooserScroll = scroll
        tabsHost = tabs
        searchHost = search
        listHost = list
    }

    private fun refreshTabs() {
        val host = tabsHost ?: return
        host.removeAllViews()
        // The wide card grid draws Apps | Windows. Running | All Apps stays on the compact list.
        if (!supportsAllApps || (levelsBeside && !galleryOnly)) return
        val loading = phase == WindowPicker.Phase.PENDING || searching
        host.addView(catalogTabs(loading = loading), FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.WRAP_CONTENT,
        ).apply { bottomMargin = dp(DesignTokens.Space.SM_DP) })
    }

    private fun refreshSearch() {
        val host = searchHost ?: return
        if (galleryOnly && !supportsSearch) {
            host.removeAllViews()
            searchRow = null
            queryField = null
            clearSearch = null
            searchButton = null
            appliedEcho = ""
            return
        }
        if (searchRow == null) {
            val row = buildSearchRow()
            searchRow = row
            host.addView(row, FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
            ).apply { bottomMargin = dp(DesignTokens.Space.SM_DP) })
        }
        val busy = searching || phase != WindowPicker.Phase.READY || requestedPage != null
        queryField?.isEnabled = !busy
        searchButton?.apply {
            isEnabled = !busy
            visibility = if (supportsSearch) View.VISIBLE else View.GONE
        }
        clearSearch?.isEnabled = !busy
        val field = queryField ?: return
        field.imeOptions = if (supportsSearch) EditorInfo.IME_ACTION_SEARCH else EditorInfo.IME_ACTION_DONE
        field.setPaddingRelative(
            if (supportsSearch) 0 else dp(DesignTokens.Layout.GUTTER_DP),
            field.paddingTop, 0, field.paddingBottom,
        )
        // A reflow can publish the same offer while a draft is still in the field.
        if (!field.isFocused && !searching && appliedEcho != echoedQuery) {
            draftQuery = echoedQuery
            appliedEcho = echoedQuery
        }
        if (field.text.toString() != draftQuery) field.setText(draftQuery)
    }

    private fun buildSearchRow(): LinearLayout {
        val field = EditText(activity).apply {
            hint = "Search apps and windows"
            contentDescription = "Search apps and windows"
            tag = FocusKey("search")
            setText(draftQuery)
            setSingleLine(true)
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            imeOptions = EditorInfo.IME_ACTION_SEARCH
            minHeight = dp(DesignTokens.MinTarget.ANDROID)
            setTextColor(DesignTokens.Text.PRIMARY)
            setHintTextColor(DesignTokens.Text.TERTIARY)
            GalaxyType.BODY.style(this)
            background = null
            setPadding(0, dp(DesignTokens.Space.XS_DP), 0, dp(DesignTokens.Space.XS_DP))
            setOnEditorActionListener { _, actionId, _ ->
                if (actionId == EditorInfo.IME_ACTION_SEARCH) {
                    submitQuery()
                    true
                } else {
                    false
                }
            }
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) = Unit
                override fun afterTextChanged(s: Editable?) {
                    clearSearch?.visibility = if (s.isNullOrEmpty()) View.GONE else View.VISIBLE
                    val updated = s?.toString().orEmpty()
                    if (updated == draftQuery) return
                    val changed = updated.trim() != draftQuery.trim()
                    draftQuery = updated
                    if (!changed || galleryOnly || phase != WindowPicker.Phase.READY) return
                    if (drill != null) {
                        drill = null
                        present()
                    } else {
                        publishList(WindowPicker.Phase.READY)
                    }
                }
            })
        }
        queryField = field
        val search = searchAction(android.R.drawable.ic_menu_search, "Search") { submitQuery() }
        searchButton = search
        val clear = searchAction(android.R.drawable.ic_menu_close_clear_cancel, "Clear search") {
            field.setText("")
            if (echoedQuery.isNotEmpty() || searchFailure != null) submitQuery()
        }.apply {
            visibility = if (field.text.isNullOrEmpty()) View.GONE else View.VISIBLE
        }
        clearSearch = clear
        return LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
            // C3 search field: bg.control, border.primary hairline, radius.sm; border.focus 2 while typing.
            background = searchFieldFace()
            setAddStatesFromChildren(true)
            val size = dp(DesignTokens.MinTarget.ANDROID)
            addView(search, LinearLayout.LayoutParams(size, size))
            addView(field, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
            addView(clear, LinearLayout.LayoutParams(size, size))
        }
    }

    private fun searchFieldFace(): StateListDrawable {
        fun face(focused: Boolean) = GradientDrawable().apply {
            setColor(DesignTokens.Bg.CONTROL)
            cornerRadius = dp(DesignTokens.Radius.SM_DP).toFloat()
            if (focused) {
                setStroke(dp(DesignTokens.Component.Focus.RING_DP), DesignTokens.Border.FOCUS)
            } else {
                setStroke(dp(DesignTokens.Layout.HAIRLINE_DP).coerceAtLeast(1), DesignTokens.Border.PRIMARY)
            }
        }
        return StateListDrawable().apply {
            addState(intArrayOf(android.R.attr.state_focused), face(focused = true))
            addState(intArrayOf(), face(focused = false))
        }
    }

    private fun searchAction(image: Int, label: String, action: () -> Unit): ImageButton =
        ImageButton(activity).apply {
            setImageResource(image)
            imageTintList = ColorStateList.valueOf(DesignTokens.Fg.SECONDARY)
            contentDescription = label
            tooltipText = label
            background = RippleDrawable(
                ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY), null,
                GalaxyChrome.surface(activity, color = DesignTokens.Bg.SURFACE, radiusDp = DesignTokens.Radius.SM_DP),
            )
            val padding = dp(DesignTokens.Space.MD_DP)
            setPadding(padding, padding, padding, padding)
            setOnClickListener { action() }
        }

    /** Explicit Search asks the Mac to look beyond the page already on the phone. */
    private fun submitQuery() {
        val field = queryField ?: return
        if (!supportsSearch || !field.isEnabled || searching) return
        val text = field.text?.toString().orEmpty()
        field.clearFocus()
        activity.getSystemService(InputMethodManager::class.java)
            ?.hideSoftInputFromWindow(field.windowToken, 0)
        if (text == echoedQuery && searchFailure == null) return
        drill = null
        onQuery(text)
    }

    private fun publishList(phase: WindowPicker.Phase) {
        val host = listHost ?: return
        if (anchorsCapturedForTransition) {
            anchorsCapturedForTransition = false
        } else {
            captureScrollAnchors()
        }
        val capturedOffer = offer
        val groups = WindowPicker.groups(rows)
        val localQuery = draftQuery.trim()
        val matches = groups.associateWith { group ->
            if (galleryOnly || localQuery.isEmpty() || localQuery == echoedQuery.trim() ||
                group.name.contains(localQuery, ignoreCase = true)) {
                group.windows
            } else {
                group.windows.filter { it.rowTitle().contains(localQuery, ignoreCase = true) }
            }
        }
        val shown = matches.filter { (group, windows) ->
            windows.isNotEmpty() && (appFilter == null || group.key == appFilter)
        }
        val drilled = shown.keys.firstOrNull { it.key == drill }
        val filterActive = !galleryOnly && (localQuery.isNotEmpty() || appFilter != null)
        val filterOffset = filterRail?.scrollX ?: 0
        filterRail = null
        val body = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        cards.clear()
        besideSplit = null
        previewBlock = null
        if (!galleryOnly) mountPickerCardGrid(body, phase, capturedOffer, localQuery)
        val failure = searchFailure
        if (!searching && phase == WindowPicker.Phase.READY && !installed && !galleryOnly &&
            drilled == null && !levelsBeside) {
            addAppFilters(body, matches, filterOffset)
        }
        when {
            searching -> status(body, WindowPicker.SEARCHING, busy = true, again = false)
            // Wide pane: the card grid is the picker. Skip chips, the two-pane list, and the old rail.
            levelsBeside && !galleryOnly -> Unit
            levelsBeside && phase == WindowPicker.Phase.READY && shown.isNotEmpty() ->
                besidePanes(body, shown, drilled, capturedOffer)
            drilled != null -> windowList(body, drilled, shown.getValue(drilled), capturedOffer)
            phase == WindowPicker.Phase.READY && rows.isNotEmpty() -> {
                if (!failure.isNullOrEmpty()) {
                    body.addView(text(failure, DesignTokens.Text.SECONDARY, 16f).apply {
                        contentDescription = failure
                    })
                }
                val hasPreviews = capturedOffer != null && !installed && previewCards != null
                val showArea = hasPreviews && (galleryOnly || levelsBeside)
                val showAsk = !hasPreviews && previewAvailable && !installed
                if (capturedOffer != null && showArea) addPreviewArea(body, capturedOffer)
                else if (showAsk) {
                    body.addView(showPreviewsButton(), LinearLayout.LayoutParams(
                        LinearLayout.LayoutParams.MATCH_PARENT,
                        LinearLayout.LayoutParams.WRAP_CONTENT,
                    ).apply { bottomMargin = dp(DesignTokens.Space.MD_DP) })
                }
                appList(body, shown, capturedOffer, nameRunning = showArea || showAsk)
            }
            phase == WindowPicker.Phase.PENDING ->
                status(body, note ?: WindowPicker.PENDING_TEXT, busy = true, again = false)
            phase == WindowPicker.Phase.DENIED -> status(body, note ?: WindowPicker.DENIED_TEXT, busy = false, again = true)
            phase == WindowPicker.Phase.READY && !failure.isNullOrEmpty() ->
                status(body, failure, busy = false, again = false)
            phase == WindowPicker.Phase.READY && (echoedQuery.isNotEmpty() || filterActive) ->
                status(body, WindowPicker.NO_MATCH_TEXT, busy = false, again = false)
            phase == WindowPicker.Phase.READY -> status(
                body,
                if (installed) WindowPicker.EMPTY_INSTALLED_TEXT else WindowPicker.EMPTY_TEXT,
                busy = false,
                again = true,
            )
            else -> status(body, note ?: WindowPicker.BUSY_TEXT, busy = false, again = true)
        }
        host.removeAllViews()
        host.addView(body, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.WRAP_CONTENT,
        ))
        armScrollRestore()
    }

    private fun addAppFilters(
        body: LinearLayout,
        matches: Map<WindowPicker.AppGroup, List<WindowPicker.Choice>>,
        scrollOffset: Int,
    ) {
        val apps = matches.filterKeys { group -> group.windows.any { it.kind == WindowPicker.WINDOW_KIND } }
        if (apps.isEmpty()) return
        val counts = apps.mapValues { (_, windows) -> windows.count { it.kind == WindowPicker.WINDOW_KIND } }
        val chips = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL }
        fun chip(key: String?, name: String, count: Int) {
            val selected = key == appFilter
            val button = Button(activity).apply {
                tag = FocusKey("filter:${key.orEmpty()}")
                text = "$name $count"
                val filterLabel = if (key == null) "All apps" else "Filter by $name"
                contentDescription = "$filterLabel, $count ${if (count == 1) "window" else "windows"}"
                isSelected = selected
                isEnabled = requestedPage == null
                GalaxyChrome.action(
                    this, if (selected) GalaxyChrome.Tone.TONAL else GalaxyChrome.Tone.TEXT,
                    palette = DesignTokens.Palette.dark,
                )
                maxWidth = dp(240)
                maxLines = 2
                ellipsize = TextUtils.TruncateAt.END
                setOnClickListener {
                    if (appFilter != key) {
                        appFilter = key
                        drill = null
                        present()
                    }
                }
            }
            chips.addView(button, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply { marginEnd = dp(DesignTokens.Space.SM_DP) })
        }
        chip(null, "All", counts.values.sum())
        for ((group, count) in counts) chip(group.key, group.name, count)
        val rail = HorizontalScrollView(activity).apply {
            isHorizontalScrollBarEnabled = false
            addView(chips)
        }
        filterRail = rail
        body.addView(rail, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT,
        ).apply { bottomMargin = dp(DesignTokens.Space.SM_DP) })
        if (scrollOffset != 0) rail.post { rail.scrollTo(scrollOffset, 0) }
    }

    /** App list and its windows share the measured pane. Tabs and search stay above this row. */
    private fun besidePanes(
        body: LinearLayout,
        shown: Map<WindowPicker.AppGroup, List<WindowPicker.Choice>>,
        drilled: WindowPicker.AppGroup?,
        capturedOffer: String?,
    ) {
        val failure = searchFailure
        if (!failure.isNullOrEmpty()) {
            body.addView(text(failure, DesignTokens.Text.SECONDARY, 16f).apply {
                contentDescription = failure
            })
        }
        val hasPreviews = capturedOffer != null && !installed && previewCards != null
        val showArea = hasPreviews && (galleryOnly || levelsBeside)
        val showAsk = !hasPreviews && previewAvailable && !installed
        if (capturedOffer != null && showArea) addPreviewArea(body, capturedOffer)
        else if (showAsk) {
            body.addView(showPreviewsButton(), LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply { bottomMargin = dp(DesignTokens.Space.MD_DP) })
        }
        val split = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.TOP
        }
        val listPane = ColumnScroll(APP_SCROLL)
        val detailPane = ColumnScroll(WINDOW_SCROLL)
        val listBody = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        val detailBody = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        appList(listBody, shown, capturedOffer, nameRunning = showArea || showAsk)
        if (drilled != null) {
            windowList(detailBody, drilled, shown.getValue(drilled), capturedOffer)
        } else {
            detailBody.addView(text("Choose an app", DesignTokens.Text.SECONDARY, 16f).apply {
                gravity = Gravity.CENTER_HORIZONTAL
                contentDescription = "Choose an app"
                setPadding(0, dp(DesignTokens.Space.LG_DP), 0, dp(DesignTokens.Space.LG_DP))
            })
        }
        listPane.addView(listBody, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.WRAP_CONTENT,
        ))
        detailPane.addView(detailBody, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.WRAP_CONTENT,
        ))
        val gap = dp(DesignTokens.Layout.GUTTER_DP)
        split.addView(listPane, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.MATCH_PARENT, 2f))
        split.addView(detailPane, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.MATCH_PARENT, 3f).apply {
            marginStart = gap
        })
        besideSplit = split
        body.addView(split, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT,
        ))
    }

    private fun mountInline(scroll: View) {
        dismissView()
        val host = inlineHost ?: return
        // C9 inline panel: bg.surface under the session header, over the bg.canvas wait backdrop.
        scroll.background = GalaxyChrome.surface(activity, color = DesignTokens.Bg.SURFACE, radiusDp = DesignTokens.Radius.LG_DP)
        if (scroll.parent === host) return
        (scroll.parent as? ViewGroup)?.removeView(scroll)
        host.removeAllViews()
        host.addView(scroll, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT,
        ))
    }

    private fun mountDialog(scroll: View, title: String) {
        val current = dialog
        if (current?.isShowing == true && dialogContainer != null) {
            current.setTitle(title)
            positionDialog(current)
            return
        }
        dismissView()
        val frame = dialogContainer ?: FrameLayout(activity).also { dialogContainer = it }
        (frame.parent as? ViewGroup)?.removeView(frame)
        if (scroll.parent !== frame) {
            (scroll.parent as? ViewGroup)?.removeView(scroll)
            scroll.background = null
            frame.removeAllViews()
            frame.addView(scroll, FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
            ))
        }
        val created = PickerDialog(activity) { this@WindowChoiceDialog.onCancel() }.apply {
            setTitle(title)
            setView(frame)
            setButton(AlertDialog.BUTTON_NEGATIVE, "Cancel") { _, _ -> deliverOwnerCancel() }
            setOnCancelListener { deliverOwnerCancel() }
        }
        dialog = created
        positionDialog(created)
        watchDialogPlacement(created)
        created.getButton(AlertDialog.BUTTON_NEGATIVE)?.contentDescription = "Cancel"
    }

    /**
     * No fold pane: the iPhone sheet, edge to edge over black, with the dialog's Cancel.
     * A smaller workspace pane stays on that pane so a fold still sizes the list.
     */
    private fun positionDialog(target: AlertDialog) {
        val pane = dialogWorkspace()
        if (coversScreen(pane)) {
            presentFullScreenSheet(target)
            return
        }
        if (target.window?.decorView?.tag == PICKER_FULL_SCREEN_SHEET) restoreCardSurface(target)
        GalaxyChrome.show(
            target, sheet = true, anchor = activity.window.decorView, pane = pane, keyboardInput = true,
            maxWidthDp = PICKER_MAX_WIDTH_DP, keepKeyboardInPane = true,
        )
        target.window?.decorView?.tag = null
    }

    private data class PlacementKey(val pane: Rect?, val width: Int, val height: Int, val densityDpi: Int)

    private fun placementKey(anchor: View) =
        PlacementKey(dialogWorkspace(), anchor.width, anchor.height, anchor.resources.configuration.densityDpi)

    /**
     * The only listener that re-places the open modal picker. A fold or unfold can switch it
     * between the full-screen sheet and the pane card in either direction, like the iPhone sheet
     * that stays on screen.
     */
    private fun watchDialogPlacement(target: AlertDialog) {
        val anchor = activity.window.decorView
        val observer = anchor.viewTreeObserver
        var placedFor = placementKey(anchor)
        val listener = ViewTreeObserver.OnGlobalLayoutListener {
            if (dialog !== target || !target.isShowing) return@OnGlobalLayoutListener
            val next = placementKey(anchor)
            if (next == placedFor) return@OnGlobalLayoutListener
            placedFor = next
            positionDialog(target)
        }
        observer.addOnGlobalLayoutListener(listener)
        val decor = target.window?.decorView ?: return
        decor.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(view: View) = Unit

            override fun onViewDetachedFromWindow(view: View) {
                val live = if (observer.isAlive) observer else anchor.viewTreeObserver
                if (live.isAlive) live.removeOnGlobalLayoutListener(listener)
                view.removeOnAttachStateChangeListener(this)
            }
        })
    }

    /** Undo the full-screen sheet's black canvas when a fold gives the picker a smaller pane. */
    private fun restoreCardSurface(target: AlertDialog) {
        val window = target.window ?: return
        window.setBackgroundDrawable(GalaxyChrome.surface(activity, color = DesignTokens.Bg.SURFACE, radiusDp = DesignTokens.Space.XL_DP))
        window.setDimAmount(0.44f)
        dialogContainer?.background = null
        chooserScroll?.background = null
    }

    private fun coversScreen(pane: Rect?): Boolean {
        if (pane == null || pane.width() <= 0 || pane.height() <= 0) return true
        val bounds = runCatching { activity.windowManager.currentWindowMetrics.bounds }.getOrNull() ?: return false
        return pane.width() >= bounds.width() && pane.height() >= bounds.height()
    }

    private fun presentFullScreenSheet(target: AlertDialog) {
        val firstShow = !target.isShowing
        if (firstShow) target.show()
        val window = target.window ?: return
        val enteringSheet = firstShow || window.decorView.tag != PICKER_FULL_SCREEN_SHEET
        val black = ColorDrawable(DesignTokens.Bg.CANVAS)
        window.setBackgroundDrawable(black)
        window.setDimAmount(0f)
        window.decorView.setPadding(0, 0, 0, 0)
        window.decorView.setBackgroundColor(DesignTokens.Bg.CANVAS)
        window.decorView.tag = PICKER_FULL_SCREEN_SHEET
        dialogContainer?.setBackgroundColor(DesignTokens.Bg.CANVAS)
        chooserScroll?.setBackgroundColor(DesignTokens.Bg.CANVAS)
        if (enteringSheet) {
            window.setSoftInputMode(
                WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE or
                    WindowManager.LayoutParams.SOFT_INPUT_STATE_UNCHANGED,
            )
        }
        if (firstShow) {
            target.getButton(AlertDialog.BUTTON_NEGATIVE)?.let {
                GalaxyChrome.action(it, GalaxyChrome.Tone.TEXT, palette = DesignTokens.Palette.dark)
            }
        }
        val params = window.attributes
        params.width = ViewGroup.LayoutParams.MATCH_PARENT
        params.height = ViewGroup.LayoutParams.MATCH_PARENT
        params.gravity = Gravity.TOP or Gravity.START
        params.horizontalMargin = 0f
        params.verticalMargin = 0f
        params.x = 0
        params.y = 0
        window.attributes = params
    }

    private fun catalogTabs(loading: Boolean): View {
        val track = RadioGroup(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
            // C6 segmented, neutral: bg.control track, radius.sm, inset 2. Brand stays off the tabs.
            background = GalaxyChrome.surface(
                activity, color = DesignTokens.Bg.CONTROL, radiusDp = DesignTokens.Radius.SM_DP,
            )
            val inset = dp(DesignTokens.Component.Segment.INSET_DP)
            setPadding(inset, inset, inset, inset)
        }
        for (slot in Surfaces.SESSION_APP_CATALOG.filter { it.id == "running" || it.id == "allApps" }) {
            val allApps = slot.id == "allApps"
            val selected = installed == allApps
            val button = RadioButton(activity).apply {
                id = View.generateViewId()
                tag = FocusKey("tab:${slot.id}")
                text = slot.label
                contentDescription = slot.label
                buttonDrawable = null
                gravity = Gravity.CENTER
                isAllCaps = false
                maxLines = 2
                GalaxyType.CALLOUT.style(this, weight = if (selected) SEGMENT_SELECTED_WEIGHT else SEGMENT_WEIGHT)
                isChecked = selected
                isSelected = selected
                isEnabled = !loading
                minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
                minimumWidth = dp(DesignTokens.MinTarget.ANDROID)
                setPadding(dp(DesignTokens.Space.SM_DP), dp(DesignTokens.Space.XS_DP),
                    dp(DesignTokens.Space.SM_DP), dp(DesignTokens.Space.XS_DP))
                setTextColor(ColorStateList(
                    arrayOf(intArrayOf(android.R.attr.state_checked), intArrayOf()),
                    intArrayOf(DesignTokens.Text.PRIMARY, DesignTokens.Text.SECONDARY),
                ))
                val fill = StateListDrawable().apply {
                    addState(intArrayOf(android.R.attr.state_checked), GalaxyChrome.surface(
                        activity, color = DesignTokens.Bg.CONTROL_OPEN,
                        radiusDp = DesignTokens.Radius.SM_DP,
                    ))
                    addState(intArrayOf(), GalaxyChrome.surface(
                        activity, color = DesignTokens.Bg.CONTROL,
                        radiusDp = DesignTokens.Radius.SM_DP,
                    ))
                }
                background = RippleDrawable(
                    ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY), fill,
                    GalaxyChrome.surface(activity, color = DesignTokens.Bg.CONTROL, radiusDp = DesignTokens.Radius.SM_DP),
                )
                setOnCheckedChangeListener { _, checked ->
                    isSelected = checked
                    GalaxyType.CALLOUT.style(this, weight = if (checked) SEGMENT_SELECTED_WEIGHT else SEGMENT_WEIGHT)
                    if (checked && !loading && installed != allApps) onCatalog(allApps)
                }
            }
            track.addView(button, RadioGroup.LayoutParams(0, RadioGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                if (allApps) marginStart = dp(DesignTokens.Component.Segment.INSET_DP)
            })
        }
        return track
    }

    private fun showPreviewsButton() = Button(activity).apply {
        tag = FocusKey("showPreviews")
        val request = requestPreviews
        text = "Show Window Previews"
        GalaxyStyles.button(this, ButtonHierarchy.SECONDARY)
        setOnClickListener { request() }
    }

    private fun addPreviewArea(body: LinearLayout, offer: String) {
        val block = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        val rail = previewRail?.also { (it.parent as? ViewGroup)?.removeView(it) }
            ?: PickerPreviewRail(activity, compact = false,
                onChoose = { id, key -> if (galleryOnly) onMirrorFocus?.invoke(id, key) else choose(id, key) },
                canChoose = { !galleryOnly || (onMirrorFocus != null && it.mirrorFocusable == true) })
        previewBlock = block
        previewRail = rail
        block.addView(sectionHeader("Window Previews", topSpace = DesignTokens.Space.XS_DP))
        block.addView(text("No window previews available. Choose a window from the list below.",
            DesignTokens.Text.SECONDARY, 14f))
        block.addView(rail, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT,
        ))
        body.addView(block, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT,
        ).apply { bottomMargin = dp(DesignTokens.Space.SM_DP) })
        fillPreviewBlock(block, offer)
    }

    private fun fillPreviewBlock(block: LinearLayout, offer: String) {
        val rail = previewRail ?: return
        rail.show(offer, rows, previewCards.orEmpty())
        rail.visibility = if (rail.hasCards) View.VISIBLE else View.GONE
        block.getChildAt(1).visibility = if (rail.hasCards) View.GONE else View.VISIBLE
    }

    private fun appList(
        body: LinearLayout,
        shown: Map<WindowPicker.AppGroup, List<WindowPicker.Choice>>,
        capturedOffer: String?,
        nameRunning: Boolean,
    ) {
        if (requestedPage != null) status(body, WindowPicker.PENDING_TEXT, busy = true, again = false)
        if (shown.isEmpty()) status(body, WindowPicker.NO_MATCH_TEXT, busy = false, again = false)
        val groups = shown.keys.toList()
        val recent = RecentSharedApp.suggested(groups, recentBundleID, page = page,
            supportsReopenLast = supportsReopenLast)
        val (favorites, rest) = groups.filter { it.key != recent?.key }.partition { group ->
            favoriteBundle(group) in favoriteApps
        }
        if (recent != null) {
            body.addView(sectionHeader("Last Shared", topSpace = DesignTokens.Space.XS_DP))
            body.addView(card(listOf(appRow(recent, shown.getValue(recent), capturedOffer))))
        }
        if (favorites.isNotEmpty()) {
            body.addView(sectionHeader("Favorites", topSpace = DesignTokens.Space.SM_DP))
            body.addView(card(favorites.map { appRow(it, shown.getValue(it), capturedOffer) }))
        }
        if (rest.isNotEmpty()) {
            if (nameRunning || recent != null || favorites.isNotEmpty()) {
                body.addView(sectionHeader(if (installed) "All Apps" else WindowPicker.RUNNING_SECTION,
                    topSpace = DesignTokens.Space.SM_DP))
            }
            body.addView(card(rest.map { appRow(it, shown.getValue(it), capturedOffer) }))
        }
        if (pageCount > 1 && capturedOffer != null) body.addView(pager(capturedOffer))
    }

    private fun card(rows: List<View>): View {
        val box = PickerCard().apply {
            // C8 card. On the bg.surface inline panel it takes its border.primary hairline to stand apart.
            background = GalaxyChrome.surface(activity, color = DesignTokens.Bg.SURFACE, outlined = inline)
            outlineProvider = ViewOutlineProvider.BACKGROUND
            clipToOutline = true
        }
        rows.forEach { row -> box.addView(row) }
        cards.add(box)
        return box
    }

    private inner class PickerScroll : ScrollView(activity) {
        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val column = getChildAt(0)
            val width = minOf(MeasureSpec.getSize(widthMeasureSpec), dp(PICKER_MAX_WIDTH_DP))
            column.layoutParams.width = width
            val tallEnough = MeasureSpec.getMode(heightMeasureSpec) != MeasureSpec.UNSPECIFIED &&
                MeasureSpec.getSize(heightMeasureSpec) >= dp(360) * bodyTextScale
            val density = resources.displayMetrics.density
            val widthDp = if (density > 0f) (width / density).toInt() else 0
            // The dialog's next measure is its content height. A short catalog must not flip beside off.
            val offeredPx = offeredPaneHeightPx(heightMeasureSpec)
            offeredHeightPx = offeredPx
            val heightDp = if (density > 0f) (offeredPx / density).toInt() else 0
            val beside = PickerArrangement.beside(widthDp, heightDp)
            if (beside != levelsBeside) {
                captureScrollAnchors()
                anchorsCapturedForTransition = true
                levelsBeside = beside
                // present() rebuilds the list. Never call it from this measure pass.
                post { present() }
            }
            if (tallEnough != viewportFitsTwoColumns) {
                viewportFitsTwoColumns = tallEnough
                // A scroll child is measured with unbounded height. Invalidate that cached measure
                // when the window, IME or fold changes its actual viewport.
                column.forceLayout()
                listHost?.forceLayout()
                listHost?.getChildAt(0)?.forceLayout()
                cards.forEach { it.forceLayout() }
            }
            sizeBesideSplit(column, width, heightMeasureSpec)
            super.onMeasure(widthMeasureSpec, heightMeasureSpec)
        }

        private fun sizeBesideSplit(column: View, width: Int, heightMeasureSpec: Int) {
            val split = besideSplit ?: return
            val body = split.parent as? LinearLayout ?: return
            if (body.parent !== listHost) return
            val lp = split.layoutParams ?: return
            val heightMode = MeasureSpec.getMode(heightMeasureSpec)
            if (heightMode == MeasureSpec.UNSPECIFIED) {
                if (lp.height != ViewGroup.LayoutParams.WRAP_CONTENT) {
                    lp.height = ViewGroup.LayoutParams.WRAP_CONTENT
                    invalidateBesideMeasure(column, body, split)
                }
                return
            }
            val innerWidth = (width - column.paddingLeft - column.paddingRight).coerceAtLeast(0)
            val childWidthSpec = MeasureSpec.makeMeasureSpec(innerWidth, MeasureSpec.EXACTLY)
            val unspecified = MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)
            var chrome = column.paddingTop + column.paddingBottom +
                (listHost?.let { it.paddingTop + it.paddingBottom } ?: 0) +
                body.paddingTop + body.paddingBottom
            tabsHost?.takeIf { it.visibility != View.GONE }?.let { host ->
                host.measure(childWidthSpec, unspecified)
                chrome += host.measuredHeight
            }
            searchHost?.takeIf { it.visibility != View.GONE }?.let { host ->
                host.measure(childWidthSpec, unspecified)
                chrome += host.measuredHeight
            }
            for (index in 0 until body.childCount) {
                val sibling = body.getChildAt(index)
                if (sibling === split || sibling.visibility == View.GONE) continue
                sibling.measure(childWidthSpec, unspecified)
                val margins = sibling.layoutParams as? ViewGroup.MarginLayoutParams
                chrome += sibling.measuredHeight + (margins?.topMargin ?: 0) + (margins?.bottomMargin ?: 0)
            }
            val viewportHeight = (MeasureSpec.getSize(heightMeasureSpec) - paddingTop - paddingBottom).coerceAtLeast(0)
            val minRoom = minOf(dp(DesignTokens.MinTarget.ANDROID), viewportHeight)
            val room = (viewportHeight - chrome).coerceAtLeast(minRoom)
            val target = if (heightMode == MeasureSpec.AT_MOST) {
                val gap = dp(DesignTokens.Layout.GUTTER_DP)
                val usable = (innerWidth - gap).coerceAtLeast(0)
                val listWidth = (usable * 2f / 5f).toInt().coerceAtLeast(0)
                val detailWidth = (usable - listWidth).coerceAtLeast(0)
                val listPane = split.getChildAt(0) as? ScrollView
                val detailPane = split.getChildAt(1) as? ScrollView
                val listNatural = listPane?.getChildAt(0)?.let { child ->
                    child.measure(MeasureSpec.makeMeasureSpec(listWidth, MeasureSpec.EXACTLY), unspecified)
                    child.measuredHeight + listPane.paddingTop + listPane.paddingBottom
                } ?: 0
                val detailNatural = detailPane?.getChildAt(0)?.let { child ->
                    child.measure(MeasureSpec.makeMeasureSpec(detailWidth, MeasureSpec.EXACTLY), unspecified)
                    child.measuredHeight + detailPane.paddingTop + detailPane.paddingBottom
                } ?: 0
                val natural = maxOf(listNatural, detailNatural)
                if (natural > 0) minOf(natural, room) else room
            } else {
                room
            }
            if (lp.height != target) {
                lp.height = target
                invalidateBesideMeasure(column, body, split)
            }
        }

        private fun invalidateBesideMeasure(column: View, body: View, split: LinearLayout) {
            column.forceLayout()
            listHost?.forceLayout()
            body.forceLayout()
            split.forceLayout()
            for (index in 0 until split.childCount) split.getChildAt(index).forceLayout()
        }

        override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
            val restoreApp = drill == null && pendingAppRestore && appAnchor != null
            val outerIdentity = !levelsBeside && (
                revealWindowTop || (drill != null && pendingWindowRestore) || restoreApp
            )
            // A wide pane has no beside column. The card anchor still has to land after the grid rebuilds.
            if (outerIdentity || (levelsBeside && restoreApp)) {
                super.onLayout(changed, left, top, right, bottom)
                restoreOuterIdentity()
                return
            }
            // Retain the first visible choice when the same rows move between columns.
            val anchor = if (changed && scrollY > 0 && !focusedSearchIsVisible()) visibleChoice() else null
            val offset = anchor?.let { choiceTop(it) - scrollY }
            super.onLayout(changed, left, top, right, bottom)
            if (anchor != null && offset != null) scrollTo(0, choiceTop(anchor) - offset)
        }

        private fun restoreOuterIdentity() {
            if (revealWindowTop) {
                revealWindowTop = false
                pendingWindowRestore = false
                scrollTo(0, 0)
                return
            }
            if (drill != null && pendingWindowRestore) {
                pendingWindowRestore = false
                scrollToAnchor(windowAnchor)
                if (keepFocusedVisible) {
                    keepFocusedVisible = false
                    ensureFocusedVisible()
                }
            } else if (drill == null && pendingAppRestore) {
                pendingAppRestore = false
                scrollToAnchor(appAnchor)
                if (keepFocusedVisible) {
                    keepFocusedVisible = false
                    ensureFocusedVisible()
                }
            }
        }

        private fun focusedSearchIsVisible(): Boolean {
            val field = queryField ?: return false
            if (findFocus() !== field) return false
            val bounds = Rect(0, 0, field.width, field.height)
            offsetDescendantRectToMyCoords(field, bounds)
            return bounds.bottom > scrollY && bounds.top < scrollY + height
        }

        private fun visibleChoice(): View? {
            for (card in cards) for (index in 0 until card.childCount) {
                val child = card.getChildAt(index)
                val top = choiceTop(child)
                if (top > scrollY) return null
                if (top + child.height > scrollY) return child
            }
            return null
        }

        private fun choiceTop(choice: View): Int = Rect().also {
            offsetDescendantRectToMyCoords(choice, it)
        }.top
    }

    /** One column of the beside layout. Its scroll is not the other column's scroll. */
    private inner class ColumnScroll(kind: String) : ScrollView(activity) {
        init {
            tag = kind
            isFillViewport = true
            isNestedScrollingEnabled = true
        }

        override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
            super.onLayout(changed, left, top, right, bottom)
            if (tag == WINDOW_SCROLL && revealWindowTop) {
                revealWindowTop = false
                pendingWindowRestore = false
                scrollTo(0, 0)
                return
            }
            val pending = if (tag == APP_SCROLL) pendingAppRestore else pendingWindowRestore
            if (!pending) return
            if (tag == APP_SCROLL) pendingAppRestore = false else pendingWindowRestore = false
            scrollToAnchor(if (tag == APP_SCROLL) appAnchor else windowAnchor)
            if (keepFocusedVisible && findFocus() != null) {
                keepFocusedVisible = false
                ensureFocusedVisible()
            }
        }
    }

    /** System Back clears a beside selection before the dialog's own cancel. */
    private inner class PickerDialog(
        context: Context,
        private val onOwnerCancel: () -> Unit,
    ) : AlertDialog(context) {
        private var ownerCancelDelivered = false
        private val backCallback = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            android.window.OnBackInvokedCallback {
                if (!navigateBack()) this@PickerDialog.cancel()
            }
        } else null

        fun deliverOwnerCancel() {
            if (ownerCancelDelivered) return
            ownerCancelDelivered = true
            drill = null
            onOwnerCancel()
        }

        override fun onStart() {
            super.onStart()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                // Default priority stays below the platform IME callback registered while typing.
                backCallback?.let {
                    onBackInvokedDispatcher.registerOnBackInvokedCallback(
                        OnBackInvokedDispatcher.PRIORITY_DEFAULT, it,
                    )
                }
            }
        }

        override fun onStop() {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                backCallback?.let { onBackInvokedDispatcher.unregisterOnBackInvokedCallback(it) }
            }
            super.onStop()
        }

        @Deprecated("Android 13 and later deliver Back through OnBackInvokedCallback.")
        override fun onBackPressed() {
            if (!navigateBack()) super.onBackPressed()
        }
    }

    /** Keeps native row focus and accessibility order when only the geometry changes. */
    private inner class PickerCard : ViewGroup(activity) {
        private var columns = 1
        private val gap get() = dp(DesignTokens.Space.MD_DP)
        private val divider = Paint().apply { color = DesignTokens.Border.PRIMARY }

        override fun generateDefaultLayoutParams(): LayoutParams =
            LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT)

        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val width = MeasureSpec.getSize(widthMeasureSpec)
            columns = if (childCount > 1 && viewportFitsTwoColumns &&
                width >= 2 * dp(282) * bodyTextScale + gap) 2 else 1
            var height = 0
            for (first in 0 until childCount step columns) {
                val end = minOf(first + columns, childCount)
                var rowHeight = 0
                for (index in first until end) {
                    val child = getChildAt(index)
                    child.measure(
                        MeasureSpec.makeMeasureSpec(columnWidth(width, index % columns), MeasureSpec.EXACTLY),
                        MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED),
                    )
                    rowHeight = maxOf(rowHeight, child.measuredHeight)
                }
                height += rowHeight
            }
            setMeasuredDimension(width, height)
        }

        override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
            val rtl = layoutDirection == LAYOUT_DIRECTION_RTL
            var y = 0
            for (first in 0 until childCount step columns) {
                val end = minOf(first + columns, childCount)
                var rowBottom = y
                for (index in first until end) {
                    val child = getChildAt(index)
                    val start = if (index == first) 0 else columnWidth(width, 0) + gap
                    val x = if (rtl) width - start - child.measuredWidth else start
                    child.layout(x, y, x + child.measuredWidth, y + child.measuredHeight)
                    rowBottom = maxOf(rowBottom, child.bottom)
                }
                y = rowBottom
            }
        }

        override fun dispatchDraw(canvas: Canvas) {
            super.dispatchDraw(canvas)
            val rtl = layoutDirection == LAYOUT_DIRECTION_RTL
            val inset = dp(DesignTokens.Layout.TEXT_RAIL_DP)
            val thickness = dp(DesignTokens.Layout.HAIRLINE_DP)
            for (index in columns until childCount) {
                val child = getChildAt(index)
                canvas.drawRect(
                    (child.left + if (rtl) 0 else inset).toFloat(), child.top.toFloat(),
                    (child.right - if (rtl) inset else 0).toFloat(), (child.top + thickness).toFloat(), divider,
                )
            }
        }

        private fun columnWidth(width: Int, column: Int): Int {
            if (columns == 1) return width
            val usable = width - gap
            return if (column == 0) usable / 2 else usable - usable / 2
        }
    }

    private fun favoriteBundle(group: WindowPicker.AppGroup): String? =
        group.windows.firstNotNullOfOrNull(WindowPicker.Choice::bundleID)

    private fun appRow(
        group: WindowPicker.AppGroup,
        matches: List<WindowPicker.Choice>,
        capturedOffer: String?,
    ): View {
        val only = group.windows.singleOrNull()?.id
        val key = group.key
        val selectedHere = levelsBeside && drill == key
        val detail = WindowPicker.rowDetail(group.copy(windows = matches))
        val hidden = !galleryOnly && matches.singleOrNull()?.isHiddenWindow() == true
        // C7 gray count badge with its word; the chevron shows only when the row opens a window list.
        val count = matches.size.takeIf { it > 1 }?.let { "$it windows" }
        val action = row(group.name, detail, iconView(bitmap(group.iconPNG)), hidden = hidden, badge = count,
            accessory = only == null, clickable = only == null || !galleryOnly ||
                (onMirrorFocus != null && group.windows.singleOrNull()?.mirrorFocusable == true),
            selected = selectedHere) {
            if (only != null) {
                val token = capturedOffer ?: return@row
                if (galleryOnly) onMirrorFocus?.invoke(only, token) else choose(only, token)
            } else {
                drill = key
                revealWindowTop = true
                present()
            }
        }
        action.tag = appTag(group)
        val bundle = favoriteBundle(group)
        if (!favoritesEnabled || bundle == null || capturedOffer == null) return action
        val selected = bundle in favoriteApps
        if (!selected && favoriteApps.size >= 12) return action
        val target = dp(DesignTokens.MinTarget.ANDROID)
        val button = ImageButton(activity).apply {
            tag = FocusKey("fav:${group.key}")
            setImageResource(if (selected) android.R.drawable.btn_star_big_on else android.R.drawable.btn_star_big_off)
            setColorFilter(DesignTokens.Text.PRIMARY)
            contentDescription = if (selected) "Remove ${group.name} from favorites" else "Add ${group.name} to favorites"
            background = RippleDrawable(ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY), null, null)
            setOnClickListener { toggleFavorite(bundle, capturedOffer) }
        }
        return LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            isSelected = selectedHere
            addView(action, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
            addView(button, LinearLayout.LayoutParams(target, target))
            action.tag = FocusKey(appTag(group))
            tag = appTag(group)
        }
    }

    private fun sectionHeader(label: String, topSpace: Int): TextView =
        TextView(activity).apply {
            text = label
            setTextColor(DesignTokens.Text.SECONDARY)
            GalaxyType.FOOTNOTE.style(this)
            isAccessibilityHeading = true
            setPadding(0, dp(topSpace), 0, dp(DesignTokens.Space.XS_DP))
        }

    private fun WindowPicker.Choice.isHiddenWindow(): Boolean =
        kind == WindowPicker.WINDOW_KIND && detailMatchesWire &&
            (detail == "Minimized" || detail == "Off-screen")

    private fun windowList(
        body: LinearLayout,
        group: WindowPicker.AppGroup,
        matches: List<WindowPicker.Choice>,
        capturedOffer: String?,
    ) {
        body.addView(row("Back", "All apps", accessory = false) {
            drill = null
            present()
        }.also { it.tag = FocusKey("back") })
        val icon = bitmap(group.iconPNG)
        val windowRows = matches.map { window ->
            val id = window.id
            row(window.rowTitle(), window.actionDetail(), iconView(icon), accessory = false,
                hidden = !galleryOnly && window.isHiddenWindow(),
                clickable = !galleryOnly || (onMirrorFocus != null && window.mirrorFocusable == true)) {
                val token = capturedOffer ?: return@row
                if (galleryOnly) onMirrorFocus?.invoke(id, token) else choose(id, token)
            }.also { it.tag = windowTag(id) }
        }
        body.addView(sectionHeader(group.name, topSpace = DesignTokens.Space.SM_DP))
        body.addView(card(windowRows))
    }

    /**
     * Loading, empty and no-results: the small C11 variant. A centred body line in text.secondary
     * (a C13 spinner in fg.secondary above it while busy) and, where a retry helps, a secondary
     * Refresh List. No featured icon and never a primary.
     */
    private fun status(body: LinearLayout, message: String, busy: Boolean, again: Boolean) {
        if (busy) {
            body.addView(ProgressBar(activity).apply {
                isIndeterminate = true
                contentDescription = message
                indeterminateTintList = ColorStateList.valueOf(DesignTokens.Fg.SECONDARY)
            }, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply { gravity = Gravity.CENTER_HORIZONTAL })
        }
        body.addView(text(message, DesignTokens.Text.SECONDARY, GalaxyType.BODY).apply {
            contentDescription = message
            gravity = Gravity.CENTER_HORIZONTAL
            textAlignment = View.TEXT_ALIGNMENT_CENTER
            val pad = dp(DesignTokens.Space.MD_DP)
            setPadding(0, pad, 0, pad)
        }, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT,
        ))
        if (again) {
            val button = Button(activity)
            button.tag = FocusKey("refresh")
            button.text = "Refresh List"
            button.contentDescription = "Refresh List"
            GalaxyStyles.button(button, ButtonHierarchy.SECONDARY)
            button.setOnClickListener { request() }
            body.addView(button, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ))
        }
    }

    private fun pager(capturedOffer: String): View {
        val line = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
        }
        val loading = requestedPage != null
        val previous = page - 1
        val next = page + 1
        line.addView(pageButton("Previous", "Previous page", enabled = page > 0 && !loading) {
            onPage(previous, capturedOffer)
        }.also { it.tag = FocusKey("pager:prev") })
        line.addView(text("Page ${page + 1} of $pageCount", DesignTokens.Text.SECONDARY, 14f).apply {
            gravity = Gravity.CENTER
            contentDescription = "Page ${page + 1} of $pageCount"
        }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        line.addView(pageButton("Next", "Next page", enabled = page + 1 < pageCount && !loading) {
            onPage(next, capturedOffer)
        }.also { it.tag = FocusKey("pager:next") })
        return line
    }

    private fun pageButton(label: String, description: String, enabled: Boolean, action: () -> Unit): Button {
        val button = Button(activity)
        button.text = label
        button.contentDescription = description
        button.isAllCaps = false
        button.isEnabled = enabled
        GalaxyChrome.action(button, GalaxyChrome.Tone.TEXT, palette = DesignTokens.Palette.dark)
        button.setOnClickListener { if (enabled) action() }
        return button
    }

    private fun row(title: String, detail: String?, icon: View? = null, accessory: Boolean = true,
                    clickable: Boolean = true, selected: Boolean = false, hidden: Boolean = false,
                    badge: String? = null, action: () -> Unit): View {
        val box = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            minimumHeight = dp(if (detail.isNullOrEmpty()) DesignTokens.MinTarget.ANDROID else DesignTokens.Layout.ROW_MIN_HEIGHT_DP)
            gravity = Gravity.CENTER_VERTICAL
            val gutter = dp(DesignTokens.Layout.GUTTER_DP)
            val vertical = dp(DesignTokens.Space.SM_DP)
            setPadding(gutter, vertical, gutter, vertical)
            isClickable = clickable
            isFocusable = true
            isSelected = selected
            contentDescription = listOfNotNull(title, detail?.takeIf { it.isNotEmpty() },
                "Hidden".takeIf { hidden }).joinToString(", ")
            val fill = if (selected) {
                GalaxyChrome.surface(activity, color = DesignTokens.Bg.BRAND_SUBTLE,
                    radiusDp = DesignTokens.Layout.CONTROL_RADIUS_DP)
            } else {
                null
            }
            if (clickable) {
                background = RippleDrawable(ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY), fill, null)
                setOnClickListener { action() }
            } else if (fill != null) {
                background = fill
            }
        }
        val slot = dp(DesignTokens.Layout.ICON_SLOT_DP)
        box.addView(icon ?: View(activity), LinearLayout.LayoutParams(slot, slot).apply {
            marginEnd = dp(DesignTokens.Layout.ICON_GAP_DP)
        })
        val labels = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            addView(text(title, DesignTokens.Text.PRIMARY, GalaxyType.HEADLINE))
            // The count badge carries "N windows", so the detail line does not repeat it.
            if (!detail.isNullOrEmpty() && detail != badge) {
                addView(text(detail, DesignTokens.Text.SECONDARY, GalaxyType.CALLOUT))
            }
            if (hidden) addView(GalaxyStyles.badge(activity, "Hidden"), LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply { topMargin = dp(DesignTokens.Layout.LINE_GAP_DP) })
        }
        box.addView(labels, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        if (!badge.isNullOrEmpty()) {
            box.addView(GalaxyStyles.badge(activity, badge).apply {
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            }, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply { marginStart = dp(DesignTokens.Layout.ICON_GAP_DP) })
        }
        val accessorySlot = FrameLayout(activity).apply {
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            if (accessory) addView(Chevron(activity), FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
            ))
        }
        box.addView(accessorySlot, LinearLayout.LayoutParams(
            dp(DesignTokens.Layout.ACCESSORY_SLOT_DP),
            dp(DesignTokens.Layout.ACCESSORY_SLOT_DP),
        ).apply {
            marginStart = dp(DesignTokens.Layout.ICON_GAP_DP)
        })
        return box
    }

    private fun bitmap(encoded: String?): Bitmap? {
        val png = WindowPicker.iconPng(encoded) ?: return null
        return BitmapFactory.decodeByteArray(png, 0, png.size)
    }

    private fun iconView(bitmap: Bitmap?): View {
        if (bitmap != null) return ImageView(activity).apply {
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            scaleType = ImageView.ScaleType.FIT_CENTER
            setImageBitmap(bitmap)
            background = GalaxyChrome.surface(activity, color = DesignTokens.Bg.CONTROL,
                radiusDp = DesignTokens.Layout.CONTROL_RADIUS_DP)
            outlineProvider = ViewOutlineProvider.BACKGROUND
            clipToOutline = true
        }
        return FrameLayout(activity).apply {
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            val size = dp(DesignTokens.Space.LG_DP)
            val outline = View(activity).apply {
                background = GradientDrawable().apply {
                    setColor(android.graphics.Color.TRANSPARENT)
                    cornerRadius = dp(DesignTokens.Space.XS_DP).toFloat()
                    setStroke(dp(DesignTokens.Layout.HAIRLINE_DP), DesignTokens.Text.PRIMARY)
                }
            }
            addView(outline, FrameLayout.LayoutParams(size, size, Gravity.CENTER))
        }
    }

    private fun text(value: String, color: Int, size: Float) = TextView(activity).apply {
        text = value
        setTextColor(color)
        textSize = size
        setPadding(0, dp(DesignTokens.Space.XS_DP), 0, dp(DesignTokens.Space.XS_DP))
    }

    private fun text(value: String, color: Int, role: GalaxyType) = TextView(activity).apply {
        text = value
        setTextColor(color)
        role.style(this)
        setPadding(0, dp(DesignTokens.Space.XS_DP), 0, dp(DesignTokens.Space.XS_DP))
    }

    /** Pane height for a modal. The inline host uses the measure spec, never the stream pane behind it. */
    private fun offeredPaneHeightPx(heightMeasureSpec: Int): Int {
        if (!inline) {
            val pane = dialogWorkspace()
            if (pane != null && pane.height() > 0) return pane.height()
            val windowHeight = runCatching { activity.windowManager.currentWindowMetrics.bounds.height() }.getOrDefault(0)
            if (windowHeight > 0) return windowHeight
        }
        if (View.MeasureSpec.getMode(heightMeasureSpec) == View.MeasureSpec.UNSPECIFIED) return 0
        return View.MeasureSpec.getSize(heightMeasureSpec)
    }

    private fun appTag(group: WindowPicker.AppGroup) = "app:${group.key}"

    private fun windowTag(id: String) = "win:$id"

    private fun captureScrollAnchors() {
        val root = chooserScroll ?: return
        val appScroll = (root.findTagged(APP_SCROLL) as? ScrollView) ?: if (drill == null) root else null
        val winScroll = (root.findTagged(WINDOW_SCROLL) as? ScrollView) ?: if (drill != null) root else null
        if (appScroll != null && !pendingAppRestore && appScroll.height > 0) {
            appAnchor = when {
                appScroll.scrollY <= 0 -> ScrollAnchor.Top
                else -> visibleAnchor(appScroll, "app:")
                    ?: visibleAnchor(appScroll, "card:")?.takeIf { !containsTagPrefix(appScroll, "app:") }
            }
        }
        if (winScroll != null && !pendingWindowRestore && !revealWindowTop && winScroll.height > 0) {
            windowAnchor = if (winScroll.scrollY <= 0) ScrollAnchor.Top else visibleAnchor(winScroll, "win:")
        }
    }

    private fun armScrollRestore() {
        pendingAppRestore = appAnchor != null
        pendingWindowRestore = !revealWindowTop && windowAnchor != null
    }

    private fun visibleAnchor(scroll: ScrollView, prefix: String): ScrollAnchor.Row? {
        if (scroll.height <= 0) return null
        var bestTag: String? = null
        var bestTop = Int.MAX_VALUE
        fun walk(view: View) {
            val tag = view.tag as? String
            if (tag != null && tag.startsWith(prefix) && view.height > 0 && view !== scroll) {
                val rect = Rect(0, 0, view.width, view.height)
                scroll.offsetDescendantRectToMyCoords(view, rect)
                val top = rect.top - scroll.scrollY
                if (top + view.height > 0 && top < scroll.height && top < bestTop) {
                    bestTop = top
                    bestTag = tag
                }
            }
            if (view is ViewGroup) {
                for (index in 0 until view.childCount) walk(view.getChildAt(index))
            }
        }
        walk(scroll)
        return bestTag?.let { ScrollAnchor.Row(it, bestTop) }
    }

    private fun ScrollView.scrollToAnchor(anchor: ScrollAnchor?) {
        when (anchor) {
            null -> Unit
            ScrollAnchor.Top -> scrollTo(0, 0)
            is ScrollAnchor.Row -> {
                val target = findTagged(anchor.tag) ?: return
                val rect = Rect(0, 0, target.width, target.height)
                offsetDescendantRectToMyCoords(target, rect)
                scrollTo(0, (rect.top - anchor.offsetInViewport).coerceAtLeast(0))
            }
        }
    }

    private fun containsTagPrefix(root: View, prefix: String): Boolean {
        val tag = root.tag as? String
        if (tag != null && tag.startsWith(prefix)) return true
        if (root is ViewGroup) {
            for (index in 0 until root.childCount) {
                if (containsTagPrefix(root.getChildAt(index), prefix)) return true
            }
        }
        return false
    }

    private fun View.findTagged(tag: String): View? {
        if (this.tag == tag) return this
        if (this is ViewGroup) {
            for (index in 0 until childCount) {
                getChildAt(index).findTagged(tag)?.let { return it }
            }
        }
        return null
    }

    private fun captureFocus(focused: View): SavedFocus? {
        val rail = previewRail
        if (rail != null && isDescendant(focused, rail)) {
            val visibleChoice = rail.focusedVisibleChoiceId() ?: return null
            return SavedFocus(focused, FocusKey("preview:$visibleChoice"), focused.isFocusableInTouchMode, wasVisible = true)
        }
        val key = focusKeyOf(focused)
        val fallbackWindowId = if (key != null && key.id.startsWith("app:")) {
            drill?.let { selected ->
                WindowPicker.groups(rows).firstOrNull { it.key == selected }?.windows?.firstOrNull()?.id
            }
        } else null
        return SavedFocus(
            focused, key, focused.isFocusableInTouchMode,
            wasVisible = isVisibleInScroll(focused),
            fallbackWindowId = fallbackWindowId,
        )
    }

    private fun focusKeyOf(view: View): FocusKey? {
        (view.tag as? FocusKey)?.let { return it }
        val tag = view.tag as? String ?: return null
        if (tag.startsWith("app:") || tag.startsWith("win:") || tag.startsWith("card:") || tag.startsWith("segment:")) {
            return FocusKey(tag)
        }
        return null
    }

    private fun restoreFocus(saved: SavedFocus?) {
        keepFocusedVisible = false
        if (saved == null) return
        if (saved.view.isAttachedToWindow && saved.view.hasFocus()) return
        val column = chooserColumn ?: return
        val key = saved.key ?: return
        if (key.id.startsWith("preview:")) {
            previewRail?.focusChoice(key.id.removePrefix("preview:"), saved.touchFocusable)
            return
        }
        val target = findFocusTarget(column, key)
            ?: saved.fallbackWindowId?.let { id -> findFocusTarget(column, FocusKey(windowTag(id))) }
            ?: return
        if (!target.isAttachedToWindow || !target.isFocusable || !target.isEnabled) return
        if (saved.touchFocusable && !target.isFocusableInTouchMode) {
            target.isFocusableInTouchMode = true
        }
        if (target.requestFocus() && saved.wasVisible && isDescendant(target, listHost)) {
            keepFocusedVisible = true
        }
    }

    private fun scrollAncestorOf(view: View): ScrollView? {
        var current = view.parent
        while (current is View) {
            if (current is ScrollView) return current
            current = current.parent
        }
        return null
    }

    private fun isVisibleInScroll(view: View): Boolean {
        val scroll = scrollAncestorOf(view) ?: return false
        if (scroll.height <= 0 || view.height <= 0) return false
        val rect = Rect(0, 0, view.width, view.height)
        scroll.offsetDescendantRectToMyCoords(view, rect)
        val top = rect.top - scroll.scrollY
        return top + view.height > 0 && top < scroll.height
    }

    private fun ScrollView.ensureFocusedVisible() {
        val focused = findFocus() ?: return
        if (focused === this || height <= 0 || focused.height <= 0) return
        val rect = Rect(0, 0, focused.width, focused.height)
        offsetDescendantRectToMyCoords(focused, rect)
        val top = rect.top - scrollY
        val bottom = rect.bottom - scrollY
        when {
            top < 0 -> scrollTo(0, rect.top.coerceAtLeast(0))
            bottom > height -> scrollTo(0, (rect.bottom - height).coerceAtLeast(0))
        }
    }

    private fun findFocusTarget(root: View, key: FocusKey): View? {
        val id = key.id
        if (id.startsWith("app:")) {
            root.findViewWithTag<View>(key)?.takeIf { it.isFocusable }?.let { return it }
            return root.findViewWithTag<View>(id)?.takeIf { it.isFocusable }
        }
        if (id.startsWith("win:") || id.startsWith("card:") || id.startsWith("segment:")) {
            return root.findViewWithTag<View>(id)?.takeIf { it.isFocusable }
        }
        return root.findViewWithTag<View>(key)?.takeIf { it.isFocusable }
    }

    private fun isDescendant(view: View, ancestor: View?): Boolean {
        if (ancestor == null) return false
        var current: View? = view
        while (current != null) {
            if (current === ancestor) return true
            current = current.parent as? View
        }
        return false
    }

    /** Card grid for every non-gallery width. Compact keeps the rows under it. A wide pane stops at the grid. */
    private fun mountPickerCardGrid(
        body: LinearLayout,
        phase: WindowPicker.Phase,
        capturedOffer: String?,
        query: String,
    ) {
        val grid = pickerCardGrid ?: PickerCardGrid(activity).also { pickerCardGrid = it }
        (grid.parent as? ViewGroup)?.takeIf { it !== body }?.removeView(grid)
        if (grid.parent == null) {
            body.addView(grid, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply { bottomMargin = dp(DesignTokens.Space.MD_DP) })
        }
        grid.render(
            PickerCardBoard.Input(
                phase, rows, query, installed, searching, searchFailure, capturedOffer, note, supportsAllApps,
            ),
            previewCards.orEmpty(),
            choose = { id -> capturedOffer?.let { choose(id, it) } },
            refresh = { manual ->
                if (manual || (drill == null && !searching && queryField?.isFocused != true)) {
                    requestPreviews()
                    request()
                }
            },
            catalog = onCatalog,
            catalogChoice = levelsBeside && !galleryOnly && supportsAllApps,
        )
    }

    private fun dismissView() {
        val current = dialog ?: return
        current.setOnCancelListener(null)
        current.setOnDismissListener(null)
        current.dismiss()
        dialog = null
    }

    private fun dp(value: Int): Int = (value * activity.resources.displayMetrics.density).toInt().coerceAtLeast(1)

    /** Trailing chevron in the reserved accessory slot. Decorative; the row label is the name. */
    private class Chevron(context: android.content.Context) : View(context) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeCap = Paint.Cap.ROUND
            strokeJoin = Paint.Join.ROUND
            color = DesignTokens.Fg.SECONDARY
        }

        override fun onDraw(canvas: Canvas) {
            paint.strokeWidth = (1.5f * resources.displayMetrics.density).coerceAtLeast(1f)
            val insetX = width * 0.34f
            val insetY = height * 0.30f
            val path = Path().apply {
                moveTo(insetX, insetY)
                lineTo(width - insetX, height / 2f)
                lineTo(insetX, height - insetY)
            }
            if (layoutDirection == LAYOUT_DIRECTION_RTL) {
                val saved = canvas.save()
                canvas.scale(-1f, 1f, width / 2f, height / 2f)
                canvas.drawPath(path, paint)
                canvas.restoreToCount(saved)
            } else {
                canvas.drawPath(path, paint)
            }
        }
    }
}

/** One renderer for the gallery and the compact image-led rail above the mirror. */
internal class PickerPreviewRail(
    context: Context,
    private val compact: Boolean,
    private val onChoose: ((String, String) -> Unit)? = null,
    private val canChoose: (WindowPicker.Choice) -> Boolean = { true },
) : HorizontalScrollView(context) {
    private val track = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        clipChildren = false
        clipToPadding = false
    }
    private var offer: String? = null
    private var actionsEnabled = true
    private data class ScrollAnchor(val tag: String, val fraction: Float)
    private var lastCardWidth = 0
    private var lastGap = 0
    private var pendingAnchor: ScrollAnchor? = null
    private val regularStrip get() = resources.configuration.screenWidthDp >= 600
    private val previewWidth get() = dp(if (compact) { if (regularStrip) 104 else 92 } else 144)
    private val cardWidth get() = previewWidth + 2 * inset
    private val gap get() = dp(if (compact) { if (regularStrip) 4 else 2 } else DesignTokens.Space.SM_DP)
    private val imageHeight get() = dp(if (compact) { if (regularStrip) 66 else 58 } else 88)
    private val inset get() = dp(if (compact) 6 else DesignTokens.Space.SM_DP)
    private val stripPadding get() = dp(10)
    private val titleGap get() = dp(DesignTokens.Space.XS_DP)

    val hasCards get() = track.childCount > 0
    val compactMinimumWidth get() = 2 * cardWidth + gap
    val compactMinimumHeight get() = imageHeight + 2 * stripPadding

    init {
        isFocusable = false
        if (compact) {
            isHorizontalScrollBarEnabled = false
            overScrollMode = OVER_SCROLL_NEVER
            clipChildren = false
            clipToPadding = false
            setPadding(0, stripPadding, 0, stripPadding)
        }
        addView(track)
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val nextCardWidth = cardWidth
        val nextGap = gap
        if (lastCardWidth > 0 && (lastCardWidth != nextCardWidth || lastGap != nextGap) &&
            pendingAnchor == null && width > 0 && scrollX > 0) {
            pendingAnchor = visibleCardAnchor(lastCardWidth + lastGap)
        }
        lastCardWidth = nextCardWidth
        lastGap = nextGap
        for (index in 0 until track.childCount) {
            val child = track.getChildAt(index) as? PreviewCard ?: continue
            (child.layoutParams as LinearLayout.LayoutParams).apply {
                width = nextCardWidth
                marginEnd = nextGap
            }
            child.updateMetrics()
        }
        super.onMeasure(widthMeasureSpec, heightMeasureSpec)
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        super.onLayout(changed, l, t, r, b)
        val anchor = pendingAnchor ?: return
        pendingAnchor = null
        val card = track.findViewWithTag<PreviewCard>(anchor.tag) ?: return
        val stride = (cardWidth + gap).coerceAtLeast(1)
        val target = (card.left + (anchor.fraction * stride).toInt()).coerceAtLeast(0)
        scrollTo(target, 0)
    }

    /** Choice id of the focused thumbnail when on screen; ignores off-screen focus so reflow does not yank the rail back. */
    fun focusedVisibleChoiceId(): String? {
        val focused = findFocus() ?: return null
        val card = previewCardFor(focused) ?: return null
        if (width > 0 && (card.right <= scrollX || card.left >= scrollX + width)) return null
        return card.tag as? String
    }

    /** Restores keyboard focus to [choiceId] when it is focusable and on screen. */
    fun focusChoice(choiceId: String, touchFocusable: Boolean): Boolean {
        val card = track.findViewWithTag<PreviewCard>(choiceId) ?: return false
        if (!card.isFocusable || !card.isEnabled || !card.isAttachedToWindow) return false
        if (width > 0 && (card.right <= scrollX || card.left >= scrollX + width)) return false
        if (touchFocusable && !card.isFocusableInTouchMode) card.isFocusableInTouchMode = true
        return card.requestFocus()
    }

    private fun previewCardFor(view: View): PreviewCard? {
        var current: View? = view
        while (current != null && current !== this) {
            if (current is PreviewCard) return current
            current = current.parent as? View
        }
        return null
    }

    private fun visibleCardAnchor(previousStride: Int): ScrollAnchor? {
        val stride = previousStride.coerceAtLeast(1)
        for (index in 0 until track.childCount) {
            val child = track.getChildAt(index) as? PreviewCard ?: continue
            val tag = child.tag as? String ?: continue
            if (child.right > scrollX) {
                return ScrollAnchor(tag, (scrollX - child.left).toFloat() / stride)
            }
        }
        return null
    }

    fun show(offer: String?, choices: List<WindowPicker.Choice>, cards: Map<String, PickerPreviews.Card>) {
        actionsEnabled = true
        val replacement = this.offer != offer
        this.offer = offer
        if (replacement) {
            pendingAnchor = null
            val now = SystemClock.uptimeMillis()
            val cancel = MotionEvent.obtain(now, now, MotionEvent.ACTION_CANCEL, 0f, 0f, 0)
            dispatchTouchEvent(cancel)
            cancel.recycle()
            for (index in 0 until track.childCount) track.getChildAt(index).cancelPendingInputEvents()
        }
        if (offer == null || cards.isEmpty()) {
            pendingAnchor = null
            track.removeAllViews()
            scrollTo(0, 0)
            return
        }
        if (replacement && !compact) {
            track.removeAllViews()
            scrollTo(0, 0)
        }
        var position = 0
        for (group in WindowPicker.groups(choices)) {
            for (choice in group.windows) {
                val card = cards[choice.id] ?: continue
                val existing = track.findViewWithTag<PreviewCard>(choice.id)
                val reused = if (replacement && compact) track.getChildAt(position) as? PreviewCard else null
                val view = existing ?: reused ?: PreviewCard(group.name, choice)
                view.bindIdentity(group.name, group.iconPNG, choice)
                view.updateAction(choice, offer)
                if (!view.show(card)) {
                    if (view.parent === track) track.removeView(view)
                    continue
                }
                if (view.parent !== track) {
                    track.addView(view, position, LinearLayout.LayoutParams(cardWidth, LinearLayout.LayoutParams.WRAP_CONTENT).apply {
                        marginEnd = gap
                    })
                } else if (track.indexOfChild(view) != position) {
                    track.removeView(view)
                    track.addView(view, position)
                }
                position++
            }
        }
        while (track.childCount > position) track.removeViewAt(track.childCount - 1)
    }

    /** Keep the last preview pixels while their replacement is loading, with no stale actions. */
    fun suspendActions() {
        actionsEnabled = false
        for (index in 0 until track.childCount) {
            val child = track.getChildAt(index)
            child.isEnabled = false
        }
    }

    private inner class PreviewCard(appName: String, choice: WindowPicker.Choice) : LinearLayout(context) {
        private var title = choice.rowTitle()
        private var name = "$title, $appName"
        private var badgeIcon: ImageView? = null
        private var badgeFallback: TextView? = null
        private var badgeEncoded: String? = null
        private lateinit var imageFrame: FrameLayout
        private lateinit var imagePanel: FrameLayout
        private var badgeFrame: FrameLayout? = null
        /** C15 caption plate under a regular card: clear at rest, bg.brandSubtle while selected. */
        private var plate: LinearLayout? = null
        private var plateTitle: TextView? = null
        private var selectedLook: Boolean? = null
        private val picture = ImageView(context).apply {
            scaleType = if (compact) ImageView.ScaleType.CENTER_CROP else ImageView.ScaleType.FIT_CENTER
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        private val fallback = caption("", DesignTokens.Text.SECONDARY, 12f).apply {
            gravity = Gravity.CENTER
            minimumHeight = imageHeight
            if (compact) {
                isSingleLine = true
                ellipsize = TextUtils.TruncateAt.END
            }
        }
        private var displayed: PickerPreviews.Card? = null

        init {
            orientation = LinearLayout.VERTICAL
            background = if (compact) null else GalaxyChrome.surface(context, color = DesignTokens.Bg.SURFACE)
            foreground = RippleDrawable(ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY), null,
                GalaxyChrome.surface(context, radiusDp = if (compact && !regularStrip) 9 else 10))
            outlineProvider = ViewOutlineProvider.BACKGROUND
            clipToOutline = !compact
            clipChildren = !compact
            clipToPadding = false
            tag = choice.id
            tooltipText = name
            setPaddingRelative(inset, if (compact) 0 else inset, inset, if (compact) 0 else inset)
            addView(FrameLayout(context).apply {
                imageFrame = this
                clipChildren = false
                clipToPadding = false
                addView(FrameLayout(context).apply {
                    imagePanel = this
                    background = GradientDrawable().apply {
                        setColor(DesignTokens.Bg.CONTROL)
                        cornerRadius = dp(if (compact && !regularStrip) 9 else 10).toFloat()
                        setStroke(dp(DesignTokens.Layout.HAIRLINE_DP), DesignTokens.Border.SECONDARY)
                    }
                    outlineProvider = ViewOutlineProvider.BACKGROUND
                    clipToOutline = true
                    addView(picture, FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT,
                        FrameLayout.LayoutParams.MATCH_PARENT))
                    addView(fallback, FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT,
                        FrameLayout.LayoutParams.MATCH_PARENT))
                }, FrameLayout.LayoutParams(previewWidth, imageHeight))
                if (compact) {
                    addView(FrameLayout(context).apply {
                        badgeFrame = this
                        background = GalaxyChrome.surface(context, color = DesignTokens.Bg.SURFACE, radiusDp = 9)
                        setPadding(dp(2), dp(2), dp(2), dp(2))
                        addView(caption(appName.take(2), DesignTokens.Text.PRIMARY, 10f).apply {
                            badgeFallback = this
                            gravity = Gravity.CENTER
                            background = GalaxyChrome.surface(context, color = DesignTokens.Bg.CONTROL,
                                radiusDp = 7)
                        }, FrameLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
                        addView(ImageView(context).apply {
                            badgeIcon = this
                            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
                            scaleType = ImageView.ScaleType.FIT_CENTER
                            visibility = GONE
                            background = GalaxyChrome.surface(context, color = DesignTokens.Bg.CONTROL,
                                radiusDp = 7)
                            outlineProvider = ViewOutlineProvider.BACKGROUND
                            clipToOutline = true
                        }, FrameLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
                    }, FrameLayout.LayoutParams(dp(28), dp(28)).apply {
                        marginStart = -dp(6)
                        topMargin = imageHeight - dp(22)
                    })
                }
            }, LinearLayout.LayoutParams(previewWidth, imageHeight))
            if (!compact) {
                val plateView = LinearLayout(context).apply {
                    plate = this
                    orientation = LinearLayout.VERTICAL
                    val padX = dp(DesignTokens.Space.XS_DP)
                    setPaddingRelative(padX, 0, padX, 0)
                }
                plateView.addView(caption(title, DesignTokens.Text.PRIMARY, 14f).apply {
                    plateTitle = this
                    maxLines = 2
                    ellipsize = TextUtils.TruncateAt.END
                    GalaxyType.CALLOUT.style(this, weight = 600)
                }, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT,
                ))
                plateView.addView(caption(appName, DesignTokens.Text.SECONDARY, 12f).apply {
                    GalaxyType.CAPTION.style(this)
                    isSingleLine = true
                    ellipsize = TextUtils.TruncateAt.END
                })
                addView(plateView, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT,
                ).apply { topMargin = titleGap })
            }
            applySelectedLook(false)
        }

        override fun onFocusChanged(gainFocus: Boolean, direction: Int, previouslyFocusedRect: Rect?) {
            super.onFocusChanged(gainFocus, direction, previouslyFocusedRect)
            applySelectedLook(gainFocus || isSelected)
        }

        override fun setSelected(selected: Boolean) {
            super.setSelected(selected)
            applySelectedLook(selected || isFocused)
        }

        /** C15: selected is a border.focus ring on the thumbnail plus a bg.brandSubtle caption plate. */
        private fun applySelectedLook(on: Boolean) {
            if (selectedLook == on) return
            selectedLook = on
            (imagePanel.background as? GradientDrawable)?.setStroke(
                dp(if (on) DesignTokens.Component.Focus.RING_DP else DesignTokens.Layout.HAIRLINE_DP),
                if (on) DesignTokens.Border.FOCUS else DesignTokens.Border.SECONDARY,
            )
            plate?.background = if (on) {
                GalaxyChrome.surface(context, color = DesignTokens.Bg.BRAND_SUBTLE, radiusDp = DesignTokens.Radius.SM_DP)
            } else {
                null
            }
            plateTitle?.setTextColor(if (on) DesignTokens.Text.BRAND else DesignTokens.Text.PRIMARY)
        }

        fun updateMetrics() {
            imageFrame.layoutParams.width = previewWidth
            imageFrame.layoutParams.height = imageHeight
            imagePanel.layoutParams.width = previewWidth
            imagePanel.layoutParams.height = imageHeight
            badgeFrame?.let { (it.layoutParams as FrameLayout.LayoutParams).topMargin = imageHeight - dp(22) }
            fallback.minimumHeight = imageHeight
            (imagePanel.background as? GradientDrawable)?.cornerRadius = dp(if (compact && !regularStrip) 9 else 10).toFloat()
        }

        fun bindIdentity(appName: String, iconPNG: String?, choice: WindowPicker.Choice) {
            if (tag != choice.id) {
                tag = choice.id
                title = choice.rowTitle()
                name = "$title, $appName"
                tooltipText = name
                badgeFallback?.text = appName.take(2)
                displayed = null
            }
            if (badgeEncoded != iconPNG) {
                badgeEncoded = iconPNG
                val png = WindowPicker.iconPng(iconPNG)
                val icon = png?.let { BitmapFactory.decodeByteArray(it, 0, it.size) }
                badgeIcon?.setImageBitmap(icon)
                badgeIcon?.visibility = if (icon == null) GONE else VISIBLE
                badgeFallback?.visibility = if (icon == null) VISIBLE else GONE
            }
        }

        fun updateAction(choice: WindowPicker.Choice, offer: String) {
            val choose = onChoose?.takeIf { canChoose(choice) }
            isEnabled = actionsEnabled
            setOnClickListener(if (choose != null) View.OnClickListener {
                if (actionsEnabled) choose(choice.id, offer)
            } else null)
            isFocusable = choose != null
            isClickable = choose != null
        }

        fun show(card: PickerPreviews.Card): Boolean {
            if (displayed == card) return true
            if (card.loading && displayed?.jpeg != null) return true
            val bitmap = card.jpeg?.let(::previewBitmap)
            val detail = card.offscreenDetail
            if (bitmap == null && detail == null && !card.loading) return false
            displayed = card
            picture.setImageBitmap(bitmap)
            picture.visibility = if (bitmap != null) View.VISIBLE else View.GONE
            fallback.visibility = if (bitmap == null) View.VISIBLE else View.GONE
            fallback.text = if (compact) title else detail?.let { "$it\nPreview unavailable" }
            contentDescription = when {
                card.loading -> "$name, Loading preview"
                bitmap == null -> "$name, $detail, Preview unavailable"
                detail != null -> "$name, $detail"
                else -> name
            }
            return true
        }
    }

    private fun caption(value: String, color: Int, size: Float) = TextView(context).apply {
        text = value
        setTextColor(color)
        textSize = size
        if (!compact) setPadding(0, titleGap, 0, titleGap)
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    private fun previewBitmap(bytes: ByteArray): Bitmap? {
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
        if (options.outWidth !in 1..320 || options.outHeight !in 1..320) return null
        options.inJustDecodeBounds = false
        options.inPreferredConfig = Bitmap.Config.RGB_565
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt().coerceAtLeast(1)
}
