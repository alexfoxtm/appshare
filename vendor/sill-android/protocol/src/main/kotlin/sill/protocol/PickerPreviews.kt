package sill.protocol

/** Kind 215. The Running Apps picker has its own offer and choice IDs. */
object PickerPreviews {
    const val MAX_BYTES = 65_536
    private const val UUID_BYTES = 36
    private const val JPEG_OFFSET = 2 * UUID_BYTES
    private const val CACHE_BYTES = 96 * MAX_BYTES

    data class Shot(val offer: String, val choice: String, val jpeg: ByteArray)
    data class Card(val jpeg: ByteArray?, val offscreenDetail: String? = null, val loading: Boolean = false)

    fun parse(payload: ByteArray): Shot? {
        if (payload.size !in (JPEG_OFFSET + 2)..MAX_BYTES) return null
        if (payload[JPEG_OFFSET] != 0xFF.toByte() || payload[JPEG_OFFSET + 1] != 0xD8.toByte()) return null
        val offer = String(payload, 0, UUID_BYTES, Charsets.US_ASCII)
        val choice = String(payload, UUID_BYTES, UUID_BYTES, Charsets.US_ASCII)
        if (!ScopedField.validToken(offer) || !ScopedField.validToken(choice)) return null
        return Shot(offer, choice, payload.copyOfRange(JPEG_OFFSET, payload.size))
    }

    /** The host represents an app with its first on-screen window in offer order. */
    fun representative(group: WindowPicker.AppGroup): WindowPicker.Choice =
        group.windows.firstOrNull(::eligible) ?: group.windows.first()

    /**
     * The legacy preview target stays on the first on-screen window. Null when none are on screen.
     */
    fun cardTarget(group: WindowPicker.AppGroup): WindowPicker.Choice? =
        representative(group).takeIf(::eligible)

    private fun eligible(choice: WindowPicker.Choice): Boolean =
        choice.kind == WindowPicker.WINDOW_KIND && choice.detail == null

    /** Compressed, in-memory images for one announced offer. Only page-proven choices can be read. */
    class Catalog(
        val offer: String,
        private val windowPreviews: Boolean = false,
        private val offscreenPreviews: Boolean = false,
    ) {
        private val eligibility = mutableMapOf<String, Boolean>()
        private val seenPages = mutableSetOf<Int>()
        private val images = LinkedHashMap<String, ByteArray>()
        private var imageBytes = 0
        private var complete = false

        fun observePage(page: Int, pageCount: Int, query: String, choices: List<WindowPicker.Choice>) {
            choices.forEach { choice ->
                val allowed = eligible(choice) || offscreenDetail(choice) != null
                eligibility[choice.id] = allowed
                if (!allowed) remove(choice.id)
            }
            if (query.isNotEmpty()) return
            seenPages.add(page)
            complete = seenPages.size == pageCount
            if (complete) {
                val unannounced = images.keys.filter { it !in eligibility }
                unannounced.forEach(::remove)
            }
        }

        /** A same-offer image can precede its page. Hold it compressed until that choice is announced. */
        fun receive(shot: Shot): Boolean {
            if (shot.offer != offer || shot.choice in images) return false
            val allowed = eligibility[shot.choice]
            if (allowed == false || (allowed == null && complete)) return false
            if (imageBytes + shot.jpeg.size > CACHE_BYTES) {
                if (allowed != true) return false
                // Keep already-proven shots ahead of the ones that haven't been matched to a page.
                val early = images.keys.firstOrNull { it !in eligibility } ?: return false
                remove(early)
                if (imageBytes + shot.jpeg.size > CACHE_BYTES) return false
            }
            images[shot.choice] = shot.jpeg
            imageBytes += shot.jpeg.size
            return allowed == true
        }

        fun cardsFor(choices: List<WindowPicker.Choice>, includeLoading: Boolean = false): Map<String, Card> {
            val groups = WindowPicker.groups(choices)
            val targets = if (windowPreviews) groups.flatMap { it.windows } else groups.mapNotNull(::cardTarget)
            return buildMap {
                for (choice in targets) {
                    if (eligibility[choice.id] != true) continue
                    val detail = offscreenDetail(choice)
                    val jpeg = images[choice.id]
                    if (detail != null || (eligible(choice) && (jpeg != null || includeLoading))) {
                        put(choice.id, Card(jpeg, detail, loading = jpeg == null && detail == null))
                    }
                }
            }
        }

        private fun offscreenDetail(choice: WindowPicker.Choice): String? {
            if (!windowPreviews || !offscreenPreviews || choice.kind != WindowPicker.WINDOW_KIND ||
                !choice.detailMatchesWire) return null
            return when (choice.detail) {
                "Minimized", "Off-screen" -> choice.detail
                else -> null
            }
        }

        private fun remove(choice: String) {
            imageBytes -= images.remove(choice)?.size ?: 0
        }
    }
}
