package sill.protocol

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * Synthetic window lists only. A remembered inline grant must not mask a later scoped field,
 * and a tap that gets only the legacy token opens the native keyboard.
 */
class PhoneTextTest {
    private val inlineToken = "a1111111-1111-4111-8111-111111111111"
    private val scopedToken = "b2222222-2222-4222-8222-222222222222"
    private val otherToken = "c3333333-3333-4333-8333-333333333333"

    @Test fun tappedScopedTerminalWithInputGrantOpensComposer() {
        assertTrue(PhoneText.openTerminalComposerOnTap(terminal()))
        assertFalse(PhoneText.terminalInputUnavailable(terminal()))
        assertEquals(1, Payloads.hello("0.0.1", "1", "Galaxy", terminalInputFeedback = true)["terminalInputFeedback"])
    }

    @Test fun terminalTapRequiresAUsableScopedGrantWithoutAnActiveField() {
        val terminal = terminal()
        assertFalse(PhoneText.openTerminalComposerOnTap(terminal.copy(terminalInput = null)))
        assertFalse(PhoneText.openTerminalComposerOnTap(terminal.copy(locked = true)))
        assertFalse(PhoneText.openTerminalComposerOnTap(terminal.copy(active = Source.None)))
        assertFalse(PhoneText.openTerminalComposerOnTap(terminal.copy(scopedWindow = null)))
        assertFalse(PhoneText.openTerminalComposerOnTap(terminal.copy(scopedField = scopedToken)))
        assertFalse(PhoneText.openTerminalComposerOnTap(terminal.copy(inlineField = InlineField.Grant(inlineToken, 0))))

        val unavailable = terminal.copy(terminalInput = 0)
        assertFalse(PhoneText.openTerminalComposerOnTap(unavailable))
        assertTrue(PhoneText.terminalInputUnavailable(unavailable))
        assertFalse(PhoneText.terminalInputUnavailable(unavailable.copy(terminalInput = null)))
        assertFalse(PhoneText.terminalInputUnavailable(unavailable.copy(locked = true)))
        assertFalse(PhoneText.terminalInputUnavailable(unavailable.copy(active = Source.Window(9))))
        assertFalse(PhoneText.terminalInputUnavailable(unavailable.copy(windows = field(null).windows)))
        assertFalse(PhoneText.terminalInputUnavailable(unavailable.copy(scopedField = scopedToken)))
        assertFalse(Payloads.hello("0.0.1", "1", "Galaxy").containsKey("terminalInputFeedback"))

        fun readTerminal(value: Long) = WindowList.parse(
            """{"windows":[{"id":8,"bundleID":"com.googlecode.iterm2"}],"active":{"window":{"_0":8}},"scopedWindow":true,"terminalInput":$value}"""
                .toByteArray(),
        )
        assertTrue(PhoneText.terminalInputUnavailable(readTerminal(0)))
        assertFalse(PhoneText.terminalInputUnavailable(readTerminal(1L shl 32)))
        assertFalse(PhoneText.openTerminalComposerOnTap(readTerminal((1L shl 32) + 1)))
    }

    @Test fun genericGrantAfterTapUsesNativeCommitsAndAProvenSuccessor() {
        val generic = field(scopedToken)
        assertNull(HostScope.inlineGrant(generic))
        assertEquals(PhoneText.Route.FIELD, PhoneText.route(generic))
        assertTrue(PhoneText.openFieldKeyboard(generic, tapPending = true, grantChanged = true))
        assertFalse(PhoneText.openFieldKeyboard(generic, tapPending = false, grantChanged = true))
        assertEquals(1, Payloads.hello("0.0.1", "1", "Galaxy", scopedFieldContinuation = true)["scopedFieldContinuation"])
        assertFalse(Payloads.hello("0.0.1", "1", "Galaxy").containsKey("scopedFieldContinuation"))
        assertFalse(HostScope.acceptsRemoteInput(generic, Input.text("not kind 8")))

        val composer = FieldComposer()
        composer.observe(4L, PhoneText.fieldList(generic))
        composer.edit("hello")
        val sent = composer.submit(4L)!!
        assertEquals(scopedToken to "hello", ScopedField.parseRequest(sent))
        assertFalse(composer.acceptsCommit)
        val ack = ScopedField.parseAck(
            """{"token":"$scopedToken","outcome":"inserted","nextToken":"$otherToken"}""".toByteArray(),
        )!!
        assertEquals(
            FieldComposer.AckResult.INSERTED,
            composer.ack(4L, ack),
        )
        assertTrue(composer.delivered)
        assertTrue(composer.awaitingContinuation)
        assertFalse(composer.acceptsCommit)
        assertTrue(composer.observe(4L, field(otherToken)))
        assertTrue(composer.acceptsCommit)
        composer.edit(" again")
        assertEquals(otherToken to " again", ScopedField.parseRequest(composer.submit(4L)!!))
    }

