package sill.android

import android.content.Context
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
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

    /**
     * A Mac row's badge word and the detail after it: "Paired · Tailscale" is ("Paired", "Tailscale").
     * A blank detail has no badge, so a badge never shows without its word.
     */
    val status: Pair<String, String>
        get() {
            val word = detail.substringBefore(" · ")
            return if (word == "Paired") {
                word to detail.substringAfter(" · ", "")
            } else {
                "" to detail
            }
        }
}

internal enum class Accessory { CHEVRON, PLUS, NONE }

/**
 * Chooser capabilities and the words [Surfaces.visible] fills. Callbacks are inert in fixtures.
 * [tiles] false is list style, whose header control reads "Show as tiles".
 */
internal data class ChooserModel(
    val caps: Set<String>,
    val status: String = "",
    val nearbySearch: DiscoveryLoop.NearbySearch = DiscoveryLoop.NearbySearch.AUTOMATIC,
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
) {
    val looking: String get() = when (nearbySearch) {
        DiscoveryLoop.NearbySearch.AUTOMATIC -> DiscoveryStyle.Copy.LOOKING
        DiscoveryLoop.NearbySearch.SEARCHING -> DiscoveryStyle.Copy.LOOKING_NEARBY
        DiscoveryLoop.NearbySearch.STOPPED -> DiscoveryStyle.Copy.SEARCH_STOPPED
    }

    val slots: List<Surfaces.Slot> get() {
        val visibleCaps = when (nearbySearch) {
            DiscoveryLoop.NearbySearch.AUTOMATIC -> caps
            DiscoveryLoop.NearbySearch.SEARCHING -> caps + setOf("nearbyHint", "searchingNearby")
            DiscoveryLoop.NearbySearch.STOPPED -> caps + "nearbyHint"
        }
        return Surfaces.visible(Surfaces.CHOOSER, visibleCaps)
    }
}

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
        for (slot in model.slots) {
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
        appearanceRows: View? = null,
    ) {
        val scale = if (density <= 0f) 1f else density
        val context = column.context
        val slots = model.slots
        val focused = column.findFocus()
        val focusKey = focused?.tag as? FocusKey
        val touchFocusable = focused?.isFocusableInTouchMode == true
        val kept = footer.takeIf { it.parent === column }
        val drop = (0 until column.childCount).map { column.getChildAt(it) }.filter { it !== kept && it !== appearanceRows }
        drop.forEach { column.removeView(it) }
        var at = when {
            appearanceRows?.parent === column -> column.indexOfChild(appearanceRows)
            kept != null -> column.indexOfChild(kept)
            else -> column.childCount
        }
        fun add(view: View, topDp: Int, wrap: Boolean = false) {
            val params = LinearLayout.LayoutParams(
                if (wrap) ViewGroup.LayoutParams.WRAP_CONTENT else ViewGroup.LayoutParams.MATCH_PARENT,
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
                "updateLink" -> add(
                    action(context, slot.label, ButtonHierarchy.LINK, FocusKey("slot:updateLink"), model.onUpdateLink),
                    DesignTokens.Space.SM_DP,
                    wrap = true,
                )
                "macRow" -> add(macBlock(context, model, columnWidthPx, scale, fontScale), DesignTokens.Space.SM_DP)
                "looking" -> add(emptyHero(context, model.looking), DesignTokens.Space.LG_DP)
                "searchNearby" -> {
                    val control = action(
                        context, slot.label, ButtonHierarchy.LINK, FocusKey("slot:nearbySearch"), model.onSearchNearby,
                        icon = DiscoveryStyle.radioMark(scale, context.viewerPalette().textPrimary),
                    )
                    val gutter = dp(DesignTokens.Layout.GUTTER_DP, scale)
                    control.setPaddingRelative(gutter, control.paddingTop, gutter, control.paddingBottom)
                    add(control, DesignTokens.Space.SM_DP, wrap = true)
                }
                "alsoLooking" -> {
                    val label = words(context, slot.label, GalaxyType.CALLOUT, context.viewerPalette().textSecondary)
                    val gutter = dp(DesignTokens.Layout.GUTTER_DP, scale)
                    label.setPaddingRelative(gutter, 0, gutter, 0)
                    add(label, DesignTokens.Space.SM_DP, wrap = true)
                }
                "addMac" -> {
                    // Secondary in every state: surfaces.json keeps Sign In as the chooser's one primary.
                    add(
                        action(
                            context, DiscoveryStyle.Copy.ADD_MAC, ButtonHierarchy.SECONDARY, FocusKey("slot:addMac"), model.onAddMac,
                            icon = DiscoveryStyle.plusMark(scale, context.viewerPalette().fgBrand),
                        ),
                        DesignTokens.Space.SM_DP,
                    )
                }
                "permissionSetup" -> model.onPermissions?.let {
                    add(permissionBanner(context, slot.label, it), DesignTokens.Space.SM_DP)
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
        val page = FrameLayout(context).apply { setBackgroundColor(context.viewerPalette().bgCanvas) }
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
        DiscoveryStyle.applyCard(row)
        val pad = dp(DesignTokens.Space.LG_DP, density)
        row.setPadding(pad, dp(DesignTokens.Space.SM_DP, density), pad, dp(DesignTokens.Space.SM_DP, density))
        row.minimumHeight = dp(DiscoveryStyle.ROW_MIN_DP, density)
        val mark = GalaxyStyles.featuredIcon(
            context,
            ViewerIcon(ViewerGlyph.WINDOW, dp(DesignTokens.Component.FeaturedIcon.GLYPH_MD_DP, density)),
            GalaxyStyles.FeaturedSize.MD,
            brand = true,
        )
        row.addView(mark, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            marginEnd = dp(DesignTokens.Space.MD_DP, density)
        })
        val title = words(context, DiscoveryStyle.Copy.YOUR_MACS, GalaxyType.SCREEN_TITLE, context.viewerPalette().textPrimary)
        title.isAccessibilityHeading = true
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
                setColor(context.viewerPalette().bgControl)
            }, dp(DesignTokens.Space.XS_DP, density))
            button.backgroundTintList = null
            button.stateListAnimator = null
            button.setPadding(0, 0, 0, 0)
            button.scaleType = ImageView.ScaleType.CENTER
            button.setImageDrawable(if (model.tiles) DiscoveryStyle.listMark(density, context.viewerPalette().fgBrand) else DiscoveryStyle.gridMark(density, context.viewerPalette().fgBrand))
            button.setOnClickListener { model.onToggleStyle() }
            DiscoveryStyle.chooserFeedback(button, DiscoveryStyle.MIN_TOUCH_DP / 2)
            row.addView(button, LinearLayout.LayoutParams(
                dp(DiscoveryStyle.MIN_TOUCH_DP, density),
                dp(DiscoveryStyle.MIN_TOUCH_DP, density),
            ).apply {
                marginStart = dp(DesignTokens.Space.SM_DP, density)
            })
        }
        return row
    }

    private fun statusLine(context: Context, model: ChooserModel): TextView {
        val view = words(context, model.status, GalaxyType.CALLOUT, context.viewerPalette().textSecondary)
        view.accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        return view
    }

    /**
     * No Mac listed: the AppShare mark in a gray featured icon (C12 lg), then the looking line as the
     * empty state's title. That line is the icon's visible word, so the icon itself stays decorative and
     * the contract sequence keeps one text element here.
     */
    private fun emptyHero(context: Context, label: String): View {
        val stack = LinearLayout(context)
        stack.orientation = LinearLayout.VERTICAL
        stack.gravity = Gravity.CENTER_HORIZONTAL
        DiscoveryStyle.applyCard(stack)
        val pad = GalaxyStyles.dp(context, DesignTokens.Space.XL_DP)
        stack.setPadding(pad, pad, pad, pad)
        val mark = InsetDrawable(requireNotNull(context.getDrawable(R.drawable.ic_launcher_foreground)), MARK_BLEED)
        stack.addView(
            GalaxyStyles.featuredIcon(context, mark, GalaxyStyles.FeaturedSize.LG),
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT),
        )
        val title = words(context, label, GalaxyType.TITLE, context.viewerPalette().textPrimary)
        title.gravity = Gravity.CENTER
        stack.addView(title, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            topMargin = GalaxyStyles.dp(context, DesignTokens.Space.XL_DP)
        })
        return stack
    }

    /**
     * Camera or microphone setup as the C14 inline warning banner. The labelled warning badge supplies the
     * status colours (fill 950, border 800, words 200), reshaped to the banner's radius.md and 48 dp target,
     * so the hue always travels with "Set up app permissions" and is read only through GalaxyStyles.
     */
    private fun permissionBanner(context: Context, label: String, onTap: () -> Unit): View {
        val words = GalaxyStyles.badge(
            context, label, AppShareTone.WARNING, GalaxyStyles.BadgeKind.ICON, GalaxyStyles.BadgeSize.MD, icon = WarningMark(),
        )
        val face = words.background.mutate()
        (face as? GradientDrawable)?.cornerRadius = GalaxyStyles.dp(context, DesignTokens.Radius.MD_DP).toFloat()
        words.background = null
        words.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        GalaxyType.CALLOUT.style(words, weight = BANNER_WEIGHT)
        words.maxLines = Int.MAX_VALUE
        words.minHeight = 0
        words.gravity = Gravity.CENTER_VERTICAL or Gravity.START
        words.setPaddingRelative(0, 0, 0, 0)
        val glyphPx = GalaxyStyles.dp(context, DesignTokens.Component.Icon.MD_DP)
        words.compoundDrawablesRelative[0]?.let { glyph ->
            glyph.setBounds(0, 0, glyphPx, glyphPx)
            words.setCompoundDrawablesRelative(glyph, null, null, null)
        }
        words.compoundDrawablePadding = GalaxyStyles.dp(context, DesignTokens.Space.SM_DP)
        val banner = object : FrameLayout(context) {
            override fun getAccessibilityClassName(): CharSequence = Button::class.java.name
        }
        banner.tag = FocusKey("slot:permissionSetup")
        banner.background = face
        banner.minimumHeight = GalaxyStyles.dp(context, DesignTokens.MinTarget.ANDROID)
        val padX = GalaxyStyles.dp(context, DesignTokens.Space.LG_DP)
        val padY = GalaxyStyles.dp(context, DesignTokens.Space.SM_DP)
        banner.setPaddingRelative(padX, padY, padX, padY)
        banner.addView(words, FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER_VERTICAL,
        ))
        banner.contentDescription = label
        banner.isClickable = true
        banner.isFocusable = true
        DiscoveryStyle.chooserFeedback(banner, DesignTokens.Radius.MD_DP)
        banner.setOnClickListener { onTap() }
        return banner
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
        card.background = GradientDrawable().apply {
            setColor(context.viewerPalette().bgSurface)
            cornerRadius = dp(DesignTokens.Radius.MD_DP, density).toFloat()
        }
        card.clipToOutline = true
        entries.forEachIndexed { index, entry ->
            if (index > 0) card.addView(divider(context, density))
            card.addView(workspaceRow(context, entry, keys[index], density, badge = true))
        }
        return card
    }

    private fun tile(context: Context, entry: ChooserEntry, key: FocusKey, density: Float): View {
        val card = LinearLayout(context)
        card.orientation = LinearLayout.VERTICAL
        DiscoveryStyle.applyCard(card)
        val (word, rest) = entry.status
        val head = LinearLayout(context)
        head.orientation = LinearLayout.HORIZONTAL
        head.gravity = Gravity.CENTER_VERTICAL
        head.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        val inset = dp(DesignTokens.Space.MD_DP, density)
        head.setPadding(inset, inset, inset, inset)
        head.addView(GalaxyStyles.featuredIcon(
            context, desktopMark(context, density, entry.available), GalaxyStyles.FeaturedSize.SM,
        ))
        val title = words(context, entry.title, GalaxyType.HEADLINE, context.viewerPalette().textPrimary)
        title.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        head.addView(title, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
            marginStart = dp(DesignTokens.Space.SM_DP, density)
            marginEnd = dp(DesignTokens.Space.SM_DP, density)
        })
        if (word.isNotEmpty()) {
            val badge = GalaxyStyles.badge(context, word)
            badge.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            head.addView(badge)
        }
        card.addView(head)
        val band = FrameLayout(context)
        band.setBackgroundColor(context.viewerPalette().bgControl)
        band.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        val mark = icon(context, desktopMark(context, density, entry.available), density)
        band.addView(mark, FrameLayout.LayoutParams(
            dp(DiscoveryStyle.ICON_DP, density),
            dp(DiscoveryStyle.ICON_DP, density),
            Gravity.CENTER,
        ))
        card.addView(band, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(DiscoveryStyle.ROW_MIN_DP, density)))
        if (rest.isNotEmpty()) {
            val detail = words(context, rest, GalaxyType.CALLOUT, context.viewerPalette().textSecondary)
            detail.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            detail.setPadding(inset, dp(DesignTokens.Space.SM_DP, density), inset, inset)
            card.addView(detail)
        }
        bindRow(card, entry, key)
        return card
    }

    private fun workspaceRow(context: Context, entry: ChooserEntry, key: FocusKey, density: Float, badge: Boolean): View {
        val row = LinearLayout(context)
        row.orientation = LinearLayout.HORIZONTAL
        row.gravity = Gravity.CENTER_VERTICAL
        row.minimumHeight = dp(DiscoveryStyle.ROW_MIN_DP, density)
        val gutter = dp(DesignTokens.Layout.GUTTER_DP, density)
        row.setPadding(gutter, dp(DesignTokens.Space.MD_DP, density), gutter, dp(DesignTokens.Space.MD_DP, density))
        row.addView(GalaxyStyles.featuredIcon(
            context, desktopMark(context, density, entry.available), GalaxyStyles.FeaturedSize.SM,
        ))
        val text = LinearLayout(context)
        text.orientation = LinearLayout.VERTICAL
        text.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        val (word, detail) = if (badge) entry.status else "" to entry.detail
        text.addView(words(context, entry.title, GalaxyType.HEADLINE, context.viewerPalette().textPrimary))
        if (detail.isNotEmpty()) {
            text.addView(words(context, detail, GalaxyType.CALLOUT, context.viewerPalette().textSecondary), gap(density))
        }
        row.addView(text, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
            marginStart = dp(DiscoveryStyle.ICON_GAP_DP, density)
        })
        if (word.isNotEmpty()) {
            val pill = GalaxyStyles.badge(context, word)
            pill.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            row.addView(pill, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                marginStart = dp(DesignTokens.Space.SM_DP, density)
            })
        }
        val accessory = when (entry.accessory) {
            Accessory.CHEVRON -> DiscoveryStyle.chevronMark(density, context.viewerPalette().fgBrand)
            Accessory.PLUS -> DiscoveryStyle.plusMark(density, context.viewerPalette().fgBrand)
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
        // The network icon draws at 20 dp, centred in the 28 dp icon slot. It stays neutral.
        val mark = icon(context, DiscoveryStyle.networkMark(context).apply { setTint(context.viewerPalette().textPrimary) }, density)
        val markInset = dp((DiscoveryStyle.ICON_DP - DesignTokens.Component.Icon.MD_DP) / 2, density)
        mark.setPadding(markInset, markInset, markInset, markInset)
        mark.scaleType = ImageView.ScaleType.FIT_CENTER
        summary.addView(mark)
        val lines = LinearLayout(context)
        lines.orientation = LinearLayout.VERTICAL
        for (slot in slots) {
            when (slot.id) {
                "networkTitle" -> {
                    val title = words(context, slot.label, GalaxyType.HEADLINE, context.viewerPalette().textPrimary)
                    title.isAccessibilityHeading = true
                    lines.addView(title)
                }
                "networkStatus" -> lines.addView(
                    words(context, model.networkStatus, GalaxyType.CALLOUT, context.viewerPalette().textSecondary),
                    gap(density),
                )
                "networkAccount" -> lines.addView(
                    words(context, model.networkAccount, GalaxyType.CALLOUT, context.viewerPalette().textSecondary),
                    gap(density),
                )
            }
        }
        summary.addView(lines, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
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
                // Sign In is the chooser's one primary (brand fill); Sign Out and Cancel are secondary.
                val hierarchy = if (slot.role == Surfaces.Role.PRIMARY) ButtonHierarchy.PRIMARY else ButtonHierarchy.SECONDARY
                val label = connectLabel ?: slot.label
                action(context, label, hierarchy, FocusKey("slot:${slot.id}"), {
                    when (slot.id) {
                        "signIn" -> if (connectLabel != null) model.onConnectNetwork?.invoke() else model.onSignIn()
                        "signOut", "signOutToo" -> model.onSignOut()
                        "networkCancel" -> model.onCancelAuth()
                    }
                })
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
            val hint = words(context, slots.first { it.id == "networkHint" }.label, GalaxyType.CALLOUT, context.viewerPalette().textSecondary)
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
                card.addView(workspaceRow(context, entry, peerKeys[index], density, badge = false))
            }
        }
        if (slots.any { it.id == "cancelConnection" }) {
            val cancel = action(context, "Cancel Connection", ButtonHierarchy.LINK, FocusKey("slot:cancelConnection"), model.onCancelConnection)
            card.addView(cancel, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                marginStart = dp(DesignTokens.Layout.TEXT_RAIL_DP, density)
                bottomMargin = dp(DesignTokens.Space.SM_DP, density)
            })
        }
        return card
    }

    /** A chooser button in the C1 hierarchy from [GalaxyStyles.button]. Its words are its accessibility label. */
    private fun action(
        context: Context,
        label: String,
        hierarchy: ButtonHierarchy,
        key: FocusKey,
        onTap: () -> Unit,
        icon: Drawable? = null,
    ): Button = Button(context).apply {
        tag = key
        text = label
        contentDescription = label
        letterSpacing = 0f
        GalaxyStyles.button(this, hierarchy, icon = icon, palette = context.viewerPalette())
        setOnClickListener { onTap() }
    }

    private fun words(context: Context, label: String, type: GalaxyType, color: Int): TextView =
        TextView(context).apply {
            text = label
            setTextColor(color)
            type.style(this)
        }

    private fun bindFooter(footer: LinearLayout, model: ChooserModel, density: Float, stacked: Boolean) {
        footer.removeAllViews()
        footer.orientation = if (stacked) LinearLayout.VERTICAL else LinearLayout.HORIZONTAL
        footer.gravity = if (stacked) Gravity.START else Gravity.CENTER_VERTICAL
        footer.setPadding(0, dp(DesignTokens.Space.LG_DP, density), 0, 0)
        val requirement = words(footer.context, DiscoveryStyle.Copy.REQUIRES, GalaxyType.CALLOUT, footer.context.viewerPalette().textSecondary)
        // Version line: caption in text.tertiary.
        val version = words(
            footer.context,
            ChooserContract.versionShown(model.versionName, model.versionCode),
            GalaxyType.CAPTION,
            footer.context.viewerPalette().textTertiary,
        )
        version.contentDescription = ChooserContract.versionSpoken(model.versionName, model.versionCode)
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
        rule.setBackgroundColor(context.viewerPalette().borderPrimary)
        rule.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        val params = LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            (DesignTokens.Layout.HAIRLINE_DP * density).toInt().coerceAtLeast(1),
        )
        params.marginStart = dp(DesignTokens.Layout.TEXT_RAIL_DP, density)
        rule.layoutParams = params
        return rule
    }

    private fun desktopMark(context: Context, density: Float, available: Boolean): Drawable {
        val palette = context.viewerPalette()
        return DiscoveryStyle.desktopMark(density, color = if (available) palette.textPrimary else palette.textSecondary)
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

    /**
     * The launcher mark keeps the adaptive icon's safe-zone margin (about 45 % of its box is the mark).
     * A negative fractional inset lets the two windows fill the featured icon's glyph box instead.
     */
    private const val MARK_BLEED = -0.55f

    /** Banner words use the callout semibold variant. */
    private const val BANNER_WEIGHT = 600
}

