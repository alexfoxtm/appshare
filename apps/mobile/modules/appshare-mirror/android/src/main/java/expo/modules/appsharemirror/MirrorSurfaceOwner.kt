package expo.modules.appsharemirror

import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Matrix
import android.graphics.SurfaceTexture
import android.os.Handler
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
interface MirrorSurfaceSink<S> {
  /** Starts one share; the token is stable until the matching [endShare]. */
  fun beginShare(share: Any)

  /** Ends [share] if it is still current. */
  fun endShare(share: Any): Boolean

  /** Binds [surface] to the stable [attachment] token. */
  fun attachSurface(attachment: Any, surface: S): Boolean

  /**
   * Unbinds the Surface attached by [attachment]. [onDetached] runs once the
   * decoder has finished with it, with true only when release succeeded.
   * False means nothing was scheduled and no completion will run.
   */
  fun detachSurface(attachment: Any, onDetached: ((Boolean) -> Unit)? = null): Boolean

  /** Ends the decoder; [onReleased] runs once with the release outcome. */
  fun shutdown(onReleased: ((Boolean) -> Unit)? = null): Boolean
}

/**
 * Owns one Surface attachment and its share tokens without ever waiting on
 * the UI thread for a codec release.
 *
 * - A fresh attachment token is used for every attach of this owner, and a
 *   fresh share token for every [beginShare]: a late [endShare] or detach
 *   from an old token can never clear a replacement.
 * - Destruction identifies the exact Surface handle. If it is the queued,
 *   never-borrowed replacement, it is cancelled and released at once; if it
 *   is the borrowed one, only a detach is requested.
 * - The Surface is released from the posted completion (or immediately when
 *   nothing was ever borrowed), never synchronously.
 * - A completion that arrives after its attachment was replaced releases
 *   nothing it does not own.
 * - A refused detach promises no completion: the handle is kept.
 * - A failed release marks that attachment lost and lets the next one
 *   proceed, so liveness does not depend on a vendor codec ever releasing.
 *   The lost handle is kept here and in the decoder's release record.
 * - [shutdown] runs once and belongs to the session owner; the view
 *   controller never exposes it.
 *
 * Every call runs on the main thread, and completions are posted back there.
 */
