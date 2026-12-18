package sill.protocol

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
        val end = graphemeEnd(out, limit)
        if (end >= out.length) return out
        var cut = out.substring(0, end)
        while (cut.endsWith(" ")) cut = cut.dropLast(1)
        return cut
    }

    /** The four information separators are controls, not whitespace (SafeText.swift). */
    private fun isWhitespace(cp: Int): Boolean =
        cp !in 0x1C..0x1F &&
            (Character.isWhitespace(cp) || Character.isSpaceChar(cp) || cp == 0x85)

    /**
     * The UTF-16 end of the first [limit] extended grapheme clusters (UAX #29), so a cut never
     * splits a letter from its combining marks, a flag pair, a skin-tone emoji or a ZWJ sequence.
     */
    internal fun graphemeEnd(text: String, limit: Int): Int {
        if (limit <= 0) return 0
        var i = 0
        var count = 0
        var prev: Break? = null
        var riRun = 0
        var epState = 0 // 0 none, 1 Extended_Pictographic Extend*, 2 the same plus ZWJ
        while (i < text.length) {
            val cp = text.codePointAt(i)
            val cur = breakClass(cp)
            val ep = isExtendedPictographic(cp)
            val boundary = prev != null && isBoundary(prev, cur, ep, riRun, epState)
            if (boundary) {
                if (count == limit) return i
                count++
                riRun = 0
                epState = 0
            } else if (count == 0) {
                count = 1
            }
            riRun = if (cur == Break.RI) {
                if (prev == Break.RI && !boundary) riRun + 1 else 1
            } else {
                0
            }
            epState = when {
                ep -> 1
                epState == 1 && cur == Break.EXTEND -> 1
                epState == 1 && cur == Break.ZWJ -> 2
                else -> 0
            }
            prev = cur
            i += Character.charCount(cp)
        }
        return text.length
    }

    private fun isBoundary(prev: Break, cur: Break, curEp: Boolean, riRun: Int, epState: Int): Boolean {
        if (prev == Break.CR && cur == Break.LF) return false
        if (prev == Break.CONTROL || prev == Break.CR || prev == Break.LF) return true
        if (cur == Break.CONTROL || cur == Break.CR || cur == Break.LF) return true
        if (prev == Break.L && (cur == Break.L || cur == Break.V || cur == Break.LV || cur == Break.LVT)) return false
        if ((prev == Break.LV || prev == Break.V) && (cur == Break.V || cur == Break.T)) return false
        if ((prev == Break.LVT || prev == Break.T) && cur == Break.T) return false
        if (cur == Break.EXTEND || cur == Break.ZWJ || cur == Break.SPACING_MARK) return false
        if (prev == Break.PREPEND) return false
        if (prev == Break.ZWJ && curEp && epState == 2) return false
        if (prev == Break.RI && cur == Break.RI && riRun % 2 == 1) return false
        return true
    }

    private enum class Break {
        OTHER, CR, LF, CONTROL, EXTEND, ZWJ, RI, PREPEND, SPACING_MARK, L, V, T, LV, LVT
    }

    private fun breakClass(cp: Int): Break {
        if (cp == 0x0D) return Break.CR
        if (cp == 0x0A) return Break.LF
        if (cp == 0x200D) return Break.ZWJ
        if (cp == 0x200C || cp in 0x1F3FB..0x1F3FF || cp in 0xFF9E..0xFF9F ||
            cp in 0xE0020..0xE007F) return Break.EXTEND
        if (cp in 0x1F1E6..0x1F1FF) return Break.RI
        if (isPrepend(cp)) return Break.PREPEND
        if (cp in 0x1100..0x115F || cp in 0xA960..0xA97C) return Break.L
        if (cp in 0x1160..0x11A7 || cp in 0xD7B0..0xD7C6) return Break.V
        if (cp in 0x11A8..0x11FF || cp in 0xD7CB..0xD7FB) return Break.T
        if (cp in 0xAC00..0xD7A3) return if ((cp - 0xAC00) % 28 == 0) Break.LV else Break.LVT
        return when (Character.getType(cp)) {
            Character.CONTROL.toInt(), Character.FORMAT.toInt(),
            Character.LINE_SEPARATOR.toInt(), Character.PARAGRAPH_SEPARATOR.toInt() -> Break.CONTROL
            Character.NON_SPACING_MARK.toInt(), Character.ENCLOSING_MARK.toInt() -> Break.EXTEND
            Character.COMBINING_SPACING_MARK.toInt() -> Break.SPACING_MARK
            else -> Break.OTHER
        }
    }

    private fun isPrepend(cp: Int): Boolean =
        cp in 0x0600..0x0605 || cp == 0x06DD || cp == 0x070F || cp in 0x0890..0x0891 ||
            cp == 0x08E2 || cp == 0x0D4E || cp == 0x110BD || cp == 0x110CD ||
            cp in 0x111C2..0x111C3 || cp == 0x1193F || cp == 0x11941 || cp == 0x11A3A ||
            cp in 0x11A84..0x11A89 || cp == 0x11D46 || cp == 0x11F02

    private fun isExtendedPictographic(cp: Int): Boolean = when (cp) {
        0x00A9, 0x00AE, 0x203C, 0x2049, 0x2122, 0x2139 -> true
        in 0x2194..0x2199, in 0x21A9..0x21AA -> true
        in 0x231A..0x231B, 0x2328, 0x2388, 0x23CF -> true
        in 0x23E9..0x23F3, in 0x23F8..0x23FA -> true
        0x24C2 -> true
        in 0x25AA..0x25AB, 0x25B6, 0x25C0, in 0x25FB..0x25FE -> true
        in 0x2600..0x2605, in 0x2607..0x2612, in 0x2614..0x2685 -> true
        in 0x2690..0x2705, in 0x2708..0x2712, 0x2714, 0x2716, 0x271D, 0x2721, 0x2728 -> true
        in 0x2733..0x2734, 0x2744, 0x2747, 0x274C, 0x274E, in 0x2753..0x2755, 0x2757 -> true
        in 0x2763..0x2767, in 0x2795..0x2797, 0x27A1, 0x27B0, 0x27BF -> true
        in 0x2934..0x2935, in 0x2B05..0x2B07, in 0x2B1B..0x2B1C, 0x2B50, 0x2B55 -> true
        0x3030, 0x303D, 0x3297, 0x3299 -> true
        in 0x1F000..0x1FAFF, in 0x1FC00..0x1FFFD -> true
        else -> false
    }
}
