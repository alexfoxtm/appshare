#!/bin/bash
# Check the production source wiring without posting events or changing the Mac's HID state.
#   Tests/checks/input-injector/run.sh
#   Tests/checks/input-injector/run.sh --mutants   one-behavior mutants; each must fail it
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../../.." && pwd)"
if [ "${1:-}" = "--mutants" ]; then
    source "$here/../common.sh"
    run_mutants python3 "$here/mutants.py" "$root"
    exit
fi
swift - "${1:-$root/Sources/SillHost/InputInjector.swift}" <<'SWIFT'
import Foundation

let injector = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)

func body(startingAt declaration: String) -> Substring {
    guard let start = injector.range(of: declaration),
          let end = injector.range(of: "\n    }", range: start.upperBound..<injector.endIndex) else {
        return ""
    }
    return injector[start.upperBound..<end.lowerBound]
}

let source = body(startingAt: "private let source: CGEventSource? = {")
let post = body(startingAt: "private func post(_ event: CGEvent, delivery: Delivery = .hid) -> Bool {")
let pointer = body(startingAt: "private func pointer(_ action: PointerAction")
let scroll = body(startingAt: "private func postScroll(at location: CGPoint")
let modifiers = body(startingAt: "private func effectiveMouseFlags() -> CGEventFlags {")
let chord = body(startingAt: "func chord(keyCode: UInt16, flags: UInt64) {")

guard source.contains("CGEventSource(stateID: .privateState)"),
      source.contains("source.userData = DarkenPolicy.eventTag"),
      post.contains("guard source != nil else { return false }"),
      pointer.contains("CGEvent(mouseEventSource: source"),
      pointer.contains("event.flags = effectiveMouseFlags()"),
      scroll.contains("CGEvent(scrollWheelEvent2Source: source"),
      scroll.contains("event.flags = effectiveMouseFlags()") else {
    fputs("FAIL: Injected clicks, drags and scrolls must use the tagged private source and explicit flags.\n", stderr)
    exit(1)
}

guard injector.contains("modifierBits = KeyStrokes.shift | KeyStrokes.control | KeyStrokes.option | KeyStrokes.command"),
      injector.contains("dryRun ? 0 : CGEventSource.flagsState(.hidSystemState).rawValue"),
      modifiers.contains("keys.heldFlags | (hidFlags & Self.modifierBits)"),
      chord.contains("keys.heldFlags | (hidFlags & (GestureChords.modifierBits | KeyStrokes.capsLock))"),
      chord.contains("KeyStrokes.chord(virtualKey: keyCode, flags: flags, before: before)") else {
    fputs("FAIL: Pointer and chord flags must retain held modifiers and discard unrelated HID bits.\n", stderr)
    exit(1)
}

// Kind 8's pen fields never change which button owns a drag: a move while only the right button is
// held stays a right drag (a Galaxy stylus's side button), and the tablet override skips it.
guard pointer.contains("else if right.isDown { type = .rightMouseDragged; button = .right; clicks = right.clicks }"),
      pointer.contains("if let tablet, action == .move, !(right.isDown && !left.isDown) {") else {
    fputs("FAIL: a move carrying pen fields must stay the right button's drag while only it is held.\n", stderr)
    exit(1)
}

print("PASS: InputInjector private source, event tag, modifier restoration and pen-button wiring")
SWIFT
