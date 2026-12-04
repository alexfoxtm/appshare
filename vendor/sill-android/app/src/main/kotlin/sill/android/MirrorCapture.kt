package sill.android

import sill.protocol.Source
import sill.protocol.WindowList

/** The current input lease, which also names its picture. */
internal data class MirrorCapture(
    val generation: String,
    val launchID: String?,
    val display: String,
    val controlScope: String?,
    val space: String? = null,
    val pictureScope: String? = null,
    val inputPaused: Boolean = false,
) {
    val picture: MirrorPicture
        get() = MirrorPicture(pictureScope ?: generation, launchID, display, space,
            controlScope.takeIf { pictureScope == null })

    fun sameControlGrant(other: MirrorCapture): Boolean =
        controlScope != null && controlScope == other.controlScope && picture.copy(space = other.space) == other.picture

    fun canCarryPresentation(to: MirrorCapture): Boolean =
        controlScope == to.controlScope && picture == to.picture && (!inputPaused || to.inputPaused)

    /** A display change must identify its own picture and any newly granted control scope. */
    fun acknowledges(before: MirrorCapture, requestedDisplay: String, control: Boolean?): Boolean =
        launchID == before.launchID && display == requestedDisplay && when (control) {
            true -> controlScope != null && controlScope != before.controlScope
            false -> controlScope == null
            null -> display != before.display && (pictureScope == null || pictureScope != before.pictureScope) &&
                (controlScope == null || controlScope != before.controlScope)
        }

    companion object {
        fun from(list: WindowList?): MirrorCapture? {
            if (list == null || list.scopedWindow != true || list.active != Source.Desktop ||
                list.locked == true || list.offConsole == true) return null
            val state = list.viewerModes?.takeIf { it.active == "mirror" } ?: return null
            val mirror = state.mirror ?: return null
            return MirrorCapture(state.generation, list.launchID, mirror.display, mirror.controlScope,
                mirror.workspaces?.displays?.singleOrNull { it.display == mirror.display }?.current
                    ?: mirror.spaces?.current, mirror.pictureScope, mirror.inputPaused)
        }
    }
}

/** A sent thumbnail focus may briefly retire Mirror before its destination is published. */
internal class MirrorFocusWait(val before: MirrorCapture) {
    var waiting = false
        private set

    fun retain(list: WindowList): Boolean {
        val modes = list.viewerModes ?: return false
        if (list.launchID != before.launchID || list.scopedWindow != true || list.locked == true ||
            list.offConsole == true || modes.note != null || "mirror" !in modes.offered) return false
        if (modes.active == null && (list.active == Source.None || list.active == Source.Desktop)) {
            waiting = true
            return true
        }
        return !waiting && MirrorCapture.from(list)?.picture == before.picture
    }
}

/** Older hosts bind their picture to the complete offer and input lease. */
internal data class MirrorPicture(
    val scope: String, val launchID: String?, val display: String, val space: String?, val legacyControlScope: String?,
)

/** A queued callback from an old codec or an earlier display cannot prove presentation. */
internal fun acceptsMirrorPresentation(
    callback: MirrorPicture, current: MirrorCapture?, presentationUs: Long, earliestUs: Long,
    codecCurrent: Boolean, foreground: Boolean,
): Boolean = codecCurrent && foreground && current?.controlScope != null && callback == current.picture &&
    presentationUs >= earliestUs
