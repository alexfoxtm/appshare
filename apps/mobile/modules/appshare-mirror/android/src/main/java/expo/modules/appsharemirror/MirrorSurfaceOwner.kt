package expo.modules.appsharemirror

import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Matrix
import android.graphics.SurfaceTexture
import android.os.Build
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
 * Session-owned record of Surface attachments across view and controller
 * replacement. A controller registers its attachment token before borrowing;
 * when the decoder supersedes that attachment (a newer view attached), the
 * release outcome is kept here until the displaced owner takes it. A replaced
 * view therefore never lacks a completion, and a stale controller never sees a
 * newer attachment's outcome. The decoder, not a collectable view, is the
 * record's owner.
 */
class MirrorAttachmentLedger {
  private class Record {
    var outcome: Boolean? = null
    var waiter: ((Boolean) -> Unit)? = null
  }

  private val records = LinkedHashMap<Any, Record>()

  /** Registers [onOutcome]; an outcome already known is delivered at once. */
  @Synchronized
  fun register(token: Any, onOutcome: (Boolean) -> Unit) {
    val record = records.getOrPut(token) { Record() }
    val known = record.outcome
    if (known != null) {
      record.outcome = null
      onOutcome(known)
    } else {
      record.waiter = onOutcome
    }
  }

  /** The decoder finished a release for [token]: deliver it or keep it. */
  @Synchronized
  fun released(token: Any, success: Boolean) {
    val record = records[token] ?: return
    val waiter = record.waiter
    if (waiter != null) {
      record.waiter = null
      waiter(success)
    } else {
      record.outcome = success
    }
  }

  /** The owner is done with this attachment; a later outcome is dropped. */
  @Synchronized
  fun retire(token: Any) {
    records.remove(token)
  }

  @Synchronized
  fun pending(token: Any): Boolean = records.containsKey(token)

  companion object {
    /**
     * The one Mirror session in this process owns this ledger. Views and the
     * decoder share it so a replacement notification outlives any controller.
     */
    val shared = MirrorAttachmentLedger()
  }
}

/**
 * Owns one Surface attachment and its share tokens without ever waiting on
 * the UI thread for a codec release.
 *
 * Decoder release and framework destruction are independent facts per exact
 * texture. The Surface is released when the decoder proves it is done; the
 * framework handle is released by the caller when it is still the framework's,
 * or by [releaseTexture] only after both facts hold. A duplicate availability
 * for the same handle is a no-op. A queued replacement that is destroyed is
 * cancelled and released. A failed release marks that attachment lost and
 * lets the next one proceed; a superseded attachment is resolved by the
 * session-owned [MirrorAttachmentLedger].
 *
 * Every call runs on the main thread, and completions are posted back there.
 */
