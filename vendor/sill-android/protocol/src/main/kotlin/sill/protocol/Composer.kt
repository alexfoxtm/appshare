package sill.protocol

/**
 * A compose field's draft, held on the device until the person taps Send.
 *
 * The field is a normal text editor: dictation and the input method write into it and nowhere
 * else. Send types that text only when every scalar is one the terminal path accepts and the
 * UTF-8 form is at most [MAX_UTF8] bytes. A newline, a tab, or any other control rejects the
 * whole draft and leaves it in the field. Nothing is trimmed, collapsed, or cut mid-character.
 *
 * Enter is not Send. It is the Return key, two HID events, and it does not flush the draft.
 * A dictated line break therefore cannot submit a prompt.
 *
 * Nothing here is stored. The caller drops the draft when the session ends.
 */
object Composer {
    const val MAX_UTF8 = 8192
    const val TOO_LONG = "That text is longer than the Mac accepts (8192 bytes). Shorten it, then send it."
    const val HAS_CONTROLS = "That text has a line break or a control character. Take it out, then send it. Enter is the Return key, on its own."

    sealed class Assessment {
        data class Ok(val text: String) : Assessment()
        data class Rejected(val reason: String) : Assessment()
    }

    /**
     * Ordinary whitespace (spaces) is kept, including at the ends. A draft that is too long or
     * that contains a disallowed scalar is rejected whole: no prefix is returned.
     */
    fun assess(raw: String): Assessment {
        var i = 0
        while (i < raw.length) {
            val cp = Character.codePointAt(raw, i)
            if (!allowed(cp)) return Assessment.Rejected(HAS_CONTROLS)
            i += Character.charCount(cp)
        }
        if (raw.toByteArray(Charsets.UTF_8).size > MAX_UTF8) return Assessment.Rejected(TOO_LONG)
        return Assessment.Ok(raw)
    }

    /** Printable scalars, including space. C0, DEL, C1, and the line and bidi controls are not. */
    private fun allowed(cp: Int): Boolean {
        if (cp < 0x20) return false
        if (cp in 0x7F..0x9F) return false
        if (cp in 0x2028..0x202E) return false
        return true
    }

    /** Explicit Enter: HID Return down, then up. Not a text event, and not the draft. */
    fun enterEvents(): List<Map<String, Any?>> = listOf(
        Input.key(Shortcuts.HID_RETURN, true, 0L),
        Input.key(Shortcuts.HID_RETURN, false, 0L),
    )

    fun typeEvent(raw: String): Map<String, Any?>? {
        val ok = assess(raw) as? Assessment.Ok ?: return null
        if (ok.text.isEmpty()) return null
        return Input.text(ok.text)
    }
}

/**
 * One session's draft. [send] is the only way text leaves it, and only when [Composer.assess]
 * accepts it. A rejection keeps the text. [enter] never sends the text.
 */
class Draft {
    var text: String = ""
    var rejection: String? = null

    /** The text event for an accepted draft, or nothing when it is empty or rejected. */
    fun send(): List<Map<String, Any?>> {
        when (val assessed = Composer.assess(text)) {
            is Composer.Assessment.Rejected -> {
                rejection = assessed.reason
                return emptyList()
            }
            is Composer.Assessment.Ok -> {
                rejection = null
                if (assessed.text.isEmpty()) return emptyList()
                text = ""
                return listOf(Input.text(assessed.text))
            }
        }
    }

    fun enter(): List<Map<String, Any?>> = Composer.enterEvents()
}
