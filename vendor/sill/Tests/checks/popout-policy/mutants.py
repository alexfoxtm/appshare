"""Each mutant changes one behavior in its own copy of the check's sources (one folder per mutant
under .build/checks/popout-policy/mutants/, never the file itself); the popout-policy check must
fail on every one.
usage: mutants.py ROOT"""
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module

CHECK = "popout-policy"
ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", ".."))
OUT = os.path.join(ROOT, ".build", "checks", CHECK, "mutants")

POLICY = "iOSClient/PopOutPolicy.swift"

MUTANTS = [
    # What an ask is, how long it waits, and which ask it is.
    ("the claim window is not five seconds", POLICY,
     "    static var claimWindow: TimeInterval { 5 }\n",
     "    static var claimWindow: TimeInterval { 6 }\n"),
    ("a second ask reuses the first id", POLICY,
     "        lastID &+= 1\n",
     "        lastID &+= 0\n"),
    ("an ask is not kept", POLICY,
     "        pending[lastID] = (source, now)\n",
     "        pending.removeValue(forKey: lastID)\n"),
    ("an ask is stamped at time zero", POLICY,
     "        pending[lastID] = (source, now)\n",
     "        pending[lastID] = (source, 0)\n"),
    ("a new ask leaves asks that ran out", POLICY,
     "    mutating func request(source: Source, now: TimeInterval) -> UInt64 {\n"
     "        prune(now: now)\n"
     "        lastID &+= 1\n",
     "    mutating func request(source: Source, now: TimeInterval) -> UInt64 {\n"
     "        lastID &+= 1\n"),

    # What claiming an ask gives, once, and only in time.
    ("a claim at the ask's own instant is late", POLICY,
     "        return age >= 0 && age <= Self.claimWindow ? ask.source : nil\n",
     "        return age > 0 && age <= Self.claimWindow ? ask.source : nil\n"),
    ("a clock going back claims", POLICY,
     "        return age >= 0 && age <= Self.claimWindow ? ask.source : nil\n",
     "        return age <= Self.claimWindow ? ask.source : nil\n"),
    ("a late claim is accepted", POLICY,
     "        return age >= 0 && age <= Self.claimWindow ? ask.source : nil\n",
     "        return age >= 0 ? ask.source : nil\n"),
    ("a claim at the window's edge is late", POLICY,
     "        return age >= 0 && age <= Self.claimWindow ? ask.source : nil\n",
     "        return age >= 0 && age < Self.claimWindow ? ask.source : nil\n"),
    ("an answered ask answers again", POLICY,
     "        guard let id, let ask = pending.removeValue(forKey: id) else { return nil }\n",
     "        guard let id, let ask = pending[id] else { return nil }\n"),
    ("a nil id takes an ask", POLICY,
     "        guard let id, let ask = pending.removeValue(forKey: id) else { return nil }\n",
     "        let target = id ?? pending.keys.min()\n"
     "        guard let ask = pending.removeValue(forKey: target ?? 0) else { return nil }\n"),
    ("an unknown id takes another ask", POLICY,
     "        guard let id, let ask = pending.removeValue(forKey: id) else { return nil }\n",
     "        let target = id.flatMap { pending[$0] == nil ? pending.keys.min() : $0 }\n"
     "        guard let target, let ask = pending.removeValue(forKey: target) else { return nil }\n"),
    ("a claim gives another ask's picture", POLICY,
     "        return age >= 0 && age <= Self.claimWindow ? ask.source : nil\n",
     "        return age >= 0 && age <= Self.claimWindow ? (pending.values.first?.source ?? ask.source) : nil\n"),

    # What a failure or the clock ends.
    ("a failed ask stays waiting", POLICY,
     "        pending[id] = nil\n",
     "        _ = id\n"),
    ("a failure ends every ask", POLICY,
     "        pending[id] = nil\n",
     "        pending.removeAll()\n"),
    ("no ask waiting counts as waiting", POLICY,
     "        return !pending.isEmpty\n",
     "        return true\n"),
    ("an ask waiting is not seen", POLICY,
     "        return !pending.isEmpty\n",
     "        return false\n"),
    ("hasPending does not prune an ask that ran out", POLICY,
     "    mutating func hasPending(now: TimeInterval) -> Bool {\n"
     "        prune(now: now)\n"
     "        return !pending.isEmpty\n"
     "    }\n",
     "    mutating func hasPending(now: TimeInterval) -> Bool {\n"
     "        return !pending.isEmpty\n"
     "    }\n"),
    ("pruning keeps an expired ask", POLICY,
     "            return age >= 0 && age <= Self.claimWindow\n",
     "            return age >= 0\n"),
    ("pruning drops an ask still in time", POLICY,
     "            return age >= 0 && age <= Self.claimWindow\n",
     "            return false\n"),

    # What a fresh window's root starts as.
    ("a waiting ask starts as a viewer", POLICY,
     "    static func of(askWaiting: Bool) -> PopOutRootStart { askWaiting ? .undecided : .viewer }\n",
     "    static func of(askWaiting: Bool) -> PopOutRootStart { .viewer }\n"),
    ("no ask waiting starts undecided", POLICY,
     "    static func of(askWaiting: Bool) -> PopOutRootStart { askWaiting ? .undecided : .viewer }\n",
     "    static func of(askWaiting: Bool) -> PopOutRootStart { .undecided }\n"),

    # What the pop-out shows.
    ("a dead source is not ended", POLICY,
     "        guard sourceLive else { return .ended }\n",
     "        _ = sourceLive\n"),
    ("no picture shows as a picture", POLICY,
     "        return hasPicture ? .picture : .waiting\n",
     "        return .picture\n"),
    ("a picture shows as waiting", POLICY,
     "        return hasPicture ? .picture : .waiting\n",
     "        return .waiting\n"),

    # When a new picture is taken.
    ("no picture is new", POLICY,
     "        guard let current else { return false }\n",
     "        guard let current else { return true }\n"),
    ("the same picture is new", POLICY,
     "        return current !== previous\n",
     "        return true\n"),
    ("a new picture is not new", POLICY,
     "        return current !== previous\n",
     "        return false\n"),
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
