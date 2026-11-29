package sill.android

import java.net.URI

/** Plain-text actions initiated locally by the person using the terminal. */
internal object TerminalTextActions {
    const val MAX_PASTE_BYTES = 16 * 1024
    private val webAddress = Regex("https?://[^\\s<>\\\"']+", RegexOption.IGNORE_CASE)

    data class Link(val start: Int, val end: Int, val url: String)

    fun webUrl(text: String): String? {
        if (text.length > 4096 || text.any { it.isISOControl() }) return null
        val uri = try { URI(text) } catch (_: Exception) { return null }
        if (uri.scheme?.lowercase() !in setOf("http", "https") || uri.host.isNullOrEmpty() || uri.userInfo != null) return null
        return uri.toASCIIString()
    }

    fun links(text: String): List<Link> = webAddress.findAll(text).take(100).mapNotNull { match ->
        val candidate = match.value.trimEnd('.', ',', ';')
        webUrl(candidate)?.let { Link(match.range.first, match.range.first + candidate.length, it) }
    }.toList()

    fun pasteText(text: CharSequence): String? {
        if (text.length > MAX_PASTE_BYTES) return null
        val clean = text.filter { it == '\t' || it == '\n' || it == '\r' || !it.isISOControl() }.toString()
        return clean.takeIf { it.isNotEmpty() && it.toByteArray(Charsets.UTF_8).size <= MAX_PASTE_BYTES }
    }
}
