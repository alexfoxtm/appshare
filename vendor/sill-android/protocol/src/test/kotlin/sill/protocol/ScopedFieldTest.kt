package sill.protocol

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * A granted desktop text field, and the replies that must not count as delivery.
 * iTerm's terminalInput check stays on its own.
 */
class ScopedFieldTest {
    private val token = "1111111a-1111-4111-8111-111111111111"
    private val rotated = "22222222-2222-4222-8222-222222222222"

    @Test fun grantedFieldInsertsOnlyAfterAck() {
        val granted = claude(token)
        val grant = HostScope.fieldGrant(granted)!!
        assertEquals(token, grant.token)
        assertEquals(3L, grant.windowId)
        assertFalse(HostScope.allowsText(granted))
        assertTrue(HostScope.allowsText(claude(token = null, terminal = 1)))
        val both = claude(token, terminal = 1)
        assertTrue(HostScope.allowsText(both))
        assertEquals(token, HostScope.fieldGrant(both)?.token)

        assertFalse(HostScope.acceptsRemoteInput(granted, Input.text("hi")))
        assertFalse(HostScope.acceptsRemoteInput(granted, Input.key(0x28, true, 0)))
        assertTrue(HostScope.acceptsRemoteInput(granted, Input.pointer(PointerAction.LEFT_DOWN, 0.5, 0.5)))
        val iterm = claude(token = null, terminal = 1)
        assertTrue(HostScope.acceptsRemoteInput(iterm, Input.text("ls")))
        assertTrue(HostScope.acceptsRemoteInput(iterm, Input.key(0x28, true, 0)))

        val body = ScopedField.request(token, "hello café")!!
        assertEquals("""{"token":"$token","text":"hello café"}""", body.decodeToString())
        assertFalse(body.decodeToString().contains("\\n"))
        val frame = Wire.encode(Kind.SCOPED_FIELD_EDIT, body, timestamp = 4.0)
        val message = MessageReader(frame.inputStream()).next()!!
        assertEquals(Kind.SCOPED_FIELD_EDIT, message.kind)
        assertEquals(201, message.kind)
        assertEquals(body.decodeToString(), message.payload.decodeToString())

        val draft = FieldComposer()
        draft.observe(7L, granted)
        draft.edit("hello café")
        draft.observe(7L, granted)
        assertEquals("hello café", draft.text)
        assertFalse(draft.delivered)
        assertTrue(draft.canSubmit)
        val sent = draft.submit(7L)!!
        assertEquals(body.decodeToString(), sent.decodeToString())
        assertEquals("hello café", draft.text)
        assertFalse(draft.delivered)
        assertFalse(draft.canSubmit)
        assertEquals(ScopedField.WAITING, draft.notice)
        assertNull(draft.submit(7L))

        val inserted = ScopedField.parseAck("""{"token":"$token","outcome":"inserted"}""".toByteArray())!!
        assertEquals(FieldComposer.AckResult.INSERTED, draft.ack(7L, inserted))
        assertEquals("", draft.text)
        assertTrue(draft.delivered)
        assertNull(draft.notice)
        assertNull(draft.submit(7L))
    }

