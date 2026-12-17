package expo.modules.appsharemirror

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.async
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withContext
import java.io.IOException
import kotlin.time.Duration.Companion.milliseconds
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class MirrorOwnedLinkTest {
  private val stream = requireNotNull(MirrorStreamPreferences.resolve(60, 0))
  private val displayA = "22222222-2222-4222-8222-222222222222"
  private val displayB = "33333333-3333-4333-8333-333333333333"
  private val picture = "55555555-5555-4555-8555-555555555555"
  private val secondPicture = "66666666-6666-4666-8666-666666666666"
  private val legacyList = """{"macName":"Fixture","windows":[]}"""
  private val size = MirrorGeometry.Size(1440.0, 900.0)
  private val pane = MirrorGeometry.Size(700.0, 600.0)

  private fun offer(
    revision: Int, active: Boolean = true, note: Boolean = false, control: Boolean = false,
    display: String = displayA, scopeID: String = picture,
  ): String {
    val scope = if (control) "\"controlScope\":\"44444444-4444-4444-8444-444444444444\"," else ""
    val grant = """
      "active":"mirror",
      "mirror":{"displays":[{"id":"$displayA","name":"Built-in"},{"id":"$displayB","name":"External"}],
        "display":"$display","canControl":true,${scope}"pictureScope":"$scopeID"},
    """.trimIndent()
    val rejection = if (note) "\"note\":\"Rejected\"," else ""
    return """
      {"macName":"Fixture","windows":[],"viewerModes":{
        ${if (active) grant else ""}$rejection
        "generation":"11111111-1111-4111-8111-11111111111$revision","offered":["mirror","windows"]}}
    """.trimIndent()
  }

  private class FakeLink(
    val owner: Int,
    val receive: suspend (MirrorInbound) -> Unit,
    val onClose: suspend (MirrorGoodbye) -> Unit,
  ) : MirrorLink {
    var writeHold: CompletableDeferred<Unit>? = null
    var closeHold: CompletableDeferred<Unit>? = null
    val writes = mutableListOf<Pair<MirrorWireKind, ByteArray?>>()
    val attempts = mutableListOf<MirrorWireKind>()
    var closeStarts = 0
    var closes = 0

    override suspend fun send(kind: MirrorWireKind, payload: ByteArray?, authorize: suspend () -> Boolean) {
      attempts += kind
      writeHold?.await()
      val authorized = authorize()
      if (authorized && closeStarts == 0) writes += kind to payload
    }

    override suspend fun close() {
      closeStarts += 1
      closeHold?.await()
      currentCoroutineContext().ensureActive()
      closes += 1
    }

    fun viewportWidths(): List<Int> = writes.filter { it.first == MirrorWireKind.VIEWPORT }.map {
      JSONObject(String(requireNotNull(it.second))).getInt("width")
    }

    suspend fun list(json: String, owner: Int = this.owner) =
      receive(MirrorInbound(owner, MirrorWireKind.WINDOW_LIST, json.toByteArray()))

    suspend fun goodbye(
      mayReconnect: Boolean = false,
      transportLost: Boolean = false,
      removed: Boolean = false,
      message: String? = null,
    ) = onClose(MirrorGoodbye(message, mayReconnect, removed, transportLost))
  }

  private class FakeTransport : MirrorTransport {
    val links = mutableListOf<FakeLink>()
    var openHold: CompletableDeferred<Unit>? = null
    /** Open calls made, including the failed ones (a retry row counts attempts). */
    var openCount = 0
    /** How many of the next opens throw instead of returning a link. */
    var failNext = 0
    /** Each open's snapshot of the earlier links' completed closes, in order. */
    val closesAtOpen = mutableListOf<List<Int>>()

    override suspend fun open(
      macId: String, owner: Int,
      onMessage: suspend (MirrorInbound) -> Unit,
      onClose: suspend (MirrorGoodbye) -> Unit,
    ): MirrorLink {
      openCount += 1
      closesAtOpen += links.map { it.closes }
      if (failNext > 0) {
        failNext -= 1
        throw IOException("fixture open failure")
      }
      return FakeLink(owner, onMessage, onClose).also {
        links += it
        // A dial that cannot be aborted: the session must still own the link
        // it receives after the attempt was retired.
        withContext(NonCancellable) { openHold?.await() }
      }
    }
  }

  private suspend fun connected(): Triple<MirrorSession, FakeTransport, FakeLink> {
    val transport = FakeTransport()
    val session = MirrorSession().also { it.transport = transport }
    session.connect("A", "A")
    return Triple(session, transport, transport.links.single())
  }

  /** A connected session whose whole event log is captured, with virtual backoff. */
  private suspend fun reconnecting(): Triple<MirrorSession, FakeTransport, MutableList<MirrorSession.Connection>> {
    val transport = FakeTransport()
    val session = MirrorSession().also { it.transport = transport }
    session.reconnect = MirrorReconnectPolicy(delay = { attempt -> (attempt * 1_000).milliseconds })
    session.connect("A", "A")
    val events = mutableListOf<MirrorSession.Connection>()
    session.onConnection = { events += it }
    return Triple(session, transport, events)
  }

  @Test
  fun startUsesCurrentPairAndOnlyAChangedChoicePrecedesTheFirstFrame() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val (session, _, link) = connected()
      val auto = requireNotNull(MirrorStreamPreferences.resolve(0, 0, 120f, powerSave = true))
      val manual = requireNotNull(MirrorStreamPreferences.resolve(30, 3840, 120f))
      assertEquals(60, MirrorStreamPreferences.resolve(120, 0, 60f)?.fps)
      assertEquals(60, MirrorStreamPreferences.resolve(0, 0)?.fps)
      link.list(offer(1, active = false))
      val hold = CompletableDeferred<Unit>().also { link.writeHold = it }
      val start = async { session.shareScreen(null, preferences = manual) }
      runCurrent()
      session.paneDidChange(pane, auto, true)
      runCurrent()
      hold.complete(Unit)
      runCurrent()
      val selection = JSONObject(String(requireNotNull(link.writes.single().second)))
      assertTrue(selection.getBoolean("autoFPS"))
      assertEquals(60, selection.getInt("fps"))
      assertFalse(selection.has("maxStreamLongEdge"))
      session.paneDidChange(pane, manual, true)
      runCurrent()
      assertTrue(link.viewportWidths().isEmpty())
      link.list(offer(2))
      runCurrent()
      val early = JSONObject(String(requireNotNull(link.writes.last().second)))
      assertEquals(listOf(700), link.viewportWidths())
      assertEquals(picture, early.getString("mirrorPictureScope"))
      assertEquals(30, early.getInt("fps"))
      assertEquals(3840, early.getInt("maxStreamLongEdge"))
      assertFalse(early.has("autoFPS") || early.has("control"))
      assertFalse(start.isCompleted)
      assertNull(session.lastFrame)
      assertNull(session.sources.controlState)
      session.paneDidChange(pane, auto, true)
      runCurrent()
      val restored = JSONObject(String(requireNotNull(link.writes.last().second)))
      assertTrue(restored.getBoolean("autoFPS"))
      assertFalse(restored.has("maxStreamLongEdge"))
      assertFalse(start.isCompleted)
      session.surfaceAccepted(requireNotNull(session.pictureGrant(link.owner)), 1, size)
      start.await()
      runCurrent()
      assertEquals(listOf(700, 700, 700), link.viewportWidths())
      session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun unknownChoicesAndRetiredPendingWritesStayOffTheWire() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      for (retire in listOf("stop", "deadline", "scope", "connection", "unknown")) {
        var now = 0L
        val transport = FakeTransport()
        val session = MirrorSession(UnavailableFrameDecoder(), { now }).also { it.transport = transport }
        session.connect("A", "A")
        val link = transport.links.single()
        link.list(offer(1, active = false))
        for (invalid in listOf(null to 0, 30 to null, 60.5 to 1280, 0 to 720)) {
          val missing = MirrorStreamPreferences.resolve(invalid.first, invalid.second)
          assertNull(missing)
          assertTrue(runCatching { session.shareScreen(null, preferences = missing) }.isFailure)
        }
        assertTrue(link.attempts.isEmpty())
        session.paneDidChange(pane, stream, true)
        val start = async { runCatching { session.shareScreen(null, preferences = stream) } }
        runCurrent()
        link.list(offer(2))
        runCurrent()
        assertEquals(listOf(MirrorWireKind.VIEWER_MODE_REQUEST), link.attempts)
        val hold = CompletableDeferred<Unit>().also { link.writeHold = it }
        session.paneDidChange(pane, MirrorStreamPreferences.resolve(0, 0), true)
        runCurrent()
        assertEquals(MirrorWireKind.VIEWPORT, link.attempts.last())
        when (retire) {
          "stop" -> session.stopSharing()
          "deadline" -> now = 10_000_000_001L
          "scope" -> link.list(offer(3, scopeID = secondPicture))
          "connection" -> { session.disconnect(); session.connect("B", "B") }
          "unknown" -> session.paneDidChange(pane, null, true)
        }
        runCurrent()
        hold.complete(Unit)
        runCurrent()
        assertTrue(retire, link.viewportWidths().isEmpty())
        session.disconnect()
        assertTrue(start.await().isFailure)
      }
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun mainPathPreservesPictureAndClosesOnlyTheRetiredLink() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      assertEquals(
        "The video encoder stopped.",
        MirrorViewerModeState("g", emptyList(), null, "The video encoder stopped.", null).spokenNote,
      )
      for (silent in listOf("permission:screenRecording", " permission:accessibility ", "  ", "")) {
        assertNull(MirrorViewerModeState("g", emptyList(), null, silent, null).spokenNote)
      }
      val (session, transport, link) = connected()
      session.paneDidChange(MirrorGeometry.Size(600.0, 500.0), stream, true)
      link.list(offer(1, active = false))
      val start = async { session.shareScreen(null, preferences = stream) }
      runCurrent()
      val request = link.writes.single()
      assertEquals(MirrorWireKind.VIEWER_MODE_REQUEST, request.first)
      assertFalse(JSONObject(String(requireNotNull(request.second))).getBoolean("control"))
      assertNull(session.pictureGrant(link.owner))
      link.list(offer(2))
      val grant = requireNotNull(session.pictureGrant(link.owner))
      assertFalse(start.isCompleted)
      session.surfaceAccepted(grant.copy(generation = grant.generation - 1), 1, size)
      assertNull(session.lastFrame)
      assertEquals(listOf(MirrorWireKind.VIEWER_MODE_REQUEST), link.attempts)
      val initialHold = CompletableDeferred<Unit>().also { link.writeHold = it }
      session.surfaceAccepted(grant, 1, size)
      start.await()
      runCurrent()
      assertEquals(MirrorWireKind.VIEWPORT, link.attempts.last())
      assertTrue(link.viewportWidths().isEmpty())
      session.paneDidChange(MirrorGeometry.Size(640.0, 500.0), stream, true)
      session.paneDidChange(MirrorGeometry.Size(Double.POSITIVE_INFINITY, 500.0), stream, true)
      initialHold.complete(Unit)
      runCurrent()
      link.writeHold = null
      assertEquals(listOf(640), link.viewportWidths())
      val frame = session.lastFrame
      assertEquals(MirrorSession.Share.SharingScreen(displayA, size), session.share)

      val regrant = async { session.shareScreen(displayA, true) }
      runCurrent()
      link.list(offer(3, control = true))
      regrant.await()
      assertEquals(frame, session.lastFrame)
      assertEquals(grant, session.pictureGrant(link.owner))

      val change = async { runCatching { session.shareScreen(displayB, preferences = stream) } }
      runCurrent()
      val deferredPane = MirrorGeometry.Size(680.0, 540.0)
      session.paneDidChange(deferredPane, stream, true)
      session.surfaceAccepted(grant, 2, pane)
      runCurrent()
      assertEquals(listOf(640), link.viewportWidths())
      link.list(offer(4, note = true, control = true))
      val rejection = change.await().exceptionOrNull() as MirrorModuleError
      assertEquals("notOfferedNote", rejection.code)
      assertEquals("Rejected", rejection.message)
      assertEquals(frame, session.lastFrame)
      assertEquals(grant, session.pictureGrant(link.owner))
      runCurrent()
      assertEquals(listOf(640, 680), link.viewportWidths())
      session.paneDidChange(deferredPane, stream, true)

      val accepted = async { session.shareScreen(displayB, preferences = stream) }
      runCurrent()
      link.list(offer(5, display = displayB, scopeID = secondPicture))
      val newGrant = requireNotNull(session.pictureGrant(link.owner))
      assertTrue(newGrant != grant)
      assertEquals(listOf(640, 680), link.viewportWidths())
      session.surfaceAccepted(newGrant, 1, size)
      accepted.await()
      runCurrent()
      // Equal-sized display switch: same picture size, distinct display identity.
      assertEquals(MirrorSession.Share.SharingScreen(displayB, size), session.share)
      assertEquals(listOf(640, 680, 680), link.viewportWidths())

      val writeHold = CompletableDeferred<Unit>().also { link.writeHold = it }
      session.paneDidChange(pane, stream, true)
      runCurrent()
      assertEquals(MirrorWireKind.VIEWPORT, link.attempts.last())
      session.sendInput(byteArrayOf(1))
      val closeHold = CompletableDeferred<Unit>().also { link.closeHold = it }
      val stop = launch { session.stopSharing(link.owner) }
      runCurrent()
      assertEquals(1, link.closeStarts)
      assertEquals(0, link.closes)
      assertFalse(stop.isCompleted)
      stop.cancel()
      transport.openHold = CompletableDeferred()
      val reconnect = async { session.connect("B", "B") }
      runCurrent()
      val replacement = transport.links[1]
      link.list(offer(5))
      replacement.list(offer(5), owner = link.owner)
      assertFalse(session.sources.screenOffered)
      closeHold.complete(Unit)
      writeHold.complete(Unit)
      runCurrent()
      transport.openHold?.complete(Unit)
      reconnect.await()
      stop.join()
      assertEquals(1, link.closes)
      assertEquals(0, replacement.closes)
      assertTrue(replacement.writes.isEmpty())
      assertEquals(
        listOf(MirrorWireKind.VIEWER_MODE_REQUEST, MirrorWireKind.VIEWPORT,
          MirrorWireKind.VIEWER_MODE_REQUEST, MirrorWireKind.VIEWER_MODE_REQUEST, MirrorWireKind.VIEWPORT,
          MirrorWireKind.VIEWER_MODE_REQUEST, MirrorWireKind.VIEWPORT),
        link.writes.map { it.first },
      )
      assertEquals(MirrorSession.Connection.Connected("B", "B"), session.connection)
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun foregroundRevocationDropsQueuedViewOnlyRequestsBeforeTeardown() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      for (revokeBeforePreviousWrite in listOf(true, false)) {
        val transport = FakeTransport()
        val session = MirrorSession().also { it.transport = transport }
        val allowTeardown = CompletableDeferred<Unit>()
        val lifetime = MirrorModuleLifetime { retired, reason ->
          launch {
            allowTeardown.await()
            session.disconnectForeground(retired, reason)
          }
        }
        val module = Any()
        lifetime.create(module, resumed = true)
        val foreground = lifetime.foreground(module)
        val focus = lifetime.routeFocus(module, requireNotNull(lifetime.beginRouteFocus(module, "A")))
        session.connect("A", "A", foreground)
        val owner = requireNotNull(session.ownerToken)
        val link = transport.links.single()

        link.list(offer(1, active = false))
        val start = async { session.shareScreenRoute(owner, focus, null, stream) }
        runCurrent()
        val (kind, payload) = link.writes.single()
        assertEquals(MirrorWireKind.VIEWER_MODE_REQUEST, kind)
        assertFalse(JSONObject(String(requireNotNull(payload))).getBoolean("control"))
        link.list(offer(2))
        session.surfaceAccepted(requireNotNull(session.pictureGrant(link.owner)), 1, size)
        start.await()

        val previousWrite = CompletableDeferred<Unit>().also { link.writeHold = it }
        session.paneDidChange(size, stream, true)
        runCurrent()
        assertEquals(MirrorWireKind.VIEWPORT, link.attempts.last())
        val display = if (revokeBeforePreviousWrite) displayB else displayA
        val queued = async { runCatching { session.shareScreenRoute(owner, focus, display, stream) } }
        runCurrent()
        assertFalse(queued.isCompleted)
        assertEquals(MirrorWireKind.VIEWPORT, link.attempts.last())

        val finalAdmission = CompletableDeferred<Unit>()
        link.writeHold = finalAdmission
        if (!revokeBeforePreviousWrite) {
          previousWrite.complete(Unit)
          runCurrent()
          assertEquals(MirrorWireKind.VIEWER_MODE_REQUEST, link.attempts.last())
        }
        lifetime.pause(module)
        assertFalse(foreground.isCurrent)
        assertNull(session.ownerToken)
        previousWrite.complete(Unit)
        finalAdmission.complete(Unit)
        runCurrent()
        assertEquals(0, link.closeStarts)
        assertTrue(session.connection is MirrorSession.Connection.Connected)
        val requestsBeforeTeardown = link.writes.count { it.first == kind }

        allowTeardown.complete(Unit)
        runCurrent()
        assertEquals("cancelled", (queued.await().exceptionOrNull() as MirrorModuleError).code)
        assertEquals(1, link.closes)
        assertEquals("kind 216 writes before teardown, previous write held: $revokeBeforePreviousWrite",
          1, requestsBeforeTeardown)
      }
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun routeBlurLetsACommittedViewOnlyShareFinish() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val transport = FakeTransport()
      val session = MirrorSession().also { it.transport = transport }
      val lifetime = MirrorModuleLifetime(retireFocus = { focus -> launch { session.retireRouteFocus(focus) } }) { _, _ -> }
      val module = Any()
      lifetime.create(module, resumed = true)
      session.connect("A", "A", lifetime.foreground(module))
      val owner = requireNotNull(session.ownerToken)
      val link = transport.links.single()
      link.list(offer(1, active = false))

      val focusId = requireNotNull(lifetime.beginRouteFocus(module, "A"))
      val focus = lifetime.routeFocus(module, focusId)
      val sharing = async { session.shareScreenRoute(owner, focus, null, stream) }
      runCurrent()
      val (kind, payload) = link.writes.single()
      assertEquals(MirrorWireKind.VIEWER_MODE_REQUEST, kind)
      assertFalse(JSONObject(String(requireNotNull(payload))).getBoolean("control"))

      lifetime.endRouteFocus(module, focusId)
      assertFalse(focus.isCurrent)
      runCurrent()
      assertFalse(sharing.isCompleted)
      link.list(offer(2))
      session.surfaceAccepted(requireNotNull(session.pictureGrant(link.owner)), 1, size)
      sharing.await()
      assertEquals(MirrorSession.Share.SharingScreen(displayA, size), session.share)
      assertEquals(owner, session.ownerToken)
      assertEquals(0, link.closeStarts)
      session.disconnect()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun staleRouteFocusCannotWriteBeforeOrAfterReachingTheHeldWriter() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      for (display in listOf(displayA, displayB)) {
        val transport = FakeTransport()
        val session = MirrorSession().also { it.transport = transport }
        val retired = mutableListOf<MirrorModuleLifetime.RouteFocus>()
        val lifetime = MirrorModuleLifetime(retireFocus = { retired += it }) { _, _ -> }
        val module = Any()
        lifetime.create(module, resumed = true)
        session.connect("A", "A", lifetime.foreground(module))
        val owner = requireNotNull(session.ownerToken)
        val link = transport.links.single()
        link.list(offer(1, active = false))
        val start = async { session.shareScreen(null, preferences = stream) }
        runCurrent()
        link.list(offer(2))
        session.surfaceAccepted(requireNotNull(session.pictureGrant(link.owner)), 1, size)
        start.await()
        val previous = CompletableDeferred<Unit>().also { link.writeHold = it }
        session.paneDidChange(pane, stream, true)
        runCurrent()
        assertEquals(MirrorWireKind.VIEWPORT, link.attempts.last())

        val focusId = requireNotNull(lifetime.beginRouteFocus(module, "A"))
        val focus = lifetime.routeFocus(module, focusId)
        val queued = async { runCatching { session.shareScreenRoute(owner, focus, display, stream) } }
        runCurrent()
        assertFalse(queued.isCompleted)
        val finalAdmission = CompletableDeferred<Unit>()
        link.writeHold = finalAdmission
        if (display == displayA) {
          previous.complete(Unit)
          runCurrent()
          assertEquals(MirrorWireKind.VIEWER_MODE_REQUEST, link.attempts.last())
        }
        lifetime.endRouteFocus(module, focusId)
        val newId = requireNotNull(lifetime.beginRouteFocus(module, "A"))
        val newFocus = lifetime.routeFocus(module, newId)
        lifetime.endRouteFocus(module, focusId)
        assertTrue(focusId != newId)
        assertFalse(focus.isCurrent)
        assertTrue(newFocus.isCurrent)

        previous.complete(Unit)
        finalAdmission.complete(Unit)
        runCurrent()
        assertEquals("cancelled", (queued.await().exceptionOrNull() as MirrorModuleError).code)
        assertEquals(1, link.writes.count { it.first == MirrorWireKind.VIEWER_MODE_REQUEST })
        assertEquals(MirrorSession.Share.SharingScreen(displayA, size), session.share)

        val retry = async { session.shareScreenRoute(owner, newFocus, displayA, stream) }
        runCurrent()
        assertEquals(2, link.writes.count { it.first == MirrorWireKind.VIEWER_MODE_REQUEST })
        session.retireRouteFocus(retired.single())
        link.list(offer(3))
        retry.await()
        assertEquals(owner, session.ownerToken)
        assertEquals(0, link.closeStarts)
        session.disconnect()
      }
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun failurePathDropsExpiredControlAndClosesCancellablySuspendedTimeout() = runTest {    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val (session, _, link) = connected()
      val unsupportedHold = CompletableDeferred<Unit>().also { link.writeHold = it }
      link.list(offer(1, active = false))
      assertTrue(session.sources.screenOffered)
      assertFalse(session.sources.windowOffered)
      assertEquals("notOffered", (runCatching { session.shareWindow("offer", "choice") }
        .exceptionOrNull() as MirrorModuleError).code)
      assertEquals("notOffered", (runCatching { session.shareWindowId(123) }
        .exceptionOrNull() as MirrorModuleError).code)
      link.list(legacyList)
      assertFalse(session.sources.screenOffered)
      assertFalse(session.sources.windowOffered)
      assertEquals("notOffered", (runCatching { session.shareScreen(null, preferences = stream) }
        .exceptionOrNull() as MirrorModuleError).code)
      runCurrent()
      assertTrue(link.attempts.isEmpty())
      assertTrue(link.writes.isEmpty())
      unsupportedHold.complete(Unit)
      link.writeHold = null
      link.list(offer(1, active = false))
      val start = launch { session.shareScreen(null, preferences = stream) }
      runCurrent()
      link.list(offer(2))
      session.surfaceAccepted(requireNotNull(session.pictureGrant(link.owner)), 1, size)
      start.join()

      val writeHold = CompletableDeferred<Unit>().also { link.writeHold = it }
      session.paneDidChange(pane, stream, true)
      runCurrent()
      assertEquals(MirrorWireKind.VIEWPORT, link.attempts.last())
      val control = async { runCatching { session.shareScreen(displayA, true) } }
      runCurrent()
      advanceTimeBy(10_001)
      runCurrent()
      assertEquals("timeout", (control.await().exceptionOrNull() as MirrorModuleError).code)
      session.paneDidChange(MirrorGeometry.Size(800.0, 600.0), stream, true)
      runCurrent()
      writeHold.complete(Unit)
      runCurrent()
      assertEquals(1, link.writes.count { it.first == MirrorWireKind.VIEWER_MODE_REQUEST })
      assertEquals(listOf(800), link.viewportWidths())
      assertEquals(MirrorSession.Share.SharingScreen(displayA, size), session.share)
      link.list(legacyList)
      runCurrent()
      assertFalse(session.sources.screenOffered)
      assertEquals(1, link.closes)
      assertEquals(MirrorSession.Connection.Closed("A", "refused", null), session.connection)

      val (expiring, _, expiringLink) = connected()
      val closeHold = CompletableDeferred<Unit>().also { expiringLink.closeHold = it }
      expiringLink.list(offer(1, active = false))
      val request = async { runCatching { expiring.shareScreen(null, preferences = stream) } }
      runCurrent()
      advanceTimeBy(10_001)
      runCurrent()
      assertEquals("timeout", (request.await().exceptionOrNull() as MirrorModuleError).code)
      assertEquals(1, expiringLink.closeStarts)
      assertEquals(0, expiringLink.closes)
      closeHold.complete(Unit)
      runCurrent()
      assertEquals(1, expiringLink.closes)
      assertEquals(MirrorSession.Connection.Closed("A", "timeout", null), expiring.connection)
      assertTrue(expiringLink.writes.none { it.first == MirrorWireKind.SELECT_SOURCE })
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun hostAuthorizedRetryClosesTheOldLinkBeforeOpeningTheNext() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val (session, transport, events) = reconnecting()
      val first = transport.links.single()
      first.goodbye(mayReconnect = true)
      runCurrent()
      assertEquals(MirrorSession.Connection.Reconnecting("A", 1), session.connection)
      // No input may be inherited by the replacement link.
      session.sendInput(byteArrayOf(1))
      advanceTimeBy(1_000)
      runCurrent()
      assertEquals(2, transport.links.size)
      assertEquals(listOf(1), transport.closesAtOpen[1])
      assertEquals(1, first.closes)
      val second = transport.links[1]
      assertTrue(second.writes.isEmpty() && second.attempts.isEmpty())
      assertEquals(
        listOf(
          MirrorSession.Connection.Reconnecting("A", 1),
          MirrorSession.Connection.Connected("A", "A"),
        ),
        events,
      )
      advanceTimeBy(31_000)
      advanceUntilIdle()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun hostAuthorizedGoodbyeStartsOneRetryAndSucceeds() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val (session, transport, _) = reconnecting()
      session.paneDidChange(pane, MirrorStreamPreferences.resolve(30, 3840), true)
      runCurrent()
      transport.links.single().goodbye(mayReconnect = true)
      runCurrent()
      assertEquals(MirrorSession.Connection.Reconnecting("A", 1), session.connection)
      advanceTimeBy(1_000)
      runCurrent()
      assertEquals(MirrorSession.Connection.Connected("A", "A"), session.connection)
      assertEquals(2, transport.openCount)
      val next = transport.links.last()
      next.list(offer(1, active = false))
      assertTrue(runCatching { session.shareScreen(null) }.isFailure)
      assertTrue(next.attempts.isEmpty())
      val start = async { runCatching { session.shareScreen(null, preferences = MirrorStreamPreferences.resolve(0, 1920)) } }
      runCurrent()
      val request = JSONObject(String(requireNotNull(next.writes.single().second)))
      assertTrue(request.getBoolean("autoFPS"))
      assertEquals(60, request.getInt("fps"))
      assertEquals(1920, request.getInt("maxStreamLongEdge"))
      session.disconnect()
      assertTrue(start.await().isFailure)
      advanceUntilIdle()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun firstRetryAttemptFailsAndTheSecondSucceeds() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val (session, transport, events) = reconnecting()
      transport.failNext = 1
      transport.links.single().goodbye(mayReconnect = true)
      runCurrent()
      advanceTimeBy(1_000)
      runCurrent()
      assertEquals(MirrorSession.Connection.Reconnecting("A", 2), session.connection)
      advanceTimeBy(2_000)
      runCurrent()
      assertEquals(MirrorSession.Connection.Connected("A", "A"), session.connection)
      assertEquals(3, transport.openCount)
      assertEquals(listOf(1, 2), events.filterIsInstance<MirrorSession.Connection.Reconnecting>().map { it.attempt })
      session.disconnect()
      advanceUntilIdle()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun attemptsExhaustToATerminalCloseAndNothingRunsAfter() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val (session, transport, events) = reconnecting()
      transport.failNext = 100
      transport.links.single().goodbye(mayReconnect = true)
      runCurrent()
      for (attempt in 1..5) {
        advanceTimeBy(attempt * 1_000L)
        runCurrent()
      }
      val terminal = session.connection as MirrorSession.Connection.Closed
      assertEquals("A", terminal.macId)
      assertEquals(6, transport.openCount)
      assertEquals(5, events.filterIsInstance<MirrorSession.Connection.Reconnecting>().size)
      assertEquals(terminal, events.last())
      // No backoff and no stable timer may survive the terminal event: virtual
      // time cannot move once every retry timer is cancelled.
      val terminalTime = testScheduler.currentTime
      advanceUntilIdle()
      assertEquals(terminalTime, testScheduler.currentTime)
      advanceTimeBy(120_000)
      runCurrent()
      assertEquals(6, transport.openCount)
      assertEquals(terminal, session.connection)
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun hostFinalGoodbyeDoesNotRetry() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val (session, transport, events) = reconnecting()
      transport.links.single().goodbye(mayReconnect = false)
      runCurrent()
      assertEquals(1, transport.openCount)
      val terminal = session.connection as MirrorSession.Connection.Closed
      assertEquals(terminal, events.last())
      advanceTimeBy(120_000)
      runCurrent()
      assertEquals(1, transport.openCount)
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun transportLossRetriesOnlyWhenTheRoutePreflightAdmits() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val (session, transport, events) = reconnecting()
      session.canReconnect = { macId, revision ->
        assertEquals("A", macId)
        assertNull(revision)
        true
      }
      val first = transport.links.single()
      first.goodbye(transportLost = true)
      runCurrent()
      assertEquals(MirrorSession.Connection.Reconnecting("A", 1), session.connection)
      // No input may be inherited by the replacement link.
      session.sendInput(byteArrayOf(1))
      advanceTimeBy(1_000)
      runCurrent()
      assertEquals(2, transport.links.size)
      assertEquals(listOf(1), transport.closesAtOpen[1])
      assertEquals(1, first.closes)
      val second = transport.links[1]
      assertTrue(second.writes.isEmpty() && second.attempts.isEmpty())
      assertEquals(
        listOf(
          MirrorSession.Connection.Reconnecting("A", 1),
          MirrorSession.Connection.Connected("A", "A"),
        ),
        events,
      )
      advanceTimeBy(31_000)
      advanceUntilIdle()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun transportLossWithoutThePreflightGoesStraightToOffline() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val (session, transport, events) = reconnecting()
      transport.links.single().goodbye(transportLost = true)
      runCurrent()
      assertEquals(MirrorSession.Connection.Closed("A", "networkLost", null), session.connection)
      assertTrue(events.none { it is MirrorSession.Connection.Reconnecting })
      advanceTimeBy(120_000)
      runCurrent()
      assertEquals(1, transport.openCount)
      assertEquals(session.connection, events.last())
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun meteredOverlayDeniesTheRetry() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val (session, transport, events) = reconnecting()
      session.canReconnect = { _, _ -> true }
      session.reconnect.overlayCost = { MirrorOverlayCost.METERED }
      transport.links.single().goodbye(transportLost = true)
      runCurrent()
      assertEquals(
        MirrorSession.Connection.Closed("A", "refused", METERED_RETRY_MESSAGE),
        session.connection,
      )
      assertTrue(events.none { it is MirrorSession.Connection.Reconnecting })
      advanceTimeBy(120_000)
      runCurrent()
      assertEquals(1, transport.openCount)
      assertEquals(session.connection, events.last())
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun stopDuringBackoffCancelsTheRetry() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val (session, transport, events) = reconnecting()
      transport.links.single().goodbye(mayReconnect = true)
      runCurrent()
      assertEquals(MirrorSession.Connection.Reconnecting("A", 1), session.connection)
      session.disconnect()
      runCurrent()
      advanceTimeBy(120_000)
      runCurrent()
      assertEquals(1, transport.openCount)
      assertEquals(MirrorSession.Connection.Closed("A", "userDisconnected", null), session.connection)
      assertEquals(session.connection, events.last())
      assertTrue(events.none { it is MirrorSession.Connection.Reconnecting && it.attempt > 1 })
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun stopDuringTheFirstRetryAttemptClosesTheLateLink() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val (session, transport, events) = reconnecting()
      session.canReconnect = { _, _ -> true }
      transport.links.single().goodbye(transportLost = true)
      runCurrent()
      val hold = CompletableDeferred<Unit>()
      transport.openHold = hold
      advanceTimeBy(1_000)
      runCurrent()
      assertEquals(2, transport.openCount)
      val late = transport.links[1]
      val stop = launch { session.disconnect() }
      runCurrent()
      hold.complete(Unit)
      runCurrent()
      stop.join()
      assertEquals(1, late.closeStarts)
      assertEquals(1, late.closes)
      assertEquals(MirrorSession.Connection.Closed("A", "userDisconnected", null), session.connection)
      assertEquals(2, transport.openCount)
      assertTrue(events.none { it is MirrorSession.Connection.Connected })
      assertEquals(session.connection, events.last())
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun aReplacedTargetDuringBackoffEndsTheRetry() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val (session, transport, events) = reconnecting()
      var route = true
      session.canReconnect = { _, _ -> route }
      transport.links.single().goodbye(transportLost = true)
      runCurrent()
      assertEquals(MirrorSession.Connection.Reconnecting("A", 1), session.connection)
      route = false
      advanceTimeBy(1_000)
      runCurrent()
      assertEquals(1, transport.openCount)
      assertEquals(MirrorSession.Connection.Closed("A", "refused", null), session.connection)
      assertEquals(session.connection, events.last())
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun aDropInsideTheStableWindowContinuesTheAttemptSequence() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val (session, transport, _) = reconnecting()
      transport.links.single().goodbye(mayReconnect = true)
      runCurrent()
      advanceTimeBy(1_000)
      runCurrent()
      assertEquals(MirrorSession.Connection.Connected("A", "A"), session.connection)
      // Five seconds up is not a stable link: the next drop keeps the budget.
      advanceTimeBy(5_000)
      runCurrent()
      transport.links[1].goodbye(mayReconnect = true)
      runCurrent()
      assertEquals(MirrorSession.Connection.Reconnecting("A", 2), session.connection)
      advanceTimeBy(2_000)
      runCurrent()
      assertEquals(MirrorSession.Connection.Connected("A", "A"), session.connection)
      // A full stable window resets the budget, so the next drop starts at 1.
      advanceTimeBy(30_000)
      runCurrent()
      transport.links[2].goodbye(mayReconnect = true)
      runCurrent()
      assertEquals(MirrorSession.Connection.Reconnecting("A", 1), session.connection)
      session.disconnect()
      advanceUntilIdle()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun aStableTimerFromAnEarlierLinkCannotResetTheBudgetMidRetry() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val (session, transport, events) = reconnecting()
      session.reconnect.maxAttempts = 8
      transport.links.single().goodbye(mayReconnect = true)
      runCurrent()
      advanceTimeBy(1_000)
      runCurrent()
      assertEquals(MirrorSession.Connection.Connected("A", "A"), session.connection)
      transport.failNext = 100
      advanceTimeBy(4_000)
      runCurrent()
      transport.links[1].goodbye(mayReconnect = true)
      runCurrent()
      assertEquals(MirrorSession.Connection.Reconnecting("A", 2), session.connection)
      // Attempts 2..7 fail across the first link's stable deadline (t = 31 s).
      advanceTimeBy(2_000 + 3_000 + 4_000 + 5_000 + 6_000 + 7_000)
      runCurrent()
      val attempts = events.filterIsInstance<MirrorSession.Connection.Reconnecting>().map { it.attempt }
      session.disconnect()
      advanceUntilIdle()
      assertTrue(
        "attempts must stay strictly increasing within one window: $attempts",
        attempts.zipWithNext().all { (before, after) -> after > before },
      )
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun aTerminalCloseDuringTheStableWindowLeavesNoTimer() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val (session, transport, events) = reconnecting()
      transport.links.single().goodbye(mayReconnect = true)
      runCurrent()
      advanceTimeBy(1_000)
      runCurrent()
      assertEquals(MirrorSession.Connection.Connected("A", "A"), session.connection)
      session.disconnect()
      val terminal = session.connection as MirrorSession.Connection.Closed
      assertEquals("userDisconnected", terminal.reason)
      val terminalTime = testScheduler.currentTime
      advanceUntilIdle()
      assertEquals(terminalTime, testScheduler.currentTime)
      assertEquals(terminal, events.last())
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun foregroundRevocationDuringBackoffEndsTheRetry() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val transport = FakeTransport()
      val session = MirrorSession().also { it.transport = transport }
      session.reconnect = MirrorReconnectPolicy(delay = { attempt -> (attempt * 1_000).milliseconds })
      val lifetime = MirrorModuleLifetime { retired, reason ->
        launch { session.disconnectForeground(retired, reason) }
      }
      val module = Any()
      lifetime.create(module, resumed = true)
      session.connect("A", "A", lifetime.foreground(module))
      val events = mutableListOf<MirrorSession.Connection>()
      session.onConnection = { events += it }
      transport.links.single().goodbye(mayReconnect = true)
      runCurrent()
      assertEquals(MirrorSession.Connection.Reconnecting("A", 1), session.connection)
      lifetime.pause(module)
      runCurrent()
      advanceTimeBy(120_000)
      runCurrent()
      assertEquals(1, transport.openCount)
      assertEquals(MirrorSession.Connection.Closed("A", "appBackgrounded", null), session.connection)
      assertEquals(session.connection, events.last())
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun wifiLossThenRecoveryKeepsOneLiveSessionAndTheSameTarget() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val (session, transport, events) = reconnecting()
      val preflights = mutableListOf<Pair<String, String?>>()
      session.canReconnect = { macId, revision ->
        preflights += macId to revision
        true
      }
      transport.links.single().goodbye(transportLost = true)
      runCurrent()
      assertEquals(MirrorSession.Connection.Reconnecting("A", 1), session.connection)
      // Input submitted while reconnecting is never inherited by the replacement.
      session.sendInput(byteArrayOf(1))
      advanceTimeBy(1_000)
      runCurrent()
      assertEquals(MirrorSession.Connection.Connected("A", "A", "nearby"), session.connection)
      // A second Wi-Fi drop inside the stable window continues the attempt sequence.
      transport.links[1].goodbye(transportLost = true)
      runCurrent()
      assertEquals(MirrorSession.Connection.Reconnecting("A", 2), session.connection)
      advanceTimeBy(2_000)
      runCurrent()
      assertEquals(MirrorSession.Connection.Connected("A", "A", "nearby"), session.connection)
      // A full stable window resets the budget, so the third flap starts at 1 again.
      advanceTimeBy(30_000)
      runCurrent()
      transport.links[2].goodbye(transportLost = true)
      runCurrent()
      assertEquals(MirrorSession.Connection.Reconnecting("A", 1), session.connection)
      advanceTimeBy(1_000)
      runCurrent()
      assertEquals(MirrorSession.Connection.Connected("A", "A", "nearby"), session.connection)

      assertEquals(4, transport.links.size)
      // At every open every earlier link had already completed its close:
      // there is never a second live session.
      assertEquals(
        listOf(emptyList<Int>(), listOf(1), listOf(1, 1), listOf(1, 1, 1)),
        transport.closesAtOpen,
      )
      assertEquals(listOf(1, 1, 1, 0), transport.links.map { it.closes })
      // No replacement inherits a write or even an attempt from the retired link.
      transport.links.drop(1).forEach { assertTrue(it.writes.isEmpty() && it.attempts.isEmpty()) }
      // The retry never drifts to another target: the preflight is asked at the
      // drop and again at the fire, always for A with the same revision.
      assertEquals(List(6) { "A" to null }, preflights)
      val live = events.filterIsInstance<MirrorSession.Connection.Live>()
      assertEquals(setOf("A"), live.map { it.macId }.toSet())
      session.disconnect()
      advanceUntilIdle()
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun repeatedStopDuringBackoffNeverRetries() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val (session, transport, events) = reconnecting()
      val first = transport.links.single()
      first.goodbye(mayReconnect = true)
      runCurrent()
      assertEquals(MirrorSession.Connection.Reconnecting("A", 1), session.connection)
      // Two Stops back to back: the second must not start another close or epoch.
      val stop = launch { session.disconnect() }
      val again = launch { session.disconnect() }
      runCurrent()
      stop.join()
      again.join()
      // A third Stop after the terminal close is a no-op too.
      session.disconnect()
      runCurrent()

      advanceTimeBy(120_000)
      runCurrent()

      assertEquals(1, transport.openCount)
      assertEquals(1, transport.links.size)
      assertEquals(1, first.closeStarts)
      assertEquals(1, first.closes)
      val terminal = MirrorSession.Connection.Closed("A", "userDisconnected", null, false)
      assertEquals(terminal, session.connection)
      assertEquals(listOf(terminal), events.filterIsInstance<MirrorSession.Connection.Closed>())
      assertEquals(terminal, events.last())
      assertTrue(events.none { it is MirrorSession.Connection.Reconnecting && it.attempt > 1 })
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun aSecondStopWhileTheLateRetryLinkUnwindsClosesItOnce() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val (session, transport, events) = reconnecting()
      session.canReconnect = { _, _ -> true }
      transport.links.single().goodbye(transportLost = true)
      runCurrent()
      assertEquals(MirrorSession.Connection.Reconnecting("A", 1), session.connection)
      val openHold = CompletableDeferred<Unit>()
      transport.openHold = openHold
      advanceTimeBy(1_000)
      runCurrent()
      assertEquals(2, transport.openCount)
      val late = transport.links[1]
      val closeHold = CompletableDeferred<Unit>()
      late.closeHold = closeHold
      val stop = launch { session.disconnect() }
      val again = launch { session.disconnect() }
      runCurrent()
      openHold.complete(Unit)
      runCurrent()
      assertEquals(1, late.closeStarts)
      assertEquals(0, late.closes)
      closeHold.complete(Unit)
      runCurrent()
      stop.join()
      again.join()
      assertEquals(1, late.closeStarts)
      assertEquals(1, late.closes)
      assertEquals(2, transport.openCount)
      advanceTimeBy(120_000)
      runCurrent()
      assertEquals(2, transport.openCount)
      assertEquals(MirrorSession.Connection.Closed("A", "userDisconnected", null, false), session.connection)
      assertEquals(1, events.count { it is MirrorSession.Connection.Closed })
      assertEquals(session.connection, events.last())
      assertTrue(events.dropWhile { it !is MirrorSession.Connection.Reconnecting }
        .none { it is MirrorSession.Connection.Connected })
    } finally {
      Dispatchers.resetMain()
    }
  }

  @Test
  fun aManualTargetDuringReconnectSupersedesThePendingRetry() = runTest {
    Dispatchers.setMain(StandardTestDispatcher(testScheduler))
    try {
      val (session, transport, events) = reconnecting()
      session.canReconnect = { _, _ -> true }
      transport.links.single().goodbye(transportLost = true)
      runCurrent()
      assertEquals(MirrorSession.Connection.Reconnecting("A", 1), session.connection)
      // The user manually selects another target while A's backoff is pending.
      session.connect("B", "B")
      runCurrent()
      assertEquals(MirrorSession.Connection.Connected("B", "B", "nearby"), session.connection)
      assertEquals(2, transport.links.size)
      assertEquals(listOf(1), transport.closesAtOpen[1])
      // A's cancelled retry never dials and never publishes over the new selection.
      advanceTimeBy(120_000)
      runCurrent()
      assertEquals(2, transport.openCount)
      assertEquals(MirrorSession.Connection.Connected("B", "B", "nearby"), session.connection)
      assertTrue(events.none { it is MirrorSession.Connection.Reconnecting && it.attempt > 1 })
      assertEquals("B", events.filterIsInstance<MirrorSession.Connection.Connected>().last().macId)
      assertTrue(transport.links[1].writes.isEmpty() && transport.links[1].attempts.isEmpty())
      session.disconnect()
      advanceUntilIdle()
    } finally {
      Dispatchers.resetMain()
    }
  }
}
