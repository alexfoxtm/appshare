"""Mutants of the typed code's PAKE (PairingPAKE.swift): each copies Sources/StreamProtocol, applies one
mutation, compiles it with the check and expects it to fail.
usage: mutants.py WORKTREE"""
import os, shutil, subprocess, sys, tempfile
WT = sys.argv[1]
HERE = os.path.dirname(os.path.abspath(__file__))
PP = "PairingPAKE.swift"
MUTANTS = [
    # The generator.
    ("another label", PP, 'public static let label = "appshare-pair-pake-v1"', 'public static let label = "appshare-pair-pake-v2"'),
    ("a short code taken", PP, "guard code.count == PairingCode.length, code.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }",
     "guard code.count >= 1, code.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }"),
    ("a non-digit taken", PP, "guard code.count == PairingCode.length, code.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }",
     "guard code.count == PairingCode.length, code.allSatisfy({ $0.isASCII }) else { return nil }"),
    ("the code not bound", PP, "material.append(Data(code.utf8))", "material.append(Data())"),
    ("the device key not bound", PP, "material.append(context.deviceFingerprint)", "material.append(Data())"),
    ("the Mac key not bound", PP, "material.append(context.macFingerprint)", "material.append(Data())"),
    ("the keys bound in the other order", PP, "material.append(context.deviceFingerprint)\n            material.append(context.macFingerprint)",
     "material.append(context.macFingerprint)\n            material.append(context.deviceFingerprint)"),
    ("the raw hash as the point", PP, "let x = e.isSquare ? u : -(u + Field25519.a)", "let x = u"),
    ("the counter not in the material", PP, "material.append(counter)", ""),
    ("the Elligator2 Z is one", PP, "let w = Field25519.two * r * r", "let w = r * r"),
    ("the Elligator2 d without its one", PP, "let d = Field25519.one + w", "let d = w"),
    # The exchange.
    ("half a shared secret", PP, "return secret.withUnsafeBytes { Data($0) }", "return secret.withUnsafeBytes { Data($0.prefix(16)) }"),
    ("the shared secret's bytes reversed", PP, "return secret.withUnsafeBytes { Data($0) }", "return secret.withUnsafeBytes { Data($0.reversed()) }"),
    ("the Mac's digits from the device's proof", PP,
     "compareCode: PairingCompareCode.code(macProof: keys.mac),\n                            expectedDeviceProof: keys.device)",
     "compareCode: PairingCompareCode.code(macProof: keys.device),\n                            expectedDeviceProof: keys.device)"),
    ("a proof checked by its length", PP, "proof.count == expected.count && proof.count > 0 && constantTimeEqual(proof, expected)",
     "proof.count == expected.count"),
    ("the device's proof is the Mac's", PP,
     "return DeviceFinish(deviceProof: keys.device, macProof: keys.mac, compareCode: PairingCompareCode.code(macProof: keys.mac))",
     "return DeviceFinish(deviceProof: keys.mac, macProof: keys.mac, compareCode: PairingCompareCode.code(macProof: keys.mac))"),
    ("the digits from the device's proof", PP,
     "return DeviceFinish(deviceProof: keys.device, macProof: keys.mac, compareCode: PairingCompareCode.code(macProof: keys.mac))",
     "return DeviceFinish(deviceProof: keys.device, macProof: keys.mac, compareCode: PairingCompareCode.code(macProof: keys.device))"),
    ("the Mac expects its own proof", PP, "expectedDeviceProof: keys.device)", "expectedDeviceProof: keys.mac)"),
    ("the device's Mac proof is its own", PP, "return DeviceFinish(deviceProof: keys.device, macProof: keys.mac,",
     "return DeviceFinish(deviceProof: keys.device, macProof: keys.device,"),
    # The keys.
    ("the transcript's messages in the other order", PP, "t.append(deviceMessage)\n        t.append(macMessage)",
     "t.append(macMessage)\n        t.append(deviceMessage)"),
    ("the label not in the transcript", PP, "var t = Data(label.utf8)", "var t = Data()"),
    ("the device key not in the transcript", PP, "t.append(context.deviceFingerprint)", "t.append(Data())"),
    ("the Mac key not in the transcript", PP, "t.append(context.macFingerprint)", "t.append(Data())"),
    ("the Mac's proof with the device's label", PP,
     'let mac = Data(HMAC<SHA256>.authenticationCode(for: Data("mac".utf8) + digest, using: prk))',
     'let mac = Data(HMAC<SHA256>.authenticationCode(for: Data("device".utf8) + digest, using: prk))'),
    ("the proof not bound to the transcript", PP,
     'let device = Data(HMAC<SHA256>.authenticationCode(for: Data("device".utf8) + digest, using: prk))',
     'let device = Data(HMAC<SHA256>.authenticationCode(for: Data("device".utf8), using: prk))'),
    ("another info string", PP, 'info: Data("\\(label) keys".utf8)', 'info: Data("\\(label)".utf8)'),
    ("no salt", PP, "salt: digest,", "salt: Data(),"),
    ("the salt and the secret swapped", PP, "inputKeyMaterial: SymmetricKey(data: shared), salt: digest,",
     "inputKeyMaterial: SymmetricKey(data: digest), salt: shared,"),
]
caught = 0
for name, file, old, new in MUTANTS:
    with tempfile.TemporaryDirectory() as t:
        src = os.path.join(t, "StreamProtocol"); shutil.copytree(os.path.join(WT, "Sources/StreamProtocol"), src)
        path = os.path.join(src, file); text = open(path).read()
        if text.count(old) != 1:
            print(f"{name}: NOT APPLIED (pattern found {text.count(old)} times)"); continue
        open(path, "w").write(text.replace(old, new, 1))
        files = [os.path.join(src, f) for f in sorted(os.listdir(src)) if f.endswith(".swift")]
        exe = os.path.join(t, "check")
        c = subprocess.run(["swiftc", "-O", "-package-name", "sill", *files, os.path.join(HERE, "main.swift"), "-o", exe], capture_output=True, text=True)
        if c.returncode != 0:
            print(f"{name}: did not compile\n{c.stderr[:400]}"); continue
        try:
            r = subprocess.run([exe], capture_output=True, text=True, timeout=300)
            code, out = r.returncode, r.stdout
        except subprocess.TimeoutExpired:
            code, out = -1, "FAIL timed out"
        failed = [l for l in out.splitlines() if l.startswith("FAIL")]
        if code != 0:
            caught += 1
            print(f"{name}: caught ({failed[0][:100] if failed else f'exit status {code}'})")
        else:
            print(f"{name}: NOT CAUGHT")
print(f"mutants caught: {caught} of {len(MUTANTS)}")
sys.exit(0 if caught == len(MUTANTS) else 1)