internal class MirrorSurfaceLifecycle<S>(
  private val sink: MirrorSurfaceSink<S>,
  private val ledger: MirrorAttachmentLedger,
  private val releaseSurface: (S) -> Unit,
  private val releaseTexture: (S) -> Unit,
  private val post: (Runnable) -> Unit,
  private val onTerminal: (Boolean) -> Unit = {},
) {
  enum class Destroyed {
    /** The framework still owns the handle and may release it now. */
    RELEASE_TEXTURE,

    /** The handle was released here; the framework must not release it. */
    RELEASED,

    /** A detach is queued; the handle is released from its completion. */
    KEPT_PENDING,

    /** The sink refused a release; keep the handle, no callback comes. */
    KEPT_UNRESOLVED,
  }

  private class Asset<S>(
    val token: Any,
    val surface: S,
    var borrowed: Boolean = false,
    var destroyed: Boolean = false,
    var surfaceReleased: Boolean = false,
    var decoderOutcome: Boolean? = null,
  )

  private var share: Any? = null
  private var current: Asset<S>? = null
  private var waiting: Asset<S>? = null
  private var detaching = false
  private var detachToken: Any? = null

  /** Attachments whose decoder release is unresolved; their handles stay alive. */
  private val lost = LinkedHashMap<Any, Asset<S>>()

  private var shutdownRequested = false
  private var shutdownStarted = false
  private var shutdownPending = false
  private var finished = false
  private var terminal: Boolean? = null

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
   * A Surface is available. Returns true when the decoder borrowed it. The
   * same handle twice is a no-op; a new handle while one is live or detaching
   * is queued, never attached over it and never released by a duplicate path.
   */
  fun onSurfaceAvailable(surface: S): Boolean {
    if (finished) return false
    val live = current
    if (live?.surface === surface || waiting?.surface === surface) return false
    val asset = Asset(Any(), surface)
    if (live != null && !live.borrowed) {
      // A phantom borrow: the decoder refused it and holds nothing. Drop it
      // and let the real handle take its place.
      releaseSurfaceOnce(live)
      current = asset
      return bind(asset)
    }
    if (live != null) {
      if (!detaching) startDetach(live)
      waiting?.let { superseded ->
        // Never borrowed, and no longer the newest available handle.
        releaseSurfaceOnce(superseded)
      }
      waiting = asset
      return false
    }
    current = asset
    return bind(asset)
  }

  private fun bind(asset: Asset<S>): Boolean {
    ledger.register(asset.token) { released ->
      post { finishSuperseded(asset.token, released) }
    }
    asset.borrowed = sink.attachSurface(asset.token, asset.surface)
    if (!asset.borrowed) {
      // No borrow means no completion is owed for this token.
      ledger.retire(asset.token)
    }
    return asset.borrowed
  }

  /**
   * The caller's Surface handle is going away. Returns what the caller may do
   * with it. Never blocks.
   */
  fun onSurfaceDestroyed(surface: S): Destroyed {
    val queued = waiting
    if (queued != null && queued.surface === surface) {
      waiting = null
      releaseSurfaceOnce(queued)
      return Destroyed.RELEASE_TEXTURE
    }
    val asset = when {
      current?.surface === surface -> current
      else -> lost.values.firstOrNull { it.surface === surface }
    } ?: return Destroyed.RELEASE_TEXTURE
    asset.destroyed = true
    val outcome = asset.decoderOutcome
    if (outcome != null) {
      return if (outcome) {
        releaseSurfaceOnce(asset)
        releaseTexture(asset.surface)
        Destroyed.RELEASED
      } else {
        Destroyed.KEPT_UNRESOLVED
      }
    }
    if (!asset.borrowed) {
      releaseSurfaceOnce(asset)
      return Destroyed.RELEASE_TEXTURE
    }
    if (detaching && detachToken === asset.token) return Destroyed.KEPT_PENDING
    if (shutdownStarted) {
      return if (shutdownPending) Destroyed.KEPT_PENDING else Destroyed.KEPT_UNRESOLVED
    }
    startDetach(asset)
    return if (detaching) Destroyed.KEPT_PENDING else Destroyed.KEPT_UNRESOLVED
  }

  private fun startDetach(asset: Asset<S>) {
    detaching = true
    detachToken = asset.token
    val scheduled = sink.detachSurface(asset.token) { released ->
      post { finishDetach(asset.token, released) }
    }
    if (!scheduled) {
      detaching = false
      detachToken = null
    }
  }

  private fun finishDetach(token: Any, released: Boolean) {
    val asset = current?.takeIf { it.token === token } ?: lost[token] ?: return
    if (detaching && detachToken === token) {
      detaching = false
      detachToken = null
    }
    resolve(asset, released)
    ledger.retire(token)
    advance()
    if (shutdownRequested) shutdownNow()
  }

  /** The decoder superseded this attachment: its release outcome arrived here. */
  private fun finishSuperseded(token: Any, released: Boolean) {
    val asset = current?.takeIf { it.token === token } ?: lost[token]
    if (asset == null) {
      ledger.retire(token)
      return
    }
    if (detaching && detachToken === token) {
      detaching = false
      detachToken = null
    }
    resolve(asset, released)
    ledger.retire(token)
    advance()
    if (shutdownRequested) shutdownNow()
  }

  /** One attachment's decoder outcome: free only on proof, keep otherwise. */
  private fun resolve(asset: Asset<S>, released: Boolean) {
    asset.decoderOutcome = released
    if (released) {
      releaseSurfaceOnce(asset)
      if (asset.destroyed) releaseTexture(asset.surface)
    } else {
      // Lost, not freed: the decoder keeps the codec and Surface.
      lost[asset.token] = asset
    }
    if (current === asset) current = null
  }

  private fun advance() {
    if (shutdownRequested) return
    val queued = waiting ?: return
    waiting = null
    onSurfaceAvailable(queued.surface)
  }

  private fun releaseSurfaceOnce(asset: Asset<S>) {
    if (asset.surfaceReleased) return
    asset.surfaceReleased = true
    releaseSurface(asset.surface)
  }

  /**
   * Ends this owner exactly once. It is the session owner's call, never a
   * view teardown: the controller does not expose it. A decoder-wide failure
   * is reported to [onTerminal] and keeps the handle.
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
    // Always ask for the completion, even with no local borrower: the decoder
    // knows whether an earlier attachment is unresolved, and that is the
    // terminal result. The old path discarded it and assumed true.
    val scheduled = sink.shutdown { released ->
      post { finishShutdown(released) }
    }
    shutdownPending = scheduled
    if (!scheduled) {
      finished = true
      terminal = false
      onTerminal(false)
    }
  }

  private fun finishShutdown(released: Boolean) {
    if (finished) return
    finished = true
    shutdownPending = false
    terminal = released
    val asset = current
    if (released && asset != null) {
      releaseSurfaceOnce(asset)
      if (asset.destroyed) releaseTexture(asset.surface)
      current = null
    }
    // A queued handle was never borrowed: its Surface can go, its texture
    // stays with the framework.
    waiting?.let { queued ->
      releaseSurfaceOnce(queued)
      waiting = null
    }
    onTerminal(released)
  }

  /** Test/diagnostic: the last decoder-wide terminal outcome, if any. */
  fun terminalResult(): Boolean? = terminal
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
  private val main: Handler,
  sink: MirrorSurfaceSink<Surface>,
  ledger: MirrorAttachmentLedger = MirrorAttachmentLedger.shared,
) : TextureView.SurfaceTextureListener {
  private class Record(
    val surface: Surface,
    val texture: SurfaceTexture,
    var surfaceReleased: Boolean = false,
  )

  private val texture = TextureView(host.context)
  private val records = IdentityHashMap<SurfaceTexture, Record>()

  private val lifecycle = MirrorSurfaceLifecycle(
    sink = sink,
    ledger = ledger,
    releaseSurface = { surface ->
      recordFor(surface)?.surfaceReleased = true
      surface.release()
    },
    releaseTexture = { surface -> releaseTextureFor(surface) },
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

  // No share methods here: the grant bridge owns decoder shares. A second
  // share owner in the view would compete with it on the same decoder.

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

  private fun recordFor(surface: Surface): Record? = records.values.firstOrNull { it.surface === surface }

  private fun releaseTextureFor(surface: Surface) {
    val record = recordFor(surface) ?: return
    records.remove(record.texture)
    record.texture.release()
  }

  override fun onSurfaceTextureAvailable(surfaceTexture: SurfaceTexture, width: Int, height: Int) {
    // Duplicate availability for the same handle reuses the one wrapper.
    if (records.containsKey(surfaceTexture)) return
    if (Build.VERSION.SDK_INT >= 26 && surfaceTexture.isReleased) return
    val surface = Surface(surfaceTexture)
    records[surfaceTexture] = Record(surface, surfaceTexture)
    lifecycle.onSurfaceAvailable(surface)
  }

  override fun onSurfaceTextureSizeChanged(surfaceTexture: SurfaceTexture, width: Int, height: Int) = Unit

  override fun onSurfaceTextureDestroyed(surfaceTexture: SurfaceTexture): Boolean {
    val record = records[surfaceTexture] ?: return true
    return when (lifecycle.onSurfaceDestroyed(record.surface)) {
      MirrorSurfaceLifecycle.Destroyed.RELEASE_TEXTURE -> {
        if (!record.surfaceReleased) {
          record.surfaceReleased = true
          record.surface.release()
        }
        records.remove(surfaceTexture)
        true
      }
      // Released already by the lifecycle, or still owned; the framework must
      // not release the texture.
      MirrorSurfaceLifecycle.Destroyed.RELEASED,
      MirrorSurfaceLifecycle.Destroyed.KEPT_PENDING,
      MirrorSurfaceLifecycle.Destroyed.KEPT_UNRESOLVED,
      -> false
    }
  }

  override fun onSurfaceTextureUpdated(surfaceTexture: SurfaceTexture) = Unit
}
