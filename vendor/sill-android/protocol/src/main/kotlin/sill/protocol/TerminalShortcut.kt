package sill.protocol

/** Named operations whose prefix and suffix reach iTerm2 in one scoped write. */
enum class TerminalShortcut(val wire: String) {
    TMUX_SPLIT_HORIZONTAL("tmuxSplitHorizontal"),
    TMUX_SPLIT_VERTICAL("tmuxSplitVertical"),
    TMUX_NEXT_PANE("tmuxNextPane");

    companion object {
        const val GENERATION = 1
        private const val LEGACY_CONTROLS = "acdelruwz"
        private const val EXTRA_CONTROLS = "bfghknpty"

        fun offered(list: WindowList?): Boolean {
            if (list?.terminalKeyExtras != GENERATION || !PhoneText.openTerminalComposerOnTap(list)) return false
            val active = list.active as? Source.Window ?: return false
            return list.windows.singleOrNull { it.id == active.id }?.bundleID == "com.googlecode.iterm2"
        }

        /** USB HID usage of an explicitly modified ASCII letter supported by the host. */
        fun controlUsage(character: Char, extras: Boolean): Int? {
            if (character !in 'a'..'z' && character !in 'A'..'Z') return null
            val lower = character.lowercaseChar()
            return if (lower in LEGACY_CONTROLS || (extras && lower in EXTRA_CONTROLS)) lower - 'a' + 0x04 else null
        }

        internal fun recognizes(event: Map<String, Any?>): Boolean {
            val action = event["terminalShortcut"] as? Map<*, *> ?: return false
            return event.size == 1 && action.size == 1 && entries.any { it.wire == action["_0"] }
        }

        internal fun isExtraControlKey(event: Map<String, Any?>): Boolean {
            val key = event["key"] as? Map<*, *> ?: return false
            val modifiers = (key["modifiers"] as? Number)?.toLong() ?: return false
            // Caps Lock and the keypad bits are ignored by the Mac terminal adapter too.
            if (modifiers and ((1L shl 16) or (1L shl 21)).inv() != Modifiers.CONTROL) return false
            val usage = (key["hidUsage"] as? Number)?.toInt() ?: return false
            return usage in 0x04..0x1d && ('a' + (usage - 0x04)) in EXTRA_CONTROLS
        }
    }
}
