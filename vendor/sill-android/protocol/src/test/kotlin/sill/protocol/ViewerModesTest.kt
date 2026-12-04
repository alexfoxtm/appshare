package sill.protocol

import java.io.ByteArrayOutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.TimeUnit
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class ViewerModesTest {
    private val generation = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
    private val nextGeneration = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
    private val available = parseList(
        ""","viewerModes":{"generation":"$generation","offered":["mirror","windows"],"active":"windows","note":"Ready"}""",
    )
    private val state = requireNotNull(available.viewerModes)

    @Test fun negotiatesAndSendsTheExactCurrentOffer() = withFixture { fixture ->
        assertEquals(1, Payloads.hello("1", "1", "Fixture", viewerModes = true)["viewerModes"])
        assertFalse("viewerModes" in Payloads.hello("1", "1", "Fixture"))
        assertEquals(ViewerModes.State(generation, setOf("mirror", "windows"), "windows", "Ready"), state)
        fixture.publish(available)
        assertTrue(fixture.session.requestViewerMode("mirror", state))
        val packet = fixture.messages().single()
        assertEquals(216, packet.kind)
        assertTrue(packet.payload.size <= 256)
        assertEquals(mapOf("generation" to generation, "mode" to "mirror"), Json.parseObject(packet.payload))
    }

    @Test fun refusesMalformedOrRetiredOffersAndDropsQueuedRequests() {
        assertNull(parseList("").viewerModes)
        assertNull(parseList(""","viewerModes":{"generation":"${generation.uppercase()}","offered":["mirror"]}""").viewerModes)
        assertNull(parseList(""","viewerModes":{"generation":"$generation","offered":["mirror","extra"]}""").viewerModes)
        assertNotNull(parseList(""","viewerModes":{"generation":"$generation","offered":["terminal"]}""").viewerModes)
        withFixture(localNegotiated = false) { fixture ->
            fixture.publish(available)
            assertNull(fixture.session.windowList?.viewerModes)
            assertFalse(fixture.session.requestViewerMode("mirror", state))
        }
        withFixture { fixture ->
            val release = CountDownLatch(1)
            fixture.writer.execute { release.await(5, TimeUnit.SECONDS) }
            val session = fixture.session
            try {
                fixture.publish(available)
                assertFalse(session.requestViewerMode("terminal", state))
                assertTrue(session.requestViewerMode("mirror", state))
                val next = available.copy(viewerModes = state.copy(generation = nextGeneration))
                fixture.publish(next)
                assertFalse(session.requestViewerMode("mirror", state))
                fixture.publish(available)
                assertTrue(session.requestViewerMode("mirror", state))
                fixture.publish(available.copy(locked = true, viewerModes = null))
                assertFalse(session.requestViewerMode("mirror", state))
                fixture.publish(available)
                assertTrue(session.requestViewerMode("mirror", state))
                session.setViewerModeForeground(false)
                assertFalse(session.requestViewerMode("mirror", state))
                session.setViewerModeForeground(true)
                assertTrue(session.requestViewerMode("mirror", state))
                session.setBackgroundPaused(true)
                assertFalse(session.requestViewerMode("mirror", state))
                session.setBackgroundPaused(false)
            } finally {
                release.countDown()
            }
            assertTrue(fixture.messages().isEmpty())

            val stopRelease = CountDownLatch(1)
            fixture.writer.execute { stopRelease.await(5, TimeUnit.SECONDS) }
            try {
                assertTrue(session.requestViewerMode("mirror", state))
                session.close()
                assertFalse(session.requestViewerMode("mirror", state))
            } finally {
                stopRelease.countDown()
            }
            assertTrue(fixture.writer.awaitTermination(5, TimeUnit.SECONDS))
            assertTrue(fixture.output.size() == 0)
        }
    }

    @Test fun scopedMirrorAdmitsPicturesAndReadOnlyGalleryForTheCurrentGeneration() {
        val offer = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
        val id = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
        val request = WindowPicker.requestBody(previews = true)
        val page = assertNotNull(WindowPicker.requestPageBody(1, offer))
        val query = assertNotNull(WindowPicker.requestQueryBody(offer, "Notes"))
        val cancel = WindowPicker.cancelPreviewsBody()
        val choose = assertNotNull(WindowPicker.chooseBody(offer, id))
        val preview = (offer + id).toByteArray() + byteArrayOf(0xff.toByte(), 0xd8.toByte())
        val picker = """{"version":1,"state":"ready","offer":"$offer","pageCount":2,"previews":1,"search":1,
            "choices":[{"id":"$id","app":"Notes","title":"Draft","kind":"window"}]}"""
        fun publish(fixture: Fixture, mode: String = "mirror", token: String? = generation, locked: Boolean = false): WindowList {
            val modes = token?.let { ""","viewerModes":{"generation":"$it","offered":["mirror","windows"],"active":"$mode"}""" }.orEmpty()
            fixture.receive(Kind.WINDOW_LIST, """{"active":{"desktop":{}},"launchID":"fixture","scopedWindow":true,
                "locked":$locked,"windowPicker":$picker$modes}""".toByteArray())
            return assertNotNull(fixture.session.windowList)
        }
        fun media(fixture: Fixture) {
            fixture.receive(Kind.PARAMETER_SETS, byteArrayOf(4, 1, 0, 2, 0x42, 1))
            fixture.receive(Kind.FRAME, byteArrayOf(1))
            fixture.receive(Kind.PICKER_PREVIEW, preview)
        }

        withFixture { fixture ->
            val session = fixture.session
            val mirror = publish(fixture)
            assertTrue(session.admitsViewerMirror(mirror))
            assertFalse(session.admitsViewerMirror(mirror.copy()))
            assertFalse(WindowPicker.canSend(mirror))
            assertTrue(WindowPicker.canSend(mirror, mirrorGallery = true))
            val chooser = WindowChoice()
            chooser.observe(mirror, 1, true, "mac", mirrorGallery = session.admitsViewerMirror(mirror))
            assertEquals(listOf(id), chooser.choices(2).map { it.id })
            assertNull(chooser.choose(id, 2))
            assertTrue(session.sendWindowPicker(request))
            assertTrue(session.sendWindowPicker(page))
            assertTrue(session.sendWindowPicker(query))
            assertTrue(session.sendWindowPicker(cancel))
            assertFalse(session.sendWindowPicker(choose))
            assertFalse(session.sendWindowPicker(assertNotNull(WindowPicker.requestPageBody(1, generation))))
            media(fixture)
            val expectedMedia = listOf(Kind.PARAMETER_SETS, Kind.FRAME, Kind.PICKER_PREVIEW)
            assertEquals(expectedMedia, fixture.received)
            assertEquals(listOf("request", "request", "request", "cancelPreviews"),
                fixture.messages().map { WindowPicker.readCommand(it.payload) })

            val release = CountDownLatch(1)
            fixture.writer.execute { release.await(5, TimeUnit.SECONDS) }
            try {
                assertTrue(session.sendWindowPicker(page))
                val replacement = publish(fixture, token = nextGeneration)
                assertFalse(session.admitsViewerMirror(mirror))
                assertTrue(session.admitsViewerMirror(replacement))
                assertTrue(chooser.observe(replacement, 3, true, "mac", mirrorGallery = true))
                assertNull(chooser.choose(id, 4))
            } finally {
                release.countDown()
            }
            assertEquals(4, fixture.messages().size)

            assertFalse(session.admitsViewerMirror(publish(fixture, mode = "windows")))
            media(fixture)
            assertFalse(session.admitsViewerMirror(publish(fixture, locked = true)))
            media(fixture)
            assertFalse(session.admitsViewerMirror(publish(fixture, token = generation.uppercase())))
            media(fixture)
            assertFalse(session.admitsViewerMirror(publish(fixture, token = null)))
            assertFalse(session.sendWindowPicker(request))
            media(fixture)
            val beforeStop = publish(fixture)
            session.close()
            assertFalse(session.admitsViewerMirror(beforeStop))
            media(fixture)
            assertEquals(expectedMedia, fixture.received)
        }

        withFixture(localNegotiated = false) { fixture ->
            assertFalse(fixture.session.admitsViewerMirror(publish(fixture)))
            assertFalse(fixture.session.sendWindowPicker(request))
            media(fixture)
            assertTrue(fixture.received.isEmpty())
        }
    }

    private fun parseList(extra: String): WindowList = requireNotNull(
        WindowList.parse("""{"windows":[],"active":{"none":{}},"launchID":"fixture"$extra}""".toByteArray()),
    )

    private fun withFixture(localNegotiated: Boolean = true, test: (Fixture) -> Unit) {
        val fixture = Fixture(localNegotiated)
        try {
            test(fixture)
        } finally {
            fixture.session.close()
        }
    }

    private class Fixture(localNegotiated: Boolean) {
        val received = mutableListOf<Int>()
        val session = Session(Target("fixture.local", 1, ByteArray(32)), DeviceIdentity.generate(),
            "Fixture", "1", "1", object : SessionListener {
                override fun onParameterSets(sets: ParameterSets) { received.add(Kind.PARAMETER_SETS) }
                override fun onFrame(payload: ByteArray, keyframe: Boolean, hostTimestamp: Double) { received.add(Kind.FRAME) }
                override fun onPickerPreview(shot: PickerPreviews.Shot) { received.add(Kind.PICKER_PREVIEW) }
            }).apply { autoDesktop = false }
        val output = ByteArrayOutputStream()
        val writer = field("writer").get(session) as ExecutorService
        private val receive = Session::class.java.getDeclaredMethod("onWindowList", WindowList::class.java)
            .apply { isAccessible = true }
        private val handle = Session::class.java.getDeclaredMethod("handle", Message::class.java)
            .apply { isAccessible = true }

        init {
            field("supportsViewerModes").setBoolean(session, localNegotiated)
            field("out").set(session, output)
        }

        fun publish(list: WindowList) {
            receive.invoke(session, list)
        }

        fun receive(kind: Int, payload: ByteArray) {
            handle.invoke(session, Message(kind, Wire.now(), false, payload))
        }

        fun messages(): List<Message> {
            writer.submit {}.get(5, TimeUnit.SECONDS)
            val reader = MessageReader(output.toByteArray().inputStream())
            return generateSequence(reader::next).toList()
        }

        private fun field(name: String) = Session::class.java.getDeclaredField(name).apply { isAccessible = true }
    }
}
