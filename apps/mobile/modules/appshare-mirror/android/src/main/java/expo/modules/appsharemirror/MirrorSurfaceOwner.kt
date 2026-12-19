package expo.modules.appsharemirror

import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Matrix
import android.graphics.SurfaceTexture
import android.os.Build
import android.view.Surface
import android.view.TextureView
import android.view.View
import android.view.ViewGroup
import java.util.IdentityHashMap

/**
 * The native off switch for live Mirror. A build that wants the real decoder
 * and the Surface view sets the `AppShareMirrorLiveEnabled` manifest
 * meta-data; this slice does not, so [enabled] is false, no TextureView is
 * created and the session keeps its default `UnavailableFrameDecoder`.
 * No JavaScript and no network state can turn it on.
 */
internal object MirrorLiveActivation {
  const val META_DATA = "AppShareMirrorLiveEnabled"

  fun enabled(context: Context): Boolean = try {
    val info = context.packageManager.getApplicationInfo(
      context.packageName,
      PackageManager.GET_META_DATA,
    )
    info.metaData?.getBoolean(META_DATA, false) == true
  } catch (_: Exception) {
    false
  }
}

/**
 * The decoder calls a Surface owner drives. Kept apart from
 * [MirrorFrameDecoder] so the frame seam stays about pictures, not views.
 * [S] is the Surface handle: `android.view.Surface` in production and a fake
 * in the offline fixture.
 */
internal interface MirrorSurfaceSink<S> {
  /** Binds [surface] to the stable [attachment] token. */
  fun attachSurface(attachment: Any, surface: S): Boolean

  /** The decoder schedules the exact attachment outcome on its ledger. */
  fun detachSurface(attachment: Any): Boolean
}

/** One decoder's exact attachment outcomes and handles it still borrows. */
internal class MirrorAttachmentLedger {
  private val waiters = IdentityHashMap<Any, (Boolean) -> Unit>()
  private val retained = IdentityHashMap<Any, Any>()

  fun register(token: Any, onOutcome: (Boolean) -> Unit) {
    check(waiters.put(token, onOutcome) == null)
  }

  fun released(token: Any, success: Boolean) {
    waiters.remove(token)?.invoke(success)
  }

  fun retire(token: Any) {
    waiters.remove(token)
  }

  fun retain(token: Any, handles: Any) {
    retained[token] = handles
  }

  fun pending(token: Any): Boolean = waiters.containsKey(token)
  fun retained(token: Any): Any? = retained[token]
}

/**
 * Decoder release and framework destruction are separate facts. Release the
 * wrapper only after the borrow ends, and release the texture here only if
 * the framework already handed it over. Calls and completions run on main.
 */
internal class MirrorSurfaceLifecycle<S : Any>(
  private val sink: MirrorSurfaceSink<S>,
  private val ledger: MirrorAttachmentLedger,
  private val releaseSurface: (S) -> Unit,
  private val releaseTexture: (S) -> Unit,
  private val onRetained: (Any, S) -> Unit,
  private val onBorrowChanged: (Any, Boolean) -> Unit = { _, _ -> },
  private val canBorrow: () -> Boolean = { true },
) {
  enum class Destroyed { RELEASE_TEXTURE, KEPT_PENDING, KEPT_UNRESOLVED }

  private class Asset<S>(val token: Any, val surface: S) {
    var destroyed = false
    var detaching = false
  }

  private var current: Asset<S>? = null
  private var waiting: S? = null

  fun onSurfaceAvailable(surface: S): Boolean {
    val live = current
    if (live?.surface === surface || waiting === surface) return false
    if (!canBorrow()) {
      releaseSurface(surface)
      return false
    }
    if (live != null) {
      waiting?.let(releaseSurface)
      waiting = surface
      startDetach(live)
      return false
    }
    val asset = Asset(Any(), surface)
    current = asset
    ledger.register(asset.token) { released -> finish(asset, released) }
    if (!sink.attachSurface(asset.token, surface)) {
      ledger.retire(asset.token)
      current = null
      releaseSurface(surface)
      return false
    }
    onBorrowChanged(asset.token, true)
    return true
  }

  fun onSurfaceDestroyed(surface: S): Destroyed {
    if (waiting === surface) {
      waiting = null
      releaseSurface(surface)
      return Destroyed.RELEASE_TEXTURE
    }
    val asset = current?.takeIf { it.surface === surface } ?: return Destroyed.RELEASE_TEXTURE
    asset.destroyed = true
    startDetach(asset)
    return if (asset.detaching) Destroyed.KEPT_PENDING else Destroyed.KEPT_UNRESOLVED
  }

  private fun startDetach(asset: Asset<S>) {
    if (asset.detaching) return
    onBorrowChanged(asset.token, false)
    asset.detaching = sink.detachSurface(asset.token)
  }

  private fun finish(asset: Asset<S>, released: Boolean) {
    if (current !== asset) return
    current = null
    onBorrowChanged(asset.token, false)
    if (released) {
      releaseSurface(asset.surface)
      if (asset.destroyed) releaseTexture(asset.surface)
    } else {
      onRetained(asset.token, asset.surface)
    }
    val next = waiting ?: return
    waiting = null
    onSurfaceAvailable(next)
  }
}

