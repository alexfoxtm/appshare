package expo.modules.appsharemirror

import java.io.File
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Delay
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.InternalCoroutinesApi
import kotlinx.coroutines.MainCoroutineDispatcher
import kotlinx.coroutines.async
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.coroutines.CoroutineContext

/**
 * The display-refresh / power-save preference: what the view sends, what the
 * pending share does with it, and what the first frame corrects.
 *
 * The view is an ExpoView and cannot run on a plain JVM, so its wiring is
 * checked on the source (as MirrorSamplePathSourceTest does); the wire and
 * session rules run for real.
 */
@OptIn(ExperimentalCoroutinesApi::class, InternalCoroutinesApi::class)
class RefreshPreferenceFirstFrameTest {
  private val androidView = "android/src/main/java/expo/modules/appsharemirror/AppShareMirrorView.kt"

  private fun moduleRoot(): File {
    System.getProperty("mirror.module.root")?.let { return File(it).absoluteFile }
    System.getenv("MIRROR_MODULE_ROOT")?.let { return File(it).absoluteFile }
    var dir: File? = File(System.getProperty("user.dir")).absoluteFile
    while (dir != null) {
      if (File(dir, androidView).isFile) return dir
      if (File(dir, "apps/mobile/modules/appshare-mirror/$androidView").isFile) {
        return File(dir, "apps/mobile/modules/appshare-mirror")
      }
      if (File(dir, "src/main/java/expo/modules/appsharemirror/AppShareMirrorView.kt").isFile) {
        return dir.parentFile
      }
      dir = dir.parentFile
    }
    throw AssertionError(
      "appshare-mirror module not found from ${System.getProperty("user.dir")}; " +
        "pass -Dmirror.module.root=<.../modules/appshare-mirror>",
    )
  }

  private fun source(relative: String): String = File(moduleRoot(), relative).readText()

  /** The body of the first declaration containing [signature], brace-matched. */
  private fun body(source: String, signature: String): String {
    val start = source.indexOf(signature)
    assertTrue("missing declaration: $signature", start >= 0)
    val open = source.indexOf('{', start)
    assertTrue("missing body: $signature", open >= 0)
    var depth = 0
    for (index in open until source.length) {
      when (source[index]) {
        '{' -> depth += 1
        '}' -> {
          depth -= 1
          if (depth == 0) return source.substring(open + 1, index)
        }
      }
    }
    throw AssertionError("unbalanced body: $signature")
  }

  // ---- Wire: the viewport and the initial share request -------------------

  @Test
  fun onlyKnownStreamCapsTravelInTheViewport() {
    val pane = MirrorGeometry.Size(390.0, 844.0)
    for (edge in listOf(1280, 1920, 2560, 3840)) {
      assertEquals(edge, mirrorViewportMessage(pane, true, 60, edge)!!.maxStreamLongEdge)
    }
    // Zero is "no cap"; anything the host does not know is dropped, not sent.
    for (edge in listOf(0, -1280, 1279, 1281, 2559, 5000)) {
      assertNull(
        "maxStreamLongEdge=$edge must not reach the wire",
        mirrorViewportMessage(pane, true, 60, edge)!!.maxStreamLongEdge,
      )
    }
    // The rate keeps its own 24..120 clamp beside the cap.
    val high = mirrorViewportMessage(pane, true, 240, 3840)!!
    assertEquals(120, high.fps)
    assertEquals(3840, high.maxStreamLongEdge)
  }

