package expo.modules.appsharemirror

import kotlin.math.roundToInt

/** Both choices are required. Zero is explicit Auto, null is never a wire value. */
@ConsistentCopyVisibility
internal data class MirrorStreamPreferences private constructor(
  val maxFrameRate: Int,
  val maxStreamLongEdge: Int,
  val fps: Int,
) {
  val autoFPS get() = maxFrameRate == 0

  fun sameChoice(other: MirrorStreamPreferences) =
    maxFrameRate == other.maxFrameRate && maxStreamLongEdge == other.maxStreamLongEdge

  companion object {
    fun resolve(
      rate: Any?, longEdge: Any?, refreshRate: Float? = null, powerSave: Boolean = false,
    ): MirrorStreamPreferences? {
      val cap = (rate as? Number)?.toDouble() ?: return null
      val edge = (longEdge as? Number)?.toDouble() ?: return null
      if (cap != 0.0 && cap != 30.0 && cap != 60.0 && cap != 120.0) return null
      if (edge != 0.0 && edge != 1280.0 && edge != 1920.0 && edge != 2560.0 && edge != 3840.0) return null
      val panel = refreshRate?.takeIf { it.isFinite() && it > 0 }?.roundToInt() ?: 60
      val ceiling = when {
        cap > 0 -> cap.toInt()
        powerSave -> 60
        else -> 120
      }
      return MirrorStreamPreferences(cap.toInt(), edge.toInt(), panel.coerceIn(24, ceiling))
    }
  }
}
