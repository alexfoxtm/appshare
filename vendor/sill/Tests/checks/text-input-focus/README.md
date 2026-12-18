# `text-input-focus`

**Checks:** the Mac host's half of issue #398: what the focused Accessibility element has to be to count as text input (the issue's four roles AXTextField, AXTextArea, AXComboBox and AXSearchField; an element macOS marks editable; a terminal app's focused group or scroll area), and what is not (a button, no role, another app's group); the frame mapped into the shared display or window's own space - moved by the source's origin, clipped to it, rounded to 0.1, nil off it or with no size; the message - editable only for text on the shared source, and only inside the shared window when the window's frame is known, `editable: false` with no frame everywhere else; the debounce - the first change at once, the sent state never repeated, a burst coalesced to its newest state, a bounce back to the sent state sending nothing, and nothing before the interval ends; and kind 225 itself: `TextInputFocus`'s exact JSON keys, its round trip, a missing `type`, a required `editable`, invalid and oversized frames refused, and the kind table with every earlier kind unchanged.

**Compiles:** `Sources/SillHost/TextInputFocusPolicy.swift` with `Sources/StreamProtocol` (`module.py`, `-package-name sill`)

**Mutants:** `TextInputFocusPolicy.swift` and `TextInputFocus.swift`, one change each: every rule above must fail the check when broken.
