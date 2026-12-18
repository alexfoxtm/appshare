"""Mutants of the sudo approval policy, gate and codec (Approval.swift, ApprovalAttestation.swift, and the
PAM module's approval_codec.c, approval_verify.c and pam_appshare.c): each copies the checked sources,
applies one mutation, compiles it with the check and expects it to fail.
usage: mutants.py WORKTREE"""
import os, shutil, subprocess, sys, tempfile

WT = sys.argv[1]
HERE = os.path.dirname(os.path.abspath(__file__))
SWIFT, C = "swift", "c"

MUTANTS = [
    # Swift: the policy, the gate and the codec.
    (SWIFT, "the module under /usr/local/lib", "Approval.swift",
     'public static let modulePath = "/usr/local/libexec/appshare/pam_appshare.so"',
     'public static let modulePath = "/usr/local/lib/pam/pam_appshare.so"'),
    (SWIFT, "a locked Mac allowed", "Approval.swift",
     "if !facts.postureOK { return .ignore(.locked) }\n", ""),
    (SWIFT, "an unenrolled Mac allowed", "Approval.swift",
     "if !facts.enrolled { return .ignore(.noApprover) }\n", ""),
    (SWIFT, "an expired request allowed", "Approval.swift",
     "if facts.now > facts.expiresAt { return .ignore(.timeout) }",
     "if facts.now > facts.expiresAt &+ ApprovalPolicy.skewMs { return .ignore(.timeout) }"),
    (SWIFT, "a bad signature allowed", "Approval.swift",
     "if !facts.nonceMatch || !facts.signatureOK { return .ignore(.error) }",
     "if !facts.nonceMatch && !facts.signatureOK { return .ignore(.error) }"),
    (SWIFT, "a window past the cap allowed", "Approval.swift",
     "public static let maxTimeoutMs: UInt64 = 60_000",
     "public static let maxTimeoutMs: UInt64 = 20_000"),
    (SWIFT, "a user-owned path component taken", "Approval.swift",
     "if fact.uid != 0 || (fact.mode & 0o022) != 0 { return false }",
     "if fact.uid != 501 || (fact.mode & 0o022) != 0 { return false }"),
    (SWIFT, "a forbidden prefix only when exact", "Approval.swift",
     'return prefixes.contains { full == $0 || full.hasPrefix($0 + "/") }',
     "return prefixes.contains { full == $0 }"),
    (SWIFT, "the header one byte short", "Approval.swift",
     "public static let headerLength = 173", "public static let headerLength = 172"),
    (SWIFT, "a u64 written from bit 64", "Approval.swift",
     "for shift in stride(from: 56, through: 0, by: -8)",
     "for shift in stride(from: 64, through: 0, by: -8)"),
    (SWIFT, "a nonce replayed", "Approval.swift",
     "if seen.contains(nonce) { return false }", "if false { return false }"),
    (SWIFT, "seven requests a minute", "Approval.swift",
     "public static let ratePerMinute = 6", "public static let ratePerMinute = 7"),
    (SWIFT, "an ssh session's posture taken", "Approval.swift",
     "reading == .unlocked && !ssh && consoleUID == requestUID",
     "reading == .unlocked && consoleUID == requestUID"),
    (SWIFT, "a protection the record does not pair", "Approval.swift",
     '(platform == "ios" && protection == "secureEnclave")',
     '(platform == "ios" && protection == "secure-enclave")'),
    (SWIFT, "a device name with a slash kept", "Approval.swift",
     '|| byte == UInt8(ascii: "-")',
     '|| byte == UInt8(ascii: "-") || byte == UInt8(ascii: "/")'),
    (SWIFT, "an offer with no host taken", "Approval.swift",
     "if hosts <= 0 { return 1 }", "if hosts <= 0 { return 2 }"),
    (SWIFT, "a quiet phone as missing", "Approval.swift",
     "let status = ready ?? 4", "let status = ready ?? 0"),
    (SWIFT, "a decline as a timeout", "Approval.swift",
     "ready = 3", "ready = 4"),
    (SWIFT, "the broker's rate never spent", "Approval.swift",
     "if !rate.allow(now: now) { return 0 }", "_ = rate.allow(now: now)"),
    (SWIFT, "enable without the live walk", "Approval.swift",
     "if !ApprovalPath.allows(facts) { return false }", "if false { return false }"),
    (SWIFT, "a four-digit comparison", "Approval.swift",
     "% 1_000_000", "% 100_000"),
    (SWIFT, "another user's console taken", "Approval.swift",
     "reading == .unlocked && !ssh && consoleUID == requestUID",
     "reading == .unlocked && !ssh && consoleUID != requestUID"),
    (SWIFT, "a locked reading taken", "Approval.swift",
     "reading == .unlocked && !ssh && consoleUID == requestUID",
     "reading != .unlocked && !ssh && consoleUID == requestUID"),
    (SWIFT, "a file where a directory must be", "Approval.swift",
     "if fact.kind != .directory { return false }",
     "if fact.kind != .file { return false }"),
    (SWIFT, "a directory where a file must be", "Approval.swift",
     "} else if fact.kind != .file {",
     "} else if fact.kind != .directory {"),
    (SWIFT, "a non-sudo service allowed", "Approval.swift",
     "if !facts.parsed || facts.purpose != ApprovalPolicy.purposeSudo || !facts.serviceIsSudo {",
     "if !facts.parsed || facts.purpose != ApprovalPolicy.purposeSudo || facts.serviceIsSudo {"),
    (SWIFT, "the sudo purpose refused", "Approval.swift",
     "facts.purpose != ApprovalPolicy.purposeSudo",
     "facts.purpose == ApprovalPolicy.purposeSudo"),
    (SWIFT, "a good rate refused", "Approval.swift",
     "if facts.outstanding || !facts.rateOK { return .ignore(.error) }",
     "if facts.outstanding || facts.rateOK { return .ignore(.error) }"),
    (SWIFT, "a window under the floor refused", "Approval.swift",
     "public static let minTimeoutMs: UInt64 = 10_000",
     "public static let minTimeoutMs: UInt64 = 40_000"),
    (SWIFT, "a backslash kept", "Approval.swift",
     "if byte == 0x5c {", "if byte == 0x5d {"),
    (SWIFT, "the high nibble read as the low", "Approval.swift",
     "hex[Int(byte >> 4)]", "hex[Int(byte & 0x0f)]"),
    (SWIFT, "an x read as another letter", "Approval.swift",
     'if next != UInt8(ascii: "x") || index + 3 >= bytes.count { return nil }',
     'if next != UInt8(ascii: "y") || index + 3 >= bytes.count { return nil }'),
    (SWIFT, "a requested-by field refused", "Approval.swift",
     "if type < 1 || type > 6 || Int(length) > ApprovalPolicy.maxTLV { return nil }",
     "if type < 1 || type > 5 || Int(length) > ApprovalPolicy.maxTLV { return nil }"),
    (SWIFT, "every field required twice", "Approval.swift",
     "if type < 6 && seen[type] != 1 { return nil }",
     "if type < 6 && seen[type] != 2 { return nil }"),
    (SWIFT, "the requested-by required once", "Approval.swift",
     "for type in 1...5 where seen[type] != 1 { return nil }",
     "for type in 1...6 where seen[type] != 1 { return nil }"),
    (SWIFT, "a seven-byte frame id", "Approval.swift",
     "guard requestID.count == 8, 9 + body.count <= ApprovalPolicy.maxFrame else { return nil }",
     "guard requestID.count == 7, 9 + body.count <= ApprovalPolicy.maxFrame else { return nil }"),
    (SWIFT, "the purpose encoded only when both", "Approval.swift",
     "challenge.purpose == ApprovalPolicy.purposeSudo || challenge.purpose == ApprovalPolicy.purposeRight",
     "challenge.purpose == ApprovalPolicy.purposeSudo && challenge.purpose == ApprovalPolicy.purposeRight"),
    (SWIFT, "a fingerprint read as not one", "ApprovalAttestation.swift",
     "auth.fingerprintOnly = value == 2", "auth.fingerprintOnly = value == 1"),
    (SWIFT, "an empty chain as root absent", "ApprovalAttestation.swift",
     "if certificates.isEmpty || certificates.count > 8 { return .malformed }",
     "if certificates.isEmpty || certificates.count > 0 { return .malformed }"),
    (SWIFT, "an unlocked-device requirement read as not one", "ApprovalAttestation.swift",
     "auth.unlockedDeviceRequired = item.body == Data([0x05, 0x00])",
     "auth.unlockedDeviceRequired = item.body != Data([0x05, 0x00])"),
    (SWIFT, "the debug package refused", "ApprovalAttestation.swift",
     "name == packageName || name == debugPackageName",
     "name == packageName"),
    (SWIFT, "a weak security level taken", "ApprovalAttestation.swift",
     "return auth.securityLevel == 2 && auth.fingerprintOnly && auth.perUse && auth.unlockedDeviceRequired",
     "return auth.securityLevel == 1 && auth.fingerprintOnly && auth.perUse && auth.unlockedDeviceRequired"),
    (SWIFT, "a 31-byte digest taken", "ApprovalAttestation.swift",
     "guard let expectedDigest, expectedDigest.count == 32, auth.digest == expectedDigest else { return false }",
     "guard let expectedDigest, expectedDigest.count == 31, auth.digest == expectedDigest else { return false }"),
    (SWIFT, "a root invented", "ApprovalAttestation.swift",
     "private static func pinnedRoot() -> Data? { googleHardwareRoot }",
     "private static func pinnedRoot() -> Data? { googleHardwareRoot ?? Data([0x30, 0x00]) }"),
    (SWIFT, "a chain read past its end", "ApprovalAttestation.swift",
     "guard cursor.take(tag: 0x30) != nil, cursor.finished else { return .malformed }",
     "guard cursor.take(tag: 0x30) != nil, !cursor.finished else { return .malformed }"),
    # C: the codec, the verifier and the module.
    (C, "the module path changed", "approval_codec.c",
     'const char *approval_module_path(void) { return "/usr/local/libexec/appshare/pam_appshare.so"; }',
     'const char *approval_module_path(void) { return "/usr/local/lib/pam/pam_appshare.so"; }'),
    (C, "the sudo line changed", "approval_codec.c",
     'const char *approval_sudo_line(void) { return "auth sufficient /usr/local/libexec/appshare/pam_appshare.so"; }',
     'const char *approval_sudo_line(void) { return "auth sufficient /usr/local/libexec/appshare/pam_appshare.dylib"; }'),
    (C, "the daemon requirement without its identifier", "approval_codec.c",
     '"anchor apple generic and identifier \\"dev.appshare.mac.approval\\""',
     '"anchor apple generic and identifier \\"dev.appshare.mac\\""'),
    (C, "the host requirement without its identifier", "approval_codec.c",
     '"anchor apple generic and identifier \\"dev.appshare.mac\\""',
     '"anchor apple generic and identifier \\"dev.appshare.host\\""'),
    (C, "the module types a password", "approval_codec.c",
     "int approval_types_password(void) { return 0; }",
     "int approval_types_password(void) { return 1; }"),
    (C, "a u16 read in the wrong order", "approval_codec.c",
     "static uint16_t read_u16(const uint8_t *p) { return (uint16_t)((p[0] << 8) | p[1]); }",
     "static uint16_t read_u16(const uint8_t *p) { return (uint16_t)((p[1] << 8) | p[0]); }"),
    (C, "the uid read from the pid", "approval_codec.c",
     "out->uid = read_u32(bytes + 165);", "out->uid = read_u32(bytes + 169);"),
    (C, "the issue time written as expiry", "approval_codec.c",
     "write_u64(out + 149, in->issued_at);", "write_u64(out + 157, in->issued_at);"),
    (C, "an uppercase hex nibble worth nothing", "approval_codec.c",
     "if (b >= 'a' && b <= 'f') return b - 'a' + 10;",
     "if (b >= 'a' && b <= 'f') return b - 'a';"),
    (C, "a file where a directory must be", "approval_codec.c",
     "} else if (facts[i].kind != 2) {", "} else if (facts[i].kind != 1) {"),
    (C, "a forbidden prefix only when exact", "approval_codec.c",
     "if (strncmp(path, prefixes[i], n) == 0 && (path[n] == '\\0' || path[n] == '/')) return 1;",
     "if (strncmp(path, prefixes[i], n) == 0 && path[n] == '\\0') return 1;"),
    (C, "a locked Mac allowed", "approval_codec.c",
     "if (!facts->posture_ok) { *outcome = APPROVAL_OUT_LOCKED; return; }\n", ""),
    (C, "a window past the cap allowed", "approval_codec.c",
     "&& facts->expires_at - facts->issued_at <= 60000;",
     "&& facts->expires_at - facts->issued_at <= 20000;"),
    (C, "an expired request allowed", "approval_codec.c",
     "if (facts->now > facts->expires_at) { *outcome = APPROVAL_OUT_TIMEOUT; return; }",
     "if (facts->now > facts->expires_at + 120000) { *outcome = APPROVAL_OUT_TIMEOUT; return; }"),
    (C, "a bad signature allowed", "approval_codec.c",
     "if (!facts->nonce_match || !facts->signature_ok)",
     "if (!facts->nonce_match && !facts->signature_ok)"),
    (C, "the frame id one byte off", "approval_codec.c",
     "memcpy(id, bytes + 1, 8);", "memcpy(id, bytes + 2, 8);"),
    (C, "a five-digit comparison", "approval_codec.c",
     "% 1000000u", "% 100000u"),
    (C, "the key left out of the comparison", "approval_codec.c",
     "CC_SHA256_Update(&ctx, spki, (CC_LONG)spki_len);\n", ""),
    (C, "the end marker left in on remove", "approval_codec.c",
     "*end = (size_t)(e - text) + strlen(kEnd);", "*end = (size_t)(e - text);"),
    (C, "a base64 tail padded early", "approval_codec.c",
     "out[w++] = (i + 1 < n) ? table[(v >> 6) & 63] : '=';",
     "out[w++] = table[(v >> 6) & 63];"),
    (C, "an android protection the record does not pair", "approval_codec.c",
     'strcmp(protection, "secureEnclave") == 0',
     'strcmp(protection, "secure-enclave") == 0'),
    (C, "a log id without its width", "approval_codec.c",
     '"approval id=%02x%02x', '"approval id=%x%02x'),
    (C, "a device name with a slash kept", "approval_codec.c",
     "if (!letter && b != ' ' && b != '.' && b != '_' && b != '-') ok = 0;",
     "if (!letter && b != ' ' && b != '.' && b != '_' && b != '-' && b != '/') ok = 0;"),
    (C, "a short path taken", "approval_codec.c",
     "if (facts == NULL || count != 6) return 0;", "if (facts == NULL || count != 5) return 0;"),
    (C, "a window under the floor refused", "approval_codec.c",
     "&& facts->expires_at - facts->issued_at >= 10000",
     "&& facts->expires_at - facts->issued_at >= 40000"),
    (C, "a request from the future allowed", "approval_codec.c",
     "if (!window || facts->now < facts->issued_at) { *outcome = APPROVAL_OUT_ERROR; return; }",
     "if (!window || facts->now > facts->issued_at) { *outcome = APPROVAL_OUT_ERROR; return; }"),
    (C, "the sudo purpose refused", "approval_codec.c",
     "if (!facts->parsed || facts->purpose != 1 || !facts->service_is_sudo) { *outcome = APPROVAL_OUT_ERROR; return; }",
     "if (!facts->parsed || facts->purpose != 2 || !facts->service_is_sudo) { *outcome = APPROVAL_OUT_ERROR; return; }"),
    (C, "a non-sudo service allowed", "approval_codec.c",
     "if (!facts->parsed || facts->purpose != 1 || !facts->service_is_sudo) { *outcome = APPROVAL_OUT_ERROR; return; }",
     "if (!facts->parsed || facts->purpose != 1 || facts->service_is_sudo) { *outcome = APPROVAL_OUT_ERROR; return; }"),
    (C, "an exhausted rate allowed", "approval_codec.c",
     "if (facts->outstanding || !facts->rate_ok) { *outcome = APPROVAL_OUT_ERROR; return; }",
     "if (facts->outstanding || facts->rate_ok) { *outcome = APPROVAL_OUT_ERROR; return; }"),
    (C, "a requested-by field refused", "approval_codec.c",
     "if (kind < 1 || kind > 6 || len > APPROVAL_MAX_TLV) return 0;",
     "if (kind < 1 || kind > 5 || len > APPROVAL_MAX_TLV) return 0;"),
    (C, "the newline left after the block", "approval_codec.c",
     "if (text[*end] == '\\n') (*end)++;",
     "if (text[*end] != '\\n') (*end)++;"),
    (C, "every field required twice", "approval_codec.c",
     "if (type < 6 && seen[type] != 1) return 0;",
     "if (type < 6 && seen[type] != 2) return 0;"),
    (C, "the requested-by required once", "approval_codec.c",
     "for (int type = 1; type <= 5; type++) if (seen[type] != 1) return 0;",
     "for (int type = 1; type <= 6; type++) if (seen[type] != 1) return 0;"),
    # The verifier and the module.
    (C, "a 90-byte key taken", "approval_verify.c",
     "if (spki_len != 91 || memcmp(spki, kP256Prefix, 26) != 0) return 0;",
     "if (spki_len != 90 || memcmp(spki, kP256Prefix, 26) != 0) return 0;"),
    (C, "a point one byte short", "approval_verify.c",
     "CFDataRef point = CFDataCreate(NULL, spki + 26, 65);",
     "CFDataRef point = CFDataCreate(NULL, spki + 26, 64);"),
    (C, "the wrong digest algorithm", "approval_verify.c",
     "kSecKeyAlgorithmECDSASignatureMessageX962SHA256",
     "kSecKeyAlgorithmECDSASignatureMessageX962SHA384"),
    (C, "a good signature refused", "approval_verify.c",
     "ok = SecKeyVerifySignature(key, kSecKeyAlgorithmECDSASignatureMessageX962SHA256, msg, sig, &error) ? 1 : 0;",
     "ok = SecKeyVerifySignature(key, kSecKeyAlgorithmECDSASignatureMessageX962SHA256, msg, sig, &error) ? 0 : 1;"),
    (C, "setcred succeeds", "pam_appshare.c",
     "PAM_EXTERN int pam_sm_setcred(pam_handle_t *pamh, int flags, int argc, const char **argv) {\n    (void)pamh; (void)flags; (void)argc; (void)argv;\n    return PAM_IGNORE;\n}",
     "PAM_EXTERN int pam_sm_setcred(pam_handle_t *pamh, int flags, int argc, const char **argv) {\n    (void)pamh; (void)flags; (void)argc; (void)argv;\n    return PAM_SUCCESS;\n}"),
]


