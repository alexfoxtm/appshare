"""Mutants of TextInputFocusPolicy.swift (Sources/SillHost) and TextInputFocus.swift
(Sources/StreamProtocol), the Mac host's half of issue #398: each changes a file in one place, is
compiled with the check and must make it fail. usage: mutants.py WORKTREE"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module

ROOT = sys.argv[1]
POLICY = "Sources/SillHost/TextInputFocusPolicy.swift"
WIRE = "Sources/StreamProtocol/TextInputFocus.swift"
MUTANTS = [
    # What takes text
    ("any role takes text", POLICY, "if let role = reading.role, textRoles.contains(role) { return true }",
     "if reading.role != nil { return true }"),
    ("the editable flag ignored", POLICY, "        if reading.isEditable == true { return true }\n", ""),
    ("any app's group is a terminal", POLICY, "guard isTerminal(reading.bundleID), let role = reading.role else { return false }",
     "guard let role = reading.role else { return false }"),
    # The frame
    ("the frame not clipped", POLICY, "let on = frame.intersection(source)", "let on = frame.offsetBy(dx: -source.minX, dy: -source.minY)"),
    ("the source origin not subtracted", POLICY, "on.minX - source.minX", "on.minX"),
    ("not rounded", POLICY, "(value * 10).rounded() / 10", "value"),
    # The message
    ("the window frame ignored", POLICY, "let inWindow = window == nil || reading.windowFrame.map { $0.intersects(source) } ?? true",
     "let inWindow = true"),
    ("text off the source still editable", POLICY, "guard takesText(reading), inWindow, let frame = frame(reading.frame, in: source) else {\n            return TextInputFocus(editable: false)\n        }\n        return TextInputFocus(editable: true, frame: frame)",
     "guard takesText(reading), inWindow else { return TextInputFocus(editable: false) }\n        return TextInputFocus(editable: true, frame: frame(reading.frame, in: source))"),
    # The debounce
    ("the sent state repeated", POLICY, "if let sent, message == sent.message {", "if false, let sent, message == sent.message {"),
    ("no wait inside the interval", POLICY, "if let sent, now < sent.at + Self.interval {", "if let sent, now < sent.at {"),
    ("flush before the interval", POLICY, "guard let pending, let sent, now >= sent.at + Self.interval else { return nil }",
     "guard let pending, let sent else { return nil }"),
    ("a stop closes nothing", POLICY, "guard let sent, sent.message.editable else { return nil }", "guard let sent else { return nil }"),
    ("resend keeps the sent state", POLICY, "        sent = nil\n        pending = nil\n", "        pending = nil\n"),
    # The wire
    ("an unbounded payload", WIRE, "payload.count <= 512", "payload.count > 0"),
]
ok = module.mutate("text-input-focus", MUTANTS, ROOT)
sys.exit(0 if ok else 1)
