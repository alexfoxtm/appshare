"""Approval mutants (Sources/ApprovalCore/Approval.swift and ApprovalAttestation.swift, Sources/pam_appshare/*.c): each
changes the codec, the gate, the broker or the verifier in one place, must compile and make the approval check fail.
usage: mutants.py ROOT"""
import os
import subprocess
import sys
import tempfile

SWIFT = ["Sources/ApprovalCore/Approval.swift", "Sources/ApprovalCore/ApprovalAttestation.swift"]
SWIFT_MAIN = "Tests/checks/approval/main.swift"
C = ["Sources/pam_appshare/approval_codec.c", "Sources/pam_appshare/approval_verify.c", "Sources/pam_appshare/pam_appshare.c"]
C_MAIN = "Tests/checks/approval/test_approval.c"

A = "Sources/ApprovalCore/Approval.swift"
C_CODEC = "Sources/pam_appshare/approval_codec.c"
C_PAM = "Sources/pam_appshare/pam_appshare.c"

M = [
    # The gate: every fact that is not an allow.
    ("a locked Mac is allowed", A, "if !facts.postureOK { return .ignore(.locked) }",
     "if false { return .ignore(.locked) }"),
    ("a Mac with no approver is allowed", A, "if !facts.enrolled { return .ignore(.noApprover) }",
     "if false { return .ignore(.noApprover) }"),
    ("a bad signature is allowed", A, "if !facts.nonceMatch || !facts.signatureOK { return .ignore(.error) }",
     "if !facts.nonceMatch { return .ignore(.error) }"),
    ("an ssh session is allowed", A, "reading == .unlocked && !ssh && consoleUID == requestUID",
     "reading == .unlocked && consoleUID == requestUID"),
    # The broker: one outstanding request, the rate, and the phone's answer.
    ("a second request while one is outstanding", A, "        if id != nil { return 0 }\n", ""),
    ("a quiet phone is not a timeout", A, "        let status = ready ?? 4\n", "        let status = ready ?? 0\n"),
    ("the per-minute cap is off", A, "        if stamps.count >= ApprovalPolicy.ratePerMinute { return false }\n",
     "        if false { return false }\n"),
    ("a nonce may be signed twice", A, "        return memory.accept(nonce)\n", "        return true\n"),
    ("an approve is read as a decline", A, "            ready = 5\n", "            ready = 3\n"),
    # Enabling: the live module path must pass the walk before anything is written.
    ("enable writes with a user-writable module tree", A, "        if !ApprovalPath.allows(facts) { return false }\n", ""),
    # The comparison code and the sudo_local block.
    ("the comparison drops a digit", A, "value = (value * 256 + Int(byte)) % 1_000_000",
     "value = (value * 256 + Int(byte)) % 999_999"),
    ("a system path is writable", A, "return prefixes.contains { full == $0 || full.hasPrefix($0 + \"/\") }",
     "return prefixes.contains { full == $0 }"),
    ("the block eats the line after it", A,
     "        if after < text.endIndex && text[after] == \"\\n\" { after = text.index(after: after) }\n", ""),
    # The codec.
    ("the challenge's pid is its uid", A, "        out.append(ApprovalBytes.u32(challenge.pid))\n",
     "        out.append(ApprovalBytes.u32(challenge.uid))\n"),
    ("a challenge with the wrong domain parses", A,
     "        guard data.prefix(ApprovalPolicy.approveDomain.count) == ApprovalPolicy.approveDomain else { return nil }\n", ""),
    ("a challenge with the wrong domain parses (C)", C_CODEC,
     "    if (memcmp(bytes, kApproveDomain, 20) != 0) return 0;\n", ""),
    ("the C encode writes the expiry as the issue time", C_CODEC, "    write_u64(out + 149, in->issued_at);\n",
     "    write_u64(out + 149, in->expires_at);\n"),
    ("the C block eats the line after it", C_CODEC, "    if (text[*end] == '\\n') (*end)++;\n", ""),
    ("the C comparison drops a digit", C_CODEC,
     "    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) n = (n * 256u + digest[i]) % 1000000u;\n",
     "    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) n = (n * 256u + digest[i]) % 999999u;\n"),
    ("the C path guard allows a system path", C_CODEC,
     "        if (strncmp(path, prefixes[i], n) == 0 && (path[n] == '\\0' || path[n] == '/')) return 1;\n",
     "        if (strncmp(path, prefixes[i], n) == 0 && (path[n] == '\\0' || path[n] == '/')) return 0;\n"),
    ("the C gate calls a timeout an error", C_CODEC,
     "    if (facts->now > facts->expires_at) { *outcome = APPROVAL_OUT_TIMEOUT; return; }\n",
     "    if (facts->now > facts->expires_at) { *outcome = APPROVAL_OUT_ERROR; return; }\n"),
    ("the C base64 writes padding as data", C_CODEC,
     "        out[w++] = (i + 1 < n) ? table[(v >> 6) & 63] : '=';\n",
     "        out[w++] = table[(v >> 6) & 63];\n"),
    # The PAM entry points.
    ("setcred succeeds", C_PAM,
     "    (void)pamh; (void)flags; (void)argc; (void)argv;\n    return PAM_IGNORE;\n",
     "    (void)pamh; (void)flags; (void)argc; (void)argv;\n    return PAM_SUCCESS;\n"),
]


