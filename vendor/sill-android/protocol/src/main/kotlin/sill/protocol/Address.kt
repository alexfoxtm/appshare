package sill.protocol

import java.text.BreakIterator
import java.util.Locale

/** `host`, `host:port`, `[ipv6]` or `[ipv6]:port` (AddressParser.swift's forms), and a bare IPv6. */
object Address {
    fun parse(text: String, defaultPort: Int): Pair<String, Int>? {
        val t = text.trim()
        if (t.isEmpty() || t.any { it.isWhitespace() }) return null
        if (t.startsWith("[")) {
            val end = t.indexOf(']')
            if (end <= 1) return null
            val rest = t.substring(end + 1)
            val port = if (rest.isEmpty()) defaultPort else rest.removePrefix(":").toIntOrNull() ?: return null
            if (port !in 1..65535) return null
            return t.substring(1, end) to port
        }
        return when (t.count { it == ':' }) {
            0 -> t to defaultPort
            1 -> {
                val port = t.substringAfter(':').toIntOrNull()?.takeIf { it in 1..65535 } ?: return null
                t.substringBefore(':').takeIf { it.isNotEmpty() }?.let { it to port }
            }
            else -> t to defaultPort          // a bare IPv6 address
        }
    }
}

/** Text from a Mac or a link, safe to show: one line of at most [limit] characters (SafeText.swift). */
object SafeText {
    fun label(s: String, limit: Int = 64): String {
        val kept = StringBuilder()
        var pendingSpace = false
        var i = 0
        while (i < s.length) {
            val cp = s.codePointAt(i)
            i += Character.charCount(cp)
            if (isWhitespace(cp)) {
                pendingSpace = kept.isNotEmpty()
                continue
            }
            when (Character.getType(cp)) {
                Character.CONTROL.toInt(), Character.FORMAT.toInt(), Character.SURROGATE.toInt(),
                Character.PRIVATE_USE.toInt(), Character.UNASSIGNED.toInt() -> continue
            }
            if (pendingSpace) {
                kept.append(' ')
                pendingSpace = false
            }
            kept.appendCodePoint(cp)
        }
        val out = kept.toString()
        if (limit <= 0) return ""
        val boundary = BreakIterator.getCharacterInstance(Locale.ROOT)
        boundary.setText(out)
        var end = boundary.first()
        var count = 0
        while (count < limit) {
            val next = boundary.next()
            if (next == BreakIterator.DONE) return out
            end = next
            count++
        }
        if (end >= out.length) return out
        var cut = out.substring(0, end)
        while (cut.endsWith(" ")) cut = cut.dropLast(1)
        return cut
    }

    private fun isWhitespace(cp: Int): Boolean =
        Character.isWhitespace(cp) || Character.isSpaceChar(cp) || cp == 0x85
}
