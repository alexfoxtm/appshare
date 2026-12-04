package sill.protocol

/**
 * Kind 213, host to device. A paired hello says `sessionThumbnails` 1. No catalog flag.
 *
 * The payload is 36 ASCII bytes of the list's canonical lowercase `scopedWindowSwitch` UUID,
 * a big-endian window id, then a JPEG. The whole payload is at most [MAX_BYTES].
 *
 * A shot is kept only for that exact paired, unlocked, foreground window list. Replacing the
 * stream drops shots and captions that were still queued. Nothing is written to disk. A window
 * with no retained JPEG keeps its tab caption and icon.
 */
object SessionThumbnails {
    const val GENERATION = 1
    const val KEY = "sessionThumbnails"
    const val MAX_BYTES = 65_536
    const val SCOPE_BYTES = 36
    /** How many sibling JPEGs the header keeps. The rest of the tabs stay, with a placeholder. */
    const val MAX_WINDOWS = 8

    data class Shot(val scope: String, val windowID: Long, val jpeg: ByteArray) {
        override fun equals(other: Any?): Boolean = other is Shot && scope == other.scope &&
            windowID == other.windowID && jpeg.contentEquals(other.jpeg)
        override fun hashCode(): Int = scope.hashCode() xor windowID.hashCode() xor jpeg.contentHashCode()
    }

    /** One tap between Desktop and a listed window. Never Desktop while the share is scoped. */
    data class HostFlip(val source: Source, val caption: String)

    data class Fit(val tiles: Boolean, val chooseApp: Boolean, val hostFlip: Boolean)

    fun parse(payload: ByteArray): Shot? {
        if (payload.size > MAX_BYTES || payload.size < SCOPE_BYTES + 4 + 2) return null
        for (i in 0 until SCOPE_BYTES) {
            val byte = payload[i].toInt() and 0xFF
            if (byte < 0x20 || byte > 0x7E) return null
        }
        val scope = String(payload, 0, SCOPE_BYTES, Charsets.US_ASCII)
        if (!ScopedField.validToken(scope)) return null
        val id = ((payload[SCOPE_BYTES].toLong() and 0xFF) shl 24) or
            ((payload[SCOPE_BYTES + 1].toLong() and 0xFF) shl 16) or
            ((payload[SCOPE_BYTES + 2].toLong() and 0xFF) shl 8) or
            (payload[SCOPE_BYTES + 3].toLong() and 0xFF)
        val jpeg = payload.copyOfRange(SCOPE_BYTES + 4, payload.size)
        if (!isJpeg(jpeg)) return null
        return Shot(scope, id, jpeg)
    }

    fun encode(scope: String, windowID: Long, jpeg: ByteArray): ByteArray {
        val out = ByteArray(SCOPE_BYTES + 4 + jpeg.size)
        val chars = scope.toByteArray(Charsets.US_ASCII)
        chars.copyInto(out, endIndex = minOf(chars.size, SCOPE_BYTES))
        out[SCOPE_BYTES] = (windowID ushr 24).toByte()
        out[SCOPE_BYTES + 1] = (windowID ushr 16).toByte()
        out[SCOPE_BYTES + 2] = (windowID ushr 8).toByte()
        out[SCOPE_BYTES + 3] = windowID.toByte()
        jpeg.copyInto(out, SCOPE_BYTES + 4)
        return out
    }

    /**
     * The live scope, or null when this list cannot show a sibling shot.
     * [WindowPicker.scopedWindows] is the authority for which windows are listed.
     */
    fun scope(list: WindowList?, paired: Boolean, foreground: Boolean): String? {
        if (!paired || !foreground || list == null) return null
        if (WindowPicker.scopedWindows(list).isEmpty()) return null
        return list.scopedWindowSwitch
    }

    fun admits(shot: Shot, list: WindowList?, paired: Boolean, foreground: Boolean): Boolean {
        val live = scope(list, paired, foreground) ?: return false
        return shot.scope == live && WindowPicker.scopedWindows(list).any { it.id == shot.windowID }
    }

