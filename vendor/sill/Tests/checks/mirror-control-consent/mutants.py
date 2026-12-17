"""Mutants of the Stop Control hold and the Mirror control rule: each changes one compiled file and must make the check fail.
usage: mutants.py WORKTREE"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module

CHECK = "mirror-control-consent"
SESSION = "Sources/SillHost/HostViewerModeSession.swift"
POLICY = "Sources/SillHost/MirrorControlPolicy.swift"
MUTANTS = [
    ("Stop Control does not set the mark", SESSION,
     """    func markMirrorControlStopped() {
        lock.withLock {
            mirrorControlStopped = true""",
     """    func markMirrorControlStopped() {
        lock.withLock {
            mirrorControlStopped = false"""),
    ("Allow does not clear the mark", SESSION,
     """            guard connection == identity, mirrorControlStopped else { return false }
            mirrorControlStopped = false""",
     """            guard connection == identity, mirrorControlStopped else { return false }
            mirrorControlStopped = true"""),
    ("Allow acts on another connection", SESSION,
     "guard connection == identity, mirrorControlStopped else { return false }",
     "guard mirrorControlStopped else { return false }"),
    ("Stop Control is not kept for the device", POLICY,
     "mutating func stop(_ key: Data) { stopped.insert(key) }",
     "mutating func stop(_ key: Data) { }"),
    ("Allow Control does not clear the device's Stop", POLICY,
     "mutating func allow(_ key: Data) { stopped.remove(key) }",
     "mutating func allow(_ key: Data) { }"),
    ("a removed pairing keeps the Stop", POLICY,
     "mutating func pairingRemoved(_ key: Data) { stopped.remove(key) }",
     "mutating func pairingRemoved(_ key: Data) { }"),
    ("the Stop is read from another device's key", POLICY,
     "func holds(_ key: Data) -> Bool { stopped.contains(key) }",
     "func holds(_ key: Data) -> Bool { !stopped.contains(key) }"),
    ("a saved Stop is lost on reload", POLICY,
     "stopped = Set(saved.stopped.compactMap(Base64URL.decode)).intersection(pairedKeys)",
     "stopped = []"),
    ("an unreadable saved Stop allows every device", POLICY,
     "            } else {\n                stopped = pairedKeys\n            }",
     "            } else {\n                stopped = []\n            }"),
    ("a Space change's retirement sets the mark", SESSION,
     """            guard mirrorControlConsent, mirrorControl == nil, active == .mirror else { return }
            generation = UUID()""",
     """            guard mirrorControlConsent, mirrorControl == nil, active == .mirror else { return }
            mirrorControlStopped = true
            generation = UUID()"""),
    ("a display change clears the mark", SESSION,
     """            self.mirror = mirror
            return ViewerModeState(""",
     """            self.mirror = mirror
            mirrorControlStopped = false
            return ViewerModeState("""),
    ("a stopped ask is admitted", POLICY,
     "        if ask.controlStopped { return .controlStopped }\n", ""),
]

sys.exit(0 if module.mutate(CHECK, MUTANTS, sys.argv[1]) else 1)
