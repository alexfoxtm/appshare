package expo.modules.appsharenetwork

import android.content.Context
import android.view.ViewGroup
import androidx.window.layout.FoldingFeature

/**
 * Lays the camera preview, the instructions and Cancel out of the window's
 * hinge. The geometry lives in [pairingLayout]; this view only maps it to the
 * three children, so a bend resizes the same preview surface and the same
 * scroll view in place instead of recreating them.
 *
 * Shared by both Android pairing screens. Children are added in order:
 * preview, instructions, Cancel.
 */
class PairingPaneLayout(context: Context) : ViewGroup(context) {
  var fold: FoldingFeature? = null
    set(value) {
      if (field == value) return
      field = value
      requestLayout()
    }

  private val density get() = resources.displayMetrics.density
  private val clearance get() = (density * 8).toInt()
  private val minPane get() = (density * 48).toInt()
  private var plan = PairingLayout(PairingRect(0, 0, 0, 0), PairingRect(0, 0, 0, 0), PairingRect(0, 0, 0, 0))

  override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
    val width = MeasureSpec.getSize(widthMeasureSpec)
    val height = MeasureSpec.getSize(heightMeasureSpec)
    setMeasuredDimension(width, height)
    val preview = getChildAt(0) ?: return
    val scroll = getChildAt(1) ?: return
    val cancel = getChildAt(2) ?: return
    val contentWidth = (width - paddingLeft - paddingRight).coerceAtLeast(0)
    val contentHeight = (height - paddingTop - paddingBottom).coerceAtLeast(0)
    cancel.measure(exactly(contentWidth), atMost(contentHeight))
    plan = pairingLayout(
      width = contentWidth,
      height = contentHeight,
      hinge = hinge(),
      cancelHeight = cancel.measuredHeight,
      showPreview = preview.visibility != GONE,
      clearance = clearance,
      minPane = minPane,
      rtl = layoutDirection == LAYOUT_DIRECTION_RTL,
    )
    if (preview.visibility != GONE) preview.measure(exactly(plan.preview.width), exactly(plan.preview.height))
    scroll.measure(exactly(plan.sheet.width), exactly(plan.sheet.height))
    cancel.measure(exactly(plan.cancel.width), exactly(plan.cancel.height))
  }

  override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
    place(0, plan.preview)
    place(1, plan.sheet)
    place(2, plan.cancel)
  }

  private fun place(index: Int, rect: PairingRect) {
    val view = getChildAt(index) ?: return
    if (view.visibility == GONE) return
    view.layout(paddingLeft + rect.left, paddingTop + rect.top, paddingLeft + rect.right, paddingTop + rect.bottom)
  }

  /** The window's hinge in content coordinates, from the same bounds snapshot. */
  private fun hinge(): PairingHinge? {
    val feature = fold ?: return null
    val origin = IntArray(2).also { getLocationInWindow(it) }
    val bounds = feature.bounds
    return PairingHinge(
      left = bounds.left - origin[0] - paddingLeft,
      top = bounds.top - origin[1] - paddingTop,
      right = bounds.right - origin[0] - paddingLeft,
      bottom = bounds.bottom - origin[1] - paddingTop,
      vertical = feature.orientation == FoldingFeature.Orientation.VERTICAL,
      separating = feature.isSeparating,
      occluding = feature.occlusionType == FoldingFeature.OcclusionType.FULL,
    )
  }

  private fun exactly(size: Int) = MeasureSpec.makeMeasureSpec(size.coerceAtLeast(0), MeasureSpec.EXACTLY)
  private fun atMost(size: Int) = MeasureSpec.makeMeasureSpec(size.coerceAtLeast(0), MeasureSpec.AT_MOST)
}
