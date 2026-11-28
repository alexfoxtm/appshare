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
import android.view.Gravity
import android.view.View
import android.view.ViewOutlineProvider
import android.widget.Button
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.ScrollView
import android.widget.TextView
import sill.protocol.DesignTokens
import sill.protocol.RecentSharedApp
import sill.protocol.WindowPicker

/**
 * Native app list for a paired Mac. Opening it asks for the list; a row chooses that app.
 * One window chooses directly. Several windows show those exact titles. There is no approval step.
 * The Mac's opaque id never appears on screen.
 *
 * A host that advertised `allApps:1` shows Running and All Apps in this same list, either inline
 * under the session header or in the Choose App dialog. An older host keeps the dialog only.
 */
internal class WindowChoiceDialog(private val activity: Activity) {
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
    private var onCatalog: (Boolean) -> Unit = {}
    private var cancel: () -> Unit = {}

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
    ) {
        bind(inline = false, host = null, phase, choices, page, pageCount, requestedPage, offer, note,
            onChoose, onRequest, onPage, onCancel, recentBundleID, supportsReopenLast, installed,
            supportsAllApps, onCatalog)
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
    ) {
        bind(inline = true, host = host, phase, choices, page, pageCount, requestedPage, offer, note,
            onChoose, onRequest, onPage, onCancel = {}, recentBundleID, supportsReopenLast, installed,
            supportsAllApps, onCatalog)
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
        drill = null
        choose = { _, _ -> }
        request = {}
        onPage = { _, _ -> }
        onCatalog = {}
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
    ) {
        if (activity.isFinishing || activity.isDestroyed) return
        choose = onChoose
        request = onRequest
        this.onPage = onPage
        cancel = onCancel
        this.onCatalog = onCatalog
        val next = choices.filter { choice ->
            when (choice.kind) {
                WindowPicker.REOPEN_KIND -> supportsReopenLast && !installed
                WindowPicker.INSTALLED_KIND -> installed && supportsAllApps
                else -> true
            }
        }
        val pinnedRecent = if (installed) null else recentBundleID
        val reopen = supportsReopenLast && !installed
        if (this.installed != installed) drill = null
        val same = this.inline == inline && this.phase == phase && rows == next &&
            this.offer == offer && this.page == page && this.pageCount == pageCount &&
            this.requestedPage == requestedPage && this.note == note &&
            this.recentBundleID == pinnedRecent && this.supportsReopenLast == reopen &&
            this.installed == installed && this.supportsAllApps == supportsAllApps &&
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
        if (drill != null && WindowPicker.groups(rows).none { it.key == drill }) drill = null
        if (same) return
        present()
    }

    private fun present() {
        val phase = phase ?: return
        val capturedOffer = offer
        val drilled = drill?.let { key -> WindowPicker.groups(rows).firstOrNull { it.key == key } }
        val title = drilled?.name ?: "Choose App"
        val body = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            val gutter = dp(DesignTokens.Layout.GUTTER_DP)
            setPadding(gutter, dp(DesignTokens.Space.SM_DP), gutter, 0)
        }
        if (supportsAllApps) body.addView(catalogTabs(loading = phase == WindowPicker.Phase.PENDING))
        when {
            drilled != null -> windowList(body, drilled, capturedOffer)
            phase == WindowPicker.Phase.READY && rows.isNotEmpty() -> appList(body, capturedOffer)
            phase == WindowPicker.Phase.PENDING -> status(body, WindowPicker.PENDING_TEXT, busy = true, again = false)
            phase == WindowPicker.Phase.DENIED -> status(body, note ?: WindowPicker.DENIED_TEXT, busy = false, again = true)
            phase == WindowPicker.Phase.READY -> status(
                body,
                if (installed) WindowPicker.EMPTY_INSTALLED_TEXT else WindowPicker.EMPTY_TEXT,
                busy = false,
                again = true,
            )
            else -> status(body, note ?: WindowPicker.BUSY_TEXT, busy = false, again = true)
        }
        val scroll = ScrollView(activity).apply {
            isFillViewport = true
            addView(body, FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
            ))
        }
        if (inline) {
            dismissView()
            val host = inlineHost ?: return
            host.removeAllViews()
            host.addView(scroll, FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
            ))
            return
        }
        dismissView()
        val current = AlertDialog.Builder(activity)
            .setTitle(title)
            .setView(scroll)
            .setNegativeButton("Cancel") { _, _ -> cancel() }
            .setOnCancelListener { cancel() }
            .create()
        dialog = current
        current.show()
        current.getButton(AlertDialog.BUTTON_NEGATIVE)?.contentDescription = "Cancel"
    }

    private fun catalogTabs(loading: Boolean): View {
        val track = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
            val inset = dp(DesignTokens.Space.XS_DP)
            setPadding(inset, inset, inset, inset)
            background = GradientDrawable().apply {
                setColor(DesignTokens.Neutral.SURFACE)
                cornerRadius = dp(DesignTokens.Layout.CONTROL_RADIUS_DP).toFloat()
            }
        }
        track.addView(
            tabButton("Running", selected = !installed, enabled = !loading) { onCatalog(false) },
            LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.MATCH_PARENT, 1f),
        )
        track.addView(
            tabButton("All Apps", selected = installed, enabled = !loading) { onCatalog(true) },
            LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.MATCH_PARENT, 1f).apply {
                marginStart = dp(DesignTokens.Space.XS_DP)
            },
        )
        return track
    }

    private fun tabButton(label: String, selected: Boolean, enabled: Boolean, action: () -> Unit): Button {
        val button = Button(activity, null, android.R.attr.borderlessButtonStyle)
        button.text = label
        button.contentDescription = label
        button.isAllCaps = false
        button.isSingleLine = true
        button.textSize = 16f
        button.isSelected = selected
        button.isEnabled = enabled
        button.minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
        button.setTextColor(if (selected) DesignTokens.Neutral.TEXT else DesignTokens.Neutral.SUPPORTING)
        val radius = dp(DesignTokens.Layout.CONTROL_RADIUS_DP).toFloat()
        val fill = if (selected) {
            GradientDrawable().apply {
                setColor(DesignTokens.Neutral.DIVIDER)
                cornerRadius = radius
            }
        } else null
        button.background = RippleDrawable(
            ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY),
            fill,
            null,
        )
        button.setOnClickListener { if (enabled && !selected) action() }
        return button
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
            background = GradientDrawable().apply {
                setColor(DesignTokens.Neutral.SURFACE)
                cornerRadius = dp(DesignTokens.Layout.CARD_RADIUS_DP).toFloat()
            }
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
                    marginStart = dp(DesignTokens.Space.SM_DP + DesignTokens.Layout.ICON_SLOT_DP + DesignTokens.Layout.ICON_GAP_DP)
                })
            }
            box.addView(row)
        }
        return box
    }

    private fun appRow(group: WindowPicker.AppGroup, capturedOffer: String?): View {
        val only = group.windows.singleOrNull()?.id
        val key = group.key
        return row(group.name, WindowPicker.rowDetail(group), iconView(bitmap(group.iconPNG))) {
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
            row(window.rowTitle(), null, iconView(icon)) {
                val token = capturedOffer ?: return@row
                choose(id, token)
            }
        }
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
            button.minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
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
        button.minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
        button.setOnClickListener { if (enabled) action() }
        return button
    }

    private fun row(title: String, detail: String?, icon: View? = null, accessory: Boolean = true, action: () -> Unit): View {
        val box = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            minimumHeight = dp(DesignTokens.Layout.ROW_MIN_HEIGHT_DP)
            gravity = Gravity.CENTER_VERTICAL
            val inset = dp(DesignTokens.Space.SM_DP)
            setPadding(inset, inset, inset, inset)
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
