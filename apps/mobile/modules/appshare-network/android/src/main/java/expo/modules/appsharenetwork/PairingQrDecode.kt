package expo.modules.appsharenetwork

import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.ReaderException
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import java.nio.ByteBuffer

// Y-plane decoding follows Sill NetworkPairImage.kt at 612a9efd5acb.
internal object PairingQrDecode {
  private val hints = mapOf(DecodeHintType.TRY_HARDER to true)

  fun read(y: ByteBuffer, width: Int, height: Int, rowStride: Int, pixelStride: Int): PairingScanFrame? {
    if (width <= 0 || height <= 0 || rowStride < width || pixelStride != 1 ||
      (height - 1L) * rowStride + width > y.remaining() || width.toLong() * height > Int.MAX_VALUE
    ) return null
    val pixels = ByteArray(width * height)
    return try {
      val rows = y.duplicate()
      val offset = rows.position()
      for (row in 0 until height) {
        rows.position(offset + row * rowStride)
        rows.get(pixels, row * width, width)
      }
      val luminance = PlanarYUVLuminanceSource(pixels, width, height, 0, 0, width, height, false)
      val raw = QRCodeReader().decode(BinaryBitmap(HybridBinarizer(luminance)), hints).text
      NetworkPairInvite.parse(raw)?.let(PairingScanFrame::Invite) ?: PairingScanFrame.Invalid
    } catch (_: ReaderException) {
      null
    } finally {
      pixels.fill(0)
    }
  }
}
