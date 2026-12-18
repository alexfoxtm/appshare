package expo.modules.appsharemirror

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Delay
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.InternalCoroutinesApi
import kotlinx.coroutines.MainCoroutineDispatcher
import kotlinx.coroutines.async
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import java.nio.ByteBuffer
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.coroutines.CoroutineContext

@OptIn(ExperimentalCoroutinesApi::class, InternalCoroutinesApi::class)
class MirrorPictureBindingSessionTest {
  private val stream = requireNotNull(MirrorStreamPreferences.resolve(60, 0))
  @Test
  fun heldRenderCannotSettleReplacementAndEqualSizeRemountWaitsForLayout() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      var now = 0L
      val rig = Rig(MirrorSession(UnavailableFrameDecoder(), { now }))
      val link = rig.connect()
      for ((note, expected) in listOf("permission:accessibility" to "accessibility",
        "permission:screenRecording" to "screenRecording", "permission:accessibility " to null, "Rejected" to null)) {
        link.list(offer(1, granted = false, rejected = true).replace("Rejected", note))
        assertEquals(expected, rig.session.sources.deniedPermission)
      }
      val old = rig.mount("A")
      rig.session.paneDidChange(size, MirrorStreamPreferences.resolve(60, 1920), localCursor = true)
      link.list(offer(1, granted = false))
      val starting = async { rig.session.shareScreen(null, preferences = MirrorStreamPreferences.resolve(60, 1920)) }
      runCurrent()
      link.list(offer(2))
      val ingress = requireNotNull(rig.binding.pictureSink.capture(link.owner))
      val packet = MirrorLivePicture(ingress, MirrorInbound(link.owner, MirrorWireKind.FRAME, byteArrayOf(1), true))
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

      rig.sink.render(size)
      rig.sink.replaceCodec()
      runCurrent()
      assertFalse("the retired codec cannot settle its still-mounted attachment", starting.isCompleted)

      val resized = MirrorGeometry.Size(800.0, 600.0)
      rig.sink.render(size)
      runCurrent()
      assertTrue(starting.isCompleted)
      starting.await()
      now = 10_000_000_001L
      rig.binding.pictureSink.accept(packet)
      assertEquals("a pending header stays valid after the same grant settles", 2, rig.sink.submissions)
      assertEquals(listOf(MirrorWireKind.VIEWER_MODE_REQUEST, MirrorWireKind.VIEWPORT), link.writes)
      val selection = link.selections.single()
      assertEquals(1920, selection.getInt("maxStreamLongEdge"))
      assertEquals(60, selection.getInt("fps"))
      val initial = link.viewports.single()
      assertEquals(ingress.grant.scope, initial.getString("mirrorPictureScope"))
      assertEquals(1920, initial.getInt("maxStreamLongEdge"))
      assertEquals(60, initial.getInt("fps"))
      assertEquals(size.width, initial.getDouble("width"), 0.0)
      assertEquals(size.height, initial.getDouble("height"), 0.0)

      rig.session.paneDidChange(size, MirrorStreamPreferences.resolve(60, 1280), localCursor = true)
      runCurrent()
      assertEquals(1280, link.viewports.last().getInt("maxStreamLongEdge"))
      rig.session.paneDidChange(size, MirrorStreamPreferences.resolve(30, 1280), localCursor = true)
      runCurrent()
      assertEquals(30, link.viewports.last().getInt("fps"))
      rig.session.paneDidChange(size, MirrorStreamPreferences.resolve(30, 0), localCursor = true)
      runCurrent()
      assertEquals(4, link.viewports.size)
      assertFalse(link.viewports.last().has("maxStreamLongEdge"))
      assertEquals(1, link.writes.count { it == MirrorWireKind.VIEWER_MODE_REQUEST })
      rig.sink.render(resized)
      runCurrent()
      assertTrue(replacement.notices.isEmpty())
      replacement.layout(size)
      replacement.layout(size)
      assertEquals(listOf(MirrorPictureNotice.Kind.FIRST), replacement.notices.map { it.kind })
      assertEquals(resized, replacement.notices.single().size)
      val frame = rig.session.lastFrame

