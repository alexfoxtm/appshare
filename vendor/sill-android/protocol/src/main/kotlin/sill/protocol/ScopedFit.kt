package sill.protocol

import kotlin.math.max
import kotlin.math.min

/**
 * Kind 9 for one paired scoped session.
 *
 * The host puts `WindowList.scopedViewport` 1 on the waiting list and on the active list.
 * This device adds `fitSharedWindow` to the existing viewport only after that advertisement,
 * and only for the paired session that received it. The viewport sent to start the connection,
 * and every viewport for a whole-host session, omit the flag.
 *
 * The size is the usable picture in Android dp. The app bar and the system insets reduce it,
 * and so does an explicit trackpad that overlaps the picture. The hinge is not part of it.
 * The software keyboard, and a local zoom or pan, are not.
 */
object ScopedFit {
    const val GENERATION = 1

    data class Insets(val left: Int, val top: Int, val right: Int, val bottom: Int)

    data class Picture(val widthDp: Double, val heightDp: Double)

    /** Waiting (`active` none) and a live window both qualify. Locked and whole-host lists do not. */
    fun offered(list: WindowList?): Boolean =
        list != null &&
            list.scopedWindow == true &&
            list.locked != true &&
            list.scopedViewport == GENERATION

    /**
     * The callback still belongs to the session on screen.
     * A launch id matches until this session has seen one. A different Mac never matches.
     */
    fun sameSession(sessionMac: String?, sessionLaunch: String?, callbackMac: String?, callbackLaunch: String?): Boolean {
        if (sessionMac.isNullOrEmpty() || callbackMac.isNullOrEmpty() || sessionMac != callbackMac) return false
        if (sessionLaunch != null && callbackLaunch != sessionLaunch) return false
        return true
    }

    /**
     * Whether the trackpad is showing.
     * A scoped session starts on direct touch, so a saved preference does not turn the pad on.
     * [explicit] is the Show/Hide Trackpad choice made during this session, and it wins.
     */
    fun trackpadEnabled(stored: Boolean, scoped: Boolean, explicit: Boolean?): Boolean =
        explicit ?: (stored && !scoped)

    fun mayFit(
        list: WindowList?,
        paired: Boolean,
        sessionMac: String?,
        sessionLaunch: String?,
        callbackMac: String?,
        callbackLaunch: String?,
    ): Boolean = paired && offered(list) && sameSession(sessionMac, sessionLaunch, callbackMac, callbackLaunch)

    /**
     * Top of an explicit trackpad that actually covers the picture, measured with the keyboard closed.
     * [imeShifted] is the same pad after the software keyboard moves or hides it. It never changes the
     * result: opening the keyboard must not resize the shared window, including while Trackpad is on.
     * A pad that only exists in [imeShifted], or that sits in the other fold pane, does not cut the picture.
     */
    fun hostTrackpadTop(keyboardClosed: PixelRect?, imeShifted: PixelRect?, picture: PixelRect): Int? {
        if (keyboardClosed == null) return null
        if (imeShifted != null && !covers(keyboardClosed, picture) && covers(imeShifted, picture)) return null
        if (!covers(keyboardClosed, picture)) return null
        return keyboardClosed.top
    }

    private fun covers(band: PixelRect, picture: PixelRect): Boolean =
        band.left < picture.right && band.right > picture.left &&
            band.top < picture.bottom && band.bottom > picture.top

    /**
     * Usable picture in pixels. [picture] already excludes the hinge.
     * [chromeBottom] is the app bar's bottom when that bar overlaps the picture, otherwise the picture's top.
     * [trackpadTop] is an explicit trackpad that overlaps the picture, from [hostTrackpadTop].
     * [insets] are system insets. The IME is not an inset.
     */
    fun usablePixels(
        viewWidth: Int,
        viewHeight: Int,
        picture: PixelRect,
        insets: Insets,
        chromeBottom: Int,
        trackpadTop: Int?,
    ): PixelRect {
        if (viewWidth <= 0 || viewHeight <= 0) return PixelRect(0, 0, 0, 0)
        val left = maxOf(picture.left, insets.left, 0)
        val top = maxOf(picture.top, insets.top, chromeBottom, 0)
        var right = min(picture.right, viewWidth - max(0, insets.right))
        var bottom = min(picture.bottom, viewHeight - max(0, insets.bottom))
        if (trackpadTop != null) bottom = min(bottom, trackpadTop)
        if (right < left) right = left
        if (bottom < top) bottom = top
        return PixelRect(left, top, right, bottom)
    }

    fun pictureDp(pixels: PixelRect, density: Float): Picture? {
        val held = FoldPosture.viewportDp(pixels, density) ?: return null
        return Picture(held.first, held.second)
    }

    /**
     * Whether to send kind 9 now that the host has offered a fit.
     * The first send after negotiation goes out even when the pane matches the size already sent
     * without the flag. A later send needs a different pane. Keyboard and zoom never reach this
     * as a new pane: they are not part of [Picture].
     */
    fun shouldSend(previous: Picture?, next: Picture, negotiated: Boolean, alreadySentFit: Boolean): Boolean {
        if (!negotiated) return false
        if (!next.widthDp.isFinite() || !next.heightDp.isFinite()) return false
        if (!alreadySentFit) return true
        return previous != next
    }
}
