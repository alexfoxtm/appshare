package expo.modules.appsharemirror

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class MirrorPictureBindingSessionTest {
  @Test
  fun heldRenderCannotSettleReplacementAndEqualSizeRemountWaitsForLayout() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val rig = Rig()
      val link = rig.connect()
      val old = rig.mount("A")
      rig.session.paneDidChange(size, fps = 60, localCursor = true)
      link.list(offer(1, granted = false))
      val starting = async { rig.session.shareScreen(null) }
      runCurrent()
      link.list(offer(2))
      val grant = requireNotNull(rig.binding.pictureSink.grant(link.owner))
      val packet = MirrorLivePicture(grant, MirrorInbound(link.owner, MirrorWireKind.FRAME, byteArrayOf(1), true))
      rig.binding.pictureSink.accept(packet)
      rig.binding.pictureSink.accept(packet.copy(inbound = packet.inbound.copy(owner = link.owner + 1)))
      assertEquals(1, rig.sink.submissions)
      rig.sink.render(size) // The platform callback ran. The real session ACK is queued.

      old.lifecycle.onSurfaceAvailable("queued")
      val replacement = rig.mount("B", MirrorGeometry.Size.ZERO)
      rig.binding.unmount(old.mount)
      rig.sink.finishReleases()
      assertEquals(listOf("A", "B"), rig.sink.borrows)
      assertTrue("the old pending wrapper was released", "queued" in rig.releasedSurfaces)
      runCurrent()
      assertFalse(starting.isCompleted)
      assertNull(rig.session.lastFrame)
      assertTrue(old.notices.isEmpty())
      assertTrue(replacement.notices.isEmpty())
      assertEquals(listOf(MirrorWireKind.VIEWER_MODE_REQUEST), link.writes)

      var codecStillOwnsRender = true
      rig.sink.render(size) { codecStillOwnsRender }
      codecStillOwnsRender = false
      runCurrent()
      assertFalse("the retired codec cannot settle its still-mounted attachment", starting.isCompleted)

      val resized = MirrorGeometry.Size(800.0, 600.0)
      rig.sink.render(size)
      runCurrent()
      assertTrue(starting.isCompleted)
      starting.await()
      assertEquals(listOf(MirrorWireKind.VIEWER_MODE_REQUEST, MirrorWireKind.VIEWPORT), link.writes)
      rig.sink.render(resized)
      runCurrent()
      assertTrue(replacement.notices.isEmpty())
      replacement.layout(size)
      replacement.layout(size)
      assertEquals(listOf(MirrorPictureNotice.Kind.FIRST), replacement.notices.map { it.kind })
      assertEquals(resized, replacement.notices.single().size)
      val frame = rig.session.lastFrame

      val refused = async { runCatching { rig.session.shareScreen(externalDisplay) } }
      runCurrent()
      assertNull(rig.binding.pictureSink.grant(link.owner))
      assertTrue(replacement.shown)
      link.list(offer(3, external = true))
      runCurrent()
      assertFalse(replacement.shown)
      link.list(offer(4, rejected = true))
      assertEquals("notOffered", (refused.await().exceptionOrNull() as MirrorModuleError).code)
      assertFalse("a refused switch cannot replay cached pixels", replacement.shown)
      rig.sink.render(resized)
      runCurrent()
      assertTrue(replacement.shown)
      assertEquals(frame, rig.session.lastFrame)
      assertEquals(listOf(MirrorPictureNotice.Kind.FIRST, MirrorPictureNotice.Kind.REHOST),
        replacement.notices.map { it.kind })

      val remounted = rig.mount("C", MirrorGeometry.Size.ZERO)
      rig.sink.finishReleases()
      rig.binding.unmount(replacement.mount)
      runCurrent()
      assertTrue(remounted.notices.isEmpty())
      rig.sink.render(resized)
      runCurrent()
      assertEquals(frame, rig.session.lastFrame)
      assertTrue(remounted.notices.isEmpty())
      remounted.layout(size)
      rig.sink.render(resized)
      runCurrent()
      assertEquals(listOf(MirrorPictureNotice.Kind.REHOST), remounted.notices.map { it.kind })
      assertEquals(2, replacement.notices.size)
      assertTrue(old.notices.isEmpty())
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun abortFencesHeldKind44AndShutdownReleasesCleanAttachmentAfterFailedBorrow() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val rig = Rig()
      val old = rig.mount("A")
      val oldAttachment = rig.sink.attachment!!
      val failedBorrower = Any()
      requireNotNull(rig.sink.slots.reserve(oldAttachment)).retain(failedBorrower, "A")
      val current = rig.mount("B")
      val currentAttachment = rig.sink.attachment!!
      assertEquals(MirrorSurfaceLifecycle.Destroyed.KEPT_UNRESOLVED, old.lifecycle.onSurfaceDestroyed("A"))
      rig.sink.finishReleases()
      assertSame(failedBorrower, rig.sink.slots.retained(oldAttachment).single().codec)
      assertEquals("A", rig.binding.attachments.retained(oldAttachment))
      assertFalse(rig.binding.attachments.pending(oldAttachment))

      val first = rig.connect()
      first.list(offer(1, granted = false))
      val opening = async { rig.session.shareScreen(null) }
      runCurrent()
      first.list(offer(2))
      val oldGrant = requireNotNull(rig.binding.pictureSink.grant(first.owner))
      rig.sink.render(size)
      opening.await()
      val heldWrite = CompletableDeferred<Unit>().also { first.hold = it }
      rig.sink.onKeyframeRequest!!.invoke()
      runCurrent()
      assertEquals(MirrorWireKind.KEYFRAME_REQUEST, first.attempts.last())
      rig.session.disconnect()
      heldWrite.complete(Unit)
      runCurrent()
      assertFalse(MirrorWireKind.KEYFRAME_REQUEST in first.writes)
      assertNull(rig.binding.attachments.retained(currentAttachment))
      assertTrue(rig.releasedSurfaces.isEmpty())

      val second = rig.connect()
      second.list(offer(1, granted = false))
      val reopening = async { rig.session.shareScreen(null) }
      runCurrent()
      second.list(offer(2))
      rig.binding.pictureSink.accept(
        MirrorLivePicture(oldGrant, MirrorInbound(first.owner, MirrorWireKind.FRAME, byteArrayOf(3), true)),
      )
      assertEquals(0, rig.sink.submissions)
      rig.sink.render(size)
      reopening.await()
      rig.sink.onKeyframeRequest!!.invoke()
      runCurrent()
      assertEquals(listOf(MirrorWireKind.VIEWER_MODE_REQUEST, MirrorWireKind.KEYFRAME_REQUEST), second.writes)
      assertEquals(listOf(MirrorPictureNotice.Kind.FIRST, MirrorPictureNotice.Kind.FIRST), current.notices.map { it.kind })

      val terminals = mutableListOf<Boolean>()
      rig.binding.shutdown {
        assertEquals(listOf("B"), rig.releasedSurfaces)
        assertFalse(rig.binding.attachments.pending(currentAttachment))
        terminals += it
      }
      assertEquals(MirrorSurfaceLifecycle.Destroyed.KEPT_UNRESOLVED, current.lifecycle.onSurfaceDestroyed("B"))
      rig.sink.finishReleases()
      assertEquals(listOf("B"), rig.releasedTextures)
      assertEquals(listOf(false), terminals)
      assertEquals("A", rig.binding.attachments.retained(oldAttachment))
      assertTrue(rig.sink.slots.failed(oldAttachment))
      assertEquals(MirrorSurfaceLifecycle.Destroyed.RELEASE_TEXTURE, current.lifecycle.onSurfaceDestroyed("B"))
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  private class Rig {
    val session = MirrorSession()
    val sink = FakeCodec()
    val binding = MirrorPictureBinding(session, sink)
    val releasedSurfaces = mutableListOf<String>()
    val releasedTextures = mutableListOf<String>()
    private var link: FakeLink? = null

    init {
      session.transport = object : MirrorTransport {
        override suspend fun open(
          macId: String,
          owner: Int,
          onMessage: suspend (MirrorInbound) -> Unit,
          onClose: suspend (MirrorGoodbye) -> Unit,
        ): MirrorLink = FakeLink(owner, onMessage).also { link = it }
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
    val notices = mutableListOf<MirrorPictureNotice>()
    var shown = false
      private set
    private val stage = MirrorReadinessStage()
    val mount: MirrorMount = MirrorMount(
      deliver = {
        stage.offer(it)
        layout(pane)
      },
      hide = {
        shown = false
        stage.clear()
      },
    )
    val lifecycle = MirrorSurfaceLifecycle(
      rig.sink, rig.binding.attachments,
      releaseSurface = { rig.releasedSurfaces += it },
      releaseTexture = { rig.releasedTextures += it },
      onRetained = { token, surface -> rig.binding.attachments.retain(token, surface) },
      onBorrowChanged = { token, borrowed -> rig.binding.borrowChanged(mount, token, borrowed) },
      canBorrow = { rig.binding.ownsMount(mount) },
    )

    fun layout(pane: MirrorGeometry.Size) {
      this.pane = pane
      stage.take(pane, rig.binding::isCurrent)?.let {
        assertTrue(rig.binding.expose(it))
        shown = true
        notices += it
      }
    }
  }

  private class FakeLink(val owner: Int, private val receive: suspend (MirrorInbound) -> Unit) : MirrorLink {
    var hold: CompletableDeferred<Unit>? = null
    val attempts = mutableListOf<MirrorWireKind>()
    val writes = mutableListOf<MirrorWireKind>()

    override suspend fun send(kind: MirrorWireKind, payload: ByteArray?, authorize: suspend () -> Boolean) {
      attempts += kind
      hold?.await()
      if (authorize()) writes += kind
    }

    override suspend fun close() = Unit

    suspend fun list(json: String) = receive(MirrorInbound(owner, MirrorWireKind.WINDOW_LIST, json.toByteArray()))
  }

  /** Fake platform: hold release completions explicitly and inject a render callback. */
  private class FakeCodec : MirrorSink, MirrorSurfaceSink<String> {
    override val attachmentLedger = MirrorAttachmentLedger()
    val slots = ReleaseLedger()
    val borrows = mutableListOf<String>()
    private val releases = ArrayDeque<() -> Unit>()
    var submissions = 0
    var attachment: Any? = null
      private set
    private var share: Any? = null
    override var onRendered: ((MirrorRendered) -> Unit)? = null
    override var onKeyframeRequest: (() -> Unit)? = null
    override var onTerminalError: ((MirrorDecoderError) -> Unit)? = null

    override fun beginShare(share: Any) {
      this.share = share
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
      this.attachment?.let { old ->
        releases += { attachmentLedger.released(old, !slots.failed(old)) }
      }
      this.attachment = attachment
      borrows += surface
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

    fun render(size: MirrorGeometry.Size, isCurrent: () -> Boolean = { true }) {
      onRendered?.invoke(MirrorRendered(requireNotNull(share), requireNotNull(attachment), size, isCurrent))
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
