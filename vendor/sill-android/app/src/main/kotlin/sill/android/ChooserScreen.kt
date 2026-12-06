package sill.android

import android.content.Context
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.InsetDrawable
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.FrameLayout
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import sill.protocol.AccountSnapshot
import sill.protocol.DesignTokens
import sill.protocol.Surfaces

/** One Mac or network peer. [spoken] is the contract row, "Title, detail". */
internal data class ChooserEntry(
    val title: String,
    val detail: String,
    val available: Boolean = true,
    val accessory: Accessory = Accessory.CHEVRON,
    val onTap: () -> Unit = {},
    val onForget: (() -> Unit)? = null,
) {
    val spoken: String get() = "$title, $detail"
}

internal enum class Accessory { CHEVRON, PLUS, NONE }

/**
 * Chooser capabilities and the words [Surfaces.visible] fills. Callbacks are inert in fixtures.
 * [tiles] false is list style, whose header control reads "Show as tiles".
 */
internal data class ChooserModel(
    val caps: Set<String>,
    val status: String = "",
    val looking: String = DiscoveryStyle.Copy.LOOKING,
    val networkStatus: String = DiscoveryStyle.Copy.SIGNED_OUT,
    val networkAccount: String = "",
    val macs: List<ChooserEntry> = emptyList(),
    val peers: List<ChooserEntry> = emptyList(),
    val tiles: Boolean = false,
    val versionName: String = ChooserFixture.VERSION_NAME,
    val versionCode: String = ChooserFixture.VERSION_CODE,
    val onSignIn: () -> Unit = {},
    val onSignOut: () -> Unit = {},
    val networkConnectLabel: String? = null,
    val onConnectNetwork: (() -> Unit)? = null,
    val onCancelAuth: () -> Unit = {},
    val onSearchNearby: () -> Unit = {},
    val onAddMac: () -> Unit = {},
    val onCancelConnection: () -> Unit = {},
    val onToggleStyle: () -> Unit = {},
    val onUpdateLink: () -> Unit = {},
    val onPermissions: (() -> Unit)? = null,
)

/** Account-card words. Authorizing does not also set signed-out, so Sign In and Cancel never share the card. */
internal data class NetworkFace(val caps: Set<String>, val status: String, val account: String)

/**
 * Synthetic rows for the two chooser captures. Names match design/surfaces.json.
 * Empty is signed out, nothing listed, nearby hint on. Paired is list style: one "Parity Mac A".
 */
internal object ChooserFixture {
    const val STATE_EMPTY = "empty"
    const val STATE_PAIRED = "paired"
    const val STATE_BOTH = "both"
    const val VERSION_NAME = BuildConfig.VERSION_NAME
    val VERSION_CODE = BuildConfig.VERSION_CODE.toString()

    fun signedOutEmpty(): ChooserModel = ChooserModel(
        caps = setOf("networkSignedOut", "nearbyHint"),
    )

    fun onePairedSignedOut(): ChooserModel = ChooserModel(
        caps = setOf("macs", "networkSignedOut"),
        macs = listOf(ChooserEntry("Parity Mac A", "Paired")),
    )
}

internal object ChooserContract {
    fun versionSpoken(name: String, code: String) = "AppShare version $name, build $code"
    fun versionShown(name: String, code: String) = "AppShare $name ($code)"

    fun styleLabel(tiles: Boolean) =
        if (tiles) DiscoveryStyle.Copy.SHOW_LIST else DiscoveryStyle.Copy.SHOW_TILES

    /** Contract order. Repeating rows expand in place. The style control's words follow [ChooserModel.tiles]. */
    fun spoken(model: ChooserModel): List<String> {
        val out = ArrayList<String>()
        for (slot in Surfaces.visible(Surfaces.CHOOSER, model.caps)) {
            when (slot.id) {
                "styleToggle" -> out.add(styleLabel(model.tiles))
                "status" -> out.add(model.status)
                "macRow" -> model.macs.forEach { out.add(it.spoken) }
                "looking" -> out.add(model.looking)
                "networkStatus" -> out.add(model.networkStatus)
                "networkAccount" -> out.add(model.networkAccount)
                "networkRow" -> model.peers.forEach { out.add(it.spoken) }
                "version" -> out.add(versionSpoken(model.versionName, model.versionCode))
                else -> out.add(slot.label)
            }
        }
        return out
    }

