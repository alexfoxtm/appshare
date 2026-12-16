package expo.modules.appsharehome

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Typeface
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.Window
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
import expo.modules.appsharenetwork.LanEnrollment
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

class HomePairingActivity : ComponentActivity() {
  private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
  private var presentation: HomePresentation? = null
  private var browse: LanEnrollment? = null
  private var choices = emptyList<LanEnrollment.Service>()
  private var selected: LanEnrollment.Service? = null
  private var transaction: HomePairing? = null
  private var camera: HomePairingCamera? = null
  private var awaiting: String? = null
  private var granted: String? = null
  private var started = false
  @Volatile private var resumed = false
  private var deadline = 0L
  private lateinit var panel: LinearLayout
  private lateinit var preview: PreviewView
  private lateinit var scroll: ScrollView
  private lateinit var root: PairingRootLayout
  internal val uncertain get() = transaction?.uncertain == true

  private val permission = registerForActivityResult(ActivityResultContracts.RequestPermission()) { allowed ->
    val type = awaiting ?: return@registerForActivityResult
    if (!allowed) fail(if (type == Manifest.permission.CAMERA) "camera-denied" else "local-denied")
    else {
      granted = type
      resumePermission()
    }
  }

  override fun onCreate(savedInstanceState: Bundle?) {
    super.onCreate(savedInstanceState)
    requestWindowFeature(Window.FEATURE_NO_TITLE)
    window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
    val request = HomePresentation.claim(intent.getStringExtra(HomePresentation.HANDLE), this) ?: return finish()
    presentation = request
    intent.removeExtra(HomePresentation.HANDLE)
    deadline = System.nanoTime() + 120_000_000_000L
    onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
      override fun handleOnBackPressed() = request.finish(cancelled)
    })
    root = PairingRootLayout(this).apply {
      setOnApplyWindowInsetsListener { view, insets ->
        val bars = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
        view.setPadding(bars.left + dp(20), bars.top + dp(12), bars.right + dp(20), bars.bottom + dp(12))
        insets
      }
    }
    panel = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
    scroll = ScrollView(this).apply { addView(panel) }
    preview = PreviewView(this).apply {
      implementationMode = PreviewView.ImplementationMode.COMPATIBLE
      importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
      visibility = View.GONE
    }
    root.addView(preview)
    root.addView(scroll)
    root.addView(button(copy("cancel")) { request.finish(cancelled) })
    setContentView(root)
    scope.launch {
      WindowInfoTracker.getOrCreate(this@HomePairingActivity)
        .windowLayoutInfo(this@HomePairingActivity)
        .collect { info ->
          root.fold = info.displayFeatures.filterIsInstance<FoldingFeature>().firstOrNull()
        }
    }
    heading("choose")
    scope.launch {
      while (request.open) {
        val remaining = deadline - System.nanoTime()
        if (remaining <= 0) {
          fail(chooseWindowFailure(uncertain, selected != null, choices.size))
          return@launch
        }
        if (!request.current()) return@launch request.finish(cancelled)
        if (selected?.isCurrent == false) return@launch fail("route-lost")
        delay(minOf(250L, (remaining + 999_999) / 1_000_000))
      }
    }
  }

  override fun onResume() {
    super.onResume()
    resumed = true
    if (!current()) return
    if (!started) {
      started = true
      val local = LanEnrollment.LOCAL_PERMISSION
      if (Build.VERSION.SDK_INT >= 37 && applicationInfo.targetSdkVersion >= 37 && !allowed(local)) ask(local)
      else discover()
    } else resumePermission()
  }

  override fun onPause() {
    resumed = false
    if (awaiting == null) presentation?.finish(cancelled)
    super.onPause()
  }

  override fun onStop() {
    presentation?.finish(cancelled)
    super.onStop()
  }

  override fun onDestroy() {
    presentation?.destroyed(this)
    presentation = null
    super.onDestroy()
  }

  internal fun teardown() {
    resumed = false
    transaction?.cancel()
    scope.cancel()
    runCatching { camera?.close() }
    camera = null
    browse?.close()
    browse = null
    if (::panel.isInitialized) panel.removeAllViews()
  }

  private fun current() = resumed && presentation?.current() == true && deadline - System.nanoTime() > 0
  private fun allowed(name: String) = checkSelfPermission(name) == PackageManager.PERMISSION_GRANTED
  private fun ask(name: String) {
    if (!current() || awaiting != null) return
    awaiting = name
    try { permission.launch(name) } catch (_: Exception) {
      fail(if (name == Manifest.permission.CAMERA) "camera-denied" else "local-denied")
    }
  }

  private fun resumePermission() {
    val type = granted ?: return
    if (!current() || type != awaiting) return
    granted = null
    awaiting = null
    if (!allowed(type)) return fail(if (type == Manifest.permission.CAMERA) "camera-denied" else "local-denied")
    if (type == Manifest.permission.CAMERA) capture() else discover()
  }

  private fun discover() {
    val browser = try { LanEnrollment(this).also { it.start() } }
      catch (_: Exception) { return fail("unavailable") }
    browse = browser
    scope.launch {
      val start = SystemClock.elapsedRealtime()
      while (current() && selected == null) {
        browser.failureCode?.let { return@launch fail(it) }
        val services = browser.services()
        if (services.isEmpty() && SystemClock.elapsedRealtime() - start > 15_000) return@launch fail("none")
        if (choices != services) {
          choices = services
          val names = services.map { it.label.replace(unsafeText, " ").trim().take(64) }
          if (names.any(String::isBlank) || names.map { it.lowercase() }.distinct().size != names.size)
            return@launch fail("ambiguous")
          heading("choose")
          services.forEachIndexed { index, service ->
            panel.addView(button(names[index] + " · " + copy("unverified")) {
              if (selected == null && current() && service.isCurrent && service in browser.services()) {
                selected = service
                heading("scan")
                text(copy("permission"))
                panel.addView(button(copy("scan")) {
                  if (current() && awaiting == null && camera == null && transaction == null) {
                    if (allowed(Manifest.permission.CAMERA)) capture() else ask(Manifest.permission.CAMERA)
                  }
                })
              }
            })
          }
        }
        delay(350)
      }
    }
  }

  private fun capture() {
    if (!current() || selected?.isCurrent != true || camera != null || !allowed(Manifest.permission.CAMERA))
      return fail("route-lost")
    if (!packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)) return fail("camera-unavailable")
    heading("scan")
    preview.visibility = View.VISIBLE
    val reader = HomePairingCamera(preview, this)
    camera = reader
    reader.start({ current() && camera === reader && selected?.isCurrent == true && allowed(Manifest.permission.CAMERA) },
      ::scanned, { fail("camera-unavailable") })
  }

  private fun scanned(raw: String) {
    val request = presentation ?: return
    val service = selected ?: return
    val accepted = System.nanoTime()
    if (!current() || !service.isCurrent || transaction != null) return fail("route-lost")
    try { camera?.close() } catch (_: Exception) { return fail("camera-unavailable") }
    camera = null
    preview.visibility = View.GONE
    val store = AppShareHomePackage.installed.get() ?: return fail("unavailable")
    val link = try { HomePairLink.parse(raw) } catch (_: Exception) { return fail("wrong-code") }
    deadline = accepted + 75_000_000_000L
    val attempt = HomePairing(store, service, deadline) { request.owned() && resumed }
    transaction = attempt
    heading("waiting")
    scope.launch(start = kotlinx.coroutines.CoroutineStart.UNDISPATCHED) {
      try {
        val id = attempt.redeem(link, { digits ->
          check(current())
          heading("compare")
          text(digits.chunked(3).joinToString(" "), 36f).apply {
            typeface = Typeface.MONOSPACE
            gravity = Gravity.CENTER
            contentDescription = digits.toList().joinToString(" ")
          }
          val yes = button(copy("accept")) { if (current()) attempt.vote(true) }
          val no = button(copy("decline")) { if (current()) attempt.vote(false) }
          panel.addView(yes)
          panel.addView(no)
        }, { check(current()); heading("waiting") })
        if (current()) request.finish(mapOf("status" to "saved", "macId" to id))
        else fail("unconfirmed")
      } catch (error: Exception) {
        fail((error as? HomeFailure)?.code ?: if (!service.isCurrent) "route-lost" else "unavailable")
      } finally { link.secret.fill(0) }
    }
  }

  private fun fail(code: String) {
    presentation?.finish(failed(code))
  }

  private fun copy(key: String) = checkNotNull(presentation).copy.getValue(key)
  private fun dp(n: Int) = (resources.displayMetrics.density * n).toInt()
  private fun heading(key: String) {
    panel.removeAllViews()
    scroll.scrollTo(0, 0)
    text(copy(key), 22f).apply {
      isAccessibilityHeading = true
      accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
      setTypeface(typeface, Typeface.BOLD)
    }
  }
  private fun text(value: String, size: Float = 17f) = TextView(this).apply {
    text = value
    textSize = size
    setPadding(0, dp(8), 0, dp(16))
    panel.addView(this)
  }
  private fun button(label: String, action: () -> Unit) = Button(this).apply {
    text = label
    minHeight = dp(48)
    isAllCaps = false
    filterTouchesWhenObscured = true
    setOnClickListener { if (isAttachedToWindow) action() }
  }
}