    /**
     * Desktop while a whole-host window is up, or that window while the Desktop is up.
     * The host accepts whole-desktop only when the Mac is already in that mode for a local paired
     * session. [localPaired] is that session. A scoped share never returns Desktop.
     */
    fun hostFlip(list: WindowList?, rememberedWindow: Long?, localPaired: Boolean): HostFlip? {
        if (!localPaired || list == null || list.scopedWindow == true || !HostScope.wholeHost(list) || list.locked == true) return null
        return when (val active = list.active) {
            is Source.Window -> HostFlip(Source.Desktop, "Desktop")
            Source.Desktop -> {
                val window = list.windows.firstOrNull { it.id == rememberedWindow } ?: list.windows.firstOrNull()
                    ?: return null
                val caption = SafeText.label(window.title, WindowPicker.MAX_TITLE).ifBlank {
                    SafeText.label(window.appName, WindowPicker.MAX_TITLE).ifBlank { "Window" }
                }
                HostFlip(Source.Window(window.id), caption)
            }
            else -> null
        }
    }

    /**
     * [room] is the header width left after the title and actions. One tile is enough to open
     * the scroller. Choose App uses what remains. The Desktop flip uses the tile slot and does
     * not share it with scoped tiles.
     */
    fun fit(room: Int, tile: Int, choose: Int, wantTiles: Boolean, wantChoose: Boolean, wantFlip: Boolean): Fit {
        if (room <= 0 || tile <= 0) return Fit(tiles = false, chooseApp = false, hostFlip = false)
        if (wantTiles) {
            val tiles = room >= tile
            val chooseFits = wantChoose && choose > 0 && room - (if (tiles) tile else 0) >= choose
            return Fit(tiles, chooseFits, hostFlip = false)
        }
        val flip = wantFlip && room >= tile
        val chooseFits = wantChoose && choose > 0 && room - (if (flip) tile else 0) >= choose
        return Fit(tiles = false, chooseFits, flip)
    }

    /**
     * In-memory shots for one stream. [offer] queues a caption with its JPEG. [sync] publishes
     * the ones that still match the list. [replace] drops both, including anything not yet shown.
     */
    class Reel(private val budget: Int = MAX_WINDOWS * MAX_BYTES) {
        private val images = LinkedHashMap<Long, ByteArray>()
        private val pending = ArrayDeque<Pending>()
        private var scope: String? = null
        private var launchID: String? = null

        private data class Pending(val shot: Shot, val caption: String)

        fun pendingCaptions(): List<String> = pending.map { it.caption }

        fun replace() {
            images.clear()
            pending.clear()
            scope = null
            launchID = null
        }

        fun offer(shot: Shot, list: WindowList?, paired: Boolean, foreground: Boolean): Boolean {
            if (!admits(shot, list, paired, foreground)) return false
            pending.addLast(Pending(shot, caption(list, shot.windowID)))
            return true
        }

        /** Kind 3, bound to the scope this list already published. A non-JPEG or foreign window is dropped. */
        fun offerThumbnail(windowID: Long, jpeg: ByteArray, list: WindowList?, paired: Boolean, foreground: Boolean): Boolean {
            val live = scope(list, paired, foreground) ?: return false
            if (jpeg.size !in 2..MAX_BYTES || !isJpeg(jpeg)) return false
            if (WindowPicker.scopedWindows(list).none { it.id == windowID }) return false
            return offer(Shot(live, windowID, jpeg), list, paired, foreground)
        }

        fun sync(list: WindowList?, paired: Boolean, foreground: Boolean): Map<Long, ByteArray> {
            val next = scope(list, paired, foreground)
            val launch = list?.launchID
            val streamChanged = scope != null && (next == null || next != scope || launch != launchID)
            if (streamChanged) {
                pending.clear()
                images.clear()
            }
            scope = next
            launchID = if (next == null) null else launch
            if (next == null) return emptyMap()
            val allowed = WindowPicker.scopedWindows(list).map { it.id }.toSet()
            for (item in pending) {
                if (item.shot.scope == next && item.shot.windowID in allowed) {
                    images.remove(item.shot.windowID)
                    images[item.shot.windowID] = item.shot.jpeg
                }
            }
            pending.clear()
            images.keys.retainAll(allowed)
            trim()
            return LinkedHashMap(images)
        }

        private fun trim() {
            var used = images.values.sumOf { it.size }
            val ids = ArrayList(images.keys)
            var index = 0
            while (used > budget && index < ids.size) {
                val bytes = images.remove(ids[index])
                index++
                if (bytes != null) used -= bytes.size
            }
        }

        private fun caption(list: WindowList?, id: Long): String {
            val window = list?.windows?.firstOrNull { it.id == id }
            return SafeText.label(window?.title.orEmpty(), WindowPicker.MAX_TITLE).ifBlank { "Untitled Window" }
        }
    }

    private fun isJpeg(jpeg: ByteArray): Boolean =
        jpeg.size >= 2 && jpeg[0] == 0xFF.toByte() && jpeg[1] == 0xD8.toByte()
}
