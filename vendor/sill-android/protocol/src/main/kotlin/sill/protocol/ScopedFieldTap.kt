package sill.protocol

/** Correlates one scoped picture tap with the editable field it actually selected. */
object ScopedFieldTap {
    const val GENERATION = 1
    const val MAX_AGE_MS = 6_000L

    fun scope(list: WindowList?): String? = list?.fieldTapScope?.takeIf {
        list.scopedFieldTap == GENERATION && list.scopedWindow == true && list.locked != true &&
            list.offConsole != true && list.active is Source.Window && !list.launchID.isNullOrBlank() && ScopedField.validToken(it)
    }

    fun confirmed(list: WindowList?, tapId: String, expectedScope: String): Boolean =
        scope(list) == expectedScope && ScopedField.validToken(tapId) && list?.fieldTap == tapId &&
            (HostScope.inlineGrant(list) != null || HostScope.fieldGrant(list) != null)
}