      val refused = async { runCatching { rig.session.shareScreen(externalDisplay, preferences = stream) } }
      runCurrent()
      assertNull(rig.binding.pictureSink.capture(link.owner))
      assertTrue(replacement.shown)
      link.list(offer(3, external = true))
      runCurrent()
      assertFalse(replacement.shown)
      link.list(offer(4, rejected = true))
      assertEquals("notOfferedNote", (refused.await().exceptionOrNull() as MirrorModuleError).code)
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
  fun theMacsCursorShapeReachesTheViewAndClearsWithTheLink() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      val rig = Rig(MirrorSession(UnavailableFrameDecoder(), { 0L }))
      val link = rig.connect()
      val seen = mutableListOf<MirrorCursorShape?>()
      rig.session.onCursorShape = { seen += it }

      link.cursor(cursorBlob(3f, 4f, 24f, 32f))
      runCurrent()
      assertEquals(1, seen.size)
      assertEquals(3f, requireNotNull(seen[0]).hotspotX, 0f)
      assertEquals(24f, requireNotNull(seen[0]).width, 0f)

      rig.session.disconnect()
      runCurrent()
      assertNull(rig.session.cursorShape)
      assertEquals(2, seen.size)
      assertNull("a close clears the shape", seen[1])
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun abortFencesHeldKind44AndShutdownReleasesCleanAttachmentAfterFailedBorrow() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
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
      val opening = async { rig.session.shareScreen(null, preferences = stream) }
      runCurrent()
      first.list(offer(2))
      val oldIngress = requireNotNull(rig.binding.pictureSink.capture(first.owner))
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
      val reopening = async { rig.session.shareScreen(null, preferences = stream) }
      runCurrent()
      second.list(offer(2))
      rig.binding.pictureSink.accept(
        MirrorLivePicture(oldIngress, MirrorInbound(first.owner, MirrorWireKind.FRAME, byteArrayOf(3), true)),
      )
      assertEquals(0, rig.sink.submissions)
      rig.sink.render(size)
      reopening.await()
      first.onClose(MirrorGoodbye(null, false, windowClosed = true))
      runCurrent()
      assertTrue(rig.session.share is MirrorSession.Share.SharingScreen)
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