    fun networkFace(
        snap: AccountSnapshot,
        authorizing: Boolean,
        loginCancelled: Boolean,
        signedInStandby: Boolean = false,
    ): NetworkFace {
        if (authorizing) {
            return NetworkFace(setOf("networkAuthorizing"), "Finish signing in in your browser.", "")
        }
        return when (snap.state) {
            "starting" -> NetworkFace(emptySet(), "Connecting to Tailscale\u2026", "")
            "running" -> {
                val who = listOfNotNull(snap.account, snap.tailnet).map { it.trim() }.filter { it.isNotEmpty() }
                val caps = mutableSetOf("networkRunning")
                if (who.isNotEmpty()) caps.add("networkAccount")
                NetworkFace(caps, DiscoveryStyle.Copy.CONNECTED, who.joinToString(" \u00b7 "))
            }
            "needsApproval" -> {
                val named = snap.name?.takeIf { it.isNotBlank() }
                val status = if (named != null) "Approve $named in Tailscale." else "Waiting for approval in Tailscale"
                NetworkFace(setOf("networkRunning"), status, "")
            }
            "error" -> if (snap.failure == "logout-state") {
                NetworkFace(setOf("networkRunning"), "Sign-out didn\u2019t finish. Try again.", "")
            } else {
                NetworkFace(setOf("networkSignedOut"), "Tailscale is unavailable", "")
            }
            else -> {
                if (signedInStandby && !snap.remoteRevoked && !loginCancelled &&
                    snap.failure != "login-unfinished" && snap.failure != "remote-revocation-unconfirmed") {
                    return NetworkFace(
                        setOf("networkSignedOut", "networkSignOutToo"),
                        "Standby \u00b7 Using direct Wi-Fi",
                        "",
                    )
                }
                val status = when {
                    snap.remoteRevoked -> "This AppShare sign-in was revoked. Sign in again."
                    loginCancelled || snap.failure == "login-unfinished" -> "Sign-in wasn't finished. Try again."
                    snap.failure == "remote-revocation-unconfirmed" ->
                        "Signed out here. Remove this device in Tailscale to finish revoking access."
                    else -> DiscoveryStyle.Copy.SIGNED_OUT
                }
                NetworkFace(setOf("networkSignedOut"), status, "")
            }
        }
    }
}

/**
 * Binds [Surfaces.CHOOSER] into the discovery column and its footer. The same function serves the
 * live activity and the capture harness. The scaffold's footer view is left in place when the
 * column already holds it (tabletop keeps that footer below the hinge).
 */
internal object ChooserScreen {
    private val networkIds = setOf(
        "networkTitle", "networkStatus", "networkAccount", "networkCancel",
        "signIn", "signOut", "signOutToo", "networkHint", "networkRow", "cancelConnection",
    )
    private val footerIds = setOf("requirement", "version")
    private val actionIds = setOf("networkCancel", "signIn", "signOut", "signOutToo")

    /** Stable identity for focusable Connect controls across column repopulation and fold rebuilds. */
    private data class FocusKey(val id: String)

    private val styleToggle = FocusKey("slot:styleToggle")

