package sill.protocol

import java.io.ByteArrayOutputStream
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.TimeUnit
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class MacTerminalTest {
    private val id = UUID.fromString("01234567-89ab-4cde-8f01-234567890abc")
    private val size = MacTerminal.Size(120, 40)
    private fun host(op: Int, token: UUID = id, body: ByteArray = byteArrayOf()) =
        byteArrayOf(op.toByte()) + token.toString().toByteArray(Charsets.US_ASCII) + body

    @Test fun pairedTerminalSendsBinaryFramesAndPreservesExactHostEventsThroughExit() = Fixture().use { f ->
        assertEquals(1, Payloads.hello("0.6.2", "1", "fixture", macTerminal = true)["macTerminal"])
        assertNull(Payloads.hello("0.6.2", "1", "fixture")["macTerminal"])
        assertTrue(f.session.openMacTerminal(id, size))
        assertFalse(f.session.inputMacTerminal(id, byteArrayOf(3)))
        assertFalse(f.session.resizeMacTerminal(id, MacTerminal.Size(360, 120)))
        assertEquals(1, f.frames().size)
        f.receive(host(2))
        assertTrue(f.session.resizeMacTerminal(id, MacTerminal.Size(360, 120)))
        val frames = f.frames()
        assertContentEquals(host(1, body = byteArrayOf(0, 120, 0, 40)), frames[0])
        assertContentEquals(host(5, body = byteArrayOf(1, 104, 0, 120)), frames[1])
        val unicode = "日本語🙂".toByteArray(Charsets.UTF_8)
        val large = ByteArray(4095) + unicode
        assertTrue(f.session.inputMacTerminal(id, large))
        val input = f.frames().drop(2)
        assertEquals(listOf(4133, 37 + large.size - 4096), input.map { it.size })
        assertContentEquals(host(3, body = large.copyOfRange(0, 4096)), input[0])
        assertContentEquals(large, input.flatMap { it.drop(37) }.toByteArray())
        f.receive(host(4, body = unicode))
        f.receive(host(7, body = byteArrayOf(0)))
        assertEquals(MacTerminal.Event.Opened(id), f.events[0])
        assertContentEquals(unicode, (f.events[1] as MacTerminal.Event.Output).bytes)
        assertEquals(MacTerminal.Event.Ended(id, MacTerminal.EndReason.EXITED), f.events[2])
        assertTrue(f.session.hasMacTerminalExited(id))
        assertFalse(f.session.inputMacTerminal(id, unicode))
        f.session.closeMacTerminal(id)
        assertFalse(f.session.isMacTerminalCurrent(id))
        assertEquals(4, f.frames().size)
    }

    @Test fun rejectsMalformedAndStaleFramesAndDiscardsQueuedInputAcrossRevocation() {
        assertFailsWith<Wire.TooLarge> {
            MessageReader(Wire.encode(Kind.MAC_TERMINAL, ByteArray(4134)).inputStream()).next()
        }
        for (payload in listOf(
            host(1, body = byteArrayOf(0, 2, 0, 2)),
            host(2, body = byteArrayOf(0)),
            host(4),
            host(7, body = byteArrayOf(8)),
            host(2).also { it[11] = 'A'.code.toByte() },
        )) assertNull(MacTerminal.readEvent(payload))

        Fixture(paired = false).use {
            assertFalse(it.session.openMacTerminal(id, size))
            assertTrue(it.frames().isEmpty())
        }
        Fixture().use { f ->
            f.publish(f.offer.copy(macTerminal = null))
            assertFalse(f.session.openMacTerminal(id, size))
            f.publish(f.offer)
            assertTrue(f.session.openMacTerminal(id, size))
            f.frames()
            f.receive(host(4, body = byteArrayOf(1))) // No bytes before Opened.
            f.receive(host(2, UUID.randomUUID()))
            f.receive(host(2))
            f.receive(host(2))
            val unblock = CountDownLatch(1)
            f.writer.execute { unblock.await(5, TimeUnit.SECONDS) }
            try {
                assertTrue(f.session.inputMacTerminal(id, byteArrayOf(3)))
                f.publish(f.offer.copy(locked = true))
                f.publish(f.offer)
                assertFalse(f.session.isMacTerminalCurrent(id))
                f.receive(host(4, body = byteArrayOf(2)))
                val next = UUID.randomUUID()
                assertTrue(f.session.openMacTerminal(next, size))
                f.receive(host(7, body = byteArrayOf(1))) // A stale Ended cannot affect the next request.
                assertTrue(f.session.isMacTerminalCurrent(next))
                assertEquals(listOf<MacTerminal.Event>(MacTerminal.Event.Opened(id)), f.events)
            } finally {
                unblock.countDown()
            }
            assertEquals(listOf(1, 6, 1), f.frames().map { it[0].toInt() })
        }
    }

    @Test fun resumeReplayPrecedesInputAndHideKeepsCloseExplicit() = Fixture().use { f ->
        val hello = Payloads.hello("0.6.2", "1", "fixture", macTerminal = true)
        assertEquals(MacTerminal.RESUME_GENERATION, hello["macTerminalResume"])
        assertFalse(f.session.canResumeMacTerminal())
        f.publish(f.offer.copy(macTerminalResume = MacTerminal.RESUME_GENERATION))
        assertTrue(f.session.canResumeMacTerminal())
        assertTrue(f.session.openMacTerminal(id, size))
        f.frames()
        val history = "same shell".toByteArray()
        f.receive(host(4, body = history))
        assertContentEquals(history, (f.events.single() as MacTerminal.Event.Output).bytes)
        assertFalse(f.session.inputMacTerminal(id, byteArrayOf(3)))
        f.receive(host(2))
        f.session.closeMacTerminal(id)
        assertContentEquals(host(8), f.frames().last())
        val next = UUID.randomUUID()
        assertTrue(f.session.openMacTerminal(next, size))
        f.frames()
        f.receive(host(4, body = byteArrayOf(1)))
        assertEquals(2, f.events.size)
        f.receive(host(2, next))
        assertTrue(f.session.endMacTerminal(next))
        assertContentEquals(host(6, next), f.frames().last())
    }

    @Test fun pauseDropsQueuedInputAndRetainsTheAttachment() = Fixture().use { f ->
        assertTrue(f.session.openMacTerminal(id, size))
        f.frames()
        f.receive(host(2))
        val unblock = CountDownLatch(1)
        f.writer.execute { unblock.await(5, TimeUnit.SECONDS) }
        try {
            assertTrue(f.session.inputMacTerminal(id, byteArrayOf(1)))
            f.session.setMacTerminalInputForeground(false)
            assertFalse(f.session.inputMacTerminal(id, byteArrayOf(2)))
            assertTrue(f.session.isMacTerminalCurrent(id))
            f.session.setMacTerminalInputForeground(true)
            assertTrue(f.session.inputMacTerminal(id, byteArrayOf(3)))
        } finally {
            unblock.countDown()
        }
        val frames = f.frames()
        assertEquals(2, frames.size)
        assertContentEquals(host(3, body = byteArrayOf(3)), frames.last())
    }

    @Test fun persistenceUsesSavedShellIdOnAFreshConnectionAndFencesMisses() {
        val sessionId = UUID.fromString("fedcba98-7654-4321-9876-543210fedcba")
        val start = MacTerminal.Attachment(sessionId, reattach = false)
        val reattach = start.copy(reattach = true)
        val hello = Payloads.hello("0.6.2", "1", "fixture", macTerminal = true)
        assertEquals(MacTerminal.PERSISTENCE_GENERATION, hello["macTerminalPersistence"])
        val body = byteArrayOf(0, 120, 0, 40) + sessionId.toString().toByteArray(Charsets.US_ASCII)
        Fixture().use { first ->
            assertFalse(first.session.openMacTerminal(id, size, start))
            val offer = first.offer.copy(macTerminalResume = 1, macTerminalPersistence = 1)
            first.publish(offer.copy(macTerminalResume = null))
            assertFalse(first.session.openMacTerminal(id, size, start))
            first.publish(offer)
            assertTrue(first.session.openMacTerminal(id, size, start))
            assertContentEquals(host(9, body = body), first.frames().single())
            first.receive(host(7, body = byteArrayOf(7))) // Missing is only a reattach response.
            assertTrue(first.events.isEmpty())
        }
        Fixture().use { reopened ->
            val next = UUID.randomUUID()
            reopened.publish(reopened.offer.copy(macTerminalResume = 1, macTerminalPersistence = 1))
            assertTrue(reopened.session.openMacTerminal(next, size, reattach))
            assertContentEquals(host(10, next, body), reopened.frames().single())
            reopened.receive(host(4, next, byteArrayOf(42)))
            assertFalse(reopened.session.inputMacTerminal(next, byteArrayOf(3)))
            reopened.receive(host(7, id, byteArrayOf(7)))
            assertEquals(1, reopened.events.size)
            reopened.receive(host(7, next, byteArrayOf(7)))
            assertEquals(MacTerminal.Event.Ended(next, MacTerminal.EndReason.MISSING), reopened.events.last())
            assertFalse(reopened.session.inputMacTerminal(next, byteArrayOf(3)))
            reopened.session.closeMacTerminal(next)
            assertEquals(1, reopened.frames().size)
        }
    }

    private class Fixture(paired: Boolean = true) : AutoCloseable {
        val events = mutableListOf<MacTerminal.Event>()
        val session = Session(Target("127.0.0.1", 1, if (paired) ByteArray(32) else null),
            DeviceIdentity.generate(), "Fixture", "0.6.2", "1", object : SessionListener {
                override fun onMacTerminal(event: MacTerminal.Event) { events.add(event) }
            }, macTerminalSupported = true)
        val offer = WindowList.parse("""{"macTerminal":1,"launchID":"fixture"}""".toByteArray())!!
        private val output = ByteArrayOutputStream()
        val writer = Session::class.java.getDeclaredField("writer").apply { isAccessible = true }
            .get(session) as ExecutorService
        private val list = Session::class.java.getDeclaredMethod("onWindowList", WindowList::class.java)
            .apply { isAccessible = true }
        private val message = Session::class.java.getDeclaredMethod("handle", Message::class.java)
            .apply { isAccessible = true }

        init {
            session.autoDesktop = false
            Session::class.java.getDeclaredField("out").apply { isAccessible = true }.set(session, output)
            publish(offer)
        }

        fun publish(windows: WindowList) { list.invoke(session, windows) }

        fun receive(payload: ByteArray) {
            message.invoke(session, MessageReader(Wire.encode(Kind.MAC_TERMINAL, payload).inputStream()).next())
        }

        fun frames(): List<ByteArray> {
            writer.submit {}.get(5, TimeUnit.SECONDS)
            val reader = MessageReader(output.toByteArray().inputStream())
            return generateSequence(reader::next).map {
                assertEquals(Kind.MAC_TERMINAL, it.kind)
                it.payload
            }.toList()
        }

        override fun close() = session.close()
    }
}
