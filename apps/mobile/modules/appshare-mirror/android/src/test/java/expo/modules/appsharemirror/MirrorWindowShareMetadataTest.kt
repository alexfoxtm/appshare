package expo.modules.appsharemirror

import java.io.DataInputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.DelicateCoroutinesApi
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.newSingleThreadContext
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.yield
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The one granted window keeps its grant and picture while the Mac reports a
 * new app or title. The published share must follow the list, and a frame
 * must never re-grant or reset the picture to refresh that metadata.
 */
@OptIn(ExperimentalCoroutinesApi::class, DelicateCoroutinesApi::class)
class MirrorWindowShareMetadataTest {
  @Test
  fun titleChangeRefreshesTheShareWithoutRegrantingThePicture() = onMain {
    val packets = WindowPackets()
    Peer().use { peer ->
      val viewer = Viewer()
      try {
        viewer.open(peer, packets)
        val start = async { viewer.session.shareMacWindowRoute(viewer.owner, viewer.focus) }
        assertPacket(packets.v2Request, withContext(Dispatchers.IO) { peer.read(216) })
        peer.send(2, packets.v2Waiting.toByteArray())
        viewer.awaitChoices()
        val choose = async {
          viewer.session.shareWindowChoiceRoute(viewer.owner, viewer.focus, packets.requestId, packets.choiceId)
        }
        withContext(Dispatchers.IO) { peer.read(202) }
        peer.send(2, packets.v2Approved.toByteArray())
        choose.await()
        val grant = requireNotNull(viewer.session.pictureAccess.ingress)
        assertEquals(71L, grant.window?.windowId)

        viewer.mountSurface()
        viewer.accept(grant, 1, size)
        start.await()
        val frameId = requireNotNull(viewer.session.lastFrame).first
        assertEquals(MirrorSession.Share.SharingWindow("Fixture", "Approved sample", size), viewer.session.share)

        // A list for the same window with a new app and title keeps grant and picture.
        val retitled = MirrorSession.Share.SharingWindow("Fixture Editor", "Draft two", size)
        peer.send(2, packets.retitled.toByteArray())
        viewer.awaitShare(retitled)
        assertSame(grant, viewer.session.pictureAccess.ingress)
        assertEquals(frameId, viewer.session.lastFrame?.first)
        assertEquals(size, (viewer.session.share as MirrorSession.Share.SharingWindow).picture)

        // A frame at the same size refreshes nothing and resets nothing.
        viewer.accept(grant, 2, size)
        assertEquals(retitled, viewer.session.share)
        assertSame(grant, viewer.session.pictureAccess.ingress)
        assertEquals(frameId, viewer.session.lastFrame?.first)

        // A resized frame carries the newest title, not the one at first frame.
        val retitledAgain = MirrorSession.Share.SharingWindow("Fixture Editor", "Draft three", size)
        peer.send(2, packets.retitledAgain.toByteArray())
        viewer.awaitShare(retitledAgain)
        val bigger = MirrorGeometry.Size(1280.0, 960.0)
        viewer.accept(grant, 3, bigger)
        viewer.awaitShare(MirrorSession.Share.SharingWindow("Fixture Editor", "Draft three", bigger))
        assertSame(grant, viewer.session.pictureAccess.ingress)
        assertEquals(frameId, viewer.session.lastFrame?.first)
        assertEquals(bigger, viewer.session.lastFrame?.second)
      } finally {
        viewer.session.disconnect()
      }
    }
  }

  /** One routed viewer over a real socket pair, with the picker flow's packets. */
  private class Viewer {
    val sink = TestDecoder()
    val now = AtomicLong()
    val session = MirrorSession(sink, now::get)
    val binding = MirrorPictureBinding(session, sink)
    val lifetime = MirrorModuleLifetime(retire = { _, _ -> })
    val module = Any()
    lateinit var owner: String
    lateinit var focus: MirrorModuleLifetime.RouteFocus
    private lateinit var peer: Peer
    private var presentation: MirrorPresentation? = null

