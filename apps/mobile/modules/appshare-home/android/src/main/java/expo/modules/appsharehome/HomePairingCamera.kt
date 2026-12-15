package expo.modules.appsharehome

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.lifecycle.LifecycleOwner
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.ReaderException
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import java.nio.ByteBuffer
import java.util.concurrent.Executors

internal class HomePairingCamera(
  private val preview: PreviewView,
  private val owner: LifecycleOwner,
) : AutoCloseable {
  private val main = Handler(Looper.getMainLooper())
  private val worker = Executors.newSingleThreadExecutor()
  private var closed = false
  private var unbind: (() -> Unit)? = null

  fun start(owns: () -> Boolean, scanned: (String) -> Unit, failure: () -> Unit) {
    try {
      val future = ProcessCameraProvider.getInstance(preview.context)
      future.addListener({
        if (closed || !owns()) return@addListener
        try {
          val provider = future.get()
          val live = Preview.Builder().build().apply { surfaceProvider = preview.surfaceProvider }
          val analysis = ImageAnalysis.Builder()
            .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST).build()
          var last = -125L
          analysis.setAnalyzer(worker) { frame ->
            try {
              val text = frame.use {
                val now = SystemClock.elapsedRealtime()
                if (now - last < 125) return@setAnalyzer
                last = now
                val y = frame.planes.firstOrNull() ?: return@setAnalyzer
                decode(y.buffer, frame.width, frame.height, y.rowStride, y.pixelStride)
              } ?: return@setAnalyzer
              main.post { if (!closed && owns()) scanned(text) }
            } catch (_: Exception) {
              main.post { if (!closed && owns()) failure() }
            }
          }
          unbind = { analysis.clearAnalyzer(); provider.unbind(live, analysis) }
          provider.bindToLifecycle(owner, CameraSelector.DEFAULT_BACK_CAMERA, live, analysis)
        } catch (_: Exception) { failure() }
      }, { task -> main.post(task) })
    } catch (_: Exception) { failure() }
  }

  override fun close() {
    if (closed) return
    closed = true
    try { unbind?.invoke() } finally { unbind = null; worker.shutdown() }
  }

  private fun decode(y: ByteBuffer, width: Int, height: Int, rowStride: Int, pixelStride: Int): String? {
    if (width <= 0 || height <= 0 || rowStride < width || pixelStride != 1 ||
      (height - 1L) * rowStride + width > y.remaining() || width.toLong() * height > 4_194_304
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
      QRCodeReader().decode(BinaryBitmap(HybridBinarizer(luminance)), mapOf(DecodeHintType.TRY_HARDER to true)).text
    } catch (_: ReaderException) {
      null
    } finally {
      pixels.fill(0)
    }
  }
}
