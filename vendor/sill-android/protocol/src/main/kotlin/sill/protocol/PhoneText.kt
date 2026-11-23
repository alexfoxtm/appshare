package sill.protocol

/**
 * Which text path the phone uses for one window list.
 *
 * An inline grant on an earlier list must not hide [WindowList.scopedField] once this list omits
 * inline. A real Mac often publishes only the legacy field token: the focused control did not
 * qualify for inline edits, or the inline grant is late or later withdrawn. The keyboard then
 * commits through the legacy field grant. A current inline grant takes precedence.
 */
object PhoneText {
    enum class Route { INLINE, FIELD, TERMINAL, NONE }

    fun route(list: WindowList?): Route = when {
        HostScope.inlineGrant(list) != null -> Route.INLINE
        HostScope.fieldGrant(list) != null -> Route.FIELD
        HostScope.allowsText(list) -> Route.TERMINAL
        else -> Route.NONE
    }

    /**
     * The list [FieldComposer] may observe. Null only when this list itself has an inline grant.
     * A grant seen on a previous list is not an argument.
     */
    fun fieldList(list: WindowList): WindowList? = if (route(list) == Route.INLINE) null else list

    /**
     * Open the native keyboard for a tap that resolved to a fresh scoped field grant.
     * A late list after the tap window uses the keyboard control instead of opening on its own.
     * An unchanged grant does not open the keyboard again.
     */
    fun openFieldKeyboard(list: WindowList?, tapPending: Boolean, grantChanged: Boolean): Boolean =
        tapPending && grantChanged && route(list) == Route.FIELD

    fun openTerminalComposerOnTap(list: WindowList?): Boolean =
        list?.scopedWindow == true && route(list) == Route.TERMINAL

    fun terminalInputUnavailable(list: WindowList?): Boolean {
        if (list?.scopedWindow != true || list.locked == true || list.terminalInput != 0 || route(list) != Route.NONE) return false
        val active = list.active as? Source.Window ?: return false
        return list.windows.singleOrNull { it.id == active.id }?.bundleID == "com.googlecode.iterm2"
    }
}
