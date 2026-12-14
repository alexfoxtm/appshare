import UIKit

/// The scroll view that owns the two-finger pinch over the mirror picture.
///
/// It is the state carrier for the drawing: the base scale (Fit/Fill) is the
/// zooming view's size, the gesture factor is `zoomScale`, and the pan is the
/// content offset. See `MirrorZoomMapping` for the exact correspondence.
///
/// Every other stroke (one-finger pointer, two-finger Mac scroll, trackpad)
/// stays with `AppShareMirrorView`'s raw touches, so the pan recognizer is
/// off: it would compete with the Mac scroll and cancel the stroke's
/// bookkeeping. The pinch recognizer stays on unless the input mode or the
/// current stroke says otherwise; the owning mirror view decides that.
final class MirrorZoomScrollView: UIScrollView {
  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isMultipleTouchEnabled = true
    contentInsetAdjustmentBehavior = .never
    bounces = false
    bouncesZoom = false
    showsHorizontalScrollIndicator = false
    showsVerticalScrollIndicator = false
    scrollsToTop = false
    delaysContentTouches = false
    canCancelContentTouches = false
    isDirectionalLockEnabled = false
    panGestureRecognizer.isEnabled = false
    // Indirect scroll (a trackpad's two fingers) rides the pan recognizer on
    // iPad; with no pan there is nothing for it to move.
    panGestureRecognizer.allowedScrollTypesMask = []
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    // The pinch must not cancel the mirror's raw touch stream: the mirror
    // balances its own press and lease on the second finger. The property can
    // be reset by UIScrollView's internals, so it is re-asserted on layout.
    pinchGestureRecognizer?.cancelsTouchesInView = false
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    pinchGestureRecognizer?.cancelsTouchesInView = false
  }
}
