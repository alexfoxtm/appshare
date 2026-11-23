package sill.protocol

import java.io.ByteArrayOutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.TimeUnit
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class ScopedFieldTapTest {
    private val tap = "a1111111-1111-4111-8111-111111111111"
    private val field = "b2222222-2222-4222-8222-222222222222"
    private val scope = "c3333333-3333-4333-8333-333333333333"
    private val nextScope = "d4444444-4444-4444-8444-444444444444"

    @Test fun requiresAnExactNegotiatedTapBesideAUsableGrant() {
        assertEquals(1, Payloads.hello("1", "1", "Galaxy", scopedFieldTap = true)["scopedFieldTap"])
        assertNull(Payloads.hello("1", "1", "Galaxy")["scopedFieldTap"])
        val pointer = ScopedPointer.leftUp(0.25, 0.5, tap, scope)!!
        assertEquals("""{"pointer":{"_0":"leftUp","x":0.25,"y":0.5,"fieldTap":"$tap","fieldTapScope":"$scope"}}""",
            Json.write(pointer))
        assertTrue(ScopedPointer.exactWindow(pointer))
        val inline = list(1, tap, """"inlineField":{"token":"$field","revision":3}""")
        assertTrue(ScopedFieldTap.confirmed(inline, tap, scope))
        assertTrue(ScopedFieldTap.confirmed(list(1, tap, """"scopedField":"$field""""), tap, scope))
        assertFalse(ScopedFieldTap.confirmed(inline, field, scope))
        assertFalse(ScopedFieldTap.confirmed(inline.copy(locked = true), tap, scope))
        assertFalse(ScopedFieldTap.confirmed(inline.copy(offConsole = true), tap, scope))
        assertFalse(ScopedFieldTap.confirmed(inline.copy(active = Source.None), tap, scope))
        assertFalse(ScopedFieldTap.confirmed(inline.copy(inlineField = null), tap, scope))
        assertFalse(ScopedFieldTap.confirmed(inline.copy(fieldTapScope = nextScope), tap, scope))
        assertFalse(ScopedFieldTap.confirmed(inline.copy(fieldTapScope = null), tap, scope))
        assertFalse(ScopedFieldTap.confirmed(list(2, tap, """"scopedField":"$field""""), tap, scope))
        assertNull(list(1, tap.uppercase(), """"scopedField":"$field"""").fieldTap)
        assertNull(list(1, tap, """"scopedField":"$field"""", scope.uppercase()).fieldTapScope)
        assertNull(ScopedPointer.leftUp(0.25, 0.5, tap))
        assertNull(ScopedPointer.leftUp(0.25, 0.5, "unknown", scope))
    }

    @Test fun queuedClickCannotCrossAReplacementShareForTheSameWindow() {
        val initial = list(1, tap, """"scopedField":"$field"""")
        val replacement = initial.copy(fieldTapScope = nextScope)
        val session = Session(Target("127.0.0.1", 1, ByteArray(32)), DeviceIdentity.generate(),
            "Tap fixture", "1", "1", object : SessionListener {})
        val output = ByteArrayOutputStream()
        val release = CountDownLatch(1)
        try {
            Session::class.java.getDeclaredField("out").apply { isAccessible = true }.set(session, output)
            val receive = Session::class.java.getDeclaredMethod("onWindowList", WindowList::class.java)
                .apply { isAccessible = true }
            val writer = Session::class.java.getDeclaredField("writer").apply { isAccessible = true }
                .get(session) as ExecutorService
            receive.invoke(session, initial)
            writer.execute { release.await(5, TimeUnit.SECONDS) }
            assertTrue(session.sendScopedFieldTap(initial, 0.25, 0.5, tap))
            receive.invoke(session, replacement)
            assertFalse(session.sendScopedFieldTap(initial, 0.25, 0.5, field))
            assertFalse(session.sendScopedFieldTap(replacement.copy(fieldTapScope = null), 0.25, 0.5, field))
            assertTrue(session.sendScopedFieldTap(replacement, 0.25, 0.5, field))
            release.countDown()
            writer.submit {}.get(5, TimeUnit.SECONDS)
            val reader = MessageReader(output.toByteArray().inputStream())
            val sent = reader.next()!!
            assertEquals(Kind.INPUT, sent.kind)
            assertEquals(Json.write(ScopedPointer.leftUp(0.25, 0.5, field, nextScope)), sent.payload.decodeToString())
            assertNull(reader.next())
        } finally {
            release.countDown()
            session.close()
        }
    }

    private fun list(version: Int, tap: String, fieldGrant: String, selector: String = scope) = WindowList.parse("""{
        "active":{"window":{"_0":8}},"scopedWindow":true,"launchID":"launch",
        "scopedFieldTap":$version,"fieldTap":"$tap","fieldTapScope":"$selector",$fieldGrant
    }""".toByteArray())!!
}
