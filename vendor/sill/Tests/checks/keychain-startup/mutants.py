"""Mutants of the keychain startup's rules (KeychainIdentityStore.swift, HostIdentityStartup.swift and
HostIdentity.swift): each copies the check's module.txt sources, applies one mutation, compiles the
check with it and expects the check to fail. Every mutant runs the check's own keychain fixture, in
its own disposable file, and the user keychain search list is put back afterwards.
usage: mutants.py ROOT"""
import os, shlex, shutil, subprocess, sys, tempfile

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module

CHECK = "keychain-startup"
ROOT = sys.argv[1]
STORE = "Sources/SillHost/KeychainIdentityStore.swift"
STARTUP = "Sources/SillHost/HostIdentityStartup.swift"
IDENTITY = "Sources/SillHost/HostIdentity.swift"

MUTANTS = [
    # Only an absent item takes the create path.
    ("an absent item no longer permits creation", STORE,
     "        case errSecItemNotFound: return true", "        case errSecItemNotFound: return false"),
    ("an existing item permits creation", STORE,
     "        case errSecSuccess: return false", "        case errSecSuccess: return true"),
    ("every other status read as absent", STORE,
     "        default: throw KeychainAccessError(item, status)", "        default: return true"),
    ("a failed lookup loses its OSStatus", STORE,
     "        default: throw KeychainAccessError(item, status)",
     "        default: throw KeychainAccessError(item, errSecInternalError)"),
    ("a signing error loses its OSStatus", STORE,
     "        let status = error.flatMap { OSStatus(exactly: CFErrorGetCode($0)) } ?? errSecInternalError",
     "        let status = errSecInternalError"),
    # Blocked and failed lookups keep their meaning.
    ("a blocked lookup needs no approval", STORE,
     "    var needsApproval: Bool { status == errSecInteractionNotAllowed || status == errSecAuthFailed }",
     "    var needsApproval: Bool { status == errSecInteractionNotAllowed }"),
    ("a failed authentication needs no approval", STORE,
     "    var needsApproval: Bool { status == errSecInteractionNotAllowed || status == errSecAuthFailed }",
     "    var needsApproval: Bool { status == errSecAuthFailed }"),
    ("a damaged read needs approval", STORE,
     "    var needsApproval: Bool { status == errSecInteractionNotAllowed || status == errSecAuthFailed }",
     "    var needsApproval: Bool { status == errSecInteractionNotAllowed || status == errSecAuthFailed || status == errSecDecode }"),
    ("the interaction setting never restored", STORE,
     """        defer {
            let restored = SecKeychainSetUserInteractionAllowed(allowed.boolValue)
            if restored != errSecSuccess { print(KeychainAccessError("keychain interaction setting", restored)) }
        }
""", ""),
    # The recognition key startup loads must be a real one.
    ("a 32-byte recognition key read as damaged", STARTUP,
     '            guard recognition.count == 32 else { throw IdentityStoreError("the recognition key is damaged") }',
     '            guard recognition.count != 32 else { throw IdentityStoreError("the recognition key is damaged") }'),
    # A stalled read releases the main actor; the retry loads off it.
    ("a blocked read reported as needing no approval", STARTUP,
     "        return (error as? KeychainAccessError)?.needsApproval == true",
     "        return (error as? KeychainAccessError)?.needsApproval == false"),
    ("the retry runs on the main actor", STARTUP,
     "        await Task.detached(priority: .userInitiated, operation: load).value",
     "        await MainActor.run { load() }"),
    # The retry restores the same key, trust list and pairing setting.
    ("the trust list dropped", STARTUP,
     "            let paired = try store.loadPaired()", "            let paired: [PairedDevice] = []"),
    ("require-pairing never read", STARTUP,
     "            return snapshot(identity, paired: paired, record: readRequirePairing ? try store.loadRequirePairing() : nil)",
     "            return snapshot(identity, paired: paired, record: nil)"),
    ("a stored pairing record ignored", STARTUP,
     """        let requirePairing = record.map { data in
            RequirePairingValue.decode(data, macID: identity.macID,
                                       verify: { identity.verifyRecord($0, signature: $1) })
        } ?? true
""", "        let requirePairing = true\n"),
    # Require pairing: off only with this Mac's own signature.
    ("a signed off read as on", IDENTITY,
     "        return !verify(offMessage(macID: macID), signature)",
     "        return verify(offMessage(macID: macID), signature)"),
    ("the signature checked against no Mac", IDENTITY,
     "        return !verify(offMessage(macID: macID), signature)",
     '        return !verify(offMessage(macID: ""), signature)'),
    ("the off record's signature read one character early", IDENTITY,
     "              let signature = Base64URL.decode(String(text.dropFirst(2))), !signature.isEmpty else { return true }",
     "              let signature = Base64URL.decode(String(text.dropFirst(1))), !signature.isEmpty else { return true }"),
    ("the off record signs something else", IDENTITY,
     "        guard let signature = sign(offMessage(macID: macID)), !signature.isEmpty else { return nil }",
     "        guard let signature = sign(Data()), !signature.isEmpty else { return nil }"),
    ("the off record written as on", IDENTITY,
     '        return Data(("0." + Base64URL.encode(signature)).utf8)',
     '        return Data(("1." + Base64URL.encode(signature)).utf8)'),
    ("the off record checked against something else", IDENTITY,
     "        return !verify(offMessage(macID: macID), signature)",
     "        return !verify(Data(), signature)"),
    ("an off record not recognized", IDENTITY,
     '        guard let text = String(data: data, encoding: .utf8), text.hasPrefix("0."),',
     '        guard let text = String(data: data, encoding: .utf8), text.hasPrefix("1."),'),
    ("no record signed, so off never saved", IDENTITY,
     "        SecKeyCreateSignature(remote.privateKey, .ecdsaSignatureMessageX962SHA256, data as CFData, nil) as Data?",
     "        return nil"),
    ("a valid signature rejected", IDENTITY,
     "        return SecKeyVerifySignature(publicKey, .ecdsaSignatureMessageX962SHA256, data as CFData, signature as CFData, nil)",
     "        return false"),
]

