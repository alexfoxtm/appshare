"""Mutants of CaptureStartWatch.swift, and of the wiring the check reads as text in WindowCapture and
StreamCoordinator: each changes it in one place, is judged by the check and must make it fail.
usage: mutants.py WORKTREE"""
import os, shutil, subprocess, sys, tempfile
WT = sys.argv[1]; HERE = os.path.dirname(os.path.abspath(__file__))
F = os.path.join(WT, "Sources/SillHost/CaptureStartWatch.swift")

# The pure rule: each is compiled with the check.
MUTANTS = [
    ("a frame at the deadline is shown", "guard now < deadline else { phase = .stalled; return false }",
     "guard now <= deadline else { phase = .stalled; return false }"),
    ("a late frame does not mark the stall", "guard now < deadline else { phase = .stalled; return false }",
     "guard now < deadline else { return false }"),
    ("a stalled start shows frames again", "        case .stalled: return false\n        case .waiting, .running:",
     "        case .stalled: return true\n        case .waiting, .running:"),
    ("a live start stops showing frames", "        case .live: return true", "        case .live: return false"),
    ("an answer at the deadline is not a stall", "phase = now >= deadline ? .stalled : .running", "phase = .running"),
    ("an answer after a frame re-judges the start", "guard phase == .waiting else { return }", ""),
    ("stalled() ignores the limit", "case .waiting, .running: return now >= deadline", "case .waiting, .running: return false"),
    ("a stall does not stay one", "case .stalled: return true\n        case .waiting", "case .stalled: return false\n        case .waiting"),
    ("the deadline is the start", "beganAt + max(0, limit)", "beganAt"),
    ("the default limit is not the rule's", "init(beganAt: TimeInterval, limit: TimeInterval = Self.limit)",
     "init(beganAt: TimeInterval, limit: TimeInterval = 5)"),
]

# The wiring: (name, file, old, new). A copy of the sources is changed, and the check is run
# against it (CAPTURE_ROOT), so the same binary judges the rule and where it is used.
WIRING = [
    ("the first-frame wait ignores the watch", "Sources/SillHost/WindowCapture.swift",
     "startWatch?.stalled(at: now) ?? false", "false"),
    ("a late frame is shown", "Sources/SillHost/WindowCapture.swift",
     "guard watch.frame(at: ProcessInfo.processInfo.systemUptime) else {", "guard true else {"),
    ("a stalled start waits for its stop", "Sources/SillHost/WindowCapture.swift",
     r"Task.detached { [weak self] in await self?.halt(stream, scoped: scoped) }",
     r"await halt(stream, scoped: scoped)"),
    ("the predecessor's stop is held to this start's kind", "Sources/SillHost/WindowCapture.swift",
     r"if let previous = taken.previous { await halt(previous, scoped: taken.scoped) }",
     r"if let previous = taken.previous { await halt(previous, scoped: scopedUnavailable != nil) }"),
    ("a lost stream is judged by the predecessor's kind", "Sources/SillHost/WindowCapture.swift",
     r"(scopedUnavailable == nil && self.stream !== stream)",
     r"(!(taken.scoped) && self.stream !== stream)"),
    ("the bound is made before the predecessor's stop", "Sources/SillHost/WindowCapture.swift",
     r"""        if let previous = taken.previous { await halt(previous, scoped: taken.scoped) }
        guard stateLock.withLock({ reservation.owns(ticket) }) else { throw CancellationError() }
        // One fresh bound for everything this start does, made after the predecessor's stop: one
        // computed earlier (before the encoder, a look, or that stop) can already be spent when
        // ScreenCaptureKit is asked, and then startCapture is never called and nothing answers.
        let deadline = ContinuousClock.now + .seconds(CaptureStartWatch.limit)""",
     r"""        let deadline = ContinuousClock.now + .seconds(CaptureStartWatch.limit)
        if let previous = taken.previous { await halt(previous, scoped: taken.scoped) }
        guard stateLock.withLock({ reservation.owns(ticket) }) else { throw CancellationError() }"""),
    ("a good start keeps the old failure", "Sources/SillHost/StreamCoordinator.swift",
     r"$0.captureStartFailure = nil" + "\n" + r"            $0.stream =",
     r"$0.stream ="),
    ("the window path blames the Mac for a window with no frame", "Sources/SillHost/StreamCoordinator.swift",
     "if error is ScopedCaptureWait.TimedOut {\n                    note(CaptureStartWatch.failureNote)",
     "if error is CaptureStartStalled || error is ScopedCaptureWait.TimedOut {\n                    note(CaptureStartWatch.failureNote)"),
    ("a capture start failure goes into the virtual display's field", "Sources/SillHost/StreamCoordinator.swift",
     "                // The Mac's menu and the log say it too; the device reads the session's note.\n"
     "                status.update { $0.captureStartFailure = CaptureStartWatch.failureNote }",
     "                // The Mac's menu and the log say it too; the device reads the session's note.\n"
     "                status.update { $0.lastStageFailure = \"screen capture didn’t start\" }"),
    ("the second viewer's Mirror records nothing", "Sources/SillHost/StreamCoordinator.swift",
     "                    // The Mac's menu and the log say it too; the device reads the session's note.\n"
     "                    status.update { $0.captureStartFailure = CaptureStartWatch.failureNote }\n"
     "                    print(\"Mirror start: screen capture didn’t start in time. \\(CaptureStartWatch.failureNote)\")\n"
     "                }\n"
     "                fail(\"independent capture\", stalled ? CaptureStartWatch.failureNote",
     "                    // The Mac's menu and the log say it too; the device reads the session's note.\n"
     "                    print(\"Mirror start: screen capture didn’t start in time. \\(CaptureStartWatch.failureNote)\")\n"
     "                }\n"
     "                fail(\"independent capture\", stalled ? CaptureStartWatch.failureNote"),
]


