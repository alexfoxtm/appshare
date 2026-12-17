"""Mutants of Sources/SillMenuBar/StatusText.swift."""
import os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module

T = "Sources/SillMenuBar/StatusText.swift"

MUTANTS = [
    ("idle loses its guidance", T,
     "if notes.isEmpty, attention.isEmpty, hasCoordinator, idleAndDiscoverable(s) { subtitle = idleGuidance }",
     "if false { subtitle = idleGuidance }"),
    ("guidance under a warning", T,
     "if notes.isEmpty, attention.isEmpty, hasCoordinator, idleAndDiscoverable(s) { subtitle = idleGuidance }",
     "if notes.isEmpty, hasCoordinator, idleAndDiscoverable(s) { subtitle = idleGuidance }"),
    ("guidance before the network advertises", T,
     "guard s.devices.isEmpty, s.stream == nil else { return false }\n        if case .advertising = s.network { return true }\n        return false",
     "guard s.devices.isEmpty, s.stream == nil else { return false }\n        return true"),
    ("idle gets the old discovery paragraph back", T,
     'if case .advertising = s.network { return ("No Device Connected", nil) }',
     'if case .advertising(let name) = s.network { return ("Waiting for a Device", "Open AppShare on your device. This Mac appears as “\\(name)”.") }'),
    ("registering gets a paragraph", T,
     'return ("No Device Connected", nil) }\n        return ("Starting…", nil)',
     'return ("No Device Connected", nil) }\n        return ("Starting…", "Registering on the local network…")'),
    ("a connected device is a status line", T,
     "var isStatusLine: Bool { subtitle == nil && source == nil && devices.isEmpty }",
     "var isStatusLine: Bool { subtitle == nil && source == nil }"),
    ("an explanation is a status line", T,
     "var isStatusLine: Bool { subtitle == nil && source == nil && devices.isEmpty }",
     "var isStatusLine: Bool { source == nil && devices.isEmpty }"),
    ("the help tag loses the name", T,
     'p.advertisedName.map { "Devices find this Mac as “\\($0)”." }', "nil"),
]

sys.exit(0 if module.mutate("status-text", MUTANTS, sys.argv[1]) else 1)
