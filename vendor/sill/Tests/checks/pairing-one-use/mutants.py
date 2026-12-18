"""Each mutant changes one behavior in its own copy of the check's sources (one folder per mutant
under .build/checks/pairing-one-use/mutants/, never the file itself); the pairing-one-use check
must fail on every one.
usage: mutants.py ROOT"""
import os
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module

CHECK = "pairing-one-use"
ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", ".."))
OUT = os.path.join(ROOT, ".build", "checks", CHECK, "mutants")

USE = "Sources/StreamProtocol/OneUsePairCode.swift"
WINDOW = "Sources/SillHost/PairingWindow.swift"
PAIRING = "Sources/StreamProtocol/Pairing.swift"

MUTANTS = [
    # A secret or code pairs once.
    ("a spent secret is redeemed again", USE,
     "        if spent.contains(digest) { return false }\n",
     "        if false { return false }\n"),
    ("the first redemption is refused", USE,
     "        if spent.contains(digest) { return false }\n",
     "        if true { return false }\n"),
    ("a spent code is never seen as spent", USE,
     "        spent.contains(Data(SHA256.hash(data: secret)))\n",
     "        false\n"),
    ("a QR secret is never spent", WINDOW,
     "            if !usedQR.redeem(w.secret) {\n"
     "                state = .closed(.used)\n"
     "                return .closed(.used)\n"
     "            }\n",
     "            if false {\n"
     "                state = .closed(.used)\n"
     "                return .closed(.used)\n"
     "            }\n"),
    ("a typed code is never spent", WINDOW,
     "            if !usedCodes.redeem(Data(w.code.utf8)) {\n"
     "                state = .closed(.used)\n"
     "                return .closed(.used)\n"
     "            }\n",
     "            if false {\n"
     "                state = .closed(.used)\n"
     "                return .closed(.used)\n"
     "            }\n"),

    # What the QR window does with a proof.
    ("a wrong QR proof costs no try", WINDOW,
     "        w.failures += 1\n"
     "        w.lastWrongFrom = source\n",
     "        w.lastWrongFrom = source\n"),
    ("a QR window lasts ten minutes", WINDOW,
     "    static let lifetime: Double = 300\n",
     "    static let lifetime: Double = 600\n"),
    ("an accepted QR proof leaves the window open", WINDOW,
     "            state = .closed(.used)\n"
     "            return .accept(proofM: PairingProof.macProof(key: key, macFingerprint: fpMac, deviceFingerprint: fpDevice))\n",
     "            return .accept(proofM: PairingProof.macProof(key: key, macFingerprint: fpMac, deviceFingerprint: fpDevice))\n"),

    # What the typed-code window starts, ends and abandons.
    ("a challenge at the deadline is not expired", WINDOW,
     "        if now >= w.expiresAt {\n"
     "            state = .closed(.expired)\n"
     "            return .closed(.expired)\n"
     "        }\n"
     "        // The last try was handed out and never completed: nothing more starts.\n",
     "        if now > w.expiresAt {\n"
     "            state = .closed(.expired)\n"
     "            return .closed(.expired)\n"
     "        }\n"
     "        // The last try was handed out and never completed: nothing more starts.\n"),
    ("a challenge spends no try", WINDOW,
     "        w.failures += 1\n"
     "        w.nextAllowedAt = now + Self.spacing[min(w.failures - 1, Self.spacing.count - 1)]\n"
     "        w.pending = PendingCode(challenge: challenge, deviceFingerprint: fpDevice, macFingerprint: fpMac, source: source)\n",
     "        w.nextAllowedAt = now + Self.spacing[min(w.failures - 1, Self.spacing.count - 1)]\n"
     "        w.pending = PendingCode(challenge: challenge, deviceFingerprint: fpDevice, macFingerprint: fpMac, source: source)\n"),
    ("another device's first message replaces a live exchange", WINDOW,
     "        if let pending = w.pending, pending.deviceFingerprint != fpDevice {\n"
     "            return .busy(retryAfter: Self.sourceSpacing)\n"
     "        }\n",
     ""),
    ("a sixth start after five tries is answered", WINDOW,
     "        // The last try was handed out and never completed: nothing more starts.\n"
     "        if w.failures >= Self.maxFailures {\n"
     "            state = .closed(.stopped)\n"
     "            return .closed(.stopped)\n"
     "        }\n",
     "        // The last try was handed out and never completed: nothing more starts.\n"
     "        if w.failures > Self.maxFailures {\n"
     "            state = .closed(.stopped)\n"
     "            return .closed(.stopped)\n"
     "        }\n"),
    ("a wrong second proof spends a second try", WINDOW,
     "        w.lastWrongFrom = source\n"
     "        if w.failures >= Self.maxFailures {\n"
     "            state = .closed(.stopped)\n"
     "            return .closed(.stopped)\n"
     "        }\n"
     "        w.nextAllowedAt = now + Self.spacing[min(max(w.failures, 1) - 1, Self.spacing.count - 1)]\n",
     "        w.failures += 1\n"
     "        w.lastWrongFrom = source\n"
     "        if w.failures >= Self.maxFailures {\n"
     "            state = .closed(.stopped)\n"
     "            return .closed(.stopped)\n"
     "        }\n"
     "        w.nextAllowedAt = now + Self.spacing[min(max(w.failures, 1) - 1, Self.spacing.count - 1)]\n"),
    ("the fifth wrong second proof does not stop the window", WINDOW,
     "            return .accept(proofM: pending.challenge.macProof)\n"
     "        }\n"
     "        w.lastWrongFrom = source\n"
     "        if w.failures >= Self.maxFailures {\n"
     "            state = .closed(.stopped)\n"
     "            return .closed(.stopped)\n"
     "        }\n",
     "            return .accept(proofM: pending.challenge.macProof)\n"
     "        }\n"
     "        w.lastWrongFrom = source\n"
     "        if w.failures > Self.maxFailures {\n"
     "            state = .closed(.stopped)\n"
     "            return .closed(.stopped)\n"
     "        }\n"),
    ("five unanswered starts do not stop the window", WINDOW,
     "        w.pending = nil\n"
     "        if w.failures >= Self.maxFailures {\n"
     "            state = .closed(.stopped)\n"
     "            return\n"
     "        }\n"
     "        state = .open(w)\n"
     "    }\n"
     "}\n",
     "        w.pending = nil\n"
     "        state = .open(w)\n"
     "    }\n"
     "}\n"),

    # Codes Match and which request a comparison's answer belongs to.
    ("one side's yes trusts the device", PAIRING,
     "        return mac == true && device == true ? .trust : .waiting\n",
     "        return mac == true || device == true ? .trust : .waiting\n"),
    ("only both noes decline", PAIRING,
     "        if mac == false || device == false { return .decline }\n",
     "        if mac == false && device == false { return .decline }\n"),
    ("a replaced request's answer still votes", WINDOW,
     "        guard requestID == currentRequestID else { return nil }\n",
     ""),
    ("a yes after the deadline still votes", WINDOW,
     "        if accept, now >= expiresAt { return nil }\n",
     ""),
    ("a no after the deadline is ignored too", WINDOW,
     "        if accept, now >= expiresAt { return nil }\n",
     "        if now >= expiresAt { return nil }\n"),
]