internal class MirrorSurfaceLifecycle<S>(
  private val sink: MirrorSurfaceSink<S>,
  private val releaseSurface: (S) -> Unit,
  private val post: (Runnable) -> Unit,
) {
  enum class Destroyed {
    /** Nothing of this owner is borrowed: the caller may release its handle now. */
    RELEASE_NOW,

    /** A detach is queued; the handle is released from its completion. */
    KEPT_PENDING,

    /** The sink refused to schedule a release; keep the handle, no callback comes. */
    KEPT_UNRESOLVED,

    /** This was an unborrowed queued replacement: it is released already. */
    RELEASED,
  }

  private class Borrowed<S>(val token: Any, val surface: S)

  private var share: Any? = null
  private var borrowed: Borrowed<S>? = null
  private var detaching = false
  private var detachToken: Any? = null
  private var nextSurface: S? = null

  /** Attachments whose release is unresolved; their handles stay alive. */
  private val lost = LinkedHashMap<Any, S>()

  private var shutdownRequested = false
  private var shutdownStarted = false
  private var shutdownPending = false
  private var finished = false

  /** Starts a share and returns its stable token. */
  fun beginShare(): Any {
    val token = Any()
    share?.let { sink.endShare(it) }
    share = token
    sink.beginShare(token)
    return token
  }

  /** Ends exactly [token]; a late old end does nothing. */
  fun endShare(token: Any): Boolean {
    if (share !== token) return false
    share = null
    return sink.endShare(token)
  }

  /**
   * A Surface is available. Returns true when the decoder bound it. A Surface
   * that arrives while an old one is still live or detaching is queued: the
   * live handle is detached first and the new one is never released while it
   * is the current available texture.
   */
  fun onSurfaceAvailable(surface: S): Boolean {
    if (finished) {
      // Nothing will ever attach again; the handle is the caller's to keep.
      return false
    }
    if (borrowed != null) {
      if (!detaching) startDetach()
      // The newest available texture wins; an older queued one is superseded.
      nextSurface?.let { if (it !== surface) releaseSurface(it) }
      nextSurface = surface
      return false
    }
    val token = Any()
    borrowed = Borrowed(token, surface)
    // Even a false return means this exact token and Surface are already bound;
    // either way the decoder owns the Surface until detach.
    return sink.attachSurface(token, surface)
  }

  /**
   * The caller's Surface handle is going away. Returns what the caller may do
   * with it. Never blocks.
   */
  fun onSurfaceDestroyed(surface: S): Destroyed {
    // A queued replacement has never been borrowed by the codec: cancel and
    // release exactly it, not whichever handle happens to be borrowed.
    if (nextSurface === surface) {
      nextSurface = null
      releaseSurface(surface)
      return Destroyed.RELEASED
    }
    val current = borrowed
    if (current != null && current.surface === surface) {
      if (detaching) return Destroyed.KEPT_PENDING
      if (shutdownStarted) {
        return if (shutdownPending) Destroyed.KEPT_PENDING else Destroyed.KEPT_UNRESOLVED
      }
      startDetach()
      return if (detaching) Destroyed.KEPT_PENDING else Destroyed.KEPT_UNRESOLVED
    }
    if (lost.values.any { it === surface }) {
      // An unresolved codec may still hold it; never release it here.
      return Destroyed.KEPT_UNRESOLVED
    }
    return Destroyed.RELEASE_NOW
  }

  private fun startDetach() {
    val current = borrowed ?: return
    val token = current.token
    detaching = true
    detachToken = token
    val scheduled = sink.detachSurface(token) { released ->
      post { finishDetach(token, released) }
    }
    if (!scheduled) {
      detaching = false
      detachToken = null
    }
  }

  private fun finishDetach(token: Any, released: Boolean) {
    if (detaching && detachToken === token) {
      detaching = false
      detachToken = null
      val current = borrowed
      if (current != null && current.token === token) {
        if (released) {
          borrowed = null
          releaseSurface(current.surface)
        } else {
          // Lost, not freed: the decoder keeps the codec and Surface. Let the
          // next attachment proceed instead of parking it forever.
          borrowed = null
          lost[token] = current.surface
        }
      }
    } else if (lost.containsKey(token)) {
      // A late completion for a lost attachment: only a proven success frees.
      if (released) releaseSurface(lost.remove(token)!!)
      return
    } else {
      return
    }
    val queued = nextSurface
    nextSurface = null
    if (queued != null) {
      if (shutdownRequested) {
        // Keep the live texture; its own destroy callback will release it.
        nextSurface = queued
      } else {
        onSurfaceAvailable(queued)
      }
    }
    if (shutdownRequested) shutdownNow()
  }

  /**
   * Ends this owner exactly once. It is the session owner's call, never a
   * view teardown: the controller does not expose it. An in-flight detach
   * finishes first, and a decoder-wide failure is reported as failure.
   */
  fun shutdown() {
    shutdownRequested = true
    share?.let { sink.endShare(it) }
    share = null
    if (!detaching) shutdownNow()
  }

  private fun shutdownNow() {
    if (shutdownStarted) return
    shutdownStarted = true
    if (borrowed == null) {
      sink.shutdown(null)
      finished = true
      return
    }
    val scheduled = sink.shutdown { released ->
      post { finishShutdown(released) }
    }
    shutdownPending = scheduled
    if (!scheduled) {
      // No completion is promised: keep the Surface handle.
      finished = true
    }
  }

  private fun finishShutdown(released: Boolean) {
    if (finished) return
    finished = true
    shutdownPending = false
    val current = borrowed
    if (released && current != null) {
      borrowed = null
      releaseSurface(current.surface)
    }
  }
}

