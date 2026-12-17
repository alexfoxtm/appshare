package sill.protocol

/**
 * Hardware modifier mapping for a PC-layout keyboard.
 *
 * Raw terminal mode ([macShortcuts] false) keeps physical Ctrl as Control, so Ctrl-C and Ctrl-D
 * reach a terminal (Claude Code) as Control, not as Command-C. Mac shortcut mode swaps them:
 * Ctrl is sent as ⌘ and Meta as ⌃, which is the mapping a Mac keyboard would have used.
 */
object Shortcuts {
    const val HID_C = 0x06
    const val HID_D = 0x07
    const val HID_RETURN = 0x28
    const val HID_V = 0x19
    const val HID_CTRL_LEFT = 0xE0
    const val HID_COMMAND_LEFT = 0xE3

    /** USB HID usage for a letter on the keyboard page, or null. */
    fun letter(c: Char): Int? {
        val lower = c.lowercaseChar()
        return if (lower in 'a'..'z') 0x04 + (lower - 'a') else null
    }

    fun flags(shift: Boolean, alt: Boolean, ctrl: Boolean, meta: Boolean, macShortcuts: Boolean): Long {
        var m = 0L
        if (shift) m = m or Modifiers.SHIFT
        if (alt) m = m or Modifiers.OPTION
        if (macShortcuts) {
            if (ctrl) m = m or Modifiers.COMMAND
            if (meta) m = m or Modifiers.CONTROL
        } else {
            if (ctrl) m = m or Modifiers.CONTROL
            if (meta) m = m or Modifiers.COMMAND
        }
        return m
    }

    /** Ctrl's own keys are ⌘'s, and Meta's are ⌃'s, only while [macShortcuts] is on. */
    fun physicalModifier(usage: Int, macShortcuts: Boolean): Int = if (!macShortcuts) usage else when (usage) {
        0xE0 -> 0xE3
        0xE3 -> 0xE0
        0xE4 -> 0xE7
        0xE7 -> 0xE4
        else -> usage
    }
}
