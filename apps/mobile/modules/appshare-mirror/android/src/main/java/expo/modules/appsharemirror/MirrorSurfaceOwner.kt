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
 * - [onSurfaceDestroyed] only asks the decoder to detach. The Surface is
 *   released from the posted completion (or immediately when nothing was
 *   ever borrowed), never synchronously.
 * - A completion that arrives after its attachment was replaced releases
 *   nothing it does not own.
 * - A refused detach promises no completion: the handle is kept, as the
 *   decoder contract says.
 * - [shutdown] runs once; a detach already in flight finishes first.
 */
internal class MirrorSurfaceLifecycle<S>(
  private val sink: MirrorSurfaceSink<S>,
  private val releaseSurface: (S) -> Unit,
  private val post: (Runnable) -> Unit,
) {
  enum class Destroyed {
    /** Nothing is borrowed: the caller may release its handle now. */
    RELEASE_NOW,

    /** A detach is queued; the handle is released from its completion. */
    KEPT_PENDING,

    /** The sink refused to schedule a release; keep the handle, no callback comes. */
    KEPT_UNRESOLVED,
  }

  private class Borrowed<S>(val token: Any, val surface: S)

  private var share: Any? = null
  private var borrowed: Borrowed<S>? = null
  private var detaching = false
  private var nextSurface: S? = null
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
   * that arrives while an old one is still detaching waits for that
   * completion instead of being attached over it.
   */
  fun onSurfaceAvailable(surface: S): Boolean {
    if (finished) {
      releaseSurface(surface)
      return false
    }
    if (borrowed != null) {
      if (detaching) {
        nextSurface?.let(releaseSurface)
        nextSurface = surface
      } else {
        // A live attachment already owns a Surface: this handle is a duplicate.
        releaseSurface(surface)
      }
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
   * with it: release it now only for [Destroyed.RELEASE_NOW]. Never blocks.
   */
  fun onSurfaceDestroyed(): Destroyed {
    val current = borrowed ?: return Destroyed.RELEASE_NOW
    if (detaching) return Destroyed.KEPT_PENDING
    if (shutdownStarted) {
      // The shutdown completion owns the release, when one was promised.
      return if (shutdownPending) Destroyed.KEPT_PENDING else Destroyed.KEPT_UNRESOLVED
    }
    detaching = true
    val token = current.token
    val scheduled = sink.detachSurface(token) { released ->
      post { finishDetach(token, released) }
    }
    if (!scheduled) {
      detaching = false
      return Destroyed.KEPT_UNRESOLVED
    }
    return Destroyed.KEPT_PENDING
  }

  private fun finishDetach(token: Any, released: Boolean) {
    val current = borrowed
    if (current == null || current.token !== token) {
      // A completion for an attachment this owner already replaced: it owns
      // nothing here, so it releases nothing.
      return
    }
    detaching = false
    if (released) {
      borrowed = null
      releaseSurface(current.surface)
    }
    val queued = nextSurface
    nextSurface = null
    if (queued != null) {
      when {
        released && !shutdownRequested -> onSurfaceAvailable(queued)
        released -> releaseSurface(queued)
        // The old Surface may still be held by the codec. Never hand the
        // view a released texture: keep the live handle for a later fence.
        else -> nextSurface = queued
      }
    }
    if (shutdownRequested) shutdownNow()
  }

  /**
   * Ends this owner exactly once. An in-flight detach finishes first so the
   * decoder is never released twice or out of order.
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
    nextSurface?.let(releaseSurface)
    nextSurface = null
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

  override fun onSurfaceTextureDestroyed(surfaceTexture: SurfaceTexture): Boolean =
    when (lifecycle.onSurfaceDestroyed()) {
      // Nothing was borrowed and nothing was released here: the framework may
      // release the texture.
      MirrorSurfaceLifecycle.Destroyed.RELEASE_NOW -> true
      // This class owns the texture until the decoder's completion.
      MirrorSurfaceLifecycle.Destroyed.KEPT_PENDING,
      MirrorSurfaceLifecycle.Destroyed.KEPT_UNRESOLVED,
      -> false
    }

  override fun onSurfaceTextureUpdated(surfaceTexture: SurfaceTexture) = Unit
}
