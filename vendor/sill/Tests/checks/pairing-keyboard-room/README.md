# `pairing-keyboard-room`

**Checks:** the connect screen's room while a pairing card has the keyboard on a phone: the card keeps the whole height above the glass (a 375 pt screen with a 216 pt keyboard leaves 159, not 159 less the footer's 96), the footer is left out for it, and an iPad editing (its keyboard has Return) or either device with no field focused keeps the footer and its height out of the card's room.

**Mutants:** `run.sh --mutants` changes one behavior at a time in its own copy of the sources (one folder per mutant under `.build/checks/pairing-keyboard-room/mutants/`, never the file itself) and requires this check to fail on every one.

**Compiles:** `iOSClient/PairingKeyboardRoom.swift` with swiftc as one module with `main.swift` (`module.txt`, `module.py`).
