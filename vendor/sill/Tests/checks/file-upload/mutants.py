"""file-upload mutants (Sources/SillHost/HostFileReceiver.swift and HostFileStore.swift): each changes
the upload's receiver or store in one place, must compile and make file-upload/main.swift fail.
usage: mutants.py ROOT"""
import os, subprocess, sys, tempfile
HERE = os.path.dirname(os.path.abspath(__file__))
R = sys.argv[1]
F = "Sources/SillHost/HostFileReceiver.swift"
S = "Sources/SillHost/HostFileStore.swift"
M = [
    # The receiver: what holds the lock, what it admits, and what it saves.
    ("a file being received does not hold the lock", F, "        if active != nil { return .init(sending: true) }",
     "        if active != nil { return .init() }"),
    ("a file just ended does not hold the lock", F, "        return .init(endedAgo: now - at)", "        return .init()"),
    ("a saved row is cleared by a disconnect", F,
     "        if case .receiving = status, (connection == nil || statusOwner == connection),",
     "        if case .saved = status, (connection == nil || statusOwner == connection),"),
    ("a zero-byte file waits for a chunk", F, "                if offer.size == 0 { write(nil, to: t, done: done); return }\n", ""),
    ("a chunk verifies before the file is whole", F,
     "                if store.written == store.offer.size { try store.verify() }", "                try store.verify()"),
    ("a second offer is not told busy", F,
     "            if let t = active {\n                if t.connection !== connection || t.store.offer.id != offer.id { reject(\"busy\") }\n                done(); return\n            }\n",
     ""),
    # The store: what it refuses, verifies and never replaces.
    ("a corrupt file is saved", S,
     "        guard written == offer.size, hash.finalize().map({ String(format: \"%02x\", $0) }).joined() == offer.sha256 else { throw Failure.hashMismatch }",
     "        guard written == offer.size else { throw Failure.hashMismatch }"),
    ("a misaligned chunk is written", S, "        guard chunk.id == offer.id, chunk.offset == written, written <= offer.size,",
     "        guard chunk.id == offer.id, written <= offer.size,"),
    ("a case clash replaces the incumbent", S,
     "renameatx_np(staging.fileDescriptor, temporary, directory.fileDescriptor, name, UInt32(RENAME_EXCL)) == 0 ? 0 : errno",
     "renameatx_np(staging.fileDescriptor, temporary, directory.fileDescriptor, name, 0) == 0 ? 0 : errno"),
    ("a case clash is taken as the incumbent's name", S, "            if result == EEXIST { return true }",
     "            if result == EEXIST { return false }"),
    ("a system folder may be chosen", S,
     "              ![\"/System\", \"/Library\", \"/Applications\", \"/private/etc\", \"/usr\", \"/bin\", \"/sbin\", library]",
     "              ![\"/System\", \"/Library\", \"/private/etc\", \"/usr\", \"/bin\", \"/sbin\", library]"),
]
caught = 0
for name, rel, old, new in M:
    src = open(os.path.join(R, rel)).read()
    if src.count(old) != 1:
        print(f"NOT APPLIED {name}: pattern found {src.count(old)} times", flush=True)
        continue
    with tempfile.TemporaryDirectory() as t:
        mutant = os.path.join(t, os.path.basename(rel))
        open(mutant, "w").write(src.replace(old, new))
        exe, work = os.path.join(t, "check"), os.path.join(t, "work")
        built = subprocess.run([os.path.join(HERE, "build.sh"), R, exe, work, mutant], capture_output=True, text=True)
        if built.returncode != 0 or not os.path.exists(exe):
            print(f"DOES NOT COMPILE {name}: {(built.stdout + built.stderr)[-300:]}", flush=True)
            continue
        run = subprocess.run([exe, work], capture_output=True, text=True, timeout=300)
        hit = run.returncode != 0
        caught += hit
        said = run.stdout + run.stderr
        why = next((l.strip() for l in said.splitlines() if l.startswith("FAIL")), None) \
            or next((l.strip() for l in said.splitlines() if "Fatal error" in l or l.startswith("Fixture failed")), "")
        crash = f" (crashed: exit {run.returncode})" if run.returncode < 0 else ""
        print(f"{'caught' if hit else 'MISSED'} {name}{crash}: {why[:130]}", flush=True)
print(f"{caught} of {len(M)} mutants caught")
sys.exit(0 if caught == len(M) else 1)