    @Test fun staleGrantAndBadTextDoNotInsert() {
        assertNull(HostScope.fieldGrant(claude(token.uppercase())))
        assertNull(HostScope.fieldGrant(claude("not-a-uuid")))
        assertNull(HostScope.fieldGrant(claude(token, scoped = false)))
        assertNull(HostScope.fieldGrant(claude(token, locked = true)))
        assertNull(HostScope.fieldGrant(claude(token, active = """{"desktop":{}}""")))
        assertNull(HostScope.fieldGrant(claude(token, active = """{"none":{}}""")))
        assertNull(HostScope.fieldGrant(claude(token = null)))
        val stock = WindowList.parse("""{"macName":"Mac","windows":[],"active":{"none":{}}}""".toByteArray())!!
        assertNull(stock.scopedField)
        assertNull(HostScope.fieldGrant(stock))
        assertTrue(HostScope.allowsText(stock))

        for (bad in listOf("", "\n", "\r\n", "a\tb", "\u0000", "\u007F", "\u0085", "\u2028", "\u202E", "a".repeat(8193))) {
            assertFalse(ScopedField.validText(bad), bad)
            assertNull(ScopedField.request(token, bad))
        }
        val edge = "a".repeat(8190) + "🙂"
        assertTrue(edge.toByteArray(Charsets.UTF_8).size > ScopedField.MAX_UTF8)
        assertFalse(ScopedField.validText(edge))
        assertTrue(ScopedField.validText("a".repeat(ScopedField.MAX_UTF8)))
        assertNull(ScopedField.parseAck("""{"token":"$token","outcome":"maybe"}""".toByteArray()))
        assertNull(ScopedField.parseAck("""{"token":"$token","text":"hello"}""".toByteArray()))

        val draft = FieldComposer()
        draft.observe(1L, claude(token))
        draft.edit("keep me")
        val first = draft.submit(1L)!!
        assertEquals("keep me", ScopedField.parseRequest(first)?.second)
        assertEquals(
            FieldComposer.AckResult.REFUSED,
            draft.ack(1L, ScopedField.parseAck("""{"token":"$token","outcome":"refused"}""".toByteArray())!!),
        )
        assertEquals("keep me", draft.text)
        assertFalse(draft.delivered)
        assertFalse(draft.canSubmit)
        assertNull(draft.submit(1L))

        draft.observe(1L, claude(rotated))
        assertEquals("", draft.text)
        assertFalse(draft.delivered)
        draft.edit("next line")
        assertNull(draft.ack(1L, ScopedField.parseAck("""{"token":"$token","outcome":"inserted"}""".toByteArray())!!))
        assertEquals("next line", draft.text)
        assertFalse(draft.delivered)
        draft.observe(1L, claude(rotated, active = """{"window":{"_0":9}}""", window = 9L))
        assertEquals("", draft.text)
        draft.observe(3L, claude(rotated, active = """{"window":{"_0":9}}""", window = 9L))
        assertEquals("", draft.text)

        draft.observe(1L, claude(token = null))
        assertEquals("", draft.text)
        assertNull(draft.pin)
        draft.observe(1L, claude(rotated))
        draft.edit("waiting")
        assertNull(draft.submit(2L))
        val pending = draft.submit(1L)!!
        assertTrue(pending.decodeToString().contains(rotated))
        assertNull(draft.ack(2L, ScopedField.parseAck("""{"token":"$rotated","outcome":"inserted"}""".toByteArray())!!))
        assertEquals("waiting", draft.text)
        assertFalse(draft.delivered)
        assertEquals(
            FieldComposer.AckResult.UNKNOWN,
            draft.ack(1L, ScopedField.parseAck("""{"token":"$rotated","outcome":"unknown"}""".toByteArray())!!),
        )
        assertEquals("waiting", draft.text)
        assertFalse(draft.delivered)
        assertNull(draft.submit(1L))

        draft.observe(1L, claude(token, window = 9L))
        assertEquals("", draft.text)
        draft.edit("gone")
        draft.submit(1L)
        draft.disconnect()
        assertNull(draft.pin)
        assertEquals("", draft.text)
        assertFalse(draft.delivered)
        assertNull(draft.ack(1L, ScopedField.parseAck("""{"token":"$token","outcome":"inserted"}""".toByteArray())!!))
        assertFalse(draft.delivered)
    }

    private fun claude(
        token: String?,
        terminal: Int? = null,
        scoped: Boolean? = true,
        locked: Boolean? = null,
        active: String = """{"window":{"_0":3}}""",
        window: Long = 3L,
    ): WindowList {
        val windows = """[{"id":$window,"title":"Claude","appName":"Claude","bundleID":"com.anthropic.claude","width":800,"height":600}]"""
        val extra = buildString {
            if (scoped != null) append(""","scopedWindow":$scoped""")
            if (token != null) append(""","scopedField":${Json.write(token)}""")
            if (terminal != null) append(""","terminalInput":$terminal""")
            if (locked != null) append(""","locked":$locked""")
        }
        return WindowList.parse("""{"macName":"Mac","windows":$windows,"active":$active$extra}""".toByteArray())!!
    }
}
