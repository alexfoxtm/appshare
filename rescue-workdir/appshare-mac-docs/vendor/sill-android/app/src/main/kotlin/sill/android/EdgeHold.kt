package sill.android

import sill.protocol.Source
import sill.protocol.WindowList
import sill.protocol.WindowPicker
import kotlin.math.hypot

/**
 * Galaxy window mode: a finger held still on the left or right edge of the picture layer picks the
 * neighbouring window in the tab strip's order. The lift asks for that window through the existing
 * scoped switch, and the lift does not click. A point off the edges, a session that is not showing
 * one switchable window, and a side with no neighbour leave the picture's own hold alone.
 *
 * Look and behaviour reference: the Apple viewer edge hold in this checkout. Pure: no Android types.
 */
internal object EdgeHold {
    /** Density-independent pixels from the layer's left or right edge that count as that edge. */
    const val BAND_DP = 36f

    enum class Side { LEFT, RIGHT }

    data class Stage(val width: Float, val height: Float, val band: Float)

    data class Context(val windowMode: Boolean, val ids: List<Long>, val selected: Long?) {
        companion object {
            val NONE = Context(false, emptyList(), null)
        }
    }

    /** The tab strip's windows, in its order. [canSwitch] is false while a switch is already on its way. */
    fun context(list: WindowList?, canSwitch: Boolean): Context {
        if (!canSwitch) return Context.NONE
        val tabs = WindowPicker.scopedTabs(list)
        if (tabs.size < 2) return Context.NONE
        val selected = tabs.firstOrNull { it.selected }?.id ?: return Context.NONE
        if (list?.active != Source.Window(selected)) return Context.NONE
        return Context(true, tabs.map { it.id }, selected)
    }

    fun side(x: Float, y: Float, stage: Stage): Side? {
        if (stage.band <= 0f || stage.width <= stage.band * 2 || stage.height <= 0f) return null
        if (x < 0f || y < 0f || x > stage.width || y > stage.height) return null
        if (x <= stage.band) return Side.LEFT
        if (stage.width - x <= stage.band) return Side.RIGHT
        return null
    }

    /** The left edge steps back, the right edge steps forward, and neither wraps. */
    fun neighbor(side: Side, ids: List<Long>, selected: Long): Long? {
        val index = ids.indexOf(selected)
        if (index < 0) return null
        return ids.getOrNull(if (side == Side.LEFT) index - 1 else index + 1)
    }

    fun decide(x: Float, y: Float, stage: Stage, context: Context): Long? {
        val selected = context.selected
        if (!context.windowMode || selected == null) return null
        val side = side(x, y, stage) ?: return null
        return neighbor(side, context.ids, selected)
    }
}

/**
 * One finger's edge hold. [down] arms it, [moved] past the slop or [extraFinger] before the hold
 * disarms it, [fire] is the long press, and [lift] hands back the window to ask for. Once the hold
 * fires, every later event of the gesture is the edge hold's: [swallows] stays true until the
 * finger is up, so nothing reaches the Mac and the lift cannot click.
 */
internal class EdgeHoldFinger {
    private enum class State { IDLE, ARMED, HOLDING, SPENT }

    private var state = State.IDLE
    private var downX = 0f
    private var downY = 0f
    private var side: EdgeHold.Side? = null
    private var target: Long? = null

    val armed: Boolean get() = state == State.ARMED
    val swallows: Boolean get() = state == State.HOLDING || state == State.SPENT

    /** True when this down could become an edge hold. */
    fun down(x: Float, y: Float, stage: EdgeHold.Stage, context: EdgeHold.Context): Boolean {
        reset()
        if (EdgeHold.decide(x, y, stage, context) == null) return false
        downX = x
        downY = y
        side = EdgeHold.side(x, y, stage)
        state = State.ARMED
        return true
    }

    fun moved(x: Float, y: Float, slop: Float) {
        if (state == State.ARMED && hypot(x - downX, y - downY) > slop) reset()
    }

    /** A second finger before the hold leaves the gesture to the picture. After it, no window is asked for. */
    fun extraFinger() {
        when (state) {
            State.ARMED -> reset()
            State.HOLDING -> {
                state = State.SPENT
                target = null
            }
            else -> {}
        }
    }

    /** The long press. The window it picks, or null when the edge no longer has a neighbour. */
    fun fire(stage: EdgeHold.Stage, context: EdgeHold.Context): Long? {
        if (state != State.ARMED) return null
        val id = EdgeHold.decide(downX, downY, stage, context)
        if (id == null) {
            reset()
            return null
        }
        target = id
        state = State.HOLDING
        return id
    }

    /** The window to ask for, only if the strip still puts it on the same side of the same selection. */
    fun lift(context: EdgeHold.Context): Long? {
        val id = target.takeIf { state == State.HOLDING }
        val held = side
        reset()
        if (id == null || held == null || !context.windowMode) return null
        val selected = context.selected ?: return null
        return id.takeIf { EdgeHold.neighbor(held, context.ids, selected) == it }
    }

    fun reset() {
        state = State.IDLE
        side = null
        target = null
    }
}
