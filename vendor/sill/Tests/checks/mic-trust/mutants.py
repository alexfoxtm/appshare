"""MicrophoneGrant mutants (Sources/SillHost/MicrophoneGrant.swift and PairedDevice's grant in
Sources/SillHost/HostIdentity.swift): each copies the checked sources, changes one behavior, and
must compile and make mic-trust/main.swift fail. usage: mutants.py ROOT"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module
G = "Sources/SillHost/MicrophoneGrant.swift"
H = "Sources/SillHost/HostIdentity.swift"
M = [
    # The grant lookup.
    ("an unpaired key asks once", G,
     "guard let device = devices.first(where: { $0.fingerprint == fingerprint }) else { return .notPaired }",
     "guard let device = devices.first(where: { $0.fingerprint == fingerprint }) else { return .needsTrust }"),
    ("a session key is always granted", G,
     "guard let device = devices.first(where: { $0.fingerprintData == fingerprint }) else { return .notPaired }\n        return device.microphoneGrant == true ? .granted : .needsTrust",
     "guard let device = devices.first(where: { $0.fingerprintData == fingerprint }) else { return .notPaired }\n        return .granted"),
    ("a grant is for any pairing", G,
     "devices.first(where: { $0.fingerprint == fingerprint })",
     "devices.first"),
    ("a granted device asks again", G,
     "guard let device = devices.first(where: { $0.fingerprint == fingerprint }) else { return .notPaired }\n        return device.microphoneGrant == true ? .granted : .needsTrust",
     "guard let device = devices.first(where: { $0.fingerprint == fingerprint }) else { return .notPaired }\n        return .needsTrust"),
    # Allow and revoke.
    ("Allow grants nothing", G,
     "next[index].microphoneGrant = value",
     "next[index].microphoneGrant = nil"),
    ("Revoke keeps the grant", G,
     "next[index].microphoneGrant = value",
     "next[index].microphoneGrant = true"),
    ("an Allow creates the trust list", G,
     "try store.savePaired(next, createIfMissing: false)",
     "try store.savePaired(next, createIfMissing: true)"),
    ("an Allow writes an existing grant again", G,
     "        guard devices[index].microphoneGrant != value else { return nil }\n",
     ""),
    ("a refused save still publishes the grant", G,
     "        do { try store.savePaired(next, createIfMissing: false) } catch {\n            return \"AppShare couldn’t save this permission.\"\n        }\n        devices = next",
     "        do { try store.savePaired(next, createIfMissing: false) } catch {}\n        devices = next"),
    ("a stale trust list is written back", G,
     "guard let saved = try? store.readPaired(), saved == devices else {",
     "guard (try? store.readPaired()) != nil else {"),
    ("no store grants in memory", G,
     "guard let store else { return \"The paired devices store is unavailable.\" }",
     "guard let store else { if let index { devices[index].microphoneGrant = value }; return nil }"),
    ("a missing identity grants nothing but succeeds", G,
     "guard let index else { return \"The pairing changed. Select the current device.\" }",
     "guard let index else { return nil }"),
    # A replacement pairing.
    ("a replacement pairing keeps the grant", H,
     "        replacement.microphoneGrant = nil\n",
     ""),
    ("a replacement pairing keeps file receive", H,
     "        replacement.allowFileReceive = nil\n",
     ""),
]
sys.exit(0 if module.mutate("mic-trust", M, sys.argv[1]) else 1)
