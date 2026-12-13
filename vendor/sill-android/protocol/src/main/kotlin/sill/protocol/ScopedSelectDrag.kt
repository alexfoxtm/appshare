package sill.protocol

import java.util.UUID
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/**
 * Kind 222: one finished text-selection stroke, sent after the finger lifts.
 * Points are pairs in [0, 1). The host replays them. This phone does not hold a button down.
 */
object ScopedSelectDrag {
    const val MAX_POINTS = 64
    const val MAX_HELD_MS = 10_000
    const val MAX_BYTES = 2048

    /** The publication UUID the phone already has. Window switch first, then a field-tap grant. */
    fun grant(list: WindowList?): String? {
        val scoped = list?.scopedWindowSwitch
        if (scoped != null && ScopedField.validToken(scoped)) return scoped
        val field = list?.fieldTapScope
        if (field != null && ScopedField.validToken(field)) return field
        return null
    }

    class Recorder(
        val grant: String,
        private val viewW: Double,
        private val viewH: Double,
        private val beganAt: Long,
        val stroke: String = UUID.randomUUID().toString(),
    ) {
        private val points = ArrayList<DoubleArray>()

        /** Quantize onto the wire grid. A repeated point is kept once. Letterbox points are refused. */
        fun sample(x: Double, y: Double): Boolean {
            if (!x.isFinite() || !y.isFinite() || x !in 0.0..<1.0 || y !in 0.0..<1.0) return false
            val qx = floor(x * 1_000_000.0) / 1_000_000.0
            val qy = floor(y * 1_000_000.0) / 1_000_000.0
            val last = points.lastOrNull()
            if (last != null && last[0] == qx && last[1] == qy) return true
            points.add(doubleArrayOf(qx, qy))
            if (points.size > MAX_POINTS) thin()
            return true
        }

        /** The marker map [Session.input] turns into kind 222, or null when the stroke cannot be sent. */
        fun body(now: Long): Map<String, Any?>? {
            val held = now - beganAt
            if (held !in 0..MAX_HELD_MS.toLong() || points.size < 2) return null
            return linkedMapOf(
                "scopedSelectDrag" to true,
                "grant" to grant,
                "stroke" to stroke,
                "points" to points.map { listOf(it[0], it[1]) },
                "heldMs" to held.toInt(),
            )
        }

        private fun thin() {
            var least = 1
            var smallest = Double.POSITIVE_INFINITY
            for (i in 1 until points.size - 1) {
                val error = turnError(i)
                if (error < smallest) {
                    smallest = error
                    least = i
                }
            }
            points.removeAt(least)
        }

        private fun turnError(i: Int): Double {
            val start = points[i - 1]
            val middle = points[i]
            val end = points[i + 1]
            val dx = (end[0] - start[0]) * viewW
            val dy = (end[1] - start[1]) * viewH
            val x = (middle[0] - start[0]) * viewW
            val y = (middle[1] - start[1]) * viewH
            val lengthSquared = dx * dx + dy * dy
            val fraction = if (lengthSquared > 0.0) min(1.0, max(0.0, (x * dx + y * dy) / lengthSquared)) else 0.0
            return hypot(x - fraction * dx, y - fraction * dy)
        }
    }
}
