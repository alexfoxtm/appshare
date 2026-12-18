import CoreGraphics

// PairingKeyboardRoom: the connect screen's room while a pairing card has the keyboard.

var failures = 0
func check(_ condition: Bool, _ what: String) {
    if condition { print("ok \(what)") } else { print("FAIL \(what)"); failures += 1 }
}

// Main: a phone typing in landscape keeps the card's whole room above the keyboard; the footer's
// 96 pt never come out of it (375 pt tall, a 216 pt keyboard).
let visible: CGFloat = 375 - 216
check(PairingKeyboardRoom.givesRoom(isPhone: true, editing: true)
      && PairingKeyboardRoom.cardRoom(visibleHeight: visible, footer: 96, reservesFooter: false) == visible,
      "a phone editing: the card has all \(visible) pt above the keyboard")

// Failure: an iPad editing (its keyboard has Return) reserves the footer, and the card is 96 pt
// shorter; a phone with no field focused does too.
check(!PairingKeyboardRoom.givesRoom(isPhone: false, editing: true)
      && !PairingKeyboardRoom.givesRoom(isPhone: true, editing: false)
      && PairingKeyboardRoom.cardRoom(visibleHeight: visible, footer: 96, reservesFooter: true) == visible - 96,
      "an iPad editing, or nothing focused: the footer is kept and the card is 96 pt shorter")

// No room: an iPad with no field focused keeps the footer too; no keyboard room is given.
check(!PairingKeyboardRoom.givesRoom(isPhone: false, editing: false),
      "an iPad not editing: no keyboard room is given")

if failures > 0 { exit(1) }
