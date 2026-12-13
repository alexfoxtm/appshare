package sill.protocol

import java.io.ByteArrayOutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class TerminalInputSendTest {
    @Test fun ordersCommittedUnicodeKeysAndAtomicShortcuts() = withFixture { fixture ->
        val committed = Composer.typeEvent("日本語🙂")!!
        val space = Composer.typeEvent(" ")!!
        val backspace = listOf(Input.key(0x2a, true, 0), Input.key(0x2a, false, 0))
        val enter = Composer.enterEvents()
        val shortcut = Input.terminalShortcut(TerminalShortcut.TMUX_SPLIT_HORIZONTAL)
        assertEquals(mapOf("terminalShortcut" to mapOf("_0" to "tmuxSplitHorizontal")), shortcut)
        assertEquals(0x05, TerminalShortcut.controlUsage('B', extras = true))
        assertEquals(0x06, TerminalShortcut.controlUsage('c', extras = false))
        assertTrue(fixture.session.sendTerminalInput(fixture.list, listOf(committed)) { true })
        assertTrue(fixture.session.sendTerminalInput(fixture.list, listOf(space)) { true })
        assertTrue(fixture.session.sendTerminalInput(fixture.list, backspace) { true })
        assertTrue(fixture.session.sendTerminalInput(fixture.list, listOf(shortcut)) { true })
        assertTrue(fixture.session.sendTerminalInput(fixture.list, enter) { true })
        assertEquals((listOf(committed, space) + backspace + shortcut + enter).map(Json::bytes).map { it.decodeToString() }, fixture.payloads())
    }

    @Test fun discardsOperationsAfterGrantRevocationOrInputRetirement() = withFixture { fixture ->
        val release = CountDownLatch(1)
        fixture.writer.execute { release.await(5, TimeUnit.SECONDS) }
        val committed = listOf(Composer.typeEvent("fixture")!!)
        val unchangedGrant = Input.text("ordinary text survives an extras update")
        val shortcut = listOf(Input.terminalShortcut(TerminalShortcut.TMUX_NEXT_PANE))
        val ctrlB = Input.key(0x05, true, Modifiers.CONTROL)
        val legacy = fixture.list.copy(terminalKeyExtras = null)
        assertFalse(HostScope.acceptsRemoteInput(legacy, ctrlB))
        assertFalse(HostScope.acceptsRemoteInput(fixture.list.copy(locked = true), shortcut.single()))
        for (letter in "jmoqs%") assertEquals(null, TerminalShortcut.controlUsage(letter, extras = true))
        try {
            assertTrue(fixture.session.sendTerminalInput(fixture.list, committed) { true })
            fixture.publish(fixture.list.copy(terminalInput = 0))
            assertFalse(fixture.session.sendTerminalInput(fixture.list, committed) { true })
            fixture.publish(fixture.list)
            assertTrue(fixture.session.sendTerminalInput(fixture.list, shortcut) { true })
            assertTrue(fixture.session.sendTerminalInput(fixture.list, listOf(unchangedGrant)) { true })
            fixture.publish(legacy)
            assertFalse(fixture.session.sendTerminalInput(fixture.list, shortcut) { true })
            fixture.publish(fixture.list)
            val inputLive = AtomicBoolean(true)
            assertTrue(fixture.session.sendTerminalInput(fixture.list, committed, inputLive::get))
            inputLive.set(false)
        } finally {
            release.countDown()
        }
        assertEquals(listOf(Json.bytes(unchangedGrant).decodeToString()), fixture.payloads())
        withFixture(paired = false) { unpaired ->
            assertFalse(TerminalShortcut.offered(unpaired.session.windowList))
            assertFalse(unpaired.session.sendTerminalInput(unpaired.list, shortcut) { true })
        }
    }

    @Test fun scopeOnTheSamePictureRequestsAKeyframeAndGatesInput() = withFixture { fixture ->
        val scope = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
        val sibling = fixture.list.windows.single().copy(id = 10)
        val upgraded = fixture.list.copy(windows = fixture.list.windows + sibling, scopedWindowSwitch = scope)
        val click = Input.pointer(PointerAction.LEFT_UP, 0.4, 0.6)
        val text = Input.text("fixture")
        fixture.publish(upgraded)
        fixture.session.input(click, scope)
        assertFalse(fixture.session.sendTerminalInput(upgraded, listOf(text)) { true })
        assertFalse(fixture.session.selectScopedWindow(fixture.list, sibling.id))
        assertTrue(fixture.session.selectScopedWindow(upgraded, sibling.id))
        fixture.frame(keyframe = false)
        fixture.session.input(click, scope)

        val beforeKeyframe = fixture.messages()
        assertEquals(listOf(Kind.KEYFRAME_REQUEST, Kind.SELECT_SOURCE), beforeKeyframe.map { it.kind })
        assertEquals(Json.bytes(WindowPicker.scopedSelection(upgraded, sibling.id)).decodeToString(),
            beforeKeyframe.last().payload.decodeToString())

        fixture.frame(keyframe = true)
        fixture.session.input(click, scope)
        assertTrue(fixture.session.sendTerminalInput(upgraded, listOf(text)) { true })
        val afterKeyframe = fixture.messages().drop(beforeKeyframe.size)
        assertEquals(listOf(Kind.INPUT, Kind.INPUT), afterKeyframe.map { it.kind })
        assertEquals(listOf(click, text).map { Json.bytes(WindowPicker.scopedPayload(it, scope)).decodeToString() },
            afterKeyframe.map { it.payload.decodeToString() })
    }

    private fun withFixture(paired: Boolean = true, test: (Fixture) -> Unit) {
        val fixture = Fixture(paired)
        try {
            test(fixture)
        } finally {
            fixture.session.close()
        }
    }

    private class Fixture(paired: Boolean) {
        val session = Session(Target("127.0.0.1", 1, if (paired) ByteArray(32) else null), DeviceIdentity.generate(),
            "Android fixture", "0.1", "1", object : SessionListener {})
        val list = WindowList.parse(
            """{"windows":[{"id":9,"bundleID":"com.googlecode.iterm2"}],"active":{"window":{"_0":9}},"launchID":"fixture","scopedWindow":true,"terminalInput":1,"terminalKeyExtras":1}"""
                .toByteArray(),
        )!!
        private val output = ByteArrayOutputStream()
        val writer = Session::class.java.getDeclaredField("writer").let {
            it.isAccessible = true
            it.get(session) as ExecutorService
        }
        private val receiveList = Session::class.java.getDeclaredMethod("onWindowList", WindowList::class.java).apply {
            isAccessible = true
        }

        init {
            Session::class.java.getDeclaredField("out").apply {
                isAccessible = true
                set(session, output)
            }
            publish(list)
        }

        fun publish(list: WindowList) {
            receiveList.invoke(session, list)
        }

        fun frame(keyframe: Boolean) {
            val message = MessageReader(Wire.encode(Kind.FRAME, keyframe = keyframe).inputStream()).next()!!
            Session::class.java.getDeclaredMethod("handle", message.javaClass).apply { isAccessible = true }
                .invoke(session, message)
        }

        fun messages() = run {
            writer.submit {}.get(5, TimeUnit.SECONDS)
            val reader = MessageReader(output.toByteArray().inputStream())
            generateSequence(reader::next).toList()
        }

        fun payloads(): List<String> = messages().map {
            assertEquals(Kind.INPUT, it.kind)
            it.payload.decodeToString()
        }
    }
}