  @Test
  fun theInitialShareCarriesTheFirstFramePreferences() {
    val generation = "11111111-1111-4111-8111-111111111111"
    val display = "22222222-2222-4222-8222-222222222222"
    val viewport = MirrorViewportMessage(
      width = 390.4, height = 844.0, localCursor = true, fps = 90, maxStreamLongEdge = 2560,
    )
    val request = MirrorViewerModeRequest(generation, "mirror", display, null)

    // Not an initial stream: the request stays exactly the old shape.
    val plain = JSONObject(String(request.payload()))
    assertFalse(plain.has("fps"))
    assertFalse(plain.has("maxStreamLongEdge"))
    assertFalse(plain.has("w"))

    val initial = JSONObject(String(request.payload(initialStream = true, viewport = viewport)))
    assertEquals(90, initial.getInt("fps"))
    assertEquals(2560, initial.getInt("maxStreamLongEdge"))
    // The pane size is only meaningful for the virtual display.
    assertFalse(initial.has("w"))
    assertFalse(initial.has("h"))

    // No viewport yet: the host's own defaults, never a missing field.
    val bare = JSONObject(String(request.payload(initialStream = true)))
    assertEquals(30, bare.getInt("fps"))
    assertEquals(1280, bare.getInt("maxStreamLongEdge"))

    // An unknown cap is omitted (JSONObject drops a null value), not "null".
    val unknown = JSONObject(
      String(
        request.payload(
          initialStream = true,
          viewport = viewport.copy(maxStreamLongEdge = null),
        ),
      ),
    )
    assertFalse(unknown.has("maxStreamLongEdge"))
    assertEquals(90, unknown.getInt("fps"))

    // Control asks carry no stream preferences; neither do window requests.
    val control = MirrorViewerModeRequest(generation, "mirror", display, true)
    assertFalse(JSONObject(String(control.payload(initialStream = true, viewport = viewport))).has("fps"))
    val window = MirrorViewerModeRequest(generation, "windows", null, null)
    assertFalse(JSONObject(String(window.payload(initialStream = true, viewport = viewport))).has("fps"))

    // The virtual display is the one place the pane size rides along.
    val virtual = MirrorViewerModeRequest(generation, "mirror", VIRTUAL_DISPLAY_ID, null)
    val sized = JSONObject(String(virtual.payload(initialStream = true, viewport = viewport)))
    assertEquals(390, sized.getInt("w"))
    assertEquals(844, sized.getInt("h"))
    val virtualBare = JSONObject(String(virtual.payload(initialStream = true)))
    assertFalse("a missing viewport cannot name a size", virtualBare.has("w"))
    assertFalse(virtualBare.has("h"))
  }

  // ---- Session: a pending share defers, the first frame corrects ---------

  @Test
  fun aRateChangedWhileTheShareIsPendingWaitsForTheFirstFrame() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      var now = 0L
      val rig = Rig(MirrorSession(UnavailableFrameDecoder(), { now }))
      val link = rig.connect()
      rig.mount("A")
      // The panel is 120 Hz and this device asks for all of it.
      rig.session.paneDidChange(size, fps = 120, localCursor = true, maxStreamLongEdge = 1920)
      link.list(offer(1, granted = false))
      val starting = async { rig.session.shareScreen(null) }
      runCurrent()
      // The request that starts the stream already carries the pane rate.
      assertEquals(120, link.selections.single().getInt("fps"))
      assertEquals(1920, link.selections.single().getInt("maxStreamLongEdge"))

      // Power save turns on while the share is pending: the view re-sends 60.
      rig.session.paneDidChange(size, fps = 60, localCursor = true, maxStreamLongEdge = 1920)
      runCurrent()
      // Then a person sets a manual limit of 45.
      rig.session.paneDidChange(size, fps = 45, localCursor = true, maxStreamLongEdge = 1920)
      runCurrent()
      // Neither change may write a viewport under a pending share.
      assertTrue("no viewport before the first frame", link.viewports.isEmpty())

      link.list(offer(2))
      val ingress = requireNotNull(rig.binding.pictureSink.capture(link.owner))
      val packet = MirrorLivePicture(ingress, MirrorInbound(link.owner, MirrorWireKind.FRAME, byteArrayOf(1), true))
      rig.binding.pictureSink.accept(packet)
      rig.sink.render(size)
      runCurrent()
      assertTrue(starting.isCompleted)

      // The first frame corrects the stream: the newest preference, not the
      // request's 120 and not the intermediate 60.
      val first = link.viewports.single()
      assertEquals(45, first.getInt("fps"))
      assertEquals(1920, first.getInt("maxStreamLongEdge"))
      assertEquals(ingress.grant.scope, first.getString("mirrorPictureScope"))
      assertEquals(size.width, first.getDouble("width"), 0.0)
      assertEquals(size.height, first.getDouble("height"), 0.0)

