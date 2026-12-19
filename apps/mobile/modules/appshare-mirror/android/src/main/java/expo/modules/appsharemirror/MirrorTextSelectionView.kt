package expo.modules.appsharemirror

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.drawable.GradientDrawable
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import kotlin.math.roundToInt

/**
 * The Select text still over the Mirror picture: the frame that was on
 * screen, kept in memory only, with its recognized text selectable and one
 * Done way out.
 *
 * Android has no VisionKit still, so the recognized text sits in a platform
 * selectable panel over the frozen frame instead of directly on it; the flow
 * (freeze, select and copy, Done returns live) is the iOS one. Nothing here
 * writes, logs or sends the frame.
 */
internal class MirrorTextSelectionView(context: Context) : FrameLayout(context) {
  /** The person ended the still: the host restores its own state here. */
  var onEnd: (() -> Unit)? = null

  private val still = StillView(context)
  private val panel = LinearLayout(context)
  private val textScroll = CappedScrollView(context)
  private val text = TextView(context)
  private val notice = TextView(context)
  private val done = Button(context)

  /** Whether any part of the still's frame is still held. */
  val holdsFrame: Boolean get() = still.frame != null

  init {
    visibility = GONE
    // The still owns the picture area: nothing under it takes a touch.
    isClickable = true
    addView(still, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))

    text.setTextIsSelectable(true)
    text.setTextColor(Color.WHITE)
    text.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
    text.setLineSpacing(dp(4).toFloat(), 1f)
    text.setPadding(dp(4), dp(4), dp(4), dp(4))
    textScroll.addView(
      text,
      FrameLayout.LayoutParams(
        ViewGroup.LayoutParams.MATCH_PARENT,
        ViewGroup.LayoutParams.WRAP_CONTENT,
      ),
    )
    textScroll.isFillViewport = true

    notice.setTextColor(Color.WHITE)
    notice.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
    notice.gravity = Gravity.CENTER
    notice.visibility = GONE

    panel.orientation = LinearLayout.VERTICAL
    panel.setPadding(dp(12), dp(12), dp(12), dp(12))
    panel.background = rounded(0xE6181818.toInt(), dp(16).toFloat())
    panel.addView(
      textScroll,
      LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT),
    )
    panel.addView(
      notice,
      LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT),
    )
    val panelParams =
      LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT, Gravity.BOTTOM)
    panelParams.setMargins(dp(12), 0, dp(12), dp(12))
    addView(panel, panelParams)

    done.setText("Done")
    done.isAllCaps = false
    done.setTextColor(Color.WHITE)
    done.background = rounded(0xB3000000.toInt(), dp(20).toFloat())
    done.stateListAnimator = null
    done.minWidth = 0
    done.minHeight = 0
    done.setPadding(dp(16), dp(8), dp(16), dp(8))
    done.setOnClickListener { onEnd?.invoke() }
    val doneParams = LayoutParams(
      LayoutParams.WRAP_CONTENT,
      LayoutParams.WRAP_CONTENT,
      Gravity.TOP or Gravity.END,
    )
    doneParams.setMargins(0, dp(12), dp(12), 0)
    addView(done, doneParams)
  }

  override fun onSizeChanged(width: Int, height: Int, oldWidth: Int, oldHeight: Int) {
    super.onSizeChanged(width, height, oldWidth, oldHeight)
    textScroll.maxHeight = (height * 0.45f).toInt().coerceAtLeast(dp(96))
  }

  /**
   * Freezes [frame] under [transform] and starts the read. False when a still
   * already holds a frame.
   */
  fun show(frame: Bitmap, transform: Matrix): Boolean {
    if (holdsFrame) return false
    still.setFrame(frame, transform)
    text.text = ""
    textScroll.visibility = GONE
    notice.text = "Reading text…"
    notice.visibility = VISIBLE
    visibility = VISIBLE
    announceForAccessibility(
      "Text from the Mac's picture. The Mac receives nothing until you tap Done.",
    )
    return true
  }

  /** Installs one read's text; a later read of an older still never reaches this. */
  fun install(result: MirrorTextRecognition) {
    if (!holdsFrame) return
    if (result.isEmpty) {
      text.text = ""
      textScroll.visibility = GONE
      notice.text = "No text found."
      notice.visibility = VISIBLE
      return
    }
    notice.visibility = GONE
    text.text = result.text
    textScroll.visibility = VISIBLE
    text.requestFocus()
  }

  /** Clears the frame and its text in one turn; safe to call twice. */
  fun end() {
    text.text = ""
    notice.text = ""
    notice.visibility = GONE
    textScroll.visibility = GONE
    still.clear()
    visibility = GONE
  }

  private fun dp(value: Int): Int = (value * resources.displayMetrics.density).roundToInt()

  private fun rounded(color: Int, radius: Float): GradientDrawable =
    GradientDrawable().apply {
      setColor(color)
      cornerRadius = radius
    }

  /** The frozen frame, drawn stretched to this view and then transformed like the TextureView. */
  private class StillView(context: Context) : View(context) {
    var frame: Bitmap? = null
      private set
    private val transform = Matrix()
    private val paint = Paint(Paint.FILTER_BITMAP_FLAG)
    private val target = RectF()

    fun setFrame(bitmap: Bitmap, matrix: Matrix) {
      frame = bitmap
      transform.set(matrix)
      invalidate()
    }

    fun clear() {
      if (frame == null) return
      frame = null
      invalidate()
    }

    override fun onDraw(canvas: Canvas) {
      val bitmap = frame ?: return
      canvas.save()
      canvas.concat(transform)
      target.set(0f, 0f, width.toFloat(), height.toFloat())
      canvas.drawBitmap(bitmap, null, target, paint)
      canvas.restore()
    }
  }

  /** A scroll view no taller than the share of the picture its text may cover. */
  private class CappedScrollView(context: Context) : ScrollView(context) {
    var maxHeight: Int = Int.MAX_VALUE

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
      super.onMeasure(
        widthMeasureSpec,
        MeasureSpec.makeMeasureSpec(maxHeight, MeasureSpec.AT_MOST),
      )
    }
  }
}