    @Test fun inlineGrantHidesScopedFieldOnlyWhileThatListCarriesIt() {
        val both = field(scopedToken, inline = inlineToken)
        val inline = InlineFieldEditor()
        val composer = FieldComposer()
        inline.observe(4L, both)
        composer.observe(4L, PhoneText.fieldList(both))
        assertEquals(PhoneText.Route.INLINE, PhoneText.route(both))
        assertNull(PhoneText.fieldList(both))
        assertNotNullTarget(inline)
        assertNull(composer.pin)
        assertFalse(PhoneText.openFieldKeyboard(both, tapPending = true, grantChanged = true))
        assertEquals(inlineToken, inline.change("typed")?.token)

        val withdrawn = field(scopedToken)
        inline.observe(4L, withdrawn)
        composer.observe(4L, PhoneText.fieldList(withdrawn))
        assertNull(inline.target)
        assertEquals(scopedToken, composer.pin?.token)
        assertEquals(PhoneText.Route.FIELD, PhoneText.route(withdrawn))
        assertTrue(PhoneText.openFieldKeyboard(withdrawn, tapPending = true, grantChanged = true))
    }

    @Test fun omittedInlineAfterSuccessDoesNotMaskTheNextField() {
        val inline = InlineFieldEditor()
        val composer = FieldComposer()
        val first = field(scopedToken, inline = inlineToken)
        inline.observe(4L, first)
        composer.observe(4L, PhoneText.fieldList(first))
        assertNull(composer.pin)

        val next = field(otherToken)
        inline.observe(4L, next)
        composer.observe(4L, PhoneText.fieldList(next))
        assertNull(inline.target)
        assertEquals(otherToken, composer.pin?.token)
        assertEquals(PhoneText.Route.FIELD, PhoneText.route(next))
        assertFalse(PhoneText.openFieldKeyboard(next, tapPending = true, grantChanged = false))
        assertTrue(PhoneText.openFieldKeyboard(next, tapPending = true, grantChanged = true))

        val gone = field(token = null)
        composer.observe(4L, PhoneText.fieldList(gone))
        assertNull(composer.pin)
        assertEquals(PhoneText.Route.NONE, PhoneText.route(gone))
        assertFalse(PhoneText.openFieldKeyboard(gone, tapPending = true, grantChanged = true))

        val successor = field(otherToken)
        val oldAck = ScopedField.Ack(scopedToken, ScopedField.Outcome.INSERTED)
        val exactAck = oldAck.copy(nextToken = otherToken)
        for ((ack, stamp, list) in listOf(
            Triple(oldAck, 4L, successor), Triple(exactAck, 5L, successor),
            Triple(exactAck, 4L, successor.copy(launchID = "new-launch")),
            Triple(exactAck, 4L, successor.copy(active = Source.Window(9))),
            Triple(exactAck, 4L, field(inlineToken)), Triple(exactAck, 4L, gone),
        )) {
            composer.observe(4L, field(scopedToken))
            composer.edit("sent")
            assertTrue(composer.submit(4L) != null)
            composer.ack(4L, ack)
            assertFalse(composer.observe(stamp, list))
            assertEquals("", composer.text)
            composer.disconnect()
        }
        assertNull(ScopedField.parseAck(
            """{"token":"$scopedToken","outcome":"unknown","nextToken":"$otherToken"}""".toByteArray(),
        )?.nextToken)
    }

    private fun assertNotNullTarget(inline: InlineFieldEditor) {
        assertEquals(inlineToken, inline.target?.token)
    }

    private fun terminal() = field(token = null).copy(
        windows = listOf(WindowInfo(8, "Terminal", "iTerm2", "com.googlecode.iterm2", 800, 600)),
        terminalInput = 1,
    )

    private fun field(token: String?, inline: String? = null) = WindowList(
        macName = "Mac",
        windows = listOf(WindowInfo(8, "Notes", "Notes", "com.apple.Notes", 800, 600)),
        active = Source.Window(8),
        launchID = "launch-1",
        hostVersion = null,
        protocol = 1,
        gestures = null,
        clipboard = null,
        scopedWindow = true,
        scopedField = token,
        inlineField = inline?.let { InlineField.Grant(it, 0) },
    )
}