      // A later change is one more viewport; the same message is not resent.
      rig.session.paneDidChange(size, fps = 60, localCursor = true, maxStreamLongEdge = 1920)
      runCurrent()
      assertEquals(2, link.viewports.size)
      assertEquals(60, link.viewports.last().getInt("fps"))
      assertEquals(1920, link.viewports.last().getInt("maxStreamLongEdge"))
      rig.session.paneDidChange(size, fps = 60, localCursor = true, maxStreamLongEdge = 1920)
      runCurrent()
      assertEquals(2, link.viewports.size)
      assertEquals(1, link.writes.count { it == MirrorWireKind.VIEWER_MODE_REQUEST })
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun aNewPictureResendsTheViewportEvenWhenTheRateDidNotMove() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      var now = 0L
      val rig = Rig(MirrorSession(UnavailableFrameDecoder(), { now }))
      val link = rig.connect()
      rig.mount("A")
      rig.session.paneDidChange(size, fps = 60, localCursor = true, maxStreamLongEdge = 1920)
      link.list(offer(1, granted = false))
      val first = async { rig.session.shareScreen(null) }
      runCurrent()
      link.list(offer(2))
      val firstIngress = requireNotNull(rig.binding.pictureSink.capture(link.owner))
      rig.binding.pictureSink.accept(
        MirrorLivePicture(firstIngress, MirrorInbound(link.owner, MirrorWireKind.FRAME, byteArrayOf(1), true)),
      )
      rig.sink.render(size)
      runCurrent()
      first.await()
      assertEquals(1, link.viewports.size)
      val committed = link.viewports.single()

      // A second share to another display is pending while the first
      // viewport is still committed: the first frame of the new picture must
      // re-send it, scope included, even though the rate did not move.
      val second = async { rig.session.shareScreen(externalDisplay) }
      runCurrent()
      link.list(offer(3, external = true))
      val secondIngress = requireNotNull(rig.binding.pictureSink.capture(link.owner))
      rig.binding.pictureSink.accept(
        MirrorLivePicture(secondIngress, MirrorInbound(link.owner, MirrorWireKind.FRAME, byteArrayOf(2), true)),
      )
      rig.sink.render(size)
      runCurrent()
      second.await()
      assertEquals("the first frame of a new picture re-sends the viewport", 2, link.viewports.size)
      assertEquals(committed.getInt("fps"), link.viewports.last().getInt("fps"))
      assertEquals(secondIngress.grant.scope, link.viewports.last().getString("mirrorPictureScope"))
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  // ---- The view: display and power save feed the rate, a limit wins ------

  @Test
  fun theViewFollowsTheDisplayUnlessAPersonChoseTheRate() {
    val view = source(androidView)

    val send = body(view, "internal fun sendStreamPreferences()")
    // The manual limit is read first and is the whole answer when set.
    val manual = send.indexOf("if (maxFrameRate > 0)")
    val auto = send.indexOf("else {")
    val refresh = send.indexOf("refreshRate")
    val save = send.indexOf("isPowerSaveMode")
    assertTrue("sendStreamPreferences must branch on the manual limit", manual >= 0)
    assertTrue("the display is read only in the auto branch", auto > manual && refresh > auto && save > auto)
    // Power save halves nothing: it caps the display rate at 60.
    assertTrue(send.contains("minOf(refresh, 60)"))
    assertTrue(send.contains("roundToInt"))
    // A missing display still sends a usable rate.
    assertTrue(send.contains("?: 60"))
    // The final send carries the computed rate and the independent stream cap.
    assertTrue(
      send.contains(
        "session.paneDidChange(pane, fps = frameRate, localCursor = true, maxStreamLongEdge = maxStreamLongEdge)",
      ),
    )
    // No other rate may be sent from the view.
    val sentRates = Regex("""fps\s*=\s*([A-Za-z0-9_.]+)""")
      .findAll(view)
      .map { it.groupValues[1] }
      .toList()
    assertTrue("the view must send a frame rate", sentRates.isNotEmpty())
    assertTrue("only frameRate may be sent, got $sentRates", sentRates.all { it == "frameRate" })

    // Both listeners are gated on the manual limit and then re-send.
    val displayListener = body(view, "private val displayListener")
    assertTrue(displayListener.contains("maxFrameRate <= 0"))
    assertTrue(displayListener.contains("sendStreamPreferences()"))
    assertTrue("only this view's own display matters", displayListener.contains("displayId == display?.displayId"))
    val powerListener = body(view, "private val powerListener")
    assertTrue(powerListener.contains("maxFrameRate <= 0"))
    assertTrue(powerListener.contains("sendStreamPreferences()"))

    // Both are registered while attached and unregistered when detached.
    val attach = body(view, "override fun onAttachedToWindow()")
    assertTrue(attach.contains("registerDisplayListener(displayListener"))
    assertTrue(attach.contains("registerReceiver(powerListener"))
    assertTrue(attach.contains("sendStreamPreferences()"))
    val detach = body(view, "override fun onDetachedFromWindow()")
    assertTrue(detach.contains("unregisterDisplayListener(displayListener)"))
    assertTrue(detach.contains("unregisterReceiver(powerListener)"))
    // The prop update is the third way a preference reaches the Mac.
    val module = source("android/src/main/java/expo/modules/appsharemirror/AppShareMirrorModule.kt")
    assertTrue(body(module, "OnViewDidUpdateProps").contains("sendStreamPreferences()"))
  }

