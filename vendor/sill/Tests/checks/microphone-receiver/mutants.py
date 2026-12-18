"""Each mutant changes one behavior in its own copy of the check's sources (one folder per mutant
under .build/checks/microphone-receiver/mutants/, never the file itself); the microphone-receiver
check must fail on every one.
usage: mutants.py ROOT"""
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module

CHECK = "microphone-receiver"
ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", ".."))
OUT = os.path.join(ROOT, ".build", "checks", CHECK, "mutants")

RECEIVER = "Sources/SillHost/MicrophoneReceiver.swift"
PUBLICATION = "Sources/SillHost/ScopedPublication.swift"
POLICY = "Sources/StreamProtocol/MicrophonePolicy.swift"

MUTANTS = [
    # What the receiver lets through to the scoped publication.
    ("an unadmitted message reaches the receiver", RECEIVER,
     "            guard admitted?() != false else { return }\n",
     "            _ = admitted?()\n"),

    # What a scoped grant keeps and what it permits.
    ("revoking a grant leaves it live", PUBLICATION,
     "            guard value?.generation == generation else { return false }\n"
     "            value = nil\n"
     "            live = false\n"
     "            listening = nil\n"
     "            captureEpoch = nil\n"
     "            captureInterrupted = true\n"
     "            mirrorInput = nil\n"
     "            return true\n",
     "            guard value?.generation == generation else { return false }\n"
     "            live = true\n"
     "            listening = nil\n"
     "            captureEpoch = nil\n"
     "            captureInterrupted = true\n"
     "            mirrorInput = nil\n"
     "            return true\n"),
    ("activation leaves the grant unlive", PUBLICATION,
     "            guard value?.generation == generation, value?.mirrorDisplay == nil, value?.singleWindowID == nil, !captureInterrupted else { return false }\n"
     "            live = true\n",
     "            guard value?.generation == generation, value?.mirrorDisplay == nil, value?.singleWindowID == nil, !captureInterrupted else { return false }\n"
     "            live = false\n"),
    ("a grant is shared with another connection", PUBLICATION,
     "            guard live, let grant = value, grant.recipient == recipient else { return false }\n",
     "            guard live, let grant = value else { return false }\n"),
    ("a grant without the microphone permission admits offers", PUBLICATION,
     "        case .microphone:\n"
     "            return grant.microphone && grant.generation == generation\n",
     "        case .microphone:\n"
     "            return grant.generation == generation\n"),
    ("a grant admits offers from another generation", PUBLICATION,
     "        case .microphone:\n"
     "            return grant.microphone && grant.generation == generation\n",
     "        case .microphone:\n"
     "            return grant.microphone\n"),
    ("an older generation revokes the replacement grant", PUBLICATION,
     "    func revoke(_ generation: UUID) -> Bool {\n"
     "        lock.withLock {\n"
     "            guard value?.generation == generation else { return false }\n",
     "    func revoke(_ generation: UUID) -> Bool {\n"
     "        lock.withLock {\n"
     "            guard value != nil else { return false }\n"),

    # Which stops cut the connection.
    ("a kept connection still cuts", PUBLICATION,
     "        windowSwitch || !(keepConnection || retainForLock)\n",
     "        windowSwitch || !retainForLock\n"),
    ("a released connection stays kept", PUBLICATION,
     "        windowSwitch || !(keepConnection || retainForLock)\n",
     "        windowSwitch || retainForLock\n"),

    # What cutting the connection does to pairing and the policy.
    ("a revoked connection stays paired", RECEIVER,
     "            paired[id] = false\n",
     "            paired[id] = true\n"),
    ("a revoked connection is not told to the policy", RECEIVER,
     "            handle(.paired(id, false))\n",
     ""),

    # What the policy admits without pairing.
    ("an unpaired session's offer is taken", POLICY,
     "if !s.paired || s.key == nil { return .unpaired }",
     "if s.key == nil { return .unpaired }"),
]


def run_in(exe, cwd):
    """Runs `exe` with `cwd`; returns (status, output)."""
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
    ok, log = module.build(CHECK, ROOT, exe, {rel: source.replace(old, new)})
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