    fun populate(
        column: LinearLayout,
        footer: LinearLayout,
        model: ChooserModel,
        columnWidthPx: Int,
        density: Float,
        fontScale: Float,
        stacked: Boolean,
    ) {
        val scale = if (density <= 0f) 1f else density
        val context = column.context
        val slots = Surfaces.visible(Surfaces.CHOOSER, model.caps)
        val focused = column.findFocus()
        val focusKey = focused?.tag as? FocusKey
        val touchFocusable = focused?.isFocusableInTouchMode == true
        val kept = footer.takeIf { it.parent === column }
        val drop = (0 until column.childCount).map { column.getChildAt(it) }.filter { it !== kept }
        drop.forEach { column.removeView(it) }
        var at = column.indexOfChild(footer).let { if (it >= 0) it else column.childCount }
        fun add(view: View, topDp: Int) {
            val params = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
            if (topDp > 0) params.topMargin = dp(topDp, scale)
            column.addView(view, at, params)
            at++
        }
        var index = 0
        while (index < slots.size) {
            val slot = slots[index]
            index++
            if (slot.id in footerIds) continue
            if (slot.id in networkIds) {
                val run = ArrayList<Surfaces.Slot>()
                run.add(slot)
                while (index < slots.size && slots[index].id in networkIds) run.add(slots[index++])
                add(networkCard(context, run, model, columnWidthPx, scale, stacked), DesignTokens.Space.LG_DP)
                continue
            }
            when (slot.id) {
                "title" -> {
                    val hasToggle = slots.getOrNull(index)?.id == "styleToggle"
                    if (hasToggle) index++
                    add(header(context, model, hasToggle, scale), 0)
                }
                "styleToggle" -> add(header(context, model, true, scale), 0)
                "status" -> add(statusLine(context, model), DesignTokens.Space.MD_DP)
                "updateLink" -> add(plain(context, slot.label, model.onUpdateLink, scale).apply {
                    tag = FocusKey("slot:updateLink")
                }, DesignTokens.Space.SM_DP)
                "macRow" -> add(macBlock(context, model, columnWidthPx, scale, fontScale), DesignTokens.Space.SM_DP)
                "looking" -> add(lookingRow(context, model, scale), DesignTokens.Space.MD_DP)
                "searchNearby" -> add(
                    actionRow(context, DiscoveryStyle.Copy.SEARCH_NEARBY, DiscoveryStyle.radioMark(scale), model.onSearchNearby, scale).apply {
                        tag = FocusKey("slot:searchNearby")
                    },
                    DesignTokens.Space.SM_DP,
                )
                "alsoLooking" -> add(
                    actionRow(context, DiscoveryStyle.Copy.ALSO_LOOKING, DiscoveryStyle.radioMark(scale, DiscoveryStyle.palette.muted), null, scale),
                    DesignTokens.Space.SM_DP,
                )
                "addMac" -> add(
                    actionRow(context, DiscoveryStyle.Copy.ADD_MAC, DiscoveryStyle.plusMark(scale), model.onAddMac, scale).apply {
                        tag = FocusKey("slot:addMac")
                    },
                    DesignTokens.Space.SM_DP,
                )
                "permissionSetup" -> model.onPermissions?.let {
                    add(plain(context, slot.label, it, scale).apply {
                        tag = FocusKey("slot:permissionSetup")
                    }, DesignTokens.Space.SM_DP)
                }
            }
        }
        bindFooter(footer, model, scale, stacked)
        if (focusKey != null) {
            column.findViewWithTag<View>(focusKey)?.let { target ->
                if (touchFocusable && !target.isFocusableInTouchMode) target.isFocusableInTouchMode = true
                target.requestFocus()
            }
        }
    }

