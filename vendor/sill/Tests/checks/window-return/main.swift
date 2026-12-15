import Foundation

var passed = 0
var failed = 0

func check(_ condition: Bool, _ label: String) {
    if condition {
        passed += 1
        print("ok   \(label)")
    } else {
        failed += 1
        print("FAIL \(label)")
    }
}

let down = WindowReturnKey.Stroke(virtualKey: 36, down: true)
let up = WindowReturnKey.Stroke(virtualKey: 36, down: false)
let pair = [down, up]
let shift: UInt64 = 1 << 17

func strokes(_ event: InputEvent) -> [WindowReturnKey.Stroke] {
    WindowReturnKey.strokes(for: event)
}

/// The old decline: a text event or a key-down became keyUnconfirmed and posted no key.
func oldDrop(_ event: InputEvent) -> Bool {
    switch event {
    case .key(_, true, _), .text: return true
    default: return false
    }
}

func postsReturn(_ event: InputEvent) -> Bool {
    strokes(event) == pair
}

// The events a soft keyboard already emits. Each used to be the old drop.
for (label, event) in [
    ("iOS Return / textFieldShouldReturn / insertText newline as HID Return down", InputEvent.key(hidUsage: 0x28, down: true, modifiers: 0)),
    ("Android IME_ACTION_DONE / GO / SEND and KEYCODE_ENTER as HID Return down", InputEvent.key(hidUsage: 0x28, down: true, modifiers: 0)),
    ("keypad Enter down", InputEvent.key(hidUsage: 0x58, down: true, modifiers: 0)),
    ("insertText / commitText of LF", InputEvent.text("\n")),
    ("insertText / commitText of CR", InputEvent.text("\r")),
    ("insertText / commitText of CRLF", InputEvent.text("\r\n")),
] as [(String, InputEvent)] {
    check(oldDrop(event) && postsReturn(event), label)
}

check(strokes(.text("\n\n")) == pair + pair, "two newlines are two Return pairs")
check(strokes(.key(hidUsage: 0x28, down: false, modifiers: 0)).isEmpty
        && !oldDrop(.key(hidUsage: 0x28, down: false, modifiers: 0)),
      "Return key-up does not post a second pair and is not keyUnconfirmed")
check(strokes(.key(hidUsage: 0x28, down: true, modifiers: shift)).isEmpty
        && oldDrop(.key(hidUsage: 0x28, down: true, modifiers: shift)),
      "Shift+Return stays off this path")
check(strokes(.text("a")).isEmpty && oldDrop(.text("a")), "a letter stays on the old decline")
check(strokes(.text("a\n")).isEmpty && oldDrop(.text("a\n")), "a mixed string is not rewritten as only Return")
check(strokes(.key(hidUsage: 0x04, down: true, modifiers: 0)).isEmpty, "a letter key is not Return")

func allowed(control: Bool = true, frontmost: pid_t? = 41, focused: pid_t? = 41,
             secure: Bool = false, menus: Int? = 0) -> Bool {
    WindowReturnKey.allowsPost(sharedPID: 41, controlOwned: control, frontmostPID: frontmost,
                               focusedAppPID: focused, secureInput: secure, visibleMenuCount: menus)
}

check(!allowed(frontmost: 52), "another app in front blocks Return")
check(!allowed(focused: 52), "another AX-focused app blocks Return")
check(!allowed(frontmost: nil) && !allowed(focused: nil), "unknown foreground or AX focus blocks Return")
check(!allowed(secure: true), "secure input blocks Return")
check(!allowed(menus: 1) && !allowed(menus: nil), "visible or unknown menus block Return")
check(!allowed(control: false), "missing control ownership blocks Return")
check(allowed() && postsReturn(.text("\n")), "owned and focused share allows key 36 down then up")

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
