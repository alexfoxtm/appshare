"""Mutants of the Mirror sound approval: each changes it in one place, is compiled with the check
and must make it fail. usage: mutants.py TREE"""
import os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module

TREE = sys.argv[1]
# Only compiled sources can be mutated here. The Mirror grant line lives in StreamCoordinator.swift,
# which the check reads as text at run time, not compiles: that assertion is proved separately by
# running the check against a reverted copy of that file.
MUTANTS = [
    ("a Mirror listens without the Mac's approved token",
     "Sources/SillHost/ScopedPublication.swift",
     "if grant.mirrorDisplay != nil, grant.mirrorSound == nil { return false }", ""),
    ("a Mirror listens with a token other than the approved one",
     "Sources/SillHost/ScopedPublication.swift",
     "if let request = grant.mirrorSound, request != subscription.uuidString.lowercased() { return false }", ""),
]
ok = module.mutate("mirror-audio-approval", MUTANTS, TREE)
sys.exit(0 if ok else 1)
