"""Each mutant of the three-app model and of MicrophoneRoute must fail the mic-three-apps check:
a reader left on the old source, two dropped packets, a feedback path, a replaced device, a
restarted reader, or a restore that leaves the phone or the default behind.
usage: mutants.py ROOT"""
import os, sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import module

MODEL = "Tests/checks/mic-three-apps/model.swift"
ROUTE = "Sources/SillHost/MicrophoneRoute.swift"
MUTANTS = [
    ("the arm leaves the pass-through on the Mac", MODEL, "        passthrough = .phone", "        passthrough = .mac"),
    ("the switch drops two packets", MODEL, "        passthrough = .phone", "        gap = 2\n        passthrough = .phone"),
    ("the pass-through forwards the device's own output", MODEL,
     "    private(set) var passthrough: ReaderHearing = .mac", "    private(set) var passthrough: ReaderHearing = .feedback"),
    ("the arm replaces the device", MODEL, "        passthrough = .phone", "        restarts += 1\n        passthrough = .phone"),
    ("the already-running reader is restarted", MODEL, "        passthrough = .phone",
     "        activeRunning = false\n        passthrough = .phone"),
    ("the restore leaves the phone in the pass-through", MODEL, "        passthrough = .mac", "        passthrough = .phone"),
    ("the restore leaves the default on AppShare Microphone", ROUTE,
     "        guard system.setDefaultInput(target), system.defaultInputUID() == target else { return .failed }",
     "        guard true, system.defaultInputUID() == target else { return .failed }"),
]
module.mutate("mic-three-apps", MUTANTS, sys.argv[1] if len(sys.argv) > 1 else os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..")))
