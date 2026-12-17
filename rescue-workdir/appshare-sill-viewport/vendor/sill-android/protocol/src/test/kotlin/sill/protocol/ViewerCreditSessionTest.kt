package sill.protocol

import java.io.ByteArrayOutputStream
import java.io.PipedInputStream
import java.io.PipedOutputStream
import java.net.Socket
import java.nio.ByteBuffer
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull

class ViewerCreditSessionTest {
    @Test fun flushesLastCreditWithoutAHeartbeatOrMoreData() = CreditFixture().use { fixture ->
        fixture.acknowledge()
        assertEquals(0L, fixture.nextAck())

        fixture.updateCredit {
            fixture.creditOffset.setLong(fixture.session, 4096)
            fixture.acknowledgeInsideInterval()
            fixture.creditOffset.setLong(fixture.session, 8192)
            fixture.acknowledgeInsideInterval()
            assertEquals(listOf(24_999_999L), fixture.scheduledDelays)
        }
        assertEquals(8192L, fixture.nextAck())
        assertNull(fixture.sent.poll(80, TimeUnit.MILLISECONDS))
    }

    @Test fun endingSessionDiscardsPendingCredit() = CreditFixture().use { fixture ->
        fixture.acknowledge()
        assertEquals(0L, fixture.nextAck())

        fixture.updateCredit {
            fixture.creditOffset.setLong(fixture.session, 4096)
            fixture.acknowledgeInsideInterval()
            fixture.session.close()
        }
        assertNull(fixture.sent.poll(100, TimeUnit.MILLISECONDS))
    }

    /** Exercise the session's real timer and writer without starting its periodic ping. */
    private class CreditFixture : AutoCloseable {
        val sent = LinkedBlockingQueue<Long>()
        val session = Session(Target("embedded", 1, ByteArray(32)), DeviceIdentity.generate(),
            "Credit fixture", "0.1", "1", object : SessionListener {})
        val scheduledDelays = mutableListOf<Long>()
        private val lock = field("creditLock").get(session)
        private val lastAck = field("creditLastAck")
        val creditOffset = field("creditOffset")
        private val flush = Session::class.java
            .getDeclaredMethod("sendViewerCredit", Long::class.javaPrimitiveType, Boolean::class.javaPrimitiveType)
            .apply { isAccessible = true }

        init {
            field("timers").set(session, object : ScheduledThreadPoolExecutor(1, { task ->
                Thread(task, "credit-fixture-timer").apply { isDaemon = true }
            }) {
                override fun schedule(command: Runnable, delay: Long, unit: TimeUnit): ScheduledFuture<*> {
                    scheduledDelays.add(unit.toNanos(delay))
                    return super.schedule(command, delay, unit)
                }
            })
            field("out").set(session, object : ByteArrayOutputStream() {
                override fun flush() {
                    val message = MessageReader(toByteArray().inputStream()).next()!!
                    assertEquals(Kind.VIEWER_CREDIT, message.kind)
                    sent.add(ByteBuffer.wrap(message.payload).long)
                    reset()
                }
            })
        }

        fun acknowledge() = updateCredit { flush.invoke(session, System.nanoTime(), true) }
        fun acknowledgeInsideInterval() { flush.invoke(session, lastAck.getLong(session) + 1, false) }
        fun updateCredit(block: () -> Unit) = synchronized(lock, block)
        fun nextAck() = assertNotNull(sent.poll(3, TimeUnit.SECONDS), "trailing byte credit")
        override fun close() = session.close()

        private fun field(name: String) = Session::class.java.getDeclaredField(name).apply { isAccessible = true }
    }

    @Test fun confirmsEveryWireByteAndRecoversFromStaleDeltas() {
        val input = PipedInputStream(4096)
        val host = PipedOutputStream(input)
        val sent = LinkedBlockingQueue<Message>()
        val viewerFrames = LinkedBlockingQueue<Int>()
        val session = Session(Target("embedded", 1, ByteArray(32)), DeviceIdentity.generate(),
            "Android fixture", "0.1", "1", object : SessionListener {
                override fun onFrame(payload: ByteArray, keyframe: Boolean, hostTimestamp: Double) {
                    viewerFrames.add(payload.first().toInt())
                }
            })
        val fixtureSocket = object : Socket() {
            override fun getInputStream() = input
            override fun close() = input.close()
        }
        val output = object : ByteArrayOutputStream() {
            override fun flush() {
                sent.add(MessageReader(toByteArray().inputStream()).next()!!)
                reset()
            }
        }
        for ((name, value) in listOf("socket" to fixtureSocket, "out" to output)) {
            Session::class.java.getDeclaredField(name).apply { isAccessible = true }.set(session, value)
        }
        fun next(kind: Int, matches: (Message) -> Boolean = { true }): Message {
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(4)
            while (true) {
                val remaining = deadline - System.nanoTime()
                val message = assertNotNull(sent.poll(remaining.coerceAtLeast(0), TimeUnit.NANOSECONDS), "kind $kind")
                if (message.kind == kind && matches(message)) return message
            }
        }
        fun frame(index: Int, keyframe: Boolean, age: Double = 2.0) =
            Wire.encode(Kind.FRAME, ByteArray(if (keyframe) 50_000 else 100) { index.toByte() },
                keyframe, Wire.now() - age)
        try {
            session.start(emptyMap())
            host.write(Wire.encode(Kind.VIEWER_CREDIT))
            assertEquals(0L, ByteBuffer.wrap(next(Kind.VIEWER_CREDIT).payload).long)
            val first = frame(1, true)
            host.write(first)
            assertEquals(1, viewerFrames.poll(4, TimeUnit.SECONDS))
            val stale = frame(2, false)
            host.write(stale)
            next(Kind.KEYFRAME_REQUEST)
            assertNull(viewerFrames.poll())
            val recovery = frame(3, true)
            host.write(recovery)
            assertEquals(3, viewerFrames.poll(4, TimeUnit.SECONDS))
            Thread.sleep(2_100) // A still picture, with no stale data ahead of the next delta.
            val freshDelta = frame(7, false, age = 0.0)
            host.write(freshDelta)
            assertEquals(7, viewerFrames.poll(1, TimeUnit.SECONDS))
            val bufferedDelta = frame(4, false)
            val bufferedKey = frame(5, true)
            Thread.sleep(2_100) // No receive progress, as when the viewer was frozen.
            host.write(bufferedDelta)
            host.write(bufferedKey)
            val fresh = frame(6, true, age = 0.0)
            host.write(fresh)
            assertEquals(6, viewerFrames.poll(4, TimeUnit.SECONDS))
            val offset = listOf(first, stale, recovery, freshDelta, bufferedDelta, bufferedKey, fresh).sumOf { it.size.toLong() }
            val ack = next(Kind.VIEWER_CREDIT) { ByteBuffer.wrap(it.payload).long >= offset }
            assertEquals(offset, ByteBuffer.wrap(ack.payload).long)
        } finally {
            session.close()
            host.close()
        }
    }
}
