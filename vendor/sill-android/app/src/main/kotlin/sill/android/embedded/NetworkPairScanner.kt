package sill.android.embedded

import android.Manifest
import android.content.Context
import android.content.Intent
import android.graphics.Canvas
import android.graphics.Insets
import android.graphics.Rect
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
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
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.window.layout.FoldingFeature
import java.util.UUID
import java.util.concurrent.Executors
import sill.android.DiscoveryStyle
import sill.android.FoldWatch
import sill.android.PermissionAction
import sill.android.ViewerPermission
import sill.android.openPermissionSettings
import sill.protocol.DesignTokens
import sill.protocol.FoldPosture
import sill.protocol.PairLink

/** Decodes pairing QR codes on the device and returns only an in-memory result handle. */
internal class NetworkPairScanner : ComponentActivity() {
    private lateinit var previewView: PreviewView
    private lateinit var cameraArea: FrameLayout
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
            setBackgroundColor(DesignTokens.Neutral.CANVAS)
            implementationMode = PreviewView.ImplementationMode.COMPATIBLE
            scaleType = PreviewView.ScaleType.FIT_CENTER
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        val heading = TextView(this).apply {
            text = DiscoveryStyle.Copy.SCAN
            textSize = 22f
            setTextColor(DesignTokens.Neutral.TEXT)
            typeface = android.graphics.Typeface.create(android.graphics.Typeface.DEFAULT, 600, false)
            isAccessibilityHeading = true
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
            setPadding(dp(DesignTokens.Layout.GUTTER_DP), dp(DesignTokens.Space.SM_DP),
                dp(DesignTokens.Layout.GUTTER_DP), dp(DesignTokens.Space.SM_DP))
        }
        cameraArea = FrameLayout(this).apply {
            visibility = View.GONE
            setBackgroundColor(DesignTokens.Neutral.CANVAS)
            addView(previewView, FrameLayout.LayoutParams(MATCH_PARENT, MATCH_PARENT))
            addView(PairingViewfinder(this@NetworkPairScanner), FrameLayout.LayoutParams(MATCH_PARENT, MATCH_PARENT))
        }
        statusView = TextView(this).apply {
            DiscoveryStyle.styleBody(this)
            gravity = Gravity.CENTER
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
            setPadding(0, dp(DesignTokens.Space.SM_DP), 0, dp(DesignTokens.Space.SM_DP))
        }
        message("Point the camera at the pairing QR code on your Mac.")
        cameraAction = Button(this).apply {
            DiscoveryStyle.styleAction(this, primary = true, compact = true)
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
            DiscoveryStyle.styleAction(this, primary = false, compact = true)
            setOnClickListener { finish() }
        }
        val actions = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            val pad = dp(DesignTokens.Layout.GUTTER_DP)
            setPadding(pad, dp(DesignTokens.Space.SM_DP), pad, pad)
            background = DiscoveryStyle.card(resources.displayMetrics.density)
            addView(statusView, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
            addView(cameraAction, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply {
                topMargin = dp(DesignTokens.Space.SM_DP)
            })
            addView(cancel, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply {
                topMargin = dp(DesignTokens.Space.SM_DP)
            })
        }
        val column = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            addView(heading, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
            addView(cameraArea, LinearLayout.LayoutParams(MATCH_PARENT, dp(240)))
            addView(actions, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply {
                topMargin = dp(DesignTokens.Space.SM_DP)
            })
        }
        val scroll = ScrollView(this).apply {
            isFillViewport = true
            isFocusable = false
            overScrollMode = View.OVER_SCROLL_IF_CONTENT_SCROLLS
            addView(column, FrameLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
        }
        setContentView(ScannerScaffold(this, scroll, cameraArea))
    }