/**
 * The view side of the Surface owner: one match-parent [TextureView] behind the
 * existing Mirror content, driven only when [MirrorLiveActivation] is on.
 *
 * One record per exact [SurfaceTexture], so a duplicate availability reuses the
 * same Surface instead of creating a second wrapper. `onSurfaceTextureDestroyed`
 * returns false while the decoder may still hold the handle; the texture is
 * released only after both the framework destruction and the decoder release
 * are known. Detach never blocks the UI thread. The decoder's own shutdown
 * belongs to the session owner, not this view.
 */
internal class MirrorSurfaceController(
  private val host: ViewGroup,
  sink: MirrorSurfaceSink<Surface>,
  ledger: MirrorAttachmentLedger,
  onBorrowChanged: (Any, Boolean) -> Unit,
  canBorrow: () -> Boolean,
  /** The hold's deadline passed: its frame is hidden and the hold is over. */
  private val onHoldExpired: () -> Unit = {},
  /** A new buffer drew over the held one: the hold is over, its pixels stay. */
  private val onHoldDrawn: () -> Unit = {},
) : TextureView.SurfaceTextureListener {
  private class Record(
    val surface: Surface,
    val texture: SurfaceTexture,
    var surfaceReleased: Boolean = false,
    var retained: Boolean = false,
  )

  private val texture = TextureView(host.context).apply {
    // Fit exposes the stage background outside the transformed picture.
    isOpaque = false
  }
  private val records = IdentityHashMap<SurfaceTexture, Record>()
  private var stopped = false
  /** Reused per sample; TextureView copies it into its own matrix on set. */
  private val matrix = Matrix()
  private val transformTarget = object : MirrorTransformTarget {
    override fun draw(transform: MirrorSurfaceTransform) {
      if (transform.valid) {
        matrix.setScale(transform.scaleX, transform.scaleY, transform.centerX, transform.centerY)
        matrix.postTranslate(transform.translateX, transform.translateY)
      } else {
        matrix.reset()
      }
      texture.setTransform(matrix)
    }

    override fun invalidate() {
      texture.invalidate()
    }
  }
  private val transformDriver = MirrorTransformDriver(transformTarget)
  private var highRefresh = false
  /** The armed deadline of the one held frame, if any. */
  private var holdRunnable: Runnable? = null

  private val lifecycle = MirrorSurfaceLifecycle(
    sink = sink,
    ledger = ledger,
    releaseSurface = { surface ->
      recordFor(surface)?.surfaceReleased = true
      surface.release()
    },
    releaseTexture = { surface -> releaseTextureFor(surface) },
    onRetained = { token, surface ->
      recordFor(surface)?.let { record ->
        record.retained = true
        ledger.retain(token, record)
      }
    },
    onBorrowChanged = onBorrowChanged,
    canBorrow = { !stopped && canBorrow() },
  )

  fun start() {
    texture.alpha = 0f
    texture.surfaceTextureListener = this
    // A rendering surface, not a control: touches stay with the Mirror view,
    // and it adds nothing for a screen reader.
    texture.isClickable = false
    texture.isFocusable = false
    texture.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    if (texture.parent == null) {
      host.addView(texture, 0, ViewGroup.LayoutParams(
        ViewGroup.LayoutParams.MATCH_PARENT,
        ViewGroup.LayoutParams.MATCH_PARENT,
      ))
    }
  }

  // No share methods here: the grant bridge owns decoder shares. A second
  // share owner in the view would compete with it on the same decoder.

  fun stop() {
    stopped = true
    showPicture(false)
    host.removeView(texture)
  }

  /**
   * Keeps the last drawn buffer on screen, dimmed and never interactive, for
   * at most [remainingMs]: the first buffer drawn over it ends the hold with
   * full opacity, and the opening's own deadline hides it if none arrives.
   * This view is the one place the held pixels already are; nothing is
   * copied or written.
   */
  fun holdPicture(remainingMs: Long) {
    if (stopped) return
    cancelHold()
    texture.alpha = HOLD_ALPHA
    val runnable = Runnable {
      holdRunnable = null
      if (!stopped) texture.alpha = 0f
      // The hold's own state must end with its frame: a stale isHolding
      // would outlive the armed deadline and trip a later change.
      onHoldExpired()
    }
    holdRunnable = runnable
    texture.postDelayed(runnable, remainingMs.coerceAtLeast(0))
  }

  fun showPicture(show: Boolean) {
    cancelHold()
    texture.alpha = if (show && !stopped) 1f else 0f
  }

  /**
   * The drawn picture for Select text, at this view's size: the same pixels
   * the person sees, copied once into a bitmap that the caller owns. Null
   * before the first frame; nothing is kept here.
   */
  fun capturePicture(): Bitmap? {
    if (stopped || !texture.isAvailable) return null
    if (texture.width <= 0 || texture.height <= 0) return null
    return texture.getBitmap(texture.width, texture.height)
  }

  private fun cancelHold() {
    holdRunnable?.let { texture.removeCallbacks(it) }
    holdRunnable = null
  }

  /**
   * Applies the view's zoom and pan to the picture, reusing the same geometry
   * the touch model uses. No-op without a bound picture, and no second draw
   * or invalidate when the sample repeats the transform already shown.
   */
  fun applyTransform(
    pane: MirrorGeometry.Size,
    picture: MirrorGeometry.Size?,
    zoom: Double,
    pan: MirrorGeometry.Point,
    density: Float,
  ) {
    transformDriver.apply(pane, picture, zoom, pan.x, pan.y, density)
  }

  /**
   * While a zoom or pan is being drawn, ask the compositor for the panel's
   * highest refresh rate; drop the request when the stroke ends. This is a
   * local display hint only: the Mac's stream rate and the kind 9 viewport
   * are untouched. View.setRequestedFrameRate is API 35, so older systems
   * keep their default vote.
   */
  fun requestHighRefresh(active: Boolean) {
    if (active == highRefresh) return
    highRefresh = active
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.VANILLA_ICE_CREAM) return
    texture.setRequestedFrameRate(
      if (active) {
        View.REQUESTED_FRAME_RATE_CATEGORY_HIGH
      } else {
        View.REQUESTED_FRAME_RATE_CATEGORY_DEFAULT
      },
    )
  }

  private fun recordFor(surface: Surface): Record? = records.values.firstOrNull { it.surface === surface }

  private fun releaseTextureFor(surface: Surface) {
    val record = recordFor(surface) ?: return
    records.remove(record.texture)
    record.texture.release()
  }

  override fun onSurfaceTextureAvailable(surfaceTexture: SurfaceTexture, width: Int, height: Int) {
    // Duplicate availability for the same handle reuses the one wrapper.
    if (stopped || records.containsKey(surfaceTexture)) return
    if (Build.VERSION.SDK_INT >= 26 && surfaceTexture.isReleased) return
    val surface = Surface(surfaceTexture)
    records[surfaceTexture] = Record(surface, surfaceTexture)
    lifecycle.onSurfaceAvailable(surface)
  }

  override fun onSurfaceTextureSizeChanged(surfaceTexture: SurfaceTexture, width: Int, height: Int) = Unit

  override fun onSurfaceTextureDestroyed(surfaceTexture: SurfaceTexture): Boolean {
    val record = records[surfaceTexture] ?: return true
    if (record.retained) return false
    return when (lifecycle.onSurfaceDestroyed(record.surface)) {
      MirrorSurfaceLifecycle.Destroyed.RELEASE_TEXTURE -> {
        if (!record.surfaceReleased) {
          record.surfaceReleased = true
          record.surface.release()
        }
        records.remove(surfaceTexture)
        true
      }
      // The decoder may still own the texture; release needs its fence.
      MirrorSurfaceLifecycle.Destroyed.KEPT_PENDING,
      MirrorSurfaceLifecycle.Destroyed.KEPT_UNRESOLVED,
      -> false
    }
  }

  override fun onSurfaceTextureUpdated(surfaceTexture: SurfaceTexture) {
    // A new buffer replaced the held one. After a grant replacement every
    // buffer belongs to the new picture, and showing it dimmed or in the old
    // transform is worse than ending the hold now: the size notice that
    // follows corrects the transform in its own turn.
    if (holdRunnable == null) return
    cancelHold()
    if (!stopped) texture.alpha = 1f
    onHoldDrawn()
  }

  private companion object {
    /** Dim enough that an old picture cannot read as live, light enough to keep its shape. */
    const val HOLD_ALPHA = 0.45f
  }
}
