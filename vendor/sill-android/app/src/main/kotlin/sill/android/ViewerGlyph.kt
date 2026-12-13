package sill.android

import android.graphics.Canvas
import android.graphics.ColorFilter
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.drawable.Drawable
import sill.protocol.DesignTokens
import kotlin.math.min

/** Glyphs for the shared session actions. Their buttons supply the accessible names and hit bounds. */
internal enum class ViewerGlyph { WINDOW, MIRROR, VIEWS, APP_MENU, TERMINAL, KEYBOARD, POINTER, MORE, FIT, FILL, ZOOM_IN, ZOOM_OUT, TRACKPAD, SPEAKER, SETTINGS, DOWNLOAD, CLOSE, POWER, DISCONNECT, FRAME_RATE, NEXT, EYE, LOCK, MARK, FILE, CLIPBOARD }

/** The two-window mark's 40-unit drawing fitted to the 24-unit glyph box. */
private const val MARK_SCALE = 0.6f

internal class ViewerIcon(private val glyph: ViewerGlyph, private val pixels: Int, private val ink: Int = DesignTokens.Neutral.TEXT) : Drawable() {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = ink
        strokeWidth = 1.55f
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }

    override fun draw(canvas: Canvas) {
        val size = min(bounds.width(), bounds.height()).toFloat()
        if (size <= 0f) return
        canvas.save()
        canvas.translate(bounds.exactCenterX() - size / 2, bounds.exactCenterY() - size / 2)
        canvas.scale(size / 24f, size / 24f)
        paint.style = Paint.Style.STROKE
        fun line(x1: Float, y1: Float, x2: Float, y2: Float) = canvas.drawLine(x1, y1, x2, y2, paint)
        fun box(l: Float, t: Float, r: Float, b: Float) = canvas.drawRoundRect(l, t, r, b, 2f, 2f, paint)
        fun ring(x: Float, y: Float, radius: Float) = canvas.drawCircle(x, y, radius, paint)
        fun dot(x: Float, y: Float, radius: Float = 1f) {
            paint.style = Paint.Style.FILL
            canvas.drawCircle(x, y, radius, paint)
            paint.style = Paint.Style.STROKE
        }
        fun cross() { line(8f, 8f, 16f, 16f); line(16f, 8f, 8f, 16f) }
        when (glyph) {
            ViewerGlyph.WINDOW -> {
                box(3f, 4.5f, 21f, 19.5f)
                line(3f, 8.5f, 21f, 8.5f)
            }
            ViewerGlyph.MIRROR -> {
                box(3f, 4f, 21f, 16.5f)
                line(12f, 16.5f, 12f, 20f)
                line(8f, 20f, 16f, 20f)
            }
            ViewerGlyph.VIEWS -> {
                box(3.5f, 6.5f, 16.5f, 19f)
                canvas.drawArc(16.5f, 3f, 21f, 7.5f, -90f, 90f, false, paint)
                line(8f, 3f, 18.5f, 3f)
                line(21f, 5.5f, 21f, 15.5f)
            }
            ViewerGlyph.APP_MENU -> {
                box(3f, 4.5f, 21f, 18f)
                line(3f, 9f, 21f, 9f)
                line(6f, 6.75f, 8f, 6.75f)
                line(10.5f, 6.75f, 12.5f, 6.75f)
                line(6.5f, 12f, 15f, 12f)
                line(6.5f, 15f, 12f, 15f)
                val arrow = Path().apply { moveTo(16f, 13f); lineTo(17.4f, 20f); lineTo(19f, 17f); lineTo(22f, 16f); close() }
                paint.style = Paint.Style.FILL
                canvas.drawPath(arrow, paint)
            }
            ViewerGlyph.TERMINAL -> {
                box(2.5f, 4.5f, 21.5f, 19.5f)
                line(6.5f, 9f, 9.5f, 12f)
                line(9.5f, 12f, 6.5f, 15f)
                line(12.5f, 15f, 17.5f, 15f)
            }
            ViewerGlyph.KEYBOARD -> {
                box(2.5f, 6f, 21.5f, 18f)
                for (x in listOf(6f, 9f, 12f, 15f, 18f)) { dot(x, 10f, .8f); dot(x, 12.8f, .8f) }
                line(8f, 15.5f, 16f, 15.5f)
            }
            ViewerGlyph.POINTER -> {
                val arrow = Path().apply {
                    moveTo(6.5f, 3.5f)
                    lineTo(6.5f, 19.5f)
                    lineTo(10.8f, 15.6f)
                    lineTo(14.2f, 21f)
                    lineTo(16.6f, 19.6f)
                    lineTo(13.2f, 14.3f)
                    lineTo(18.5f, 14.3f)
                    close()
                }
                canvas.drawPath(arrow, paint)
            }
            ViewerGlyph.MORE -> {
                ring(12f, 12f, 8.6f)
                for (x in listOf(8f, 12f, 16f)) dot(x, 12f)
            }
            ViewerGlyph.FIT -> {
                line(5f, 5f, 12f, 12f); line(5f, 5f, 10f, 5f); line(5f, 5f, 5f, 10f)
                line(12f, 12f, 19f, 19f); line(19f, 19f, 14f, 19f); line(19f, 19f, 19f, 14f)
            }
            ViewerGlyph.FILL -> {
                box(3f, 5f, 21f, 19f)
                line(6.5f, 8.5f, 10f, 8.5f); line(6.5f, 8.5f, 6.5f, 11f)
                line(17.5f, 15.5f, 14f, 15.5f); line(17.5f, 15.5f, 17.5f, 13f)
            }
            ViewerGlyph.ZOOM_IN, ViewerGlyph.ZOOM_OUT -> {
                ring(10f, 10f, 6f)
                line(14.5f, 14.5f, 20f, 20f)
                line(7f, 10f, 13f, 10f)
                if (glyph == ViewerGlyph.ZOOM_IN) line(10f, 7f, 10f, 13f)
            }
            ViewerGlyph.TRACKPAD -> {
                for (x in listOf(4f, 9f, 14f, 19f)) { line(x, 6f, x + 1.5f, 6f); line(x, 18f, x + 1.5f, 18f) }
                for (y in listOf(9f, 13f)) { line(3.5f, y, 3.5f, y + 2f); line(20.5f, y, 20.5f, y + 2f) }
            }
            ViewerGlyph.SPEAKER -> {
                val speaker = Path().apply {
                    moveTo(3.5f, 9f)
                    lineTo(7f, 9f)
                    lineTo(12f, 5f)
                    lineTo(12f, 19f)
                    lineTo(7f, 15f)
                    lineTo(3.5f, 15f)
                    close()
                }
                canvas.drawPath(speaker, paint)
                canvas.drawArc(9f, 8f, 17f, 16f, -45f, 90f, false, paint)
                canvas.drawArc(5f, 4f, 21f, 20f, -42f, 84f, false, paint)
            }
            ViewerGlyph.SETTINGS -> {
                ring(12f, 12f, 6.5f)
                ring(12f, 12f, 2.5f)
                for (step in 0..7) {
                    canvas.save()
                    canvas.rotate(step * 45f, 12f, 12f)
                    line(12f, 3f, 12f, 5.5f)
                    canvas.restore()
                }
            }
            ViewerGlyph.DOWNLOAD -> {
                line(12f, 4f, 12f, 15f)
                line(8f, 11f, 12f, 15f); line(12f, 15f, 16f, 11f)
                line(5f, 19f, 19f, 19f)
            }
            ViewerGlyph.CLOSE -> cross()
            ViewerGlyph.POWER -> {
                canvas.drawArc(4.5f, 5f, 19.5f, 20f, -57f, 294f, false, paint)
                line(12f, 3.5f, 12f, 11f)
            }
            ViewerGlyph.FRAME_RATE -> {
                canvas.drawArc(3.5f, 5f, 20.5f, 22f, 150f, 240f, false, paint)
                line(12f, 14f, 16f, 9f)
                dot(12f, 14f)
            }
            ViewerGlyph.NEXT -> { line(9f, 5f, 16f, 12f); line(16f, 12f, 9f, 19f) }
            ViewerGlyph.DISCONNECT -> { ring(12f, 12f, 8.6f); cross() }
            ViewerGlyph.EYE -> {
                canvas.drawOval(2.5f, 6.5f, 21.5f, 17.5f, paint)
                ring(12f, 12f, 3f)
            }
            ViewerGlyph.MARK -> {
                // AppShare's two-window mark (ic_launcher_foreground's paths), drawn here so it needs no resource.
                canvas.save()
                canvas.translate(12f - 31.5f * MARK_SCALE, 12f - 32f * MARK_SCALE)
                canvas.scale(MARK_SCALE, MARK_SCALE)
                val stroke = paint.strokeWidth
                paint.strokeWidth = 3.5f
                canvas.drawPath(Path().apply {
                    moveTo(18f, 37f); lineTo(17f, 37f); quadTo(13f, 37f, 13f, 33f); lineTo(13f, 19f)
                    quadTo(13f, 15f, 17f, 15f); lineTo(36f, 15f); quadTo(40f, 15f, 40f, 19f)
                }, paint)
                canvas.drawRoundRect(24f, 25f, 50f, 49f, 4f, 4f, paint)
                line(30.5f, 37f, 43.5f, 37f)
                line(38.5f, 32f, 43.5f, 37f)
                line(43.5f, 37f, 38.5f, 42f)
                paint.strokeWidth = stroke
                canvas.restore()
            }
            ViewerGlyph.LOCK -> {
                canvas.drawRoundRect(5f, 10f, 19f, 21f, 2f, 2f, paint)
                canvas.drawArc(8f, 3f, 16f, 17f, 180f, 180f, false, paint)
                line(12f, 14f, 12f, 17f)
            }
            ViewerGlyph.FILE -> {
                canvas.drawPath(Path().apply {
                    moveTo(14f, 3f); lineTo(7f, 3f); quadTo(5f, 3f, 5f, 5f); lineTo(5f, 19f); quadTo(5f, 21f, 7f, 21f)
                    lineTo(17f, 21f); quadTo(19f, 21f, 19f, 19f); lineTo(19f, 8f); close()
                }, paint)
                canvas.drawPath(Path().apply { moveTo(14f, 3f); lineTo(14f, 8f); lineTo(19f, 8f) }, paint)
            }
            ViewerGlyph.CLIPBOARD -> {
                canvas.drawPath(Path().apply {
                    moveTo(9f, 5f); lineTo(7f, 5f); quadTo(5f, 5f, 5f, 7f); lineTo(5f, 19f); quadTo(5f, 21f, 7f, 21f)
                    lineTo(17f, 21f); quadTo(19f, 21f, 19f, 19f); lineTo(19f, 7f); quadTo(19f, 5f, 17f, 5f); lineTo(15f, 5f)
                }, paint)
                canvas.drawRoundRect(9f, 3f, 15f, 7f, 1.5f, 1.5f, paint)
            }
        }
        canvas.restore()
    }

    /** Same glyph and ink at another pixel size. The Mirror strip uses 22; the session pill does not. */
    internal fun sized(pixels: Int): ViewerIcon = if (pixels == this.pixels) this else ViewerIcon(glyph, pixels, ink)

    override fun getIntrinsicWidth() = pixels
    override fun getIntrinsicHeight() = pixels
    override fun setAlpha(alpha: Int) { paint.alpha = alpha }
    override fun setColorFilter(colorFilter: ColorFilter?) { paint.colorFilter = colorFilter }
    @Deprecated("Deprecated in Android")
    override fun getOpacity() = PixelFormat.TRANSLUCENT
}
