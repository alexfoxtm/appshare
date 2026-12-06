package sill.protocol

/** Correlates one scoped picture tap with the editable field it actually selected. */
object ScopedFieldTap {
    const val GENERATION = 1
    /** Hello `mirrorFieldTap` and `viewerModes.mirror.fieldTap`: the same tag on a Full Screen Mirror release. */
    const val MIRROR_GENERATION = 1
    const val MAX_AGE_MS = 6_000L

    fun scope(list: WindowList?): String? = list?.fieldTapScope?.takeIf {
        list.scopedFieldTap == GENERATION && list.scopedWindow == true && list.locked != true &&
            list.offConsole != true && list.active is Source.Window && !list.launchID.isNullOrBlank() && ScopedField.validToken(it)
    }

    /**
     * A Full Screen Mirror release tagged with [token] for the Mirror control [scope]; the host echoes [token] in the
     * kind 207 text hint this release finds in an editor. The session adds the control scope as for any Mirror input.
     */
    fun mirrorRelease(x: Double, y: Double, token: String, scope: String): Map<String, Any?>? =
        if (ScopedField.validToken(token) && ScopedField.validToken(scope)) mapOf("pointer" to linkedMapOf(
            "_0" to PointerAction.LEFT_UP.wire, "x" to x, "y" to y, "fieldTap" to token, "fieldTapScope" to scope,
        )) else null

    fun confirmed(list: WindowList?, tapId: String, expectedScope: String): Boolean =
        scope(list) == expectedScope && ScopedField.validToken(tapId) && list?.fieldTap == tapId &&
            (HostScope.inlineGrant(list) != null || HostScope.fieldGrant(list) != null)
}