  // ---- Fixture: one session, one fake link, one fake codec ----------------

  private class FixtureMain(private val queued: CoroutineDispatcher) : MainCoroutineDispatcher(),
    Delay by (queued as Delay) {
    private val mainThread = Thread.currentThread()

    override val immediate: MainCoroutineDispatcher = object : MainCoroutineDispatcher(),
      Delay by (queued as Delay) {
      override val immediate get() = this
      override fun isDispatchNeeded(context: CoroutineContext) = Thread.currentThread() !== mainThread
      override fun dispatch(context: CoroutineContext, block: Runnable) =
        this@FixtureMain.dispatch(context, block)
    }

    override fun dispatch(context: CoroutineContext, block: Runnable) = queued.dispatch(context, block)
  }

  private class Rig(
    val session: MirrorSession = MirrorSession(),
    private val clock: () -> Long = { 0L },
  ) {
    val sink = FakeCodec()
    val binding = MirrorPictureBinding(session, sink)
    private var link: FakeLink? = null

    init {
      session.transport = object : MirrorTransport {
        override suspend fun open(
          macId: String,
          owner: Int,
          onMessage: suspend (MirrorInbound) -> Unit,
          onClose: suspend (MirrorGoodbye) -> Unit,
        ): MirrorLink = FakeLink(owner, onMessage, clock).also { link = it }
      }
    }

    suspend fun connect(): FakeLink {
      session.connect("fixture", "fixture")
      return requireNotNull(link)
    }

    fun mount(surface: String, pane: MirrorGeometry.Size = size) = Mounted(this, pane).also {
      binding.mount(it.mount)
      assertTrue(it.lifecycle.onSurfaceAvailable(surface))
    }
  }

  private class Mounted(private val rig: Rig, private var pane: MirrorGeometry.Size) {
    private val stage = MirrorReadinessStage()
    val mount: MirrorMount = MirrorMount(
      deliver = { layout(pane) },
      hide = { stage.clear() },
    )
    val lifecycle = MirrorSurfaceLifecycle(
      rig.sink, rig.binding.attachments,
      releaseSurface = {},
      releaseTexture = {},
      onRetained = { token, surface -> rig.binding.attachments.retain(token, surface) },
      onBorrowChanged = { token, borrowed -> rig.binding.borrowChanged(mount, token, borrowed) },
      canBorrow = { rig.binding.ownsMount(mount) },
    )

    fun layout(pane: MirrorGeometry.Size) {
      this.pane = pane
      stage.take(pane, rig.binding::isCurrent)
    }
  }

