package expo.modules.appsharenetwork

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import android.provider.Settings
import android.graphics.Typeface
import android.view.Gravity
import android.view.View
import android.view.WindowInsets
import android.view.WindowManager
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.view.PreviewView
import androidx.window.layout.FoldingFeature
import androidx.window.layout.WindowInfoTracker
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

/**
 * Explicit, process-local entry point. The Intent carries only a one-use
 * session ID.
 *
 * The screen keeps its three jobs apart: the camera preview (only while the
 * person is allowed to scan), the scrolling prompt with the one action that
 * can move the camera permission forward, and Cancel, which is a fixed child
 * of [PairingPaneLayout] so it stays reachable in every posture and state.
 */
class AppSharePairingActivity : ComponentActivity() {
  private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
  private var mounted: AppSharePairingPresentation.Mounted? = null
  private var camera: PairingCamera? = null
  private lateinit var root: PairingPaneLayout
  private lateinit var preview: PreviewView
  private lateinit var panel: LinearLayout
  private lateinit var scroll: ScrollView
  private lateinit var cancel: Button
  private var shown: PairingScanPrompt = PairingScanPrompt.Scan()
  private var status: TextView? = null
  /** One camera request per activity; a denial then points at Settings. */
  private var asked = false
  private val permission = registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
    if (granted) {
      render(shown)
      mounted?.session?.startCamera()
    } else {
      asked = true
      render(shown)
    }
  }

  override fun onCreate(savedInstanceState: Bundle?) {
    super.onCreate(savedInstanceState)
    val presentation = AppSharePairingPresentation.claim(
      intent.getStringExtra(AppSharePairingPresentation.SESSION), this,
    ) ?: return finish()
    val gateError = try {
      PairingActivityGate.error { applicationContext }
    } catch (_: Exception) {
      "pairing-unavailable"
    }
    if (gateError != null) {
      presentation.session.close(gateError)
      return
    }
    window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
    mounted = presentation
    onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
      override fun handleOnBackPressed() = presentation.session.close()
    })

    root = PairingPaneLayout(this).apply {
      setOnApplyWindowInsetsListener { view, insets ->
        val bars = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
        view.setPadding(bars.left + dp(20), bars.top + dp(12), bars.right + dp(20), bars.bottom + dp(12))
        insets
      }
    }
    preview = PreviewView(this).apply {
      implementationMode = PreviewView.ImplementationMode.COMPATIBLE
      importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }
    panel = LinearLayout(this).apply {
      orientation = LinearLayout.VERTICAL
      setPadding(0, dp(4), 0, dp(12))
    }
    scroll = ScrollView(this).apply { addView(panel) }
    cancel = Button(this).apply {
      text = copy("cancel", "Cancel")
      isAllCaps = false
      minHeight = dp(48)
      setOnClickListener { mounted?.session?.close() }
    }
    root.addView(preview)
    root.addView(scroll)
    root.addView(cancel)
    setContentView(root)
    scope.launch {
      WindowInfoTracker.getOrCreate(this@AppSharePairingActivity)
        .windowLayoutInfo(this@AppSharePairingActivity)
        .collect { info ->
          root.fold = info.displayFeatures.filterIsInstance<FoldingFeature>().firstOrNull()
        }
    }
    val reader = PairingCamera(preview, this)
    camera = reader
    presentation.session.attach(reader, ::render)
  }

  override fun onResume() {
    super.onResume()
    if (mounted == null) return
    render(shown)
    if (cameraAllowed()) mounted?.session?.startCamera()
  }

  override fun onPause() {
    mounted?.session?.pauseCamera()
    super.onPause()
  }

  override fun onStop() {
    mounted?.retired(this)
    super.onStop()
  }

  override fun onDestroy() {
    mounted?.retired(this)
    camera?.close()
    camera = null
    mounted = null
    scope.cancel()
    super.onDestroy()
  }

  private fun render(next: PairingScanPrompt) {
    val cameraReady = next is PairingScanPrompt.Scan && cameraAllowed()
    val issue = when ((next as? PairingScanPrompt.Scan)?.issue) {
      "wrong-mac" -> copy("wrongMac", "This code is for a different Mac. Scan the code on the Mac you selected.")
      "invalid-code" -> copy("invalidCode", "Open pairing on your Mac and scan its AppShare code.")
      else -> copy("scanCaption", "Scan the pairing code shown on your Mac.")
    }
    if (cameraReady && shown is PairingScanPrompt.Scan && status != null) {
      if (status?.text != issue) status?.text = issue
      shown = next
      return
    }

    shown = next
    status = null
    preview.visibility = if (cameraReady) View.VISIBLE else View.GONE
    panel.removeAllViews()
    text(copy("screenTitle", "Pair a Mac"), 24).isAccessibilityHeading = true
    when (next) {
      is PairingScanPrompt.Scan -> if (cameraReady) {
        status = text(issue).apply {
          accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        }
      } else {
        when (PairingCameraAccess.action(this, asked)) {
          PairingCameraAccess.Action.REQUEST -> {
            text(copy("permission", "Allow camera access to scan your Mac’s QR code."))
            button(copy("allowCamera", "Allow Camera")) {
              asked = true
              try {
                permission.launch(Manifest.permission.CAMERA)
              } catch (_: Exception) {
                openSettings()
              }
            }
          }
          PairingCameraAccess.Action.SETTINGS -> {
            text(copy("cameraPermission", "Allow camera access in Settings, then reopen the scanner."))
            button(copy("openSettings", "Open Settings"), ::openSettings)
          }
          PairingCameraAccess.Action.ALLOWED -> Unit
        }
      }
      is PairingScanPrompt.Consent -> {
        text(copy("consentCaption", "Pair with this Mac?"))
        text(next.macId, 20)
        button(copy("pair", "Pair")) { mounted?.session?.consent() }
      }
      PairingScanPrompt.Waiting -> {
        text(copy("waiting", "Waiting for your Mac…")).accessibilityLiveRegion =
          View.ACCESSIBILITY_LIVE_REGION_POLITE
      }
      is PairingScanPrompt.Compare -> {
        text(copy(
          "compareCaption",
          "Pair only if both screens show the same six digits. Accept here and on your Mac.",
        ))
        // Large, in two runs of three like the Mac's window; read one digit at a time.
        text(groupedDigits(next.digits), 48).apply {
          gravity = Gravity.CENTER
          typeface = Typeface.create(Typeface.MONOSPACE, Typeface.BOLD)
          contentDescription = next.digits.toList().joinToString(", ")
        }
        button(copy("codesMatch", "Codes Match")) { mounted?.session?.answer(next.attempt, true) }
        button(copy("dontMatch", "Don't Match")) { mounted?.session?.answer(next.attempt, false) }
      }
    }
  }

  private fun cameraAllowed(): Boolean =
    checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED

  private fun openSettings() {
    try {
      startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null)))
    } catch (_: Exception) {
      mounted?.session?.close("not-presentable")
    }
  }

  /** "123456" as "123 456"; any other length shows as it came. */
  private fun groupedDigits(digits: String): String =
    if (digits.length == 6) digits.substring(0, 3) + " " + digits.substring(3) else digits

  private fun copy(key: String, fallback: String): String = mounted?.copy(key, fallback) ?: fallback

  private fun text(value: String, size: Int = 16): TextView = TextView(this).also {
    it.text = value
    it.textSize = size.toFloat()
    it.setPadding(0, dp(4), 0, dp(8))
    panel.addView(it)
  }

  private fun button(label: String, action: () -> Unit) {
    panel.addView(Button(this).apply {
      text = label
      isAllCaps = false
      minHeight = dp(48)
      setOnClickListener { action() }
    })
  }

  private fun dp(value: Int): Int = (resources.displayMetrics.density * value).roundToInt()
}
