"""Mutants of the Mirror sound and microphone approval: each changes it in one place, is compiled
with the check and must make it fail. usage: mutants.py TREE"""
import os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module

TREE = sys.argv[1]
H = "Sources/SillHost/"
MUTANTS = [
    ("a Mirror listens without the Mac's approved token", H + "ScopedPublication.swift",
     "if grant.mirrorDisplay != nil, grant.mirrorSound == nil { return false }", ""),
    ("a Mirror listens with a token other than the approved one", H + "ScopedPublication.swift",
     "if let request = grant.mirrorSound, request != subscription.uuidString.lowercased() { return false }", ""),
    # The microphone arm: a refusal must leave the publication false and empty, and a failed
    # route must withdraw it.
    ("a refused arm still approves its request", H + "MirrorMicrophoneApproval.swift",
     "let granted: String? = armed ? request : nil", "let granted: String? = request"),
    ("a refused arm still grants the microphone flag", H + "ScopedPublication.swift",
     "value?.microphone = request != nil", "value?.microphone = true"),
    ("a refused arm keeps its earlier request", H + "ScopedPublication.swift",
     "                value?.mirrorMic = request\n",
     "                let kept = value?.mirrorMic\n                value?.mirrorMic = request ?? kept\n"),
    ("a failed route keeps the publication granted", H + "MirrorMicrophoneApproval.swift",
     "publication.setMirrorAudio(mic: true, request: nil, generation: generation, epoch: epoch)",
     "publication.setMirrorAudio(mic: true, request: \"stale\", generation: generation, epoch: epoch)"),
]
ok = module.mutate("mirror-audio-approval", MUTANTS, TREE)
sys.exit(0 if ok else 1)
