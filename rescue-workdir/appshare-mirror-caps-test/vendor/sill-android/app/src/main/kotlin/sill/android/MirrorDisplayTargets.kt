package sill.android

import sill.protocol.ViewerModes

/** Current Screen and Virtual Display targets, in segment order. */
internal fun mirrorDisplayTargets(displays: List<ViewerModes.Display>, currentId: String?): List<ViewerModes.Display?> {
    val (virtual, screens) = displays.partition { it.role == "virtual" }
    return listOf(
        screens.firstOrNull { it.id == currentId } ?: screens.firstOrNull(),
        virtual.firstOrNull { it.id == currentId } ?: virtual.firstOrNull(),
    )
}