  @Test
  fun revokedDisplayRetiresStagedFirstAndQueuedResizeEvenAfterGrantRestoration() = runTest {
    val main = FixtureMain(StandardTestDispatcher(testScheduler))
    Dispatchers.setMain(main)
    try {
      val rig = Rig()
      val link = rig.connect()
      val mounted = rig.mount("A", MirrorGeometry.Size.ZERO)
      link.list(offer(1, granted = false))
      val starting = async { rig.session.shareScreen(null, preferences = stream) }
      runCurrent()
      link.list(offer(2))
      rig.sink.render(size)
      starting.await()
      runCurrent()
      val staged = mounted.delivered.single()
      assertEquals(MirrorPictureNotice.Kind.FIRST, staged.kind)
      assertTrue(rig.binding.isCurrent(staged))
      assertFalse(mounted.shown)

      val resized = MirrorGeometry.Size(800.0, 600.0)
      rig.session.onShare = {
        if (it == MirrorSession.Share.SharingScreen(builtInDisplay, resized)) main.hold = true
      }
      rig.sink.render(resized)
      runCurrent()
      main.hold = false
      rig.session.onShare = null
      assertEquals(resized, rig.session.lastFrame?.second)
      assertTrue("the resize was accepted and its delivery is queued", main.hasHeld)
      assertEquals(listOf(staged), mounted.delivered)

      val refused = async { runCatching { rig.session.shareScreen(externalDisplay, preferences = stream) } }
      runCurrent()
      assertTrue(rig.binding.isCurrent(staged))
      val beforeRevoke = mounted.hides
      rig.session.onSources = {
        if (rig.session.pictureAccess.display == null) {
          assertEquals("the stage is cleared before host state publication leaves the session lock",
            beforeRevoke + 1, mounted.hides)
          assertFalse(rig.binding.isCurrent(staged))
        }
      }
      link.list(offer(3, external = true))
      rig.session.onSources = null
      link.list(offer(4, rejected = true))
      assertEquals("notOfferedNote", (refused.await().exceptionOrNull() as MirrorModuleError).code)
      assertEquals(staged.grant, rig.session.pictureAccess.display)
      assertSame(staged.presentation, rig.binding.presentation)
      assertEquals(staged.frameId, rig.session.lastFrame?.first)

      main.releaseHeld()
      runCurrent()
      assertEquals(listOf(staged), mounted.delivered)
      mounted.layout(size)
      assertFalse(mounted.shown)
      assertTrue(mounted.notices.isEmpty())
      assertFalse(rig.binding.isCurrent(staged))

      assertTrue(rig.sink.render(resized))
      runCurrent()
      assertTrue(mounted.shown)
      assertEquals(resized, mounted.notices.single().size)
      assertFalse(rig.sink.render(resized))
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun sameScopeRefusalRearmsActualEqualSizeRenderOnReplacementWithoutReplayingHeldAck() = runTest {
    val main = FixtureMain(StandardTestDispatcher(testScheduler))
    Dispatchers.setMain(main)
    try {
      val rig = Rig()
      val link = rig.connect()
      val original = rig.mount("A")
      link.list(offer(1, granted = false))
      val starting = async { rig.session.shareScreen(null, preferences = stream) }
      runCurrent()
      link.list(offer(2))
      rig.sink.render(size)
      starting.await()
      runCurrent()
      assertTrue(original.shown)

      val heldIngress = requireNotNull(rig.binding.pictureSink.capture(link.owner))
      val refused = async { runCatching { rig.session.shareScreen(externalDisplay, preferences = stream) } }
      runCurrent()
      assertNull(rig.session.pictureAccess.ingress)
      assertTrue("the host still authorizes the original picture", original.shown)
      val replacement = rig.mount("B")
      val codec = rig.sink.codec
      rig.sink.finishReleases()
      assertTrue(rig.sink.render(size))
      assertFalse("the codec already reported this size during the pause", rig.sink.render(size))
      runCurrent()
      assertFalse(replacement.shown)

      link.list(offer(3, rejected = true))
      assertEquals("notOfferedNote", (refused.await().exceptionOrNull() as MirrorModuleError).code)
      assertSame("same-scope refusal keeps the installed codec", codec, rig.sink.codec)
      assertFalse(replacement.shown)
      val currentIngress = requireNotNull(rig.binding.pictureSink.capture(link.owner))
      assertEquals(heldIngress.grant, currentIngress.grant)
      val inbound = MirrorInbound(link.owner, MirrorWireKind.FRAME, byteArrayOf(1))
      rig.binding.pictureSink.accept(MirrorLivePicture(heldIngress, inbound))
      assertEquals(0, rig.sink.submissions)
      rig.binding.pictureSink.accept(MirrorLivePicture(currentIngress, inbound))
      assertEquals(1, rig.sink.submissions)

      // Queue an ACK, then pause and restore the same grant before it runs.
      main.hold = true
      assertTrue(rig.sink.render(size))
      main.hold = false
      assertTrue(main.hasHeld)
      val secondRefusal = async { runCatching { rig.session.shareScreen(externalDisplay, preferences = stream) } }
      runCurrent()
      link.list(offer(4, rejected = true))
      assertEquals("notOfferedNote", (secondRefusal.await().exceptionOrNull() as MirrorModuleError).code)
      main.releaseHeld()
      runCurrent()
      assertFalse(replacement.shown)
      assertTrue(replacement.delivered.isEmpty())

      assertSame(codec, rig.sink.codec)
      assertTrue("a new genuine equal-size render is eligible", rig.sink.render(size))
      runCurrent()
      assertTrue(replacement.shown)
      assertEquals(MirrorPictureNotice.Kind.REHOST, replacement.notices.single().kind)
      assertFalse(rig.sink.render(size))
      runCurrent()
      assertEquals(1, replacement.delivered.size)
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun keyframeAsksShareOneFloorPerPictureAndAThrottledOneStillArrives() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      var now = 0L
      val rig = Rig(MirrorSession(UnavailableFrameDecoder(), { now }))
      val link = rig.connect()
      rig.mount("A", MirrorGeometry.Size.ZERO)
      link.list(offer(1, granted = false))
      val starting = async { rig.session.shareScreen(null, preferences = stream) }
      runCurrent()
      link.list(offer(2))
      rig.sink.render(size)
      starting.await()
      runCurrent()

      // The decoder's recovery ask goes out at once.
      rig.sink.onKeyframeRequest!!.invoke()
      runCurrent()
      assertEquals(1, link.writes.count { it == MirrorWireKind.KEYFRAME_REQUEST })

      // A second ask in the same second is kept, not dropped.
      now = 250_000_000L
      rig.sink.onKeyframeRequest!!.invoke()
      runCurrent()
      assertEquals(1, link.writes.count { it == MirrorWireKind.KEYFRAME_REQUEST })

      // It arrives when the shared floor expires.
      now = 1_000_000_000L
      advanceTimeBy(800_000_000L)
      runCurrent()
      assertEquals(2, link.writes.count { it == MirrorWireKind.KEYFRAME_REQUEST })
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun aPendingKeyframeAskRetiresWithItsPicture() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      var now = 0L
      val rig = Rig(MirrorSession(UnavailableFrameDecoder(), { now }))
      val link = rig.connect()
      val first = rig.mount("A", MirrorGeometry.Size.ZERO)
      link.list(offer(1, granted = false))
      val starting = async { rig.session.shareScreen(null, preferences = stream) }
      runCurrent()
      link.list(offer(2))
      rig.sink.render(size)
      starting.await()
      runCurrent()

      rig.sink.onKeyframeRequest!!.invoke()
      runCurrent()
      now = 250_000_000L
      rig.sink.onKeyframeRequest!!.invoke()
      runCurrent()
      assertEquals(1, link.writes.count { it == MirrorWireKind.KEYFRAME_REQUEST })

      // A rehost retires the old picture's pending ask and its floor.
      rig.mount("B", MirrorGeometry.Size.ZERO)
      rig.binding.unmount(first.mount)
      runCurrent()
      now = 2_000_000_000L
      advanceTimeBy(2_000_000_000L)
      runCurrent()
      assertEquals(1, link.writes.count { it == MirrorWireKind.KEYFRAME_REQUEST })

      rig.sink.onKeyframeRequest!!.invoke()
      runCurrent()
      assertEquals(2, link.writes.count { it == MirrorWireKind.KEYFRAME_REQUEST })
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  /**
   * The floor decides when a kind 44 is *queued*; the socket decides when it
   * *leaves*. A write held behind an earlier one must not let the next kind 44
   * out inside the same second: the second ask waits for the wire opening.
   */
  @Test
  fun twoKind44sNeverLeaveTheSocketInsideOneSecond() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      var now = 0L
      val rig = Rig(MirrorSession(UnavailableFrameDecoder(), { now }), { now })
      val link = rig.connect()
      rig.mount("A", MirrorGeometry.Size.ZERO)
      link.list(offer(1, granted = false))
      val starting = async { rig.session.shareScreen(null, preferences = stream) }
      runCurrent()
      link.list(offer(2))
      rig.sink.render(size)
      starting.await()
      runCurrent()

      // An earlier write owns the socket, so the first kind 44 is queued behind it.
      val held = CompletableDeferred<Unit>()
      link.hold = held
      rig.sink.onKeyframeRequest!!.invoke()
      runCurrent()

      // The second recovery is kept for the next opening of the floor.
      now = 250_000_000L
      advanceTimeBy(250)
      runCurrent()
      rig.sink.onKeyframeRequest!!.invoke()
      runCurrent()

      // 1 s: the kept recovery is admitted and queued behind the first.
      now = 1_000_000_000L
      advanceTimeBy(750)
      runCurrent()

      // 1.5 s: the socket opens and both queued kind 44s reach the wire.
      now = 1_500_000_000L
      advanceTimeBy(500)
      held.complete(Unit)
      runCurrent()
      // 2.5 s: the refused recovery is offered the next wire opening.
      now = 2_500_000_000L
      advanceTimeBy(1_000)
      runCurrent()

      val kind44 = link.sent.filter { it.first == MirrorWireKind.KEYFRAME_REQUEST }.map { it.second }
      assertEquals("both recoveries must still be written", 2, kind44.size)
      val gap = kind44[1] - kind44[0]
      assertTrue(
        "two kind-44 writes went out ${gap / 1_000_000} ms apart: ${kind44.map { it / 1_000_000 }} ms",
        gap >= 1_000_000_000L,
      )
    } finally {
      Dispatchers.resetMain()
    }
  }

  /**
   * A recovery kept for a wire opening belongs to its exact grant and
   * presentation. A rehost retires it, so no stale opening throttles the next
   * picture's lift, and the old picture's flush never writes after the move.
   */
  @Test
  fun aReArmedRecoveryRetiresWithItsPictureAndNeverThrottlesTheNextOne() = runTest {
    Dispatchers.setMain(FixtureMain(StandardTestDispatcher(testScheduler)))
    try {
      var now = 0L
      val rig = Rig(MirrorSession(UnavailableFrameDecoder(), { now }), { now })
      val link = rig.connect()
      val first = rig.mount("A", MirrorGeometry.Size.ZERO)
      link.list(offer(1, granted = false))
      val starting = async { rig.session.shareScreen(null, preferences = stream) }
      runCurrent()
      link.list(offer(2))
      rig.sink.render(size)
      starting.await()
      runCurrent()

      // The first recovery is held at the socket; the second is kept for 1 s.
      val held = CompletableDeferred<Unit>()
      link.hold = held
      rig.sink.onKeyframeRequest!!.invoke()
      runCurrent()
      now = 250_000_000L
      advanceTimeBy(250)
      runCurrent()
      rig.sink.onKeyframeRequest!!.invoke()
      runCurrent()
      now = 1_000_000_000L
      advanceTimeBy(750)
      runCurrent()

      // 1.5 s: the held write leaves; the kept one is refused at the wire and
      // re-armed for 2.5 s.
      now = 1_500_000_000L
      advanceTimeBy(500)
      held.complete(Unit)
      runCurrent()
      val wrote = link.sent.count { it.first == MirrorWireKind.KEYFRAME_REQUEST }
      assertTrue("the held recovery must leave", wrote >= 1)

      // 2 s: a rehost retires the old picture's re-armed recovery.
      now = 2_000_000_000L
      advanceTimeBy(500)
      runCurrent()
      rig.mount("B", MirrorGeometry.Size.ZERO)
      rig.binding.unmount(first.mount)
      runCurrent()

      // 2.5 s: the stale opening must not swallow the new picture's lift.
      now = 2_500_000_000L
      advanceTimeBy(500)
      runCurrent()
      assertEquals("the old picture's flush never writes after the rehost",
        wrote, link.sent.count { it.first == MirrorWireKind.KEYFRAME_REQUEST })
      val grant = requireNotNull(rig.session.pictureAccess.display)
      val presentation = requireNotNull(rig.binding.presentation)
      rig.session.requestPictureKeyframe(grant, presentation, MirrorKeyframeReason.LIFT)
      runCurrent()
      assertEquals(wrote + 1, link.sent.count { it.first == MirrorWireKind.KEYFRAME_REQUEST })
      rig.session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  /**
   * Main.immediate runs inline on the fixture thread, while Main queues normal
   * delivery. Both keep the queued dispatcher's [Delay] so a delayed coroutine
   * waits on the test clock, as it does on the real main looper.
   */
  private class FixtureMain(private val queued: CoroutineDispatcher) : MainCoroutineDispatcher(),
    Delay by (queued as Delay) {
    private val mainThread = Thread.currentThread()
    private val held = ArrayDeque<Pair<CoroutineContext, Runnable>>()
    var hold = false
    val hasHeld get() = held.isNotEmpty()

    override val immediate: MainCoroutineDispatcher = object : MainCoroutineDispatcher(),
      Delay by (queued as Delay) {
      override val immediate get() = this
      override fun isDispatchNeeded(context: CoroutineContext) = Thread.currentThread() !== mainThread
      override fun dispatch(context: CoroutineContext, block: Runnable) =
        this@FixtureMain.dispatch(context, block)
    }

    override fun dispatch(context: CoroutineContext, block: Runnable) {
      if (hold) held.addLast(context to block) else queued.dispatch(context, block)
    }

    fun releaseHeld() {
      while (held.isNotEmpty()) {
        val (context, block) = held.removeFirst()
        queued.dispatch(context, block)
      }
    }
  }

  private class Rig(
    val session: MirrorSession = MirrorSession(),
    private val clock: () -> Long = { 0L },
  ) {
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
        ): MirrorLink = FakeLink(owner, onMessage, clock, onClose).also { link = it }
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
    val delivered = mutableListOf<MirrorPictureNotice>()
    var hides = 0
      private set
    var shown = false
      private set
    private val stage = MirrorReadinessStage()
    val mount: MirrorMount = MirrorMount(
      deliver = {
        delivered += it
        stage.offer(it)
        layout(pane)
      },
      hide = {
        hides++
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
        assertTrue(rig.binding.isCurrent(it))
        shown = true
        notices += it
      }
    }
  }

  private class FakeLink(
    val owner: Int,
    private val receive: suspend (MirrorInbound) -> Unit,
    private val clock: () -> Long,
    val onClose: suspend (MirrorGoodbye) -> Unit,
  ) : MirrorLink {
    var hold: CompletableDeferred<Unit>? = null
    val attempts = mutableListOf<MirrorWireKind>()
    val writes = mutableListOf<MirrorWireKind>()
    val viewports = mutableListOf<JSONObject>()
    val selections = mutableListOf<JSONObject>()
    /** What actually left the socket, with the writer's clock at that moment. */
    val sent = mutableListOf<Pair<MirrorWireKind, Long>>()

    override suspend fun send(kind: MirrorWireKind, payload: ByteArray?, authorize: suspend () -> Boolean) {
      attempts += kind
      hold?.await()
      if (authorize()) {
        if (kind == MirrorWireKind.VIEWPORT) viewports += JSONObject(String(requireNotNull(payload)))
        if (kind == MirrorWireKind.VIEWER_MODE_REQUEST) selections += JSONObject(String(requireNotNull(payload)))
        writes += kind
        sent += kind to clock()
      }
    }

    override suspend fun close() = Unit

    suspend fun list(json: String) = receive(MirrorInbound(owner, MirrorWireKind.WINDOW_LIST, json.toByteArray()))

    suspend fun cursor(payload: ByteArray) = receive(MirrorInbound(owner, MirrorWireKind.CURSOR_SHAPE, payload))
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
      this.attachment?.let { old ->
        releases += { attachmentLedger.released(old, !slots.failed(old)) }
      }
      this.attachment = attachment
      replaceCodec()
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

    private fun cursorBlob(hotX: Float, hotY: Float, width: Float, height: Float): ByteArray {
      val png = ByteBuffer.allocate(24).apply {
        put(byteArrayOf(0x89.toByte(), 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a))
        putInt(13)
        put("IHDR".toByteArray(Charsets.US_ASCII))
        putInt(48)
        putInt(48)
      }.array()
      return ByteBuffer.allocate(16 + png.size).apply {
        putFloat(hotX)
        putFloat(hotY)
        putFloat(width)
        putFloat(height)
        put(png)
      }.array()
    }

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