    init {
      lifetime.create(module, resumed = true)
      session.homeTransport = MirrorHomeTransport(
        object : MirrorHomeRouteSource {
          override fun captureTicket(
            macId: String, revision: String?, deadlineNanos: Long, isCurrent: () -> Boolean,
          ): MirrorHomeRouteSource.Ticket = Ticket(peer)
        },
        MirrorNegotiatedHello("0.7.0", "1", 1, "Fixture", singleWindow = 2),
        binding.pictureSink, 8_000,
      )
    }

    suspend fun open(next: Peer, packets: WindowPackets) {
      peer = next
      val offered = CompletableDeferred<Unit>()
      session.onSources = { if (it.devicePicker) offered.complete(Unit) }
      val foreground = lifetime.foreground(module)
      focus = lifetime.routeFocus(module, requireNotNull(lifetime.beginRouteFocus(module, "saved")))
      owner = session.prepareRoute("saved", foreground)
      session.connectRoute("saved", owner, foreground)
      assertPacket(packets.hello, peer.read(23))
      peer.send(2, packets.v2Offer.toByteArray())
      offered.await()
      assertTrue(session.sources.devicePicker)
    }

    suspend fun awaitChoices() {
      val ready = CompletableDeferred<Unit>()
      session.onSources = { if (it.windowOffer != null) ready.complete(Unit) }
      if (session.sources.windowOffer != null) ready.complete(Unit)
      ready.await()
    }

    /** A mounted presentation whose surface ACKs frames through the real binding. */
    suspend fun mountSurface() {
      val mount = MirrorMount(deliver = {}, hide = {})
      binding.mount(mount)
      binding.borrowChanged(mount, Any(), true)
      presentation = requireNotNull(binding.presentation)
      settle()
    }

    /** Waits for one exact published share; the callback installs before it can change. */
    suspend fun awaitShare(expected: MirrorSession.Share) {
      if (session.share == expected) return
      val reached = CompletableDeferred<Unit>()
      val previous = session.onShare
      session.onShare = {
        if (it == expected) reached.complete(Unit)
        previous?.invoke(it)
      }
      try {
        withTimeout(2_000) { reached.await() }
      } finally {
        session.onShare = previous
      }
    }

    /** Delivers one rendered frame exactly as the platform callback does. */
    suspend fun accept(grant: MirrorSession.PictureGrant, sequence: Long, size: MirrorGeometry.Size) {
      val shown = requireNotNull(presentation)
      val rendered = MirrorRendered(
        grant, shown.attachment, size, session.pictureAccess.ingressGeneration,
        readinessGeneration = binding.readiness) { true }
      session.acceptRendered(grant, shown, sequence, rendered)
      settle()
    }
  }

  private class Ticket(private val peer: Peer) : MirrorHomeRouteSource.Ticket {
    override fun cancel() {}

    override fun open(): MirrorHomeRouteSource.Link = object : MirrorHomeRouteSource.Link {
      override fun socketIfCurrent(): Socket = peer.client
      override fun close() {
        peer.client.close()
      }
    }
  }

  private class TestDecoder : MirrorSink, MirrorFrameDecoder by UnavailableFrameDecoder() {
    override val attachmentLedger = MirrorAttachmentLedger()
    override var onRendered: MirrorRenderObserver? = null
    override var onKeyframeRequest: (() -> Unit)? = null
    override var onTerminalError: ((MirrorDecoderError) -> Unit)? = null

    override fun shutdown(onReleased: ((Boolean) -> Unit)?) = true
    override fun beginShare(share: Any) {}
    override fun endShare(share: Any) = true
    override fun submit(share: Any, kind: MirrorWireKind, payload: ByteArray, keyframe: Boolean?): Boolean = true
  }

