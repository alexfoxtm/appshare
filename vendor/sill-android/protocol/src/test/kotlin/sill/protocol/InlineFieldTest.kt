package sill.protocol

import java.io.ByteArrayOutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class InlineFieldTest {
    private val token = "a1111111-1111-4111-8111-111111111111"
    private val replacement = "b2222222-2222-4222-8222-222222222222"

    @Test fun literalSearchInputHintIsOptInAndDoesNotChangeMultiline() {
        assertNull(Payloads.hello("1", "1", "Galaxy")["inlineLiteralInput"])
        assertEquals(InlineField.LITERAL_INPUT_GENERATION,
            Payloads.hello("1", "1", "Galaxy", inlineLiteralInput = true)["inlineLiteralInput"])

        fun grant(extra: String, multiline: Boolean = true) = InlineField.parseGrant(Json.parseObject(
            """{"token":"$token","revision":0,"multiline":$multiline$extra}""".toByteArray(),
        ))!!
        assertNull(grant("").literalInput)
        for (invalid in listOf("0", "2", "1.0", "true", "\"1\"")) {
            assertNull(grant(",\"literalInput\":$invalid").literalInput)
        }
        assertTrue(grant(",\"literalInput\":1").multiline)
        val toolbar = grant(",\"literalInput\":1", multiline = false)
        assertFalse(toolbar.multiline)
        assertEquals(InlineField.LITERAL_INPUT_GENERATION, toolbar.literalInput)
        assertEquals(InlineField.SUBMIT_GENERATION,
            Payloads.hello("1", "1", "Galaxy", inlineSubmit = true)["inlineSubmit"])
        assertEquals(InlineField.SUBMIT_GENERATION, grant(",\"submit\":1", multiline = false).submit)
        val submitEditor = InlineFieldEditor()
        val list = WindowList.parse("""{
            "active": {"window": {"_0": 8}}, "scopedWindow": true, "launchID": "launch-1",
            "inlineField": {"token": "$token", "revision": 0, "multiline": false, "submit": 1}
        }""".toByteArray())!!
        submitEditor.observe(3, list)
        assertTrue(submitEditor.canSubmit)
        val first = submitEditor.change("www.iph")!!
        assertNull(first.submit)
        // Submit queued while text edit is in flight goes out right after applied ack.
        assertNull(submitEditor.change("www.iph", submit = true))
        val queued = submitEditor.acknowledge(3, applied(1))!!
        assertEquals(true, queued.submit)
        assertEquals("""{"token":"$token","revision":1,"text":"www.iph","submit":true}""", queued.wire().decodeToString())
    }

    @Test fun inlineCompositionWaitsForMatchingReceiptThenSendsLatestEdit() {
        val editor = InlineFieldEditor()
        val list = WindowList.parse("""{
            "windows": [{"id": 8}], "active": {"window": {"_0": 8}}, "scopedWindow": true,
            "scopedField": "$replacement", "inlineField": {"token": "$token", "revision": 0}
        }""".toByteArray())!!
        assertNull(HostScope.fieldGrant(list))
        assertFalse(HostScope.acceptsRemoteInput(list, Input.text("a kind 8 fallback")))
        assertTrue(HostScope.acceptsRemoteInput(list, Input.pointer(PointerAction.LEFT_DOWN, 0.2, 0.2)))
        editor.observe(3, list)
        assertTrue(editor.begin())
        val interim = editor.change("the quik")!!
        val frame = MessageReader(Wire.encode(Kind.INLINE_FIELD_EDIT, interim.wire()).inputStream()).next()!!
        assertEquals(203, frame.kind)
        assertEquals("""{"token":"$token","revision":0,"text":"the quik"}""", frame.payload.decodeToString())
        assertNull(editor.change("the quick"))
        assertNull(editor.change("the quick 🙂"))
        editor.observe(3, list.copy(inlineField = InlineField.Grant(token, 1)))
        assertNull(editor.acknowledge(2, applied(1)))
        assertNull(editor.acknowledge(3, applied(0)))
        val final = editor.acknowledge(3, applied(1))
        assertEquals(InlineField.Edit(token, 1, "the quick 🙂"), final)
        assertNull(editor.acknowledge(3, applied(2)))
        assertNull(editor.change("the quick 🙂"))
        assertEquals(InlineField.Edit(token, 2, ""), editor.change(""))
    }

    @Test fun staleOrUncertainEditCannotReachAnotherTargetOrBeRetried() {
        val editor = InlineFieldEditor()
        val list = WindowList("Mac", emptyList(), Source.Window(8), null, null, 1, null,
            null, scopedWindow = true, inlineField = InlineField.Grant(token, 0))
        for (bad in listOf(-1, 1.5, true, "1")) {
            assertNull(InlineField.parseGrant(Json.parseObject(Json.bytes(mapOf("token" to token, "revision" to bad)))))
        }
        assertFalse(InlineField.validText("🙂".repeat(2049)))
        assertTrue(InlineField.validText("🙂".repeat(2048)))
        assertFalse(InlineField.validText("\uD800"))
        assertFalse(InlineField.validText("\u0000"))
        assertNull(HostScope.inlineGrant(list.copy(locked = true)))
        assertNull(HostScope.inlineGrant(list.copy(scopedWindow = false)))
        editor.observe(3, list)
        assertNull(editor.change("🙂".repeat(2049)))
        assertEquals(InlineFieldEditor.Failure.INVALID_TEXT, editor.failure)
        editor.change("possibly applied")
        editor.change("never replayed")
        assertNull(editor.acknowledge(3, InlineField.Ack(token, 0, InlineField.Outcome.UNKNOWN)))
        assertFalse(editor.begin())
        assertNull(editor.change("retry"))
        editor.observe(3, list.copy(inlineField = InlineField.Grant(replacement, 0)))
        assertTrue(editor.begin())
        assertNull(editor.acknowledge(3, applied(1)))
        assertEquals(InlineField.Edit(replacement, 0, "different field"), editor.change("different field"))
        editor.observe(3, list.copy(locked = true))
        assertEquals(InlineFieldEditor.Failure.TARGET_LOST, editor.failure)
        assertNull(editor.acknowledge(3, InlineField.Ack(replacement, 1, InlineField.Outcome.APPLIED)))
        assertNull(editor.change("no current grant"))
    }

    @Test fun negotiatedBackspacesKeepTheirCountAcrossAnInFlightTextEdit() {
        val editor = InlineFieldEditor()
        val list = WindowList.parse("""{
            "active": {"window": {"_0": 8}}, "scopedWindow": true, "launchID": "launch-1",
            "inlineField": {"token": "$token", "revision": 0, "backspace": 1}
        }""".toByteArray())!!
        assertEquals(1, Payloads.hello("1", "1", "Galaxy", inlineBackspace = true)["inlineBackspace"])
        assertFalse(Payloads.hello("1", "1", "Galaxy").containsKey("inlineBackspace"))
        editor.observe(3, list)
        assertTrue(editor.canBackspace)
        assertEquals(InlineField.Edit(token, 0, "typed locally"), editor.change("typed locally"))
        assertNull(editor.change("", backspaces = 1))
        assertNull(editor.change("", backspaces = 64))
        assertNull(editor.change("new text"))
        val first = editor.acknowledge(3, applied(1))!!
        assertEquals("""{"token":"$token","revision":1,"text":"new text","backspace":64}""", first.wire().decodeToString())
        assertEquals(InlineField.Edit(token, 2, "new text", backspace = 1), editor.acknowledge(3, applied(2)))
        assertNull(editor.acknowledge(3, applied(3)))
        assertTrue(editor.reopen())
        assertEquals("new text", editor.segment)

        val updated = WindowList.parse("""{
            "active": {"window": {"_0": 8}}, "scopedWindow": true, "launchID": "launch-1",
            "inlineField": {"token": "$replacement", "revision": 0, "backspace": 1, "replaces": "$token"}
        }""".toByteArray())!!
        assertTrue(editor.observe(3, updated))
        assertEquals("", editor.segment)
        assertNull(editor.acknowledge(3, applied(3)))
        assertEquals(InlineField.Edit(replacement, 0, "", backspace = 1), editor.change("", backspaces = 1))
    }

    @Test fun backspaceRejectsMissingAndInvalidNegotiationAndNeverReplaysUnknownEdits() {
        fun list(version: String) = WindowList.parse("""{
            "active": {"window": {"_0": 8}}, "scopedWindow": true, "launchID": "launch-1",
            "inlineField": {"token": "$token", "revision": 0$version}
        }""".toByteArray())!!
        val editor = InlineFieldEditor()
        editor.observe(3, list(""))
        assertFalse(editor.canBackspace)
        for (bad in listOf("null", "0", "2", "1.0", "true", "\"1\"")) {
            val unsupported = list(", \"backspace\": $bad, \"replaces\": \"$replacement\"")
            assertNull(unsupported.inlineField?.replaces)
            editor.observe(3, unsupported)
            assertFalse(editor.canBackspace)
            assertNull(editor.change("", backspaces = 1))
        }
        val supported = list(", \"backspace\": 1")
        editor.observe(3, supported)
        assertNull(editor.change("", backspaces = 65))
        assertEquals(InlineField.Edit(token, 0, "", backspace = 1), editor.change("", backspaces = 1))
        assertNull(editor.change("", backspaces = 1))
        assertNull(editor.acknowledge(3, InlineField.Ack(token, 0, InlineField.Outcome.UNKNOWN)))
        editor.observe(3, supported)
        assertFalse(editor.reopen())
        assertNull(editor.change("", backspaces = 1))
        editor.observe(3, null)
        assertNull(editor.acknowledge(3, applied(1)))

        val linked = supported.copy(inlineField = InlineField.Grant(replacement, 0, backspace = 1, replaces = token))
        assertFalse(editor.observe(3, linked))
        val unsettled = InlineFieldEditor().apply {
            observe(3, supported)
            change("edit still pending", backspaces = 1)
        }
        assertFalse(unsettled.observe(3, linked))
        assertEquals("", unsettled.segment)
        assertNull(unsettled.acknowledge(3, applied(1)))
        for ((session, update) in listOf(
            4L to linked, 3L to linked.copy(active = Source.Window(9)),
            3L to linked.copy(launchID = "launch-2"),
            3L to linked.copy(inlineField = linked.inlineField!!.copy(replaces = null)),
        )) {
            val clean = InlineFieldEditor().apply { observe(3, supported) }
            assertFalse(clean.observe(session, update))
        }
    }

    @Test fun losingViewerFocusDropsDeferredEditsAndFencesBothFieldWriters() {
        val inline = WindowList("Mac", emptyList(), Source.Window(8), "launch", null, 1, null, null,
            scopedWindow = true, inlineField = InlineField.Grant(token, 0, backspace = 1))
        val editor = InlineFieldEditor()
        editor.observe(3, inline)
        val sent = editor.change("started")!!
        editor.change("later", backspaces = 1)
        editor.discardDeferred()
        assertEquals(sent, editor.pending)
        assertFalse(editor.reopen())
        assertNull(editor.acknowledge(3, applied(1)))
        assertTrue(editor.reopen())
        assertEquals("started", editor.segment)
        val unsent = editor.change("queued on writer")!!
        assertTrue(editor.discardUnsent(unsent))
        assertEquals(InlineField.Edit(token, 1, "after dialog"), editor.change("after dialog"))

        val reopened = InlineFieldEditor().apply { observe(3, inline) }
        val q = reopened.change("q")!!
        assertTrue(reopened.reopen(reusingInput = true))
        reopened.discardDeferred()
        assertFalse(reopened.reopen())
        assertTrue(reopened.discardUnsent(q))
        assertTrue(reopened.reopen())
        assertEquals(InlineField.Edit(token, 0, "w"), reopened.change(reopened.segment + "w"))

        for (useInline in listOf(false, true)) {
            val session = Session(Target("127.0.0.1", 1, ByteArray(32)), DeviceIdentity.generate(),
                "Focus fixture", "0.1", "1", object : SessionListener {})
            val output = ByteArrayOutputStream()
            val release = CountDownLatch(1)
            val unsentCallback = CountDownLatch(1)
            try {
                Session::class.java.getDeclaredField("out").apply { isAccessible = true }.set(session, output)
                val list = if (useInline) inline else inline.copy(inlineField = null, scopedField = token)
                Session::class.java.getDeclaredMethod("onWindowList", WindowList::class.java)
                    .apply { isAccessible = true }.invoke(session, list)
                val writer = Session::class.java.getDeclaredField("writer").apply { isAccessible = true }
                    .get(session) as ExecutorService
                writer.execute { release.await(5, TimeUnit.SECONDS) }
                val live = AtomicBoolean(true)
                val queued = if (useInline) session.sendInlineField(sent, live::get, unsentCallback::countDown)
                    else session.sendScopedField(ScopedField.request(token, "queued")!!, live::get, unsentCallback::countDown)
                assertTrue(queued)
                live.set(false)
                release.countDown()
                assertTrue(unsentCallback.await(5, TimeUnit.SECONDS))
                writer.submit {}.get(5, TimeUnit.SECONDS)
                assertEquals(0, output.size())
            } finally {
                release.countDown()
                session.close()
            }
        }
    }

    private fun applied(revision: Long) =
        InlineField.parseAck("""{"token":"$token","revision":$revision,"outcome":"applied"}""".toByteArray())!!
}
