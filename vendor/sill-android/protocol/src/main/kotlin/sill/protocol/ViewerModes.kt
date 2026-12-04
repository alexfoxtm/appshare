package sill.protocol

import java.util.Collections

/** Presentation modes advertised by the paired Mac for this connection. */
object ViewerModes {
    internal const val KEY = "viewerModes"
    internal const val VERSION = 1
    private const val MAX_REQUEST_BYTES = 256
    private val modes = setOf("mirror", "windows", "terminal")

    data class State(val generation: String, val offered: Set<String>, val active: String?, val note: String?)

    internal fun parse(value: Map<String, Any?>?): State? {
        val offer = value ?: return null
        val generation = offer.str("generation")?.takeIf(ScopedField::validToken) ?: return null
        val offered = offer.list("offered") ?: return null
        if (offered.size > modes.size) return null
        val recognized = modes.filterTo(linkedSetOf()) { it in offered }
        if (recognized.size != offered.size) return null
        val active = offer["active"]
        if (active != null && (active !is String || active !in modes)) return null
        val note = offer["note"]
        if (note != null && note !is String) return null
        return State(generation, Collections.unmodifiableSet(recognized), active,
            note?.let { SafeText.label(it, 160) }?.takeIf { it.isNotEmpty() })
    }

    internal fun request(generation: String, mode: String): ByteArray? {
        if (!ScopedField.validToken(generation) || mode !in modes) return null
        return Json.bytes(mapOf("generation" to generation, "mode" to mode)).takeIf { it.size <= MAX_REQUEST_BYTES }
    }
}
