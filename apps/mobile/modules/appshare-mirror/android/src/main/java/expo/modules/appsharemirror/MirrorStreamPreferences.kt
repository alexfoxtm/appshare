package expo.modules.appsharemirror

/**
 * The Mirror view's stream props, kept apart from the View so their recycling
 * rules run on a plain JVM.
 *
 * [maxFrameRate] is nullable on purpose: null is "the preference is not known"
 * (the prop was omitted), 0 is Auto, and a positive number is a manual cap.
 * Only Auto claims the host should follow the display, so an unread
 * preference never sends the Auto flag.
 */
internal class MirrorStreamPreferences {
  var maxFrameRate: Int? = null
    private set
  var maxStreamLongEdge: Int = 0
    private set

  /** True only for an explicit Auto; unknown and a manual cap send no flag. */
  val autoFPS: Boolean get() = maxFrameRate?.let { it <= 0 } == true

  /** No cap was chosen (unknown or Auto): the rate is the display's. */
  val followsDisplay: Boolean get() = maxFrameRate?.let { it <= 0 } ?: true

  fun frameRate(value: Int?) {
    maxFrameRate = value
  }

  fun longEdge(value: Int?) {
    maxStreamLongEdge = value ?: 0
  }

  /** The fps to put on the wire: a manual cap, else the display's (60 in power save). */
  fun rate(displayRefresh: Int, powerSave: Boolean): Int {
    maxFrameRate?.takeIf { it > 0 }?.let { return it }
    return if (powerSave) minOf(displayRefresh, 60) else displayRefresh
  }

  /**
   * `onDropViewInstance`: React Native may reuse this exact view for another
   * component and applies only the props that component has. Nothing from the
   * previous component may survive, or an omitted prop would replay the old
   * Auto claim or the old cap.
   */
  fun reset() {
    maxFrameRate = null
    maxStreamLongEdge = 0
  }
}
