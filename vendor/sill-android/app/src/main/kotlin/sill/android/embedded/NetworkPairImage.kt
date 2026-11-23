package sill.android.embedded

import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.ReaderException
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader

private val scanHints = mapOf(DecodeHintType.TRY_HARDER to true)

/** The tightly packed Y plane from the scanner, decoded locally. */
internal fun decodeNetworkPairImage(pixels: ByteArray, width: Int, height: Int): String? {
    val luminance = PlanarYUVLuminanceSource(pixels, width, height, 0, 0, width, height, false)
    return try {
        QRCodeReader().decode(BinaryBitmap(HybridBinarizer(luminance)), scanHints).text
    } catch (_: ReaderException) {
        null
    }
}