    /** Full page at [pageWidthDp] (820 or 375), column centred the way [DiscoveryStyle.column] centres it. */
    fun renderPage(base: Context, model: ChooserModel, pageWidthDp: Int, fontScale: Float = 1f): Bitmap {
        val context = densityContext(base, fontScale)
        val density = context.resources.displayMetrics.density
        val widthPx = (pageWidthDp * density).toInt().coerceAtLeast(1)
        val (columnPx, columnX) = DiscoveryStyle.column(widthPx, density)
        val column = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        val footer = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        val stacked = columnPx / density < 480f || fontScale >= 1.3f
        populate(column, footer, model, columnPx, density, fontScale, stacked)
        val page = FrameLayout(context).apply { setBackgroundColor(DiscoveryStyle.palette.canvas) }
        // Same pin as the live scaffold: spare room sits between the column and the footer.
        val stack = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        stack.addView(column, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        val spacer = View(context).apply { importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO }
        stack.addView(spacer, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        stack.addView(footer, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        val top = dp(DesignTokens.Space.MD_DP, density)
        val bottom = dp(DesignTokens.Space.LG_DP, density)
        page.addView(stack, FrameLayout.LayoutParams(columnPx, ViewGroup.LayoutParams.MATCH_PARENT).apply {
            leftMargin = columnX
            topMargin = top
            bottomMargin = bottom
        })
        val widthSpec = View.MeasureSpec.makeMeasureSpec(widthPx, View.MeasureSpec.EXACTLY)
        val columnSpec = View.MeasureSpec.makeMeasureSpec(columnPx, View.MeasureSpec.EXACTLY)
        val loose = View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED)
        column.measure(columnSpec, loose)
        footer.measure(columnSpec, loose)
        val viewportDp = if (pageWidthDp >= 700) 1180 else 812
        val viewportPx = (viewportDp * density).toInt()
        val height = maxOf(top + column.measuredHeight + footer.measuredHeight + bottom, viewportPx).coerceAtLeast(1)
        page.measure(widthSpec, View.MeasureSpec.makeMeasureSpec(height, View.MeasureSpec.EXACTLY))
        page.layout(0, 0, widthPx, height)
        val bitmap = Bitmap.createBitmap(widthPx, height, Bitmap.Config.ARGB_8888)
        page.draw(Canvas(bitmap))
        return bitmap
    }

    private fun densityContext(base: Context, fontScale: Float): Context {
        val config = Configuration(base.resources.configuration)
        config.densityDpi = 160
        config.fontScale = fontScale
        return base.createConfigurationContext(config)
    }

    private fun header(context: Context, model: ChooserModel, toggle: Boolean, density: Float): View {
        val row = LinearLayout(context)
        row.orientation = LinearLayout.HORIZONTAL
        row.gravity = Gravity.CENTER_VERTICAL
        row.minimumHeight = dp(DiscoveryStyle.ROW_MIN_DP, density)
        val title = TextView(context)
        title.text = DiscoveryStyle.Copy.YOUR_MACS
        DiscoveryStyle.styleTitle(title)
        title.setPadding(0, dp(DesignTokens.Space.SM_DP, density), 0, dp(DesignTokens.Space.SM_DP, density))
        row.addView(title, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        if (toggle) {
            val label = ChooserContract.styleLabel(model.tiles)
            val button = ImageButton(context)
            button.tag = styleToggle
            button.contentDescription = label
            button.tooltipText = label
            button.isFocusable = true
            button.background = InsetDrawable(GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(DiscoveryStyle.palette.surface)
            }, dp(DesignTokens.Space.XS_DP, density))
            button.backgroundTintList = null
            button.stateListAnimator = null
            button.setPadding(0, 0, 0, 0)
            button.scaleType = ImageView.ScaleType.CENTER
            button.setImageDrawable(if (model.tiles) DiscoveryStyle.listMark(density) else DiscoveryStyle.gridMark(density))
            button.setOnClickListener { model.onToggleStyle() }
            DiscoveryStyle.chooserFeedback(button, DiscoveryStyle.MIN_TOUCH_DP / 2)
            row.addView(button, LinearLayout.LayoutParams(
                dp(DiscoveryStyle.MIN_TOUCH_DP, density),
                dp(DiscoveryStyle.MIN_TOUCH_DP, density),
            ).apply {
                marginStart = dp(DesignTokens.Space.SM_DP, density)
                val accessoryCenter = DesignTokens.Layout.GUTTER_DP + DiscoveryStyle.ACCESSORY_DP / 2
                marginEnd = dp(accessoryCenter - DiscoveryStyle.MIN_TOUCH_DP / 2, density)
            })
        }
        return row
    }

    private fun statusLine(context: Context, model: ChooserModel): TextView {
        val view = TextView(context)
        view.text = model.status
        DiscoveryStyle.styleMuted(view)
        view.accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        return view
    }

    private fun lookingRow(context: Context, model: ChooserModel, density: Float): View {
        val row = LinearLayout(context)
        row.orientation = LinearLayout.HORIZONTAL
        row.gravity = Gravity.CENTER_VERTICAL
        // The empty line sits on the column edge. Mac rows keep the 16dp gutter.
        row.addView(icon(context, DiscoveryStyle.desktopMark(density, available = false), density, 20))
        val text = TextView(context)
        text.text = model.looking
        DiscoveryStyle.styleMuted(text)
        row.addView(text, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
            marginStart = dp(DesignTokens.Space.SM_DP, density)
        })
        return row
    }

    private fun entryKeys(prefix: String, entries: List<ChooserEntry>): List<FocusKey> {
        val seen = HashMap<String, Int>()
        return entries.map { entry ->
            val base = "$prefix:${entry.title}\u0000${entry.detail}"
            val count = seen.getOrDefault(base, 0)
            seen[base] = count + 1
            FocusKey("$base#$count")
        }
    }

    private fun macBlock(context: Context, model: ChooserModel, columnWidthPx: Int, density: Float, fontScale: Float): View {
        val widthDp = if (density > 0f) columnWidthPx / density else columnWidthPx.toFloat()
        val columns = if (model.macs.size > 1 && fontScale < 1.3f && widthDp >= 480f) 2 else 1
        val keys = entryKeys("mac", model.macs)
        if (!model.tiles) return listCard(context, model.macs, keys, density)
        val grid = LinearLayout(context)
        grid.orientation = LinearLayout.VERTICAL
        val gap = dp(DesignTokens.Space.SM_DP, density)
        model.macs.zip(keys).chunked(columns).forEachIndexed { index, rowItems ->
            val row = LinearLayout(context)
            row.orientation = LinearLayout.HORIZONTAL
            rowItems.forEachIndexed { columnIndex, (entry, key) ->
                row.addView(tile(context, entry, key, density), LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                    if (columnIndex < columns - 1) marginEnd = gap
                })
            }
            repeat(columns - rowItems.size) {
                row.addView(View(context), LinearLayout.LayoutParams(0, 0, 1f))
            }
            grid.addView(row, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                if (index > 0) topMargin = gap
            })
        }
        return grid
    }

    private fun listCard(context: Context, entries: List<ChooserEntry>, keys: List<FocusKey>, density: Float): View {
        val card = LinearLayout(context)
        card.orientation = LinearLayout.VERTICAL
        DiscoveryStyle.applyCard(card)
        entries.forEachIndexed { index, entry ->
            if (index > 0) card.addView(divider(context, density))
            card.addView(workspaceRow(context, entry, keys[index], density))
        }
        return card
    }

    private fun tile(context: Context, entry: ChooserEntry, key: FocusKey, density: Float): View {
        val card = LinearLayout(context)
        card.orientation = LinearLayout.VERTICAL
        DiscoveryStyle.applyCard(card)
        val band = FrameLayout(context)
        band.setBackgroundColor(DesignTokens.Neutral.CONTROL)
        band.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        val mark = icon(context, DiscoveryStyle.desktopMark(density, entry.available), density)
        band.addView(mark, FrameLayout.LayoutParams(
            dp(DiscoveryStyle.ICON_DP, density),
            dp(DiscoveryStyle.ICON_DP, density),
            Gravity.CENTER,
        ))
        card.addView(band, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(DiscoveryStyle.ROW_MIN_DP, density)))
        val text = LinearLayout(context)
        text.orientation = LinearLayout.VERTICAL
        val inset = dp(DesignTokens.Space.MD_DP, density)
        text.setPadding(inset, inset, inset, inset)
        val title = TextView(context)
        title.text = entry.title
        DiscoveryStyle.styleStatus(title)
        title.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        text.addView(title)
        val detail = TextView(context)
        detail.text = entry.detail
        DiscoveryStyle.styleMuted(detail)
        detail.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        text.addView(detail, gap(density))
        card.addView(text)
        bindRow(card, entry, key)
        return card
    }

    private fun workspaceRow(context: Context, entry: ChooserEntry, key: FocusKey, density: Float): View {
        val row = LinearLayout(context)
        row.orientation = LinearLayout.HORIZONTAL
        row.gravity = Gravity.CENTER_VERTICAL
        row.minimumHeight = dp(DiscoveryStyle.ROW_MIN_DP, density)
        val gutter = dp(DesignTokens.Layout.GUTTER_DP, density)
        row.setPadding(gutter, dp(DesignTokens.Space.MD_DP, density), gutter, dp(DesignTokens.Space.MD_DP, density))
        row.addView(icon(context, DiscoveryStyle.desktopMark(density, entry.available), density))
        val text = LinearLayout(context)
        text.orientation = LinearLayout.VERTICAL
        text.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        val title = TextView(context)
        title.text = entry.title
        DiscoveryStyle.styleStatus(title)
        title.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        text.addView(title)
        val detail = TextView(context)
        detail.text = entry.detail
        DiscoveryStyle.styleMuted(detail)
        detail.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        text.addView(detail, gap(density))
        row.addView(text, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
            marginStart = dp(DiscoveryStyle.ICON_GAP_DP, density)
        })
        val accessory = when (entry.accessory) {
            Accessory.CHEVRON -> DiscoveryStyle.chevronMark(density)
            Accessory.PLUS -> DiscoveryStyle.plusMark(density)
            Accessory.NONE -> null
        }
        val slot = ImageView(context)
        slot.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        slot.scaleType = ImageView.ScaleType.CENTER_INSIDE
        if (accessory != null) slot.setImageDrawable(accessory)
        val slotPx = dp(DiscoveryStyle.ACCESSORY_DP, density)
        row.addView(slot, LinearLayout.LayoutParams(slotPx, slotPx).apply {
            marginStart = dp(DiscoveryStyle.ICON_GAP_DP, density)
        })
        bindRow(row, entry, key)
        return row
    }

    private fun bindRow(row: View, entry: ChooserEntry, key: FocusKey) {
        row.tag = key
        row.contentDescription = entry.spoken
        row.isClickable = true
        row.isFocusable = true
        DiscoveryStyle.chooserFeedback(row)
        row.setOnClickListener { entry.onTap() }
        if (entry.onForget != null) {
            row.isLongClickable = true
            row.setOnLongClickListener { entry.onForget.invoke(); true }
        }
    }

    private fun networkCard(
        context: Context,
        slots: List<Surfaces.Slot>,
        model: ChooserModel,
        columnWidthPx: Int,
        density: Float,
        stacked: Boolean,
    ): View {
        val card = LinearLayout(context)
        card.orientation = LinearLayout.VERTICAL
        DiscoveryStyle.applyCard(card)
        val gutter = dp(DesignTokens.Layout.GUTTER_DP, density)
        val head = LinearLayout(context)
        head.orientation = if (stacked) LinearLayout.VERTICAL else LinearLayout.HORIZONTAL
        head.gravity = Gravity.CENTER_VERTICAL
        head.setPadding(gutter, gutter, gutter, gutter)
        val summary = LinearLayout(context)
        summary.orientation = LinearLayout.HORIZONTAL
        summary.gravity = Gravity.CENTER_VERTICAL
        summary.addView(icon(context, DiscoveryStyle.networkMark(context), density))
        val words = LinearLayout(context)
        words.orientation = LinearLayout.VERTICAL
        for (slot in slots) {
            when (slot.id) {
                "networkTitle" -> {
                    val title = TextView(context)
                    title.text = slot.label
                    DiscoveryStyle.styleSection(title, strong = true)
                    words.addView(title)
                }
                "networkStatus" -> {
                    val status = TextView(context)
                    status.text = model.networkStatus
                    DiscoveryStyle.styleMuted(status)
                    words.addView(status, gap(density))
                }
                "networkAccount" -> {
                    val account = TextView(context)
                    account.text = model.networkAccount
                    DiscoveryStyle.styleMuted(account)
                    words.addView(account, gap(density))
                }
            }
        }
        summary.addView(words, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
            marginStart = dp(DiscoveryStyle.ICON_GAP_DP, density)
        })
        val summaryParams = if (stacked) {
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
        } else {
            LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        }
        head.addView(summary, summaryParams)
        val actions = slots.filter { it.id in actionIds }
        if (actions.isNotEmpty()) {
            val buttons = actions.map { slot ->
                val connectLabel = if (slot.id == "signIn") model.networkConnectLabel else null
                val primary = slot.role == Surfaces.Role.PRIMARY
                val label = connectLabel ?: slot.label
                Button(context).apply {
                    tag = FocusKey("slot:${slot.id}")
                    text = label
                    contentDescription = label
                    DiscoveryStyle.styleAction(this, primary = primary, compact = true)
                    setOnClickListener {
                        when (slot.id) {
                            "signIn" -> if (connectLabel != null) model.onConnectNetwork?.invoke() else model.onSignIn()
                            "signOut", "signOutToo" -> model.onSignOut()
                            "networkCancel" -> model.onCancelAuth()
                        }
                    }
                }
            }
            val loose = View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED)
            buttons.forEach { it.measure(loose, loose) }
            val actionGap = dp(DesignTokens.Space.SM_DP, density)
            val available = (columnWidthPx - 2 * gutter).coerceAtLeast(0)
            val equalRowWidth = buttons.maxOf { it.measuredWidth } * buttons.size + actionGap * (buttons.size - 1)
            val verticalActions = equalRowWidth > available
            val actionWidth = buttons.sumOf { it.measuredWidth } + actionGap * (buttons.size - 1)
            val belowSummary = stacked || verticalActions ||
                available - actionWidth - dp(DesignTokens.Space.MD_DP, density) < dp(200, density)
            if (belowSummary && head.orientation != LinearLayout.VERTICAL) {
                head.orientation = LinearLayout.VERTICAL
                summary.layoutParams = LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT,
                )
            }
            val box = LinearLayout(context).apply {
                orientation = if (verticalActions) LinearLayout.VERTICAL else LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
            }
            for ((index, button) in buttons.withIndex()) {
                val params = when {
                    verticalActions -> LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT,
                    )
                    belowSummary -> LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
                    else -> LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT,
                    )
                }
                if (index > 0) {
                    if (verticalActions) params.topMargin = actionGap else params.marginStart = actionGap
                }
                box.addView(button, params)
            }
            val boxParams = LinearLayout.LayoutParams(
                if (belowSummary) ViewGroup.LayoutParams.MATCH_PARENT else ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
            if (belowSummary) boxParams.topMargin = dp(DesignTokens.Space.MD_DP, density)
            else boxParams.marginStart = dp(DesignTokens.Space.MD_DP, density)
            head.addView(box, boxParams)
        }
        card.addView(head)
        if (slots.any { it.id == "networkHint" }) {
            val hint = TextView(context)
            hint.text = slots.first { it.id == "networkHint" }.label
            DiscoveryStyle.styleMuted(hint)
            hint.setPadding(
                dp(DesignTokens.Layout.TEXT_RAIL_DP, density),
                0,
                gutter,
                gutter,
            )
            card.addView(hint)
        }
        if (slots.any { it.id == "networkRow" }) {
            val peerKeys = entryKeys("peer", model.peers)
            model.peers.forEachIndexed { index, entry ->
                card.addView(divider(context, density))
                card.addView(workspaceRow(context, entry, peerKeys[index], density))
            }
        }
        if (slots.any { it.id == "cancelConnection" }) {
            val cancel = plain(context, "Cancel Connection", model.onCancelConnection, density)
            cancel.tag = FocusKey("slot:cancelConnection")
            cancel.setPadding(dp(DesignTokens.Layout.TEXT_RAIL_DP, density), cancel.paddingTop, gutter, cancel.paddingBottom)
            card.addView(cancel)
        }
        return card
    }

    private fun actionRow(context: Context, label: String, mark: Drawable, onTap: (() -> Unit)?, density: Float): View {
        val row = object : LinearLayout(context) {
            override fun getAccessibilityClassName(): CharSequence =
                if (isClickable) Button::class.java.name else super.getAccessibilityClassName()
        }
        row.orientation = LinearLayout.HORIZONTAL
        row.gravity = Gravity.CENTER_VERTICAL
        row.minimumHeight = dp(DiscoveryStyle.MIN_TOUCH_DP, density)
        val gutter = dp(DesignTokens.Layout.GUTTER_DP, density)
        row.setPadding(gutter, dp(DesignTokens.Space.SM_DP, density), gutter, dp(DesignTokens.Space.SM_DP, density))
        row.addView(icon(context, mark, density))
        val text = TextView(context)
        text.text = label
        if (onTap != null) text.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        if (onTap == null) DiscoveryStyle.styleMuted(text) else DiscoveryStyle.styleStatus(text)
        row.addView(text, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
            marginStart = dp(DiscoveryStyle.ICON_GAP_DP, density)
        })
        if (onTap != null) {
            row.contentDescription = label
            row.isClickable = true
            row.isFocusable = true
            DiscoveryStyle.chooserFeedback(row)
            row.setOnClickListener { onTap() }
        }
        return row
    }

    private fun plain(context: Context, label: String, onTap: () -> Unit, density: Float): Button {
        val view = Button(context)
        view.text = label
        view.contentDescription = label
        DiscoveryStyle.stylePlain(view)
        view.isClickable = true
        view.isFocusable = true
        DiscoveryStyle.chooserFeedback(view)
        view.setPaddingRelative(dp(DesignTokens.Layout.GUTTER_DP, density), view.paddingTop, view.paddingEnd, view.paddingBottom)
        view.setOnClickListener { onTap() }
        return view
    }

    private fun bindFooter(footer: LinearLayout, model: ChooserModel, density: Float, stacked: Boolean) {
        footer.removeAllViews()
        footer.orientation = if (stacked) LinearLayout.VERTICAL else LinearLayout.HORIZONTAL
        footer.gravity = if (stacked) Gravity.START else Gravity.CENTER_VERTICAL
        footer.setPadding(0, dp(DesignTokens.Space.LG_DP, density), 0, 0)
        val requirement = TextView(footer.context)
        requirement.text = DiscoveryStyle.Copy.REQUIRES
        DiscoveryStyle.styleMuted(requirement)
        val version = TextView(footer.context)
        version.text = ChooserContract.versionShown(model.versionName, model.versionCode)
        version.contentDescription = ChooserContract.versionSpoken(model.versionName, model.versionCode)
        DiscoveryStyle.styleCaption(version)
        if (stacked) {
            footer.addView(requirement, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            footer.addView(version, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                topMargin = dp(DesignTokens.Layout.LINE_GAP_DP, density)
            })
        } else {
            footer.addView(requirement, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            footer.addView(version, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                marginStart = dp(DesignTokens.Space.MD_DP, density)
            })
        }
    }

    private fun divider(context: Context, density: Float): View {
        val rule = View(context)
        rule.setBackgroundColor(DiscoveryStyle.palette.rule)
        rule.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        val params = LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            (DesignTokens.Layout.HAIRLINE_DP * density).toInt().coerceAtLeast(1),
        )
        params.marginStart = dp(DesignTokens.Layout.TEXT_RAIL_DP, density)
        rule.layoutParams = params
        return rule
    }

    private fun icon(context: Context, drawable: Drawable, density: Float, sizeDp: Int = DiscoveryStyle.ICON_DP): ImageView {
        val view = ImageView(context)
        view.setImageDrawable(drawable)
        view.scaleType = ImageView.ScaleType.CENTER_INSIDE
        view.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        val px = dp(sizeDp, density)
        view.layoutParams = LinearLayout.LayoutParams(px, px)
        return view
    }

    private fun gap(density: Float) =
        LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(DesignTokens.Layout.LINE_GAP_DP, density)
        }

    private fun dp(value: Int, density: Float) = (value * density).toInt()
}