def run_in(exe, cwd):
    """Runs `exe` with `cwd`; returns (status, output)."""
    import subprocess
    ran = subprocess.run([exe], cwd=cwd, capture_output=True, text=True, timeout=300)
    return ran.returncode, ran.stdout + ran.stderr


caught = 0
for index, (name, rel, old, new) in enumerate(MUTANTS, 1):
    label = f"m{index:02d} {name}"
    source = open(os.path.join(ROOT, rel)).read()
    if source.count(old) != 1:
        print(f"NOT APPLIED {label}: the text to change occurs {source.count(old)} times", flush=True)
        continue
    folder = os.path.join(OUT, f"m{index:02d}")
    shutil.rmtree(folder, ignore_errors=True)
    os.makedirs(folder, exist_ok=True)
    exe = os.path.join(folder, "check")
    mutated = source.replace(old, new)
    ok, log = module.build(CHECK, ROOT, exe, {rel: mutated})
    if not ok:
        print(f"DOES NOT COMPILE {label}: {log[:400]}", flush=True)
        continue
    status, output = run_in(exe, folder)
    failed = [line[5:] for line in output.splitlines() if line.startswith("FAIL")]
    hit = status != 0
    caught += hit
    crash = f" (crashed: exit {status})" if status < 0 else ""
    print(f"{'caught' if hit else 'MISSED'} {label}: {len(failed)} failing{crash}"
          f"{', e.g. ' + failed[0][:110] if failed else ''}", flush=True)
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
