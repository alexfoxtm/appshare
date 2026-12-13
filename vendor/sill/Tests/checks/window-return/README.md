# `window-return`

**Checks:** a window-mode soft-keyboard Return that the unlock dialog, the terminal, and the focused field have declined. The old branch marked `.text` and key-down `.key` as `keyUnconfirmed` and posted nothing. iOS Return, `textFieldShouldReturn`, and `insertText` of a newline, and Android `IME_ACTION_DONE`, `IME_ACTION_GO`, `IME_ACTION_SEND`, `KEYCODE_ENTER`, and `commitText` of a newline, arrive as HID Return (`0x28`) or keypad Enter (`0x58`) with no modifiers, or as `"\n"`, `"\r"`, or `"\r\n"`. Each of those is virtual key 36 down, then up. A key-up does not post a second pair. Shift+Return, a letter, and a mixed string stay off this path. `handleScoped` posts that pair before `keyUnconfirmed`.

**Compiles:** `Sources/SillHost/WindowReturnKey.swift`, `Sources/SillHost/TypedText.swift`, and `Sources/StreamProtocol/Input.swift` (`module.py`, `-package-name sill`)
