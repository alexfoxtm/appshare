package expo.modules.appsharemirror

import java.nio.ByteBuffer

/**
 * The Mac's current cursor, as kind 14 carries it (`CursorShapeBlob` on the
 * host): four Float32 big-endian values - hotspot x and y, then width and
 * height, all in Mac points - followed by the cursor's PNG.
 *
 * The PNG is usually 2x the point size, so the hotspot is kept in points:
 * [hotspotInPixels] scales it onto whatever bitmap the PNG decodes to.
 */
class MirrorCursorShape(
  val hotspotX: Float,
  val hotspotY: Float,
  val width: Float,
  val height: Float,
  val png: ByteArray,
) {
  /** The hotspot in the decoded bitmap's pixels, for a platform pointer icon. */
  fun hotspotInPixels(bitmapWidth: Int, bitmapHeight: Int): Pair<Float, Float> {
    if (width <= 0f || height <= 0f || bitmapWidth <= 0 || bitmapHeight <= 0) return 0f to 0f
    return (hotspotX * bitmapWidth / width) to (hotspotY * bitmapHeight / height)
  }

  companion object {
    /** Four Float32: hotspot x, hotspot y, width, height. */
    const val HEADER_BYTES = 16

    /**
     * The whole blob's bound. The host sends the 2x PNG of one cursor, a few
     * KB; this is far above any real one and far below the link's 4 MiB cap.
     */
    const val MAX_BYTES = 1 shl 20

    /** A cursor's point size is tens of points; this rejects a hostile header. */
    const val MAX_POINTS = 512f

    /** A PNG side bound, read from IHDR, so one small PNG cannot ask for a huge bitmap. */
    const val MAX_BITMAP_PX = 2048

    private val PNG_SIGNATURE =
      byteArrayOf(0x89.toByte(), 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a)

    /** IHDR's width and height follow the signature, the chunk length and "IHDR". */
    private const val IHDR_TYPE_OFFSET = 12
    private const val IHDR_WIDTH_OFFSET = 16
    private const val PNG_HEADER_BYTES = IHDR_WIDTH_OFFSET + 8
    private val IHDR_TYPE = byteArrayOf(0x49, 0x48, 0x44, 0x52)

    /**
     * One kind 14 payload, or null when it is malformed or oversized: the
     * caller keeps the last good shape. Bounded before any bitmap is made;
     * the PNG's own header is checked too, so a tiny blob cannot announce an
     * enormous picture.
     */
    fun parse(payload: ByteArray): MirrorCursorShape? {
      if (payload.size <= HEADER_BYTES || payload.size > MAX_BYTES) return null
      val header = ByteBuffer.wrap(payload, 0, HEADER_BYTES)
      val hotspotX = header.getFloat()
      val hotspotY = header.getFloat()
      val width = header.getFloat()
      val height = header.getFloat()
      if (!hotspotX.isFinite() || !hotspotY.isFinite() || !width.isFinite() || !height.isFinite()) {
        return null
      }
      if (width <= 0f || height <= 0f || width > MAX_POINTS || height > MAX_POINTS) return null
      if (hotspotX < 0f || hotspotY < 0f || hotspotX > width || hotspotY > height) return null
      val png = payload.copyOfRange(HEADER_BYTES, payload.size)
      if (png.size < PNG_HEADER_BYTES) return null
      for (index in PNG_SIGNATURE.indices) if (png[index] != PNG_SIGNATURE[index]) return null
      for (index in IHDR_TYPE.indices) if (png[IHDR_TYPE_OFFSET + index] != IHDR_TYPE[index]) return null
      val pngHeader = ByteBuffer.wrap(png, IHDR_WIDTH_OFFSET, 8)
      val pixelsWide = pngHeader.getInt()
      val pixelsHigh = pngHeader.getInt()
      if (pixelsWide !in 1..MAX_BITMAP_PX || pixelsHigh !in 1..MAX_BITMAP_PX) return null
      return MirrorCursorShape(hotspotX, hotspotY, width, height, png)
    }
  }
}
