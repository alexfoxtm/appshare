package sill.android.embedded

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.res.ColorStateList
import android.graphics.Color
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Gravity
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.view.WindowInsets
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import java.util.UUID
import java.util.concurrent.Executors
import sill.android.PERMISSION_ALLOWED_COLOR
import sill.android.PermissionAction
import sill.android.ViewerPermission
import sill.android.openPermissionSettings
import sill.protocol.PairLink

/** Decodes pairing QR codes on the device and returns only an in-memory result handle. */
internal class NetworkPairScanner : ComponentActivity() {
    private lateinit var previewView: PreviewView
    private lateinit var statusView: TextView
    private lateinit var cameraAction: Button
    private var selectedNodeID: String? = null
    private val analyzer = Executors.newSingleThreadExecutor()
    private var provider: ProcessCameraProvider? = null
    private var preview: Preview? = null
    private var analysis: ImageAnalysis? = null
    private var resumed = false
    private var starting = false
    private var generation = 0
    private var lastScan = 0L

    private val cameraPermission = registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        ViewerPermission.CAMERA.recordResult(this, granted)
        if (resumed && !isFinishing) refreshCameraAccess()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val node = intent.getStringExtra(NODE)
        val local = intent.getBooleanExtra(LAN, false)
        if ((local && node != null) || (!local && node.isNullOrEmpty())) {
            finish()
            return
        }
        selectedNodeID = node
        makeContent()
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        if (!isFinishing) refreshCameraAccess()
    }

    override fun onPause() {
        resumed = false
        stopCamera()
        super.onPause()
    }

    override fun onDestroy() {
        analyzer.shutdown()
        super.onDestroy()
    }

    private fun makeContent() {
        previewView = PreviewView(this).apply {
            setBackgroundColor(Color.BLACK)
            implementationMode = PreviewView.ImplementationMode.COMPATIBLE
            scaleType = PreviewView.ScaleType.FIT_CENTER
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        statusView = TextView(this).apply {
            textSize = 16f
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
            setPadding(0, dp(16), 0, dp(12))
        }
        message("Point the camera at the pairing QR code on your Mac.")
        cameraAction = Button(this).apply {
            setTextColor(Color.WHITE)
            backgroundTintList = ColorStateList.valueOf(Color.rgb(37, 37, 37))
            setOnClickListener {
                when (ViewerPermission.CAMERA.action(this@NetworkPairScanner)) {
                    PermissionAction.ALLOWED -> refreshCameraAccess()
                    PermissionAction.REQUEST -> cameraPermission.launch(Manifest.permission.CAMERA)
                    PermissionAction.SETTINGS -> openPermissionSettings()
                }
            }
        }
        val cancel = Button(this).apply {
            setText(android.R.string.cancel)
            setTextColor(Color.WHITE)
            backgroundTintList = ColorStateList.valueOf(Color.rgb(37, 37, 37))
            setOnClickListener { finish() }
        }
        val content = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.BLACK)
            addView(previewView, LinearLayout.LayoutParams(MATCH_PARENT, 0, 1f))
            addView(statusView, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
            addView(cameraAction, LinearLayout.LayoutParams(WRAP_CONTENT, WRAP_CONTENT).apply {
                gravity = Gravity.CENTER_HORIZONTAL
            })
            addView(cancel, LinearLayout.LayoutParams(WRAP_CONTENT, WRAP_CONTENT).apply {
                gravity = Gravity.CENTER_HORIZONTAL
            })
            setOnApplyWindowInsetsListener { view, insets ->
                val safe = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
                view.setPadding(safe.left + dp(16), safe.top, safe.right + dp(16), safe.bottom + dp(12))
                insets
            }
        }
        setContentView(content)
    }

    private fun refreshCameraAccess() {
        val action = ViewerPermission.CAMERA.action(this)
        cameraAction.visibility = if (action == PermissionAction.ALLOWED) View.GONE else View.VISIBLE
        cameraAction.text = action.button
        if (action == PermissionAction.ALLOWED) {
            message("Camera allowed. Point it at the pairing code on your Mac.", allowed = true)
            startCamera()
        } else {
            message("${ViewerPermission.CAMERA.reason} You can also enter the code.")
        }
    }

    private fun startCamera() {
        if (!resumed || isFinishing || starting || analysis != null) return
        starting = true
        val ticket = ++generation
        val future = ProcessCameraProvider.getInstance(this)
        future.addListener({
            if (ticket != generation || isFinishing) return@addListener
            starting = false
            try {
                val bound = future.get()
                val cameraPreview = Preview.Builder().build().also {
                    it.setSurfaceProvider(previewView.surfaceProvider)
                }
                val cameraAnalysis = ImageAnalysis.Builder().setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                    .build().also { it.setAnalyzer(analyzer) { frame -> scan(frame, ticket) } }
                provider = bound
                preview = cameraPreview
                analysis = cameraAnalysis
                bound.bindToLifecycle(this, CameraSelector.DEFAULT_BACK_CAMERA, cameraPreview, cameraAnalysis)
            } catch (_: Exception) {
                stopCamera()
                message("The camera is unavailable. Use the pairing code instead.")
            }
        }, mainExecutor)
    }

    private fun stopCamera() {
        generation++
        starting = false
        val cameraPreview = preview
        val cameraAnalysis = analysis
        cameraAnalysis?.clearAnalyzer()
        if (cameraPreview != null && cameraAnalysis != null) provider?.unbind(cameraPreview, cameraAnalysis)
        preview = null
        analysis = null
        provider = null
    }

    private fun scan(frame: ImageProxy, ticket: Int) {
        val raw = frame.use {
            val now = SystemClock.elapsedRealtime()
            if (now - lastScan < 125) return
            lastScan = now
            decode(it)
        } ?: return
        val node = selectedNodeID
        val result = if (node == null) {
            parseLanPairQr(raw)?.let { PendingResult(lan = it) }
        } else {
            NetworkPairQr.parse(raw)?.let { PendingResult(embedded = it) }
        }
        runOnUiThread {
            if (ticket != generation || isFinishing) {
                result?.discard()
                return@runOnUiThread
            }
            when {
                result == null -> {
                    val expected = if (node == null) "local pairing" else "AppShare Network pairing"
                    message("Scan the $expected QR code shown on your Mac.")
                }
                result.embedded != null && result.embedded.nodeID != node -> {
                    result.discard()
                    message("This code is for a different Mac. Scan the code on the Mac you selected.")
                }
                else -> {
                    stopCamera()
                    setResult(RESULT_OK, publishResult(result))
                    finish()
                }
            }
        }
    }

    private fun decode(frame: ImageProxy): String? {
        val plane = frame.planes.firstOrNull() ?: return null
        val width = frame.width
        val height = frame.height
        val buffer = plane.buffer.duplicate()
        val start = buffer.position()
        if (width <= 0 || height <= 0 || plane.pixelStride != 1 || plane.rowStride < width ||
            (height - 1L) * plane.rowStride + width > buffer.remaining()) return null

        val pixels = ByteArray(width * height)
        try {
            for (row in 0 until height) {
                buffer.position(start + row * plane.rowStride)
                buffer.get(pixels, row * width, width)
            }
            return decodeNetworkPairImage(pixels, width, height)
        } finally {
            pixels.fill(0)
        }
    }

    private fun message(text: String, allowed: Boolean = false) {
        if (statusView.text != text) statusView.text = text
        statusView.setTextColor(if (allowed) PERMISSION_ALLOWED_COLOR else Color.WHITE)
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()

    companion object {
        private const val NODE = "sill.android.embedded.selectedNode"
        private const val LAN = "sill.android.embedded.scanLan"
        private const val RESULT_HANDLE = "sill.android.embedded.scanResult"
        private const val RESULT_TTL_MS = 15_000L
        private val main = Handler(Looper.getMainLooper())
        private class PendingResult(val embedded: NetworkPairQr? = null, val lan: PairLink? = null) {
            val handle: String = UUID.randomUUID().toString()

            fun discard() {
                embedded?.close()
                lan?.secret?.fill(0)
            }
        }
        private var pending: PendingResult? = null

        fun intent(context: Context, selectedNodeID: String): Intent =
            Intent(context, NetworkPairScanner::class.java).putExtra(NODE, selectedNodeID)

        fun lanIntent(context: Context): Intent =
            Intent(context, NetworkPairScanner::class.java).putExtra(LAN, true)

        /** Call on the main thread after receiving RESULT_OK. */
        fun takeResult(data: Intent?): NetworkPairQr? = takeHandle(data) { it.embedded }

        /** Call on the main thread after receiving RESULT_OK. The caller owns the returned secret. */
        fun takeLanResult(data: Intent?): PairLink? = takeHandle(data) { it.lan }

        private fun <T : Any> takeHandle(data: Intent?, qr: (PendingResult) -> T?): T? {
            val result = pending ?: return null
            if (data?.getStringExtra(RESULT_HANDLE) != result.handle) return null
            val value = qr(result) ?: return null
            pending = null
            main.removeCallbacksAndMessages(result)
            return value
        }

        private fun publishResult(result: PendingResult): Intent {
            pending?.let {
                main.removeCallbacksAndMessages(it)
                it.discard()
            }
            pending = result
            main.postDelayed({
                if (pending === result) {
                    pending = null
                    result.discard()
                }
            }, result, RESULT_TTL_MS)
            return Intent().putExtra(RESULT_HANDLE, result.handle)
        }
    }
}
