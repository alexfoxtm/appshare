package expo.modules.t3terminal

internal object GhosttyBridge {
  init {
    System.loadLibrary("ghostty-vt")
    System.loadLibrary("t3terminal")
  }

  @JvmStatic
  @Suppress("LongParameterList")
  external fun nativeCreate(
    cols: Int,
    rows: Int,
    cellWidth: Int,
    cellHeight: Int,
    foreground: Int,
    background: Int,
    cursor: Int,
    palette: IntArray
  ): Long

  @JvmStatic external fun nativeDestroy(handle: Long)

  @JvmStatic external fun nativeFeed(handle: Long, data: ByteArray): ByteArray

  /**
   * Encodes UTF-8 paste text with the renderer's own paste rules for the
   * modes the remote program set (bracketed paste included). Empty when the
   * handle is gone.
   */
  @JvmStatic external fun nativeEncodePaste(handle: Long, data: ByteArray): ByteArray

  @JvmStatic
  external fun nativeResize(
    handle: Long,
    cols: Int,
    rows: Int,
    cellWidth: Int,
    cellHeight: Int
  ): ByteArray

  @JvmStatic external fun nativeScroll(handle: Long, rows: Int)

  @JvmStatic external fun nativeScrollToBottom(handle: Long)

  /** Terminal modes one scroll step reads, packed as TerminalScrollModes bits. */
  @JvmStatic external fun nativeScrollModes(handle: Long): Int

  /** One wheel report at a grid position in px; empty when none is due. */
  @JvmStatic external fun nativeWheelReport(handle: Long, up: Boolean, x: Float, y: Float): ByteArray

  @JvmStatic external fun nativeModeEnabled(handle: Long, mode: Int): Boolean

  @JvmStatic
  external fun nativeSetTheme(
    handle: Long,
    foreground: Int,
    background: Int,
    cursor: Int,
    palette: IntArray
  )

  @JvmStatic external fun nativeSnapshot(handle: Long): ByteArray

  @JvmStatic external fun nativeSelectWordAt(handle: Long, col: Int, row: Int): Boolean

  @JvmStatic
  external fun nativeExtendSelection(
    handle: Long,
    anchorCol: Int,
    anchorRow: Int,
    col: Int,
    row: Int
  )

  @JvmStatic external fun nativeSelectAll(handle: Long): Boolean

  @JvmStatic external fun nativeClearSelection(handle: Long)

  @JvmStatic external fun nativeGetSelectionText(handle: Long): ByteArray?
}
