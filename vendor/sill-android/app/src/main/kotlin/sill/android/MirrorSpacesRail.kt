package sill.android

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Bitmap
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import sill.protocol.DesignTokens
import sill.protocol.ViewerModes

internal data class MirrorWorkspaceTile(
    val display: String, val space: String?, val label: String, val selected: Boolean, val displayLabel: String? = null,
    val displayOnly: Boolean = false,
)

/** Each tile names one desktop. A picture taken on this device wins; otherwise the host's picture is drawn. */
internal class MirrorSpacesRail(context: Context, private val select: (MirrorWorkspaceTile) -> Unit) :
    HorizontalScrollView(context) {
    private val track = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
    }
    private var tiles = emptyList<MirrorWorkspaceTile>()
    private var topologyRevision: String? = null
    private var selectedKey: Pair<String, String?>? = null
    private var actionsEnabled = false
    private val regular get() = resources.configuration.screenWidthDp >= 600
    val compactMinimumWidth get() = dp(if (regular) 104 else 92)
    val compactMinimumHeight get() = dp(if (regular) 86 else 78)
    val hasCards get() = track.childCount > 0

    init {
        isHorizontalScrollBarEnabled = false
        isFocusable = false
        overScrollMode = OVER_SCROLL_NEVER
        contentDescription = "Mac desktops"
        clipToPadding = false
        setPadding(0, dp(10), 0, dp(10))
        addView(track, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.MATCH_PARENT))
    }

    fun show(mirror: ViewerModes.Mirror?, enabled: Boolean, pictures: Map<Pair<String, String>, Bitmap>,
             canControl: Boolean = enabled) {
        val next = mirrorWorkspaceTiles(mirror)
        val nextRevision = mirror?.workspaces?.revision ?: mirror?.spaces?.revision
        val nextSelected = next.firstOrNull { it.selected }?.let { it.display to it.space }
        val revealSelection = nextSelected != selectedKey
        val membershipChanged = next.map { it.display to it.space } != tiles.map { it.display to it.space }
        if (membershipChanged || nextRevision != topologyRevision) {
            val cancel = MotionEvent.obtain(0, 0, MotionEvent.ACTION_CANCEL, 0f, 0f, 0)
            dispatchTouchEvent(cancel)
            cancel.recycle()
            for (index in 0 until track.childCount) track.getChildAt(index).cancelPendingInputEvents()
        }
        topologyRevision = nextRevision
        if (membershipChanged) {
            track.removeAllViews()
            next.forEach { tile ->
                track.addView(Card(context).apply {
                    setOnClickListener {
                        val current = tiles.firstOrNull { it.display == tile.display && it.space == tile.space }
                        if (actionsEnabled && current != null && !current.selected) select(current)
                    }
                }, LinearLayout.LayoutParams(compactMinimumWidth, dp(if (regular) 66 else 58)).apply {
                    marginEnd = dp(if (regular) 16 else 14)
                })
            }
        }
        tiles = next
        selectedKey = nextSelected
        actionsEnabled = enabled
        for (index in next.indices) {
            val tile = next[index]
            val picture = tile.space?.let { pictures[tile.display to it] }
            val card = track.getChildAt(index) as Card
            val cardHeight = dp(if (regular) 66 else 58)
            if (card.layoutParams.width != compactMinimumWidth || card.layoutParams.height != cardHeight) {
                card.layoutParams = LinearLayout.LayoutParams(compactMinimumWidth, cardHeight).apply {
                    marginEnd = dp(if (regular) 16 else 14)
                }
            }
            card.show(tile, picture, enabled && (canControl || tile.displayOnly))
        }
        minimumHeight = compactMinimumHeight
        requestLayout()
        if (revealSelection && nextSelected != null) post {
            if (selectedKey != nextSelected) return@post
            val index = tiles.indexOfFirst { it.display to it.space == nextSelected }
            val card = track.getChildAt(index) ?: return@post
            if (card.left < scrollX || card.right > scrollX + width) {
                requestChildRectangleOnScreen(track, android.graphics.Rect(card.left, 0, card.right, card.height), true)
            }
        }
    }

    fun suspendActions() {
        actionsEnabled = false
        for (index in 0 until track.childCount) track.getChildAt(index).isEnabled = false
    }

    private inner class Card(context: Context) : FrameLayout(context) {
        private var shownTile: MirrorWorkspaceTile? = null
        private var shownPicture: Bitmap? = null
        private var styledSelection: Boolean? = null
        private var styledRegular: Boolean? = null
        private val image = ImageView(context).apply { scaleType = ImageView.ScaleType.CENTER_CROP }
        private val title = TextView(context).apply {
            textSize = 11f
            gravity = Gravity.CENTER
            maxLines = 2
            setTextColor(DesignTokens.Neutral.TEXT)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        }
        init {
            clipToOutline = true
            addView(image, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
            addView(title, LayoutParams(LayoutParams.MATCH_PARENT, dp(32), Gravity.BOTTOM))
        }
        fun show(tile: MirrorWorkspaceTile, bitmap: Bitmap?, enabled: Boolean) {
            if (shownTile?.label != tile.label || shownTile?.displayLabel != tile.displayLabel) {
                title.text = listOfNotNull(tile.label, tile.displayLabel).joinToString("\n")
                contentDescription = listOfNotNull(tile.label, tile.displayLabel).joinToString(", ")
            }
            if (shownPicture !== bitmap || shownTile == null) {
                title.setBackgroundColor(if (bitmap == null) android.graphics.Color.TRANSPARENT else DesignTokens.Neutral.CONTROL)
                image.setImageBitmap(bitmap)
                image.visibility = if (bitmap == null) GONE else VISIBLE
                title.layoutParams.height = if (bitmap == null) LayoutParams.MATCH_PARENT else dp(32)
                shownPicture = bitmap
            }
            isSelected = tile.selected
            isEnabled = enabled && !tile.selected
            alpha = if (tile.selected || enabled) 1f else 0.55f
            if (styledSelection != tile.selected || styledRegular != regular) {
                val plate = GradientDrawable().apply {
                    cornerRadius = dp(if (regular) 10 else 9).toFloat()
                    setColor(if (tile.selected) DesignTokens.Neutral.DIVIDER else DesignTokens.Neutral.CONTROL)
                    if (tile.selected) setStroke(dp(1), DesignTokens.Neutral.ACTION)
                }
                background = RippleDrawable(ColorStateList.valueOf(DesignTokens.State.PRESS_OVERLAY), plate, null)
                styledSelection = tile.selected
                styledRegular = regular
            }
            shownTile = tile
        }
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()
}

internal fun mirrorWorkspaceTiles(mirror: ViewerModes.Mirror?): List<MirrorWorkspaceTile> {
    if (mirror == null) return emptyList()
    val catalog = mirror.workspaces
    if (catalog != null) {
        return catalog.displays.flatMap { display ->
            val displayIndex = mirror.displays.indexOfFirst { it.id == display.display }
            if (displayIndex < 0) return@flatMap emptyList()
            display.ids.mapIndexed { index, id ->
                MirrorWorkspaceTile(display.display, id, "Desktop ${index + 1}",
                    mirror.display == display.display && display.current == id, "Display ${displayIndex + 1}",
                    displayOnly = mirror.display != display.display && display.current == id)
            }
        }
    }
    mirror.spaces?.let { spaces ->
        return spaces.ids.mapIndexed { index, id ->
            val displayIndex = mirror.displays.indexOfFirst { it.id == mirror.display }
            MirrorWorkspaceTile(mirror.display, id, "Desktop ${index + 1}", spaces.current == id, "Display ${displayIndex + 1}")
        }
    }
    return mirror.displays.mapIndexed { index, display ->
        MirrorWorkspaceTile(display.id, null, "Display ${index + 1}", display.id == mirror.display, display.name, displayOnly = true)
    }
}
