"""installed-offer-open mutants (Sources/StreamProtocol/InstalledChooser.swift, Sources/SillHost/InstalledOpenDecision.swift
and Sources/SillHost/StreamCoordinator.swift; issues #52, #22, #41): each changes the checked source in one place, must
compile and make installed-offer-open/main.swift fail. usage: mutants.py ROOT"""
import os, shutil, subprocess, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module

CHECK = "installed-offer-open"
CHOOSER = "Sources/StreamProtocol/InstalledChooser.swift"
COORDINATOR = "Sources/SillHost/StreamCoordinator.swift"
DECISION = "Sources/SillHost/InstalledOpenDecision.swift"
SERVER = "Sources/SillHost/StreamServer.swift"
# The host sources the check reads as text rather than compiles (module.txt lists only the compiled ones).
READ_AS_TEXT = (COORDINATOR, SERVER)
M = [
    # The reply bound counts code points only, not the bytes they encode to (#52).
    ("the reply bound stops at the code-point cap", CHOOSER,
     "        var text = InstalledChooser.boundedNote(note)\n"
     "        while Wire.encode(reply(text)).count > InstalledChooser.maxReplyBytes, !text.isEmpty {\n"
     "            text.removeLast()\n"
     "        }\n"
     "        return reply(text)",
     "        return reply(InstalledChooser.boundedNote(note))"),
    # The reply bound keeps the code-point cap while it shortens for bytes (#52).
    ("the reply bound drops the code-point cap", CHOOSER,
     "        var text = InstalledChooser.boundedNote(note)\n",
     "        var text = note\n"),
    # The lock judged after the launch await is the pre-await one (#22, #41).
    ("the lock snapshot after the launch await is not read", COORDINATOR,
     "            let after = self.lockGate.snapshot\n",
     "            let after = lock\n"),
    # The answer after the await keeps the launch's reply bounded (#52).
    ("the answer after the await sends the launch's note unbounded", DECISION,
     "            return launched.bounded\n",
     "            return launched\n"),
    # The reply after the await is sent with the pre-await lock (#22, #41).
    ("the reply after the await is sent with the pre-await lock", COORDINATOR,
     "            self.server.sendInstalledOpenReply(reply, to: connection, lock: after, session: session,\n",
     "            self.server.sendInstalledOpenReply(reply, to: connection, lock: lock, session: session,\n"),
]


def text_root(root, overrides):
    """A temporary stand-in for the repository holding the sources the check reads as text, with
    `overrides` (path relative to root: new text) applied."""
    folder = tempfile.mkdtemp()
    for rel in READ_AS_TEXT:
        dest = os.path.join(folder, rel)
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        text = overrides.get(rel, open(os.path.join(root, rel)).read())
        open(dest, "w").write(text)
    return folder


def run(exe, root):
    r = subprocess.run([exe], capture_output=True, text=True, timeout=300,
                       env={**os.environ, "CHECK_ROOT": root})
    return r.returncode, r.stdout + r.stderr


def mutate(root):
    """Each mutant must be found once, compile and make the check fail."""
    compiled = {os.path.relpath(f, root) for f in module.sources(CHECK, root)}
    caught = 0
    with tempfile.TemporaryDirectory() as t:
        exe = os.path.join(t, "m")
        for name, rel, old, new in M:
            src = open(os.path.join(root, rel)).read()
            if src.count(old) != 1:
                print(f"NOT APPLIED {name}: pattern found {src.count(old)} times", flush=True)
                continue
            changed = src.replace(old, new)
            ok, log = module.build(CHECK, root, exe, {rel: changed} if rel in compiled else {})
            if not ok:
                print(f"DOES NOT COMPILE {name}: {log[:400]}", flush=True)
                continue
            text = text_root(root, {rel: changed} if rel in READ_AS_TEXT else {})
            try:
                code, out = run(exe, text)
            finally:
                shutil.rmtree(text, ignore_errors=True)
            failed = [l[5:] for l in out.splitlines() if l.startswith("FAIL")]
            hit = code != 0
            caught += hit
            crash = f" (crashed: exit {code})" if code < 0 else ""
            print(f"{'caught' if hit else 'MISSED'} {name}: {len(failed)} failing{crash}"
                  f"{', e.g. ' + failed[0][:110] if failed else ''}", flush=True)
    print(f"{caught} of {len(M)} mutants caught")
    return caught == len(M)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("usage: mutants.py ROOT")
    sys.exit(0 if mutate(sys.argv[1]) else 1)
