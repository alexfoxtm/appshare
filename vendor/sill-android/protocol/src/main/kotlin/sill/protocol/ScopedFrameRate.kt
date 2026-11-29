package sill.protocol

/**
 * Per-share cadence for one approved window.
 *
 * The host puts `WindowList.scopedFrameRate` on a live, paired, unlocked scoped window while
 * adaptive pacing is on: `{scope, full}`. `scope` is the lowercase UUID of that grant. `full`
 * is the host's current ack. An old host omits the key. Any other shape is dropped and the
 * rest of the list still parses.
 *
 * A change is one kind 9 viewport: the session's current geometry plus the same object with
 * `full` toggled. The host applies only the cadence. That object is not part of the viewport
 * kept for a later fit or for reconnect.
 */
data class ScopedFrameRate(val scope: String, val full: Boolean) {
    companion object {
        /**
         * The ack on this list, or null. [grant] is the list's current approved scope.
         * A bad object does not fail the rest of the window list.
         */
        fun advertised(
            scopedWindow: Boolean?,
            locked: Boolean?,
            offConsole: Boolean?,
            active: Source,
            grant: String?,
            raw: Map<String, Any?>?,
        ): ScopedFrameRate? {
            if (scopedWindow != true || locked == true || offConsole == true || raw == null) return null
            if (active !is Source.Window) return null
            val scope = raw.str("scope") ?: return null
            if (grant == null || scope != grant || !ScopedField.validToken(scope)) return null
            val full = raw.bool("full") ?: return null
            return ScopedFrameRate(scope, full)
        }

        /**
         * The ack a menu may show. The checked state is only this host value.
         * A click still has to name this same ack.
         */
        fun offer(
            list: WindowList?,
            paired: Boolean,
            foreground: Boolean,
            listedHere: Boolean,
            switching: Boolean,
            geometryReady: Boolean,
        ): ScopedFrameRate? {
            if (!paired || !foreground || !listedHere || switching || !geometryReady) return null
            val rate = list?.scopedFrameRate ?: return null
            if (list.scopedWindow != true || list.locked == true || list.offConsole == true) return null
            if (list.active !is Source.Window || rate.scope != list.scopedWindowSwitch) return null
            return rate
        }

        /**
         * Kind 9 for a toggle of [rendered]. [geometry] is the viewport this session would
         * send with no cadence command. The result adds `scopedFrameRate` and must be sent
         * without replacing the cached viewport.
         */
        fun command(
            geometry: Map<String, Any?>,
            rendered: ScopedFrameRate,
            current: ScopedFrameRate?,
            full: Boolean,
        ): Map<String, Any?>? {
            if (current == null || current != rendered || rendered.full == full) return null
            if (geometry.containsKey("scopedFrameRate")) return null
            if (!ScopedField.validToken(rendered.scope)) return null
            val width = geometry.double("width") ?: return null
            val height = geometry.double("height") ?: return null
            if (!width.isFinite() || !height.isFinite() || width !in 1.0..16384.0 || height !in 1.0..16384.0) return null
            val body = LinkedHashMap(geometry)
            body["scopedFrameRate"] = linkedMapOf("scope" to rendered.scope, "full" to full)
            return body
        }
    }
}
