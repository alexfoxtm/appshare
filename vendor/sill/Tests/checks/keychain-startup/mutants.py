"""Keychain mutants (Sources/SillHost/KeychainIdentityStore.swift, HostIdentityStartup.swift and HostIdentity.swift's
RequirePairingValue): each changes the rule in one place, must compile and make keychain-startup/main.swift fail.
The check's temporary keychain needs the same setup run.sh gives it (TMPDIR and APPSHARE_KEYCHAIN_FIXTURE), and the
user keychain search list is put back as run.sh puts it. usage: mutants.py ROOT"""
import os, shlex, shutil, subprocess, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module
F = "Sources/SillHost/KeychainIdentityStore.swift"
H = "Sources/SillHost/HostIdentityStartup.swift"
I = "Sources/SillHost/HostIdentity.swift"
M = [
    # Only an absent item takes the create path.
    ("an absent item does not take the create path", F, "case errSecItemNotFound: return true", "case errSecItemNotFound: return false"),
    ("an existing item takes the create path", F, "case errSecSuccess: return false", "case errSecSuccess: return true"),
    ("any other status reads as missing", F, "default: throw KeychainAccessError(item, status)", "default: return true"),
    ("any other status reported as blocked", F, "default: throw KeychainAccessError(item, status)",
     "default: throw KeychainAccessError(item, errSecInteractionNotAllowed)"),
    # Which failures need the person.
    ("a blocked lookup needs no approval", F, "var needsApproval: Bool { status == errSecInteractionNotAllowed || status == errSecAuthFailed }",
     "var needsApproval: Bool { status == errSecAuthFailed }"),
    ("a failed authentication needs no approval", F, "var needsApproval: Bool { status == errSecInteractionNotAllowed || status == errSecAuthFailed }",
     "var needsApproval: Bool { status == errSecInteractionNotAllowed }"),
    ("a damaged value needs approval", F, "var needsApproval: Bool { status == errSecInteractionNotAllowed || status == errSecAuthFailed }",
     "var needsApproval: Bool { true }"),
    # The legacy keychain's interaction setting, around the whole load.
    ("the interaction setting not restored", F, "            let restored = SecKeychainSetUserInteractionAllowed(allowed.boolValue)\n",
     "            let restored: OSStatus = errSecSuccess\n"),
    ("the interaction setting inverted when restored", F, "SecKeychainSetUserInteractionAllowed(allowed.boolValue)",
     "SecKeychainSetUserInteractionAllowed(!allowed.boolValue)"),
    # Startup's report and retry.
    ("a blocked load needs no approval", H, "return (error as? KeychainAccessError)?.needsApproval == true", "return false"),
    ("the retry runs on the main actor", H, "await Task.detached(priority: .userInitiated, operation: load).value",
     "await MainActor.run { load() }"),
    ("the signed pairing setting not read", H, "record: readRequirePairing ? try store.loadRequirePairing() : nil", "record: nil"),
    ("the trust list left empty", H, "let paired = try store.loadPaired()", "let paired: [PairedDevice] = []"),
    # Require pairing's record: off only as "0." and a signature by this Mac.
    ("an off record reads as on", I, "return !verify(offMessage(macID: macID), signature)", "return true"),
    ("the off record saved as on", I, "if on { return Self.on }", "if !on { return Self.on }"),
    ("the off message does not name the Mac", I,
     "guard let signature = sign(offMessage(macID: macID)), !signature.isEmpty else { return nil }",
     "guard let signature = sign(offMessage(macID: \"\")), !signature.isEmpty else { return nil }"),
    ("a record for another Mac trusted", I, "return !verify(offMessage(macID: macID), signature)",
     "return !verify(offMessage(macID: \"\"), signature)"),
]
stage = tempfile.mkdtemp(prefix="appshare-keychain-mutants.")
os.environ["TMPDIR"] = stage
os.environ["APPSHARE_KEYCHAIN_FIXTURE"] = os.path.join(stage, "fixture.keychain")
security = "/usr/bin/security"
list_args = [security, "list-keychains", "-d", "user"]
before = subprocess.check_output(list_args, text=True)
try:
    ok = module.mutate("keychain-startup", M, sys.argv[1])
finally:
    try:
        keychain = os.environ["APPSHARE_KEYCHAIN_FIXTURE"]
        for path in (keychain, keychain + "-db"):
            if os.path.isfile(path):
                subprocess.run([security, "delete-keychain", path], check=True)
    finally:
        if subprocess.check_output(list_args, text=True) != before:
            subprocess.run(list_args + ["-s"] + shlex.split(before), check=True)
        shutil.rmtree(stage, ignore_errors=True)
sys.exit(0 if ok else 1)
