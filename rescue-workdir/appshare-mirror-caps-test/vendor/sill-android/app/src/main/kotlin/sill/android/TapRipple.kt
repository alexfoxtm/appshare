package sill.android

/**
 * The ring drawn at a finger tap on the stream when this phone is not showing a cursor.
 * It starts small and fades as it grows. Click, scroll, and keyboard stay untouched.
 */
internal object TapRipple {
    const val DURATION_MS = 280L
    private const val START_DP = 6f
    private const val GROW_DP = 10f

    fun progress(elapsedMs: Long): Float = when {
        elapsedMs <= 0L -> 0f
        elapsedMs >= DURATION_MS -> 1f
        else -> elapsedMs.toFloat() / DURATION_MS.toFloat()
    }

    fun radiusPx(elapsedMs: Long, density: Float): Float {
        val t = progress(elapsedMs)
        return (START_DP + GROW_DP * t) * density
    }

    /** Opaque enough to read on the picture at the start, gone when the ripple ends. */
    fun alpha(elapsedMs: Long): Int {
        val t = progress(elapsedMs)
        return ((1f - t) * 230f + 0.5f).toInt().coerceIn(0, 255)
    }
}
