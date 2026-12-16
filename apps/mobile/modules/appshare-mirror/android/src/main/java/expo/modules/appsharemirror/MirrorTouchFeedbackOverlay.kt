package expo.modules.appsharemirror

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.os.SystemClock
import android.provider.Settings
import android.view.View

/**
 * A transparent child view above the picture that paints [MirrorTouchFeedback]
 * marks where a touch was really sent as a click. It is not a control: touches
 * pass through to the Mirror view. It never touches the decoder, the feeder
 * queue or the Surface that shows video, and it stops invalidating as soon as
 * the marks expire, so nothing repaints while idle.
 */
internal class MirrorTouchFeedbackOverlay(context: Context) : View(context) {
  private val feedback = MirrorTouchFeedback(animationsEnabled())
  private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
  private val edge = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE }

  init {
    isClickable = false
    isFocusable = false
    importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
  }

  fun tap(at: MirrorGeometry.Point) {
    feedback.tap(at, SystemClock.uptimeMillis())
    postInvalidateOnAnimation()
  }

  fun secondaryTap(at: MirrorGeometry.Point) {
    feedback.secondaryTap(at, SystemClock.uptimeMillis())
    postInvalidateOnAnimation()
  }

  fun beginHold(at: MirrorGeometry.Point) {
    feedback.beginHold(at, SystemClock.uptimeMillis())
    postInvalidateOnAnimation()
  }

  fun beginDrag() {
    feedback.beginDrag(SystemClock.uptimeMillis())
    postInvalidateOnAnimation()
  }

  fun moveHold(at: MirrorGeometry.Point) {
    feedback.moveHold(at)
    postInvalidateOnAnimation()
  }

  fun endHold() {
    feedback.endHold(SystemClock.uptimeMillis())
    postInvalidateOnAnimation()
  }

  fun clear() {
    if (!feedback.isActive) return
    feedback.clear()
    postInvalidateOnAnimation()
  }

  override fun onDraw(canvas: Canvas) {
    val now = SystemClock.uptimeMillis()
    feedback.tick(now)
    val density = resources.displayMetrics.density
    for (ripple in feedback.ripples) drawRipple(canvas, ripple, now, density)
    for (hold in feedback.holds) drawHold(canvas, hold, now, density)
    // A mark still moving is the only reason to draw again: a resting ring
    // waits for the next touch, and idle draws no frame at all.
    if (needsFrame(now)) postInvalidateOnAnimation()
  }

  private fun needsFrame(now: Long): Boolean {
    if (feedback.ripples.isNotEmpty()) return true
    return feedback.holds.any { hold ->
      now < hold.start + GROW_MILLIS ||
        (hold.dragAt?.let { now < it + TIGHTEN_MILLIS } == true) ||
        (hold.endAt?.let { now < it + feedback.holdFade } == true)
    }
  }

  private fun drawRipple(
    canvas: Canvas,
    ripple: MirrorTouchFeedback.Ripple,
    now: Long,
    density: Float,
  ) {
    if (now < ripple.start) return
    val t = ((now - ripple.start).toFloat() / feedback.rippleLength).coerceIn(0f, 1f)
    val animated = feedback.animationsEnabled
    val radius = if (ripple.kind == MirrorTouchFeedback.ClickKind.PRIMARY) 26f else 24f
    val eased = if (animated) easeOut(t) else 0.6f
    val opacity = if (animated) {
      if (t < 0.4f) 0.95f - 0.25f * (t / 0.4f) else 0.7f * (1f - (t - 0.4f) / 0.6f)
    } else {
      0.8f
    }
    val color = if (ripple.kind == MirrorTouchFeedback.ClickKind.PRIMARY) primary else secondary
    ring(canvas, ripple.at, radius * (0.35f + 0.9f * eased) * density, color, opacity, 0.22f, density)
  }

  private fun drawHold(
    canvas: Canvas,
    hold: MirrorTouchFeedback.Hold,
    now: Long,
    density: Float,
  ) {
    val animated = feedback.animationsEnabled
    val grow = if (animated) easeOut(((now - hold.start).toFloat() / GROW_MILLIS).coerceIn(0f, 1f)) else 1f
    val tighten = hold.dragAt?.let {
      if (animated) ((now - it).toFloat() / TIGHTEN_MILLIS).coerceIn(0f, 1f) else 1f
    } ?: 0f
    val fade = hold.endAt?.let {
      if (feedback.holdFade <= 0L) 0f
      else 1f - ((now - it).toFloat() / feedback.holdFade).coerceIn(0f, 1f)
    } ?: 1f
    if (fade <= 0f) return
    val scale = (0.4f + 0.6f * grow) * (1f - 0.45f * tighten)
    ring(
      canvas, hold.at, 30f * scale * density, blend(secondary, primary, tighten), fade,
      0.18f + 0.27f * tighten, density,
    )
  }

  private fun ring(
    canvas: Canvas,
    at: MirrorGeometry.Point,
    radius: Float,
    color: Int,
    opacity: Float,
    fillAlpha: Float,
    density: Float,
  ) {
    if (opacity <= 0f || radius <= 0f) return
    val x = (at.x * density).toFloat()
    val y = (at.y * density).toFloat()
    fill.color = color
    fill.alpha = (255f * fillAlpha * opacity).toInt().coerceIn(0, 255)
    canvas.drawCircle(x, y, radius, fill)
    edge.color = color
    edge.alpha = (255f * 0.95f * opacity).toInt().coerceIn(0, 255)
    edge.strokeWidth = 2f * density
    canvas.drawCircle(x, y, radius, edge)
  }

  private fun easeOut(t: Float): Float {
    val rest = 1f - t
    return 1f - rest * rest * rest
  }

  private fun blend(from: Int, to: Int, t: Float): Int {
    val f = t.coerceIn(0f, 1f)
    return Color.rgb(
      (Color.red(from) + (Color.red(to) - Color.red(from)) * f).toInt(),
      (Color.green(from) + (Color.green(to) - Color.green(from)) * f).toInt(),
      (Color.blue(from) + (Color.blue(to) - Color.blue(from)) * f).toInt(),
    )
  }

  private fun animationsEnabled(): Boolean = try {
    Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) != 0f
  } catch (_: Exception) {
    true
  }

  private companion object {
    const val GROW_MILLIS = 220L
    const val TIGHTEN_MILLIS = 180L

    val primary: Int = Color.WHITE

    // Porthole's one accent (#78A8FF), the reference for this feedback; the
    // app's theme accent lives in JS and never reaches this native overlay.
    val secondary: Int = 0xFF78A8FF.toInt()
  }
}