    private fun refreshCameraAccess() {
        val action = ViewerPermission.CAMERA.action(this)
        cameraArea.visibility = if (action == PermissionAction.ALLOWED) View.VISIBLE else View.GONE
        cameraAction.visibility = if (action == PermissionAction.ALLOWED) View.GONE else View.VISIBLE
        cameraAction.text = action.button
        if (action == PermissionAction.ALLOWED) {
            message("Camera allowed. Point it at the pairing code on your Mac.")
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

    private fun message(text: String) {
        if (statusView.text != text) statusView.text = text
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

/** Keep the complete scanner task in one unobstructed page; controls remain scrollable at large text. */
private class ScannerScaffold(
    activity: NetworkPairScanner,
    private val scroll: ScrollView,
    private val camera: View,
) : FrameLayout(activity) {
    private var feature: FoldingFeature? = null
    private var bars = Insets.NONE
    private val page = Rect()
    private val foldWatch = FoldWatch(activity) {
        feature = it
        requestLayout()
    }

    init {
        setBackgroundColor(DesignTokens.Neutral.CANVAS)
        addView(scroll, LayoutParams(MATCH_PARENT, MATCH_PARENT))
        setOnApplyWindowInsetsListener { _, insets ->
            bars = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout() or WindowInsets.Type.ime())
            requestLayout()
            insets
        }
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        foldWatch.start()
        requestApplyInsets()
    }

    override fun onDetachedFromWindow() {
        foldWatch.stop()
        super.onDetachedFromWindow()
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec)
        val height = MeasureSpec.getSize(heightMeasureSpec)
        setMeasuredDimension(width, height)
        val layout = FoldPosture.layout(width, height, FoldWatch.hingeIn(this, feature))
        // A single page also handles very short tabletop windows: scrolling keeps Allow and Cancel reachable.
        val pane = layout.controls?.takeIf { it.width.toLong() * it.height > layout.picture.width.toLong() * layout.picture.height }
            ?: layout.picture
        val gutter = dp(DesignTokens.Layout.GUTTER_DP)
        val left = maxOf(pane.left + gutter, bars.left + gutter)
        val right = minOf(pane.right - gutter, width - bars.right - gutter).coerceAtLeast(left)
        val top = maxOf(pane.top, bars.top)
        val bottom = minOf(pane.bottom - dp(DesignTokens.Space.MD_DP), height - bars.bottom - dp(DesignTokens.Space.MD_DP))
            .coerceAtLeast(top)
        val contentWidth = minOf(right - left, dp(DiscoveryStyle.COLUMN_MAX_DP))
        page.set(left + (right - left - contentWidth) / 2, top,
            left + (right - left + contentWidth) / 2, bottom)
        val cameraHeight = minOf(contentWidth, page.height() / 2).coerceAtLeast(dp(160))
        if (camera.layoutParams.height != cameraHeight) {
            camera.layoutParams.height = cameraHeight
            camera.forceLayout()
            (camera.parent as? View)?.forceLayout()
            scroll.forceLayout()
        }
        scroll.measure(MeasureSpec.makeMeasureSpec(page.width(), MeasureSpec.EXACTLY),
            MeasureSpec.makeMeasureSpec(page.height(), MeasureSpec.EXACTLY))
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        scroll.layout(page.left, page.top, page.right, page.bottom)
    }

    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()
}

/** A visual target only; camera frames and QR validation remain owned by NetworkPairScanner. */
private class PairingViewfinder(context: Context) : View(context) {
    private val frame = RectF()
    private val corners = Path()
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = DesignTokens.Neutral.TEXT
        style = Paint.Style.STROKE
        strokeWidth = 2 * resources.displayMetrics.density
        strokeCap = Paint.Cap.ROUND
    }

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        isClickable = false
        isFocusable = false
    }

    override fun onSizeChanged(width: Int, height: Int, oldWidth: Int, oldHeight: Int) {
        super.onSizeChanged(width, height, oldWidth, oldHeight)
        val inset = DesignTokens.Space.XL_DP * resources.displayMetrics.density
        val side = (minOf(width, height) - 2 * inset).coerceAtLeast(0f).coerceAtMost(280 * resources.displayMetrics.density)
        frame.set((width - side) / 2, (height - side) / 2, (width + side) / 2, (height + side) / 2)
        val corner = minOf(DesignTokens.Space.XL_DP * resources.displayMetrics.density, side / 4)
        corners.reset()
        corners.moveTo(frame.left, frame.top + corner)
        corners.lineTo(frame.left, frame.top)
        corners.lineTo(frame.left + corner, frame.top)
        corners.moveTo(frame.right - corner, frame.top)
        corners.lineTo(frame.right, frame.top)
        corners.lineTo(frame.right, frame.top + corner)
        corners.moveTo(frame.right, frame.bottom - corner)
        corners.lineTo(frame.right, frame.bottom)
        corners.lineTo(frame.right - corner, frame.bottom)
        corners.moveTo(frame.left + corner, frame.bottom)
        corners.lineTo(frame.left, frame.bottom)
        corners.lineTo(frame.left, frame.bottom - corner)
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        canvas.drawPath(corners, paint)
    }
}