def compile_check(swift_path, exe):
    return subprocess.run(
        ["swiftc", "-package-name", "SillHost", swift_path, os.path.join(HERE, "main.swift"), "-o", exe],
        capture_output=True, text=True)


def first_line(text):
    lines = text.strip().splitlines()
    return lines[0] if lines else ""


def run_check(exe, root=None):
    env = dict(os.environ)
    if root is not None:
        env["CAPTURE_ROOT"] = root
    return subprocess.run([exe], capture_output=True, text=True, env=env)


src = open(F).read()
base = tempfile.mkdtemp()
baseline_swift = os.path.join(base, "CaptureStartWatch.swift")
open(baseline_swift, "w").write(src)
baseline_exe = os.path.join(base, "check")
built = compile_check(baseline_swift, baseline_exe)
if built.returncode != 0:
    print("baseline: failed to compile")
    print(first_line(built.stderr))
    sys.exit(1)
ran = run_check(baseline_exe)
if ran.returncode != 0:
    print("baseline: failed")
    sys.stdout.write(ran.stdout)
    sys.stdout.write(ran.stderr)
    sys.exit(1)
print("baseline: passed")

run = caught = not_run = 0
for name, old, new in MUTANTS:
    if src.count(old) != 1:
        not_run += 1
        print(f"not run  {name}: pattern found {src.count(old)} times")
        continue
    with tempfile.TemporaryDirectory() as d:
        mutant = os.path.join(d, "CaptureStartWatch.swift")
        open(mutant, "w").write(src.replace(old, new, 1))
        exe = os.path.join(d, "check")
        built = compile_check(mutant, exe)
        if built.returncode != 0:
            not_run += 1
            detail = first_line(built.stderr)
            print(f"not run  {name}: did not compile" + (f": {detail}" if detail else ""))
            continue
        ran = run_check(exe)
    run += 1
    if ran.returncode != 0:
        caught += 1
        print(f"caught  {name}")
    else:
        print(f"MISSED  {name}")

wiring_run = wiring_caught = wiring_not_run = 0
for name, rel, old, new in WIRING:
    text = open(os.path.join(WT, rel)).read()
    if text.count(old) != 1:
        wiring_not_run += 1
        print(f"not run  {name}: pattern found {text.count(old)} times")
        continue
    with tempfile.TemporaryDirectory() as d:
        for other in ("Sources/SillHost/WindowCapture.swift", "Sources/SillHost/StreamCoordinator.swift"):
            os.makedirs(os.path.join(d, os.path.dirname(other)), exist_ok=True)
            source = open(os.path.join(WT, other)).read()
            open(os.path.join(d, other), "w").write(source.replace(old, new, 1) if other == rel else source)
        wiring_ran = run_check(baseline_exe, root=d)
    wiring_run += 1
    if wiring_ran.returncode != 0:
        wiring_caught += 1
        print(f"caught  {name}")
    else:
        print(f"MISSED  {name}")

run += wiring_run; caught += wiring_caught; not_run += wiring_not_run
print(f"run {run}, caught {caught}, not-run {not_run}")
shutil.rmtree(base, ignore_errors=True)
print(f"{caught} of {len(MUTANTS) + len(WIRING)} mutants caught")
sys.exit(0 if not_run == 0 and caught == len(MUTANTS) + len(WIRING) else 1)
