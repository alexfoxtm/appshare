package sill.protocol

import java.io.InputStream
import java.net.Inet4Address
import java.net.InetAddress
import java.net.NetworkInterface
import java.net.ServerSocket
import java.nio.ByteBuffer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/**
 * Kind 202 is queued on the session writer. A shut-down writer must not look like a successful send.
 */
class WindowPickerSendTest {
    @Test fun queuedPickerIsKind202AndAClosedWriterReturnsFalse() {
        val host = siteLocal()
        ServerSocket(0, 1, InetAddress.getByName(host)).use { server ->
            val offer = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
            val id = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
            val list = """{"macName":"Fixture","windows":[],"active":{"none":{}},"scopedWindow":true,"launchID":"launch-1","windowPicker":{"version":1,"state":"ready","offer":"$offer","choices":[{"id":"$id","app":"Parity Notes","title":"Release notes","kind":"window"}]}}"""
            val seen = AtomicReference<ByteArray>()
            val release = CountDownLatch(1)
            val reader = Thread {
                val socket = server.accept()
                socket.soTimeout = 8_000
                socket.use { client ->
                    val input = client.getInputStream()
                    val output = client.getOutputStream()
                    readMessage(input)
                    output.write(Wire.encode(Kind.WINDOW_LIST, list.toByteArray()))
                    output.flush()
                    val deadline = System.nanoTime() + 5_000_000_000L
                    while (System.nanoTime() < deadline) {
                        val (kind, payload) = readMessage(input)
                        if (kind == Kind.WINDOW_PICKER) {
                            seen.set(payload)
                            break
                        }
                    }
                    release.await(5, TimeUnit.SECONDS)
                }
            }
            reader.isDaemon = true
            reader.start()
            val session = Session(
                Target(host, server.localPort, null, plain = true),
                DeviceIdentity.generate(), "Android test", "0.1", "1", object : SessionListener {},
            )
            try {
                session.connect()
                session.start(Payloads.viewport(800.0, 500.0, 60))
                val deadline = System.nanoTime() + 5_000_000_000L
                while (session.windowList?.windowPicker == null && System.nanoTime() < deadline) Thread.sleep(20)
                assertEquals(WindowPicker.Phase.READY, session.windowList?.windowPicker?.phase)
                val body = WindowPicker.chooseBody(offer, id)!!
                assertTrue(session.sendWindowPicker(body))
                val payloadDeadline = System.nanoTime() + 5_000_000_000L
                while (seen.get() == null && System.nanoTime() < payloadDeadline) Thread.sleep(20)
                val payload = seen.get()
                assertEquals("choose", payload?.let(WindowPicker::readCommand))
                val writer = Session::class.java.getDeclaredField("writer")
                writer.isAccessible = true
                (writer.get(session) as ExecutorService).shutdown()
                assertFalse(session.isEnded)
                assertFalse(session.sendWindowPicker(body))
            } finally {
                release.countDown()
                session.close()
                reader.join(5_000)
            }
        }
    }

    private fun readMessage(input: InputStream): Pair<Int, ByteArray> {
        val header = ByteArray(Wire.HEADER_LENGTH)
        readFully(input, header)
        val buffer = ByteBuffer.wrap(header)
        val kind = buffer.get().toInt() and 0xff
        buffer.double
        buffer.get()
        val size = buffer.int
        check(size in 0..65536)
        val payload = ByteArray(size)
        if (size > 0) readFully(input, payload)
        return kind to payload
    }

    private fun readFully(input: InputStream, into: ByteArray) {
        var offset = 0
        while (offset < into.size) {
            val n = input.read(into, offset, into.size - offset)
            if (n < 0) error("socket closed")
            offset += n
        }
    }

    private fun siteLocal(): String {
        val interfaces = NetworkInterface.getNetworkInterfaces() ?: error("no interfaces")
        for (nif in interfaces) {
            if (!nif.isUp || nif.isLoopback) continue
            for (address in nif.inetAddresses) {
                val text = address.hostAddress ?: continue
                if (address is Inet4Address && address.isSiteLocalAddress && NetAddress.allowsDirect(text)) return text
            }
        }
        error("no site-local address for a plain session")
    }
}
