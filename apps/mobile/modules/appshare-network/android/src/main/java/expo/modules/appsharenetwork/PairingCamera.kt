package expo.modules.appsharenetwork

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.lifecycle.LifecycleOwner
import java.util.concurrent.Executors

/** CameraX preview and latest-frame analysis, following the pinned Sill scanner. */
internal class PairingCamera(
  private val previewView: PreviewView,
  private val owner: LifecycleOwner,
) : PairingScanCamera, AutoCloseable {
  private val main = Handler(Looper.getMainLooper())
  private val worker = Executors.newSingleThreadExecutor()
  private var generation = 0
  private var running = false
  private var unbind: (() -> Unit)? = null

  override fun start(onFrame: (PairingScanFrame) -> Unit, onFailure: () -> Unit) {
    if (running) return
    running = true
    val ticket = ++generation
    try {
      val future = ProcessCameraProvider.getInstance(previewView.context)
      future.addListener({
        if (ticket != generation) return@addListener
        try {
          val provider = future.get()
          val preview = Preview.Builder().build().apply { surfaceProvider = previewView.surfaceProvider }
          val analysis = ImageAnalysis.Builder()
            .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
            .build()
          var lastFrame: Long? = null
          analysis.setAnalyzer(worker) { frame ->
            val decoded = frame.use {
              val now = SystemClock.elapsedRealtime()
              if (lastFrame?.let { now - it < 125 } == true) return@setAnalyzer
              lastFrame = now
              val y = frame.planes.firstOrNull() ?: return@setAnalyzer
              PairingQrDecode.read(y.buffer, frame.width, frame.height, y.rowStride, y.pixelStride)
            } ?: return@setAnalyzer
            if (!main.post {
                if (ticket == generation) onFrame(decoded)
                else if (decoded is PairingScanFrame.Invite) decoded.value.close()
              }
            ) {
              if (decoded is PairingScanFrame.Invite) decoded.value.close()
            }
          }
          unbind = {
            analysis.clearAnalyzer()
            provider.unbind(preview, analysis)
          }
          provider.bindToLifecycle(owner, CameraSelector.DEFAULT_BACK_CAMERA, preview, analysis)
        } catch (_: Exception) {
          stop()
          onFailure()
        }
      }, { task -> main.post(task) })
    } catch (_: Exception) {
      stop()
      onFailure()
    }
  }

  override fun stop() {
    ++generation
    running = false
    val release = unbind
    unbind = null
    release?.invoke()
  }

  override fun close() {
    stop()
    worker.shutdown()
  }
}