  private class FakeLink(
    val owner: Int,
    private val receive: suspend (MirrorInbound) -> Unit,
    private val clock: () -> Long,
  ) : MirrorLink {
    val writes = mutableListOf<MirrorWireKind>()
    val viewports = mutableListOf<JSONObject>()
    val selections = mutableListOf<JSONObject>()

    override suspend fun send(kind: MirrorWireKind, payload: ByteArray?, authorize: suspend () -> Boolean) {
      if (authorize()) {
        if (kind == MirrorWireKind.VIEWPORT) viewports += JSONObject(String(requireNotNull(payload)))
        if (kind == MirrorWireKind.VIEWER_MODE_REQUEST) {
          selections += JSONObject(String(requireNotNull(payload)))
        }
        writes += kind
      }
    }

    override suspend fun close() = Unit

    suspend fun list(json: String) = receive(MirrorInbound(owner, MirrorWireKind.WINDOW_LIST, json.toByteArray()))
  }

  private class FakeCodec : MirrorSink, MirrorSurfaceSink<String> {
    override val attachmentLedger = MirrorAttachmentLedger()
    val slots = ReleaseLedger()
    private val releases = ArrayDeque<() -> Unit>()
    var submissions = 0
    var attachment: Any? = null
      private set
    private var share: Any? = null
    var codec = MirrorRenderReports()
      private set
    override var onRendered: MirrorRenderObserver? = null
    override var onKeyframeRequest: (() -> Unit)? = null
    override var onTerminalError: ((MirrorDecoderError) -> Unit)? = null

    override fun beginShare(share: Any) {
      this.share = share
      replaceCodec()
    }

    override fun endShare(share: Any): Boolean {
      if (this.share !== share) return false
      this.share = null
      return true
    }

    override fun submit(share: Any, kind: MirrorWireKind, payload: ByteArray, keyframe: Boolean?): Boolean {
      if (this.share !== share) return false
      submissions++
      return true
    }

    override fun attachSurface(attachment: Any, surface: String): Boolean {
      this.attachment?.let { old -> releases += { attachmentLedger.released(old, !slots.failed(old)) } }
      this.attachment = attachment
      replaceCodec()
      return true
    }

    override fun detachSurface(attachment: Any): Boolean {
      if (this.attachment !== attachment) return false
      this.attachment = null
      releases += { attachmentLedger.released(attachment, !slots.failed(attachment)) }
      return true
    }

    override fun shutdown(onReleased: ((Boolean) -> Unit)?): Boolean {
      val current = attachment
      attachment = null
      releases += {
        if (current != null) attachmentLedger.released(current, !slots.failed(current))
        onReleased?.invoke(!slots.any())
      }
      return true
    }

    fun replaceCodec() {
      codec = MirrorRenderReports()
    }

    fun render(size: MirrorGeometry.Size): Boolean {
      val observer = onRendered ?: return false
      val owner = codec
      val grant = requireNotNull(share)
      val surface = requireNotNull(attachment)
      val generation = observer.ingressGeneration()
      if (!owner.record(size, generation)) return false
      observer.deliver(MirrorRendered(grant, surface, size, generation) {
        owner === codec && grant === share && surface === attachment && observer === onRendered
      })
      return true
    }

    fun finishReleases() {
      while (releases.isNotEmpty()) releases.removeFirst().invoke()
    }
  }

  companion object {
    private val size = MirrorGeometry.Size(1024.0, 768.0)

    private const val builtInDisplay = "22222222-2222-4222-8222-222222222222"
    private const val externalDisplay = "33333333-3333-4333-8333-333333333333"

    private fun offer(revision: Int, granted: Boolean = true, external: Boolean = false, rejected: Boolean = false): String {
      val display = if (external) externalDisplay else builtInDisplay
      val scope = if (external) "66666666-6666-4666-8666-666666666666" else "55555555-5555-8555-8555-555555555555"
      val mirror = if (granted) """
        "active":"mirror",
        "mirror":{"displays":[{"id":"$builtInDisplay","name":"Built-in"},{"id":"$externalDisplay","name":"External"}],
          "display":"$display","canControl":true,"pictureScope":"$scope"},
      """ else ""
      val note = if (rejected) """"note":"Rejected",""" else ""
      return """
        {"macName":"Fixture","windows":[],"viewerModes":{
          $mirror$note"generation":"11111111-1111-4111-8111-11111111111$revision","offered":["mirror","windows"]}}
      """
    }
  }
}
