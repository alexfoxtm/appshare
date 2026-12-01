package sill.android

import android.app.Activity
import android.app.AlertDialog
import android.content.res.ColorStateList
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.graphics.drawable.StateListDrawable
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.ViewOutlineProvider
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.RadioButton
import android.widget.RadioGroup
import android.widget.ScrollView
import android.widget.TextView
import sill.protocol.DesignTokens
import sill.protocol.RecentSharedApp
import sill.protocol.Surfaces
import sill.protocol.WindowPicker

/**
 * Native app list for a paired Mac. Opening it asks for the list; a row chooses that app.
 * One window chooses directly. Several windows show those exact titles. There is no approval step.
 * The Mac's opaque id never appears on screen.
 *
 * A host that advertised `allApps:1` shows Running and All Apps in this same list, either inline
 * under the session header or in the Choose App dialog. An older host keeps the dialog only.
 */
internal class WindowChoiceDialog(
    private val activity: Activity,
    private val dialogWorkspace: () -> android.graphics.Rect?,
) {
    private var dialog: AlertDialog? = null
    private var inlineHost: FrameLayout? = null
    private var inline = false
    private var phase: WindowPicker.Phase? = null
    private var rows: List<WindowPicker.Choice> = emptyList()
    private var page = 0
    private var pageCount = 1
    private var requestedPage: Int? = null
    private var drill: String? = null
    private var offer: String? = null
    private var choose: (String, String) -> Unit = { _, _ -> }
    private var request: () -> Unit = {}
    private var onPage: (Int, String) -> Unit = { _, _ -> }
    private var note: String? = null
    private var recentBundleID: String? = null
    private var supportsReopenLast = false
    private var installed = false
    private var supportsAllApps = false
    private var supportsSearch = false
    private var echoedQuery = ""
    private var searching = false
    private var searchFailure: String? = null
    private var onCatalog: (Boolean) -> Unit = {}
    private var onQuery: (String) -> Unit = {}
    private var cancel: () -> Unit = {}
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
    ) {
        bind(inline = false, host = null, phase, choices, page, pageCount, requestedPage, offer, note,
            onChoose, onRequest, onPage, onCancel, recentBundleID, supportsReopenLast, installed,
            supportsAllApps, onCatalog, supportsSearch, query, searching, searchFailure, onQuery)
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
    ) {
        bind(inline = true, host = host, phase, choices, page, pageCount, requestedPage, offer, note,
            onChoose, onRequest, onPage, onCancel = {}, recentBundleID, supportsReopenLast, installed,
            supportsAllApps, onCatalog, supportsSearch, query, searching, searchFailure, onQuery)
    }

    /** The search field has focus, so a hardware key belongs to it rather than the shared Mac. */
    fun searchFocused(): Boolean = queryField?.isFocused == true

    /** System Back pops the inline app's window list before leaving the connected session. */
    fun navigateBack(): Boolean {
        if (!inline || inlineHost?.isShown != true || drill == null) return false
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
        inline = false
        inlineHost = null
        phase = null
        rows = emptyList()
        page = 0
        pageCount = 1
        requestedPage = null
        offer = null
        note = null
        recentBundleID = null
        supportsReopenLast = false
        installed = false
        supportsAllApps = false
        supportsSearch = false
        echoedQuery = ""
        searching = false
        searchFailure = null
        drill = null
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
        choose = { _, _ -> }
        request = {}
        onPage = { _, _ -> }
        onCatalog = {}
        onQuery = {}
        cancel = {}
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
    ) {
        if (activity.isFinishing || activity.isDestroyed) return
        choose = onChoose
        request = onRequest
        this.onPage = onPage
        cancel = onCancel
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
            queryField?.setText("")
        }
        val same = this.inline == inline && this.phase == phase && rows == next &&
            this.offer == offer && this.page == page && this.pageCount == pageCount &&
            this.requestedPage == requestedPage && this.note == note &&
            this.recentBundleID == pinnedRecent && this.supportsReopenLast == reopen &&
            this.installed == installed && this.supportsAllApps == supportsAllApps &&
            this.supportsSearch == supportsSearch && this.echoedQuery == query &&
            this.searching == searching && this.searchFailure == searchFailure &&
            (if (inline) inlineHost === host && host?.childCount ?: 0 > 0 else dialog?.isShowing == true)
        if (this.page != page || this.pageCount != pageCount) drill = null
        this.inline = inline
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
        if (drill != null && WindowPicker.groups(rows).none { it.key == drill }) drill = null
        if (same) return
        present()
    }

    private fun present() {
        val phase = phase ?: return
        ensureColumn()
        refreshTabs()
        refreshSearch()
        publishList(phase)
        val title = if (searching) "Choose App" else {
            drill?.let { key -> WindowPicker.groups(rows).firstOrNull { it.key == key } }?.name ?: "Choose App"
        }
        val scroll = chooserScroll ?: return
        if (inline) {
            mountInline(scroll)
            return
        }
        mountDialog(scroll, title)
    }

    /** Tabs, the search field, and the list stay in one column so a tick does not rebuild the field. */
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
        val scroll = ScrollView(activity).apply {
            isFillViewport = true
            addView(column, FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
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
        if (!supportsAllApps) return
        val loading = phase == WindowPicker.Phase.PENDING || searching
        host.addView(catalogTabs(loading = loading), FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.WRAP_CONTENT,
        ).apply { bottomMargin = dp(DesignTokens.Space.SM_DP) })
    }

    private fun refreshSearch() {
        val host = searchHost ?: return
        if (!supportsSearch) {
            host.removeAllViews()
            searchRow = null
            queryField = null
            clearSearch = null
            searchButton = null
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
        searchButton?.isEnabled = !busy
        clearSearch?.isEnabled = !busy
        val field = queryField ?: return
        if (!field.isFocused && !searching && field.text?.toString() != echoedQuery) {
            field.setText(echoedQuery)
        }
    }

    private fun buildSearchRow(): LinearLayout {
        val field = EditText(activity).apply {
            hint = "Search apps and windows"
            contentDescription = "Search apps and windows"
            setText(echoedQuery)
            setSingleLine(true)
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            imeOptions = EditorInfo.IME_ACTION_SEARCH
            minHeight = dp(DesignTokens.MinTarget.ANDROID)
            setTextColor(DesignTokens.Neutral.TEXT)
            setHintTextColor(DesignTokens.Neutral.SUPPORTING)
            textSize = 16f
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
                }
            })
        }
        queryField = field
        val search = searchAction(android.R.drawable.ic_menu_search, "Search") { submitQuery() }
        searchButton = search
        val clear = searchAction(android.R.drawable.ic_menu_close_clear_cancel, "Clear search") {
            field.setText("")
            submitQuery()
        }.apply {
            visibility = if (field.text.isNullOrEmpty()) View.GONE else View.VISIBLE
        }
        clearSearch = clear
        return LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
            background = GalaxyChrome.surface(
                activity, color = DesignTokens.Neutral.CONTROL,
                radiusDp = DesignTokens.Space.XL_DP, outlined = true,
            )
            val size = dp(DesignTokens.MinTarget.ANDROID)
            addView(search, LinearLayout.LayoutParams(size, size))
            addView(field, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
            addView(clear, LinearLayout.LayoutParams(size, size))
        }
    }

    private fun searchAction(image: Int, label: String, action: () -> Unit): ImageButton =
        ImageButton(activity).apply {
            setImageResource(image)
            imageTintList = ColorStateList.valueOf(DesignTokens.Neutral.TEXT)
            contentDescription = label
            tooltipText = label
            background = RippleDrawable(
                ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY), null,
                GalaxyChrome.surface(activity, radiusDp = DesignTokens.Space.XL_DP),
            )
            val padding = dp(DesignTokens.Space.MD_DP)
            setPadding(padding, padding, padding, padding)
            setOnClickListener { action() }
        }

    /** Sends the field text to the host. The list itself is not filtered on this phone. */
    private fun submitQuery() {
        val field = queryField ?: return
        if (!field.isEnabled || searching) return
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
        val capturedOffer = offer
        val drilled = if (searching) null else {
            drill?.let { key -> WindowPicker.groups(rows).firstOrNull { it.key == key } }
        }
        val body = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        val failure = searchFailure
        when {
            searching -> status(body, WindowPicker.SEARCHING, busy = true, again = false)
            drilled != null -> windowList(body, drilled, capturedOffer)
            phase == WindowPicker.Phase.READY && rows.isNotEmpty() -> {
                if (!failure.isNullOrEmpty()) {
                    body.addView(text(failure, DesignTokens.Neutral.SUPPORTING, 16f).apply {
                        contentDescription = failure
                    })
                }
                appList(body, capturedOffer)
            }
            phase == WindowPicker.Phase.PENDING -> status(body, WindowPicker.PENDING_TEXT, busy = true, again = false)
            phase == WindowPicker.Phase.DENIED -> status(body, note ?: WindowPicker.DENIED_TEXT, busy = false, again = true)
            phase == WindowPicker.Phase.READY && !failure.isNullOrEmpty() ->
                status(body, failure, busy = false, again = false)
            phase == WindowPicker.Phase.READY && echoedQuery.isNotEmpty() ->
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
    }

    private fun mountInline(scroll: View) {
        dismissView()
        val host = inlineHost ?: return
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
            return
        }
        dismissView()
        val frame = dialogContainer ?: FrameLayout(activity).also { dialogContainer = it }
        (frame.parent as? ViewGroup)?.removeView(frame)
        if (scroll.parent !== frame) {
            (scroll.parent as? ViewGroup)?.removeView(scroll)
            frame.removeAllViews()
            frame.addView(scroll, FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
            ))
        }
        val created = AlertDialog.Builder(activity)
            .setTitle(title)
            .setView(frame)
            .setNegativeButton("Cancel") { _, _ -> cancel() }
            .setOnCancelListener { cancel() }
            .create()
        dialog = created
        GalaxyChrome.show(
            created, sheet = true, anchor = activity.window.decorView, workspace = dialogWorkspace, keyboardInput = true,
        )
        created.getButton(AlertDialog.BUTTON_NEGATIVE)?.contentDescription = "Cancel"
    }

    private fun catalogTabs(loading: Boolean): View {
        val track = RadioGroup(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
            background = GalaxyChrome.surface(
                activity, radiusDp = DesignTokens.Space.XL_DP, outlined = true,
            )
            val inset = dp(DesignTokens.Space.XS_DP)
            setPadding(inset, inset, inset, inset)
        }
        for (slot in Surfaces.SESSION_APP_CATALOG.filter { it.id == "running" || it.id == "allApps" }) {
            val allApps = slot.id == "allApps"
            val selected = installed == allApps
            val button = RadioButton(activity).apply {
                id = View.generateViewId()
                text = slot.label
                contentDescription = slot.label
                buttonDrawable = null
                gravity = Gravity.CENTER
                isAllCaps = false
                maxLines = 2
                textSize = 14f
                isChecked = selected
                isSelected = selected
                isEnabled = !loading
                minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
                minimumWidth = dp(DesignTokens.MinTarget.ANDROID)
                setPadding(dp(DesignTokens.Space.SM_DP), dp(DesignTokens.Space.XS_DP),
                    dp(DesignTokens.Space.SM_DP), dp(DesignTokens.Space.XS_DP))
                setTextColor(ColorStateList(
                    arrayOf(intArrayOf(android.R.attr.state_checked), intArrayOf()),
                    intArrayOf(DesignTokens.Neutral.TEXT, DesignTokens.Neutral.SUPPORTING),
                ))
                val fill = StateListDrawable().apply {
                    addState(intArrayOf(android.R.attr.state_checked), GalaxyChrome.surface(
                        activity, color = DesignTokens.Neutral.CONTROL,
                        radiusDp = DesignTokens.Space.XL_DP,
                    ))
                    addState(intArrayOf(), GalaxyChrome.surface(
                        activity, color = DesignTokens.Neutral.SURFACE,
                        radiusDp = DesignTokens.Space.XL_DP,
                    ))
                }
                background = RippleDrawable(
                    ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY), fill,
                    GalaxyChrome.surface(activity, radiusDp = DesignTokens.Space.XL_DP),
                )
                setOnCheckedChangeListener { _, checked ->
                    isSelected = checked
                    if (checked && !loading && installed != allApps) onCatalog(allApps)
                }
            }
            track.addView(button, RadioGroup.LayoutParams(0, RadioGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                if (allApps) marginStart = dp(DesignTokens.Space.XS_DP)
            })
        }
        return track
    }

    private fun appList(body: LinearLayout, capturedOffer: String?) {
        if (requestedPage != null) status(body, WindowPicker.PENDING_TEXT, busy = true, again = false)
        val groups = WindowPicker.groups(rows)
        val recent = RecentSharedApp.suggested(groups, recentBundleID, page = page,
            supportsReopenLast = supportsReopenLast)
        if (recent != null) {
            body.addView(sectionHeader("Last Shared", topSpace = DesignTokens.Space.XS_DP))
            body.addView(card(listOf(appRow(recent, capturedOffer))))
            val rest = groups.filter { it.key != recent.key }
            if (rest.isNotEmpty()) {
                body.addView(sectionHeader(WindowPicker.RUNNING_SECTION, topSpace = DesignTokens.Space.SM_DP))
                body.addView(card(rest.map { appRow(it, capturedOffer) }))
            }
        } else if (!installed && supportsAllApps && groups.isNotEmpty()) {
            body.addView(sectionHeader(WindowPicker.RUNNING_SECTION, topSpace = DesignTokens.Space.XS_DP))
            body.addView(card(groups.map { appRow(it, capturedOffer) }))
        } else {
            body.addView(card(groups.map { appRow(it, capturedOffer) }))
        }
        if (pageCount > 1 && capturedOffer != null) body.addView(pager(capturedOffer))
    }

    private fun card(rows: List<View>): View {
        val box = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = GalaxyChrome.surface(activity)
            outlineProvider = ViewOutlineProvider.BACKGROUND
            clipToOutline = true
        }
        rows.forEachIndexed { index, row ->
            if (index > 0) {
                box.addView(View(activity).apply {
                    setBackgroundColor(DesignTokens.Neutral.DIVIDER)
                    importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
                }, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    dp(DesignTokens.Layout.HAIRLINE_DP),
                ).apply {
                    marginStart = dp(DesignTokens.Layout.TEXT_RAIL_DP)
                })
            }
            box.addView(row)
        }
        return box
    }

    private fun appRow(group: WindowPicker.AppGroup, capturedOffer: String?): View {
        val only = group.windows.singleOrNull()?.id
        val key = group.key
        return row(group.name, WindowPicker.rowDetail(group), iconView(bitmap(group.iconPNG)), accessory = only == null) {
            if (only != null) {
                val token = capturedOffer ?: return@row
                choose(only, token)
            } else {
                drill = key
                present()
            }
        }
    }

    private fun sectionHeader(label: String, topSpace: Int): TextView =
        TextView(activity).apply {
            text = label
            setTextColor(DesignTokens.Neutral.SUPPORTING)
            textSize = 13f
            isAccessibilityHeading = true
            setPadding(0, dp(topSpace), 0, dp(DesignTokens.Space.XS_DP))
        }

    private fun windowList(body: LinearLayout, group: WindowPicker.AppGroup, capturedOffer: String?) {
        body.addView(row("Back", "All apps", accessory = false) {
            drill = null
            present()
        })
        val icon = bitmap(group.iconPNG)
        val windowRows = group.windows.map { window ->
            val id = window.id
            row(window.rowTitle(), window.actionDetail(), iconView(icon), accessory = false) {
                val token = capturedOffer ?: return@row
                choose(id, token)
            }
        }
        body.addView(sectionHeader(group.name, topSpace = DesignTokens.Space.SM_DP))
        body.addView(card(windowRows))
    }

    private fun status(body: LinearLayout, message: String, busy: Boolean, again: Boolean) {
        if (busy) {
            body.addView(ProgressBar(activity).apply {
                isIndeterminate = true
                contentDescription = message
            }, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply { gravity = Gravity.CENTER_HORIZONTAL })
        }
        body.addView(text(message, if (busy) DesignTokens.Neutral.TEXT else DesignTokens.Neutral.SUPPORTING, 16f).apply {
            contentDescription = message
        })
        if (again) {
            val button = Button(activity)
            button.text = "Refresh List"
            button.contentDescription = "Refresh List"
            button.isAllCaps = false
            GalaxyChrome.action(button, GalaxyChrome.Tone.TONAL)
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
        })
        line.addView(text("Page ${page + 1} of $pageCount", DesignTokens.Neutral.SUPPORTING, 14f).apply {
            gravity = Gravity.CENTER
            contentDescription = "Page ${page + 1} of $pageCount"
        }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        line.addView(pageButton("Next", "Next page", enabled = page + 1 < pageCount && !loading) {
            onPage(next, capturedOffer)
        })
        return line
    }

    private fun pageButton(label: String, description: String, enabled: Boolean, action: () -> Unit): Button {
        val button = Button(activity)
        button.text = label
        button.contentDescription = description
        button.isAllCaps = false
        button.isEnabled = enabled
        GalaxyChrome.action(button, GalaxyChrome.Tone.TEXT)
        button.setOnClickListener { if (enabled) action() }
        return button
    }

    private fun row(title: String, detail: String?, icon: View? = null, accessory: Boolean = true, action: () -> Unit): View {
        val box = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            minimumHeight = dp(DesignTokens.Layout.ROW_MIN_HEIGHT_DP)
            gravity = Gravity.CENTER_VERTICAL
            val gutter = dp(DesignTokens.Layout.GUTTER_DP)
            val vertical = dp(DesignTokens.Space.SM_DP)
            setPadding(gutter, vertical, gutter, vertical)
            isClickable = true
            isFocusable = true
            contentDescription = if (detail.isNullOrEmpty()) title else "$title, $detail"
            background = RippleDrawable(ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY), null, null)
            setOnClickListener { action() }
        }
        val slot = dp(DesignTokens.Layout.ICON_SLOT_DP)
        box.addView(icon ?: View(activity), LinearLayout.LayoutParams(slot, slot).apply {
            marginEnd = dp(DesignTokens.Layout.ICON_GAP_DP)
        })
        val labels = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            addView(text(title, DesignTokens.Neutral.TEXT, 16f))
            if (!detail.isNullOrEmpty()) addView(text(detail, DesignTokens.Neutral.SUPPORTING, 14f))
        }
        box.addView(labels, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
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
            background = GalaxyChrome.surface(activity, color = DesignTokens.Neutral.CONTROL,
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
                    setStroke(dp(DesignTokens.Layout.HAIRLINE_DP), DesignTokens.Neutral.TEXT)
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
            color = DesignTokens.Neutral.SUPPORTING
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
            canvas.drawPath(path, paint)
        }
    }
}