/**
 * A line warning glyph on the 24 grid (rounded triangle, exclamation), 2 dp stroke with round caps.
 * It takes its colour only from [setTintList], so the banner's badge tints it with the warning words' token.
 */
private class WarningMark : Drawable() {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }
    private var tint: ColorStateList? = null

    override fun draw(canvas: Canvas) {
        val box = bounds
        if (box.isEmpty) return
        val unit = minOf(box.width(), box.height()) / GRID
        val colours = tint ?: return
        paint.color = colours.getColorForState(state, colours.defaultColor)
        paint.strokeWidth = STROKE * unit
        canvas.save()
        canvas.translate(box.exactCenterX() - GRID * unit / 2, box.exactCenterY() - GRID * unit / 2)
        val triangle = Path().apply {
            moveTo(12f * unit, 3.5f * unit)
            lineTo(21.5f * unit, 20f * unit)
            lineTo(2.5f * unit, 20f * unit)
            close()
        }
        canvas.drawPath(triangle, paint)
        canvas.drawLine(12f * unit, 9.5f * unit, 12f * unit, 13.5f * unit, paint)
        canvas.drawPoint(12f * unit, 16.75f * unit, paint)
        canvas.restore()
    }

    override fun setTintList(tint: ColorStateList?) {
        this.tint = tint
        invalidateSelf()
    }

    override fun isStateful() = tint?.isStateful == true
    override fun onStateChange(state: IntArray): Boolean = isStateful.also { if (it) invalidateSelf() }
    override fun setAlpha(alpha: Int) { paint.alpha = alpha }
    override fun setColorFilter(colorFilter: android.graphics.ColorFilter?) { paint.colorFilter = colorFilter }
    @Deprecated("Deprecated in Java")
    override fun getOpacity() = PixelFormat.TRANSLUCENT

    private companion object {
        const val GRID = 24f
        const val STROKE = 2f
    }
}
