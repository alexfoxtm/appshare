package sill.android

import sill.protocol.Source
import sill.protocol.WindowList

/** The picture identity a presented buffer and an input grant must agree on. */
internal data class MirrorCapture(
    val generation: String,
    val launchID: String?,
    val display: String,
    val controlScope: String?,
    val space: String? = null,
) {
    fun sameControlGrant(other: MirrorCapture): Boolean = controlScope != null && copy(space = other.space) == other

    /** Match the requested outcome. Starting control always needs a new host acknowledgement. */
    fun acknowledges(before: MirrorCapture, requestedDisplay: String, control: Boolean): Boolean =
        launchID == before.launchID && display == requestedDisplay &&
            if (control) controlScope != null && controlScope != before.controlScope else controlScope == null

    companion object {
        fun from(list: WindowList?): MirrorCapture? {
            if (list == null || list.scopedWindow != true || list.active != Source.Desktop ||
                list.locked == true || list.offConsole == true) return null
            val state = list.viewerModes?.takeIf { it.active == "mirror" } ?: return null
            val mirror = state.mirror ?: return null
            return MirrorCapture(state.generation, list.launchID, mirror.display, mirror.controlScope, mirror.spaces?.current)
        }
    }
}

/** A queued callback from an old codec or an earlier display cannot prove presentation. */
internal fun acceptsMirrorPresentation(
    callback: MirrorCapture, current: MirrorCapture?, codecCurrent: Boolean, foreground: Boolean,
): Boolean = codecCurrent && foreground && callback.controlScope != null && callback == current
