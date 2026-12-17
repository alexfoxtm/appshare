"""mic-trust mutants (Sources/SillHost/MicrophoneGrant.swift, and HostIdentity.swift's PairedDevice): each changes the
grant in one place, must compile and make mic-trust/main.swift fail. usage: mutants.py ROOT"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module
G = "Sources/SillHost/MicrophoneGrant.swift"
H = "Sources/SillHost/HostIdentity.swift"
M = [
    # What an arm reads.
    ("an unpaired key reads as paired, asking", G,
     "devices.first(where: { $0.fingerprint == fingerprint }) else { return .notPaired }",
     "devices.first(where: { $0.fingerprint == fingerprint }) else { return .needsTrust }"),
    ("a paired device with no grant arms without asking", G,
     "guard let device = devices.first(where: { $0.fingerprint == fingerprint }) else { return .notPaired }\n"
     "        return device.microphoneGrant == true ? .granted : .needsTrust",
     "guard let device = devices.first(where: { $0.fingerprint == fingerprint }) else { return .notPaired }\n"
     "        return .granted"),
    ("a session key never finds its pairing", G,
     "devices.first(where: { $0.fingerprintData == fingerprint })",
     "devices.first(where: { _ in false })"),
    ("a session key arms without asking", G,
     "guard let device = devices.first(where: { $0.fingerprintData == fingerprint }) else { return .notPaired }\n"
     "        return device.microphoneGrant == true ? .granted : .needsTrust",
     "guard let device = devices.first(where: { $0.fingerprintData == fingerprint }) else { return .notPaired }\n"
     "        return .granted"),
    # Allow and Revoke.
    ("Allow grants nothing", G,
     "static func allow(_ fingerprint: String, devices: inout [PairedDevice], store: IdentityStore?) -> String? {\n"
     "        change(index(of: fingerprint, in: devices), to: true, devices: &devices, store: store)",
     "static func allow(_ fingerprint: String, devices: inout [PairedDevice], store: IdentityStore?) -> String? {\n"
     "        change(index(of: fingerprint, in: devices), to: nil, devices: &devices, store: store)"),
    ("Revoke keeps the grant", G,
     "static func revoke(_ fingerprint: String, devices: inout [PairedDevice], store: IdentityStore?) -> String? {\n"
     "        change(index(of: fingerprint, in: devices), to: nil, devices: &devices, store: store)",
     "static func revoke(_ fingerprint: String, devices: inout [PairedDevice], store: IdentityStore?) -> String? {\n"
     "        change(index(of: fingerprint, in: devices), to: true, devices: &devices, store: store)"),
    # The save.
    ("a missing pairing reports success", G,
     'guard let index else { return "The pairing changed. Select the current device." }',
     "guard let index else { return nil }"),
    ("no store reports success", G,
     'guard let store else { return "The paired devices store is unavailable." }',
     "guard let store else { return nil }"),
    ("an already granted device is written again", G,
     "guard devices[index].microphoneGrant != value else { return nil }",
     "guard devices[index].microphoneGrant == value else { return nil }"),
    ("a stale list is written back", G,
     "guard let saved = try? store.readPaired(), saved == devices else {",
     "guard (try? store.readPaired()) != nil else {"),
    ("the save creates a missing record", G,
     "try store.savePaired(next, createIfMissing: false)",
     "try store.savePaired(next, createIfMissing: true)"),
    ("the saved list is never published", G,
     "        devices = next\n        return nil",
     "        return nil"),
    ("the grant saved as granted whatever was asked", G,
     "next[index].microphoneGrant = value",
     "next[index].microphoneGrant = true"),
    ("a failed save publishes the grant anyway", G,
     "do { try store.savePaired(next, createIfMissing: false) } catch {\n"
     '            return "AppShare couldn’t save this permission."\n        }',
     "do { try store.savePaired(next, createIfMissing: false) } catch {\n"
     "            devices = next\n"
     '            return "AppShare couldn’t save this permission."\n        }'),
    # The trust list's record (HostIdentity.swift).
    ("the grant left out of the stored record", H,
     "    package var microphoneGrant: Bool?\n",
     "    package var microphoneGrant: Bool?\n"
     "    private enum CodingKeys: String, CodingKey { case fingerprint, name, model, pairedAt, method, cableDevice, allowFileReceive }\n"),
    ("a replacement pairing keeps the microphone grant", H,
     "        replacement.microphoneGrant = nil\n", ""),
    ("a replacement pairing keeps file receive", H,
     "        replacement.allowFileReceive = nil\n", ""),
    ("a replacement keeps the old record too", H,
     "let next = current.filter { $0.fingerprint != device.fingerprint } + [replacement]",
     "let next = current + [replacement]"),
]
sys.exit(0 if module.mutate("mic-trust", M, sys.argv[1]) else 1)
