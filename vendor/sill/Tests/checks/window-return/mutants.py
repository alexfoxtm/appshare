"""Mutants of Sources/SillHost/WindowReturnKey.swift. The empty stroke list is the old drop."""
import os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module

F = "Sources/SillHost/WindowReturnKey.swift"

MUTANTS = [
    ("old drop: no strokes", F, "guard count > 0 else { return [] }", "guard count < 0 else { return [] }"),
    ("virtual key is not Return", F, "package static let virtualKey: UInt16 = 36", "package static let virtualKey: UInt16 = 0"),
    ("key-up missing", F,
     "Stroke(virtualKey: virtualKey, down: true), Stroke(virtualKey: virtualKey, down: false)",
     "Stroke(virtualKey: virtualKey, down: true)"),
    ("HID Return ignored", F, "usage == 0x28 || usage == 0x58", "usage == 0x58"),
    ("newline text ignored", F,
     "guard !steps.isEmpty, steps.allSatisfy({ $0 == .returnKey }) else { return 0 }",
     "guard steps.isEmpty, steps.allSatisfy({ $0 == .returnKey }) else { return 0 }"),
    ("Shift+Return stolen", F, "guard modifiers == 0, usage == 0x28 || usage == 0x58 else { return 0 }",
     "guard usage == 0x28 || usage == 0x58 else { return 0 }"),
]

sys.exit(0 if module.mutate("window-return", MUTANTS, sys.argv[1]) else 1)
