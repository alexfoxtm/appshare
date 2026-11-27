package sill.protocol

/**
 * Last successfully shared Mac app memory. Persists only a stable macOS bundle identifier indexed
 * by saved Mac identity; explicit selection still goes through the live picker's fresh offer.
 */
object RecentSharedApp {
    fun canSuggest(list: WindowList?): Boolean = list != null && list.locked != true

    fun confirmed(list: WindowList?, paired: Boolean): String? {
        val active = list?.active as? Source.Window ?: return null
        if (!paired || list.scopedWindow != true || list.locked == true) return null
        return list.windows.firstOrNull { it.id == active.id }?.bundleID?.takeIf(::validBundleID)
    }

    fun suggested(groups: List<WindowPicker.AppGroup>, bundleID: String?): WindowPicker.AppGroup? =
        bundleID?.takeIf(::validBundleID)?.let { id ->
            groups.firstOrNull { group -> group.windows.any { it.bundleID == id } }
        }

    fun validBundleID(value: String): Boolean =
        value.length in 1..256 && value.all { ch ->
            ch in '0'..'9' || ch in 'A'..'Z' || ch in 'a'..'z' || ch == '.' || ch == '-' || ch == '_' || ch == '+'
        }
}