/**
 * Lays the camera preview, the instructions and Cancel out of the window's
 * hinge. The geometry lives in [pairingLayout]; this view only maps it to the
 * three existing children, so a bend resizes the same preview surface and the
 * same scroll view in place instead of recreating them.
 */
private class PairingRootLayout(context: Context) : ViewGroup(context) {
  var fold: FoldingFeature? = null
    set(value) {
      if (field == value) return
      field = value
      requestLayout()
    }

  private val density get() = resources.displayMetrics.density
  private val clearance get() = (density * 8).toInt()
  private val minPane get() = (density * 48).toInt()
  private var plan = PairingLayout(PairingRect(0, 0, 0, 0), PairingRect(0, 0, 0, 0), PairingRect(0, 0, 0, 0))

  override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
    val width = MeasureSpec.getSize(widthMeasureSpec)
    val height = MeasureSpec.getSize(heightMeasureSpec)
    setMeasuredDimension(width, height)
    val preview = getChildAt(0) ?: return
    val scroll = getChildAt(1) ?: return
    val cancel = getChildAt(2) ?: return
    val contentWidth = (width - paddingLeft - paddingRight).coerceAtLeast(0)
    val contentHeight = (height - paddingTop - paddingBottom).coerceAtLeast(0)
    cancel.measure(exactly(contentWidth), atMost(contentHeight))
    plan = pairingLayout(
      width = contentWidth,
      height = contentHeight,
      hinge = hinge(),
      cancelHeight = cancel.measuredHeight,
      showPreview = preview.visibility != GONE,
      clearance = clearance,
      minPane = minPane,
      rtl = layoutDirection == LAYOUT_DIRECTION_RTL,
    )
    if (preview.visibility != GONE) preview.measure(exactly(plan.preview.width), exactly(plan.preview.height))
    scroll.measure(exactly(plan.sheet.width), exactly(plan.sheet.height))
    cancel.measure(exactly(plan.cancel.width), exactly(plan.cancel.height))
  }

  override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
    place(0, plan.preview)
    place(1, plan.sheet)
    place(2, plan.cancel)
  }

  private fun place(index: Int, rect: PairingRect) {
    val view = getChildAt(index) ?: return
    if (view.visibility == GONE) return
    view.layout(paddingLeft + rect.left, paddingTop + rect.top, paddingLeft + rect.right, paddingTop + rect.bottom)
  }

  /** The window's hinge in content coordinates, from the same bounds snapshot. */
  private fun hinge(): PairingHinge? {
    val feature = fold ?: return null
    val origin = IntArray(2).also { getLocationInWindow(it) }
    val bounds = feature.bounds
    return PairingHinge(
      left = bounds.left - origin[0] - paddingLeft,
      top = bounds.top - origin[1] - paddingTop,
      right = bounds.right - origin[0] - paddingLeft,
      bottom = bounds.bottom - origin[1] - paddingTop,
      vertical = feature.orientation == FoldingFeature.Orientation.VERTICAL,
      separating = feature.isSeparating,
      occluding = feature.occlusionType == FoldingFeature.OcclusionType.FULL,
    )
  }

  private fun exactly(size: Int) = MeasureSpec.makeMeasureSpec(size.coerceAtLeast(0), MeasureSpec.EXACTLY)
  private fun atMost(size: Int) = MeasureSpec.makeMeasureSpec(size.coerceAtLeast(0), MeasureSpec.AT_MOST)
}