  private class WindowPackets {
    val requestId = "10000000-0000-4000-8000-000000000001"
    private val launch = "70000000-0000-4000-8000-000000000007"
    private val waitingId = "20000000-0000-4000-8000-000000000002"
    private val generation = "30000000-0000-4000-8000-000000000003"
    private val fresh = "50000000-0000-4000-8000-000000000005"
    private val fresher = "80000000-0000-4000-8000-000000000008"
    val choiceId = "60000000-0000-4000-8000-000000000006"
    val hello = """{"appVersion":"0.7.0","build":"1","protocol":1,"device":"Fixture","viewerModes":1,"singleWindow":2}"""
    val v2Request = """{"mode":"windows","generation":"$requestId","singleWindow":2}"""
    private val mac = """"macName":"Fixture Mac","protocol":1,"scopedWindow":true,"launchID":"$launch""""
    private val idle = """$mac,"active":{"none":{}},"windows":[]"""
    val v2Offer = """
      {$idle,"viewerModes":{"generation":"$requestId","offered":["mirror","windows"],
        "singleWindow":{"version":2,"phase":"offered"}}}
    """
    val v2Waiting = """
      {$idle,"viewerModes":{"generation":"$waitingId","offered":["windows"],
        "singleWindow":{"version":2,"phase":"pending","request":"$requestId",
          "choices":[{"id":"$choiceId","app":"Fixture","title":"Approved sample"}]}}}
    """
    private fun approved(nextGeneration: String, nextApp: String, nextTitle: String): String = """
      {$mac,"active":{"window":{"_0":71}},
       "windows":[{"id":71,"title":"$nextTitle","appName":"$nextApp","bundleID":"example.fixture",
         "width":640,"height":480}],
       "viewerModes":{"generation":"$nextGeneration","offered":["windows"],"active":"windows",
        "singleWindow":{"version":2,"phase":"granted","request":"$requestId",
          "windowId":71,"pictureScope":"$choiceId"}}}
    """
    val v2Approved = approved(generation, "Fixture", "Approved sample")
    val retitled = approved(fresh, "Fixture Editor", "Draft two")
    val retitledAgain = approved(fresher, "Fixture Editor", "Draft three")
  }

  private class Peer : AutoCloseable {
    private val localhost = InetAddress.getByName("127.0.0.1")
    val client: Socket
    private val host: Socket
    private val input: DataInputStream

    init {
      ServerSocket(0, 1, localhost).use { server ->
        client = Socket(localhost, server.localPort)
        host = server.accept()
      }
      host.soTimeout = 2_000
      input = DataInputStream(host.getInputStream())
    }

    fun read(kind: Int): JSONObject {
      val header = ByteArray(14)
      input.readFully(header)
      assertEquals(kind, header[0].toInt() and 255)
      val payload = ByteArray(ByteBuffer.wrap(header).getInt(10))
      input.readFully(payload)
      return JSONObject(payload.toString(Charsets.UTF_8))
    }

    fun send(kind: Int, bytes: ByteArray) {
      host.getOutputStream().write(header(kind, bytes.size) + bytes)
    }

    private fun header(kind: Int, size: Int): ByteArray =
      ByteBuffer.allocate(14).put(kind.toByte()).putLong(0).put(0).putInt(size).array()

    override fun close() {
      client.close()
      host.close()
    }
  }

  private fun onMain(test: suspend kotlinx.coroutines.CoroutineScope.() -> Unit) {
    newSingleThreadContext("fixture-main").use { main ->
      Dispatchers.setMain(main)
      try {
        runBlocking(main) { withTimeout(10_000, test) }
      } finally {
        Dispatchers.resetMain()
      }
    }
  }

  private companion object {
    val size = MirrorGeometry.Size(640.0, 480.0)

    /** Runs every Main task queued before the call, so an absent event is absent. */
    suspend fun settle() {
      repeat(8) { yield() }
    }

    fun assertPacket(json: String, actual: JSONObject) {
      val expected = JSONObject(json)
      assertEquals(expected.length(), actual.length())
      for (key in expected.keys()) assertEquals(expected.get(key), actual.get(key))
    }
  }
}
