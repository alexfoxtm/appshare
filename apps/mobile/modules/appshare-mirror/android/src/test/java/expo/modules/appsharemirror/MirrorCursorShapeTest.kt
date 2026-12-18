package expo.modules.appsharemirror

import java.nio.ByteBuffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

/** Kind 14's `CursorShapeBlob`: four Float32 header values, then the PNG. */
class MirrorCursorShapeTest {
  @Test
  fun aValidBlobKeepsTheExactHeaderAndPng() {
    val image = png(width = 48, height = 64)
    val shape = requireNotNull(MirrorCursorShape.parse(blob(3.5f, 4.25f, 24f, 32f, image)))
    assertEquals(3.5f, shape.hotspotX, 0f)
    assertEquals(4.25f, shape.hotspotY, 0f)
    assertEquals(24f, shape.width, 0f)
    assertEquals(32f, shape.height, 0f)
    assertEquals(image.toList(), shape.png.toList())
  }

  @Test
  fun aBlobWithoutAWholePngIsRejected() {
    assertNull("no payload at all", MirrorCursorShape.parse(ByteArray(0)))
    assertNull("a header alone has no PNG", MirrorCursorShape.parse(blob(0f, 0f, 1f, 1f, ByteArray(0))))
    assertNull("a truncated IHDR is not a PNG", MirrorCursorShape.parse(blob(0f, 0f, 1f, 1f, png().copyOf(20))))
    assertNull("not the PNG signature", MirrorCursorShape.parse(blob(0f, 0f, 1f, 1f, ByteArray(24))))
    assertNull(
      "the first chunk must be IHDR",
      MirrorCursorShape.parse(blob(0f, 0f, 1f, 1f, png().also { it[12] = 'X'.code.toByte() })),
    )
  }

  @Test
  fun aNonFiniteOrOutOfRangeHeaderIsRejected() {
    assertNull("NaN hotspot", MirrorCursorShape.parse(blob(Float.NaN, 0f, 16f, 16f)))
    assertNull("infinite width", MirrorCursorShape.parse(blob(0f, 0f, Float.POSITIVE_INFINITY, 16f)))
    assertNull("zero width", MirrorCursorShape.parse(blob(0f, 0f, 0f, 16f)))
    assertNull("negative height", MirrorCursorShape.parse(blob(0f, 0f, 16f, -1f)))
    assertNull("a size past the bound", MirrorCursorShape.parse(blob(0f, 0f, MirrorCursorShape.MAX_POINTS + 1f, 16f)))
    assertNull("hotspot left of the image", MirrorCursorShape.parse(blob(-1f, 0f, 16f, 16f)))
    assertNull("hotspot below the image", MirrorCursorShape.parse(blob(0f, 17f, 16f, 16f)))
  }

  @Test
  fun aPngHeaderThatAsksForAHugeBitmapIsRejected() {
    assertNull("zero pixels", MirrorCursorShape.parse(blob(0f, 0f, 16f, 16f, png(width = 0, height = 16))))
    assertNull(
      "wider than any cursor",
      MirrorCursorShape.parse(blob(0f, 0f, 16f, 16f, png(width = MirrorCursorShape.MAX_BITMAP_PX + 1))),
    )
    assertNull(
      "taller than any cursor",
      MirrorCursorShape.parse(blob(0f, 0f, 16f, 16f, png(height = MirrorCursorShape.MAX_BITMAP_PX + 1))),
    )
  }

  @Test
  fun anOversizedBlobIsRejectedAtItsBound() {
    val atBound = blob(0f, 0f, 16f, 16f, png()).copyOf(MirrorCursorShape.MAX_BYTES)
    assertNotNull("the bound itself is admitted", MirrorCursorShape.parse(atBound))
    assertNull(
      "one byte past the bound is not",
      MirrorCursorShape.parse(atBound.copyOf(MirrorCursorShape.MAX_BYTES + 1)),
    )
  }

  @Test
  fun theHotspotScalesFromMacPointsToBitmapPixels() {
    val shape = requireNotNull(MirrorCursorShape.parse(blob(5f, 4f, 20f, 10f)))
    assertEquals(5f to 4f, shape.hotspotInPixels(bitmapWidth = 20, bitmapHeight = 10))
    assertEquals("a 2x PNG doubles the hotspot", 10f to 8f, shape.hotspotInPixels(40, 20))
    assertEquals("a degenerate bitmap has no hotspot", 0f to 0f, shape.hotspotInPixels(0, 20))
  }

  private fun blob(
    hotX: Float,
    hotY: Float,
    width: Float,
    height: Float,
    image: ByteArray = png(),
  ): ByteArray = ByteBuffer.allocate(16 + image.size).apply {
    putFloat(hotX)
    putFloat(hotY)
    putFloat(width)
    putFloat(height)
    put(image)
  }.array()

  /** A PNG's signature and IHDR, all the decoder reads before the bitmap. */
  private fun png(width: Int = 32, height: Int = 32): ByteArray = ByteBuffer.allocate(24).apply {
    put(byteArrayOf(0x89.toByte(), 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a))
    putInt(13)
    put("IHDR".toByteArray(Charsets.US_ASCII))
    putInt(width)
    putInt(height)
  }.array()
}
