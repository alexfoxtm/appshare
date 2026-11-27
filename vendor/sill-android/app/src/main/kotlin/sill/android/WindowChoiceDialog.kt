package sill.android

import android.app.Activity
import android.app.AlertDialog
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.View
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
 */
internal class WindowChoiceDialog(private val activity: Activity) {
    private var dialog: AlertDialog? = null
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
    ) {
        if (activity.isFinishing || activity.isDestroyed) return
        choose = onChoose
        request = onRequest
        this.onPage = onPage
        cancel = onCancel
        val next = choices.filter { supportsReopenLast || it.kind != WindowPicker.REOPEN_KIND }
        val same = dialog?.isShowing == true && this.phase == phase && rows == next &&
            this.offer == offer && this.page == page && this.pageCount == pageCount &&
            this.requestedPage == requestedPage && this.note == note &&
            this.recentBundleID == recentBundleID && this.supportsReopenLast == supportsReopenLast
        if (this.page != page || this.pageCount != pageCount) drill = null
        this.phase = phase
        rows = next
        this.offer = offer
        this.page = page
        this.pageCount = pageCount
        this.requestedPage = requestedPage
        this.note = note
        this.recentBundleID = recentBundleID
        this.supportsReopenLast = supportsReopenLast
        if (drill != null && WindowPicker.groups(rows).none { it.key == drill }) drill = null
        if (same) return
        present()
    }

    fun dismiss() {
        dismissView()
        phase = null
        rows = emptyList()
        page = 0
        pageCount = 1
        requestedPage = null
        offer = null
        note = null
        recentBundleID = null
        supportsReopenLast = false
        drill = null
        choose = { _, _ -> }
        request = {}
        onPage = { _, _ -> }
        cancel = {}
    }

    private fun present() {
        dismissView()
        val phase = phase ?: return
        val capturedOffer = offer
        val drilled = drill?.let { key -> WindowPicker.groups(rows).firstOrNull { it.key == key } }
        val title = drilled?.name ?: "Choose App"
        val body = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(DesignTokens.Space.LG_DP), dp(DesignTokens.Space.SM_DP), dp(DesignTokens.Space.LG_DP), 0)
        }
        when {
            drilled != null -> windowList(body, drilled, capturedOffer)
            phase == WindowPicker.Phase.READY && rows.isNotEmpty() -> appList(body, capturedOffer)
            phase == WindowPicker.Phase.PENDING -> status(body, WindowPicker.PENDING_TEXT, busy = true, again = false)
            phase == WindowPicker.Phase.DENIED -> status(body, note ?: WindowPicker.DENIED_TEXT, busy = false, again = true)
            phase == WindowPicker.Phase.READY -> status(body, WindowPicker.EMPTY_TEXT, busy = false, again = true)
            else -> status(body, note ?: WindowPicker.BUSY_TEXT, busy = false, again = true)
        }
        val scroll = ScrollView(activity).apply {
            isFillViewport = true
            addView(body, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ))
        }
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

    private fun appList(body: LinearLayout, capturedOffer: String?) {
        if (requestedPage != null) status(body, WindowPicker.PENDING_TEXT, busy = true, again = false)
        val groups = WindowPicker.groups(rows)
        val recent = RecentSharedApp.suggested(groups, recentBundleID, page = page,
            supportsReopenLast = supportsReopenLast)
        if (recent != null) {
            body.addView(sectionHeader("Last Shared", topSpace = DesignTokens.Space.XS_DP))
            body.addView(appRow(recent, capturedOffer))
            val rest = groups.filter { it.key != recent.key }
            if (rest.isNotEmpty()) {
                body.addView(View(activity).apply {
                    setBackgroundColor(DesignTokens.Neutral.DIVIDER)
                }, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    dp(DesignTokens.Layout.HAIRLINE_DP),
                ).apply {
                    topMargin = dp(DesignTokens.Space.SM_DP)
                    bottomMargin = dp(DesignTokens.Space.XS_DP)
                })
                body.addView(sectionHeader("All Apps", topSpace = DesignTokens.Space.SM_DP))
                for (group in rest) body.addView(appRow(group, capturedOffer))
            }
        } else {
            for (group in groups) body.addView(appRow(group, capturedOffer))
        }
        if (pageCount > 1 && capturedOffer != null) body.addView(pager(capturedOffer))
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
        body.addView(row("Back", "All apps") {
            drill = null
            present()
        })
        val icon = bitmap(group.iconPNG)
        for (window in group.windows) {
            val id = window.id
            body.addView(row(window.rowTitle(), null, iconView(icon)) {
                val token = capturedOffer ?: return@row
                choose(id, token)
            })
        }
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

    private fun row(title: String, detail: String?, icon: View? = null, action: () -> Unit): View {
        val box = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            minimumHeight = dp(DesignTokens.Layout.ROW_MIN_HEIGHT_DP)
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(DesignTokens.Space.SM_DP), 0, dp(DesignTokens.Space.SM_DP))
            isClickable = true
            isFocusable = true
            contentDescription = if (detail.isNullOrEmpty()) title else "$title, $detail"
            setOnClickListener { action() }
        }
        if (icon != null) {
            val size = dp(DesignTokens.Layout.ICON_SLOT_DP)
            box.addView(icon, LinearLayout.LayoutParams(size, size).apply {
                marginEnd = dp(DesignTokens.Layout.ICON_GAP_DP)
            })
        }
        val labels = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            addView(text(title, DesignTokens.Neutral.TEXT, 16f))
            if (!detail.isNullOrEmpty()) addView(text(detail, DesignTokens.Neutral.SUPPORTING, 14f))
        }
        box.addView(labels, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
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
}