SECURITY = "/usr/bin/security"
LIST = [SECURITY, "list-keychains", "-d", "user"]


def keychains():
    return subprocess.check_output(LIST, text=True)


def restore(fixture, before):
    for path in (fixture, fixture + "-db"):
        if os.path.isfile(path):
            subprocess.run([SECURITY, "delete-keychain", path], check=False)
    if keychains() != before:
        subprocess.run(LIST + ["-s"] + shlex.split(before), check=False)
    return keychains() == before


def run(exe, fixture):
    os.environ["APPSHARE_KEYCHAIN_FIXTURE"] = fixture
    try:
        r = subprocess.run([exe], capture_output=True, text=True, timeout=120)
        return r.returncode, r.stdout + r.stderr
    except subprocess.TimeoutExpired:
        return -1, "timed out"


def main():
    home = os.path.expanduser("~/orca/tmp")
    os.makedirs(home, exist_ok=True)
    stage = tempfile.mkdtemp(dir=home, prefix="appshare-keychain-mutants.")
    os.environ["TMPDIR"] = stage
    before = keychains()
    exe = os.path.join(stage, "check")
    caught = 0
    try:
        for index, (name, rel, old, new) in enumerate(MUTANTS):
            text = open(os.path.join(ROOT, rel)).read()
            pairs = list(zip(old, new)) if isinstance(old, list) else [(old, new)]
            counts = [text.count(o) for o, _ in pairs]
            if any(count != 1 for count in counts):
                print(f"NOT APPLIED {name}: pattern found {counts} times", flush=True)
                continue
            for o, n in pairs:
                text = text.replace(o, n)
            ok, log = module.build(CHECK, ROOT, exe, {rel: text})
            if not ok:
                print(f"DOES NOT COMPILE {name}: {log[:400]}", flush=True)
                continue
            # Its own folder: the check copies its ACL probe beside the fixture, and a shared
            # folder would make a later mutant fail on that leftover copy, not on its mutation.
            fixture = os.path.join(stage, f"fixture-{index}", "fixture.keychain")
            os.makedirs(os.path.dirname(fixture), exist_ok=True)
            code, out = run(exe, fixture)
            hit = code != 0
            caught += hit
            failed = [l[5:] for l in out.splitlines() if l.startswith("FAIL")]
            print(f"{'caught' if hit else 'MISSED'} {name}: {len(failed)} failing"
                  f"{', e.g. ' + failed[0][:110] if failed else ''}", flush=True)
            if not restore(fixture, before):
                print(f"{CHECK}: user keychain search list was not restored", flush=True)
                return 1
    finally:
        shutil.rmtree(stage, ignore_errors=True)
    print(f"{caught} of {len(MUTANTS)} mutants caught")
    return 0 if caught == len(MUTANTS) else 1


sys.exit(main())