def sdk() -> str:
    return subprocess.run(["xcrun", "--sdk", "macosx", "--show-sdk-path"],
                          capture_output=True, text=True, check=True).stdout.strip()


def stage(root: str, rel: str, old: str, new: str, work: str) -> dict:
    """Copies the check's sources into work with rel changed, and returns path -> copy."""
    swift = rel.endswith(".swift")
    copied = {}
    for path in (SWIFT + [SWIFT_MAIN] if swift else C + [C_MAIN]):
        text = open(os.path.join(root, path)).read()
        if path == rel:
            text = text.replace(old, new)
        dest = os.path.join(work, os.path.basename(path))
        with open(dest, "w") as out:
            out.write(text)
        copied[path] = dest
    return copied


def build(root: str, rel: str, copied: dict, work: str):
    """Compiles one side of the check; returns (executable or None, compiler output)."""
    if rel.endswith(".swift"):
        exe = os.path.join(work, "approval-swift")
        cmd = ["xcrun", "swiftc", "-O", "-o", exe] + [copied[p] for p in SWIFT + [SWIFT_MAIN]]
    else:
        exe = os.path.join(work, "approval-c")
        cmd = ["clang", "-fblocks", "-O2", "-Wall", "-Werror", "-isysroot", sdk(), "-mmacosx-version-min=14.0",
               "-I", os.path.join(root, "Sources/pam_appshare"),
               copied[C_MAIN], copied[C[0]], copied[C[1]], copied[C[2]],
               "-framework", "Security", "-framework", "SystemConfiguration", "-framework", "CoreFoundation",
               "-lpam", "-o", exe]
    r = subprocess.run(cmd, capture_output=True, text=True)
    return (exe if r.returncode == 0 else None), r.stdout + r.stderr


def mutate(root: str) -> bool:
    """Each mutant must be found once, compile and make the check fail."""
    caught = 0
    vectors = os.path.join(root, "Tests/checks/approval/vectors.txt")
    for name, rel, old, new in M:
        src = open(os.path.join(root, rel)).read()
        if src.count(old) != 1:
            print(f"NOT APPLIED {name}: pattern found {src.count(old)} times", flush=True)
            continue
        with tempfile.TemporaryDirectory() as work:
            copied = stage(root, rel, old, new, work)
            exe, log = build(root, rel, copied, work)
            if exe is None:
                print(f"DOES NOT COMPILE {name}: {log[:400]}", flush=True)
                continue
            r = subprocess.run([exe, vectors], capture_output=True, text=True, timeout=300)
            hit = r.returncode != 0
            caught += hit
            last = (r.stderr or r.stdout).strip().splitlines()
            detail = last[-1][:110] if last else ""
            print(f"{'caught' if hit else 'MISSED'} {name}: exit {r.returncode}"
                  f"{', e.g. ' + detail if detail else ''}", flush=True)
    print(f"{caught} of {len(M)} mutants caught")
    return caught == len(M)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("usage: mutants.py ROOT")
    sys.exit(0 if mutate(sys.argv[1]) else 1)
