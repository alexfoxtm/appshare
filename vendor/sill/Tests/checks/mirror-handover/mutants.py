"""Mutants of the Mirror slot handover: each changes one compiled file and must make the check fail.
usage: mutants.py WORKTREE"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module

CHECK = "mirror-handover"
POLICY = "Sources/SillHost/MirrorHandoverPolicy.swift"
MUTANTS = [
    ("a name or address replaces instead of the pairing key", POLICY,
     "&& newcomer.fingerprint != nil && newcomer.fingerprint == owner.fingerprint",
     "&& newcomer.fingerprint == owner.fingerprint"),
    ("a connection replaces itself", POLICY,
     "newcomer.connection != owner.connection\n            && newcomer.mirroring",
     "newcomer.mirroring"),
    ("an owner that is not mirroring is replaced", POLICY,
     "&& newcomer.mirroring && owner.mirroring",
     "&& newcomer.mirroring"),
    ("an unpaired newcomer replaces", POLICY,
     "&& newcomer.paired && owner.paired",
     "&& owner.paired"),
    ("a departure carries the Stop hold", POLICY,
     "handover == .sameDeviceReplacement",
     "handover == .ownerDeparted"),
    ("an unpaired spectator is promoted", POLICY,
     "$0.connection != departed && $0.paired && $0.encrypted && $0.local && $0.mirroring",
     "$0.connection != departed && $0.encrypted && $0.local && $0.mirroring"),
    ("the oldest ask wins", POLICY,
     ".max { $0.askedAt < $1.askedAt }?",
     ".min { $0.askedAt < $1.askedAt }?"),
    ("a spectator without consent is promoted", POLICY,
     "&& $0.controlConsent && !$0.automaticControl",
     "&& !$0.automaticControl"),
    ("an automatic-control spectator is promoted", POLICY,
     "&& $0.controlConsent && !$0.automaticControl",
     "&& $0.controlConsent"),
    ("the departing owner is promoted", POLICY,
     "$0.connection != departed && $0.paired",
     "$0.paired"),
]

sys.exit(0 if module.mutate(CHECK, MUTANTS, sys.argv[1]) else 1)