/**
 * The view side of the Surface owner: one match-parent [TextureView] behind the
 * existing Mirror content, driven only when [MirrorLiveActivation] is on.
 *
 * The TextureView's SurfaceTexture is owned by this class, never by the
 * framework: [onSurfaceTextureDestroyed] returns false and the handle is
 * released only after the decoder's detach completion says it finished with
 * it. Detach never blocks the UI thread. The decoder's own shutdown belongs
 * to the session owner, not this view.
 */
internal class MirrorSurfaceController(
  private val host: ViewGroup,
  private val main: Handler,
  sink: MirrorSurfaceSink<Surface>,
) : TextureView.SurfaceTextureListener {
  private val texture = TextureView(host.context)

  /** Surface handle to the TextureView texture it came from, for release. */
  private val textures = IdentityHashMap<Surface, SurfaceTexture>()

  private val lifecycle = MirrorSurfaceLifecycle(
    sink = sink,
    releaseSurface = { surface ->
      surface.release()
      textures.remove(surface)?.release()
    },
    post = { main.post(it) },
  )

  fun start() {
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

  fun beginShare(): Any = lifecycle.beginShare()

  fun endShare(token: Any): Boolean = lifecycle.endShare(token)

  /**
   * Applies the view's zoom and pan to the picture, reusing the same geometry
   * the touch model uses. No-op without a bound picture.
   */
  fun applyTransform(
    pane: MirrorGeometry.Size,
    picture: MirrorGeometry.Size?,
    zoom: Double,
    pan: MirrorGeometry.Point,
    density: Float,
  ) {
    if (picture == null || !MirrorGeometry.isDrawable(pane, picture) ||
      texture.width == 0 || texture.height == 0
    ) {
      texture.setTransform(Matrix())
      return
    }
    val fitted = MirrorGeometry.fittedSize(pane, picture)
    // TextureView stretches the picture to the view by default; scale that
    // default by the drawn size in dp over the pane.
    val scaleX = (fitted.width * zoom / pane.width).toFloat()
    val scaleY = (fitted.height * zoom / pane.height).toFloat()
    val matrix = Matrix()
    matrix.setScale(scaleX, scaleY, texture.width / 2f, texture.height / 2f)
    matrix.postTranslate((pan.x * density).toFloat(), (pan.y * density).toFloat())
    texture.setTransform(matrix)
  }

  override fun onSurfaceTextureAvailable(surfaceTexture: SurfaceTexture, width: Int, height: Int) {
    val surface = Surface(surfaceTexture)
    textures[surface] = surfaceTexture
    lifecycle.onSurfaceAvailable(surface)
  }

  override fun onSurfaceTextureSizeChanged(surfaceTexture: SurfaceTexture, width: Int, height: Int) = Unit

  override fun onSurfaceTextureDestroyed(surfaceTexture: SurfaceTexture): Boolean {
    // Android hands back the exact texture being destroyed. Find the Surface
    // this owner made from it; a texture we never wrapped is the framework's.
    val surface = textures.entries.firstOrNull { it.value === surfaceTexture }?.key
      ?: return true
    return when (lifecycle.onSurfaceDestroyed(surface)) {
      MirrorSurfaceLifecycle.Destroyed.RELEASE_NOW -> {
        // Nothing borrowed it: release only our Surface, the framework
        // releases the texture it still owns.
        textures.remove(surface)
        surface.release()
        true
      }
      // Released already by the lifecycle, or still owned; either way the
      // framework must not release the texture.
      MirrorSurfaceLifecycle.Destroyed.RELEASED,
      MirrorSurfaceLifecycle.Destroyed.KEPT_PENDING,
      MirrorSurfaceLifecycle.Destroyed.KEPT_UNRESOLVED,
      -> false
    }
  }

  override fun onSurfaceTextureUpdated(surfaceTexture: SurfaceTexture) = Unit
}