def sdk_path():
    return subprocess.run(["xcrun", "--sdk", "macosx", "--show-sdk-path"],
                          capture_output=True, text=True, check=True).stdout.strip()


def compile_and_run(kind, source, exe, vectors):
    """None and the compiler's words when it does not compile, else the exit status and one line."""
    if kind == SWIFT:
        cmd = ["xcrun", "swiftc", "-O", "-o", exe,
               os.path.join(source, "Approval.swift"),
               os.path.join(source, "ApprovalAttestation.swift"),
               os.path.join(HERE, "main.swift")]
    else:
        cmd = ["clang", "-fblocks", "-O2", "-Wall", "-Werror", "-isysroot", sdk_path(),
               "-mmacosx-version-min=14.0", "-I", source,
               os.path.join(HERE, "test_approval.c"),
               os.path.join(source, "approval_codec.c"),
               os.path.join(source, "approval_verify.c"),
               os.path.join(source, "pam_appshare.c"),
               "-framework", "Security", "-framework", "SystemConfiguration",
               "-framework", "CoreFoundation", "-lpam", "-o", exe]
    c = subprocess.run(cmd, capture_output=True, text=True)
    if c.returncode != 0:
        return None, c.stderr
    try:
        r = subprocess.run([exe, vectors], capture_output=True, text=True, timeout=300)
    except subprocess.TimeoutExpired:
        return -1, "timed out"
    lines = (r.stderr.strip() or r.stdout.strip() or f"exit status {r.returncode}").splitlines()
    return r.returncode, lines[0]


caught = 0
for kind, name, file, old, new in MUTANTS:
    with tempfile.TemporaryDirectory() as t:
        tree = "ApprovalCore" if kind == SWIFT else "pam_appshare"
        source = os.path.join(t, tree)
        shutil.copytree(os.path.join(WT, "Sources", tree), source)
        path = os.path.join(source, file)
        text = open(path).read()
        if text.count(old) != 1:
            print(f"{name}: NOT APPLIED (pattern found {text.count(old)} times)")
            continue
        open(path, "w").write(text.replace(old, new, 1))
        code, detail = compile_and_run(kind, source, os.path.join(t, "check"),
                                      os.path.join(HERE, "vectors.txt"))
        if code is None:
            print(f"{name}: did not compile\n{detail[:400]}")
        elif code != 0:
            caught += 1
            print(f"{name}: caught ({detail[:100]})")
        else:
            print(f"{name}: NOT CAUGHT")
print(f"mutants caught: {caught} of {len(MUTANTS)}")
sys.exit(0 if caught == len(MUTANTS) else 1)
