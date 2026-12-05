package sill.protocol

/**
 * Kind 217, host to a viewer whose hello said [KEY] 1.
 *
 * The payload is 36 ASCII bytes of the display's lowercase UUID, the Space id as a big-endian
 * unsigned 64-bit integer, then a JPEG. The whole payload is at most [MAX_BYTES]. Space id 0
 * is refused. A viewer that does not know the kind ignores it.
 */
object MirrorWorkspacePreviews {
    const val VERSION = 1
    const val KEY = "mirrorWorkspacePreviews"
    const val MAX_BYTES = 65_536
    private const val PREFIX = 44

    data class Shot(val display: String, val space: String, val jpeg: ByteArray) {
        override fun equals(other: Any?) = other is Shot && display == other.display &&
            space == other.space && jpeg.contentEquals(other.jpeg)
        override fun hashCode() = display.hashCode() xor space.hashCode() xor jpeg.contentHashCode()
    }

    enum class CardPicture { LOCAL, HOST, NONE }

    /** A picture taken on this device wins over the host's picture of the same desktop. */
    fun choose(hasLocal: Boolean, hasHost: Boolean): CardPicture = when {
        hasLocal -> CardPicture.LOCAL
        hasHost -> CardPicture.HOST
        else -> CardPicture.NONE
    }

    /** The catalog allows 32 Spaces on each display. Host pictures use that bound, not a smaller cap. */
    const val HOST_PICTURE_LIMIT = 32

    /** A viewer asks once for the pictures it cleared. This is not a JPEG, so [parse] refuses it. */
    val RETURN_ASK = "return".toByteArray(Charsets.US_ASCII)

    fun isReturnAsk(payload: ByteArray) = payload.contentEquals(RETURN_ASK)

    /**
     * Listed cards on [grantedDisplay], in catalog order, at most [limit].
     * Cards of other displays cannot hold a host picture, so they do not count and are not kept.
     * A card that left the list is absent. A local snapshot does not drop the host picture;
     * the snapshot still wins when the card is drawn. A later card does not evict an earlier one.
     */
    fun hostPicturesToKeep(
        listed: List<Pair<String, String>>,
        grantedDisplay: String?,
        limit: Int = HOST_PICTURE_LIMIT,
    ): List<Pair<String, String>> {
        if (grantedDisplay.isNullOrEmpty() || limit <= 0) return emptyList()
        val kept = ArrayList<Pair<String, String>>()
        val seen = HashSet<Pair<String, String>>()
        for (card in listed) {
            if (!card.first.equals(grantedDisplay, ignoreCase = true)) continue
            if (!seen.add(card)) continue
            if (kept.size >= limit) continue
            kept.add(card)
        }
        return kept
    }

    fun encode(display: String, space: String, jpeg: ByteArray): ByteArray? {
        if (!ScopedField.validToken(display)) return null
        val id = spaceID(space) ?: return null
        if (jpeg.size < 4 || jpeg.size > MAX_BYTES - PREFIX) return null
        if (jpeg[0] != 0xFF.toByte() || jpeg[1] != 0xD8.toByte()) return null
        val out = ByteArray(PREFIX + jpeg.size)
        display.toByteArray(Charsets.US_ASCII).copyInto(out, endIndex = 36)
        for (shift in 0 until 8) out[36 + shift] = (id shr ((7 - shift) * 8)).toByte()
        jpeg.copyInto(out, PREFIX)
        return out
    }

    fun parse(payload: ByteArray): Shot? {
        if (payload.size !in (PREFIX + 4)..MAX_BYTES) return null
        for (index in 0 until 36) {
            val byte = payload[index].toInt() and 0xFF
            if (byte < 0x20 || byte > 0x7E) return null
        }
        val display = String(payload, 0, 36, Charsets.US_ASCII)
        if (!ScopedField.validToken(display)) return null
        var id = 0UL
        for (index in 0 until 8) id = (id shl 8) or (payload[36 + index].toUByte().toULong())
        if (id == 0UL) return null
        if (payload[PREFIX] != 0xFF.toByte() || payload[PREFIX + 1] != 0xD8.toByte()) return null
        return Shot(display, id.toString(), payload.copyOfRange(PREFIX, payload.size))
    }

    private fun spaceID(text: String): ULong? {
        if (text.isEmpty() || text.length > 20 || (text.length > 1 && text[0] == '0')) return null
        if (text.any { it !in '0'..'9' }) return null
        val value = text.toULongOrNull() ?: return null
        return value.takeIf { it > 0UL && it.toString() == text }
    }
}
