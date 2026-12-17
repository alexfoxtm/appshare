# `pairing-keyboard-room`

**Checks:** the connect screen's room while a pairing card has the keyboard on a phone: the card keeps the whole height above the glass (a 375 pt screen with a 216 pt keyboard leaves 159, not 159 less the footer's 96), the footer is left out for it, and an iPad editing (its keyboard has Return) or a phone with no field focused keeps the footer and its height out of the card's room.

**Compiles:** `iOSClient/PairingKeyboardRoom.swift` with swiftc.
